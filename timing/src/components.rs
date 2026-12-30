//! Extensible component framework (user direction 2026-12-22:
//! plugin a different component or leave the default).
//!
//! Each major structure is a component behind a trait. The RIO core
//! talks only to traits: occupancy, ready-time contribution, latency
//! and event hooks. A profile selects an implementation by name plus
//! parameters per component; an omitted component takes the shipped
//! default. New implementations register by name in `build` below.
//!
//! The interface is timing-only: records and times in, ready-times
//! and occupancy out. A component cannot alter functional semantics,
//! so comparisons across plugins stay apples-to-apples. Later
//! Ratchet detailed blocks swap in behind the same traits
//! (timing-model.md §5, oracle hookup).

use crate::profile::Profile;
use crate::trace::Record;
use std::collections::HashMap;

pub type Cycle = i64;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum AccessKind {
    Instr,
    Data,
    Prefetch,
}

/// Which level satisfied an access (for CPI-stack attribution).
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Level {
    L1,
    L2,
    Dram,
}

#[derive(Clone, Copy, Debug)]
pub struct AccessResult {
    pub return_time: Cycle,
    pub level: Level,
    pub useful_prefetch: bool,
    /// Stall-counter breakdown (binding-constraint attribution):
    /// wait for an MSHR slot before the miss could start, excess
    /// latency of the satisfying level over L1, and bandwidth
    /// queueing beyond the level latency. Segments sum with the
    /// L1 latency to return_time - access_time.
    pub mshr_wait: Cycle,
    pub mshr_category: &'static str,
    pub level_excess: Cycle,
    pub bandwidth_excess: Cycle,
}

impl AccessResult {
    fn simple(return_time: Cycle, level: Level, useful_prefetch: bool) -> Self {
        AccessResult { return_time, level, useful_prefetch, mshr_wait: 0,
            mshr_category: "mshr_capacity", level_excess: 0, bandwidth_excess: 0 }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum FuClass {
    Int,
    Fp,
    Branch,
    Mem,
    Sys,
}

pub type Stats = Vec<(String, i64)>;

fn stat(name: &str, v: i64) -> (String, i64) {
    (name.to_string(), v)
}

/// Width resource: `width` slots, each busy for 1 cycle per use.
/// Reservation order is program order (RIO priority).
#[derive(Clone, Debug)]
pub struct WidthResource {
    slots: Vec<(Cycle, &'static str)>,
}

impl WidthResource {
    pub fn new(width: usize) -> Self {
        WidthResource {
            slots: vec![(Cycle::MIN / 4, "structural"); width.max(1)],
        }
    }
    pub fn reserve(&mut self, earliest: Cycle) -> Cycle {
        self.reserve_categorized(earliest, "structural").0
    }
    /// Reserve, tagging the slot with the owner's stall category.
    /// Returns (time, binding category): if a previous owner's
    /// occupancy bound the reservation, that owner's category is
    /// the binding constraint (stall-counter attribution).
    pub fn reserve_categorized(
        &mut self,
        earliest: Cycle,
        owner_category: &'static str,
    ) -> (Cycle, &'static str) {
        let (i, &(free, owner)) = self
            .slots
            .iter()
            .enumerate()
            .min_by_key(|(_, &(t, _))| t)
            .unwrap();
        let t = earliest.max(free);
        let binding = if free > earliest { owner } else { owner_category };
        self.slots[i] = (t + 1, owner_category);
        (t, binding)
    }
    /// Hold a slot (MSHR / LSQ entry) until `release`. Returns
    /// (start time, slot id). The slot is unavailable to later
    /// reservations until released with its completion time, so
    /// occupancy is exact given completion times.
    pub fn reserve_hold(&mut self, earliest: Cycle) -> (Cycle, usize) {
        let (t, slot, _) = self.reserve_hold_categorized(earliest, "structural");
        (t, slot)
    }
    /// Hold variant with owner category; also returns the binding
    /// category if a previous holder's occupancy delayed the start.
    pub fn reserve_hold_categorized(
        &mut self,
        earliest: Cycle,
        owner_category: &'static str,
    ) -> (Cycle, usize, &'static str) {
        let (i, &(free, owner)) = self
            .slots
            .iter()
            .enumerate()
            .min_by_key(|(_, &(t, _))| t)
            .unwrap();
        let t = earliest.max(free);
        let binding = if free > earliest { owner } else { owner_category };
        self.slots[i] = (Cycle::MAX / 4, owner_category);
        (t, i, binding)
    }
    pub fn release(&mut self, slot: usize, until: Cycle) {
        self.slots[slot].0 = until;
    }
    /// Release with the holder's root-cause stall category: a
    /// later reservation delayed by this slot charges that root
    /// cause, not the queue where the wait manifested.
    pub fn release_categorized(&mut self, slot: usize, until: Cycle, cat: &'static str) {
        self.slots[slot] = (until, cat);
    }
}

/// Token-bucket bandwidth: `bytes_per_cycle` sustained; returns the
/// time a transfer of `bytes` starting no earlier than `earliest`
/// completes its bandwidth occupancy.
#[derive(Clone, Debug)]
pub struct TokenBucket {
    bytes_per_cycle: i64,
    next_free: Cycle,
    credit: i64, // leftover bytes of the current cycle slot
    last_owner: &'static str,
}

impl TokenBucket {
    pub fn new(bytes_per_cycle: i64) -> Self {
        TokenBucket {
            bytes_per_cycle: bytes_per_cycle.max(1),
            next_free: 0,
            credit: 0,
            last_owner: "cache_bandwidth",
        }
    }
    pub fn transfer(&mut self, earliest: Cycle, bytes: i64) -> Cycle {
        self.transfer_categorized(earliest, bytes, "cache_bandwidth").0
    }
    pub fn transfer_categorized(
        &mut self,
        earliest: Cycle,
        bytes: i64,
        owner_category: &'static str,
    ) -> (Cycle, &'static str) {
        let binding = if self.next_free > earliest {
            self.last_owner
        } else {
            owner_category
        };
        self.last_owner = owner_category;
        let start = earliest.max(self.next_free);
        if start > self.next_free {
            self.credit = 0;
        }
        let mut remaining = bytes - self.credit;
        let mut t = start;
        if remaining > 0 {
            let cycles = (remaining + self.bytes_per_cycle - 1) / self.bytes_per_cycle;
            t = start + cycles;
            self.credit = cycles * self.bytes_per_cycle - remaining;
            remaining = 0;
        } else {
            self.credit = -remaining;
        }
        let _ = remaining;
        self.next_free = t;
        (t, binding)
    }
}

// ------------------------------------------------------------------
// Traits: one per major structure.

pub trait Fetch {
    /// Time this instruction is available to dispatch. `earliest` is
    /// the previous instruction's fetch time (sequential stream).
    /// Returns (ready, icache level if a line access happened).
    fn fetch_ready(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        earliest: Cycle,
    ) -> (Cycle, Option<Level>);
    /// Fetch redirect after a misprediction resolved at `at`.
    fn redirect(&mut self, at: Cycle, penalty: Cycle);
    fn stats(&self) -> Stats;
    /// Stall category this component charges when it binds.
    fn stall_category(&self) -> &'static str {
        "fetch_width"
    }
    /// fetch_ready plus the binding stall category.
    fn fetch_ready_detailed(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        earliest: Cycle,
    ) -> (Cycle, Option<Level>, &'static str) {
        let (t, level) = self.fetch_ready(rec, cache, earliest);
        let cat = match level {
            Some(Level::L2) => "l1_miss_l2",
            Some(Level::Dram) => "l2_miss_dram",
            _ => self.stall_category(),
        };
        (t, level, cat)
    }
}

pub trait Predictor {
    /// Predict a branch; returns true on misprediction (direction or
    /// taken-target/BTB miss). Updates predictor state with the
    /// architectural outcome from the trace.
    fn predict(&mut self, pc: u64, taken: bool, target: u64) -> bool;
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "branch_mispredict"
    }
}

pub trait CacheHierarchy {
    fn access(&mut self, kind: AccessKind, addr: u64, time: Cycle) -> AccessResult;
    /// Lower-priority fill (stream / kind=3). Returns fill return
    /// time; never delays demand except through shared MSHR/bandwidth.
    fn prefetch(&mut self, addr: u64, time: Cycle) -> Cycle;
    fn l1_latency(&self) -> Cycle;
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "l1_miss_l2"
    }
}

pub trait Prefetcher {
    fn on_config(&mut self, rec: &Record);
    fn on_trigger(
        &mut self,
        stream_id: i64,
        ea: u64,
        time: Cycle,
        cache: &mut dyn CacheHierarchy,
    );
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "prefetch_contention"
    }
}

/// Load contract gate input (LSQ hands, timing-model.md §2.7).
#[derive(Clone, Copy, Debug)]
pub struct LoadGateQuery {
    pub ea: u64,
    pub size: i64,
    pub mode: i64, // 0 none, 1 unknown, 2 guaranteed, 3 chained
    pub dep: i64,
    pub anchor: i64, // STA frontier snapshot (store position)
    pub addr_ready: Cycle,
}

#[derive(Clone, Copy, Debug)]
pub struct GateResult {
    /// Earliest time the load may resolve (cache access / forward).
    pub gate_time: Cycle,
    pub walk_steps: i64,
    /// All bytes forwarded from the named/walked store(s): no cache
    /// access needed; result ready = gate_time + forward latency
    /// (already included in gate_time by the component).
    pub fully_covered: bool,
    /// Forwarding latency included in gate_time when fully
    /// covered (fixed-latency segment, not contract wait).
    pub forward_included: Cycle,
    /// Stall category for the gate wait portion.
    pub wait_category: &'static str,
}

impl GateResult {
    pub fn simple(gate_time: Cycle, walk_steps: i64, fully_covered: bool) -> Self {
        GateResult {
            gate_time,
            walk_steps,
            fully_covered,
            forward_included: 0,
            wait_category: "lsq_contract_wait",
        }
    }
}

pub trait LsqGate {
    /// Descriptor allocation occupancy: earliest dispatch time given
    /// entry capacity. `is_store` selects STA vs LDA pool; PAD null
    /// entries also allocate. Completion frees the entry.
    fn alloc(&mut self, is_store: bool, earliest: Cycle) -> Cycle;
    fn note_entry_complete(&mut self, is_store: bool, complete: Cycle);
    fn note_store_phase(&mut self, pos: i64, hand: u32, ea: u64, size: i64, ready: Cycle);
    fn note_store_commit(&mut self, pos: i64, commit: Cycle);
    fn note_store_class(&mut self, pos: i64, class: i64);
    /// PAD14 null pair at a store position: occupies the position,
    /// produces no bytes (guaranteed naming it = non-producer).
    fn note_null_store(&mut self, pos: i64, ready: Cycle);
    fn load_gate(&mut self, q: &LoadGateQuery) -> GateResult;
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "lsq_contract_wait"
    }
    /// alloc plus binding stall category (capacity pool).
    fn alloc_detailed(&mut self, is_store: bool, earliest: Cycle) -> (Cycle, &'static str) {
        (self.alloc(is_store, earliest), "lsq_capacity")
    }
    fn note_entry_complete_categorized(
        &mut self,
        is_store: bool,
        complete: Cycle,
        _cat: &'static str,
    ) {
        self.note_entry_complete(is_store, complete)
    }
}

pub trait IssueComplex {
    /// Fiber-head issue slot on a lane.
    fn reserve_head(&mut self, lane: u8, earliest: Cycle) -> Cycle;
    /// FU throughput slot for a class on a lane.
    fn reserve_fu(&mut self, lane: u8, fu: FuClass, earliest: Cycle) -> Cycle;
    /// Charge one wasted issue slot (speculative replay cone).
    fn charge_replay(&mut self, lane: u8, at: Cycle);
    /// Result latency for an instruction class (cycles issue->ready).
    fn latency(&self, class: u16) -> Cycle;
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "fiber_head_width"
    }
    fn reserve_head_detailed(&mut self, lane: u8, earliest: Cycle) -> (Cycle, &'static str) {
        (self.reserve_head(lane, earliest), "fiber_head_width")
    }
    fn reserve_fu_detailed(
        &mut self,
        lane: u8,
        fu: FuClass,
        earliest: Cycle,
    ) -> (Cycle, &'static str) {
        (self.reserve_fu(lane, fu, earliest), "fu_contention")
    }
    /// Owner-category variants: the slot records the reserving
    /// instruction's root-cause stall category, so a later
    /// reservation delayed by this slot charges that root cause
    /// (queueing manifestation vs root cause). Sustained width
    /// bounds propagate their own category through owners whose
    /// binding stall was the width itself.
    fn reserve_head_owner(
        &mut self,
        lane: u8,
        earliest: Cycle,
        _owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.reserve_head_detailed(lane, earliest)
    }
    fn reserve_fu_owner(
        &mut self,
        lane: u8,
        fu: FuClass,
        earliest: Cycle,
        _owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.reserve_fu_detailed(lane, fu, earliest)
    }
}

/// Remote-read breakdown: port slot time, then fixed latency.
#[derive(Clone, Copy, Debug)]
pub struct RemoteDetail {
    pub ready: Cycle,
    pub port_time: Cycle,
    pub latency: Cycle,
    pub port_category: &'static str,
}

pub trait Interlane {
    /// Remote hand-0 read: producer ready -> operand ready here.
    fn remote_ready(&mut self, producer_ready: Cycle, earliest: Cycle) -> Cycle;
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "remote_latency"
    }
    fn remote_ready_detailed(
        &mut self,
        producer_ready: Cycle,
        earliest: Cycle,
    ) -> RemoteDetail {
        let ready = self.remote_ready(producer_ready, earliest);
        RemoteDetail {
            ready,
            port_time: ready,
            latency: 0,
            port_category: "remote_ports",
        }
    }
}

pub trait RobCommit {
    /// Dispatch time given fetch readiness and the commit time of
    /// the instruction `rob_entries` older (window constraint).
    fn dispatch(&mut self, earliest: Cycle, rob_free: Option<Cycle>) -> Cycle;
    fn commit(&mut self, complete: Cycle) -> Cycle;
    fn rob_entries(&self) -> usize;
    fn stats(&self) -> Stats;
    fn stall_category(&self) -> &'static str {
        "rob_window"
    }
    fn dispatch_detailed(
        &mut self,
        earliest: Cycle,
        rob_free: Option<Cycle>,
    ) -> (Cycle, &'static str) {
        let t = self.dispatch(earliest, rob_free);
        let cat = if rob_free.map_or(false, |f| f >= t && f > earliest) {
            "rob_window"
        } else {
            "dispatch_width"
        };
        (t, cat)
    }
    fn commit_detailed(&mut self, complete: Cycle) -> (Cycle, &'static str) {
        (self.commit(complete), "commit_width")
    }
    fn dispatch_owner(
        &mut self,
        earliest: Cycle,
        rob_free: Option<Cycle>,
        _owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.dispatch_detailed(earliest, rob_free)
    }
    fn commit_owner(
        &mut self,
        complete: Cycle,
        _owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.commit_detailed(complete)
    }
}

/// The assembled machine: one boxed component per structure.
pub struct Components {
    pub fetch: Box<dyn Fetch>,
    pub predictor: Box<dyn Predictor>,
    pub cache: Box<dyn CacheHierarchy>,
    pub prefetcher: Box<dyn Prefetcher>,
    pub lsq: Box<dyn LsqGate>,
    pub issue: Box<dyn IssueComplex>,
    pub interlane: Box<dyn Interlane>,
    pub rob: Box<dyn RobCommit>,
    /// Scalar core parameters that are not a structure of their own.
    pub core: CoreParams,
}

#[derive(Clone, Debug)]
pub struct CoreParams {
    pub mispredict_penalty: Cycle,
    pub mispredict_drain_cap: Cycle,
    pub promote_latency: Cycle,
    pub chain_cadence: Cycle,
    pub speculative_issue: bool,
    pub trap_penalty: Cycle,
    pub checkpoint_cap: usize,
    pub fiber_fifo_depth: usize,
}

impl Default for CoreParams {
    fn default() -> Self {
        CoreParams {
            mispredict_penalty: 12,
            mispredict_drain_cap: 8,
            promote_latency: 1,
            chain_cadence: 1,
            speculative_issue: true,
            trap_penalty: 20,
            checkpoint_cap: 32,
            fiber_fifo_depth: 16,
        }
    }
}

/// Accepted profile keys per component (typo guard, ruling 7).
pub const KNOWN_KEYS: &[(&str, &[&str])] = &[
    (
        "core",
        &[
            "mispredict_penalty",
            "mispredict_drain_cap",
            "promote_latency",
            "chain_cadence",
            "speculative_issue",
            "trap_penalty",
            "checkpoint_cap",
            "fiber_fifo_depth",
        ],
    ),
    (
        "fetch",
        &[
            "bytes_per_cycle",
            "insn_per_cycle",
            "fetch_latency",
            "line_bytes",
            "chunk_insns",
            "chunk_delivery_insns",
            "chunk_header_slots",
            "chunk_exit_penalty",
            "chunk_cache_entries",
            "chunk_metadata",
            "branches_per_chunk",
        ],
    ),
    ("predictor", &["history_bits", "btb_entries", "pc_shift"]),
    (
        "cache",
        &[
            "line_bytes",
            "l1i_line_bytes",
            "l1i_kb",
            "l1i_ways",
            "l1d_kb",
            "l1d_ways",
            "l2_kb",
            "l2_ways",
            "l1_latency",
            "l2_latency",
            "dram_latency",
            "l1_mshr",
            "l2_mshr",
            "prefetch_mshr",
            "dram_bytes_per_cycle",
            "l2_bytes_per_cycle",
            "fixed_latency",
        ],
    ),
    ("prefetcher", &["degree"]),
    (
        "lsq",
        &[
            "lda_entries",
            "sta_entries",
            "walk_step_latency",
            "forward_latency",
        ],
    ),
    (
        "issue",
        &[
            "head_width_lane",
            "fu_int",
            "fu_fp",
            "fu_branch",
            "fu_mem",
            "fu_sys",
            "alu_latency",
            "fp_latency",
            "branch_latency",
            "sys_latency",
            "li_latency",
        ],
    ),
    ("interlane", &["remote_latency", "remote_ports"]),
    ("rob", &["rob_entries", "dispatch_width", "commit_width"]),
];

/// Registry: build components from a profile. Unknown implementation
/// names are an error listing what is registered.
pub fn build(profile: &Profile) -> Result<Components, String> {
    profile.check_keys(KNOWN_KEYS)?;
    let fetch: Box<dyn Fetch> = match profile.impl_name("fetch", "width") {
        "width" => Box::new(WidthFetch::new(profile)),
        "ideal" => Box::new(IdealFetch::default()),
        "packet" => Box::new(PacketFetch {
            st: PacketState::new(profile),
            layout: false,
        }),
        "layout" => Box::new(PacketFetch {
            st: PacketState::new(profile),
            layout: true,
        }),
        "trace-chunk" => Box::new(TraceChunkFetch::new(profile)),
        other => {
            return Err(unknown(
                "fetch",
                other,
                &["width", "ideal", "packet", "layout", "trace-chunk"],
            ))
        }
    };
    let predictor: Box<dyn Predictor> = match profile.impl_name("predictor", "gshare") {
        "gshare" => Box::new(Gshare::new(profile)),
        "ideal" => Box::new(IdealPredictor::default()),
        "static-not-taken" => Box::new(StaticNotTaken::default()),
        other => {
            return Err(unknown(
                "predictor",
                other,
                &["gshare", "ideal", "static-not-taken"],
            ))
        }
    };
    let cache: Box<dyn CacheHierarchy> = match profile.impl_name("cache", "exact-tags") {
        "exact-tags" => Box::new(ExactTags::new(profile)),
        "fixed-latency" => Box::new(FixedLatencyCache::new(profile)),
        other => return Err(unknown("cache", other, &["exact-tags", "fixed-latency"])),
    };
    let prefetcher: Box<dyn Prefetcher> = match profile.impl_name("prefetcher", "streams") {
        "streams" => Box::new(StreamPrefetcher::new(profile)),
        "off" => Box::new(OffPrefetcher::default()),
        other => return Err(unknown("prefetcher", other, &["streams", "off"])),
    };
    let lsq: Box<dyn LsqGate> = match profile.impl_name("lsq", "contract") {
        "contract" => Box::new(ContractLsq::new(profile)),
        "ideal" => Box::new(IdealLsq::default()),
        other => return Err(unknown("lsq", other, &["contract", "ideal"])),
    };
    let issue: Box<dyn IssueComplex> = match profile.impl_name("issue", "fiber-heads") {
        "fiber-heads" => Box::new(FiberHeads::new(profile)),
        "unbounded" => Box::new(UnboundedIssue::new(profile)),
        other => return Err(unknown("issue", other, &["fiber-heads", "unbounded"])),
    };
    let interlane: Box<dyn Interlane> = match profile.impl_name("interlane", "latency-ports") {
        "latency-ports" => Box::new(LatencyPorts::new(profile)),
        "ideal" => Box::new(IdealInterlane::default()),
        other => return Err(unknown("interlane", other, &["latency-ports", "ideal"])),
    };
    let rob: Box<dyn RobCommit> = match profile.impl_name("rob", "window") {
        "window" => Box::new(WindowRob::new(profile)),
        "unbounded" => Box::new(UnboundedRob::default()),
        other => return Err(unknown("rob", other, &["window", "unbounded"])),
    };
    let d = CoreParams::default();
    let core = CoreParams {
        mispredict_penalty: profile.int("core", "mispredict_penalty", d.mispredict_penalty),
        mispredict_drain_cap: profile.int(
            "core",
            "mispredict_drain_cap",
            d.mispredict_drain_cap,
        ),
        promote_latency: profile.int("core", "promote_latency", d.promote_latency),
        chain_cadence: profile.int("core", "chain_cadence", d.chain_cadence),
        speculative_issue: profile.bool("core", "speculative_issue", d.speculative_issue),
        trap_penalty: profile.int("core", "trap_penalty", d.trap_penalty),
        checkpoint_cap: profile.int("core", "checkpoint_cap", d.checkpoint_cap as i64) as usize,
        fiber_fifo_depth: profile.int("core", "fiber_fifo_depth", d.fiber_fifo_depth as i64)
            as usize,
    };
    Ok(Components {
        fetch,
        predictor,
        cache,
        prefetcher,
        lsq,
        issue,
        interlane,
        rob,
        core,
    })
}

fn unknown(comp: &str, name: &str, registered: &[&str]) -> String {
    format!(
        "profile: unknown {comp} impl {name:?} (registered: {})",
        registered.join(", ")
    )
}

// ------------------------------------------------------------------
// Fetch

#[derive(Default)]
struct IdealFetch {
    fetched: i64,
}
impl Fetch for IdealFetch {
    fn fetch_ready(
        &mut self,
        _rec: &Record,
        _cache: &mut dyn CacheHierarchy,
        earliest: Cycle,
    ) -> (Cycle, Option<Level>) {
        self.fetched += 1;
        (earliest, None)
    }
    fn redirect(&mut self, _at: Cycle, _penalty: Cycle) {}
    fn stats(&self) -> Stats {
        vec![stat("fetch.fetched", self.fetched)]
    }
}

struct WidthFetch {
    insn_res: WidthResource,
    bytes_per_cycle: i64,
    byte_bucket: TokenBucket,
    fetch_latency: Cycle,
    line_bytes: u64,
    last_line: Option<u64>,
    redirect_floor: Cycle,
    last_start: Cycle,
    fetched: i64,
    icache_accesses: i64,
    redirects: i64,
}

impl WidthFetch {
    fn new(p: &Profile) -> Self {
        let bpc = p.int("fetch", "bytes_per_cycle", 16);
        WidthFetch {
            insn_res: WidthResource::new(p.int("fetch", "insn_per_cycle", 4) as usize),
            bytes_per_cycle: bpc,
            byte_bucket: TokenBucket::new(bpc),
            fetch_latency: p.int("fetch", "fetch_latency", 2),
            line_bytes: p.int("fetch", "line_bytes", 64) as u64,
            last_line: None,
            redirect_floor: 0,
            last_start: Cycle::MIN / 4,
            fetched: 0,
            icache_accesses: 0,
            redirects: 0,
        }
    }
}

impl Fetch for WidthFetch {
    fn fetch_ready(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        earliest: Cycle,
    ) -> (Cycle, Option<Level>) {
        self.fetched += 1;
        let start0 = earliest.max(self.redirect_floor);
        let start = self.insn_res.reserve(start0);
        self.last_start = start;
        // Byte bandwidth: instruction bytes occupy fetch bandwidth.
        let _ = self.bytes_per_cycle;
        let byte_done = self.byte_bucket.transfer(start, rec.len.max(2) as i64);
        let start = start.max(byte_done - 1);
        let line = rec.pc / self.line_bytes.max(1);
        if self.last_line != Some(line) {
            self.last_line = Some(line);
            self.icache_accesses += 1;
            let r = cache.access(AccessKind::Instr, rec.pc, start);
            if r.level == Level::L1 {
                (start + self.fetch_latency, Some(Level::L1))
            } else {
                (r.return_time.max(start + self.fetch_latency), Some(r.level))
            }
        } else {
            (start + self.fetch_latency, None)
        }
    }
    fn redirect(&mut self, at: Cycle, penalty: Cycle) {
        self.redirects += 1;
        self.redirect_floor = self.redirect_floor.max(at + penalty);
        self.last_line = None;
    }
    fn stats(&self) -> Stats {
        vec![
            stat("fetch.fetched", self.fetched),
            stat("fetch.icache_accesses", self.icache_accesses),
            stat("fetch.redirects", self.redirects),
        ]
    }
    fn fetch_ready_detailed(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        earliest: Cycle,
    ) -> (Cycle, Option<Level>, &'static str) {
        // Redirect binds only the first fetch whose start it
        // actually pushes out; later fetches are width-bound.
        let redirect_bound =
            self.redirect_floor > earliest && self.redirect_floor > self.last_start;
        let (t, level) = self.fetch_ready(rec, cache, earliest);
        let cat = if redirect_bound {
            "branch_mispredict"
        } else {
            match level {
                Some(Level::L2) => "l1_miss_l2",
                Some(Level::Dram) => "l2_miss_dram",
                _ => "fetch_width",
            }
        };
        (t, level, cat)
    }
}


// ------------------------------------------------------------------
// Packet / layout / trace-chunk fetch (trace-chunks.md variant A
// prototype). The shipped WidthFetch has no fetch packets: width
// resource + byte token bucket, taken branches do not truncate.
// Pricing trace chunks needs the truncation they remove, so:
//   packet      realistic no-chunk baseline: <=insn_per_cycle and
//               <=bytes_per_cycle per packet, packet ends after a
//               taken branch, next packet next cycle.
//   layout      software trace cache baseline: hot path laid
//               contiguous, direct taken branches do not truncate
//               the packet; call/indirect/return still do.
//   trace-chunk variant A: compiler-laid chunk simulated from the
//               dynamic stream. First execution of an entry PC
//               builds the chunk template (cold, packet-paced);
//               re-entry delivers the whole entry at
//               chunk_delivery_insns/cycle across embedded direct
//               branches, branch outcomes verified by PC sequence
//               match; mismatch exits with chunk_exit_penalty and
//               falls back to packet fetch. Call/indirect/return
//               (JMP48 taken) are chunk exit points: chunk ends
//               before them. Header charged chunk_header_slots
//               instruction-equivalents of entry delivery.
//               chunk_metadata is recorded only: its priced form
//               (promote_latency removal) is a core delta paired
//               by the sweep, stated in trace-chunks.md.

fn is_exit_class(rec: &Record) -> bool {
    // Call / indirect-or-return jump / trap: chunk exit points.
    matches!(
        rec.class,
        crate::trace::cls::CALL32 | crate::trace::cls::CALLX | crate::trace::cls::JMP48
    ) && rec.taken()
        || rec.flags & crate::trace::F_TRAP != 0
}

fn is_conditional(rec: &Record) -> bool {
    matches!(
        rec.class,
        crate::trace::cls::BRS | crate::trace::cls::BR32 | crate::trace::cls::BRCMP
    )
}

struct PacketState {
    insn_per_cycle: i64,
    bytes_per_cycle: i64,
    fetch_latency: Cycle,
    line_bytes: u64,
    packet_start: Cycle,
    packet_insns: i64,
    packet_bytes: i64,
    packet_open: bool,
    packet_ready: Cycle,
    last_line: Option<u64>,
    redirect_floor: Cycle,
    fetched: i64,
    packets: i64,
    trunc_taken: i64,
    icache_accesses: i64,
    redirects: i64,
}

impl PacketState {
    fn new(p: &Profile) -> Self {
        PacketState {
            insn_per_cycle: p.int("fetch", "insn_per_cycle", 4).max(1),
            bytes_per_cycle: p.int("fetch", "bytes_per_cycle", 16).max(1),
            fetch_latency: p.int("fetch", "fetch_latency", 2),
            line_bytes: p.int("fetch", "line_bytes", 64).max(1) as u64,
            packet_start: Cycle::MIN / 4,
            packet_insns: 0,
            packet_bytes: 0,
            packet_open: false,
            packet_ready: 0,
            last_line: None,
            redirect_floor: 0,
            fetched: 0,
            packets: 0,
            trunc_taken: 0,
            icache_accesses: 0,
            redirects: 0,
        }
    }

    /// Packet-paced fetch of one record. `truncate_taken`: packet
    /// ends after any taken branch (packet baseline) vs only after
    /// exit-class transfers (layout baseline).
    fn fetch_one(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        truncate_taken: bool,
    ) -> (Cycle, Option<Level>) {
        self.fetched += 1;
        let len = rec.len.max(2) as i64;
        if !self.packet_open
            || self.packet_insns >= self.insn_per_cycle
            || (self.packet_insns > 0 && self.packet_bytes + len > self.bytes_per_cycle)
        {
            let prev = if self.packets > 0 {
                self.packet_start + 1
            } else {
                0
            };
            self.packet_start = prev.max(self.redirect_floor);
            self.packet_insns = 0;
            self.packet_bytes = 0;
            self.packet_open = true;
            self.packets += 1;
            self.packet_ready = self.packet_start + self.fetch_latency;
        }
        let mut level = None;
        let line = rec.pc / self.line_bytes;
        if self.last_line != Some(line) {
            self.last_line = Some(line);
            self.icache_accesses += 1;
            let r = cache.access(AccessKind::Instr, rec.pc, self.packet_start);
            level = Some(r.level);
            if r.level != Level::L1 {
                self.packet_ready = self.packet_ready.max(r.return_time);
            }
        }
        self.packet_insns += 1;
        self.packet_bytes += len;
        let ready = self.packet_ready;
        if (truncate_taken && rec.is_branch() && rec.taken()) || is_exit_class(rec) {
            if rec.is_branch() && rec.taken() {
                self.trunc_taken += 1;
            }
            self.packet_open = false;
        }
        (ready, level)
    }

    fn redirect(&mut self, at: Cycle, penalty: Cycle) {
        self.redirects += 1;
        self.redirect_floor = self.redirect_floor.max(at + penalty);
        self.packet_open = false;
        self.last_line = None;
    }

    fn stats(&self) -> Stats {
        vec![
            stat("fetch.fetched", self.fetched),
            stat("fetch.packets", self.packets),
            stat(
                "fetch.avg_packet_fill_x100",
                if self.packets > 0 {
                    self.fetched * 100 / self.packets
                } else {
                    0
                },
            ),
            stat("fetch.trunc_taken", self.trunc_taken),
            stat("fetch.icache_accesses", self.icache_accesses),
            stat("fetch.redirects", self.redirects),
        ]
    }
}

struct PacketFetch {
    st: PacketState,
    layout: bool,
}

impl Fetch for PacketFetch {
    fn fetch_ready(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        _earliest: Cycle,
    ) -> (Cycle, Option<Level>) {
        self.st.fetch_one(rec, cache, !self.layout)
    }
    fn redirect(&mut self, at: Cycle, penalty: Cycle) {
        self.st.redirect(at, penalty)
    }
    fn stats(&self) -> Stats {
        self.st.stats()
    }
}

#[derive(Clone, Copy, PartialEq)]
enum ChunkMode {
    Idle,
    Building,
    InChunk,
}

struct TraceChunkFetch {
    st: PacketState,
    chunk_insns: i64,
    delivery: i64,
    header_slots: i64,
    exit_penalty: Cycle,
    cache_entries: usize,
    metadata: bool,
    branches_per_chunk: i64,
    templates: std::collections::HashMap<u64, Vec<u64>>,
    template_order: std::collections::VecDeque<u64>,
    distinct_pcs: std::collections::HashSet<u64>,
    mode: ChunkMode,
    build_entry: u64,
    build_pcs: Vec<u64>,
    build_branches: i64,
    cur_entry: u64,
    cur_pos: usize,
    cur_len: usize,
    entry_start: Cycle,
    entry_ready: Cycle,
    fetch_busy_until: Cycle,
    opportunities: i64,
    hits: i64,
    builds: i64,
    mismatch_exits: i64,
    aborted: i64,
    chunk_insns_delivered: i64,
    chunk_entries_done: i64,
    delivered_len_sum: i64,
}

impl TraceChunkFetch {
    fn new(p: &Profile) -> Self {
        TraceChunkFetch {
            st: PacketState::new(p),
            chunk_insns: p.int("fetch", "chunk_insns", 16).max(1),
            delivery: p.int("fetch", "chunk_delivery_insns", 16).max(1),
            header_slots: p.int("fetch", "chunk_header_slots", 1).max(0),
            exit_penalty: p.int("fetch", "chunk_exit_penalty", 1).max(0),
            cache_entries: p.int("fetch", "chunk_cache_entries", 1024).max(0) as usize,
            metadata: p.bool("fetch", "chunk_metadata", false),
            branches_per_chunk: p.int("fetch", "branches_per_chunk", 4).max(0),
            templates: std::collections::HashMap::new(),
            template_order: std::collections::VecDeque::new(),
            distinct_pcs: std::collections::HashSet::new(),
            mode: ChunkMode::Idle,
            build_entry: 0,
            build_pcs: Vec::new(),
            build_branches: 0,
            cur_entry: 0,
            cur_pos: 0,
            cur_len: 0,
            entry_start: 0,
            entry_ready: 0,
            fetch_busy_until: 0,
            opportunities: 0,
            hits: 0,
            builds: 0,
            mismatch_exits: 0,
            aborted: 0,
            chunk_insns_delivered: 0,
            chunk_entries_done: 0,
            delivered_len_sum: 0,
        }
    }

    fn finalize_build(&mut self) {
        if self.build_pcs.is_empty() {
            return;
        }
        let entry = self.build_entry;
        let pcs = std::mem::take(&mut self.build_pcs);
        for pc in &pcs {
            self.distinct_pcs.insert(*pc);
        }
        if self.cache_entries > 0 {
            while self.templates.len() >= self.cache_entries {
                match self.template_order.pop_front() {
                    Some(old) => {
                        self.templates.remove(&old);
                    }
                    None => break,
                }
            }
        }
        if !self.templates.contains_key(&entry) {
            self.template_order.push_back(entry);
        }
        self.templates.insert(entry, pcs);
        self.builds += 1;
    }
}

impl Fetch for TraceChunkFetch {
    fn fetch_ready(
        &mut self,
        rec: &Record,
        cache: &mut dyn CacheHierarchy,
        _earliest: Cycle,
    ) -> (Cycle, Option<Level>) {
        // In-chunk delivery with PC-sequence verification.
        if self.mode == ChunkMode::InChunk {
            let template = self.templates.get(&self.cur_entry);
            let matches = template
                .map(|t| self.cur_pos < t.len() && t[self.cur_pos] == rec.pc)
                .unwrap_or(false);
            if matches {
                self.st.fetched += 1;
                let ready = self.entry_ready
                    + (self.cur_pos as i64 + self.header_slots) / self.delivery;
                self.cur_pos += 1;
                self.chunk_insns_delivered += 1;
                if self.cur_pos >= self.cur_len {
                    self.mode = ChunkMode::Idle;
                    self.chunk_entries_done += 1;
                    self.delivered_len_sum += self.cur_len as i64;
                }
                return (ready, None);
            }
            // Mismatch exit: remainder falls back, exit penalty
            // floors the next fetch.
            self.mismatch_exits += 1;
            self.chunk_entries_done += 1;
            self.delivered_len_sum += self.cur_pos as i64;
            self.mode = ChunkMode::Idle;
            let floor = self.entry_ready + self.exit_penalty;
            self.st.redirect_floor = self.st.redirect_floor.max(floor);
            self.fetch_busy_until = self.fetch_busy_until.max(floor);
        }
        // Building: exit-class transfer ends chunk before it.
        if self.mode == ChunkMode::Building && is_exit_class(rec) {
            self.finalize_build();
            self.mode = ChunkMode::Idle;
        }
        if self.mode == ChunkMode::Idle {
            self.opportunities += 1;
            if !is_exit_class(rec) {
                if let Some(t) = self.templates.get(&rec.pc) {
                    let len = t.len();
                    self.hits += 1;
                    self.cur_entry = rec.pc;
                    self.cur_len = len;
                    self.cur_pos = 0;
                    self.entry_start = self
                        .fetch_busy_until
                        .max(self.st.redirect_floor)
                        .max(if self.st.packets > 0 {
                            self.st.packet_start + 1
                        } else {
                            0
                        });
                    let entry_cycles =
                        (len as i64 + self.header_slots + self.delivery - 1) / self.delivery;
                    self.fetch_busy_until = self.entry_start + entry_cycles.max(1);
                    self.entry_ready = self.entry_start + self.st.fetch_latency;
                    self.st.packet_open = false;
                    self.st.fetched += 1;
                    let mut level = None;
                    let line = rec.pc / self.st.line_bytes;
                    if self.st.last_line != Some(line) {
                        self.st.last_line = Some(line);
                        self.st.icache_accesses += 1;
                        let r = cache.access(AccessKind::Instr, rec.pc, self.entry_start);
                        level = Some(r.level);
                        if r.level != Level::L1 {
                            self.entry_ready = self.entry_ready.max(r.return_time);
                        }
                    }
                    self.mode = ChunkMode::InChunk;
                    let ready =
                        self.entry_ready + self.header_slots / self.delivery;
                    self.cur_pos = 1;
                    self.chunk_insns_delivered += 1;
                    if self.cur_pos >= self.cur_len {
                        self.mode = ChunkMode::Idle;
                        self.chunk_entries_done += 1;
                        self.delivered_len_sum += self.cur_len as i64;
                    }
                    return (ready, level);
                }
                // Cold entry: build template, packet-paced.
                self.mode = ChunkMode::Building;
                self.build_entry = rec.pc;
                self.build_pcs = Vec::new();
                self.build_branches = 0;
            }
        }
        // Packet-paced path (cold build or exit-class record).
        let (ready, level) = self.st.fetch_one(rec, cache, true);
        if self.mode == ChunkMode::Building {
            self.build_pcs.push(rec.pc);
            if is_conditional(rec) {
                self.build_branches += 1;
            }
            if self.build_pcs.len() as i64 >= self.chunk_insns
                || self.build_branches > self.branches_per_chunk
            {
                self.finalize_build();
                self.mode = ChunkMode::Idle;
            }
        }
        (ready, level)
    }

    fn redirect(&mut self, at: Cycle, penalty: Cycle) {
        if self.mode == ChunkMode::InChunk {
            self.aborted += 1;
        }
        if self.mode == ChunkMode::Building {
            self.finalize_build();
        }
        self.mode = ChunkMode::Idle;
        self.st.redirect(at, penalty);
        self.fetch_busy_until = self.fetch_busy_until.max(at + penalty);
    }

    fn stats(&self) -> Stats {
        let mut s = self.st.stats();
        let template_insns: i64 = self.templates.values().map(|t| t.len() as i64).sum();
        s.push(stat("chunk.opportunities", self.opportunities));
        s.push(stat("chunk.hits", self.hits));
        s.push(stat(
            "chunk.hit_rate_x100",
            if self.opportunities > 0 {
                self.hits * 100 / self.opportunities
            } else {
                0
            },
        ));
        s.push(stat("chunk.builds", self.builds));
        s.push(stat("chunk.mismatch_exits", self.mismatch_exits));
        s.push(stat("chunk.aborted_redirect", self.aborted));
        s.push(stat("chunk.insns_delivered", self.chunk_insns_delivered));
        s.push(stat("chunk.entries_done", self.chunk_entries_done));
        s.push(stat(
            "chunk.avg_delivered_len_x100",
            if self.chunk_entries_done > 0 {
                self.delivered_len_sum * 100 / self.chunk_entries_done
            } else {
                0
            },
        ));
        s.push(stat(
            "chunk.utilisation_x100",
            if self.chunk_entries_done > 0 {
                self.delivered_len_sum * 100 / (self.chunk_entries_done * self.chunk_insns)
            } else {
                0
            },
        ));
        s.push(stat("chunk.templates", self.templates.len() as i64));
        s.push(stat("chunk.template_insns", template_insns));
        s.push(stat("chunk.distinct_pcs", self.distinct_pcs.len() as i64));
        s.push(stat(
            "chunk.duplication_x100",
            if !self.distinct_pcs.is_empty() {
                template_insns * 100 / self.distinct_pcs.len() as i64
            } else {
                0
            },
        ));
        s.push(stat("chunk.metadata", if self.metadata { 1 } else { 0 }));
        s
    }
}

// ------------------------------------------------------------------
// Predictor

#[derive(Default)]
struct IdealPredictor {
    branches: i64,
}
impl Predictor for IdealPredictor {
    fn predict(&mut self, _pc: u64, _taken: bool, _target: u64) -> bool {
        self.branches += 1;
        false
    }
    fn stats(&self) -> Stats {
        vec![
            stat("predictor.branches", self.branches),
            stat("predictor.mispredicts", 0),
        ]
    }
}

#[derive(Default)]
struct StaticNotTaken {
    branches: i64,
    mispredicts: i64,
}
impl Predictor for StaticNotTaken {
    fn predict(&mut self, _pc: u64, taken: bool, _target: u64) -> bool {
        self.branches += 1;
        if taken {
            self.mispredicts += 1;
        }
        taken
    }
    fn stats(&self) -> Stats {
        vec![
            stat("predictor.branches", self.branches),
            stat("predictor.mispredicts", self.mispredicts),
        ]
    }
}

struct Gshare {
    pc_shift: u32,
    history: u64,
    history_mask: u64,
    counters: Vec<u8>,
    btb: HashMap<u64, u64>,
    btb_cap: usize,
    branches: i64,
    mispredicts: i64,
    btb_misses: i64,
}

impl Gshare {
    fn new(p: &Profile) -> Self {
        let bits = p.int("predictor", "history_bits", 12).clamp(4, 20) as u32;
        Gshare {
            // Index shift drops instruction-alignment bits:
            // 1 for the current 2-byte parcels, 4 for the
            // experimental 16-byte format, so predictor
            // aliasing does not charge encoding width.
            pc_shift: p.int("predictor", "pc_shift", 1).clamp(0, 16) as u32,
            history: 0,
            history_mask: (1u64 << bits) - 1,
            counters: vec![1; 1usize << bits],
            btb: HashMap::new(),
            btb_cap: p.int("predictor", "btb_entries", 1024) as usize,
            branches: 0,
            mispredicts: 0,
            btb_misses: 0,
        }
    }
}

impl Predictor for Gshare {
    fn predict(&mut self, pc: u64, taken: bool, target: u64) -> bool {
        self.branches += 1;
        let idx = ((pc >> self.pc_shift) ^ self.history) as usize & (self.counters.len() - 1);
        let pred_taken = self.counters[idx] >= 2;
        let mut mispredict = pred_taken != taken;
        if taken {
            match self.btb.get(&pc) {
                Some(&t) if t == target => {}
                _ => {
                    // Taken branch with no/wrong BTB target: fetch
                    // cannot redirect correctly even if direction
                    // was predicted.
                    self.btb_misses += 1;
                    mispredict = true;
                    if self.btb.len() >= self.btb_cap {
                        self.btb.clear();
                    }
                    self.btb.insert(pc, target);
                }
            }
        }
        if mispredict {
            self.mispredicts += 1;
        }
        if taken {
            self.counters[idx] = (self.counters[idx] + 1).min(3);
        } else {
            self.counters[idx] = self.counters[idx].saturating_sub(1);
        }
        self.history = ((self.history << 1) | taken as u64) & self.history_mask;
        mispredict
    }
    fn stats(&self) -> Stats {
        vec![
            stat("predictor.branches", self.branches),
            stat("predictor.mispredicts", self.mispredicts),
            stat("predictor.btb_misses", self.btb_misses),
        ]
    }
}

// ------------------------------------------------------------------
// Cache hierarchy

#[derive(Default)]
struct FixedLatencyCache {
    latency: Cycle,
    accesses: i64,
    prefetches: i64,
}
impl FixedLatencyCache {
    fn new(p: &Profile) -> Self {
        FixedLatencyCache {
            latency: p.int("cache", "fixed_latency", p.int("cache", "l1_latency", 4)),
            accesses: 0,
            prefetches: 0,
        }
    }
}
impl CacheHierarchy for FixedLatencyCache {
    fn access(&mut self, _kind: AccessKind, _addr: u64, time: Cycle) -> AccessResult {
        self.accesses += 1;
        AccessResult::simple(time + self.latency, Level::L1, false)
    }
    fn prefetch(&mut self, _addr: u64, time: Cycle) -> Cycle {
        self.prefetches += 1;
        time + self.latency
    }
    fn l1_latency(&self) -> Cycle {
        self.latency
    }
    fn stats(&self) -> Stats {
        vec![
            stat("cache.accesses", self.accesses),
            stat("cache.prefetches", self.prefetches),
            stat("cache.l1_misses", 0),
        ]
    }
}

#[derive(Clone)]
struct Line {
    tag: u64,
    last_use: u64,
    prefetched: bool,
    valid: bool,
}

struct CacheLevel {
    sets: usize,
    ways: usize,
    line_bytes: u64,
    lines: Vec<Vec<Line>>,
    clock: u64,
}

impl CacheLevel {
    fn new(kb: i64, ways: i64, line_bytes: u64) -> Self {
        let ways = (ways.max(1)) as usize;
        let sets = ((kb.max(1) as u64 * 1024) / (line_bytes * ways as u64)).max(1) as usize;
        CacheLevel {
            sets,
            ways,
            line_bytes,
            lines: vec![
                vec![
                    Line {
                        tag: 0,
                        last_use: 0,
                        prefetched: false,
                        valid: false
                    };
                    ways
                ];
                sets
            ],
            clock: 0,
        }
    }
    fn index_tag(&self, addr: u64) -> (usize, u64) {
        let line = addr / self.line_bytes;
        ((line as usize) % self.sets, line / self.sets as u64)
    }
    /// Returns Some(was_prefetched) on hit.
    fn lookup(&mut self, addr: u64) -> Option<bool> {
        let (set, tag) = self.index_tag(addr);
        self.clock += 1;
        let clock = self.clock;
        for l in &mut self.lines[set] {
            if l.valid && l.tag == tag {
                l.last_use = clock;
                let was = l.prefetched;
                l.prefetched = false;
                return Some(was);
            }
        }
        None
    }
    fn contains(&self, addr: u64) -> bool {
        let (set, tag) = self.index_tag(addr);
        self.lines[set].iter().any(|l| l.valid && l.tag == tag)
    }
    fn fill(&mut self, addr: u64, prefetched: bool) {
        let (set, tag) = self.index_tag(addr);
        self.clock += 1;
        let clock = self.clock;
        let ways = &mut self.lines[set];
        if let Some(l) = ways.iter_mut().find(|l| l.valid && l.tag == tag) {
            l.last_use = clock;
            return;
        }
        let victim = ways
            .iter()
            .enumerate()
            .min_by_key(|(_, l)| (l.valid, l.last_use))
            .map(|(i, _)| i)
            .unwrap_or(0);
        ways[victim] = Line {
            tag,
            last_use: clock,
            prefetched,
            valid: true,
        };
    }
    #[allow(dead_code)]
    fn ways(&self) -> usize {
        self.ways
    }
}

struct ExactTags {
    l1i: CacheLevel,
    l1d: CacheLevel,
    l2: CacheLevel,
    line_bytes: u64,
    l1_latency: Cycle,
    l2_latency: Cycle,
    dram_latency: Cycle,
    l1_mshr: WidthResource,
    l2_mshr: WidthResource,
    prefetch_mshr: WidthResource,
    dram_bw: TokenBucket,
    l2_bw: TokenBucket,
    accesses: i64,
    l1_hits: i64,
    l1_misses: i64,
    l2_hits: i64,
    l2_misses: i64,
    prefetches: i64,
    prefetch_useful: i64,
    prefetch_redundant: i64,
}

impl ExactTags {
    fn new(p: &Profile) -> Self {
        let line = p.int("cache", "line_bytes", 64) as u64;
        // L1I line may differ from the shared D/L2 line: the
        // experimental endpoint normalises instruction
        // footprint with a 256 B I-line (16 insn/line, as
        // base) while data geometry stays at base values.
        let l1i_line = p.int("cache", "l1i_line_bytes", line as i64) as u64;
        ExactTags {
            l1i: CacheLevel::new(p.int("cache", "l1i_kb", 32), p.int("cache", "l1i_ways", 4), l1i_line),
            l1d: CacheLevel::new(p.int("cache", "l1d_kb", 32), p.int("cache", "l1d_ways", 8), line),
            l2: CacheLevel::new(p.int("cache", "l2_kb", 512), p.int("cache", "l2_ways", 8), line),
            line_bytes: line,
            l1_latency: p.int("cache", "l1_latency", 4),
            l2_latency: p.int("cache", "l2_latency", 12),
            dram_latency: p.int("cache", "dram_latency", 80),
            l1_mshr: WidthResource::new(p.int("cache", "l1_mshr", 8) as usize),
            l2_mshr: WidthResource::new(p.int("cache", "l2_mshr", 16) as usize),
            prefetch_mshr: WidthResource::new(p.int("cache", "prefetch_mshr", 4) as usize),
            dram_bw: TokenBucket::new(p.int("cache", "dram_bytes_per_cycle", 16)),
            l2_bw: TokenBucket::new(p.int("cache", "l2_bytes_per_cycle", 32)),
            accesses: 0,
            l1_hits: 0,
            l1_misses: 0,
            l2_hits: 0,
            l2_misses: 0,
            prefetches: 0,
            prefetch_useful: 0,
            prefetch_redundant: 0,
        }
    }

    fn miss_path(&mut self, addr: u64, start: Cycle, prefetch: bool) -> AccessResult {
        // L1 miss: hold an MSHR (demand pool, or the smaller
        // lower-priority prefetch pool) until fill return, then L2,
        // then DRAM. Occupancy is exact given return times.
        // Prefetch-held MSHRs charge demand waits to
        // prefetch_contention, demand-held to mshr_capacity.
        let (t, mshr_slot, mshr_cat) = if prefetch {
            self.prefetch_mshr
                .reserve_hold_categorized(start, "prefetch_contention")
        } else {
            self.l1_mshr.reserve_hold_categorized(start, "mshr_capacity")
        };
        let mut mshr_wait = t - start;
        let mut mshr_category = mshr_cat;
        let (return_time, level, level_excess, bandwidth_excess) =
            if self.l2.lookup(addr).is_some() {
                self.l2_hits += 1;
                let (bw_done, _) =
                    self.l2_bw.transfer_categorized(t, self.line_bytes as i64, "cache_bandwidth");
                let latency_return = t + self.l2_latency;
                (
                    latency_return.max(bw_done),
                    Level::L2,
                    self.l2_latency - self.l1_latency,
                    (bw_done - latency_return).max(0),
                )
            } else {
                self.l2_misses += 1;
                let (t2, l2_slot, l2_cat) =
                    self.l2_mshr.reserve_hold_categorized(t, "mshr_capacity");
                if t2 > t {
                    mshr_wait += t2 - t;
                    if t == start {
                        mshr_category = l2_cat;
                    }
                }
                let (bw_done, _) = self
                    .dram_bw
                    .transfer_categorized(t2, self.line_bytes as i64, "cache_bandwidth");
                let latency_return = t2 + self.dram_latency;
                let ret = latency_return.max(bw_done);
                self.l2_mshr.release(l2_slot, ret);
                (
                    ret,
                    Level::Dram,
                    self.dram_latency - self.l1_latency,
                    (bw_done - latency_return).max(0),
                )
            };
        if prefetch {
            self.prefetch_mshr.release(mshr_slot, return_time);
        } else {
            self.l1_mshr.release(mshr_slot, return_time);
        }
        self.l2.fill(addr, false);
        AccessResult {
            return_time,
            level,
            useful_prefetch: false,
            mshr_wait,
            mshr_category,
            level_excess,
            bandwidth_excess,
        }
    }
}

impl CacheHierarchy for ExactTags {
    fn access(&mut self, kind: AccessKind, addr: u64, time: Cycle) -> AccessResult {
        self.accesses += 1;
        let hit = match kind {
            AccessKind::Instr => self.l1i.lookup(addr),
            _ => self.l1d.lookup(addr),
        };
        if let Some(was_prefetched) = hit {
            self.l1_hits += 1;
            if was_prefetched {
                self.prefetch_useful += 1;
            }
            return AccessResult::simple(time + self.l1_latency, Level::L1, was_prefetched);
        }
        self.l1_misses += 1;
        let r = self.miss_path(addr, time, false);
        match kind {
            AccessKind::Instr => self.l1i.fill(addr, false),
            _ => self.l1d.fill(addr, false),
        }
        AccessResult {
            return_time: r.return_time.max(time + self.l1_latency),
            ..r
        }
    }
    fn prefetch(&mut self, addr: u64, time: Cycle) -> Cycle {
        self.prefetches += 1;
        if self.l1d.contains(addr) {
            self.prefetch_redundant += 1;
            return time;
        }
        let r = self.miss_path(addr, time, true);
        self.l1d.fill(addr, true);
        r.return_time
    }
    fn l1_latency(&self) -> Cycle {
        self.l1_latency
    }
    fn stats(&self) -> Stats {
        vec![
            stat("cache.accesses", self.accesses),
            stat("cache.l1_hits", self.l1_hits),
            stat("cache.l1_misses", self.l1_misses),
            stat("cache.l2_hits", self.l2_hits),
            stat("cache.l2_misses", self.l2_misses),
            stat("cache.prefetches", self.prefetches),
            stat("cache.prefetch_useful", self.prefetch_useful),
            stat("cache.prefetch_redundant", self.prefetch_redundant),
        ]
    }
}

// ------------------------------------------------------------------
// Prefetcher (compiler streams)

#[derive(Default)]
struct OffPrefetcher {
    triggers: i64,
}
impl Prefetcher for OffPrefetcher {
    fn on_config(&mut self, _rec: &Record) {}
    fn on_trigger(&mut self, _id: i64, _ea: u64, _t: Cycle, _c: &mut dyn CacheHierarchy) {
        self.triggers += 1;
    }
    fn stats(&self) -> Stats {
        vec![stat("prefetcher.triggers", self.triggers)]
    }
}

#[derive(Clone, Copy)]
struct StreamCfg {
    stride: i64,
    count: i64,
}

struct StreamPrefetcher {
    degree: i64,
    window: HashMap<i64, StreamCfg>,
    configs: i64,
    triggers: i64,
    fills: i64,
}

impl StreamPrefetcher {
    fn new(p: &Profile) -> Self {
        StreamPrefetcher {
            degree: p.int("prefetcher", "degree", 4),
            window: HashMap::new(),
            configs: 0,
            triggers: 0,
            fills: 0,
        }
    }
}

impl Prefetcher for StreamPrefetcher {
    fn on_config(&mut self, rec: &Record) {
        // EVENT_STREAM aux packing (sail/trace.h): subtype | id<<8 |
        // form<<16 | intent<<24 | valid<<25 | stride<<26 | count<<42.
        let subtype = rec.aux & 0xff;
        let id = (rec.aux >> 8) & 0xff;
        let stride = ((rec.aux >> 26) & 0xffff) as i64;
        let stride = if stride >= 0x8000 {
            stride - 0x1_0000
        } else {
            stride
        };
        let count = (rec.aux >> 42) & 0x3f_ffff;
        self.configs += 1;
        match subtype {
            0 | 1 => {
                // PFCONF config / LDESC template: install in window.
                self.window.insert(
                    id,
                    StreamCfg {
                        stride: if stride == 0 { 64 } else { stride },
                        count,
                    },
                );
            }
            2 | 3 => {
                // PUSH/POP shift the visible window; ids are window
                // positions. Approximation: clear on POP, keep on
                // PUSH (templates re-install). Stage 3 refines.
                if subtype == 3 {
                    self.window.clear();
                }
            }
            _ => {}
        }
    }
    fn on_trigger(
        &mut self,
        stream_id: i64,
        ea: u64,
        time: Cycle,
        cache: &mut dyn CacheHierarchy,
    ) {
        self.triggers += 1;
        let cfg = self.window.get(&stream_id).copied().unwrap_or(StreamCfg {
            stride: 64,
            count: 0,
        });
        let degree = if cfg.count > 0 {
            self.degree.min(cfg.count)
        } else {
            self.degree
        };
        for k in 1..=degree {
            let addr = (ea as i64 + cfg.stride * k) as u64;
            cache.prefetch(addr, time);
            self.fills += 1;
        }
    }
    fn stats(&self) -> Stats {
        vec![
            stat("prefetcher.configs", self.configs),
            stat("prefetcher.triggers", self.triggers),
            stat("prefetcher.fills", self.fills),
        ]
    }
}

// ------------------------------------------------------------------
// LSQ contract gate

#[derive(Default)]
struct IdealLsq {
    gates: i64,
}
impl LsqGate for IdealLsq {
    fn alloc(&mut self, _is_store: bool, earliest: Cycle) -> Cycle {
        earliest
    }
    fn note_entry_complete(&mut self, _is_store: bool, _complete: Cycle) {}
    fn note_store_phase(&mut self, _pos: i64, _hand: u32, _ea: u64, _size: i64, _ready: Cycle) {}
    fn note_store_commit(&mut self, _pos: i64, _commit: Cycle) {}
    fn note_store_class(&mut self, _pos: i64, _class: i64) {}
    fn note_null_store(&mut self, _pos: i64, _ready: Cycle) {}
    fn load_gate(&mut self, q: &LoadGateQuery) -> GateResult {
        self.gates += 1;
        GateResult::simple(q.addr_ready, 0, false)
    }
    fn stats(&self) -> Stats {
        vec![stat("lsq.gates", self.gates)]
    }
}

#[derive(Clone, Copy, Default)]
struct StoreEntry {
    ea: Option<u64>,
    size: i64,
    sta_ready: Option<Cycle>,
    std_ready: Option<Cycle>,
    commit: Option<Cycle>,
    class: i64,
    null: bool,
}

/// Fenwick tree for prefix-max: point max-update, prefix query.
/// STA drain gate (unknown contract) is max commit over store
/// positions <= anchor; anchors grow to millions on long traces,
/// so this must be O(log n), not a scan.
#[derive(Default)]
struct PrefixMax {
    tree: Vec<Cycle>,
    updates: Vec<(i64, Cycle)>,
}
impl PrefixMax {
    fn update(&mut self, pos: i64, val: Cycle) {
        if pos < 0 {
            return;
        }
        self.updates.push((pos, val));
        let need = (pos as usize) + 2;
        if need > self.tree.len() {
            let mut size = 1024usize;
            while size < need {
                size *= 2;
            }
            self.tree = vec![0; size + 2];
            let updates = std::mem::take(&mut self.updates);
            for (p, v) in &updates {
                self.apply(*p, *v);
            }
            self.updates = updates;
        } else {
            self.apply(pos, val);
        }
    }
    fn apply(&mut self, pos: i64, val: Cycle) {
        let mut i = (pos as usize) + 1;
        while i < self.tree.len() {
            if val > self.tree[i] {
                self.tree[i] = val;
            }
            i += i & (!i + 1);
        }
    }
    fn query(&self, pos: i64) -> Cycle {
        if pos < 0 || self.tree.is_empty() {
            return 0;
        }
        let mut i = ((pos as usize) + 1).min(self.tree.len() - 1);
        let mut best = 0;
        while i > 0 {
            best = best.max(self.tree[i]);
            i -= i & (!i + 1);
        }
        best
    }
}

struct ContractLsq {
    drain: PrefixMax,
    class_positions: std::collections::HashMap<i64, Vec<i64>>,
    lda: WidthResource,
    sta: WidthResource,
    lda_pending: std::collections::VecDeque<usize>,
    sta_pending: std::collections::VecDeque<usize>,
    walk_step: Cycle,
    forward_latency: Cycle,
    stores: HashMap<i64, StoreEntry>,
    gates: [i64; 4],
    walk_steps_total: i64,
    forwarded: i64,
}

impl ContractLsq {
    fn new(p: &Profile) -> Self {
        ContractLsq {
            drain: PrefixMax::default(),
            class_positions: Default::default(),
            lda: WidthResource::new(p.int("lsq", "lda_entries", 96) as usize),
            sta: WidthResource::new(p.int("lsq", "sta_entries", 64) as usize),
            lda_pending: Default::default(),
            sta_pending: Default::default(),
            walk_step: p.int("lsq", "walk_step_latency", 1),
            forward_latency: p.int("lsq", "forward_latency", 1),
            stores: HashMap::new(),
            gates: [0; 4],
            walk_steps_total: 0,
            forwarded: 0,
        }
    }
    fn covers(store: &StoreEntry, ea: u64, size: i64) -> (bool, bool) {
        // (overlaps, fully covers)
        match store.ea {
            None => (false, false),
            Some(sea) => {
                let send = sea as i64 + store.size.max(1);
                let lend = ea as i64 + size.max(1);
                let overlap = (sea as i64) < lend && (ea as i64) < send;
                let full = (sea as i64) <= ea as i64 && send >= lend;
                (overlap, full)
            }
        }
    }
}

impl LsqGate for ContractLsq {
    fn alloc(&mut self, is_store: bool, earliest: Cycle) -> Cycle {
        self.alloc_detailed(is_store, earliest).0
    }
    fn alloc_detailed(&mut self, is_store: bool, earliest: Cycle) -> (Cycle, &'static str) {
        // Occupancy: hold an entry until completion frees it
        // (note_entry_complete, FIFO order approximation). Binding
        // category is the previous holder's root-cause stall.
        if is_store {
            let (t, slot, cat) =
                self.sta.reserve_hold_categorized(earliest, "lsq_capacity");
            self.sta_pending.push_back(slot);
            (t, cat)
        } else {
            let (t, slot, cat) =
                self.lda.reserve_hold_categorized(earliest, "lsq_capacity");
            self.lda_pending.push_back(slot);
            (t, cat)
        }
    }
    fn note_entry_complete(&mut self, is_store: bool, complete: Cycle) {
        self.note_entry_complete_categorized(is_store, complete, "lsq_capacity")
    }
    fn note_entry_complete_categorized(
        &mut self,
        is_store: bool,
        complete: Cycle,
        cat: &'static str,
    ) {
        if is_store {
            if let Some(slot) = self.sta_pending.pop_front() {
                self.sta.release_categorized(slot, complete, cat);
            }
        } else if let Some(slot) = self.lda_pending.pop_front() {
            self.lda.release_categorized(slot, complete, cat);
        }
    }
    fn note_store_phase(&mut self, pos: i64, hand: u32, ea: u64, size: i64, ready: Cycle) {
        let e = self.stores.entry(pos).or_default();
        match hand {
            14 => {
                e.ea = Some(ea);
                if size > 0 {
                    e.size = size;
                }
                e.sta_ready = Some(ready);
                self.drain.update(pos, ready);
            }
            15 => {
                e.std_ready = Some(ready);
            }
            _ => {}
        }
    }
    fn note_store_commit(&mut self, pos: i64, commit: Cycle) {
        self.stores.entry(pos).or_default().commit = Some(commit);
        self.drain.update(pos, commit);
    }
    fn note_store_class(&mut self, pos: i64, class: i64) {
        self.stores.entry(pos).or_default().class = class;
        self.class_positions.entry(class).or_default().push(pos);
    }
    fn note_null_store(&mut self, pos: i64, ready: Cycle) {
        let e = self.stores.entry(pos).or_default();
        e.null = true;
        e.sta_ready = Some(ready);
        e.std_ready = Some(ready);
        e.commit = Some(ready);
        self.drain.update(pos, ready);
    }
    fn load_gate(&mut self, q: &LoadGateQuery) -> GateResult {
        let mode = q.mode.clamp(0, 3);
        self.gates[mode as usize] += 1;
        match mode {
            0 => GateResult::simple(q.addr_ready, 0, false),
            1 => {
                // Unknown: wait until STA drain reaches the anchor —
                // every store at position <= anchor committed.
                // Prefix-max over commit times by position. Stores
                // not yet committed when the gate is evaluated have
                // no commit recorded; their STA-ready time is in
                // the same structure via note_store_phase below.
                let gate = q.addr_ready.max(self.drain.query(q.anchor));
                GateResult::simple(gate, 0, false)
            }
            2 => {
                // Guaranteed: compare exactly the named store
                // (anchor - dep); covered bytes forward, rest from
                // memory. Naming before the first store / a PAD null
                // pair = non-producer, all bytes from memory.
                let pos = q.anchor - q.dep;
                match self.stores.get(&pos).copied() {
                    Some(e) if !e.null && e.sta_ready.is_some() => {
                        let (overlap, full) = Self::covers(&e, q.ea, q.size);
                        let mut gate = q.addr_ready.max(e.sta_ready.unwrap());
                        if overlap {
                            gate = gate.max(e.std_ready.unwrap_or(gate));
                        }
                        if full {
                            self.forwarded += 1;
                            let mut g = GateResult::simple(
                                gate + self.forward_latency,
                                0,
                                true,
                            );
                            g.forward_included = self.forward_latency;
                            g
                        } else {
                            GateResult::simple(gate, 0, false)
                        }
                    }
                    _ => GateResult::simple(q.addr_ready, 0, false),
                }
            }
            _ => {
                // Chained: dual merge-walk k∪0 by decreasing STA
                // position, exact from trace EAs; stop at full
                // coverage. dep = alias class (0 = class-0 only;
                // 6 bits at the experimental endpoint, 4 current).
                let class = q.dep & 0x3f;
                // Merge-walk k∪0 by decreasing position from the
                // per-class position lists (insertion = position
                // order). Collect only positions <= anchor.
                let mut positions: Vec<i64> = Vec::new();
                for c in [class, 0] {
                    if c == 0 && class == 0 {
                        // class-0-only walk: one list
                    }
                    if let Some(list) = self.class_positions.get(&c) {
                        positions.extend(list.iter().copied().filter(|&pos| pos <= q.anchor));
                    }
                    if class == 0 {
                        break;
                    }
                }
                positions.sort_unstable_by(|a, b| b.cmp(a));
                positions.dedup();
                let mut gate = q.addr_ready;
                let mut steps = 0i64;
                let mut covered = false;
                for pos in positions {
                    let e = self.stores[&pos];
                    steps += 1;
                    if let Some(r) = e.sta_ready {
                        gate = gate.max(r);
                    }
                    let (overlap, full) = Self::covers(&e, q.ea, q.size);
                    if overlap {
                        if let Some(r) = e.std_ready {
                            gate = gate.max(r);
                        }
                        if full {
                            covered = true;
                            break;
                        }
                    }
                }
                self.walk_steps_total += steps;
                gate += steps * self.walk_step;
                if covered {
                    self.forwarded += 1;
                    gate += self.forward_latency;
                }
                let mut g = GateResult::simple(gate, steps, covered);
                if covered {
                    g.forward_included = self.forward_latency;
                }
                g
            }
        }
    }
    fn stats(&self) -> Stats {
        vec![
            stat("lsq.gates_none", self.gates[0]),
            stat("lsq.gates_unknown", self.gates[1]),
            stat("lsq.gates_guaranteed", self.gates[2]),
            stat("lsq.gates_chained", self.gates[3]),
            stat("lsq.walk_steps", self.walk_steps_total),
            stat("lsq.forwarded", self.forwarded),
        ]
    }
}

// ------------------------------------------------------------------
// Issue complex

struct Latencies {
    alu: Cycle,
    fp: Cycle,
    branch: Cycle,
    sys: Cycle,
    li: Cycle,
}

impl Latencies {
    fn new(p: &Profile) -> Self {
        Latencies {
            alu: p.int("issue", "alu_latency", 1),
            fp: p.int("issue", "fp_latency", 4),
            branch: p.int("issue", "branch_latency", 1),
            sys: p.int("issue", "sys_latency", 8),
            li: p.int("issue", "li_latency", 1),
        }
    }
    fn of(&self, class: u16) -> Cycle {
        use crate::trace::cls::*;
        match class {
            FP48 | RR3 => self.fp,
            BRS | BR32 | BRCMP | CALL32 | CALLX | JMP48 => self.branch,
            SYS16 | SYS32 | SYS64 => self.sys,
            LI48 | LI64 => self.li,
            _ => self.alu,
        }
    }
}

struct FiberHeads {
    heads: Vec<WidthResource>, // per lane
    fus: Vec<[WidthResource; 5]>,
    lat: Latencies,
    head_issues: i64,
    replay_wasted: i64,
}

impl FiberHeads {
    fn new(p: &Profile) -> Self {
        let hw = p.int("issue", "head_width_lane", 2) as usize;
        let caps = [
            p.int("issue", "fu_int", 2) as usize,
            p.int("issue", "fu_fp", 1) as usize,
            p.int("issue", "fu_branch", 1) as usize,
            p.int("issue", "fu_mem", 2) as usize,
            p.int("issue", "fu_sys", 1) as usize,
        ];
        FiberHeads {
            heads: (0..8).map(|_| WidthResource::new(hw)).collect(),
            fus: (0..8)
                .map(|_| {
                    [
                        WidthResource::new(caps[0]),
                        WidthResource::new(caps[1]),
                        WidthResource::new(caps[2]),
                        WidthResource::new(caps[3]),
                        WidthResource::new(caps[4]),
                    ]
                })
                .collect(),
            lat: Latencies::new(p),
            head_issues: 0,
            replay_wasted: 0,
        }
    }
}

fn fu_index(fu: FuClass) -> usize {
    match fu {
        FuClass::Int => 0,
        FuClass::Fp => 1,
        FuClass::Branch => 2,
        FuClass::Mem => 3,
        FuClass::Sys => 4,
    }
}

impl IssueComplex for FiberHeads {
    fn reserve_head(&mut self, lane: u8, earliest: Cycle) -> Cycle {
        self.head_issues += 1;
        self.heads[(lane as usize).min(7)].reserve(earliest)
    }
    fn reserve_fu(&mut self, lane: u8, fu: FuClass, earliest: Cycle) -> Cycle {
        self.fus[(lane as usize).min(7)][fu_index(fu)].reserve(earliest)
    }
    fn charge_replay(&mut self, lane: u8, at: Cycle) {
        self.replay_wasted += 1;
        // Wasted slot owned by replay: if it binds a later head
        // reservation, that delay charges to replay_waste.
        let _ = self.heads[(lane as usize).min(7)]
            .reserve_categorized(at, "replay_waste");
    }
    fn reserve_head_detailed(&mut self, lane: u8, earliest: Cycle) -> (Cycle, &'static str) {
        self.head_issues += 1;
        self.heads[(lane as usize).min(7)]
            .reserve_categorized(earliest, "fiber_head_width")
    }
    fn reserve_fu_detailed(
        &mut self,
        lane: u8,
        fu: FuClass,
        earliest: Cycle,
    ) -> (Cycle, &'static str) {
        self.fus[(lane as usize).min(7)][fu_index(fu)]
            .reserve_categorized(earliest, "fu_contention")
    }
    fn reserve_head_owner(
        &mut self,
        lane: u8,
        earliest: Cycle,
        owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.head_issues += 1;
        self.heads[(lane as usize).min(7)].reserve_categorized(earliest, owner_cat)
    }
    fn reserve_fu_owner(
        &mut self,
        lane: u8,
        fu: FuClass,
        earliest: Cycle,
        owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.fus[(lane as usize).min(7)][fu_index(fu)]
            .reserve_categorized(earliest, owner_cat)
    }
    fn latency(&self, class: u16) -> Cycle {
        self.lat.of(class)
    }
    fn stats(&self) -> Stats {
        vec![
            stat("issue.head_issues", self.head_issues),
            stat("issue.replay_wasted_slots", self.replay_wasted),
        ]
    }
}

struct UnboundedIssue {
    lat: Latencies,
    replay_wasted: i64,
}
impl UnboundedIssue {
    fn new(p: &Profile) -> Self {
        UnboundedIssue {
            lat: Latencies::new(p),
            replay_wasted: 0,
        }
    }
}
impl IssueComplex for UnboundedIssue {
    fn reserve_head(&mut self, _lane: u8, earliest: Cycle) -> Cycle {
        earliest
    }
    fn reserve_fu(&mut self, _lane: u8, _fu: FuClass, earliest: Cycle) -> Cycle {
        earliest
    }
    fn charge_replay(&mut self, _lane: u8, _at: Cycle) {
        self.replay_wasted += 1;
    }
    fn latency(&self, class: u16) -> Cycle {
        self.lat.of(class)
    }
    fn stats(&self) -> Stats {
        vec![stat("issue.replay_wasted_slots", self.replay_wasted)]
    }
}

// ------------------------------------------------------------------
// Interlane

#[derive(Default)]
struct IdealInterlane {
    remote_reads: i64,
}
impl Interlane for IdealInterlane {
    fn remote_ready(&mut self, producer_ready: Cycle, _earliest: Cycle) -> Cycle {
        self.remote_reads += 1;
        producer_ready
    }
    fn stats(&self) -> Stats {
        vec![stat("interlane.remote_reads", self.remote_reads)]
    }
}

struct LatencyPorts {
    latency: Cycle,
    ports: WidthResource,
    remote_reads: i64,
}
impl LatencyPorts {
    fn new(p: &Profile) -> Self {
        LatencyPorts {
            latency: p.int("interlane", "remote_latency", 2),
            ports: WidthResource::new(p.int("interlane", "remote_ports", 2) as usize),
            remote_reads: 0,
        }
    }
}
impl Interlane for LatencyPorts {
    fn remote_ready(&mut self, producer_ready: Cycle, earliest: Cycle) -> Cycle {
        self.remote_ready_detailed(producer_ready, earliest).ready
    }
    fn remote_ready_detailed(
        &mut self,
        producer_ready: Cycle,
        earliest: Cycle,
    ) -> RemoteDetail {
        self.remote_reads += 1;
        let (slot, port_category) = self
            .ports
            .reserve_categorized(earliest.max(producer_ready), "remote_ports");
        let port_time = slot.max(producer_ready);
        RemoteDetail {
            ready: port_time + self.latency,
            port_time,
            latency: self.latency,
            port_category,
        }
    }
    fn stats(&self) -> Stats {
        vec![stat("interlane.remote_reads", self.remote_reads)]
    }
}

// ------------------------------------------------------------------
// ROB / commit

#[derive(Default)]
struct UnboundedRob {
    commits: i64,
}
impl RobCommit for UnboundedRob {
    fn dispatch(&mut self, earliest: Cycle, _rob_free: Option<Cycle>) -> Cycle {
        earliest
    }
    fn commit(&mut self, complete: Cycle) -> Cycle {
        self.commits += 1;
        complete
    }
    fn rob_entries(&self) -> usize {
        usize::MAX / 2
    }
    fn stats(&self) -> Stats {
        vec![stat("rob.commits", self.commits)]
    }
}

struct WindowRob {
    entries: usize,
    dispatch_res: WidthResource,
    commit_res: WidthResource,
    commits: i64,
}
impl WindowRob {
    fn new(p: &Profile) -> Self {
        WindowRob {
            entries: p.int("rob", "rob_entries", 192) as usize,
            dispatch_res: WidthResource::new(p.int("rob", "dispatch_width", 4) as usize),
            commit_res: WidthResource::new(p.int("rob", "commit_width", 4) as usize),
            commits: 0,
        }
    }
}
impl RobCommit for WindowRob {
    fn dispatch(&mut self, earliest: Cycle, rob_free: Option<Cycle>) -> Cycle {
        self.dispatch_detailed(earliest, rob_free).0
    }
    fn dispatch_detailed(
        &mut self,
        earliest: Cycle,
        rob_free: Option<Cycle>,
    ) -> (Cycle, &'static str) {
        let e = match rob_free {
            Some(f) => earliest.max(f),
            None => earliest,
        };
        let (t, cat) = self
            .dispatch_res
            .reserve_categorized(e, "dispatch_width");
        if t == e && rob_free.map_or(false, |f| f > earliest && f == t) {
            (t, "rob_window")
        } else {
            (t, cat)
        }
    }
    fn commit(&mut self, complete: Cycle) -> Cycle {
        self.commit_detailed(complete).0
    }
    fn commit_detailed(&mut self, complete: Cycle) -> (Cycle, &'static str) {
        self.commit_owner(complete, "commit_width")
    }
    fn dispatch_owner(
        &mut self,
        earliest: Cycle,
        rob_free: Option<Cycle>,
        owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        let e = match rob_free {
            Some(f) => earliest.max(f),
            None => earliest,
        };
        let (t, cat) = self.dispatch_res.reserve_categorized(e, owner_cat);
        if t == e && rob_free.map_or(false, |f| f > earliest && f == t) {
            (t, "rob_window")
        } else {
            (t, cat)
        }
    }
    fn commit_owner(
        &mut self,
        complete: Cycle,
        owner_cat: &'static str,
    ) -> (Cycle, &'static str) {
        self.commits += 1;
        self.commit_res.reserve_categorized(complete, owner_cat)
    }
    fn rob_entries(&self) -> usize {
        self.entries
    }
    fn stats(&self) -> Stats {
        vec![stat("rob.commits", self.commits)]
    }
}
