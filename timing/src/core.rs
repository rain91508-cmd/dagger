//! RIO earliest-issue replay core (ruling 2, timing-model.md §3).
//!
//! Single in-order pass over trace records computing dispatch /
//! issue / complete / commit times as the max of constraints from
//! the component traits. CPI-stack attribution: every cycle of
//! commit-time advance is charged to the binding constraint tag of
//! the instruction whose completion bound commit (base when commit
//! width bound it), so stack components sum to total cycles.

use crate::components::*;
use crate::profile::Profile;
use crate::trace::{cls, src_kind, Trace, F_TRAP};
use std::collections::{BTreeMap, HashMap, VecDeque};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Tag {
    Base,
    Branch,
    L1,
    L2,
    Dram,
    Contract,
    Structural,
    Replay,
}

impl Tag {
    pub fn name(&self) -> &'static str {
        match self {
            Tag::Base => "base",
            Tag::Branch => "branch",
            Tag::L1 => "l1",
            Tag::L2 => "l2",
            Tag::Dram => "dram",
            Tag::Contract => "contract",
            Tag::Structural => "structural",
            Tag::Replay => "replay",
        }
    }
    fn of_level(level: Level) -> Tag {
        match level {
            Level::L1 => Tag::L1,
            Level::L2 => Tag::L2,
            Level::Dram => Tag::Dram,
        }
    }
}

#[derive(Clone, Debug)]
pub struct Report {
    pub profile: String,
    pub trace_meta: String,
    pub trace_elf: String,
    pub instructions: u64,
    pub events: u64,
    pub cycles: i64,
    pub cpi_stack: BTreeMap<String, i64>,
    pub stats: BTreeMap<String, i64>,
}

impl Report {
    pub fn cpi(&self) -> f64 {
        if self.instructions == 0 {
            0.0
        } else {
            self.cycles as f64 / self.instructions as f64
        }
    }
    pub fn ipc(&self) -> f64 {
        if self.cycles == 0 {
            0.0
        } else {
            self.instructions as f64 / self.cycles as f64
        }
    }
}

#[derive(Clone, Default)]
struct State {
    dispatch: Cycle,
    issue: Cycle,
    complete: Option<Cycle>,
    ready: Cycle,
    commit: Option<Cycle>,
    tag: Tag,
    /// Load descriptor seq this instruction speculatively depends on
    /// (ideal speculation, ruling 6), and cone depth.
    spec_load: Option<usize>,
    spec_depth: i64,
    spec_resolved: bool,
    ordinal: Option<usize>,
}

impl Default for Tag {
    fn default() -> Self {
        Tag::Base
    }
}

#[derive(Clone)]
struct PendingLoad {
    mode: i64,
    dep: i64,
    anchor: i64,
    size: i64,
    stream: i64,
    kind: i64,
    ea: Option<u64>,
    addr_ready: Option<Cycle>,
    resolved: bool,
    return_time: Cycle,
    level: Level,
    start: Cycle,
}

#[derive(Clone, Default)]
struct PendingStore {
    pos: i64,
    size: i64,
    sta_ready: Option<Cycle>,
    std_ready: Option<Cycle>,
    done: bool,
}

fn fu_of(class: u16) -> FuClass {
    match class {
        cls::FP48 | cls::RR3 => FuClass::Fp,
        cls::BRS | cls::BR32 | cls::BRCMP | cls::CALL32 | cls::CALLX | cls::JMP48 => {
            FuClass::Branch
        }
        cls::LDOP16 | cls::LDOPX | cls::STOP16 | cls::STOPX => FuClass::Mem,
        cls::SYS16 | cls::SYS32 | cls::SYS64 => FuClass::Sys,
        _ => FuClass::Int,
    }
}

pub fn run(trace: &Trace, profile: &Profile) -> Result<Report, String> {
    let mut comp = build(profile)?;
    let n = trace.records.len();
    let mut st: Vec<State> = vec![State::default(); n];
    let mut loads: HashMap<usize, PendingLoad> = HashMap::new();
    let mut stores: HashMap<usize, PendingStore> = HashMap::new();
    // Speculative consumers waiting on a load whose return is not
    // yet computed (address phase after consumer in program order).
    let mut spec_waiters: HashMap<usize, Vec<usize>> = HashMap::new();
    // Fiber predecessor: last instruction seq per (lane, fiber).
    let mut fiber_last: HashMap<(u8, u8), usize> = HashMap::new();
    let mut fiber_fifo: HashMap<(u8, u8), VecDeque<Cycle>> = HashMap::new();
    let mut branch_ordinals: VecDeque<usize> = VecDeque::new();
    let mut ordinal_of_seq: Vec<Option<usize>> = vec![None; n];
    let mut seq_of_ordinal: Vec<usize> = Vec::new();
    let mut commit_ptr = 0usize; // next ordinal to commit
    let mut last_commit: Cycle = 0;
    let mut stack: BTreeMap<String, i64> = BTreeMap::new();
    for t in [
        Tag::Base,
        Tag::Branch,
        Tag::L1,
        Tag::L2,
        Tag::Dram,
        Tag::Contract,
        Tag::Structural,
        Tag::Replay,
    ] {
        stack.insert(t.name().to_string(), 0);
    }
    let mut stats: BTreeMap<String, i64> = BTreeMap::new();
    let bump = |stats: &mut BTreeMap<String, i64>, k: &str, d: i64| {
        *stats.entry(k.to_string()).or_insert(0) += d;
    };
    let mut pending_branch_tag = false;
    let mut prev_dispatch: Cycle = 0;

    // Commit finalization closure as a function over mutable state.
    macro_rules! finalize_commits {
        ($force_upto:expr) => {{
            loop {
                if commit_ptr >= seq_of_ordinal.len() {
                    break;
                }
                let seq = seq_of_ordinal[commit_ptr];
                let force = $force_upto.map_or(false, |u: usize| commit_ptr <= u);
                if st[seq].complete.is_none() {
                    if force {
                        // Descriptor whose phases lie beyond the ROB
                        // window: fall back to dispatch completion so
                        // the window constraint stays finite. Counted.
                        st[seq].complete = Some(st[seq].dispatch);
                        bump(&mut stats, "core.forced_complete", 1);
                    } else {
                        break;
                    }
                }
                if st[seq].spec_load.is_some() && !st[seq].spec_resolved && !force {
                    break;
                }
                let complete = st[seq].complete.unwrap();
                // Commit is in dispatch order: never before the
                // previous commit, whatever the component returns.
                let commit = comp.rob.commit(complete.max(last_commit));
                st[seq].commit = Some(commit);
                let delta = (commit - last_commit).max(0);
                let tag = if complete > last_commit {
                    st[seq].tag
                } else {
                    Tag::Base
                };
                *stack.get_mut(tag.name()).unwrap() += delta;
                last_commit = commit;
                // Store drain: applies to memory at retire.
                if let Some(ps) = stores.get(&seq) {
                    comp.lsq.note_store_commit(ps.pos, commit);
                }
                commit_ptr += 1;
            }
        }};
    }

    for rec in &trace.records {
        let seq = rec.seq as usize;
        if rec.is_event() {
            st[seq].dispatch = prev_dispatch;
            st[seq].issue = prev_dispatch;
            st[seq].complete = Some(prev_dispatch);
            st[seq].ready = prev_dispatch;
            match rec.class {
                cls::EVENT_STREAM => comp.prefetcher.on_config(rec),
                cls::EVENT_LATE_EA => {
                    let desc = rec.desc_seq;
                    if desc >= 0 {
                        resolve_load(
                            desc as usize,
                            rec.mem_ea,
                            prev_dispatch,
                            &mut comp,
                            &mut loads,
                            &mut st,
                            &mut spec_waiters,
                            &mut stats,
                        );
                    }
                }
                cls::EVENT_TRAP => {
                    bump(&mut stats, "core.trap_events", 1);
                }
                _ => {}
            }
            continue;
        }

        let ordinal = seq_of_ordinal.len();
        ordinal_of_seq[seq] = Some(ordinal);
        seq_of_ordinal.push(seq);
        st[seq].ordinal = Some(ordinal);

        // ---- fetch ----
        let (fetch_ready, icache_level) = comp.fetch.fetch_ready(rec, &mut *comp.cache, 0);
        let mut tag = Tag::Base;
        if let Some(level) = icache_level {
            if level != Level::L1 {
                tag = Tag::of_level(level);
            }
        }
        if pending_branch_tag {
            tag = Tag::Branch;
            pending_branch_tag = false;
        }

        // ---- dispatch ----
        let rob_entries = comp.rob.rob_entries();
        let rob_free = if ordinal >= rob_entries {
            finalize_commits!(Some(ordinal - rob_entries));
            let old = seq_of_ordinal[ordinal - rob_entries];
            st[old].commit
        } else {
            None
        };
        let mut dispatch_earliest = fetch_ready;
        // Fiber FIFO occupancy.
        let fifo = fiber_fifo.entry((rec.lane, rec.fiber)).or_default();
        if fifo.len() >= comp.core.fiber_fifo_depth.max(1) {
            if let Some(&free) = fifo.front() {
                if free > dispatch_earliest {
                    dispatch_earliest = free;
                    tag = Tag::Structural;
                }
            }
        }
        // Checkpoint occupancy (in-flight branches).
        if rec.is_branch() {
            if branch_ordinals.len() >= comp.core.checkpoint_cap.max(1) {
                if let Some(&old_ord) = branch_ordinals.front() {
                    let old_seq = seq_of_ordinal[old_ord];
                    if let Some(c) = st[old_seq].commit {
                        if c > dispatch_earliest {
                            dispatch_earliest = c;
                            tag = Tag::Structural;
                        }
                    }
                }
            }
            branch_ordinals.push_back(ordinal);
            while branch_ordinals.len() > comp.core.checkpoint_cap.max(1) {
                branch_ordinals.pop_front();
            }
        }
        // LSQ descriptor allocation occupancy.
        let is_desc = rec.is_load_desc() || rec.is_store_desc() || rec.class == cls::PAD;
        if rec.is_load_desc() {
            let t = comp.lsq.alloc(false, dispatch_earliest);
            if t > dispatch_earliest {
                dispatch_earliest = t;
                tag = Tag::Structural;
            }
        } else if rec.is_store_desc() {
            let t = comp.lsq.alloc(true, dispatch_earliest);
            if t > dispatch_earliest {
                dispatch_earliest = t;
                tag = Tag::Structural;
            }
        }
        let dispatch = comp.rob.dispatch(dispatch_earliest, rob_free);
        if dispatch > dispatch_earliest && tag == Tag::Base {
            tag = Tag::Structural;
        }
        st[seq].dispatch = dispatch;
        prev_dispatch = dispatch;

        // Branch prediction (simulated from MVP + ideal bound).
        if rec.is_branch() {
            let target = if rec.taken() { rec.next_pc } else { 0 };
            if comp.predictor.predict(rec.pc, rec.taken(), target) {
                let in_flight = (ordinal + 1).saturating_sub(commit_ptr) as i64;
                let drain = (in_flight / 4).min(comp.core.mispredict_drain_cap);
                let penalty = comp.core.mispredict_penalty + drain.max(0);
                comp.fetch.redirect(dispatch, penalty);
                pending_branch_tag = true;
                bump(&mut stats, "core.mispredict_penalty_cycles", penalty);
            }
        }

        // ---- producer constraints ----
        let fiber_pred = fiber_last.get(&(rec.lane, rec.fiber)).copied();
        let mut is_follower = false;
        let mut earliest = dispatch + comp.core.promote_latency;
        let mut spec_load: Option<usize> = None;
        let mut spec_depth = 0i64;
        for s in 0..(rec.nsrc as usize).min(4) {
            let prod = rec.src_prod[s];
            if prod < 0 {
                continue;
            }
            let prod = prod as usize;
            if prod >= n {
                continue;
            }
            let kind = rec.src_kind(s);
            if kind == src_kind::CHAIN && Some(prod) == fiber_pred {
                // Chain follower: bypass cadence behind predecessor,
                // no head-select slot (timing-model.md §3).
                is_follower = true;
                let t = st[prod].issue + comp.core.chain_cadence;
                if t > earliest {
                    earliest = t;
                    tag = st[prod].tag;
                }
                // Speculative debt propagates along the fiber.
                if let Some(sl) = st[prod].spec_load {
                    if !st[prod].spec_resolved || load_missed(&loads, sl) {
                        spec_load = Some(sl);
                        spec_depth = st[prod].spec_depth + 1;
                    }
                }
                continue;
            }
            let mut ready = st[prod].ready;
            let mut prod_tag = st[prod].tag;
            if kind == src_kind::RESULT {
                if let Some(pl) = loads.get(&prod) {
                    if pl.resolved {
                        if comp.core.speculative_issue && pl.level != Level::L1 {
                            // Ideal speculation: issue on assumed L1
                            // hit; replay charged below.
                            ready = pl.start + comp.cache.l1_latency();
                            spec_load = Some(prod);
                            spec_depth = 1;
                            prod_tag = Tag::Replay;
                        } else {
                            ready = pl.return_time;
                            prod_tag = st[prod].tag;
                        }
                    } else if comp.core.speculative_issue {
                        ready = st[prod].dispatch + comp.cache.l1_latency();
                        spec_load = Some(prod);
                        spec_depth = 1;
                        prod_tag = Tag::Replay;
                    }
                }
            }
            if kind == src_kind::REMOTE {
                ready = comp.interlane.remote_ready(ready, dispatch);
                if ready > earliest {
                    tag = Tag::Structural;
                }
            }
            if ready > earliest {
                earliest = ready;
                if kind != src_kind::REMOTE {
                    tag = prod_tag;
                }
            }
            // Debt propagation through non-chain operands.
            if spec_load.is_none() {
                if let Some(sl) = st[prod].spec_load {
                    if !st[prod].spec_resolved || load_missed(&loads, sl) {
                        spec_load = Some(sl);
                        spec_depth = st[prod].spec_depth + 1;
                    }
                }
            }
        }

        // ---- issue ----
        let issue = if is_desc {
            dispatch
        } else if is_follower {
            comp.issue.reserve_fu(rec.lane, fu_of(rec.class), earliest)
        } else {
            let h = comp.issue.reserve_head(rec.lane, earliest);
            if h > earliest && tag == Tag::Base {
                tag = Tag::Structural;
            }
            let f = comp.issue.reserve_fu(rec.lane, fu_of(rec.class), h);
            if f > h && tag == Tag::Base {
                tag = Tag::Structural;
            }
            f
        };
        st[seq].issue = issue;
        st[seq].tag = tag;
        st[seq].spec_load = spec_load;
        st[seq].spec_depth = spec_depth;
        // Speculation resolved immediately if the load already
        // returned (hit or miss known); replay applied below.
        let mut complete = issue + comp.issue.latency(rec.class);
        if let Some(sl) = spec_load {
            match loads.get(&sl) {
                Some(pl) if pl.resolved => {
                    st[seq].spec_resolved = true;
                    if pl.level != Level::L1 && issue < pl.return_time {
                        // Replay the issued dependent cone: wasted
                        // slot charged, completion delayed until
                        // reissue after the true return.
                        comp.issue.charge_replay(rec.lane, pl.return_time);
                        bump(&mut stats, "core.replay_instructions", 1);
                        let replay_complete = pl.return_time + spec_depth;
                        if replay_complete > complete {
                            complete = replay_complete;
                            st[seq].tag = Tag::Replay;
                        }
                    }
                }
                _ => {
                    spec_waiters.entry(sl).or_default().push(seq);
                }
            }
        }

        // ---- class-specific completion ----
        match rec.class {
            c if rec.is_load_desc() => {
                let _ = c;
                let size = 1i64 << (rec.aux & 0x3);
                let mode = (rec.aux >> 2) & 0x3;
                let stream = (rec.aux >> 4) & 0x7;
                let kind = (rec.aux >> 7) & 0x3;
                let dep = (rec.aux >> 9) & 0x3f;
                let reuse = (rec.aux >> 15) & 0x1 != 0;
                loads.insert(
                    seq,
                    PendingLoad {
                        mode,
                        dep,
                        anchor: rec.aux2,
                        size,
                        stream,
                        kind,
                        ea: if reuse { Some(rec.mem_ea) } else { None },
                        addr_ready: if reuse { Some(dispatch) } else { None },
                        resolved: false,
                        return_time: 0,
                        level: Level::L1,
                        start: dispatch,
                    },
                );
                st[seq].ready = dispatch + comp.cache.l1_latency();
                if reuse {
                    resolve_load(
                        seq,
                        rec.mem_ea,
                        dispatch,
                        &mut comp,
                        &mut loads,
                        &mut st,
                        &mut spec_waiters,
                        &mut stats,
                    );
                }
            }
            c if rec.is_store_desc() => {
                let _ = c;
                let size = 1i64 << (rec.aux & 0x3);
                let class = (rec.aux >> 2) & 0xf;
                let reuse = (rec.aux >> 12) & 0x1 != 0;
                let pos = rec.dst_slot[0] as i64;
                comp.lsq.note_store_class(pos, class);
                let mut ps = PendingStore {
                    pos,
                    size,
                    sta_ready: None,
                    std_ready: None,
                    done: false,
                };
                if reuse {
                    ps.sta_ready = Some(dispatch);
                    comp.lsq.note_store_phase(pos, 14, rec.mem_ea, size, dispatch);
                }
                stores.insert(seq, ps);
                st[seq].ready = dispatch;
            }
            cls::PAD => {
                let count = rec.aux.max(0);
                let hand = rec.aux2;
                st[seq].complete = Some(dispatch);
                st[seq].ready = dispatch;
                if hand == 14 {
                    // Null store pairs occupy STA positions.
                    let first = rec.dst_slot[0] as i64;
                    for i in 0..count {
                        let _ = comp.lsq.alloc(true, dispatch);
                        comp.lsq.note_null_store(first + i, dispatch);
                        comp.lsq.note_entry_complete(true, dispatch);
                    }
                } else if hand == 13 {
                    for _ in 0..count {
                        let _ = comp.lsq.alloc(false, dispatch);
                        comp.lsq.note_entry_complete(false, dispatch);
                    }
                }
                bump(&mut stats, "core.pad_entries", count);
            }
            _ => {
                if rec.flags & F_TRAP != 0 {
                    complete += comp.core.trap_penalty;
                    st[seq].tag = Tag::Structural;
                    bump(&mut stats, "core.traps", 1);
                }
                st[seq].complete = Some(complete);
                st[seq].ready = complete;
            }
        }

        // Phase writes bind to descriptors.
        if let Some((hand, _pos)) = rec.phase_dst() {
            let desc = rec.desc_seq;
            if desc >= 0 && (desc as usize) < n {
                let desc = desc as usize;
                let ready = complete;
                match hand {
                    13 => {
                        resolve_load(
                            desc,
                            rec.mem_ea,
                            ready,
                            &mut comp,
                            &mut loads,
                            &mut st,
                            &mut spec_waiters,
                            &mut stats,
                        );
                    }
                    14 | 15 => {
                        if let Some(ps) = stores.get_mut(&desc) {
                            let (pos, size) = (ps.pos, ps.size);
                            if hand == 14 {
                                ps.sta_ready = Some(ready);
                                comp.lsq.note_store_phase(pos, 14, rec.mem_ea, size, ready);
                            } else {
                                ps.std_ready = Some(ready);
                                comp.lsq.note_store_phase(pos, 15, rec.mem_ea, size, ready);
                            }
                            if ps.sta_ready.is_some() && ps.std_ready.is_some() && !ps.done {
                                ps.done = true;
                                let c = ps
                                    .sta_ready
                                    .unwrap()
                                    .max(ps.std_ready.unwrap())
                                    .max(st[desc].dispatch);
                                st[desc].complete = Some(c);
                                st[desc].ready = c;
                                comp.lsq.note_entry_complete(true, c);
                            }
                        }
                    }
                    _ => {}
                }
            }
        }

        // Fiber bookkeeping.
        fiber_last.insert((rec.lane, rec.fiber), seq);
        let fifo = fiber_fifo.entry((rec.lane, rec.fiber)).or_default();
        fifo.push_back(issue);
        while fifo.len() > comp.core.fiber_fifo_depth.max(1) {
            fifo.pop_front();
        }

        finalize_commits!(None);
    }

    // Drain: descriptors whose phases never arrived (contract
    // breach in trace) complete at dispatch, counted.
    for (seq, pl) in loads.iter() {
        if !pl.resolved && st[*seq].complete.is_none() {
            st[*seq].complete = Some(st[*seq].dispatch);
            bump(&mut stats, "core.unresolved_loads", 1);
        }
    }
    for (seq, ps) in stores.iter() {
        if !ps.done && st[*seq].complete.is_none() {
            st[*seq].complete = Some(st[*seq].dispatch);
            bump(&mut stats, "core.unresolved_stores", 1);
        }
    }
    for s in st.iter_mut() {
        if s.spec_load.is_some() {
            s.spec_resolved = true;
        }
    }
    finalize_commits!(Some(usize::MAX));

    let cycles = if seq_of_ordinal.is_empty() {
        0
    } else {
        last_commit + 1
    };
    *stack.get_mut("base").unwrap() += if cycles > 0 { 1 } else { 0 };

    for (k, v) in comp.fetch.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.predictor.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.cache.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.prefetcher.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.lsq.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.issue.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.interlane.stats() {
        bump(&mut stats, &k, v);
    }
    for (k, v) in comp.rob.stats() {
        bump(&mut stats, &k, v);
    }

    Ok(Report {
        profile: profile.name.clone(),
        trace_meta: trace.meta.clone(),
        trace_elf: trace.elf.clone(),
        instructions: trace.instructions,
        events: trace.events,
        cycles,
        cpi_stack: stack,
        stats,
    })
}

fn load_missed(loads: &HashMap<usize, PendingLoad>, seq: usize) -> bool {
    loads
        .get(&seq)
        .map(|pl| pl.resolved && pl.level != Level::L1)
        .unwrap_or(false)
}

/// Address known for a load descriptor: contract gate, cache access
/// (or forwarding), stream trigger, speculative-waiter replay.
#[allow(clippy::too_many_arguments)]
fn resolve_load(
    desc: usize,
    ea: u64,
    addr_ready: Cycle,
    comp: &mut Components,
    loads: &mut HashMap<usize, PendingLoad>,
    st: &mut [State],
    spec_waiters: &mut HashMap<usize, Vec<usize>>,
    stats: &mut BTreeMap<String, i64>,
) {
    let pl = match loads.get_mut(&desc) {
        Some(pl) if !pl.resolved => pl.clone(),
        _ => return,
    };
    if pl.kind == 3 {
        // Prefetch-only: one-off fill, retires on fill-issue.
        comp.cache.prefetch(ea, addr_ready);
        if pl.stream != 0 {
            comp.prefetcher
                .on_trigger(pl.stream, ea, addr_ready, &mut *comp.cache);
        }
        if let Some(p) = loads.get_mut(&desc) {
            p.resolved = true;
            p.return_time = st[desc].dispatch;
            p.start = addr_ready;
        }
        st[desc].complete = Some(st[desc].dispatch);
        st[desc].ready = st[desc].dispatch;
        comp.lsq.note_entry_complete(false, st[desc].dispatch);
        return;
    }
    let gate = comp.lsq.load_gate(&LoadGateQuery {
        ea,
        size: pl.size,
        mode: pl.mode,
        dep: pl.dep,
        anchor: pl.anchor,
        addr_ready,
    });
    if pl.stream != 0 {
        comp.prefetcher
            .on_trigger(pl.stream, ea, addr_ready, &mut *comp.cache);
    }
    let (return_time, level, tag) = if gate.fully_covered {
        (gate.gate_time, Level::L1, Tag::Contract)
    } else {
        let r = comp.cache.access(AccessKind::Data, ea, gate.gate_time);
        let contract_wait = (gate.gate_time - addr_ready).max(0);
        let cache_wait = (r.return_time - gate.gate_time).max(0);
        let tag = if contract_wait > cache_wait {
            Tag::Contract
        } else {
            Tag::of_level(r.level)
        };
        (r.return_time, r.level, tag)
    };
    if let Some(p) = loads.get_mut(&desc) {
        p.resolved = true;
        p.ea = Some(ea);
        p.addr_ready = Some(addr_ready);
        p.return_time = return_time;
        p.level = level;
        p.start = gate.gate_time;
    }
    st[desc].complete = Some(return_time);
    st[desc].ready = return_time;
    st[desc].tag = tag;
    comp.lsq.note_entry_complete(false, return_time);
    *stats.entry("core.loads_resolved".to_string()).or_insert(0) += 1;
    if gate.walk_steps > 0 {
        *stats.entry("core.walk_steps".to_string()).or_insert(0) += gate.walk_steps;
    }
    // Speculative waiters: replay cone on L1 miss.
    if let Some(waiters) = spec_waiters.remove(&desc) {
        for w in waiters {
            st[w].spec_resolved = true;
            if level != Level::L1 && st[w].issue < return_time {
                comp.issue.charge_replay(0, return_time);
                *stats.entry("core.replay_instructions".to_string()).or_insert(0) += 1;
                let replay_complete = return_time + st[w].spec_depth;
                if let Some(c) = st[w].complete {
                    if replay_complete > c {
                        st[w].complete = Some(replay_complete);
                        st[w].ready = st[w].ready.max(replay_complete);
                        st[w].tag = Tag::Replay;
                    }
                }
            }
        }
    }
}
