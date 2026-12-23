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
    slots: Vec<Cycle>,
}

impl WidthResource {
    pub fn new(width: usize) -> Self {
        WidthResource {
            slots: vec![Cycle::MIN / 4; width.max(1)],
        }
    }
    pub fn reserve(&mut self, earliest: Cycle) -> Cycle {
        let (i, &free) = self
            .slots
            .iter()
            .enumerate()
            .min_by_key(|(_, &t)| t)
            .unwrap();
        let t = earliest.max(free);
        self.slots[i] = t + 1;
        t
    }
    /// Hold a slot (MSHR / LSQ entry) until `release`. Returns
    /// (start time, slot id). The slot is unavailable to later
    /// reservations until released with its completion time, so
    /// occupancy is exact given completion times.
    pub fn reserve_hold(&mut self, earliest: Cycle) -> (Cycle, usize) {
        let (i, &free) = self
            .slots
            .iter()
            .enumerate()
            .min_by_key(|(_, &t)| t)
            .unwrap();
        let t = earliest.max(free);
        self.slots[i] = Cycle::MAX / 4;
        (t, i)
    }
    pub fn release(&mut self, slot: usize, until: Cycle) {
        self.slots[slot] = until;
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
}

impl TokenBucket {
    pub fn new(bytes_per_cycle: i64) -> Self {
        TokenBucket {
            bytes_per_cycle: bytes_per_cycle.max(1),
            next_free: 0,
            credit: 0,
        }
    }
    pub fn transfer(&mut self, earliest: Cycle, bytes: i64) -> Cycle {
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
        t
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
}

pub trait Predictor {
    /// Predict a branch; returns true on misprediction (direction or
    /// taken-target/BTB miss). Updates predictor state with the
    /// architectural outcome from the trace.
    fn predict(&mut self, pc: u64, taken: bool, target: u64) -> bool;
    fn stats(&self) -> Stats;
}

pub trait CacheHierarchy {
    fn access(&mut self, kind: AccessKind, addr: u64, time: Cycle) -> AccessResult;
    /// Lower-priority fill (stream / kind=3). Returns fill return
    /// time; never delays demand except through shared MSHR/bandwidth.
    fn prefetch(&mut self, addr: u64, time: Cycle) -> Cycle;
    fn l1_latency(&self) -> Cycle;
    fn stats(&self) -> Stats;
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
}

pub trait Interlane {
    /// Remote hand-0 read: producer ready -> operand ready here.
    fn remote_ready(&mut self, producer_ready: Cycle, earliest: Cycle) -> Cycle;
    fn stats(&self) -> Stats;
}

pub trait RobCommit {
    /// Dispatch time given fetch readiness and the commit time of
    /// the instruction `rob_entries` older (window constraint).
    fn dispatch(&mut self, earliest: Cycle, rob_free: Option<Cycle>) -> Cycle;
    fn commit(&mut self, complete: Cycle) -> Cycle;
    fn rob_entries(&self) -> usize;
    fn stats(&self) -> Stats;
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
        &["bytes_per_cycle", "insn_per_cycle", "fetch_latency", "line_bytes"],
    ),
    ("predictor", &["history_bits", "btb_entries"]),
    (
        "cache",
        &[
            "line_bytes",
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
        other => return Err(unknown("fetch", other, &["width", "ideal"])),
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
        let idx = ((pc >> 1) ^ self.history) as usize & (self.counters.len() - 1);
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
        AccessResult {
            return_time: time + self.latency,
            level: Level::L1,
            useful_prefetch: false,
        }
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
        ExactTags {
            l1i: CacheLevel::new(p.int("cache", "l1i_kb", 32), p.int("cache", "l1i_ways", 4), line),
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
        let (t, mshr_slot) = if prefetch {
            self.prefetch_mshr.reserve_hold(start)
        } else {
            self.l1_mshr.reserve_hold(start)
        };
        let (return_time, level) = if self.l2.lookup(addr).is_some() {
            self.l2_hits += 1;
            let bw_done = self.l2_bw.transfer(t, self.line_bytes as i64);
            ((t + self.l2_latency).max(bw_done), Level::L2)
        } else {
            self.l2_misses += 1;
            let (t2, l2_slot) = self.l2_mshr.reserve_hold(t);
            let bw_done = self.dram_bw.transfer(t2, self.line_bytes as i64);
            let ret = (t2 + self.dram_latency).max(bw_done);
            self.l2_mshr.release(l2_slot, ret);
            (ret, Level::Dram)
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
            return AccessResult {
                return_time: time + self.l1_latency,
                level: Level::L1,
                useful_prefetch: was_prefetched,
            };
        }
        self.l1_misses += 1;
        let r = self.miss_path(addr, time, false);
        match kind {
            AccessKind::Instr => self.l1i.fill(addr, false),
            _ => self.l1d.fill(addr, false),
        }
        AccessResult {
            return_time: r.return_time.max(time + self.l1_latency),
            level: r.level,
            useful_prefetch: false,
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
        GateResult {
            gate_time: q.addr_ready,
            walk_steps: 0,
            fully_covered: false,
        }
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
        // Occupancy: hold an entry until completion frees it
        // (note_entry_complete, FIFO order approximation).
        if is_store {
            let (t, slot) = self.sta.reserve_hold(earliest);
            self.sta_pending.push_back(slot);
            t
        } else {
            let (t, slot) = self.lda.reserve_hold(earliest);
            self.lda_pending.push_back(slot);
            t
        }
    }
    fn note_entry_complete(&mut self, is_store: bool, complete: Cycle) {
        if is_store {
            if let Some(slot) = self.sta_pending.pop_front() {
                self.sta.release(slot, complete);
            }
        } else if let Some(slot) = self.lda_pending.pop_front() {
            self.lda.release(slot, complete);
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
            0 => GateResult {
                gate_time: q.addr_ready,
                walk_steps: 0,
                fully_covered: false,
            },
            1 => {
                // Unknown: wait until STA drain reaches the anchor —
                // every store at position <= anchor committed.
                // Prefix-max over commit times by position. Stores
                // not yet committed when the gate is evaluated have
                // no commit recorded; their STA-ready time is in
                // the same structure via note_store_phase below.
                let gate = q.addr_ready.max(self.drain.query(q.anchor));
                GateResult {
                    gate_time: gate,
                    walk_steps: 0,
                    fully_covered: false,
                }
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
                            GateResult {
                                gate_time: gate + self.forward_latency,
                                walk_steps: 0,
                                fully_covered: true,
                            }
                        } else {
                            GateResult {
                                gate_time: gate,
                                walk_steps: 0,
                                fully_covered: false,
                            }
                        }
                    }
                    _ => GateResult {
                        gate_time: q.addr_ready,
                        walk_steps: 0,
                        fully_covered: false,
                    },
                }
            }
            _ => {
                // Chained: dual merge-walk k∪0 by decreasing STA
                // position, exact from trace EAs; stop at full
                // coverage. dep[3:0] = alias class (0 = class-0 only).
                let class = q.dep & 0xf;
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
                GateResult {
                    gate_time: gate,
                    walk_steps: steps,
                    fully_covered: covered,
                }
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
        let _ = self.heads[(lane as usize).min(7)].reserve(at);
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
        self.remote_reads += 1;
        let slot = self.ports.reserve(earliest.max(producer_ready));
        slot.max(producer_ready) + self.latency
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
        let e = match rob_free {
            Some(f) => earliest.max(f),
            None => earliest,
        };
        self.dispatch_res.reserve(e)
    }
    fn commit(&mut self, complete: Cycle) -> Cycle {
        self.commits += 1;
        self.commit_res.reserve(complete)
    }
    fn rob_entries(&self) -> usize {
        self.entries
    }
    fn stats(&self) -> Stats {
        vec![stat("rob.commits", self.commits)]
    }
}
