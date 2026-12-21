# Architecture Idea: Fiber-Based Issue — Compiler-Formed Dependence Chains with Head-Only Wakeup

Status: **idea, recorded 2026-12-20. Not yet ruled as the DAGGER design; unevaluated.**
Origin: proposed by Chen Peng, 2026-12-20; feasibility analysis in the DAGGER study chat of the same date.

## Motivation

Clockhands exposed *allocation order* to the ISA and thereby eliminated the
rename map table (RAT). This idea applies the same move one stage later:
expose *dependence order* to the ISA and eliminate the conventional issue
queue.

A conventional issue queue pays a CAM per entry because any entry may
become ready at any time: every entry watches every result tag for its
whole residence. But in a DAG the dependencies are known exactly at
compile time. If the instruction stream is sequenced so that dependence
structure is explicit, most in-flight instructions never need to watch
anything.

## Mechanism

1. **Width-first sequencing.** The compiler linearises the DAG
   breadth-first (a topological order that dispatches independent
   instructions early and dependent instructions later). Dispatch order
   is this sequence; commit follows dispatch order, which is a legal
   sequentialisation of the DAG, so precise exceptions and memory
   ordering anchor to it as they anchor to program order in a
   conventional core.
2. **Fibers.** Sequential (dependent) nodes are grouped into *fibers*:
   chains in which every instruction after the first consumes the
   previous instruction's result. The processor's issue structure
   becomes a manager of multiple fiber FIFOs instead of one monolithic
   CAM queue.
3. **Head-only wakeup.** Only the head instruction of each fiber
   monitors operand readiness, as a traditional issue-queue entry does.
   Instructions behind the head monitor nothing; they are inert FIFO
   storage (dense RAM, no tags, no select logic). Issue selection
   arbitrates over the set of fiber heads only — tens of entries, not
   hundreds.
4. **Fiber allocation is entirely compiler-controlled.** Each fiber is
   coded as a destination register (the *fiber register*). A non-head
   instruction must read and write its fiber register: it consumes the
   running chain value and produces the next one. False chaining is
   therefore visible in the encoding, not a compiler promise.
5. **Fork.** When a fiber instruction's result is read by several
   instructions, it forks into multiple fibers. One consumer continues
   the original fiber (writing the fiber register); each other consumer
   starts a new fiber, and the forking instruction additionally writes
   the value into a *head circular buffer* entry that serves as the new
   fiber's initial (live-in) operand. Fan-out is converted from "many
   queue entries watching one tag" into "a few buffer entries written
   once."

## Rules that make it work

- **Fibers are true dependence chains.** Fiber formation is a path
  cover of the DAG: every non-head node consumes its predecessor's
  result. Minimum path cover in a DAG is polynomial (matching-based);
  this is a better-posed compiler problem than general scheduling.
- **Cross-fiber operands are consumed only at the head, and are
  checked at promotion (ruled 2026-12-21).** A node with two
  producers continues one producer's fiber; the other edge is a
  cross input. It is unmonitored while the node sits mid-FIFO (it
  cannot issue before its fiber predecessor in any case). **At
  promotion to head, the node checks the cross input's scoreboard:
  if the cross operand is not ready, the head stalls in place** —
  it remains head, its followers wait behind it (they cannot pass
  it in any case; a chain stalls as a unit), and it re-checks each
  cycle. The stall is in-place: no re-queueing, no FIFO surgery.
  A head may also issue **speculatively** on the cross input's
  *speculative-ready* bit (see the two-tier scoreboard below),
  under the containment rules of the speculative-issue section.
- **The fiber register carries a two-tier scoreboard** (ruled
  2026-12-21): a *speculative-ready* bit, set when the producer has
  issued with a known or assumed latency (for a load: at issue, on
  the L1-hit assumption), and a *confirmed-ready* bit, set when the
  result has actually arrived. A head whose predecessor completed
  before it reached the head sees "ready" immediately instead of
  waiting for a broadcast it missed. Two bits per fiber register —
  not a CAM. Normal issue requires confirmed-ready for every
  operand; speculative issue (below) runs on speculative-ready and
  takes on a speculation debt.
- **Fixed-latency chains pipeline through.** When a head issues and its
  latency is known (ALU, fixed-latency FMA), followers issue
  back-to-back behind it at the same cadence over the bypass network.
  The head mechanism arbitrates a fiber's start, not every hop —
  otherwise each chain hop would pay an extra promote-and-select cycle
  and the design degenerates toward in-order chain latency.
- **Variable-latency ops end fibers.** A load, divide, or any
  data-dependent-latency producer is a fiber *tail*. Its consumer
  starts a new fiber as a head, where it legitimately waits in the
  head array watching the producer's tag.
- **Control transfers end fibers.** A branch is a fiber tail; targets
  start fresh heads. Recovery state is then just the fiber FIFO
  pointers (small, RP-like), and wrong-path work is never chained
  behind a guess.

## Speculative head issue (latency speculation)

The rules above make a load a fiber tail, and its consumer a head
that waits for the load's scoreboard bit. Taken literally, that
head issues only *after* the data returns, and then still pays
select + operand-read latency before executing — roughly two
cycles on every load-to-use chain, on the critical path of exactly
the pointer-chasing code that can least afford it. Latency
speculation buys those cycles back, in a bounded form:

- **Speculative issue.** A head whose *sole* unready operand is an
  in-flight load may issue at load-issue + assumed L1 latency,
  timed to catch the data on the bypass as it lands. The compiler
  may mark assume-hit eligibility per head (and leave chains it
  knows are miss-prone — a streaming load's consumers — unmarked).
- **Confirmed-only release.** Scoreboard ready bits are set only
  by *confirmed* results. A speculatively issued head and its
  fiber may execute and write register slots freely, but none of
  those writes release a head in another fiber. Cross-fiber
  speculation depth is zero.
- **The fiber is the replay unit.** On a miss, restart the fiber
  from the speculatively issued head. The replay set is identified
  by fiber id + head position — no CAM search for dependents, no
  per-entry cancel bits (contrast a conventional scheduler, where
  cancellation must find an arbitrary timing-determined subset of
  the issue queue).
- **Provisional effects are held.** A branch inside an unconfirmed
  fiber does not redirect fetch or trigger a flush; stores never
  leave the SQ before retire in any case. A fiber's outputs become
  real only when the load confirms.

Cost when wrong: the fiber's garbage pass (issue slots + energy)
and re-issue on data arrival — misses only, bounded to one fiber.

**ISA visibility: none (advisory mark excepted).** Speculative
operand read is pure microarchitecture. A speculatively issued
head reads its producer's slot before confirmation and computes on
what may be garbage; architecturally none of that happened — on
confirmation the state is identical to a machine that waited, on
cancellation the fiber re-executes, and confirmed-only release
guarantees no program can observe which path was taken. It must
stay invisible: an ISA that could test speculative-ready, or
architecturally return an unconfirmed value, would make program
semantics a function of cache timing (the Itanium advanced-load /
ALAT / NaT design is the precedent for exposed speculation, and
its permanent register-file and encoding tax is the cautionary
price). The single ISA-visible piece is the **eligibility mark**
itself — the compiler's knowledge, carried in the encoding,
advisory only: hardware may ignore it at a performance cost,
never a correctness cost.

**Speculation debt (the general mechanism).** The load case above
is one instance of the general rule: any head that issues on a
speculative-ready operand — a promoted head waiting on a cross
input, per the promotion rule — records a **speculation debt**: the
identity of the slot whose confirmation it awaits, held in the
head entry. Confirmation and cancellation broadcast over the *head
array only* (tens of entries): a confirm clears the debt of every
head waiting on that slot, transitively confirming their fibers'
outputs; a cancel replays exactly the fibers holding debt on that
slot, from their speculatively issued heads. A fiber's outputs are
confirmed only when its own execution is confirmed *and* every
debt it took on has confirmed — so a speculation chain across
fibers confirms in producer order and cancels in consumer order,
and no confirmed consumer of an unconfirmed value can exist. The
debt check is a small associative match over heads, never over the
FIFO bodies, which remain inert storage.
This is *latency* speculation only; *order* speculation (loads
past unresolved stores) is not reintroduced — `lsq-hands.md`
dissolves that by contract. The LQ-internal replay queue for
resource hazards (bank conflicts, line splits, forwarding
failures) is ordinary retry of the load itself and is unaffected.

## What it eliminates — and what it does not

Eliminates: per-entry wakeup CAM and tag broadcast for all non-head
in-flight instructions; issue selection over the full in-flight window.
In-flight capacity is priced in FIFO RAM, not CAM entries.

Does **not** eliminate: the LSQ and memory-dependence machinery.
Register-DAG edges are all that is sequenced; load/store ordering is
unchanged from the Clockhands baseline. The claim is a cheaper
*register* issue structure, nothing about memory disambiguation.

## Compiler obligations

- Path-cover fiber formation under the boundary rules above
  (variable-latency ops and control transfers are fiber tails).
- Fiber allocation: colouring concurrently live fibers onto the
  architectural fiber registers — the analogue of register allocation,
  with the same failure mode: too few fibers forces false chaining
  (independent nodes serialised to save a fiber) or spills. Fiber
  count is a first-class ISA parameter.
- Fan-out budgeting: a value consumed by N chains costs N−1 head-buffer
  slots at the fork. Very-high-fanout values may be cheaper to
  re-materialise or spill than to fork.

## Open parameters (to size first)

- Number of architectural fiber registers.
- Head circular buffer depth (bounds total pending fork live-ins).
- Number of fiber FIFOs / head-array width (bounds issue parallelism).
- Maximum fiber length, if any (FIFO depth per fiber vs shared pool).

## Risks

- **Head-of-line blocking** when fiber scarcity forces false chaining;
  silent performance loss, same character as spill-induced false
  dependencies in register allocation.
- **Chain-hop latency** if follower pipelining (above) is not
  implemented — the single most likely way this design loses to a
  conventional queue.
- **Head-buffer pressure** on fork-heavy DAGs (wide fan-out constants,
  broadcast values).

## Relation to prior art

The pieces exist separately: WaveScalar fires static graph nodes on
token arrival but pays full dataflow matching everywhere; EDGE packs
dataflow into blocks but makes the block the atomic
fetch/execute/commit unit; CGRAs schedule chains statically but give up
dynamic issue. The split proposed here — *dynamic* head-only wakeup
with *static* chain formation inside a sequential, speculative,
precise-exception out-of-order core — is, to our knowledge from the
2026-12-19 study, not present in the literature as such. It composes
with the Clockhands naming scheme (hands answer "which value"; fibers
answer "when can it issue") and with Register Bridging (relays are
fiber-relevant: a relay is a chain node, and bridging is the hardware
shortcut across it).

## Reconciliation (2026-12-21): hand export and fiber-select placement

The ISA outline (isa-outline.md) settles the encoding-level
questions this note left open, and two of its mechanisms
supersede parts of the model above:

- **Cross-fiber values move through hands, not deposits.** The
  head circular buffer and the fork-deposit path are superseded
  by the hand-export model: a producer publishes a cross-fiber
  value by writing a hand (destination mode DUAL — fiber register
  plus a hand slot — for export with continuation, or HAND for a
  terminal export), and a consumer reads it as an ordinary
  (hand, distance) operand. There is no deposit queue and no
  per-deposit channel; the fork cost is a hand write.
- **Placement is by the fiber-select cursor.** An instruction's
  fiber is not an explicit per-instruction field: fiber-select
  (an 8-bit auxiliary register, lane + fiber) holds a cursor,
  instructions carry a forward delta or an absolute fiber, and
  every fiber-bearing instruction re-bases the cursor to its own
  fiber. Block prologues (SETF or a long absolute instruction)
  re-establish the cursor at joins, call returns, and function
  entries, so no per-branch fiber-select checkpoint exists. See
  isa-outline.md, "Fiber placement".

What stands unchanged: the fiber rules (cross-fiber operands are
consumed at heads, fixed-latency chains pipeline through,
variable-latency operations and branches are fiber tails), the
promotion check with stall-in-place, speculative head issue, and
the two-tier scoreboard — its speculative/confirmed ready bits
live on hand slots and fiber registers, which is where the
export model needs them.
