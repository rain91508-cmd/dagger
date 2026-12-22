# Phase 4 — Hand/fiber allocation, sequencing, and contract selection

Status: design ruled 2026-12-22. No Phase 4 code yet.
The user approved the §8 recommendations by "Continue phase 4"
after the review presentation on 2026-12-22; D1–D12 are ruled
as recorded in §8, with D8 amended as recorded there and in §6.1.
This document specifies how the compiler replaces the Phase 3
memory-home skeleton policy (ruling 35, `llvm-backend.md`) with
real allocation: values resident in fiber registers and hands,
distances computed by construction, PAD equalisation at joins,
memory-contract selection, and eventually multi-lane placement and
prefetch-stream emission. It is grounded in the current state:
GlobalISel stateful selector emitting final-form instructions
(ruling 34), ABI v1 pinned (ruling 36), skeleton loads unknown
mode / class 0 (ruling 37), MC layer complete with byte-identical
assembler parity (Phase 2), Sail model complete with zero execute
stubs and 42/42 tests. Architecture-level forks are collected in
§8 with their ruled outcomes; the body reflects those rulings.
Small pins that implementation forces will follow the
standing ambiguity rule (best judgement, alternatives evaluated,
verdict recorded in `ambiguity-rulings.md`).

Grounding references used throughout: operand and destination
encodings `isa-encoding.md` §1, format tables §2–§5, memory
descriptors §7.5, PAD §7.6, streams §7.7/§7.10, ABI
`llvm-backend.md` ruling 36, fiber rules `fiber-issue.md`
(including the 2026-12-21 hand-export reconciliation), lane model
`clustered-lanes.md` (including its reconciliation), LSQ contract
`lsq-hands.md` (including the alias-class reconciliation), PAD
`pad-equalisation.md`, streams `prefetch-streams.md`.

## 1. Problem reformulation

### 1.1 What allocation means here

A conventional allocator assigns each value a register (or a spill
slot) and the instruction sequence is largely given. DAGGER
inverts both halves. A value is named by *where it was written
relative to where it is read*: a source operand is
(locality, hand, distance) — distance counting writes to that
hand back from the hand's RP at the consuming instruction's
program point (`isa-encoding.md` §1.1), or the fiber register of
the placement fiber (destination mode FIBER, §1.3), or a slot in
the combined load-result window (hands 13–15 in source position,
combined distance 0–95). So allocation is the joint assignment,
for every value and every instruction, of:

- **lane** (0–7 encodable, implementation parameter 1–8, ruling 3;
  hands 0–12 per lane, hands 13–15 global);
- **fiber** within the lane (32 per lane, §1.4), i.e. which
  dependence chain the instruction continues;
- **hand** for each exported value (0 = mailbox/specials overlay,
  1–12 general, 13/14/15 = LDA/STA/STD phases);
- **write position**: the ordinal of the write within its hand's
  write sequence along every path to each use, which is what
  makes a distance encodable at all;
- **sequence**: the linear program order itself, because write
  positions, descriptor/phase ordinal pairing, cursor deltas,
  and contract distances are all facts about that order.

The sequence is not an input to allocation; it is half of the
output. This is the sharpest break from register allocation, and
it is why ruling 34 rejected post-regalloc distance fixing:
distance is a property of the whole intervening write stream,
including loop back-edges, and cannot be repaired locally after
the fact.

### 1.2 Distance pressure, not register pressure

The scarce resources, with their encoding bounds:

| Resource | Bound | Source |
|---|---|---|
| Writes between def and use, one hand | ≤ 31 intervening writes (distance 0–31; hand 0 rotating 0–27, 28–31 are specials) | §1.1 |
| Short second source (RR32) | distance ≤ 7, local only, no specials/remote | §1.2 |
| Load result lifetime | ≤ 95 result-allocating descriptors between descriptor and last use | §1.1 |
| Fiber registers per lane | 32 concurrently meaningful chains | §1.4 |
| Delta placement | forward 0..+1 (16-bit), 0..+3 (32-bit), 0..+7 (RR3/BR.CMP 48-bit); backward/cross-lane needs absolute form or SETF | §1.4, §2–§4 |
| Guaranteed-mode dep distance | LDOP16 hardwired to the store at the anchor; LDOP.X dep field 6 bits | §3.5, §7.5 |
| Alias classes | ≤ 16, class 0 reserved global | §7.5, lsq-hands reconciliation |
| Stream ids visible | 7 (ids 1–7 of the descriptor-stack window) | §7.10 |

Register pressure asks: how many values are live at once?
Distance pressure asks: how many writes to the *same hand*
intervene between a definition and its last use, on every path?
A value can be live across a thousand instructions for free if
its hand is quiet; a value live across forty instructions is
unnameable if thirty-two of them wrote its hand. The allocator's
central quantity is therefore per-hand write density over live
ranges, and its central moves are spreading writes across the
twelve general hands, keeping chain-local values out of hands
entirely (fiber register), and sequencing uses early enough —
breadth-first order (`fiber-issue.md` mechanism 1) is not only
an issue-width choice, it is what keeps distances short.

Two corollaries worth stating plainly:

- **Spilling is not the only, or even the first, remedy.** The
  remedy ladder for a value falling out of reach is: sequence
  the use earlier; move the value to a quieter hand; relay it
  (republish nearer the use — a TAP.S/DUAL export of the chain
  value, or a move through a fiber); rematerialise it
  (constants, address arithmetic); and only then memory-home it
  in a frame slot. Each rung has a different cost shape, and
  the metrics in §7.3 exist to price them.
- **PAD buys path-invariance, not reach.** PAD advances an RP
  by n (≤ 31) minting zero-valued null slots (§7.6). It
  equalises write counts across join paths in O(1) instructions
  per hand (`pad-equalisation.md`) but spends window: every
  padded slot is a slot a live value cannot occupy, and a PAD
  that pushes a frontier within reach of an in-flight reference
  must stall like any allocation. PAD is a join tool, never a
  distance-extension tool.

### 1.3 Failure modes

Allocation can fail, per value or per region, in distinguishable
ways. The design must name them because each has a different
remedy and a different metric:

1. **Reach exhaustion** — too many writes to the value's hand
   before its last use. Remedies: hand reassignment, relay,
   rematerialisation, memory-home.
2. **Fiber exhaustion** — more than 32 concurrently live chains
   in a lane (or the head-array width, once sized, whichever
   binds first). Remedies: false chaining (serialise independent
   nodes onto one fiber — visible in the encoding, costs issue
   parallelism), lane migration of whole fibers (4d), memory-home
   for the coldest chain's live-ins. `fiber-issue.md` names this
   the analogue of register-allocation failure, with head-of-line
   blocking as the silent cost.
3. **Join disagreement** — predecessors arrive with different
   write counts on a live hand, or a phi's producers sit at
   different distances. Remedies: PAD equalisation on the short
   path, republish at the join, slot agreement by construction
   (§4.1), memory-home for that phi.
4. **Loop drift** — write counts per iteration differ by path
   through the body, so a distance valid in iteration *k* is
   wrong in iteration *k+1*. This is join disagreement at the
   back-edge and is the failure post-RA fixing cannot repair
   (ruling 34). Remedy: path-invariant write counts per hand
   per iteration, enforced by construction and checked.
5. **Window overflow** — load results live across more than 96
   result-allocating descriptors; STA positions for guaranteed
   naming beyond the dep field; descriptor/phase ordinal skew.
   Architecturally allocation stalls (ruling 19), but the
   compiler should not emit code whose steady state is a stall:
   remedies are earlier consumption, fewer outstanding loads,
   downgrading contract mode.
6. **Cursor cost** — sequencing that jumps fibers backward or
   across lanes forces SETF or absolute forms (48-bit), taxing
   density. Breadth-first sequencing with delta +1 as the common
   case is the remedy; the delta histogram is a metric.

### 1.4 The fallback contract

Phase 3's memory-home policy is correct for everything the
legalizer accepts, and Phase 4 must never regress below it.
The contract (ruled, D2):

- Fallback is layered, value → block → function, first success
  wins (D2): allocation is attempted per function, and within a
  function per region (block or loop nest), and a failure at one
  scope retries at the next wider scope before giving up.
- Any value, block, or function the allocator cannot place
  falls back to memory-home templates for exactly that scope,
  with hand/fiber state re-established at the boundary
  (`setf 0.0` discipline already exists in the skeleton).
- Fallback is a *measured* outcome, not a silent one: every
  fallback records its failure mode (§1.3) into the metrics
  (§7.3). A fallback rate that does not fall stage over stage
  is a design bug, not bad luck.
- A command-line flag (`-dagger-alloc=off|block|function|full`,
  spellings other than `off` TBD) forces skeleton behaviour for
  bisection and for the differential baseline.
  `-dagger-alloc=off` is retained permanently as that baseline
  (D2), not a bring-up scaffold to be removed. Default-on per
  stage only when that stage's exit criteria (§7) are met.

## 2. Architectural step: virtual DAGGER machine IR

### 2.1 Why a virtual form is needed

The Phase 3 selector emits final-form instructions: placement,
hand, distance, and descriptor fields are packed immediates
chosen inside fixed templates (ruling 34/35). That works
because template-local distances are constants. Real allocation
needs the opposite order: first decide *what* computes *what*
(operations and value flow), then assign placement and sequence,
then compute distances from the resulting write stream, then
encode. Distances cannot be chosen at selection time because
they are not known until sequencing is done.

So Phase 4 inserts a virtual form between selection and
encoding. Selection produces virtual DAGGER instructions whose
operands are virtual values; an allocation+sequencing pass
assigns (lane, fiber, hand, position) and linearises; a final
encoding pass computes distances/deltas/widths and emits the
same final-form instructions the MC layer already encodes.

### 2.2 What a virtual instruction carries

- **Operation**: the DAGGER operation class (RR/RI/CHAIN-able
  ALU, FP48, RR3 FMA/SEL, descriptor, phase write, branch,
  call, LI, RDSPEC, SYS), with funct/rm/kind/size fields that
  are semantic, not positional.
- **Virtual operands**: SSA-like value ids for sources, one
  defined value (or none, for descriptors/branches/stores'
  phases), with type width (s1/s8/.../s64/f32/f64 canonical
  slot form per ruling 41).
- **Chain affinity**: whether the operation can consume its
  fiber's chain value (CHAIN forms, chain-implicit FMA/SEL,
  BR.S) and whether it must produce into the fiber register,
  may export (DUAL), or is a terminal export (HAND) — as
  *constraints*, not decisions. The allocator chooses the
  destination mode (§3.5); selection states what is legal.
- **Memory descriptor identity**: for loads/stores, a descriptor
  node distinct from its phase nodes, carrying size/kind, the
  IR memory access it came from (for MemorySSA queries in 4c),
  and ordinal-pairing constraints: phases bind to the oldest
  awaiting entry, so descriptor/phase relative order among
  themselves is semantics (ruling 37's atomicity relaxes to
  ordinal correctness, §5.1).
- **Placement hints**: preferred lane/fiber continuity (the
  producer chain this op naturally continues), latency class
  (fixed vs variable — variable-latency producers are fiber
  tails, `fiber-issue.md`), and critical-path height for
  sequencing priority.
- **Boundary markers**: calls, returns, block entries/exits,
  phi nodes — the points where ABI state (ruling 36) or join
  agreement (§4) constrains placement.

What it deliberately does *not* carry: distances, deltas,
widths, hand numbers. Those are allocator outputs. If a
virtual instruction ever needs to name a distance, the design
has leaked.

Representation is ruled (D1): MachineInstr pseudos with vregs,
with the allocator as a machine pass. The content above is the
requirement on that representation; distances never enter the
virtual form, which is what keeps the MachineInstr operand model
from fighting distance semantics.

### 2.3 Pipeline placement

Current pipeline (ruling 34, implementation record in
`llvm-backend.md`): IRTranslator → Legalizer → RegBankSelect →
InstructionSelect (final form) → PEI. No scheduling, LICM,
peephole, branch folding, block placement, or RA after
selection; order is semantics.

Phase 4 pipeline (D1):

    IRTranslator → Legalizer → RegBankSelect
      → InstructionSelect (virtual form)
      → Allocation + Sequencing (new DAGGER machine pass)
      → Encoding (distances/deltas/widths → final form)
      → PEI (frame index elimination, as today)

Constraints inherited and kept:

- **No LLVM scheduling/reordering pass runs after selection.**
  The allocator *is* the scheduler; a second scheduler would
  invalidate distances and ordinal pairing silently. This
  remains a hard rule, now with more at stake.
- **Regalloc stays a no-op.** The fictional GPR64 bank exists
  for GISel well-formedness (ruling 50 notes); allocation is
  DAGGER's own pass, not LLVM RA renamed. Ruling 34's rejection
  of the register-class fiction stands.
- **GlobalISelAbort stays on.** Unselected or unallocatable
  input is a loud error or a measured fallback (§1.4), never a
  silent SelectionDAG path.
- Frame pseudos and PEI expansion carry over; the allocator
  must understand frame slots as memory-home locations for
  fallback values, call spills (nothing survives a call,
  ruling 36), and ABI stack slots.

### 2.4 What carries over unchanged

- **Legalizer** (types/actions, libcall registration, ruling 48):
  unchanged. Phase 4 allocates legal operations; it does not
  re-legalize.
- **Call lowering** (ABI v1 slot assignment, sret/aggregate/
  vararg, ruling 36/52): unchanged in contract. Its *emission*
  changes: mailbox publication becomes allocator-sequenced
  exports to lane-0 hand 0 in descending slot order, atomic
  with respect to hand 0, instead of template writes. The ABI
  facts — boundary lane 0/fiber 0, slot *i* at distance *i*,
  nothing survives — are allocator constraints, not allocator
  choices.
- **Frame lowering**: layout unchanged (fixed frames, LR save,
  outgoing area). Frame *size* shrinks as fewer values are
  memory-homed; slot assignment for fallback/spill values
  remains frame lowering's.
- **MC layer**: unchanged. Encoder/decoder/printer/parser and
  the shared form table (129 forms) already encode every form
  the allocator can emit; assembler parity remains the encoding
  oracle. Width selection (§3.6) chooses among existing forms.
- **crt0, runtime, Sail model**: unchanged. Sail remains the
  execution oracle; its contract-breach flags (unresolved
  result read, chain class mismatch, stream misuse) become
  allocator bug detectors, which is what they were built for.

### 2.5 Verification hooks the allocator must ship with

Because a contract or distance bug is silent data corruption,
not a replay (`lsq-hands.md` risks), allocation lands with
checkers, not after them:

- **Distance checker**: re-walk the emitted sequence per path
  class (straight-line, join, back-edge) and assert every
  operand's encoded distance names the intended definition.
  This is a compiler-internal verifier pass, cheap relative to
  allocation, on by default in debug builds and available via
  flag in release.
- **Ordinal checker**: descriptor/phase pairing and
  load-result counting (kind=3 divergence, §1.1) re-derived
  from the emitted stream and compared against allocator
  intent.
- **Differential execution**: every test runs allocated and
  memory-home (`-dagger-alloc=off`) on Sail; outputs and exit
  codes must match exactly (§7.2).
- **Contract verification (D11)**: compiler-internal checkers
  (above) plus Sail breach flags cover 4a–4b; a checked-simulator
  mode (full-CAM verification of guaranteed/chained loads in
  simulation only) lands before guaranteed mode is default-on
  in 4c, where the silent-corruption risk concentrates.

## 3. Allocator design

The allocator runs per function. Within a function it works
region by region (stage 4a: one block; 4b: whole CFG with loop
structure), but the algorithm shape is the same; stages widen
the region and the constraint set, they do not replace the
algorithm.

### 3.1 Fiber formation: path cover with priorities

Input: the virtual-instruction DAG of the region (true
dependences only; memory dependences enter via descriptor
ordering constraints, §5).

- **Chains are true dependence paths.** Every non-head node
  consumes its predecessor's result as chain value
  (`fiber-issue.md` rules). Minimum path cover is polynomial
  (matching-based), but minimum is not the objective: the
  objective is few fibers *subject to* latency class and
  distance feasibility. Ruled (D5): greedy critical-path-first
  cover — longest-latency-weighted path becomes a fiber, remove
  its nodes, repeat. Matching-based cover is an evaluated
  alternative only if greedy metrics disappoint (D5).
- **Boundary rules are hard**: variable-latency producers
  (loads, divides) and control transfers are fiber tails; their
  consumers are heads. Cross-fiber operands are consumed at
  heads only, checked at promotion, stall-in-place — so a
  cross edge into a mid-chain node is illegal formation, not a
  cost.
- **Fan-out**: one consumer continues the producer's fiber;
  other consumers are heads reading the exported hand slot.
  High-fanout values (loop invariants, broadcast constants)
  are hand-resident by construction (§3.2), not forked per
  consumer. The fork-deposit model is superseded; a fork costs
  one hand write (fiber-issue reconciliation).
- **Fiber colouring**: concurrently live fibers are coloured
  onto the lane's fiber registers — budget parameterised by
  `-mattr`, default 32 (D3), so sizing experiments are
  recompiles, not redesigns. Colouring failure is fiber
  exhaustion (§1.3.2): false-chain the coldest pair
  or memory-home a chain's live-ins. In 4a (single block,
  single lane) colouring is trivially bounded; the pressure
  arrives with loops and multi-lane.

### 3.2 Hand assignment

Values are classified by where they must live:

- **Chain-local** (single consumer, same fiber, fixed latency):
  fiber register only, destination FIBER. Costs no hand write,
  no distance. This should be the majority of values in
  straight-line code; the metric is the chain-local fraction.
- **Cross-fiber / cross-block**: exported to a general hand
  (1–12) via DUAL (producer continues) or HAND (terminal).
  Hand choice balances write density: the allocator tracks
  per-hand write counts over each live range and prefers the
  hand whose intervening-write count stays furthest from the
  reach bound — a graph-colouring-like assignment where the
  interference is *write-stream overlap*, not liveness overlap.
  Two values may share a hand freely if their live ranges'
  write streams don't push either out of reach; they may not
  share merely because their live ranges are disjoint in time
  if a join makes the counts path-dependent (§4).
- **Loop invariants and constants**: dedicated quiet hands,
  written once in the preheader, read at growing distance as
  the loop body writes *other* hands. The invariant hand must
  receive zero writes inside the loop (or a path-invariant
  count the distance arithmetic accounts for); this is the
  Clockhands v-hand lesson applied as an allocator rule.
  Constants that are cheap to rematerialise (LI48/LI64, CHAIN
  immediates) compete with hand residence on density.
- **Mailbox (hand 0)**: reserved for ABI publication/capture,
  ECALL sequences, and (4d) interlane export. General values
  do not live in hand 0 within a function: its rotating reach
  is 27, its writes are ABI-atomicity-sensitive, and specials
  overlay it. Exception: short-lived publication staging the
  allocator itself creates.
- **Memory hands (13/14/15)**: never general storage. Writes
  to them are phases; reads are load results. The allocator
  treats them as three more write streams with their own
  reach bounds (96 result window; STA dep field).

Hands 1–12 are soft-partitioned (ruled, D4): reserved
invariant hands, the rest a free pool. Invariant quietness is a
hard rule (§4.2) and is easier to guarantee with reserved hands;
a full partition by class would waste write-density balance.

### 3.3 Sequencing: breadth-first with distance deadlines

Sequencing linearises the region's fibers into program order.
Objectives, in ruled priority order (D5): feasibility >
issue shape > cursor > width.

1. **Feasibility**: every use within reach of its definition
   on every path; descriptor/phase ordinal correctness;
   contract distances encodable.
2. **Issue shape**: breadth-first — independent heads dispatch
   early, dependents later (`fiber-issue.md` mechanism 1) —
   so the head array has ready work and variable-latency tails
   start their latency early. Descriptors allocate as early as
   their contract allows (§5.1).
3. **Cursor economy**: consecutive instructions in the same or
   +1 fiber, so delta forms dominate and SETF/absolute forms
   are rare. Breadth-first round-robin over fibers in colour
   order gives delta +1 naturally when fiber count is stable.
4. **Width economy**: uses sequenced while their distance is
   still ≤ 7 for RR32 src2, immediates folded into RI/CHAIN
   forms, so 16/32-bit forms dominate (§3.6).

Mechanism: list scheduling over fiber heads. At each step the
ready set is fibers whose next node's cross operands are
defined (chain operand is by construction ready in program
order — readiness here is *naming* readiness, not cycle
readiness; the hardware scoreboard handles cycles). Each
pending use carries a **distance deadline**: the number of
further writes its hand can absorb before the use becomes
unnameable. The scheduler picks, among ready heads, the one
whose next instruction has the tightest deadline pressure,
tie-broken by critical-path height, then by cursor delta.
Writing a hand decrements the deadlines of all pending uses of
that hand; a use whose deadline hits zero unscheduled forces
a remedy (relay the value now, before it expires, or
memory-home it) — the scheduler must look ahead enough to
relay *before* expiry, which is why deadlines, not just
feasibility checks, drive the order.

This is deliberately a greedy list scheduler (ruled, D5), not
an exact solver: regions are large, compile time matters, and
the fallback contract (§1.4) bounds the cost of greediness.
Exact or ILP formulations are considered only if greedy
fallback/relay rates are the binding problem. The latency model
for critical-path height is a simple fixed table (load latency
assumption, divide, FP), tuned by metrics, not by cycle claims.

### 3.4 Relay, republish, rematerialise

When a value will expire before its last use:

- **Relay**: read it while still in reach, write it to a
  (possibly different) hand, restarting its distance clock.
  Costs one instruction (TAP.S if it is a chain value, a move
  otherwise) plus a hand write that itself consumes reach of
  other values on that hand. Register Bridging in hardware
  (study report) is the microarchitectural shortcut across
  exactly this instruction; the compiler cannot assume it.
- **Rematerialise**: recompute from still-reachable inputs or
  re-emit a constant. Preferred for LI-class constants and
  address arithmetic whose inputs are invariants. Scope is
  ruled (D12): constants plus address arithmetic, in 4b;
  broader cheap pure recomputation is evaluated by relay-rate
  metrics before it is admitted.
- **Memory-home**: store to frame slot, reload at use. The
  skeleton template, scoped to one value. Always available,
  always correct, most expensive.

Choice among them is cost-modelled (instruction bytes + hand
write pressure + load-window occupancy for the reload) and
counted in metrics: relays per hundred instructions is a
headline density number, directly comparable to the ~35%
mv/nop inflation measured for STRAIGHT in the rename-free
study (14% loop constants + 14% long-life + 6% joins) — DAGGER's
claim is that hands + fibers + PAD shrink all three terms, and
Phase 4 is where that claim gets its first compiler-side
numbers.

### 3.5 Destination-mode choice

Per instruction, after placement and sequencing:

- **FIBER**: chain-local result, single same-fiber consumer.
  Default; cheapest (16-bit CHAIN forms exist only here).
- **DUAL &h**: result continues the chain *and* is read by
  another fiber/block/lane. The export-with-continuation mode;
  payload 0 publishes to the mailbox.
- **HAND &h**: terminal export — producer's chain ends or the
  value is not the chain value (phase writes are HAND/DUAL to
  13/14/15 by definition, §1.3). Also TAP.S for exporting a
  chain value without computing.
- **SPEC**: never allocator-chosen except the stack-adjust
  class (§7.2) and designated writers (SETSP/SETLR/SETTLS);
  specials are written by their owning instructions only.

Mode choice is mostly forced by consumer structure once fibers
and hands are assigned; the genuine choice is DUAL-vs-relay
(export at definition, paying hand-write pressure for the whole
live range, vs export late, paying an instruction) — costed
like §3.4.

### 3.6 Width selection

Width is chosen last, per instruction, from what the operands
allow — length buys operands (`isa-encoding.md` §2–§5):

- **16-bit**: CHAIN (chain value + imm5), SETF, PAD, BR.S,
  TAP.S, RDSPEC, 16-bit descriptors, SYS16. Chain-local
  immediate ops and equalisation live here.
- **32-bit**: RR32 (one full source + src2-short reach 8),
  RI32 (imm7), BR32 (offset15, ruling O11), CALL32, extended
  descriptors. The workhorse width; src2 placement (which
  operand is short) is an allocator decision driven by which
  value is nearer.
- **48-bit**: RR48/FP48 (two full sources), RI48 (imm16),
  RR3 (three full sources, FMA/SEL), BR.CMP, JMP48, LI48
  (imm26). FP pays 48 bits always in v1 (O6) — the density
  metric that reopens O6 is FP bytes/instruction in real code.
- **64-bit**: LI64 (imm42), PFCONF, LDESC, CALL.X, SYS64.
  Constants beyond imm26 and configuration only; every LI64
  is a rematerialisation-vs-residence data point.

Width selection is a local optimisation given distances, but
it feeds back: a 48-bit form's absolute fiber field can rescue
a cursor jump that would otherwise cost a SETF; a 32-bit form's
delta ≤ +3 constrains fiber colouring order. The encoder
therefore reports width/delta costs back into sequencing
tie-breaks rather than treating width as pure aftermath.

## 4. Cross-block allocation

Stage 4b widens the region from block to CFG. Three new
problems: joins, loops, and calls. Calls are already solved
by the ABI; joins and loops are where distance allocation
earns or loses its claim.

### 4.1 Joins and phis: slot agreement

At a join, a value live across it must be nameable by the same
(hand, distance) on every incoming path, or be republished in
the join block before use. Options (strategy ruled, D6):

1. **Agreement by construction**: allocate the CFG so that
   every predecessor leaves each live hand with the same write
   count since the value's definition. This is a constraint
   propagated backward from joins into block allocation:
   per-hand write-count targets at block exits. Where a
   predecessor falls short, PAD equalises (O(1) per hand);
   where it overshoots, the value must have been relayed or
   homed on that path — overshoot cannot be padded away.
2. **Phi as republish**: each predecessor exports its phi
   input to an agreed hand as its last act (DUAL/HAND), so
   the phi value is at distance 0..k by construction at the
   join regardless of earlier history. Costs an export per
   predecessor per phi; simple, robust, the parallel-copy
   analogue. Sequentialisation hazards (phi inputs reading
   hands other phis write) are handled by ordering exports
   after all reads, with a scratch hand for cycles — the
   classic parallel-copy problem in distance form.
3. **Memory-home the phi**: skeleton behaviour for that value.

Ruled (D6): republish-at-join, (2), is the 4b baseline because
it is local and always works; agreement-by-construction, (1),
is the optimisation where write counts already nearly agree,
and its value is priced by the baseline's overhead metric
before it is built; (3) is fallback. The metric is PAD +
republish instructions per join, against the 6% join term in
the STRAIGHT inflation figure.

Cursor discipline at joins is already pinned: the compiler
does not track the cursor across control flow; every join,
call return, and function entry re-establishes it with SETF
or an absolute-fiber long form before any relative form
(isa-outline fiber placement; PAD rides the same anchor, O13).
The allocator emits the prologue; its cost is in the metrics.

### 4.2 Loops

- **Invariants** hoisted to quiet hands in the preheader
  (§3.2); the body must write those hands zero times (or a
  path-invariant number of times, accounted in distances —
  the rule is zero, as a hard allocator rule, because
  path-invariance inside a loop body with internal branches
  is exactly loop drift, §1.3.4).
- **Loop-carried values** (phi at header): the back-edge must
  arrive with the same hand write counts as the preheader
  edge, per iteration. Body allocation therefore runs under
  per-hand write-count *budgets*: each hand's per-iteration
  write count is fixed by the header agreement, and internal
  branches equalise with PAD to the budget. A hand whose
  budget cannot be met on all body paths carries no
  loop-carried value; that value republishes at the latch
  (option 4.1.2 applied to the back-edge) or homes.
- **Induction variables** are chain values in their own fiber
  where possible (CHAIN CADD), exported DUAL when the body
  reads them cross-fiber.
- **Load-result window across iterations**: outstanding loads
  from iteration *k* consumed in *k+1* (software-pipelining
  shape) count against the 96 window across the back-edge;
  4b does not software-pipeline, but the window accounting
  must still be exact for loads hoisted or sunk across the
  header.

### 4.3 Call boundaries

ABI v1 (ruling 36) is absolute: boundary lane 0/fiber 0,
mailbox lane-0 hand 0, **no hand/fiber/load-window value
survives a call**. Allocator consequences:

- Live-across-call values are memory-homed (frame slot) or
  rematerialised after the call. There are no callee-saved
  hands to allocate; this is a deliberate simplification the
  ABI bought, and Phase 4 does not reopen it.
- Argument publication is an allocator-sequenced export burst:
  descending slots to hand 0, atomic with respect to hand 0,
  ending at the call. Argument values must be in reach at
  publication time — a distance constraint like any use.
- Callee entry captures mailbox slots before writing hand 0;
  capture targets are hands/fibers the allocator chooses,
  replacing skeleton capture-to-slot.
- Tail calls remain unimplemented (ABI permits; skeleton
  rejects musttail). Phase 4 does not need them; noted so the
  allocator's call handling does not preclude them.

## 5. Memory: descriptors, phases, contract

Stage 4c. Until then, allocated code keeps ruling 37 semantics
(unknown mode, class 0) with descriptor+phase placement
relaxed from atomic to ordinal-correct (§5.1) — that much is
needed already in 4a for load-result values to be chain inputs.

### 5.1 Descriptor-first scheduling and phase placement

Descriptors are fiber-less, allocate LSQ entries in program
order, snapshot anchor/frontiers, and bind phases by ordinal
at dispatch (§7.5). Allocator rules:

- **Allocate early**: a load descriptor may dispatch as soon
  as its contract fields are decided — its address phase can
  arrive much later. Early allocation starts the contract
  machinery (chain walk stalls on unarrived addresses, unknown
  mode waits for drain) and fixes the result slot's position
  in the 96 window. The cost: window occupancy and anchor
  snapshot taken earlier (more older stores in scope). Default:
  descriptor at the point its address computation
  *starts* (fiber head), phase when the address value is
  exported to hand 13.
- **Phase order is ordinal, not adjacent.** Address/data phase
  writes to hands 13/14/15 bind to the oldest awaiting entry.
  The allocator must emit phases in descriptor order per hand;
  interleaving compute between descriptor and phase, and
  between phases of different accesses, is the point — it is
  how address latency hides. The ordinal checker (§2.5)
  verifies pairing.
- **Reuse+offset**: a descriptor with reuse binds to the
  preceding same-kind descriptor's address + signed offset9
  (−256..+255), consuming no address phase (ruling 14: skips
  PAD nulls). Field-access chains off one base pointer are
  the target pattern; the allocator recognises same-base
  accesses within offset range and chains them, restarting at
  block boundaries (reuse chains do not cross joins — the
  preceding descriptor must be path-invariant).
- **Load-result management**: the result slot is a value like
  any other, with reach 96 counted in result-allocating
  descriptors (kind=3 excluded, §1.1). Consumers read it as a
  source operand (hands 13–15 encoding) or it is relayed to a
  general hand if its live range outlasts the window. A load
  whose result feeds one chain is a fiber tail/head pair
  (§3.1); the consumer head stalls on the scoreboard, or
  speculatively issues under the two-tier rules — compiler
  side, the assume-hit eligibility mark is advisory only and
  4c does not need to emit it (noted as a later tuning knob).

### 5.2 Contract-mode and alias-class selection

Per load, from MemorySSA + alias analysis (`lsq-hands.md`
compiler section), under the alias-class correction (≤16
classes, class 0 global, escaping stores class 0 by ABI rule,
dual merge-walk k∪0, O14):

- **Guaranteed** only where the per-byte sole-producer clause
  is *proved*: single clobbering store on all paths (or
  MemoryPhi producers aligned to the same STA distance on
  every path, each proved), static-offset equal-or-disjoint
  reasoning. Dep distance must be encodable (LDOP16 anchor
  store, or LDOP.X dep ≤ 63) and path-invariant — STA counts
  between producer and load equalised with STPAD at joins.
  A violated guarantee is silent corruption; the bar is proof,
  not likelihood. Guaranteed is static-proof only (ruled, D7):
  no runtime versioning checks in 4c. Guarded fast paths are
  evaluated later only if mode-distribution metrics justify
  their code-size and guard cost. Soundness bar in any option:
  proof or guard, never profile.
- **Chained** where the load's may-alias set fits an alias
  class: classes are may-alias connected components over the
  function's accesses (bridging stores merge classes, overflow
  merges into class 0), each store descriptor carries class +
  link to the newest on-chain store of its class below it
  (STOP16 link head/1/2, else STOP.X 6-bit), chained load
  snapshots frontier[k] and frontier[0]. Class assignment is
  a whole-function analysis; 4c implements it over MemorySSA
  clobbers with the ABI rule that any store escaping the
  analysed region is class 0.
- **Unknown** is the floor: drain to anchor. Always correct,
  no proof burden. Opaque-pointer code will land here often;
  the design goal from `lsq-hands.md` stands — never worse
  than the fallback it replaces.
- **None** where MemorySSA clobber is live-on-entry and no
  in-function store can produce the bytes. Narrower than it
  looks: any class-0 store older than the load that may alias
  disqualifies it. Emit none only under the same
  proof standard as guaranteed.

Mode distribution over real code (guaranteed/chained/unknown/
none fractions, walk lengths) is a headline 4c metric: it
prices the LSQ-hands idea compiler-side, complementing the
hardware argument.

### 5.3 Conditional memory operations

No predicated allocation in v1 (O12). Conditional store =
branch around descriptor+phases vs STPAD; conditional load =
branch around descriptor+address phase vs PAD 13 (null zero
result) plus select (§7.5, §7.6). Allocator obligations:
both paths leave STA/LDA counts identical (equalisation),
result-window position identical, and the select predicate
in reach. The cost — branch + PAD + select per conditional
access, and window slots spent on nulls — is measured
specifically, because it is the evidence that reopens O12.

## 6. Multi-lane and streams (staged last)

### 6.1 Multi-lane (4d)

Entry criteria: 4b/4c stable on the full test
suite, single-lane fallback rate and fiber-exhaustion rate
measured, and a workload set where single-lane issue shape is
plausibly the limit (wide DAGs: unrolled loops, independent
chains). Lane binding is architectural and absolute for v1
(`clustered-lanes.md`); hardware never re-homes a fiber.

- **Lane count**: parameterised, default 2 (ruled, D8).
  Encoding allows 8; proven clustered designs are 2–4
  (`clustered-lanes.md` open parameters).
- **Partition objective (D8, amended)**: lane partitioning
  jointly minimises interlane communication and maximises
  utilisation/load balance, and the balance between the two is
  an explicit tradeoff decision, not a single metric optimised
  silently. The terms are defined as follows:
  - *Communication is activity-weighted*: cut edges are weighted
    by execution frequency (profile data or loop-depth estimate),
    not counted as static edges — a cold cross-lane edge and a
    hot one are different costs.
  - *Balance is slack-weighted*: per-lane load is weighted by
    slack/criticality (with hand write density and unit mix —
    symmetric lanes v1), not raw instruction count, so lanes
    finish together where it matters rather than merely holding
    equal numbers of instructions.
  - *Distance reach is a feasibility constraint, not a cost
    term*: a remote read that cannot name its export within
    reach (below) makes the partition/sequence infeasible; it
    is not a penalty the objective may trade away.
  - *Rematerialisation is priced per value* against the
    remote-read (and import-once relay) cost: a value cheap to
    recompute on the consuming lane need not cross lanes at all.
  - *Objective formulation is decided from the mechanism before
    algorithm choice*: per-consumer directed cost versus
    hypergraph net cost under import-once relaying (below) —
    the two price a multi-consumer value differently, and which
    one matches the hardware/compiler mechanism is settled
    before any partitioner is picked.
  - *Partition unit*: exactly the values the allocator places,
    at the same granularity the allocator places them — no
    separate coarser region unit and no finer split than
    placement itself makes.
- **Measurement before sophistication (D8, amended)**: cut
  versus lane count k is measured on representative code before
  any partitioner sophistication is built, under a
  pre-registered decision rule: the shipping tradeoff and the
  benchmarks it is judged on are stated before measuring, so
  the result decides rather than rationalises. Hands 13–15 and
  the LSQ stay global; memory order is one sequence for the
  thread regardless of lane.
- **Fork/join**: producer exports to its own hand 0 (DUAL/HAND
  payload 0); consumers read remotely (locality=1, that
  lane's hand 0 window, reach 27 rotating slots). Remote
  distance binds at dispatch against the producer counter at
  the consumer's program point (ruling 1, user-confirmed) —
  so cross-lane sequencing skew is a compiler-visible
  quantity: the consumer's program point determines which
  export it names, and producer exports after that point are
  unnameable from it. Partitioning must therefore co-sequence
  producer and consumer regions, not merely assign lanes.
- **Repeated remote reads** of one value argue for importing
  it once (relay into a local hand at first read) over
  repeated cross-lane reads — the clustered-lanes compiler
  obligation, restated in export terms. Hand-0 export write
  bandwidth and wrap-pinning backpressure are the scarce
  resources (clustered-lanes reconciliation).
- **Calls remain lane-0 boundaries** (ruling 36). Multi-lane
  regions are intra-function; a call collapses to lane 0 and
  re-forks after return if profitable. This bounds 4d's
  benefit to leaf-ish, loop-heavy functions first — acceptable,
  and measured before any ABI discussion.

The partitioning algorithm itself (greedy versus graph
partitioner) is chosen only after the objective formulation
and the cut-vs-k measurement above (D8); it is not pre-committed
here.

**Objective formulation (decided 2026-12-22, before measurement,
per the D8 amendment).** The mechanism prices a multi-consumer
value in three distinct parts, so the objective is a mixed
hypergraph form, neither pure per-consumer directed nor pure
net cost:

- *Export term (per value, once)*: a value consumed on any lane
  other than its producer lane must be exported to its producer
  lane's hand 0 (DUAL/HAND payload 0). Hand-0 write bandwidth
  and the 28-slot rotating window are the scarce resources, so
  this is priced once per value regardless of consumer count:
  1.0 instruction-equivalent.
- *Per-consuming-lane term (capped)*: each consuming lane
  either remote-reads per consumer (locality=1 operand; priced
  0.5, covering the full-operand encoding pressure and the
  cross-lane scoreboard wait) or imports once (one relay
  instruction into a local hand, 1.0, after which reads are
  local). The lane term is therefore
  `min(1.0, 0.5 * consumers_on_lane)` — the import-once cap is
  exactly where pure per-consumer pricing would overcharge and
  pure net pricing would undercharge.
- *Rematerialisation cap (per value)*: if the value is
  rematerialisable (D12 scope) at clone cost `r`, the cut price
  of the value is capped at `r` and the allocator recomputes on
  the consuming lane instead of crossing lanes.
- *Activity*: every term is multiplied by the segment activity
  estimate `10^min(loop_depth,3)` (profile data when available
  replaces the estimate). Within one segment activity is a
  common factor; it decides whether a segment is worth
  splitting at all and weights the aggregate metrics.
- *Balance*: per-lane slack-weighted load, node weight
  `latency * (2 - slack/(slack+4))` with
  `slack = critical_path - (level + height)`, so critical-path
  nodes weigh up to twice off-path nodes of equal latency.
- *Scalarisation (the explicit tradeoff)*: minimise
  `J = activity * (cut + lambda * max(0, max_load - mean_load))`
  with `lambda = 0.5` instruction-equivalents per unit of
  slack-weighted imbalance; sensitivity at lambda in
  {0.25, 0.5, 1.0} is reported with the measurement. Reach
  (remote distance <= 27 in the producer hand-0 window) is a
  feasibility constraint on refinement moves and on the final
  schedule, never a term in J.
- *Partition unit*: the chain (fiber), which is the granularity
  at which the allocator places compute; splitting a chain
  would destroy chain-local fiber reads, the cheapest operand
  form. Chainless nodes are pinned by mechanism (capture/
  publish/branch to lane 0, the ABI mailbox lane; memory phases
  follow their source value's lane, descriptors are fiber-less
  and hands 13-15 global).

**Pre-registered decision rule (2026-12-22, stated before any
partitioner or cut-vs-k result).** Benchmarks: the
`llvm/tests/alloc_metrics.py` corpus (same 15 files as the 4c
record) plus directed wide-DAG tests (independent chains split
across lanes, fork/join, remote read, rematerialise-vs-remote).
Multi-lane ships as the default (2 lanes, D8) if and only if
all of the following hold on that corpus: (1) every suite in
the 4d test list is green allocated multi-lane, single-lane,
and baseline, differentially identical on Sail, checked-contract
clean; (2) corpus density regression versus the 4c record is at
most +2% instructions and +2% bytes in total; (3) aggregate
activity-weighted cut per activity-weighted node at k=2 is at
most 0.10; (4) activity-weighted slack-load imbalance
(max/mean over lanes, multi-lane segments) is at most 1.4;
(5) remote reads per emitted instruction on the corpus are at
most 0.05. If any condition fails, the default stays 1 lane
with multi-lane opt-in by flag, and the failing condition is
recorded in the stage record. Cut at k=4 is measured and
reported (Rent-regime read: cut-fraction growth from k=2 to
k=4) but does not change the D8 default. Partitioner
sophistication: greedy graph-growing + FM refinement is the
baseline; multilevel is considered only if best-of-8-restart FM
improves aggregate activity-weighted cut by at least 20% over
the single greedy+FM run, indicating local-minimum sensitivity
that sophistication could actually buy back.

### 6.2 Prefetch streams (4e)

Emission policy is ruled (D9): LDESC-first for regions,
PFCONF for single streams — but the whole stage is gated by
the entry criteria below, and thresholds (minimum trip count,
pattern confidence) are set from corpus data, not guessed now.

Entry criteria: 4c contract selection stable (streams trigger
from load descriptors; granularity latches from the triggering
load's size, §7.7), loop analysis available in the backend
pipeline, and a memory-bound workload in the corpus where
streams could plausibly pay. Compiler obligations from
`prefetch-streams.md`, restated as allocator work:

- **Pattern identification**: affine 1D and 2D-tiled access
  patterns in loop nests (LoopAccessAnalysis-class machinery);
  indirect/chained streams are explicitly out of v1.
- **Descriptor allocation**: region-local PUSH n at entry
  (n = region's own need, ids from 1, caller high ids spill
  and resume on POP), LDESC for bulk setup over one base,
  PFCONF for single streams; POP n at exit, pfsp balance
  preserved across calls (ruling 36). At most 7 visible ids;
  nested regions compose via the descriptor stack (§7.10).
- **Trigger choice**: normally the demand load at the
  pattern's current position; stream field on its descriptor,
  element size consistent with the latch (mismatch is a
  contract violation, ruling 25). Kind=3 descriptors for
  one-off prefetches where no stream is warranted.
- **Restraint**: configure only proven patterns over ranges
  safe to touch speculatively (cacheable-only fill and
  drop-on-fault make forged/wrong descriptors harmless to
  correctness, §7.10, but not to bandwidth); short-trip loops
  left unconfigured. Hardware degree control throttles timing;
  the compiler owns pattern truth.
- **Evaluation honesty**: Sail models watermark/window state
  but fills are hint-only functionally — stream *benefit*
  cannot be measured on Sail. 4e exit criteria are therefore
  correctness (state machine, spill/refill, overflow traps)
  plus emission-cost metrics; performance claims wait for a
  cycle model. This limitation is stated now so 4e is not
  oversold later.

### 6.3 Future exploration: unknown-mode ratio (logged 2026-12-22)

The 4c contract mode distribution over the corpus (94 user
loads: unknown 79.8%, none 12.8%, guaranteed 7.4%, chained 0%)
is high enough to name as a future exploration in its own
right, separate from the 4d/4e stage sequence. Downgrade
reasons at 4c: volatile=37, call/gap=30, no-proof=6, link=2.
Hypotheses for the unknown mass, in expected order:

- *Volatile/MMIO denominator*: over a third of the unknown
  loads are volatile, where unknown is arguably the correct
  floor and no proof attack applies; the ratio over
  non-volatile loads is the honest headline and should be
  reported alongside.
- *Unknown-pointer loops*: string/memcpy shapes load through
  pointers with no provenance, so no sole-producer or
  class-disjointness proof exists in-function; chained mode
  never fires on the corpus for this reason.
- *Post-call downgrade*: loads after a call/gap lose their
  producer proof (call/gap=30) even when the accessed object
  is frame-private or otherwise provably untouched by the
  callee.
- *Loop-carried producers unproved*: MemoryPhi-style aligned
  producers across joins and per-iteration STA regions
  (ruling 78) downgrade loop-carried guaranteed/chained
  proofs that a phi-aware producer identity could carry.
- *Alias-class granularity*: may-alias components merge to
  class 0 / overflow coarsely; finer component splitting
  (field-sensitive, size-sensitive) could admit chained walks
  that currently downgrade on link/class grounds.

Candidate attacks, cheapest first: (1) report the
non-volatile mode distribution and enlarge the corpus before
optimising against 94 loads; (2) MemoryPhi aligned-producer
proof across joins (producer identity through phi edges where
every incoming edge names the same STA-relative producer);
(3) restrict/noalias exploitation — IR `noalias`/`restrict`
and TBAA metadata as provenance inputs to the component
analysis, proof-grade only where the metadata semantics are
contractual; (4) interprocedural summaries (callee
may-write sets) to retire post-call downgrades for
frame-private and summary-disjoint objects; (5) runtime
versioning per D7(b) — guarded fast path with a checked
producer identity — only if the static attacks leave a
measured residue worth the code-size and guard cost. Metric
to move: contract mode distribution (unknown share over
non-volatile user loads) on a larger corpus, with downgrade
reasons re-censused per attack; no attack ships on
mode-distribution movement alone without checked-simulator
cleanliness (D11).

#### 6.3 exploration record (2026-12-22)

Attack 1 (re-baseline + census) landed first. Tooling:
`-dagger-alloc-dump-contract` prints one census line per user load
(mode, downgrade reason, provenance base, loop/accessibility facts,
may-alias producer shape, gap shape);
`llvm/tests/contract_census.py` classifies every unknown load by
cause; `alloc_metrics.py` now reports the non-volatile distribution alongside all loads. Corpus is
the alloc_metrics corpus unchanged (94 user loads).

Re-baseline: all loads none=12 (12.8%), unknown=75 (79.8%),
guaranteed=7 (7.4%), chained=0. Non-volatile headline (57 loads):
none=12 (21.1%), **unknown=38 (66.7%)**, guaranteed=7 (12.3%),
chained=0. The volatile denominator is 37 loads, 34 of them fp.c
volatile locals; unknown is the correct floor there.

Cause census of the 75 unknown loads (priority order in the census
script; allocator downgrade reasons volatile=37, call/gap=30,
no-proof=6, link=2):

| cause | count | shape |
|---|---:|---|
| volatile | 37 | fp.c volatile locals (34), mem.c volatile sizes (3) |
| unknown-pointer loop | 12 | memcpy/memmove byte loops (6), mini_printf va_arg/fmt loads (6) |
| post-call | 10 | sret/intrinsic producer loads (args.ll/mem.ll, 6), mem.c post-libcall global loads (4) |
| unknown-pointer | 10 | vsum unrolled va_arg loads |
| template-gap | 4 | abi.c frame/global loads behind the va_start template gap, no may-alias producer |
| loop-carried | 2 | mini_printf frame byte loads, producer on a conditional loop path |

Two census corrections to the hypotheses above: the call/gap=30
mass is mostly not post-call in the summary sense -- 22 of the 38
non-volatile unknowns are abi.c varargs loads behind the va_start
template gap (vsum 11, mini_printf 11), and the 6 args.ll/mem.ll
post-call loads have their producer in the callee/intrinsic, where
none would be an unsound claim and guaranteed dep is unnameable
across an unknown STA count. The summary-attackable residue is the
mem.c global loads plus the va_start gap refinement (the gap writes
only the frame save area). Per-attack results follow in this
section; the metric is non-volatile unknown share, with all-loads
reported for continuity. Stop rule per attack: under 2 percentage
points of movement, record and move on.

Attack 2 (MemoryPhi aligned-producer proof) landed: a covering
producer set proves guaranteed mode when every path's last may-alias
store is in the set (exact CFG reachability avoiding candidate
positions) and members align at one STA distance -- join branches
grouped by dep, or a loop-carried store at the per-iteration aligned
distance with a preheader producer aligned for the first iteration.
The same set proves chained mode without dep alignment when all
members share the load's alias class (frontier[k] snapshots a
covering member; walk stops at full coverage). Position alignment,
not identity, per lsq-hands.md. Directed tests: aligned join and
loop-carried guaranteed, misaligned join and missing-preheader
negatives downgrade to unknown, all checked-contract clean and
differential-identical vs baseline. Corpus movement: **0 loads**
(non-volatile unknown stays 38/57 = 66.7%; the 2 loop-carried
mini_printf loads have no static cover, so no aligned set exists).
Under the 2-point stop rule; recorded and moving on.

Attack 3 (restrict/noalias/TBAA exploitation) landed: formal
captures carry argument identity and the parameter noalias flag into
provenance (call-return captures are never tagged); based-on-argument
accesses form alias-class components; noalias disjointness is
claimed only against known objects and other arguments, never
against a loaded pointer that could be based on the argument.
Single-scope alias.scope/noalias lists and TBAA access tags ride
load/store VOP aux as small ids; TBAA disjointness is the scalar
subtree rule (omnipotent char still aliases everything).
Multi-scope lists encode no claim. Directed tests: restrict loop
load none vs non-restrict unknown, TBAA-disjoint none,
alias-scope-disjoint none. The runtime memcpy/memset signatures now
carry the C-standard restrict qualification (dagger.h, string.c,
libc.ll noalias parameters; memmove correctly excluded). Corpus
movement: **2 loads** (both memcpy loop loads to none; memmove
stays unknown), non-volatile unknown 38/57 (66.7%) -> 36/57
(63.2%), all-loads unknown 75/94 -> 73/94.

Attack 4 (interprocedural summaries and gap refinement) landed:
per-function memory-effect summaries (written argument indices,
written globals, unknown-write flag; fixpoint over the module,
declared callees from memory-effect attributes then C library name
semantics for memcpy/memmove/memset/memcmp/strlen/strcmp), with the
ABI-implicit sret write for aggregate returns over 16 bytes counted
as a write through argument 0. A single-direct-call gap clobbers a
global load only when the summary can reach that global, with
publish provenance deciding written-argument identity on simple
signatures (sret/byval/aggregate arguments bail to clobber). A
va_start-only gap writes frame save area and the va_list alloca, so
it does not clobber global or restrict loads. Chained mode still
treats every gap store as frontier pollution; guaranteed dep across
a call remains unnameable. Directed tests: pure callee none,
write-through-other-global none, write-through-this-global and
unknown callee downgrade, global load after va_start none. Corpus
movement: **2 loads** (mini_printf global byte loads after
va_start), non-volatile unknown 36/57 (63.2%) -> 34/57 (59.6%),
all-loads unknown 73/94 -> 71/94. The mem.c post-memcpy data load
does not move: its in-function producer dominates across a region
boundary, so none is blocked by the producer and guaranteed dep
across the call is unnameable.

Attack 5 (D7(b) runtime versioning) is a priced deferral, not an
implementation. Residue after attacks 2-4 is 34/57 non-volatile
unknown (59.6%); all-loads 71/94 unknown (75.5%), of which 37 are
volatile, the correct floor. The versionable subset is small: the
4 memmove loop loads (libc.ll/string.c duplicates) are the only
residue a range-disjointness guard converts, 7.0 points of the
non-volatile denominator if every copy converted, while the static
load count grows because the slow path keeps its unknown loads.
The rest is not guard-shaped: va_arg loads (20) have producers in
the va_start save area / caller stack area reached through memory,
post-call producer loads (10) have dep positions a guard cannot
name, and the 2 loop-carried mini_printf loads need index
reasoning, not a runtime check. Pricing experiment (clean-room
memmove kernel, allocated): plain 214 insns/970 B with both loop
loads unknown; manually versioned with a disjoint-range guard and
a restrict fast loop 321 insns/1428 B (+50% insns, +47% bytes),
fast-path load none, slow-path loads still unknown. With no cycle
model to price the latency the fast path buys against ~1.5x code
size on the versioned function, D7(b) stays deferred until either
a cycle model or a wider corpus with a material versionable share
exists. Static proof (attacks 2-4) plus restrict annotation
remains the cheaper sound route.

Exploration summary (non-volatile unknown share, 57 loads;
all-loads unknown of 94 in parentheses):

| attack | before | after | movement |
|---|---|---|---|
| 1 census | 38/57 66.7% (75) | 38/57 66.7% (75) | baseline |
| 2 aligned producer | 66.7% (75) | 66.7% (75) | 0 loads, stop rule |
| 3 restrict/noalias/TBAA | 66.7% (75) | 36/57 63.2% (73) | 2 loads, -3.5 pt |
| 4 summaries/gap refinement | 63.2% (73) | 34/57 59.6% (71) | 2 loads, -3.5 pt |
| 5 D7(b) versioning | 59.6% (71) | 59.6% (71) | priced deferral |

Final distribution: non-volatile none 16 (28.1%), unknown 34
(59.6%), guaranteed 7 (12.3%), chained 0; all-loads none 16
(17.0%), unknown 71 (75.5%), guaranteed 7 (7.4%), chained 0.
What remains unknown and why: volatile 37 (floor); va_arg loads
20 (producer through va_list memory, no static cover); post-call
producer loads 10 (sret/intrinsic/libcall producer, dep across the
call unnameable, chained frontier polluted by callee stores);
memmove loop loads 4 (overlap legal, D7(b) deferred above);
template-gap frame loads 2 (va_start is the producer);
loop-carried mini_printf loads 2 (no static cover).

### 6.4 TODO: 4-lane configuration needs investigation (logged 2026-12-22)

TODO (user, 2026-12-22): the 4-lane configuration needs
more investigation and improvement. Private benchmark
evidence (numbers only; no benchmark source in this repo):
CoreMark 4-lane uptake 1.8% (5 accepted segments) vs
39.3% at 2 lanes, Dhrystone 4-lane 0 accepted segments;
both validate correctly, and the few accepted 4-lane
segments genuinely use lanes 2-3, so this is not a silent
cap. Prime suspect: the acceptance imbalance gate
Max/Mean(K) <= 1.4 does not rescale with K (heaviest lane
must be <=70% of load at K=2 but <=35% at K=4) and counts
pinned lane-0 work against it; decline reasons are lumped
in one counter, so which gate binds is not proven. This
measures the gate, not 4-lane potential (benchmark DAG max
widths 31 and 15). Prerequisites before 4-lane potential
is measurable: rescale the imbalance gate with K, exclude
pinned lane-0 work from it, split decline counters per
gate, then re-measure uptake/balance/cut on the corpus
plus private benchmarks. 2 lanes remains the shipped
default until that evidence exists.

## 7. Staged plan 4a–4e

Each stage: scope, exit criteria, tests. Stages are cumulative
and flag-gated (§1.4); a stage is default-on only when its
exit criteria pass. Dagger-repo docs and metrics land per
stage; LLVM fork commits stay local on branch `dagger`, as in
Phases 2–3.

### 7.1 Stages

**4a — Single-lane intra-block allocation.**
Scope: virtual MI (§2), fiber formation + hand assignment +
sequencing + width selection within one block, lane 0 only,
unknown-mode/class-0 memory with ordinal-correct phase
placement, block-entry state = skeleton state (values arrive
from frame slots/mailbox capture, leave to frame slots),
layered fallback (D2) exercised at value/block scope. No
joins reasoning, no PAD, no contract selection.
Exit: C suite + IR codegen suite pass allocated and
differentially vs memory-home; distance/ordinal checkers
clean; density metrics (§7.3) reported for the suite;
fallback rate measured with failure modes classified.

**4b — Cross-block, phis, loops.**
Scope: CFG-wide allocation, republish-at-join baseline (§4.1,
D6), PAD equalisation, SETF prologues, loop invariants and
back-edge budgets (§4.2), call-boundary handling per §4.3
(capture to hands, live-across homing/rematerialisation),
rematerialisation of constants and address arithmetic (D12).
Exit: fib/mem/abi C tests fully allocated across blocks
(including recursion); loop kernels (array sum, memcpy-class)
allocated with zero in-loop invariant-hand writes; join
overhead metric reported; differential suite green.

**4c — Memory contract.**
Scope: MemorySSA-driven mode selection, alias-class
assignment and chain links, guaranteed-mode proof (static-proof
only, D7) + STA equalisation, reuse+offset chaining,
branch+PAD conditional ops, load-result window management
under contract modes.
Exit: mem.c and memory IR tests allocated with nonzero
guaranteed/chained fractions and zero contract breaches under
Sail's checked flags; checked-simulator full-CAM mode (D11)
landed before guaranteed mode is default-on;
mode-distribution and walk-length metrics reported;
conditional-access overhead measured for O12.

**4d — Multi-lane.**
Scope: lane partitioning under the amended D8 objective
(§6.1) — objective formulation and cut-vs-k measurement under
the pre-registered decision rule before partitioner
sophistication — mailbox fork/join, remote-read sequencing,
import-once relaying; lane count parameterised, default 2 (D8).
Exit: a wide-DAG kernel set allocated across ≥2 lanes,
correct on Sail (lane count parameterised), activity-weighted
cut, slack-weighted balance, and hand-0 export metrics
reported; single-lane code unchanged when partitioning
declines.

**4e — Streams.**
Scope: pattern identification, LDESC-first emission with
PFCONF for singles (D9), PUSH/POP, trigger selection, kind=3
one-off prefetches; gated by the §6.2 entry criteria.
Exit: stream state-machine correctness on Sail (spill/refill
survival across calls, overflow trap, granularity latch),
emission-cost metrics; no performance claim (§6.2).

### 7.2 Tests

- **Existing suites, every stage**: MC parity
  (`llvm/tests/run_parity.sh`), Sail `make test` 42/42,
  IR codegen (`run_codegen.sh`), C tests (`run_c_tests.sh`,
  -O0/-O2), each run allocated and with `-dagger-alloc=off`,
  outputs/exit codes identical.
- **Benchmarks vs memory-home baseline on Sail ISS**:
  Dhrystone/CoreMark-class benchmarks compiled freestanding,
  plus the C suite kernels. Licensing is ruled (D10): vendor
  nothing with unclear licence — fetch-at-test-time or
  clean-room kernels in-repo, recorded in the test script;
  CoreMark is not vendored (EEMBC terms). Sail is
  functional, so the comparison is instruction count, byte
  count, and dynamic instruction mix — not cycles. Any
  cycle claim waits for a cycle-level model; the docs will
  say so wherever numbers appear.
- **Directed allocator tests**: per failure mode (§1.3) —
  reach exhaustion forcing relay, fiber exhaustion forcing
  false chaining, join disagreement forcing PAD, loop drift
  rejection, window overflow forcing early consumption —
  each a small IR/C case with expected metric signature, so
  remedy paths are tested, not just happy paths.
- **Checker tests**: distance/ordinal checkers fed
  deliberately corrupted sequences must reject them.

### 7.3 Density and quality metrics

Reported per stage, per benchmark, allocated vs memory-home
baseline (and vs RISC-V equivalent where a fair comparison
exists):

- bytes/instruction and total text bytes; instructions per
  source-level operation (dynamic count on Sail);
- width histogram (16/32/48/64) — FP bytes/instruction
  separately, feeding **O6** (FP below 48 bits);
- conditional-access overhead (branch+PAD+select bytes and
  window slots), feeding **O12** (predicated allocation);
- PAD instructions per join, relays per 100 instructions,
  republish exports per phi — the three STRAIGHT-inflation
  terms (joins, long-life, constants) measured DAGGER-side;
- chain-local fraction, cross-fiber export fraction,
  delta histogram (+0/+1/other/SETF), fiber count per region;
- fallback rate by failure mode (§1.3), per function;
- contract mode distribution, alias-class count/occupancy,
  chain walk lengths (static bound), reuse-chain length;
- hand write-density maxima (closest approach to reach
  bound), load-window occupancy maxima.

Metrics are compiler-emitted (remark/stats output), collected
by a script in `llvm/tests/`, and recorded in this document's
stage records as they land — not reconstructed after the fact.

## 8. Decisions D1–D12 (ruled 2026-12-22)

Architecture-level forks, ruled 2026-12-22: the user approved
the recommendations below by "Continue phase 4" after the
review presentation, with D8 amended as recorded in its entry
(WAVE partitioning input and the user's tradeoff framing).
Each entry shows the ruled outcome first, then the alternatives
considered and the rationale. Small pins during implementation
follow the ambiguity rule; these do not.

**D1. Virtual MI representation — RULED: MachineInstr pseudos
with vregs, allocator as a machine pass.**
Alternatives considered: (b) DAGGER-owned side IR between
selection and a final MachineInstr emission; (c) allocator
inside the selector (stateful, no virtual form — selection and
allocation fused). Rationale: (a) reuses verifier, frame-index,
and PEI machinery; pseudos already carry frame state today
(ruling 50). Risk: MachineInstr operand model fights distance
semantics; mitigated because distances never enter the virtual
form (§2.2).

**D2. Fallback granularity and flag default — RULED: layered
fallback, value → block → function, first success wins;
`-dagger-alloc=off` retained permanently as baseline.**
Alternatives considered: (a) per-value fallback only; (b)
per-block; (c) per-function. Cost of the ruled option: boundary
state re-establishment at each fallback edge, already designed
(§1.4). `-dagger-alloc=off` is the permanent
baseline/bisection mode, not a bring-up scaffold.

**D3. Fiber budget assumption — RULED: parameterised `-mattr`,
default 32.**
Encoding allows 32 fibers/lane; head-array width is an open
microarchitecture parameter (`fiber-issue.md`). Alternatives
considered: (a) compile for the full 32 unconditionally; (b) a
conservative budget (e.g. 16) with the remainder as headroom.
Rationale for (c) parameterised like lanes (ruling 31), default
32: sizing experiments are recompiles, not redesigns.

**D4. Hand partitioning — RULED: soft partition — reserved
invariant hands, rest free.**
Alternatives considered: (a) free pool 1–12; (b) partitioned by
class (invariant / cross-fiber / relay-scratch). Rationale:
invariant quietness is a hard rule (§4.2) and easier to
guarantee with reserved hands; full partition wastes
write-density balance.

**D5. Sequencing objective and solver strength — RULED: greedy
list scheduling, feasibility > issue shape > cursor > width.**
Alternatives considered: (b) density-first weighting; (c)
exact/ILP per region — considered only if greedy fallback/relay
rates are the binding problem; metrics decide. The latency
model for critical-path height (load latency assumption,
divide, FP) is a simple fixed table, tuned by metrics, not by
cycle claims.

**D6. Join strategy — RULED: republish-at-join baseline.**
Agreement-by-construction is the optimisation (§4.1), built
only once the baseline's overhead metric prices its value.
Alternatives considered: (b) agreement-first with PAD,
republish only on failure; (c) memory-home phis until 4c.
Rationale: republish is local and always works.

**D7. Contract aggressiveness — RULED: guaranteed mode on
static proof only.**
Alternatives considered: (b) plus runtime versioning checks
with guarded fast path — evaluated later only if
mode-distribution metrics justify its code-size and guard cost;
(c) chained-first, guaranteed only for same-base static
offsets. Soundness bar is not negotiable in any option: proof
or guard, never profile.

**D8. Multi-lane target — RULED: parameterised, default 2;
partition objective amended (below).**
Alternatives considered: (a) 2 lanes fixed; (b) 4 lanes fixed.
Amendment (WAVE partitioning input + user tradeoff framing;
§6.1 carries the design text): the lane partition objective
jointly minimises interlane communication and maximises
utilisation/load balance, as an explicit tradeoff decision —
not a single metric optimised silently. In particular:

- cut is activity-weighted (execution frequency via profile or
  loop-depth estimate), not static edges;
- balance is slack-weighted, not raw instruction count;
- distance reach is a feasibility constraint, not a cost term;
- rematerialisation is priced per value against remote-read
  cost;
- the objective formulation — per-consumer directed cost vs
  hypergraph net cost under import-once relaying — is decided
  from the mechanism before algorithm choice;
- cut versus lane count k is measured on representative code
  before partitioner sophistication;
- the decision rule is pre-registered: the shipping tradeoff
  and benchmarks are stated before measuring;
- the partition unit is exactly the values the allocator
  places, at the same granularity the allocator places them.

The partitioning algorithm (greedy vs graph partitioner) is
chosen after that formulation and measurement, once 4b metrics
show DAG widths; it is not pre-committed.

**D9. Stream emission policy — RULED: LDESC-first for regions,
PFCONF for singles, gated by the 4e entry criteria.**
Alternatives considered: (a) PFCONF only; (c) kind=3 one-off
only, no configured streams. Rationale: (b) per descriptor-
stack design intent; the §6.2 entry criteria gate the whole
stage, and thresholds (minimum trip count, pattern confidence)
are set from corpus data, not guessed now.

**D10. Benchmark corpus — RULED: vendor nothing with unclear
licence; CoreMark is not vendored.**
Dhrystone/CoreMark-class sources and the kernel set
(memcpy-class, array reductions, FP kernel for O6,
conditional-access kernel for O12) are obtained by
fetch-at-test-time or written as clean-room kernels in-repo,
recorded in the test script. CoreMark specifically is not
vendored (EEMBC terms).

**D11. Contract verification strength — RULED: compiler-
internal checkers (§2.5) + Sail breach flags, with a
checked-simulator full-CAM mode before guaranteed mode is
default-on.**
Alternatives considered: (c) formal allocator verification —
out of scope for Phase 4. The checked-simulator mode (full-CAM
verification of guaranteed/chained loads in simulation only, as
`lsq-hands.md` recommends) lands before guaranteed default-on
in 4c, where the silent-corruption risk concentrates;
checkers + breach flags cover 4a–4b.

**D12. Rematerialisation scope — RULED: constants + address
arithmetic, in 4b.**
Alternatives considered: (a) constants only; (c) any cheap
pure recomputation with reachable inputs — evaluated by
relay-rate metrics before admission. Interacts with the D4/D5
cost model.

## 9. What this design does not decide

- Microarchitecture sizing (head-array width, lane count as
  built, walk budget, queue depths): compiler parameterises
  (D3/D8), hardware sizing is separate work.
- Atomics/FENCE/MMIO (O4/O5): allocator emits no ordering
  operations; memory contract is single-thread total order
  until the memory model lands.
- Predicated allocation (O12) and FP-below-48 (O6): Phase 4
  produces the density evidence; reopening them is a ruling,
  not an allocator choice.
- Tail calls, VLA/dynamic alloca, TLS globals, exceptions:
  skeleton limitations (`llvm-backend.md`) unchanged by
  allocation; none is on the Phase 4 path.
- Cycle-level performance: no claim in this document depends
  on one. Sail numbers are counts and bytes.

## Stage records

(Appended as stages land: commit hashes, metrics tables,
fallback rates, decisions taken under the ambiguity rule.)

### Stage 4a record (2026-12-22)

Implemented: virtual DAGGER MI (`VOP` pseudos, D1), single-lane
intra-block allocator (fiber formation, D4 hand assignment,
breadth-first deadline scheduling, relay remedy, destination-mode
and width selection last), unknown-mode/class-0 memory with
ordinal-correct phase placement, distance/ordinal checkers, layered
value/block fallback with `-dagger-alloc=off` permanent baseline
(D2), fiber budget `-mattr=+fibersN` default 32 (D3). Ambiguity
rulings 55-62 record the small pins. No joins reasoning, no PAD, no
contract selection, no rematerialisation beyond immediate folding
(D12 places that in 4b).

Commits: LLVM fork branch `dagger` `ab51444ba` (local-only);
dagger tests/metrics `5c83ae9` plus this docs commit (pushed).

Density metrics (`llvm/tests/alloc_metrics.py`, IR + C corpus,
allocated vs `-dagger-alloc=off`; Sail is functional, so counts and
bytes, not cycles):

| corpus | insns alloc | insns base | bytes alloc | bytes base | B/insn alloc | B/insn base |
|---|---:|---:|---:|---:|---:|---:|
| arith.ll | 431 | 471 | 1874 | 2096 | 4.35 | 4.45 |
| fib.ll | 415 | 397 | 1698 | 1624 | 4.09 | 4.09 |
| args.ll | 795 | 1080 | 3212 | 4356 | 4.04 | 4.03 |
| varargs.ll | 434 | 437 | 1720 | 1770 | 3.96 | 4.05 |
| mem.ll | 622 | 844 | 2626 | 3566 | 4.22 | 4.23 |
| indirect.ll | 515 | 552 | 2120 | 2274 | 4.12 | 4.12 |
| libcalls.ll | 407 | 416 | 1658 | 1710 | 4.07 | 4.11 |
| libc.ll | 2514 | 3100 | 10198 | 12726 | 4.06 | 4.11 |
| hello.c | 95 | 98 | 368 | 386 | 3.87 | 3.94 |
| fib.c | 462 | 517 | 1832 | 2088 | 3.97 | 4.04 |
| mem.c | 1066 | 1165 | 4380 | 4844 | 4.11 | 4.16 |
| fp.c | 1170 | 1351 | 4864 | 5706 | 4.16 | 4.22 |
| abi.c | 2907 | 3759 | 11808 | 15418 | 4.06 | 4.10 |
| string.c | 1601 | 1835 | 6416 | 7368 | 4.01 | 4.02 |
| divti3.c | 5706 | 7271 | 23410 | 30334 | 4.10 | 4.17 |
| **total** | **19140** | **23293** | **78184** | **96266** | **4.08** | **4.13** |

Total: 18% fewer instructions, 19% fewer text bytes, bytes/instruction
4.08 vs 4.13. `fib.ll` is the one regression (+18 instructions):
loop-carried values memory-home/republish at segment boundaries,
which is exactly the 4b scope. Width histogram allocated
16b=4939 32b=8961 48b=4729 64b=511; baseline 16b=5729 32b=10799
48b=6254 64b=511.

Allocator aggregate over the corpus: 314 segments, 2545 virtual
nodes, chain-local 1273 (fraction 0.500), exports 241, relays 0,
PADs 0, SETFs 127, descriptors 1027, boundary homes 1155, folded
immediates 113, delta histogram +0=1174 +1=154 other=2, absolute
forms 659. Fallback events 0 on the corpus: value/block/function
fallback all zero, failure-mode breakdown reach=0 fiber=0 join=0
loop-drift=0 window=0 cursor=0; checker rejections/failures 0.
Maximum observed hand distance 1 and window distance 21 on the
corpus: reach pressure is not binding at this scale.

Directed tests (`llvm/tests/run_alloc_tests.sh`) exercise the remedy
paths the corpus does not reach: 320 live values summed in reverse
force 121 relays and 338 value homes under reach exhaustion with no
block fallback and a clean checker; `-mattr=+fibers2` forces 6 false
chains (121 relays, 338 reach value homes, no block fallback) and
still executes correctly; `-dagger-alloc-corrupt=
distance` and `=ordinal` are each rejected by the checkers
(`checker_rejected` 9 and 1 respectively on `mem.ll`) and execution
succeeds via block fallback. The reach test also prices the current
scheduler honestly: under extreme pressure it homes far more values
than the nine-hand reach capacity strictly requires, because relay
targets saturate and production runs ahead of consumption. That is a
sequencing-quality limitation, not a correctness one.

Verification: MC parity (`run_parity.sh`) pass; Sail `make test`
42/42; IR codegen suite pass allocated and with `-dagger-alloc=off`
with identical exit lines; C suite (-O2/-O0) pass allocated and
baseline with identical exit/output lines; directed allocator tests
pass (relay, `+fibers2`, both checker corruptions, baseline).

Limitations feeding 4b: cross-block/phi/loop/call-boundary values
memory-home at segment boundaries (boundary homes 1155 on the
corpus; `fib.ll` regression); no PAD or join agreement; reserved
invariant hands h11/h12 unused until loop allocation; frame slots
retained for every virtual value, so frame size does not shrink;
phase serialisation in descriptor order limits descriptor/phase
interleaving until contract selection (4c); s128 and barrier forms
remain skeleton templates; scheduler homing under extreme reach
pressure is heavier than capacity requires; function-scope fallback
retry is not yet a distinct path (ruling 62).

### Stage 4b record (2026-12-22)

Implemented: function/CFG-wide allocation over the 4a segment
scheduler/emitter/checker cores. Cross-block values (producer
values, phi destinations, phi-edge sources) get a globally agreed
`(hand, distance)` slot; predecessor segments establish it by
agreement, PAD equalisation, or republish (D6 baseline priced by the
agreement counters). Loops: top-two function-level invariants in
reserved h11/h12 at distance 0 with checker-enforced zero invariant
writes inside loops, back-edge agreement through the same machinery,
induction chains counted. Call boundaries (ruling 36): capture/
publish virtualised with scheduler+checker ordering (captures before
publishes, stack publishes before the mailbox burst, mailbox
publishes descending so slot `i` lands at hand-0 distance `i`);
live-across values home or rematerialise, nothing hand/fiber/window
resident survives a call. Rematerialisation (D12): constants and
address arithmetic in consumer segments, in the relay remedy ladder,
and directly into phi agreed slots. Checkers extended across blocks
(per-segment distance/ordinal re-walk from agreed entry stacks, exit
agreement, predecessor/successor agreement, PAD, capture/publish
order, invariant-loop-write). Layered fallback is now function-scope
retry: home touching cross-block values, then block, then function
(D2). Ambiguity rulings 63-72 record the small pins, including two
skeleton defect fixes (homed-phi parallel-copy semantics, ruling 71;
SEL3/FMA delta placement and phi/call liveness, ruling 72).

Commits: LLVM fork branch `dagger` `950ab171a` (local commit only,
not pushed in this stage); dagger tests/metrics/docs committed and
pushed (this commit).

Density metrics (`llvm/tests/alloc_metrics.py`, same corpus;
allocated vs current `-dagger-alloc=off` baseline. The baseline
itself moved since 4a — 22055 insns / 91408 bytes now vs 23293 /
96266 then — because the homed-phi semantics fix and selector
changes apply to the skeleton too; 4a allocated numbers are the
stage 4a record above):

| corpus | insns alloc | insns base | bytes alloc | bytes base | B/insn alloc | B/insn base |
|---|---:|---:|---:|---:|---:|---:|
| arith.ll | 178 | 471 | 902 | 2096 | 5.07 | 4.45 |
| fib.ll | 148 | 367 | 674 | 1512 | 4.55 | 4.12 |
| args.ll | 336 | 1080 | 1446 | 4356 | 4.30 | 4.03 |
| varargs.ll | 192 | 417 | 806 | 1700 | 4.20 | 4.08 |
| mem.ll | 294 | 844 | 1354 | 3566 | 4.61 | 4.23 |
| indirect.ll | 230 | 552 | 1044 | 2274 | 4.54 | 4.12 |
| libcalls.ll | 221 | 416 | 966 | 1710 | 4.37 | 4.11 |
| libc.ll | 1579 | 2996 | 6472 | 12322 | 4.10 | 4.11 |
| hello.c | 39 | 98 | 176 | 386 | 4.51 | 3.94 |
| fib.c | 169 | 467 | 692 | 1896 | 4.09 | 4.06 |
| mem.c | 281 | 1057 | 1348 | 4420 | 4.80 | 4.18 |
| fp.c | 489 | 1229 | 2154 | 5218 | 4.40 | 4.25 |
| abi.c | 1061 | 3366 | 4428 | 13846 | 4.17 | 4.11 |
| string.c | 480 | 1634 | 2068 | 6612 | 4.31 | 4.05 |
| divti3.c | 4376 | 7061 | 17986 | 29494 | 4.11 | 4.18 |
| **total** | **10073** | **22055** | **42516** | **91408** | **4.22** | **4.14** |

Total vs baseline: 54% fewer instructions, 53% fewer text bytes,
bytes/instruction 4.22 vs 4.14 (allocated code is wider per
instruction — more 48-bit absolute forms — and much shorter). Vs 4a
allocated (19140 insns / 78184 bytes): 47% fewer instructions, 46%
fewer bytes. The 4a `fib.ll` regression is closed: 415 insns /
1698 bytes allocated in 4a (+18 vs its baseline) is now 148 / 674,
219 instructions under the current baseline. Width histogram
allocated 16b=2378 32b=4731 48b=2438 64b=526; baseline 16b=5363
32b=10246 48b=5935 64b=511.

Allocator aggregate over the corpus: 442 segments, 3066 virtual
nodes, chain-local 834 (fraction 0.272), exports 857, relays 0
(0.00 per 100 nodes), PADs 7 (amount 7; 0.23 per 100 nodes, 0.12
per join), SETFs 295, descriptors 431, folded immediates 114,
delta histogram +0=1411 +1=486 other=39, absolute forms 824.
Joins 56, phis 69, republishes 361 (5.23 per phi; PAD+republish
6.57 per join), agreements 1838, pad-agreements 34 — agreement by
construction absorbs most join cost against the D6 republish
baseline. Cross-block values 716, hand-resident 349 (fraction
0.487), homed 367, rematerialisations 185. Invariant exports 34,
invariant loop writes 0, loop headers 29, back-edge PADs 4,
back-edge republishes 50, induction chains 39. Captures 75,
publishes 188 in 121 bursts, call live-across homed 6 /
rematerialised 117. Maximum hand distance 7, window distance 11.
Fallback events 0 on the corpus at every level: value/block/
function fallback all zero, failure-mode breakdown reach=0 fiber=0
join=0 loop-drift=0 window=0 cursor=0; checker rejections/failures
0.

Boundary homes: 253, down from 1155 in 4a (-78%). Remaining classes:
barrier 156 (s128/byval/vararg/jump-table skeleton forms and other
barrier uses), other 88, phi 6, call 3, reach 0. The barrier class
is now the dominant remainder and is a selector-coverage question,
not an allocator one.

Directed tests (`llvm/tests/run_alloc_tests.sh`) add 4b cases, each
allocated and baseline with identical exit and a stats signature:
diamond join (phi + live-through), loop-carried induction with
back-edge agreement, nested loops with invariants in h11/h12 and
zero invariant loop writes, call live-across (home + rematerialise),
switch join, PAD equalisation at a 16-live-through join
(`pads>=1`, `pad_agreements>=1`), and loop phis live across a
recursive call (ruling 72 regression). The 4a directed tests still
pass: relay reach exhaustion, `+fibers2` fiber exhaustion, both
checker corruptions rejected with execution succeeding via block
fallback, baseline `-dagger-alloc=off`.

Verification: MC parity (`run_parity.sh`) pass; Sail `make test`
42/42; IR codegen suite pass allocated and with `-dagger-alloc=off`
with identical exit lines; C suite (-O2/-O0) pass allocated and
baseline with identical exit/output lines; directed allocator tests
pass allocated and baseline. Differential allocated vs
`-dagger-alloc=off` is clean on every suite (identical output/exit
on the Sail ISS).

Limitations feeding 4c: memory contract selection is untouched —
unknown-mode/class-0 loads, phase serialisation in descriptor
order, no guaranteed/chained modes, no reuse+offset chaining;
frame slots retained for every virtual value, so frame size does
not shrink; s128, byval, vararg VA_START/VAARG, and jump-table
branch remain skeleton barriers (boundary barrier homes 156 of
253); invariant hands take only the top two function-level
invariants — nested-loop invariants defined in an outer loop body
use normal residence; agreed-slot assignment is greedy with
distance cap 15 and duplicate-slot escalation homes a value rather
than recolouring; establishment source-expiry relaying does not
solve arbitrary parallel-copy cycles beyond distance tracking;
publish bursts are allocator-sequenced within a segment but other
segment actions may still schedule after publishes if they do not
write h0 (checker verifies capture/publish order, not full burst
atomicity); scheduler homing under extreme reach pressure remains
heavier than capacity requires (4a note, corpus relays still 0);
no cycle/performance claim — Sail is functional, metrics are
instruction/byte counts and allocator statistics.

### Stage 4c record (2026-12-22)

Implemented: memory contract selection and descriptor scheduling
(§5). Analysis lives in the allocator backend, not MemorySSA
(ruling 74): address provenance over the VOP DAG, frame-escape
analysis, CFG dominance/reachability, exact STA offsets.
Guaranteed only on per-byte sole-producer static proof (D7),
dep in STA positions including PAD nulls and slot/frame stores;
chained via may-alias components (classes 1–14, class 0
global/escaping, frame-private class 15, overflow merges to 0),
store class+link emission, dual-walk proof with static full
coverage or frame-object exhaustion (rulings 76, 77, 80); none
only on the same proof standard; unknown floor with downgrade
reason counters. `-dagger-alloc-contract=off` is the
unknown-only bisection flag; `-dagger-alloc=off` baseline is
byte-identical (22055 insns / 91408 bytes, unchanged from 4b).
Descriptor scheduling: two-phase schedule (ruling 75) —
descriptor allocation order fixed by the first schedule,
descriptor-first early allocation, phases placed by operand
readiness under per-hand ordinal order (phase serialisation
broken), consumers gated on contract resolution, load-result
window deadlines in the remedy ladder. Reuse+offset chaining
for field access, restarting at block/segment boundaries
(ruling 79). Conditional memory is branch+PAD (O12, ruling 78):
PAD 14 STA equalisation, PAD 13 LDA equalisation on the
non-load predecessor of a load-result phi. Checkers: contract
re-walk (dep/link arithmetic, mode/dep/class/link encoding
consistency, ordinal queues updated for early/reuse descriptors
and PAD 13/14); `-dagger-alloc-corrupt=contract` joins
distance/ordinal corruption. Ambiguity rulings 74–81 record the
small pins.

Commits: LLVM fork branch `dagger` `9cc449679` (pushed to
`dagger-llvm`); dagger tests/metrics/docs committed and pushed
(this commit).

Density metrics (`llvm/tests/alloc_metrics.py`, same corpus as
4b; Sail is functional, counts and bytes, not cycles):

| corpus | insns alloc | insns base | bytes alloc | bytes base | B/insn alloc | B/insn base |
|---|---:|---:|---:|---:|---:|---:|
| arith.ll | 178 | 471 | 902 | 2096 | 5.07 | 4.45 |
| fib.ll | 148 | 367 | 674 | 1512 | 4.55 | 4.12 |
| args.ll | 333 | 1080 | 1440 | 4356 | 4.32 | 4.03 |
| varargs.ll | 192 | 417 | 806 | 1700 | 4.20 | 4.08 |
| mem.ll | 292 | 844 | 1350 | 3566 | 4.62 | 4.23 |
| indirect.ll | 230 | 552 | 1044 | 2274 | 4.54 | 4.12 |
| libcalls.ll | 221 | 416 | 966 | 1710 | 4.37 | 4.11 |
| libc.ll | 1579 | 2996 | 6472 | 12322 | 4.10 | 4.11 |
| hello.c | 39 | 98 | 176 | 386 | 4.51 | 3.94 |
| fib.c | 166 | 467 | 686 | 1896 | 4.09 | 4.06 |
| mem.c | 281 | 1057 | 1348 | 4420 | 4.80 | 4.18 |
| fp.c | 489 | 1229 | 2154 | 5218 | 4.40 | 4.25 |
| abi.c | 1063 | 3366 | 4432 | 13846 | 4.17 | 4.11 |
| string.c | 480 | 1634 | 2068 | 6612 | 4.31 | 4.05 |
| divti3.c | 4376 | 7061 | 17986 | 29494 | 4.11 | 4.18 |
| **total** | **10067** | **22055** | **42504** | **91408** | **4.22** | **4.14** |

Total vs 4b (10073 / 42516): −6 instructions, −12 bytes —
contract selection is a latency/contract mechanism, not a
density one; LDOP.X/STOP.X width and equalisation pads roughly
cancel reuse phase savings at this corpus scale. Vs baseline:
54% fewer instructions, 53% fewer bytes. Width histogram
allocated 16b=2372 32b=4731 48b=2438 64b=526; baseline
16b=5363 32b=10246 48b=5935 64b=511.

Contract mode distribution over the corpus (94 user loads):
none=12 (12.8%), unknown=75 (79.8%), guaranteed=7 (7.4%),
chained=0 (0.0%). The corpus is dominated by unknown-pointer
loop accesses (string/memcpy shapes), volatile MMIO, and
post-call loads; downgrades to unknown: volatile=37,
call/gap=30, no-proof=6, link=2, dep=0, class-overflow=0.
Store classes: class0=18, classn=28, max classes used in one
function=4, overflow=0. Reuse: loads=4, stores=5, chain max=3.
Descriptor lead (descriptor to phase, instructions): average
1.37, max 19 over 131 phases. Max window distance 10 (4b: 11),
max hand distance 7. Equalisation pads: STA=3, LDA=2
(conditional-load=2). Fallback events 0 (value/block/function
all zero; reach/fiber/join/loopdrift/window/cursor all zero);
checker rejections/failures 0; phase-relax-skipped segments 0.

Directed tests (`run_alloc_tests.sh`) cover what the corpus
does not reach: guaranteed forwarding at dep=1 past a disjoint
store plus a none-mode load; chained dual walk past an
unknown-address store with both aliasing outcomes (walk length
2); reuse+offset field access (reuse loads=2, stores=2,
guaranteed dep up to 2); conditional store/load branch+PAD
both paths (STA pad amount 2, LDA pad 1); contract-off
unknown-only bisection; contract corruption rejected with
execution succeeding via fallback. The 4a/4b directed tests
still pass.

Conditional-access overhead for the O12 reopening
(`llvm/tests/condmem.c`, per-function, conditional vs
unconditional equivalent with the same signature; overhead
includes branch, join agreement/republish, and pads, not pads
alone):

| opt | access | alloc insns/B | alloc overhead | baseline insns/B | baseline overhead |
|---|---|---:|---:|---:|---:|
| -O2 | cond_store | 25 / 110 | +11 insns / +52 B | 77 / 292 | +27 insns / +112 B |
| -O2 | cond_load | 33 / 134 | +24 insns / +102 B | 82 / 306 | +53 insns / +204 B |
| -O0 | cond_store | 49 / 218 | +15 insns / +76 B | 156 / 602 | +38 insns / +164 B |
| -O0 | cond_load | 54 / 230 | +32 insns / +140 B | 137 / 530 | +66 insns / +280 B |

Verification: every allocated corpus and directed run executes
under `DAGGER_CHECK_CONTRACT=1` on the Sail checked simulator
(ruling 73) with zero contract violations — MC parity pass;
Sail `make test` pass (the contract-invalid `mem_chained`/
`mem_cond` mechanics tests still flag checked, as designed;
compiler output does not); IR codegen suite pass allocated and
`-dagger-alloc=off` with identical exit lines; C suite
(-O2/-O0, now including condmem) pass allocated and baseline
with identical exit/output lines; directed allocator tests
pass allocated, baseline, and contract-off. Differential
allocated vs baseline is clean on every suite.

Limitations feeding 4d: chained mode fires only in directed
tests on this corpus — unknown-pointer loop loads, volatile
MMIO, and post-call accessible loads dominate and correctly
downgrade; loop-carried guaranteed/chained proofs largely
downgrade (per-iteration STA regions, ruling 78) and
MemoryPhi-style aligned producers across joins are not yet
proved; accessible-object partial cover and walk exhaustion
are excluded by producer identity (ruling 80); reuse still
schedules the address computation (only the phase is saved);
conditional memory is allocator branch+PAD, not a
descriptor+PAD+select CFG transform, and its join overhead
above is the O12 price; frame slots retained; s128/byval/
vararg/jump-table barriers remain; no cycle/performance claim
— Sail is functional, metrics are instruction/byte counts and
allocator statistics.

### Stage 4d record (2026-12-22)

Implemented: multi-lane allocation (§6.1, D8 amended). The
unknown-mode future exploration (§6.3), the objective formulation,
and the pre-registered decision rule landed first, before any
measurement (commit `d73420c`). Partitioner: greedy heaviest-first
assignment + FM best-move refinement over chains, mixed-hypergraph
cut (export once per value, per-consuming-lane import-once cap,
rematerialisation cap), slack-weighted balance, λ=0.5
scalarisation, hand-0 reach as an FM feasibility constraint.
Per-segment acceptance: split only where the makespan proxy
(max slack load + cut) beats single-lane total load by ≥15% with
imbalance ≤1.4; otherwise decline to single-lane unchanged.
`-dagger-alloc-lanes=N` default 2, capped by `-mattr=+lanesN`
(LaneLimit initial-value bug fixed: max-combine from 8 made
+lanesN a codegen no-op). Cross-lane values export to the
producer lane's hand 0; remote reads bind at dispatch against the
producer counter at the consumer program point (ruling 1), reach
27; import-once relaying at ≥2 remaining consumers on the
consuming lane, rematerialising on import where the producer is
rematerialisable; entry/capture values fork-export after captures
complete; calls, mailbox, branch context, and cross-block agreed
residence (including invariant h11/h12) stay lane 0, with
invariant-consumer chains pinned to lane 0 inside loops.
Checkers extended per-lane (hand stacks, fiber registers, remote
operand validation, placement lane legality);
`-dagger-alloc-corrupt=lane` joins the corruption tests; a failing
multi-lane segment falls back to single-lane before value homing.
Ambiguity rulings 82–88 record the small pins.

Measurement before partitioner (`llvm/tests/lane_measure.py`,
`-dagger-alloc-dump-dag`, alloc_metrics corpus): 420 segments, 98
eligible (chains ≥2, nodes ≥8) holding 70.9% of activity-weighted
nodes. DAG max level width median 2, p90 5, max 26; chains per
segment median 2, p90 5, max 26 — corpus DAGs are narrow, the
critical chain dominates slack load. Activity-weighted cut/node
at λ=0.5: k=2 0.0900, k=4 0.0907 (Rent read: cut saturates at
k=2; lanes 3–4 buy nothing on this corpus, acceptance at k=4 is
zero segments under the imbalance bound). λ sensitivity: 0.25 →
cut/node 0.0033, imbalance 1.83; 1.0 → cut/node 0.289, imbalance
1.24. Best-of-8-restart FM improves weighted cut 3.6% (k=2) /
1.6% (k=4) over single greedy+FM, under the pre-registered 20%
multilevel criterion: greedy+FM ships, no multilevel.

Pre-registered decision rule verdict: all five conditions hold,
multi-lane ships default 2. (1) Suites green (below). (2) Density
vs 4c: 10,102 insns / 42,790 B vs 10,067 / 42,504 (+0.35% /
+0.67%, bound +2%). (3) Activity-weighted cut/node 1267/14580 =
0.087 (bound 0.10). (4) Activity-weighted imbalance over
multi-lane segments 1.05 (bound 1.4). (5) Remote reads 55/10,102
= 0.0054/insn (bound 0.05).

Commits: LLVM fork branch `dagger` `dfa09e8e7` (pushed to
`dagger-llvm`); dagger tests/metrics/docs committed and pushed
(this commit, plus `d73420c` pre-registration).

Density metrics (`llvm/tests/alloc_metrics.py`, same corpus as
4c; Sail is functional, counts and bytes, not cycles):

| corpus | insns alloc | insns base | bytes alloc | bytes base | B/insn alloc | B/insn base |
|---|---:|---:|---:|---:|---:|---:|
| arith.ll | 178 | 471 | 902 | 2096 | 5.07 | 4.45 |
| fib.ll | 148 | 367 | 674 | 1512 | 4.55 | 4.12 |
| args.ll | 335 | 1080 | 1472 | 4356 | 4.39 | 4.03 |
| varargs.ll | 192 | 417 | 806 | 1700 | 4.20 | 4.08 |
| mem.ll | 292 | 844 | 1350 | 3566 | 4.62 | 4.23 |
| indirect.ll | 230 | 552 | 1044 | 2274 | 4.54 | 4.12 |
| libcalls.ll | 221 | 416 | 976 | 1710 | 4.42 | 4.11 |
| libc.ll | 1581 | 2996 | 6482 | 12322 | 4.10 | 4.11 |
| hello.c | 39 | 98 | 176 | 386 | 4.51 | 3.94 |
| fib.c | 166 | 467 | 686 | 1896 | 4.09 | 4.06 |
| mem.c | 284 | 1057 | 1368 | 4420 | 4.82 | 4.18 |
| fp.c | 489 | 1229 | 2178 | 5218 | 4.45 | 4.25 |
| abi.c | 1086 | 3366 | 4556 | 13846 | 4.20 | 4.11 |
| string.c | 481 | 1634 | 2086 | 6612 | 4.34 | 4.05 |
| divti3.c | 4380 | 7061 | 18034 | 29494 | 4.12 | 4.18 |
| **total** | **10102** | **22055** | **42790** | **91408** | **4.24** | **4.14** |

Vs baseline: 54% fewer instructions, 53% fewer bytes. Width
histogram allocated 16b=2378 32b=4681 48b=2517 64b=526 (4c:
2372/4731/2438/526 — cross-lane placement pays absolute forms);
baseline unchanged 5363/10246/5935/511. Single-lane mode
(`-dagger-alloc-lanes=1`) reproduces the 4c counts (spot-checked
args.ll 333 insns).

Multi-lane metrics (corpus aggregate): segments 442, multi-lane
26, declined 72 (73% of the 98 eligible), lane fallback 0.
Remote reads 55, imports 1, fork exports 12, hand-0 exports 42.
Activity-weighted slack load share lane0 51.1% / lane1 48.9%
(utilisation of the lighter lane 95.7% of the heavier);
imbalance 1.05. Contract mode distribution unchanged from 4c
(none 12.8%, unknown 79.8%, guaranteed 7.4%, chained 0% of 94);
fallback events 0; checker rejections/failures 0.

Directed tests (`run_alloc_tests.sh`) add: wide DAG (four
independent chains, fork/join) multi-lane with remote reads,
lanes=4 and lanes=1 and `+lanes1` cap runs, import-once relaying
(imports ≥1), lane checker corruption rejected with execution
succeeding via fallback. The rematerialise-vs-remote shape
co-locates its producer chain with consumers under the priced
objective (ruling 87); rematerialisation on import is implemented
for LI/LIADDR/FRAMEADDR/RIOP producers but not signature-asserted.

Commits: LLVM fork branch `dagger` `21007abe0` (pushed to
`dagger-llvm`); dagger tests/metrics/docs committed and pushed
(this commit).

Verification: MC parity pass; Sail `make test` 62/62 pass; IR
codegen suite pass allocated and `-dagger-alloc=off` with
identical exit lines; C suite (-O2/-O0) pass allocated and
baseline with identical exit/output lines; directed allocator
tests pass allocated, single-lane, lanes=4, and baseline;
allocated runs execute under `DAGGER_CHECK_CONTRACT=1` clean.
Differential allocated vs baseline is clean on every suite.
Compiled lane counts (2 default, 4 directed) are within the Sail
model parameter nlanes=4.

Limitations feeding 4e: corpus DAGs are narrow (median width 2),
so multi-lane uptake is 26/442 segments and k=4 acceptance is
zero — wide-DAG benefit is unmeasured until a wider corpus or a
cycle model exists; agreed residence and invariant hands are
lane-0-only in v1 (per-lane invariant slots and majority-lane
residence deferred, ruling 84); rematerialisable fan-out to
multiple consuming lanes is priced but not cloned per lane
(ruling 87); activity is a loop-depth estimate, not profile data;
no cycle/performance claim — Sail is functional, metrics are
instruction/byte counts and allocator statistics. 4e streams
inherit the descriptor machinery unchanged (hands 13–15 global,
descriptor order lane-independent); stream trigger placement on
non-zero lanes is the open interaction to price there.

#### Per-test lane usage (2026-12-22 follow-up)

`llvm/tests/lane_per_test.py` breaks the 4d aggregate down per
corpus file (alloc_metrics corpus; condmem.c excluded as the O12
kernel). Command: `python3 llvm/tests/lane_per_test.py` on whss5.
Totals reproduce the stage record exactly (420 segments, 98
eligible, 26 multi / 72 declined, 10,102/10,067/22,055 insns at
2 lanes / 1 lane / baseline). CoreMark/Dhrystone are not in this
corpus (D10); no row below is a CoreMark proxy claim.

| test | segs | elig | multi | uptake | lane1 share | cut/node | remote/insn | width med/p90/max | insns 2L/1L/base |
|---|---:|---:|---:|---:|---:|---:|---:|---|---|
| libcalls.ll | 13 | 3 | 2 | 67% | 56.3% | 0.1000 | 0.0181 | 2/2/2 | 221/221/416 |
| fp.c | 23 | 12 | 7 | 58% | 58.6% | 0.1021 | 0.0245 | 2/4/26 | 489/489/1229 |
| args.ll | 26 | 7 | 4 | 57% | 53.0% | 0.0682 | 0.0179 | 2/6/10 | 335/333/1080 |
| mem.c | 23 | 8 | 3 | 38% | 50.2% | 0.1077 | 0.0141 | 3/4/7 | 284/281/1057 |
| abi.c | 47 | 15 | 4 | 27% | 48.9% | 0.1553 | 0.0175 | 1/7/20 | 1086/1063/3366 |
| divti3.c | 98 | 22 | 4 | 18% | 43.5% | 0.0114 | 0.0009 | 2/5/5 | 4380/4376/7061 |
| libc.ll | 46 | 10 | 1 | 10% | 50.0% | 0.0022 | 0.0013 | 2/5/6 | 1581/1579/2996 |
| string.c | 27 | 11 | 1 | 9% | 56.6% | 0.0072 | 0.0083 | 2/5/8 | 481/480/1634 |
| arith.ll | 26 | 1 | 0 | 0% | — | 0.0000 | 0.0000 | 1/2/20 | 178/178/471 |
| fib.c | 9 | 1 | 0 | 0% | — | 0.0000 | 0.0000 | 1/7/7 | 166/166/467 |
| fib.ll | 14 | 0 | 0 | 0% | — | 0.0000 | 0.0000 | 1/3/3 | 148/148/367 |
| hello.c | 5 | 0 | 0 | 0% | — | 0.0000 | 0.0000 | 3/3/3 | 39/39/98 |
| indirect.ll | 28 | 1 | 0 | 0% | — | 0.0000 | 0.0000 | 1/2/11 | 230/230/552 |
| mem.ll | 24 | 5 | 0 | 0% | — | 0.0000 | 0.0000 | 2/3/17 | 292/292/844 |
| varargs.ll | 11 | 2 | 0 | 0% | — | 0.0000 | 0.0000 | 2/6/10 | 192/192/417 |

Variance is shape-driven, not size-driven: independent-check FP
(fp.c), many-argument/aggregate setup (args.ll, abi.c), and
array/memcpy loops (mem.c) accept; serial recursion (fib),
byte-serial string/division loops (string.c, divti3.c — the
largest file, 18% uptake, near-zero cut), and control/memory-
serial IR (mem.ll, indirect.ll, arith.ll despite a width-20
segment) decline or never become eligible. Lane1 slack-load
share where accepted is 43–59%: balance is achieved wherever
the acceptance gate fires; the gate, not balance, is the
binding constraint. Answering the CoreMark-class question needs
a clean-room wide integer control+list workload (linked-list
traversal, state machine, matrix/CRC kernels) in the corpus —
fetch-at-test-time or clean-room per D10, not vendored CoreMark.

### Stage 4e record (2026-12-22)

Implemented: prefetch streams (§6.2, D9). Entry criteria,
verbatim: "4c contract selection stable (streams trigger from
load descriptors; granularity latches from the triggering
load's size, §7.7), loop analysis available in the backend
pipeline, and a memory-bound workload in the corpus where
streams could plausibly pay." Verdict per criterion:

1. **4c contract selection stable — met.** 4c and 4d landed
   with suites green and checked-contract clean; the contract
   distribution is unchanged through 4d/4e (unknown 79.8%,
   none 12.8%, guaranteed 7.4%, chained 0% of 94 user loads);
   descriptor allocation order, ordinal phase binding and the
   checker re-walks are the substrate trigger fields ride on.
2. **Loop analysis available in the backend pipeline — met
   by construction in this stage, with a recorded narrowing.**
   No SCEV/LoopAccessAnalysis survives the GISel pipeline to
   the allocator and the selector discards IR load identity,
   so the analysis is machine-level affine reconstruction in
   the allocator (ruling 92, the ruling-74 precedent):
   induction phis (index and pointer forms), constant-bound
   trip counts, address traces base + coeff*iv + const, 2D
   tiles from nested inductions. The pattern class is
   narrower than LAA and every non-proven shape declines.
3. **Memory-bound workload where streams could plausibly pay
   — met as plausibility, not as measured benefit.** mem.c
   constant-trip array loops (32/64/50 iterations) are the
   corpus shape; string/libc byte loops are memory-bound but
   unknown-trip and decline on range proof (ruling 93).
   Sail is functional: no benefit claim is made anywhere in
   this record; exit evidence is correctness plus emission
   cost, per §6.2 evaluation honesty.

Pattern identification and restraint (rulings 92–94, 100):
affine 1D and 2D-tiled (≤64×64, inner stride = element
size) from proven trip counts or known-size global objects;
unknown-trip, volatile, frame-resident, non-affine/indirect,
store-only and short-trip/footprint patterns decline with
per-reason counters. Thresholds trip ≥16, footprint ≥64 B
from the corpus census (14 candidates; declines
unknown-trip 10, footprint 1, non-affine 16 sites,
store-only 7). Identical patterns merge triggers; different
element sizes stay separate descriptors (granularity latch);
a matching affine store sets read-for-ownership intent.

Emission (rulings 95–98): region = natural loop, config in
the preheader segment, POP on every scope-leaving edge with
edge splitting for shared exits, balance verified by CFG
depth dataflow at plan time and by the stream checker over
emitted instructions. LDESC-first for same-base groups
(sparse slots PFCONF-filled), PUSH n + PFCONF for unrelated
bases, PUSH 1 + PFCONF for singles. Trigger ids are
window-relative with inner-region renumbering, ≤7 visible.
Config/POP schedule after segment trigger descriptors and
mailbox captures/publishes (ruling 89); config writes no
hand. Lane interaction resolved without pinning: window is
thread-global, trigger descriptors fiber-less, config
placement follows the base value's lane. Kind=3 one-off
prefetch only where the address is known a segment before
its unconditional demand load; no stream priming. pfsp
balance is preserved across calls (ABI ruling 36);
longjmp/unwind/coroutine runtimes must save/restore pfsp
alongside SP (§7.12 obligation, noted here and in ruling
95). Checkers: segment re-walk validates stream/kind
fields, PUSH/POP sysops, PFCONF fields and LDESC templates
(ruling 8); function stream checker validates config/POP
identity, trigger visibility, granularity agreement and
balance. `-dagger-alloc-corrupt=stream` proves rejection
with execution succeeding via stream-plan removal
(ruling 99 fallback order; `-dagger-alloc-streams=off`
bisection, baseline byte-identical).

Density metrics (`llvm/tests/alloc_metrics.py`, same corpus
as 4c/4d; counts and bytes, not cycles):

| corpus | insns alloc | insns base | bytes alloc | bytes base | B/insn alloc | B/insn base |
|---|---:|---:|---:|---:|---:|---:|
| arith.ll | 178 | 471 | 902 | 2096 | 5.07 | 4.45 |
| fib.ll | 148 | 367 | 674 | 1512 | 4.55 | 4.12 |
| args.ll | 335 | 1080 | 1472 | 4356 | 4.39 | 4.03 |
| varargs.ll | 192 | 417 | 806 | 1700 | 4.20 | 4.08 |
| mem.ll | 292 | 844 | 1350 | 3566 | 4.62 | 4.23 |
| indirect.ll | 230 | 552 | 1044 | 2274 | 4.54 | 4.12 |
| libcalls.ll | 221 | 416 | 976 | 1710 | 4.42 | 4.11 |
| libc.ll | 1581 | 2996 | 6482 | 12322 | 4.10 | 4.11 |
| hello.c | 39 | 98 | 176 | 386 | 4.51 | 3.94 |
| fib.c | 166 | 467 | 686 | 1896 | 4.13 | 4.06 |
| mem.c | 301 | 1057 | 1464 | 4420 | 4.86 | 4.18 |
| fp.c | 489 | 1229 | 2178 | 5218 | 4.45 | 4.25 |
| abi.c | 1086 | 3366 | 4556 | 13846 | 4.20 | 4.11 |
| string.c | 481 | 1634 | 2086 | 6612 | 4.34 | 4.05 |
| divti3.c | 4380 | 7061 | 18034 | 29494 | 4.12 | 4.18 |
| **total** | **10119** | **22055** | **42886** | **91408** | **4.24** | **4.14** |

Stream emission (corpus aggregate): regions 2, streams 3,
triggers 3 (3/94 user loads), PFCONF 3, PUSH 2, POP 4,
LDESC 0, sparse 0, kind=3 0, split edges 4, stream
fallback 0. Config cost 9 insns / 36 B (18.0 B/region);
total density vs streams-off (4d codegen 10,102 insns /
42,790 B) is +17 insns / +96 B, the remainder being split
JMPXs (4×8 B) and base materialisation. All corpus stream
overhead is in mem.c (284→301 insns); every other corpus
file is byte-identical to 4d. Streams per loop 0.10
(3 streams / 29 loops). Width histogram allocated
16b=2385 32b=4680 48b=2518 64b=536; baseline unchanged.
Contract distribution and multi-lane metrics unchanged
from 4d (remote reads 56 vs 55, one config-base remote
read); fallback events 0.

Directed tests (`run_alloc_tests.sh`) add: affine single
stream (PFCONF, trigger stream field, POP), multi-stream
LDESC region with templates, sparse LDESC slot
PFCONF-filled, nested regions with renumbered outer trigger
(stream=2 inside the inner region), 2D tiled form=1, call
inside a stream region, kind=3 one-off (`ldop.*.pf.none`),
restraint cases emitting no stream (short trip, unknown
trip, volatile, non-affine), stream checker corruption
rejected with fallback execution, and streams-off runs for
every stream test. Allocated runs execute under
`DAGGER_CHECK_CONTRACT=1`, whose checked state validates
trigger validity and granularity latching in Sail.

Verification: MC parity pass; Sail `make test` 62/62 pass;
IR codegen suite pass allocated and `-dagger-alloc=off`
with identical exit lines; C suite (-O2/-O0) pass allocated
and baseline with identical exit/output lines; directed
allocator tests pass allocated, baseline and streams-off;
differential allocated vs baseline clean on every suite;
checked-contract clean throughout. No performance claim:
Sail cannot measure stream benefit.

Limitations: corpus uptake is two regions in one file --
unknown-trip memory loops (the plausible-pay shape) decline
until a guarded-configuration or object-bound proof exists
(ruling 93); pattern class is single-induction affine only
(no indirect/chained streams, per v1 scope); 2D tiles above
64×64 fall back to per-row 1D; store-only patterns have no
trigger; base values must be available in the preheader
segment (no liveness restructuring); regions with returns
or indirect branches decline; benefit, degree and timing
are unmeasured until a cycle model exists.

#### Phase 4 closure summary (2026-12-22)

Stages 4a–4e are complete and default-on: 4a intra-block
allocation, 4b cross-block/phi/loop allocation, 4c
memory-contract selection, 4d multi-lane (default 2), 4e
prefetch streams. Metrics arc on the alloc_metrics corpus
(insns / bytes): baseline 22,055 / 91,408 → 4c 10,067 /
42,504 → 4d 10,102 / 42,790 → 4e 10,119 / 42,886
(54% fewer instructions and 53% fewer bytes than baseline;
4d/4e additions are priced mechanisms, not density
regressions: multi-lane placement and stream configuration
respectively). `-dagger-alloc=off` remains the permanent
memory-home baseline; layered fallback (value → block →
function, with lane and stream plan removal at their
recorded points) and checker re-walks with corruption
hooks cover every stage.

Open items carried out of Phase 4: unknown-mode ratio
exploration (§6.3, unknown 79.8% of 94 loads, attacks
priced there); 4-lane investigation (§6.4, imbalance gate
rescaling and per-gate decline counters before 4-lane
potential is measurable); ruling 91 ledger (%f/modf
publish-ordering investigation, checked-history ring/epoch
follow-up); O6 FP width data and O12 conditional-access
data (condmem overhead measured in alloc_metrics, decision
data still thin); stream benefit measurement awaiting a
cycle model, and guarded unknown-trip configuration
(ruling 93) if a memory-bound workload prices it.
