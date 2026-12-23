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

/// Stall counters vs the ideal machine (user rulings 2026-12-22).
///
/// Ideal machine: pure dataflow issue (operands ready => issue),
/// unlimited fetch/dispatch/issue/ROB/commit, L1 always hit at the
/// profile L1 latency, arithmetic latencies identical to the
/// performance profile, MSHR/LSQ capacity and contract gates
/// removed, perfect prediction, remote reads zero-latency. Its
/// cycle count is the true-dependency critical path; the breakdown
/// categorizes that path by producer class (ISA / fixed-latency
/// architecture stalls, the upper boundary to improve against).
///
/// Real-machine stalls: per-instruction binding-constraint
/// attribution of net cycle drain. In commit order, each
/// instruction's real commit advance is compared with the advance
/// the ideal schedule makes at the same commit point; the excess
/// (which can be negative when a mechanism such as guaranteed
/// forwarding beats the ideal L1 bound) is charged to the
/// constraint that bound that instruction (component-named
/// category). Overlap is netted by construction: a stall hidden
/// under ideal latency produces no excess advance. Categories
/// therefore sum exactly to total - ideal, with
/// `interaction_overlap` retained at zero for schema stability.
///
/// Promote latency is a pipeline stage, not a steady-state stall
/// (user correction 2026-12-22): dispatch -> head-eligible latency
/// is overlapped whenever the window is fed, and when it binds in
/// steady state the root cause is front-end supply, so the excess
/// inherits the dispatch root-cause category (fetch/dispatch width
/// or occupancy inheritance). `promote_latency` is charged only
/// for a refill episode: the first non-descriptor instruction
/// dispatched after a mispredict redirect or trap/serialization,
/// or dispatched into an empty window (no prior uncommitted
/// instruction and last commit at or before dispatch; cold start
/// included, and window-empty subsumes fiber-empty). A fiber
/// empty while the window is non-empty is steady-state head
/// activation overlapped by other fibers and inherits. The
/// episode is consumed by that first dispatch whether promote
/// binds or is hidden under operands; when it binds, up to
/// `promote_latency` cycles of that instruction's excess are
/// reserved to `promote_latency` and the remainder keeps the
/// primary binding category (e.g. branch redirect penalty), so
/// the stage is neither swallowed nor double-counted.
#[derive(Clone, Debug, Default)]
pub struct StallReport {
    pub ideal_cycles: i64,
    pub ideal_breakdown: BTreeMap<String, i64>,
    pub stalls: BTreeMap<String, i64>,
    pub interaction_overlap: i64,
    /// Fixed-latency (ISA) critical path = ideal cycles.
    pub isa_fixed_critical_path: i64,
    pub total_cycles: i64,
}

/// Stall categories always reported (zero when absent), so tables
/// are comparable across runs/profiles. Components may charge
/// additional categories by name (framework extensibility).
pub const STALL_CATEGORIES: &[&str] = &[
    "fetch_width",
    "dispatch_width",
    "rob_window",
    "fiber_head_width",
    "promote_latency",
    "fiber_fifo",
    "checkpoint_capacity",
    "fu_contention",
    "l1_miss_l2",
    "l2_miss_dram",
    "mshr_capacity",
    "cache_bandwidth",
    "prefetch_contention",
    "lsq_capacity",
    "lsq_contract_wait",
    "branch_mispredict",
    "remote_latency",
    "remote_ports",
    "replay_waste",
    "commit_width",
    "structural_other",
];

/// ISA / fixed-latency categories for the ideal breakdown.
pub const ISA_CATEGORIES: &[&str] = &[
    "int_chain",
    "fp_chain",
    "load_l1_chain",
    "forward_chain",
    "descriptor_phase",
    "branch_resolution",
    "call_return",
    "sys_chain",
    "li_chain",
    "chain_cadence",
    "trap_serialization",
    "terminal_commit",
    "other",
];

/// Critical-path node graph for binding-constraint attribution.
/// Node = anchor time (fetch/dispatch/issue/complete/commit) with
/// predecessor anchor and the category of the edge into it; edge
/// duration = time - predecessor time. Walking back from final
/// commit decomposes total cycles exactly.
#[derive(Default)]
struct PathGraph {
    enabled: bool,
    nodes: Vec<(Cycle, Option<usize>, &'static str)>,
}

impl PathGraph {
    fn new(enabled: bool) -> Self {
        PathGraph {
            enabled,
            nodes: Vec::new(),
        }
    }
    fn add(&mut self, time: Cycle, pred: Option<usize>, cat: &'static str) -> usize {
        if !self.enabled {
            return 0;
        }
        self.nodes.push((time, pred, cat));
        self.nodes.len() - 1
    }
    fn time(&self, node: usize) -> Cycle {
        if self.enabled {
            self.nodes[node].0
        } else {
            0
        }
    }
}

/// One binding-constraint candidate for an anchor time: if it wins,
/// the anchor node gets `node` as predecessor and `cat` as the edge
/// category. Priority breaks ties toward true dependency / fixed
/// latency over stall, so a stall is charged only when it strictly
/// binds.
#[derive(Clone, Copy)]
struct Cand {
    time: Cycle,
    node: usize,
    cat: &'static str,
    prio: i32,
}

impl Cand {
    fn stall(time: Cycle, node: usize, cat: &'static str) -> Self {
        Cand {
            time,
            node,
            cat,
            prio: 1,
        }
    }
    fn dep(time: Cycle, node: usize) -> Self {
        Cand {
            time,
            node,
            cat: "isa.other",
            prio: 2,
        }
    }
    fn isa(time: Cycle, node: usize, cat: &'static str) -> Self {
        Cand {
            time,
            node,
            cat,
            prio: 3,
        }
    }
    fn better(self, other: Cand) -> Cand {
        if (other.time, other.prio) > (self.time, self.prio) {
            other
        } else {
            self
        }
    }
}

/// Fixed-latency category of an instruction's own latency edge,
/// by producer class (ISA improvement taxonomy).
fn isa_category(rec: &crate::trace::Record) -> &'static str {
    if rec.phase_dst().is_some() {
        return "isa.descriptor_phase";
    }
    match rec.class {
        cls::FP48 | cls::RR3 => "isa.fp_chain",
        cls::CALL32 | cls::CALLX => "isa.call_return",
        cls::BRS | cls::BR32 | cls::BRCMP | cls::JMP48 => "isa.branch_resolution",
        cls::SYS16 | cls::SYS32 | cls::SYS64 => "isa.sys_chain",
        cls::LI48 | cls::LI64 => "isa.li_chain",
        cls::LDOP16 | cls::LDOPX => "isa.load_l1_chain",
        cls::STOP16 | cls::STOPX | cls::PAD | cls::PFCONF | cls::LDESC => {
            "isa.descriptor_phase"
        }
        _ => "isa.int_chain",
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
    pub stall: Option<StallReport>,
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

#[derive(Clone)]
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
    fetch_node: usize,
    dispatch_node: usize,
    issue_node: usize,
    complete_node: usize,
    ready_node: usize,
    commit_node: usize,
    stall_cat: &'static str,
    stall_mag: Cycle,
    /// Refill-episode promote cycles reserved out of this
    /// instruction's excess at commit (see StallReport docs).
    promote_reserve: Cycle,
}

impl Default for State {
    fn default() -> Self {
        State {
            dispatch: 0,
            issue: 0,
            complete: None,
            ready: 0,
            commit: None,
            tag: Tag::Base,
            spec_load: None,
            spec_depth: 0,
            spec_resolved: false,
            ordinal: None,
            fetch_node: 0,
            dispatch_node: 0,
            issue_node: 0,
            complete_node: 0,
            ready_node: 0,
            commit_node: 0,
            stall_cat: "structural_other",
            stall_mag: 0,
            promote_reserve: 0,
        }
    }
}

fn consider_stall(st: &mut State, cat: &'static str, mag: Cycle) {
    if mag > st.stall_mag {
        st.stall_mag = mag;
        st.stall_cat = cat;
    }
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
    start_node: usize,
}

#[derive(Clone, Default)]
struct PendingStore {
    pos: i64,
    size: i64,
    sta_ready: Option<Cycle>,
    std_ready: Option<Cycle>,
    sta_node: usize,
    std_node: usize,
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
    run_with_options(trace, profile, false)
}

pub fn run_with_options(
    trace: &Trace,
    profile: &Profile,
    stall_counters: bool,
) -> Result<Report, String> {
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
    let mut fiber_fifo: HashMap<(u8, u8), VecDeque<(usize, Cycle)>> = HashMap::new();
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
    // Refill episode pending: cold start is an empty window.
    // Set by mispredict redirect / trap; consumed by the first
    // non-descriptor dispatch after the event.
    let mut refill_pending = true;
    let mut prev_dispatch: Cycle = 0;
    let mut graph = PathGraph::new(false); // net attribution: no node graph needed
    let mut prev_fetch_node: Option<usize> = None;
    let mut prev_dispatch_node: usize = 0;
    let mut prev_commit_node: Option<usize> = None;
    let mut prev_fetch_ready: Cycle = 0;
    // Ideal schedule (pure dataflow) for net stall attribution.
    let (ideal_cycles, ideal_breakdown, ideal_complete) = if stall_counters {
        ideal_machine(trace, &comp, &mut stats)
    } else {
        (0, BTreeMap::new(), Vec::new())
    };
    let mut ideal_watermark: Cycle = 0;
    let mut prev_commit_stall_cat: &'static str = "structural_other";
    let mut stall_totals: BTreeMap<String, i64> = BTreeMap::new();
    for c in STALL_CATEGORIES {
        stall_totals.insert(c.to_string(), 0);
    }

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
                        st[seq].complete_node = st[seq].dispatch_node;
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
                let commit_owner = if st[seq].stall_mag > 0 {
                    st[seq].stall_cat
                } else {
                    "commit_width"
                };
                let (commit, commit_cat) = comp
                    .rob
                    .commit_owner(complete.max(last_commit), commit_owner);
                st[seq].commit = Some(commit);
                // Commit anchor: binding predecessor is completion
                // (true dependency) or previous commit (commit
                // width / in-order serialization).
                let commit_node = if complete >= last_commit {
                    graph.add(
                        commit,
                        Some(st[seq].complete_node),
                        if commit > complete {
                            "commit_width"
                        } else {
                            "isa.other"
                        },
                    )
                } else if let Some(prev) = prev_commit_node {
                    graph.add(commit, Some(prev), "commit_width")
                } else {
                    graph.add(commit, Some(st[seq].complete_node), "commit_width")
                };
                st[seq].commit_node = commit_node;
                prev_commit_node = Some(commit_node);
                let delta = (commit - last_commit).max(0);
                let tag = if complete > last_commit {
                    st[seq].tag
                } else {
                    Tag::Base
                };
                *stack.get_mut(tag.name()).unwrap() += delta;
                if stall_counters {
                    // Net drain: real commit advance vs ideal
                    // schedule advance at the same commit point.
                    let ideal_delta =
                        (ideal_complete[seq] - ideal_watermark).max(0);
                    ideal_watermark = ideal_watermark.max(ideal_complete[seq]);
                    let excess = delta - ideal_delta;
                    if excess != 0 {
                        // Commit width charges only when no local
                        // binding stall was identified: backlog
                        // drain after a blocking instruction is
                        // root-caused by that instruction, already
                        // charged at its commit advance.
                        // Backlog drain (complete before previous
                        // commit) root-causes to the blocking
                        // predecessor, not to this instruction's
                        // local queue manifestation.
                        let cat = if excess > 0 && complete <= last_commit {
                            prev_commit_stall_cat
                        } else if excess > 0
                            && commit > complete
                            && st[seq].stall_mag == 0
                        {
                            commit_cat
                        } else {
                            st[seq].stall_cat
                        };
                        // Refill promote reserve: split up to
                        // promote_latency cycles of this
                        // instruction's own excess (only when it
                        // bound commit) to promote_latency; the
                        // remainder keeps the primary category.
                        let mut remainder = excess;
                        if excess > 0 && complete > last_commit {
                            let reserved =
                                st[seq].promote_reserve.min(excess);
                            if reserved > 0 {
                                *stall_totals
                                    .entry("promote_latency".to_string())
                                    .or_insert(0) += reserved;
                                remainder -= reserved;
                            }
                        }
                        if remainder != 0 {
                            *stall_totals.entry(cat.to_string()).or_insert(0) +=
                                remainder;
                        }
                        if complete > last_commit {
                            prev_commit_stall_cat = st[seq].stall_cat;
                        }
                    } else if complete > last_commit {
                        prev_commit_stall_cat = st[seq].stall_cat;
                    }
                }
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
            let ev_node = graph.add(prev_dispatch, Some(prev_dispatch_node), "isa.other");
            st[seq].fetch_node = ev_node;
            st[seq].dispatch_node = ev_node;
            st[seq].issue_node = ev_node;
            st[seq].complete_node = ev_node;
            st[seq].ready_node = ev_node;
            match rec.class {
                cls::EVENT_STREAM => comp.prefetcher.on_config(rec),
                cls::EVENT_LATE_EA => {
                    let desc = rec.desc_seq;
                    if desc >= 0 {
                        resolve_load(
                            desc as usize,
                            rec.mem_ea,
                            prev_dispatch,
                            ev_node,
                            &mut comp,
                            &mut loads,
                            &mut st,
                            &mut spec_waiters,
                            &mut stats,
                            &mut graph,
                        );
                    }
                }
                cls::EVENT_TRAP => {
                    bump(&mut stats, "core.trap_events", 1);
                    refill_pending = true;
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
        let (fetch_ready, icache_level, fetch_cat) =
            comp.fetch.fetch_ready_detailed(rec, &mut *comp.cache, 0);
        let fetch_node = match prev_fetch_node {
            Some(prev) if graph.time(prev) <= fetch_ready => {
                graph.add(fetch_ready, Some(prev), fetch_cat)
            }
            _ => graph.add(fetch_ready, None, fetch_cat),
        };
        st[seq].fetch_node = fetch_node;
        prev_fetch_node = Some(fetch_node);
        if stall_counters && !fetch_cat.starts_with("isa.") {
            let seg = fetch_ready - prev_fetch_ready;
            if seg > 0 {
                consider_stall(&mut st[seq], fetch_cat, seg);
            }
        }
        prev_fetch_ready = fetch_ready;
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
        let mut dispatch_cand = Cand::dep(fetch_ready, fetch_node);
        if let Some(free) = rob_free {
            let old = seq_of_ordinal[ordinal - rob_entries];
            let cat = if st[old].stall_mag > 0 {
                st[old].stall_cat
            } else {
                "rob_window"
            };
            dispatch_cand =
                dispatch_cand.better(Cand::stall(free, st[old].commit_node, cat));
        }
        // Fiber FIFO occupancy.
        let fifo = fiber_fifo.entry((rec.lane, rec.fiber)).or_default();
        if fifo.len() >= comp.core.fiber_fifo_depth.max(1) {
            if let Some(&(front_seq, free)) = fifo.front() {
                if free > dispatch_earliest {
                    dispatch_earliest = free;
                    tag = Tag::Structural;
                }
                let cat = if st[front_seq].stall_mag > 0 {
                    st[front_seq].stall_cat
                } else {
                    "fiber_head_width"
                };
                dispatch_cand = dispatch_cand
                    .better(Cand::stall(free, st[front_seq].issue_node, cat));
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
                        let cat = if st[old_seq].stall_mag > 0 {
                            st[old_seq].stall_cat
                        } else {
                            "checkpoint_capacity"
                        };
                        dispatch_cand = dispatch_cand
                            .better(Cand::stall(c, st[old_seq].commit_node, cat));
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
        if rec.is_load_desc() || rec.is_store_desc() {
            let (t, alloc_cat) =
                comp.lsq.alloc_detailed(rec.is_store_desc(), dispatch_earliest);
            if t > dispatch_earliest {
                dispatch_earliest = t;
                tag = Tag::Structural;
            }
            dispatch_cand =
                dispatch_cand.better(Cand::stall(t, fetch_node, alloc_cat));
        }
        let dispatch_owner = if dispatch_earliest > fetch_ready
            && !dispatch_cand.cat.starts_with("isa.")
        {
            dispatch_cand.cat
        } else if st[seq].stall_mag > 0 {
            st[seq].stall_cat
        } else {
            "dispatch_width"
        };
        let (dispatch, dispatch_cat) =
            comp.rob
                .dispatch_owner(dispatch_earliest, rob_free, dispatch_owner);
        if dispatch > dispatch_earliest && tag == Tag::Base {
            tag = Tag::Structural;
        }
        st[seq].dispatch = dispatch;
        prev_dispatch = dispatch;
        // Dispatch root cause for promote inheritance: occupancy
        // category when dispatch was occupancy-bound, fetch stall
        // category when fetch-bound, else dispatch width; a
        // dispatch-queue wait inherits the slot owner's category.
        let dispatch_root_cat = if dispatch > dispatch_earliest {
            dispatch_cat
        } else {
            dispatch_owner
        };
        // Refill candidate: pending redirect/trap episode, or
        // window empty at dispatch (all prior instructions
        // committed, last commit not after this dispatch).
        // Descriptors do not consume the episode.
        let window_empty = ordinal == commit_ptr
            && (ordinal == 0 || last_commit <= dispatch);
        let promote_refill = (refill_pending || window_empty) && !is_desc;
        if promote_refill {
            refill_pending = false;
            if stall_counters {
                bump(&mut stats, "core.promote_refill_candidates", 1);
            }
        } else if window_empty && is_desc {
            refill_pending = true;
        }
        let dispatch_node = if dispatch > dispatch_earliest {
            let earliest_node =
                graph.add(dispatch_earliest, Some(dispatch_cand.node), dispatch_cand.cat);
            graph.add(dispatch, Some(earliest_node), dispatch_cat)
        } else {
            graph.add(dispatch, Some(dispatch_cand.node), dispatch_cand.cat)
        };
        st[seq].dispatch_node = dispatch_node;
        prev_dispatch_node = dispatch_node;
        if stall_counters {
            // Occupancy wait (fifo/checkpoint/LSQ/ROB) vs dispatch
            // width wait are separate segments; charging the whole
            // fetch->dispatch gap to width would misattribute
            // queueing root-caused by occupancy.
            if dispatch_earliest > fetch_ready
                && !dispatch_cand.cat.starts_with("isa.")
            {
                consider_stall(
                    &mut st[seq],
                    dispatch_cand.cat,
                    dispatch_earliest - fetch_ready,
                );
            }
            if dispatch > dispatch_earliest {
                consider_stall(
                    &mut st[seq],
                    dispatch_cat,
                    dispatch - dispatch_earliest,
                );
            }
        }

        // Branch prediction (simulated from MVP + ideal bound).
        if rec.is_branch() {
            let target = if rec.taken() { rec.next_pc } else { 0 };
            if comp.predictor.predict(rec.pc, rec.taken(), target) {
                let in_flight = (ordinal + 1).saturating_sub(commit_ptr) as i64;
                let drain = (in_flight / 4).min(comp.core.mispredict_drain_cap);
                let penalty = comp.core.mispredict_penalty + drain.max(0);
                comp.fetch.redirect(dispatch, penalty);
                pending_branch_tag = true;
                refill_pending = true;
                bump(&mut stats, "core.mispredict_penalty_cycles", penalty);
            }
        }

        if rec.flags & F_TRAP != 0 {
            // Trap/serialization: next dispatch refills.
            refill_pending = true;
        }

        // ---- producer constraints ----
        let fiber_pred = fiber_last.get(&(rec.lane, rec.fiber)).copied();
        let mut is_follower = false;
        let mut earliest = dispatch + comp.core.promote_latency;
        // Promote-bound earliest carries the dispatch root cause:
        // steady-state excess inherits front-end supply, and
        // head/FU slot-owner inheritance never spreads a promote
        // category to queued instructions. Refill promote is
        // charged via promote_reserve at commit instead.
        let mut earliest_cand =
            Cand::stall(earliest, dispatch_node, dispatch_root_cat);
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
                earliest_cand = earliest_cand.better(Cand::isa(
                    t,
                    st[prod].issue_node,
                    "isa.chain_cadence",
                ));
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
            // Binding-constraint candidate for this operand.
            let mut ready_node = st[prod].ready_node;
            if kind == src_kind::RESULT {
                if let Some(pl) = loads.get(&prod) {
                    if spec_load == Some(prod) {
                        // Assumed-L1-hit ready anchor.
                        let base_node = if pl.resolved {
                            pl.start_node
                        } else {
                            st[prod].dispatch_node
                        };
                        ready_node =
                            graph.add(ready, Some(base_node), "isa.load_l1_chain");
                    } else if pl.resolved {
                        ready_node = st[prod].complete_node;
                    }
                }
            }
            if kind == src_kind::REMOTE {
                let ready_before_remote = ready;
                let detail = comp.interlane.remote_ready_detailed(ready, dispatch);
                if stall_counters {
                    let port_wait =
                        detail.port_time - ready_before_remote.max(dispatch);
                    if detail.latency >= port_wait {
                        consider_stall(&mut st[seq], "remote_latency", detail.latency);
                    } else {
                        consider_stall(
                            &mut st[seq],
                            detail.port_category,
                            port_wait,
                        );
                    }
                }
                let (base_node, _base_time) = if ready >= dispatch {
                    (ready_node, ready)
                } else {
                    (dispatch_node, dispatch)
                };
                let port_node =
                    graph.add(detail.port_time, Some(base_node), detail.port_category);
                ready_node = graph.add(detail.ready, Some(port_node), "remote_latency");
                ready = detail.ready;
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
            earliest_cand = earliest_cand.better(Cand::dep(ready, ready_node));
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
        let issue_owner = if earliest > dispatch
            && !earliest_cand.cat.starts_with("isa.")
        {
            earliest_cand.cat
        } else if st[seq].stall_mag > 0 {
            st[seq].stall_cat
        } else {
            "fiber_head_width"
        };
        let fu_owner = if earliest > dispatch
            && !earliest_cand.cat.starts_with("isa.")
        {
            earliest_cand.cat
        } else if st[seq].stall_mag > 0 {
            st[seq].stall_cat
        } else {
            "fu_contention"
        };
        let (issue, issue_cat) = if is_desc {
            (dispatch, "isa.other")
        } else if is_follower {
            comp.issue
                .reserve_fu_owner(rec.lane, fu_of(rec.class), earliest, fu_owner)
        } else {
            let (h, head_cat) =
                comp.issue.reserve_head_owner(rec.lane, earliest, issue_owner);
            if h > earliest && tag == Tag::Base {
                tag = Tag::Structural;
            }
            let (f, fu_cat) =
                comp.issue.reserve_fu_owner(rec.lane, fu_of(rec.class), h, fu_owner);
            if f > h && tag == Tag::Base {
                tag = Tag::Structural;
            }
            (f, if f > h { fu_cat } else { head_cat })
        };
        st[seq].issue = issue;
        let issue_node = if is_desc {
            graph.add(issue, Some(dispatch_node), "isa.other")
        } else if issue > earliest {
            let earliest_node =
                graph.add(earliest, Some(earliest_cand.node), earliest_cand.cat);
            graph.add(issue, Some(earliest_node), issue_cat)
        } else {
            graph.add(issue, Some(earliest_cand.node), earliest_cand.cat)
        };
        st[seq].issue_node = issue_node;
        if stall_counters {
            if issue > earliest {
                consider_stall(&mut st[seq], issue_cat, issue - earliest);
            } else if earliest_cand.cat == dispatch_root_cat
                && comp.core.promote_latency > 0
            {
                // Dispatch + promote bound issue (operand/chain
                // candidates carry isa.* categories and win ties,
                // so root-cause category here means promote was
                // the binding constraint). Descriptors issue at
                // dispatch: no promote stage, but their excess
                // still inherits the dispatch root cause rather
                // than the default category.
                if is_desc {
                    consider_stall(
                        &mut st[seq],
                        dispatch_root_cat,
                        comp.core.promote_latency,
                    );
                } else {
                    bump(&mut stats, "core.promote_binding", 1);
                    if promote_refill {
                        st[seq].promote_reserve =
                            comp.core.promote_latency;
                        bump(
                            &mut stats,
                            "core.promote_refill_charged",
                            1,
                        );
                    } else {
                        bump(&mut stats, "core.promote_inherited", 1);
                    }
                    // Name the primary category for any excess
                    // beyond the reserved promote cycles.
                    consider_stall(
                        &mut st[seq],
                        dispatch_root_cat,
                        comp.core.promote_latency,
                    );
                }
            }
        }
        st[seq].tag = tag;
        st[seq].spec_load = spec_load;
        st[seq].spec_depth = spec_depth;
        // Speculation resolved immediately if the load already
        // returned (hit or miss known); replay applied below.
        let mut complete = issue + comp.issue.latency(rec.class);
        let mut complete_node =
            graph.add(complete, Some(issue_node), isa_category(rec));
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
                            complete_node = graph.add(
                                complete,
                                Some(st[sl].complete_node),
                                "replay_waste",
                            );
                            consider_stall(&mut st[seq], "replay_waste", spec_depth);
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
                // Experimental wide fields ride aux high bits
                // (sail/trace.h); the low packing holds their
                // truncation. Wide bits are zero in current
                // traces, and a wide value of zero truncates to
                // the low value, so preferring nonzero wide
                // fields is exact for both encodings.
                let stream_w = (rec.aux >> 25) & 0x1f;
                let dep_w = (rec.aux >> 30) & 0xff;
                let stream = if stream_w != 0 || dep_w != 0 {
                    stream_w
                } else {
                    (rec.aux >> 4) & 0x7
                };
                let kind = (rec.aux >> 7) & 0x3;
                let dep = if stream_w != 0 || dep_w != 0 {
                    dep_w
                } else {
                    (rec.aux >> 9) & 0x3f
                };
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
                        start_node: dispatch_node,
                    },
                );
                st[seq].ready = dispatch + comp.cache.l1_latency();
                st[seq].ready_node = graph.add(
                    st[seq].ready,
                    Some(dispatch_node),
                    "isa.load_l1_chain",
                );
                st[seq].complete_node = dispatch_node;
                if reuse {
                    resolve_load(
                        seq,
                        rec.mem_ea,
                        dispatch,
                        dispatch_node,
                        &mut comp,
                        &mut loads,
                        &mut st,
                        &mut spec_waiters,
                        &mut stats,
                        &mut graph,
                    );
                }
            }
            c if rec.is_store_desc() => {
                let _ = c;
                let size = 1i64 << (rec.aux & 0x3);
                // Wide alias class in aux[27:22], as above.
                let class_w = (rec.aux >> 22) & 0x3f;
                let class = if class_w != 0 {
                    class_w
                } else {
                    (rec.aux >> 2) & 0xf
                };
                let reuse = (rec.aux >> 12) & 0x1 != 0;
                let pos = rec.dst_slot[0] as i64;
                comp.lsq.note_store_class(pos, class);
                let mut ps = PendingStore {
                    pos,
                    size,
                    sta_ready: None,
                    std_ready: None,
                    sta_node: dispatch_node,
                    std_node: dispatch_node,
                    done: false,
                };
                if reuse {
                    ps.sta_ready = Some(dispatch);
                    comp.lsq.note_store_phase(pos, 14, rec.mem_ea, size, dispatch);
                }
                stores.insert(seq, ps);
                st[seq].ready = dispatch;
                st[seq].ready_node = dispatch_node;
                st[seq].complete_node = dispatch_node;
            }
            cls::PAD => {
                let count = rec.aux.max(0);
                let hand = rec.aux2;
                st[seq].complete = Some(dispatch);
                st[seq].ready = dispatch;
                st[seq].complete_node = dispatch_node;
                st[seq].ready_node = dispatch_node;
                if hand == 14 {
                    // Null store pairs occupy STA positions.
                    let first = rec.dst_slot[0] as i64;
                    for i in 0..count {
                        let _ = comp.lsq.alloc(true, dispatch);
                        comp.lsq.note_null_store(first + i, dispatch);
                        comp.lsq.note_entry_complete_categorized(true, dispatch, "structural_other");
                    }
                } else if hand == 13 {
                    for _ in 0..count {
                        let _ = comp.lsq.alloc(false, dispatch);
                        comp.lsq.note_entry_complete_categorized(false, dispatch, "structural_other");
                    }
                }
                bump(&mut stats, "core.pad_entries", count);
            }
            _ => {
                if rec.flags & F_TRAP != 0 {
                    complete += comp.core.trap_penalty;
                    st[seq].tag = Tag::Structural;
                    bump(&mut stats, "core.traps", 1);
                    complete_node = graph.add(
                        complete,
                        Some(complete_node),
                        "isa.trap_serialization",
                    );
                }
                st[seq].complete = Some(complete);
                st[seq].ready = complete;
                st[seq].complete_node = complete_node;
                st[seq].ready_node = complete_node;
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
                            complete_node,
                            &mut comp,
                            &mut loads,
                            &mut st,
                            &mut spec_waiters,
                            &mut stats,
                            &mut graph,
                        );
                    }
                    14 | 15 => {
                        if let Some(ps) = stores.get_mut(&desc) {
                            let (pos, size) = (ps.pos, ps.size);
                            if hand == 14 {
                                ps.sta_ready = Some(ready);
                                ps.sta_node = complete_node;
                                comp.lsq.note_store_phase(pos, 14, rec.mem_ea, size, ready);
                            } else {
                                ps.std_ready = Some(ready);
                                ps.std_node = complete_node;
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
                                let bind_node = if ps.sta_ready.unwrap()
                                    >= ps.std_ready.unwrap()
                                {
                                    ps.sta_node
                                } else {
                                    ps.std_node
                                };
                                let node = graph.add(
                                    c,
                                    Some(bind_node),
                                    "isa.descriptor_phase",
                                );
                                st[desc].complete_node = node;
                                st[desc].ready_node = node;
                                let cat = st[desc].stall_cat;
                                comp.lsq.note_entry_complete_categorized(true, c, cat);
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
        fifo.push_back((seq, issue));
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
            st[*seq].complete_node = st[*seq].dispatch_node;
            bump(&mut stats, "core.unresolved_loads", 1);
        }
    }
    for (seq, ps) in stores.iter() {
        if !ps.done && st[*seq].complete.is_none() {
            st[*seq].complete = Some(st[*seq].dispatch);
            st[*seq].complete_node = st[*seq].dispatch_node;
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

    let stall = if stall_counters {
        let stall_sum: i64 = stall_totals.values().sum();
        Some(StallReport {
            ideal_cycles,
            ideal_breakdown,
            stalls: stall_totals,
            interaction_overlap: cycles - ideal_cycles - stall_sum,
            isa_fixed_critical_path: ideal_cycles,
            total_cycles: cycles,
        })
    } else {
        None
    };

    Ok(Report {
        profile: profile.name.clone(),
        trace_meta: trace.meta.clone(),
        trace_elf: trace.elf.clone(),
        instructions: trace.instructions,
        events: trace.events,
        cycles,
        cpi_stack: stack,
        stats,
        stall,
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
    addr_node: usize,
    comp: &mut Components,
    loads: &mut HashMap<usize, PendingLoad>,
    st: &mut [State],
    spec_waiters: &mut HashMap<usize, Vec<usize>>,
    stats: &mut BTreeMap<String, i64>,
    graph: &mut PathGraph,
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
            p.start_node = addr_node;
        }
        st[desc].complete = Some(st[desc].dispatch);
        st[desc].ready = st[desc].dispatch;
        st[desc].complete_node = st[desc].dispatch_node;
        st[desc].ready_node = st[desc].dispatch_node;
        comp.lsq.note_entry_complete_categorized(
            false,
            st[desc].dispatch,
            "structural_other",
        );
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
    // Gate anchor: contract wait segment, then forwarding latency
    // (fixed) or cache segments (MSHR wait / L1 latency / level
    // excess / bandwidth) — binding-constraint attribution.
    let gate_wait_end = gate.gate_time - gate.forward_included;
    if gate_wait_end > addr_ready {
        consider_stall(
            &mut st[desc],
            gate.wait_category,
            gate_wait_end - addr_ready,
        );
    }
    let gate_node = if gate_wait_end > addr_ready {
        graph.add(gate_wait_end, Some(addr_node), gate.wait_category)
    } else {
        addr_node
    };
    if gate.fully_covered && st[desc].stall_mag == 0 {
        // Forwarding can beat the ideal L1 bound: negative excess
        // on this descriptor charges to contract (benefit).
        st[desc].stall_cat = "lsq_contract_wait";
    }
    let (return_time, level, tag, return_node) = if gate.fully_covered {
        let node = graph.add(gate.gate_time, Some(gate_node), "isa.forward_chain");
        (gate.gate_time, Level::L1, Tag::Contract, node)
    } else {
        let r = comp.cache.access(AccessKind::Data, ea, gate.gate_time);
        let contract_wait = (gate.gate_time - addr_ready).max(0);
        let cache_wait = (r.return_time - gate.gate_time).max(0);
        let tag = if contract_wait > cache_wait {
            Tag::Contract
        } else {
            Tag::of_level(r.level)
        };
        if r.mshr_wait > 0 {
            consider_stall(&mut st[desc], r.mshr_category, r.mshr_wait);
        }
        if r.level_excess > 0 {
            let cat = match r.level {
                Level::L2 => "l1_miss_l2",
                _ => "l2_miss_dram",
            };
            consider_stall(&mut st[desc], cat, r.level_excess);
        }
        if r.bandwidth_excess > 0 {
            consider_stall(&mut st[desc], "cache_bandwidth", r.bandwidth_excess);
        }
        let mut node = gate_node;
        let mut t = gate.gate_time;
        if r.mshr_wait > 0 {
            t += r.mshr_wait;
            node = graph.add(t, Some(node), r.mshr_category);
        }
        t += comp.cache.l1_latency();
        node = graph.add(t, Some(node), "isa.load_l1_chain");
        if r.level_excess != 0 {
            t += r.level_excess;
            let cat = match r.level {
                Level::L2 => "l1_miss_l2",
                Level::Dram => "l2_miss_dram",
                Level::L1 => "l1_miss_l2",
            };
            node = graph.add(t, Some(node), cat);
        }
        if r.bandwidth_excess > 0 {
            t += r.bandwidth_excess;
            node = graph.add(t, Some(node), "cache_bandwidth");
        }
        if t != r.return_time {
            // Segment arithmetic guard (exotic profile latencies):
            // residual edge keeps the path telescoping exact.
            node = graph.add(r.return_time, Some(node), "cache_bandwidth");
        }
        (r.return_time, r.level, tag, node)
    };
    if let Some(p) = loads.get_mut(&desc) {
        p.resolved = true;
        p.ea = Some(ea);
        p.addr_ready = Some(addr_ready);
        p.return_time = return_time;
        p.level = level;
        p.start = gate.gate_time;
        p.start_node = gate_node;
    }
    st[desc].complete = Some(return_time);
    st[desc].ready = return_time;
    st[desc].complete_node = return_node;
    st[desc].ready_node = return_node;
    st[desc].tag = tag;
    let desc_cat = st[desc].stall_cat;
    comp.lsq
        .note_entry_complete_categorized(false, return_time, desc_cat);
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
                        let node = graph.add(
                            replay_complete,
                            Some(return_node),
                            "replay_waste",
                        );
                        st[w].complete_node = node;
                        st[w].ready_node = node;
                        let depth = st[w].spec_depth;
                        consider_stall(&mut st[w], "replay_waste", depth);
                    }
                }
            }
        }
    }
}


/// Ideal machine: pure dataflow critical path. Issue when operands
/// ready; latencies identical to the performance profile (issue
/// component latency per class, cache L1 latency for loads);
/// unlimited fetch/dispatch/issue/ROB/commit, L1 always hit,
/// MSHR/LSQ/contract removed, perfect prediction, remote reads
/// zero-latency. Returns (ideal cycles, breakdown by producer
/// class). Breakdown sums to ideal cycles exactly.
fn ideal_machine(
    trace: &Trace,
    comp: &Components,
    stats: &mut BTreeMap<String, i64>,
) -> (i64, BTreeMap<String, i64>, Vec<Cycle>) {
    let n = trace.records.len();
    let l1 = comp.cache.l1_latency();
    let mut ready: Vec<Cycle> = vec![0; n];
    let mut complete: Vec<Cycle> = vec![0; n];
    let mut pred: Vec<Option<usize>> = vec![None; n];
    let mut dur: Vec<Cycle> = vec![0; n];
    let mut cat: Vec<&'static str> = vec!["isa.other"; n];
    let mut unresolved = 0i64;
    for rec in &trace.records {
        let seq = rec.seq as usize;
        if rec.is_event() {
            continue;
        }
        // Binding producer (max ideal ready).
        let mut issue: Cycle = 0;
        let mut bind: Option<usize> = None;
        for s in 0..(rec.nsrc as usize).min(4) {
            let prod = rec.src_prod[s];
            if prod < 0 || prod as usize >= n {
                continue;
            }
            let prod = prod as usize;
            if ready[prod] >= issue {
                issue = ready[prod];
                bind = Some(prod);
            }
        }
        if rec.is_load_desc() {
            let reuse = (rec.aux >> 15) & 0x1 != 0;
            let kind = (rec.aux >> 7) & 0x3;
            if reuse {
                complete[seq] = issue + l1;
                ready[seq] = complete[seq];
                pred[seq] = bind;
                dur[seq] = l1;
                cat[seq] = "isa.load_l1_chain";
            } else if kind == 3 {
                complete[seq] = issue;
                ready[seq] = issue;
                pred[seq] = bind;
                cat[seq] = "isa.descriptor_phase";
            } else {
                // Placeholder until address phase; consumers in
                // program order after the phase see the update.
                ready[seq] = issue + l1;
                complete[seq] = ready[seq];
                pred[seq] = bind;
                dur[seq] = l1;
                cat[seq] = "isa.load_l1_chain";
            }
            continue;
        }
        if rec.is_store_desc() {
            complete[seq] = issue;
            ready[seq] = issue;
            pred[seq] = bind;
            cat[seq] = "isa.descriptor_phase";
            continue;
        }
        if rec.class == cls::PAD {
            complete[seq] = issue;
            ready[seq] = issue;
            pred[seq] = bind;
            cat[seq] = "isa.descriptor_phase";
            continue;
        }
        let mut latency = comp.issue.latency(rec.class);
        let mut c = isa_category(rec);
        if rec.flags & F_TRAP != 0 {
            latency += comp.core.trap_penalty;
            c = "isa.trap_serialization";
        }
        complete[seq] = issue + latency;
        ready[seq] = complete[seq];
        pred[seq] = bind;
        dur[seq] = latency;
        cat[seq] = c;
        // Phase writes complete their descriptor in the ideal
        // machine: load result = phase + L1 latency; store =
        // latest phase.
        if let Some((hand, _)) = rec.phase_dst() {
            let desc = rec.desc_seq;
            if desc >= 0 && (desc as usize) < n {
                let desc = desc as usize;
                let drec = &trace.records[desc];
                if hand == 13 && drec.is_load_desc() {
                    let kind = (drec.aux >> 7) & 0x3;
                    if kind == 3 {
                        complete[desc] = complete[seq];
                        ready[desc] = complete[seq];
                        pred[desc] = Some(seq);
                        dur[desc] = 0;
                        cat[desc] = "isa.descriptor_phase";
                    } else {
                        complete[desc] = complete[seq] + l1;
                        ready[desc] = complete[desc];
                        pred[desc] = Some(seq);
                        dur[desc] = l1;
                        cat[desc] = "isa.load_l1_chain";
                    }
                } else if (hand == 14 || hand == 15) && drec.is_store_desc() {
                    if complete[seq] >= complete[desc] {
                        complete[desc] = complete[seq];
                        ready[desc] = complete[seq];
                        pred[desc] = Some(seq);
                        dur[desc] = 0;
                        cat[desc] = "isa.descriptor_phase";
                    }
                }
            }
        }
    }
    let (mut best_seq, mut best) = (0usize, 0 as Cycle);
    for rec in &trace.records {
        if rec.is_event() {
            continue;
        }
        let seq = rec.seq as usize;
        if complete[seq] >= best {
            best = complete[seq];
            best_seq = seq;
        }
    }
    let ideal_cycles = if trace.instructions == 0 { 0 } else { best + 1 };
    let mut breakdown: BTreeMap<String, i64> = BTreeMap::new();
    for c in ISA_CATEGORIES {
        breakdown.insert(c.to_string(), 0);
    }
    if trace.instructions > 0 {
        *breakdown.get_mut("terminal_commit").unwrap() += 1;
        let mut cur = Some(best_seq);
        let mut guard = 0usize;
        while let Some(seq) = cur {
            let key = cat[seq].strip_prefix("isa.").unwrap_or("other");
            *breakdown.entry(key.to_string()).or_insert(0) += dur[seq];
            cur = pred[seq];
            guard += 1;
            if guard > n + 1 {
                unresolved += 1;
                break;
            }
        }
        // Exactness guard for placeholder paths (consumer before
        // address phase): residual lands in `other`, counted.
        let sum: i64 = breakdown.values().sum();
        if sum != ideal_cycles {
            *breakdown.get_mut("other").unwrap() += ideal_cycles - sum;
            unresolved += 1;
        }
    }
    if unresolved > 0 {
        *stats.entry("ideal.unresolved_paths".to_string()).or_insert(0) += unresolved;
    }
    (ideal_cycles, breakdown, complete)
}

