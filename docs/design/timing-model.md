# DAGGER Cycle-Approximate Timing Model — Design

Status: design ruled 2026-12-22 (grill D1–D10, §8); implementation not
started. Direction (user, 2026-12-22): feed a trace from the ISA model
to the timing model; separate blocks integrated as a whole; the timing
model also accepts a trace file as source; each major structure models
occupancy, dependency, latency, and prediction accuracy to estimate
instruction cycles.

Prior art base: cycle-approximate modeling investigation (interval/RIO
mechanistic models, 5–15% error vs detailed/hardware at 1–20 MIPS in
the literature; caches/predictors simulated exactly, approximation in
timing; CPI-stack calibration). Three DAGGER-specific differences:
(1) the functional engine exists (Sail ISS, complete) but is slow;
(2) the timing structure is DAGGER-native — fiber heads, hand
distances, LSQ contract modes, compiler streams; no rename, no IQ CAM,
no store-set predictor to model; (3) there is no calibration oracle yet
(no detailed model, no hardware), so the model initially *defines* the
assumed microarchitecture and outputs sensitivity, not accuracy (§5).

Conventions: **[V]** verified from project record/literature with
conditions. **[E]** estimate/judgment, flagged. Parameters named
`cfg.*` are timing-model configuration, not ISA facts.

## 1. Trace interface contract

### 1.1 Shape: one record stream, two transports (ruled)

The ISA model (Sail) and timing model are separate blocks with one
contract between them: a stream of **dynamic instruction records** plus
**event records**, in program order, correct path only (§1.4). Two
transports carry the identical format:

- **Streaming (integrated):** Sail process feeds records to the timing
  model through a pipe as it executes. No trace storage. Backpressure:
  bounded buffering; Sail blocks when full (timing model is expected
  faster than Sail, §6.3, so backpressure should be rare — but it must
  exist).
- **File (decoupled):** same records written to a file; timing model
  replays any number of times under different `cfg.*`. This is the
  design-space-sweep mode. The format is self-describing: versioned
  header carrying format version, ISA version, producer-link semantics
  version, ELF identity/hash, and compiler variant flags — lane count
  changes the instruction stream itself, so a trace is only valid for
  the compiled variant that produced it [V, Phase 4 record].

Ruled: **separate processes; timing model in Rust**; pipe streaming for
integrated runs, identical file format for replay sweeps. No library
linkage into the Sail binary, no file-only restriction.

### 1.2 Record contents: rich resolved trace (ruled)

Per dynamic instruction, the timing model needs everything that
determines *when* it can dispatch, issue, and commit — and nothing
that determines *what* it computes. Binary fixed core + optional
extension by class:

| Field | Why timing needs it |
|---|---|
| `seq` (implicit by order) | dynamic id; producer links reference it |
| PC, length (16/32/48/64) | fetch bandwidth, I-cache, branch identity |
| class/opcode group | FU class, latency class, descriptor vs phase vs control |
| lane, fiber id (or fiber-less) | head array, per-lane FU/PRF, issue slot |
| destination: kind (fiber/hand/special/none), hand, slot position | producer identity for later links; hand-ring occupancy |
| sources[≤3]: **producer `seq` resolved at trace time** + locality (local hand / remote lane hand-0 / special / immediate) | dependency ready-times without re-deriving hand arithmetic in the timing model |
| branch: taken?, target PC, kind (cond/call/ret/indirect) | predictor simulation, mispredict penalty, fetch redirect |
| memory descriptor: kind (load/store/prefetch-only), contract mode (none/unknown/chained/guaranteed), alias class, anchor-relative distance, stream id | LSQ occupancy, contract latency class (§2.7) |
| memory phase: descriptor `seq` it binds to, EA, size, store data-ready producer | address/data arrival times, cache access, forwarding check |
| stream config event: PFCONF/LDESC/PUSH/POP payload (pattern params, window op) | prefetcher state (§2.9) |
| trap/ECALL/CSR event | serialisation points, checkpoint cost |
| PAD amount + hand | occupancy-only advance (window space, no issue) |

Two design points are ruled, not optional:

- **Producer links resolved in the trace, not re-derived.** A source
  operand names (hand, distance); resolving it to the producing
  dynamic instruction requires simulating hand write pointers — which
  Sail already does functionally. Emitting the resolved producer `seq`
  (or "initial/zero/special" sentinel) makes the timing model
  independent of hand-semantics details and immune to ISA encoding
  revisions. The raw (hand, distance, locality) is still emitted,
  because occupancy/reach modelling (§2.3) needs placement, not just
  dependence.
- **Descriptor/phase split preserved.** DAGGER memory ops are
  descriptor-first with address/data phases bound by ordinal [V,
  isa-encoding]. The trace keeps them as separate records linked by
  descriptor `seq`; collapsing them into one "load" record would
  destroy exactly the timing freedom (early allocation, late address)
  the LSQ-hands design exists to create.

Estimated record size: 32–48 B/instruction binary uncompressed [E].
At 1.5M instructions (private CoreMark 1 iteration [V]) that is
48–72 MB per trace — acceptable; at 1B instructions the classic trace
pain applies, mitigated by streaming mode and later sampling. Text
format exists only as a debug dump of the same records (ruled: binary
transport + text dump tool, never text as transport).

### 1.3 Sail instrumentation (ruled)

Instrumentation lives in **Sail hooks** calling a foreign C emitter,
producer links resolved Sail-side where hand state lives — single
source of truth for semantics; no C-side re-decode duplicating decode
and descriptor-binding logic.

Current Sail model: step loop in `sail/main.sail` (fetch, decode,
execute, instret++), optional `DAGGER_TRACE` text prints;
checked-contract mode (`DAGGER_CHECK_CONTRACT=1`) already maintains
store history in `sail/memory.sail` [V]. Plan [E]: one hook after
decode+execute in `step()` emitting the record; last-writer `seq`
arrays per hand slot updated on hand writes (512 slots/lane × lanes —
small). Stream config and trap events are ordinary records with class
tags. Binary emission buffered in blocks; per-instruction text printing
must not be the transport. Checked-contract mode stays orthogonal
(correctness gate for the compiler, not needed for timing runs).
Trace-generation overhead is measured at the stage-1 gate (§6).

### 1.4 Wrong path: absent by construction

Sail executes the correct path only. The trace contains no wrong-path
instructions — the ChampSim/Scarab trace-mode limitation (published
effect of ignoring wrong-path cache pollution/prefetch: −3.05% to
+20.9% performance variation in measured cases [V]).

- Misprediction cost is modelled, not executed: predictor simulation
  over (PC, outcome, target) from the trace decides hit/miss; penalty
  = fetch redirect + window drain/refill term (§2.10, §3).
- Latency speculation (fiber-head issue debt/replay, §2.2) and
  hand-ring wrap-pinning (§2.3) happen on the correct path too, so
  they are modelled from correct-path records; only branch-wrong-path
  occupancy is missing.
- Ruled: correct-path trace + modelled mispredict penalty/occupancy
  release. No Sail wrong-path fetch mode (destroys decoupling and
  replay sweeps); revisit only if branch CPI dominates sensitivity.

## 2. Major structures: occupancy / dependency / latency / prediction

For each structure: state kept, throughput limit (occupancy), ordering
(dependency), delay added (latency), and what is predicted. All
sizes/latencies are `cfg.*` parameters — the model's job is to price
them, since none are frozen by the ISA except encoding maxima
(32 fibers/lane, 8 lanes encodable, hand reach 32, 96-deep load-result
window, STA depth 64 [V]).

### 2.1 Fetch / decode (variable length 16/32/48/64)

- **Occupancy:** fetch buffer / decode queue depth; fetch bandwidth in
  bytes/cycle and instructions/cycle (variable length makes both bind).
- **Dependency:** sequential PC stream; redirect on predicted-taken
  branch/call/return; I-cache miss stalls fetch head.
- **Latency:** fetch→decode→dispatch pipeline depth (parameter);
  length-decode is prefix-coded [V], fixed decode latency, no
  length-discovery serialisation.
- **Prediction:** next-PC prediction = branch predictor + BTB +
  return stack (§2.10); fetch bubbles on BTB miss for taken branches.

### 2.2 Fiber heads per lane (issue) + ideal speculation with replay (ruled)

Core structure [V, fiber-issue.md]: per lane, up to
`cfg.fibers_per_lane` (≤32 encodable) fiber FIFOs; only heads monitor
readiness; promotion checks cross-fiber operand scoreboard; two-tier
ready (speculative/confirmed); fiber is the replay unit; fixed-latency
chains pipeline at bypass cadence.

- **Occupancy:** head-array entries per lane (= live fibers); FIFO
  depth per fiber (dispatch stalls when full — prices compiler
  burstiness under width-first sequencing); issue width per lane
  (`cfg.issue_width_lane` heads selected/cycle).
- **Dependency:** head ready when (a) fiber predecessor ready, (b)
  cross-fiber operands confirmed-ready, (c) FU available. Non-heads
  have no dependency state — chain cadence is latency arithmetic.
- **Latency:** promote+select latency for a fresh head; bypass cadence
  for chain followers.
- **Prediction — ideal speculation with replay accounting (ruled
  2026-12-22):** heads issue on **assumed L1 hit** for marked loads.
  On an L1 miss, **all dependent instructions issued during the load
  latency replay**, and the wasted issue slots are charged. The bound
  is not free speculation: hit path hides latency, miss path pays
  reissue of the issued dependent cone (debt cone tracked per
  assumed-hit load; cross-fiber release only on confirmed results, so
  replay does not cascade [V]). Speculation accuracy is thus the L1
  hit rate on assume-hit-marked load consumers, modelled from cache
  simulation, not a free parameter. Compiler marking policy is in the
  trace (mark bit); `cfg.speculative_issue` on/off prices the
  mechanism against the no-speculation bound.

### 2.3 Hand rings (positional naming)

16 hands/lane, reach 32, 512 slots/lane; hand 0 rotating + specials;
hands 13/14/15 global memory hands; wrap-pinning: a write that would
overwrite a slot still nameable from a live branch checkpoint stalls
until the checkpoint commits/squashes [V, isa-encoding].

- **Occupancy:** writes per hand vs ring depth (`cfg.hand_depth`);
  pinning stalls when checkpoint distance × write rate exceeds depth —
  a window limit distinct from ROB; only a timing model can price
  required depth.
- **Dependency:** producer link already resolved in trace (§1.2);
  distance magnitude adds no latency within reach. Distance
  distribution is an output metric (compiler quality).
- **Latency:** PRF read latency for non-bypass operands (§2.4).
- **Prediction:** none — naming is exact. This is the point of the
  architecture: no rename prediction, no move-elimination guess.

### 2.4 PRF ports per lane

Per-lane PRF; fiber operand typically bypass, ~1 real read/instruction
[V, clustered-lanes.md].

- **Occupancy:** read/write ports per cycle per lane; contention when
  cross-fiber + remote reads coincide.
- **Dependency:** operand ready-time = max(producer ready, port grant).
- **Latency:** `cfg.prf_read_latency` (0 bypass-only, 1 realistic [E]).
- **Prediction:** none.

### 2.5 FU classes per lane

Int ALU, multiply, divide (variable latency, fiber tail [V]), FP
add/mul/FMA, FP div/sqrt, branch, address generation. Per-lane counts
`cfg.fu_*`; throughput caps and latency per class; divide/FP-div as
non-pipelined occupancy (busy-until).

- **Occupancy:** issue slots per class per cycle; non-pipelined units
  hold occupancy for full latency.
- **Dependency:** result ready = issue + latency (fixed classes);
  data-dependent classes (divide) modelled as fixed `cfg.div_latency`
  or distribution parameter — trace carries no values [E].
- **Prediction:** none (speculation interaction is §2.2).

### 2.6 Remote-read interlane path

Cross-lane reads only via other lane's hand-0 window [V]; compiler
exports values to hand 0; remote read consumes interlane bandwidth.

- **Occupancy:** remote-read ports / shared bus bandwidth
  (`cfg.remote_ports`, arbitration = queueing delay).
- **Dependency:** remote operand ready = producer ready +
  `cfg.remote_latency` + queue wait.
- **Latency:** parameter, sweep 1–4 cycles [E] — prices lane benefit
  vs remote cost (the §6.4 4-lane question, phase4-allocation.md).
- **Prediction:** none; placement is compiler-fixed in trace.

### 2.7 LSQ hands (descriptor allocation + contract)

Descriptor allocates LSQ entry + anchor snapshot at dispatch;
address/data phases arrive later by ordinal binding [V]. Contract
modes: guaranteed (one comparator, byte-merge), chained (alias-class
walk, dual merge-walk k∪0 [V]), unknown (drain to anchor), none.

- **Occupancy:** LDA entries (load-result window 96 encodable),
  STA/STD entries (depth 64 encodable); descriptor allocation rate at
  dispatch; null PAD pairs occupy entries (space, not time [V]).
- **Dependency:** load issue gated by contract mode: guaranteed →
  named store's STD ready (forwarding) or cache; chained → walk over
  same-class stores newer than producer, each step
  `cfg.walk_step_latency`, budget cap parameter; unknown → all
  STA ≤ anchor resolved (anchor drain pointer); none → address ready
  only. Store commit gated by STA+STD present + ROB head.
- **Latency:** forwarding latency; walk latency ∝ chain length
  actually walked (trace EAs make this exact, not statistical — alias
  behaviour is in the trace); drain wait for unknown.
- **Prediction:** none by design — contract replaces store-set
  prediction [V, lsq-hands.md]. The model prices contract *mode
  distribution* (compiler quality, §6.3 unknown-ratio work) instead of
  predictor accuracy. A headline measurement the model exists to
  produce.

### 2.8 ROB / commit

Dispatch order = width-first sequence; commit in dispatch order;
exceptions land on descriptors, delivered at retire [V].

- **Occupancy:** `cfg.rob_entries`; dispatch stalls when full — the
  master window constraint (RIO form, §3).
- **Dependency:** commit of seq *n* requires all < *n* committed and
  own result/fault resolved; store drain and stream spill writes
  commit-ordered [V].
- **Latency:** commit width/cycle; trap entry cost (§2.11).
- **Prediction:** none.

### 2.9 Caches / TLB / MSHR / streams (fidelity ruled)

Ruled fidelity: **exact tag-array simulation (L1I/L1D/L2)**, fixed hit
latencies, **MSHR caps** as MLP limit, **token-bucket bandwidth** per
level (DRAM = latency + bandwidth bucket; Ramulator-class detailed
DRAM only if sensitivity shows bandwidth-bound regimes dominate).
Miss events drive everything; approximation lives in timing. TLB:
exact tags or fixed-penalty parameter for MVP; page-walk latency chain
parameter.

Stream prefetcher [V, prefetch-streams.md]: 7-descriptor window over
memory-backed stack; PFCONF/LDESC config, PUSH/POP window ops; trigger
at descriptor allocation, granularity latched from trigger; watermark
+ degree policy throttled by MSHR/bandwidth/usefulness; kind=3 one-off
fills; drop-on-fault, cacheable pages only. **Stream fills compete at
lower priority** for MSHR/bandwidth against demand misses (ruled) —
otherwise stream benefit is overstated because fills are free.

- **Occupancy:** descriptor window (7, architectural), prefetch queue
  depth, MSHR share prefetch vs demand.
- **Dependency:** trigger record → pattern addresses generated ahead
  of demand; fill completion vs demand arrival decides hit/miss/late
  (timeliness measured, not assumed).
- **Latency:** degree policy parameters (`cfg.stream_degree`,
  throttle rules) — hardware policy being designed, sweepable.
- **Prediction:** stream accuracy/usefulness counters; compiler
  pattern correctness is exact (addresses from trace config), only
  timeliness is dynamic. Prices 4e emission.

### 2.10 Branch predictor: simulated from MVP + ideal bound (ruled)

Branch prediction *design* remains parked [V]; the partition is
recorded (compiler priors + HW mapping). Ruled for the timing model:
**a simulated predictor from MVP** (gshare/TAGE-lite class, simulated
exactly against trace branch outcomes; mispredict events real, penalty
modulated by window state), **plus an ideal-predictor configuration**
(zero mispredictions) as the bound every number can be bracketed
against. The predictor instance is for modelling only and does not
unpark the design. Parameterised-MPKI mode may be added as a sweep
alternative; it is not the MVP representation.

- **Occupancy:** predictor tables + BTB + return stack, simulated
  exactly (cheap; miss events are primary interval boundaries).
- **Dependency:** fetch redirect on predicted taken; resolution at
  branch execute; mispredict → penalty (redirect latency + window
  drain/refill) and checkpoint squash of younger occupancy (modelled
  as occupancy release; wrong-path work itself absent, §1.4).
- **Latency:** `cfg.mispredict_penalty` base + window-state term.
- **Prediction:** accuracy is an output when simulated, zero by
  construction in ideal mode. Compiler-prior seeding becomes
  measurable against both.

### 2.11 Trap / checkpoint

Per-branch checkpoint inventory (hand write pointers, cursor, pfsp,
alias-class frontier table 128 bits, fiber FIFO pointers [V]); single
save set, no nesting; ISA state checkpointed or commit-point-only
[V, O16].

- **Occupancy:** checkpoint count = in-flight branches cap
  (`cfg.checkpoints`); dispatch stall when exhausted — prices branch
  density vs window.
- **Dependency:** squash restores pointers (occupancy release); trap
  delivery at retire serialises.
- **Latency:** checkpoint create/restore cost parameters (likely
  0–1 cycle [E]; sweep to find if it ever binds).
- **Prediction:** none.

## 3. Timing algorithm: RIO earliest-issue replay (ruled)

Single in-order pass over trace records computing per-instruction
dispatch/issue/complete/commit times as max of constraints (Heirman
RIO form, adapted to DAGGER):

```
dispatch[i] = max(fetch_ready[i], dispatch[i-1] + 1/dispatch_width,
                  commit[i - rob_entries],        # ROB window
                  fiber_fifo_free[lane,fiber],    # FIFO occupancy
                  lsq_entry_free, checkpoint_free, hand_pin_free)
issue[i]    = max(dispatch[i] + promote_latency (heads),
                  producer_ready[src] for each source (+remote lat),
                  head_slot_free[lane], fu_free[class,lane],
                  contract_gate[i])               # LSQ §2.7
complete[i] = issue[i] + latency[class]  (loads: cache/MSHR return,
                  forwarding, or walk result)
commit[i]   = max(complete[i], commit[i-1] + 1/commit_width)
```

Fiber-head constraint: only the head of each (lane,fiber) chain
competes for issue slots; chain followers issue at bypass cadence
behind predecessor unless cross-operand or FU contention delays —
follower issue = `max(pred_issue + cadence, cross_ready, fu_free)`
without consuming a head-select slot. Hand-distance dependency enters
only through resolved producer links + placement (remote vs local
latency, port contention); distance magnitude is not a latency term.

Speculative issue (§2.2 ruling): head whose sole unready operand is an
in-flight marked load issues at load_issue + assumed L1 latency; on
modelled L1 miss, the dependent cone issued during the latency replays
— issue slots re-charged, wasted slots counted. Local re-computation
in the pass; replay set = already-seen fiber suffix, no cascade [V].

Rejected alternatives, for the record: interval simulation (miss-event
partitioning, effective dispatch rate) averages away exactly the
structural effects — lane balance, fiber-head contention, contract
latency, remote reads — that the open questions ask about; keep
interval-style *accounting* (CPI stacks) on top of RIO times.
Cycle-stepped queue simulation converges toward building the detailed
model twice; the Ratchet detailed core is already that investment.
Borrow contention terms (FU/port queueing) inside RIO instead.

### 3.1 CPI-stack attribution

Every cycle of commit-time advance attributed to the binding
constraint at the ROB head: base (dispatch/issue width), branch
(mispredict penalty), L1/L2/DRAM miss, contract wait (split
guaranteed-forward / chained-walk / unknown-drain), structural
(fiber-head, FU, PRF port, remote port, FIFO/ROB/LSQ/checkpoint/
hand-pin occupancy), replay waste. Attribution rule: when commit[i]
is delayed, charge the constraint that bound issue/complete of the
oldest incomplete instruction [E — standard CPI-stack practice].
Component stacks, not total CPI, are the design output: they are what
lane-count, contract, and stream decisions read.

## 4. Parameter governance (ruled)

**Versioned config profiles** in repo (e.g. `cfg/baseline-2lane.toml`);
every reported number cites **profile + trace identity + compiler
variant**; profile changes are reviewed commits with rationale; sweeps
are defined as profile deltas. Without an oracle, reproducibility of
assumptions is the only defence against fiction — numbers that cannot
be compared or re-derived are not reported.

## 5. Calibration / validation without an oracle

No detailed model, no hardware: the model *defines* the assumed
microarchitecture. Honest outputs are (a) sensitivity of cycles to each
`cfg.*`, (b) relative comparison of compiler variants under identical
`cfg.*`, (c) identification of binding constraints. Absolute IPC claims
are not available until an oracle exists. Validation available now:

1. **Limiting cases (must hold exactly):** infinite resources →
   cycles = critical-path length of trace DAG with class latencies;
   single lane + unit widths + zero latencies → cycles ≈ instruction
   count; no cache miss + ideal predictor → base CPI from widths
   alone; streams on with infinite bandwidth → demand misses only
   decrease. Each is a unit test with a hand-computable answer.
2. **Microbenchmarks per mechanism:** dependent-load chain, MLP sweep,
   fiber-chain cadence, cross-lane ping-pong, contract-mode trio (same
   loop compiled guaranteed/chained/unknown), stream stride sweep,
   branch-density sweep, speculative-replay cone sweep. Expected cycle
   counts derived analytically before running [E]; disagreement =
   model bug, not parameter.
3. **Event-count exactness:** cache misses, walk lengths, replay
   counts, remote reads from the timing model must match independent
   counts from trace analysis (exact given trace + cache config;
   divergence is a bug).
4. **Sensitivity discipline:** every headline comparison reported with
   the parameter range over which the ranking holds (e.g. "2 lanes
   beat 1 for remote_latency ≤ 3"). A ranking that flips inside
   plausible parameter space is reported as undecided, not averaged
   away. Ideal-predictor and no-speculation bounds bracket branch and
   speculation terms respectively.
5. **Eventual oracle:** Ratchet detailed CL core, block by block.
   Timing-model structures are deliberately block-shaped (§2) so a
   detailed block can replace its mechanistic counterpart and the
   CPI-stack delta measures what approximation hid. Parameters then get
   read from the detailed design, not tuned; residual = model-form
   error, reported as such. Trace format is the shared interface.

## 6. Staged plan with gates

### 6.1 MVP (stages 1–2)

In: Sail binary trace emission (pipe + file, one format, text dump
tool); Rust timing replay with fetch/dispatch/ROB, fiber heads + chain
cadence, ideal speculation with replay accounting, producer ready-times,
FU caps, remote latency/ports, LSQ contract gates, exact L1I/L1D/L2
tags + MSHR + token-bucket bandwidth, simulated predictor + ideal
bound, CPI stacks, versioned profiles. Out: stream prefetcher depth,
TLB walks, detailed DRAM.

**First measured question (ruled a′): 1 vs 2 lanes** cycle comparison
on private CoreMark/Dhrystone traces under identical profile — lane
benefit in cycles, not proxy. The 4-lane investigation (§6.4,
phase4-allocation.md) stays open until the compiler acceptance-gate
fix; a 4-lane trace today measures the gate (CoreMark uptake 1.8%,
Dhrystone 0 accepted [V]), not lane potential. 4-lane pricing is
stage 4.

### 6.2 Stages

| Stage | Adds | Gate | Effort [E] |
|---|---|---|---|
| 1. Trace contract | Sail hooks instrumentation, binary format + header, pipe+file, text dump, trace validator (producer links, descriptor binding, counts vs Sail instret) | corpus traces validate; generation overhead measured | 1–2 wk |
| 2. RIO MVP | §6.1 structures, CPI stacks, profiles, microbench suite | limiting cases + analytic microbenchs pass; 1-vs-2-lane private-benchmark cycle comparison | 2–3 wk |
| 3. Memory depth | stream prefetcher, TLB, DRAM bandwidth depth | stream timeliness/accuracy metrics; replay counts exact vs cache sim | 2 wk |
| 4. Sweeps + 4-lane | sweep harness, sensitivity reports, compiler-prior seeding measurement | 4-lane investigation (§6.4) priced in cycles after acceptance-gate fix | 1–2 wk |
| 5. Oracle hookup | Ratchet detailed block swap-in, CPI-stack delta reporting | when detailed blocks exist | ongoing |

Total to stage 4: ~6–9 wk [E].

### 6.3 Speed: generation vs replay

- **Trace generation = Sail speed.** Measured private CoreMark: 1.5M
  dynamic instructions, 438 s wall under load [V] ≈ 3.5 KIPS under
  contention; unloaded rate unmeasured — benchmark before committing
  to trace sizes [E]. Consequence: traces are precious; generate once
  per compiled variant, replay many times; streaming mode for one-off
  configs; sampling later if programs grow.
- **Replay:** RIO pass is O(1) small-constant work per instruction;
  literature mechanistic models 1–20 MIPS [V]; DAGGER replay with
  exact cache tags + contract walks [E: 2–10 MIPS in Rust]. Sweeps of
  dozens of configs are minutes, which is the point.
- **Asymmetry is the design:** slow exact functional generation, fast
  approximate timing replay. Anything coupling timing back into Sail
  destroys it — hence §1.4.

## 7. What this model answers (open-question map)

- **Lane count:** 1 vs 2 cycles at MVP gate; 4-lane (§6.4) stage 4
  after acceptance-gate fix — benefit vs remote latency/ports and head
  contention.
- **Contract value (§6.3):** unknown→guaranteed/chained conversion
  priced per load class in cycles; walk-budget sizing; D7(b) runtime
  versioning priced against its +50% code size.
- **Stream benefit (4e):** timeliness/accuracy, degree policy,
  bandwidth cost; unknown-trip guarded configuration value.
- **Fiber sizing:** fibers/lane, FIFO depth, issue width per lane,
  speculative-issue value and replay waste.
- **Hand depth / wrap-pinning:** required ring depth vs checkpoint
  density.
- **O6/O12 reopening:** FP width and predicated allocation get cycle
  prices to join existing byte prices.
- **Branch priors (parked):** compiler seeding value vs simulated and
  ideal predictor bounds.

## 8. Rulings record (2026-12-22)

Grill D1–D10, ruled one at a time by the user:

1. **Trace contract:** rich resolved trace — producer IDs resolved at
   emission; stream and file identical format. (§1.2)
2. **Algorithm core:** RIO earliest-issue replay + CPI-stack
   accounting. (§3)
3. **Integration/language:** separate processes; Rust timing model;
   pipe streaming integrated, file replay for sweeps. (§1.1)
4. **Predictor:** simulated predictor from MVP + ideal-predictor bound
   config. Branch design itself remains parked; predictor instance
   for modelling only. (§2.10)
5. **First question (a′):** 1 vs 2 lanes MVP gate on private
   benchmarks; 4-lane stage 4 after acceptance-gate fix (§6.4 stays
   open). (§6.1)
6. **Speculation:** ideal speculation with replay accounting — issue
   on assumed L1 hit; on L1 miss replay all dependent instructions
   issued during the latency, wasted issue slots charged (debt cone
   per assumed-hit load). (§2.2)
7. **Parameter governance:** versioned config profiles; every number
   cites profile + trace + compiler variant; sweeps as profile
   deltas. (§4)
8. **Cache/DRAM fidelity:** exact tags L1I/L1D/L2, MSHR caps,
   token-bucket bandwidth, stream fills lower priority competing.
   (§2.9)
9. **Format/instrumentation:** binary trace format, versioned header,
   text dump tool; Sail hooks instrumentation, producer resolution
   inside the model. (§1.2–1.3)

## Stage 1 status (2026-12-22): trace contract implemented

Format v1 (`sail/trace.h` is the normative layout): 256-byte
header (magic `DGTR`, version, record size, nlanes, meta/ELF
strings from `DAGGER_TRACE_META`/`DAGGER_TRACE_ELF`), fixed
136-byte records, END trailer record with instruction/event
counts (streaming cannot seek to patch a header). Transports:
`DAGGER_TRACE_FILE=path` or `DAGGER_TRACE_FD=n` (pipe), identical
bytes; existing `DAGGER_TRACE` text trace unchanged. Records
carry seq, pc/next_pc, raw insn, len, class, placement
lane/fiber (cursor at end of instruction, post re-base; saved
cursor on trap records), flags (taken/trap/halt/event/
incomplete), up to 4 sources with producer seq resolved at
read time (hand/remote/result/chain/special/CSR kinds; chain
capture is a documented over-approximation), up to 2
destinations, mem EA, descriptor seq binding, and class-packed
aux/aux2 (contract mode/dep/anchor, alias class/link, stream
config/trigger, trap cause, sysop). Event records (stream
config/templates/PUSH/POP, late EA fills, descriptor-fault
traps) take their own seq. Producer resolution lives in the C
emitter (`sail/trace.c`) fed by Sail hooks at read/write/
descriptor/phase/stream/trap points; trace off is zero
behaviour change (guarded hooks, latched enable).

Tooling: `timing/trace_dump.c` (`make -C sail trace-dump`)
prints text dump and `--check` validates header, seq
monotonicity, producer < consumer, placement/length bounds,
descriptor references and trailer counts (printed errors capped
at 20). Tests: `make -C sail test` green trace-off;
`make -C sail test-trace` 81/81 (corpus traces validate,
directed producer/descriptor/phase/branch/stream/remote/trap
assertions, pipe transport, checked-contract + trace,
corruption rejection).

Generation cost (whss5 under load, load avg ~10-13, single
runs; treat as order-of-magnitude): private Dhrystone lanes2
ELF, 664,929 instructions: trace-off 128.3 s (~5.2 KIPS),
trace-on 171.2 s (+34%), trace 90,430,736 B = 136 B/instruction
plus header/trailer, `--check` OK. Corpus mem_basic (136
instructions, 20 reps, startup-dominated): 1.33 s off vs
1.44 s on. Sail generation speed, not trace emission, remains
the bottleneck; traces are generated once per compiled variant
and replayed (stage 2).

## Stage 2 status (2026-12-22): RIO replay core implemented

Rust crate in `timing/` (no external crates, toolchain pinned
1.100.1): trace reader/validator (file or pipe fd, identical
bytes), RIO earliest-issue core, CPI-stack attribution summing to
total cycles, text/JSON reports citing profile + trace +
compiler variant. Extensible component framework (user direction
2026-12-22): each major structure is a trait in
`timing/src/components.rs` (fetch, predictor, cache, prefetcher,
LSQ contract gate, issue/FU, interlane, ROB/commit); the core
talks only to traits; profiles select implementation by name plus
parameters, omitted components take shipped defaults, sweeps are
delta files. Registered alternates prove the plugin path
(predictor gshare/ideal/static-not-taken, cache
exact-tags/fixed-latency, fetch width/ideal, prefetcher
streams/off, lsq contract/ideal, issue fiber-heads/unbounded,
interlane latency-ports/ideal, rob window/unbounded). Unknown
impl names and unknown profile keys are errors. Shipped profile
`timing/profiles/dagger-base-v1.toml` (parameters documented
inline; assumed microarchitecture, no oracle yet, §5) plus
`ideal-predictor.toml` delta for the ruling-4 bracket.

Gates:
1. Analytic microbenchmarks (`timing/tests/microbench.rs`, 11
   tests): dependent chain, width bound, load chain L1 hit,
   L1-miss replay cone (ruling 6: wasted slots charged),
   mispredict penalty, contract guaranteed/unknown/none trio,
   chained walk steps exact, remote-read latency, unbounded
   limiting case, plugin deltas, unknown-impl rejection. All
   predicted cycles match hand-derived values; CPI stack sums
   to total in every case.
2. MVP gate (ruling 5, a'): 1-vs-2-lane private benchmarks under
   dagger-base-v1, whole-program traces (startup/printing
   included; instruction counts therefore exceed timed-region
   ticks). Private scratch traces only, numbers published, no
   benchmark source in repo. CoreMark 1 iteration validated both
   variants; Dhrystone 100 runs.
   - CoreMark: lanes1 1,642,875 insns, 1,159,726 cycles, CPI
     0.706; lanes2 1,680,347 insns (+2.3%), 1,172,455 cycles
     (+1.1%), CPI 0.698. Ideal-predictor bracket: 1,119,765 /
     1,130,469. Remote-latency sensitivity: lanes2 at latency 1
     = 1,153,677 cycles (beats lanes1), at latency 4 =
     1,209,993. Ranking flips inside the plausible range:
     undecided at this profile (§5 discipline), not averaged.
   - Dhrystone: lanes1 655,255 insns, 432,543 cycles, CPI
     0.660; lanes2 664,929 insns (+1.5%), 423,082 cycles
     (-2.2%), CPI 0.636. Ideal bracket 423,857 / 413,777.
     Remote latency 1-4: lanes2 420,706-426,524, ranking holds.
   - CPI stacks dominated by L1 load-latency chains (48-67%)
     and structural (20-36%); branch 1.3-3.3%; contract wait
     ~0 (unknown-mode drain rarely binds at ROB 192 on these
     traces); replay waste ~300 instructions. Guaranteed/
     chained gates: 0 on both benchmarks (compiler emits
     none/unknown here), so contract value is not priced by
     this gate.
3. Replay speed 1.6-2.1 MIPS measured on whss5 under load
   (1.68M-instruction trace in ~0.9 s replay, ~1.1 s wall
   including 228 MB trace parse).

Limitations: fetch runs ahead unbounded (no fetch-buffer
occupancy); hand-ring wrap-pinning not modelled (fiber FIFO +
ROB bound dispatch); chain-source over-approximation in trace
can over-constrain SEL-class instructions; stream prefetcher is
basic degree-ahead (stage 3 depth: watermark/timeliness, TLB,
DRAM depth); FU latency by class only (no mul/div distinction in
trace class); speculative waiters whose address phase lags the
consumer adjust completion but not already-finalized commit.
Next: stage 3 memory depth, then stage 4 sweeps + 4-lane after
acceptance-gate fix (§6.4).

## Stall counters vs ideal machine (2026-12-22, user rulings)

Implemented in `timing/` (`--stall-counters`, text + JSON;
`timing/tests/stall_counters.rs`, 11 analytic gates exact: pure
chain all-ideal, head-width, L1 hit, DRAM miss + replay, L2 hit,
mispredict, MSHR capacity, remote latency, contract unknown,
steady-state promote inheritance, post-mispredict refill promote).
Existing microbench suite unchanged; benchmark cycle totals
identical to stage 2 (attribution only, no timing change).

Ideal machine definition (ruled): pure dataflow issue, unlimited
fetch/dispatch/issue/ROB/commit, L1 always hit at profile L1
latency, arithmetic latencies identical to the performance
profile, MSHR/LSQ capacity and contract gates removed (so their
constraints are measurable), perfect prediction, remote reads
zero-latency. Ideal cycles = true-dependency critical path;
breakdown by producer class (int/fp/load-L1/forward/
descriptor-phase/branch-resolution/call-return/sys/li/
chain-cadence/trap-serialization) is the ISA / fixed-latency
architecture stall taxonomy — the upper boundary, collected to
guide ISA improvement. `profiles/dagger-ideal-v1.toml` encodes
the same machine as a versioned delta over dagger-base-v1
(latencies pinned equal to base); standalone replay retains
chain cadence, so the dataflow bound in counter mode is
authoritative (Dhrystone lanes1: bound 132,878, standalone
132,779).

Attribution (ruled 1a, binding constraint): in commit order,
each instruction's real commit advance minus the ideal
schedule's advance at the same commit point is charged to the
constraint that bound that instruction. Each component names
its stall category (fetch/dispatch/ROB/head/promote/FU, L1->L2,
L2->DRAM, MSHR, bandwidth, prefetch contention, LSQ
capacity/contract, branch mispredict, remote latency/ports,
replay waste, commit width, plus occupancy categories);
queueing waits root-cause to the blocking predecessor's
category (slot-owner inheritance in width/MSHR/LSQ resources,
backlog-drain inheritance at commit). Overlap nets out by
construction: categories sum exactly to total - ideal
(interaction_overlap reported at zero). Promote latency is a
pipeline stage, not a steady-state stall (user correction
2026-12-22): when dispatch+promote binds in steady state the
excess inherits the dispatch root cause (fetch/dispatch width or
occupancy inheritance), because the root cause is front-end
supply. `promote_latency` is charged only for a refill episode —
the first non-descriptor instruction dispatched after a
mispredict redirect or trap/serialization, or dispatched into
an empty window (no prior uncommitted instruction, last commit
at or before dispatch; cold start included, window-empty
subsumes fiber-empty; a fiber empty while the window is
non-empty is steady-state head activation and inherits). The
episode is consumed by that first dispatch whether promote
binds or is hidden under operands; when it binds, up to
promote_latency cycles of its excess are reserved to
`promote_latency`, remainder keeping the primary category
(e.g. branch redirect penalty), so the stage is neither
swallowed nor double-counted. Head/FU slot owners carry the
dispatch root cause, never promote, so queueing inheritance
cannot spread promote through steady state. Negative values occur
where a mechanism beats the ideal bound (guaranteed forwarding
vs L1 latency). Replay waste charges cycles only when wasted
slots bind other instructions; re-execution latency itself
occupies the ideal cone cycles (wasted-slot counts remain in
stats). Categories show where drain manifests under the
binding constraint, not relaxation value — sensitivity deltas
price relaxation (below).

Private benchmarks, dagger-base-v1, whole-program traces
(numbers only, no benchmark source in repo):

| trace | total | ideal (ISA-bound share) | top drain categories |
|---|---:|---:|---|
| CoreMark 1L | 1,159,726 | 681,864 (58.8%) | dispatch 198,479; fetch 121,387; head 80,789; branch 38,398; promote 4,911 |
| CoreMark 2L | 1,172,455 | 664,064 (56.6%) | dispatch 200,806; fetch 134,598; head 87,460; branch 39,392; promote 4,863 |
| Dhrystone 1L | 432,543 | 132,878 (30.7%) | dispatch 119,440; head 81,789; fetch 65,452; branch 9,191; promote 579 |
| Dhrystone 2L | 423,082 | 103,782 (24.5%) | dispatch 120,563; head 78,585; fetch 74,144; remote 11,812; branch 11,181; promote 565 |

Ideal breakdown: CoreMark int chain ~423k (36%), load-L1 chain
188-203k (16-17%), descriptor phase ~47-51k (4%); Dhrystone int
chain 54-68k, load-L1 40-52k, descriptor phase 10-13k. ISA
improvement surface is integer dependency chains first, then
load-latency chains, then descriptor/phase serialization.
Contract wait ~0, DRAM miss 1.3-2.4%, branch 1.7-3.5%, remote
latency 0.4% (CoreMark 2L) / 2.8% (Dhrystone 2L), replay ~0.

Promote correction effect (attribution only, totals/ideal
unchanged): promote 77,892 -> 4,911 (CoreMark 1L), 88,160 ->
4,863 (2L), 45,284 -> 579 (Dhrystone 1L), 45,221 -> 565 (2L);
the cycles moved mainly to dispatch width, then fetch width
and fiber-head width — the front-end supply root cause.
Remaining promote is refill-episode stage latency (mispredict
redirects 6,894/6,618 CoreMark, 1,340/1,329 Dhrystone; reserve
split capped by each refill instruction's excess).

Reading with sensitivity: drain manifests mostly in
front-end/issue structural categories, but relaxing them
recovers little — wide front-end delta (fetch/dispatch/commit
16, ROB 8192, FIFO/checkpoint 4096) moves CoreMark 1L
1,159,726 -> 1,120,929 (-3.3%) and Dhrystone 1L 432,543 ->
424,190 (-1.9%); ideal LSQ moves totals -0.15% / -0.6%,
confirming contract ~0. Structural drain is distributed
queueing/occupancy interaction across fetch/dispatch/fiber
FIFO/ROB/LSQ at this profile, not a single structure; Dhrystone
ideal IPC 4.9 exceeds fetch/dispatch width 4, so part of its
front-end share is a hard width bound. Lane split lowers the
ideal bound (more dataflow parallelism exposed: Dhrystone
ideal -22% at 2L) while structural drain grows — the 1-vs-2-lane
question is whether the machine can feed the parallelism the
compiler exposes.
