# Architecture Idea: Clustered Compute Lanes — ISA-Visible Lane Assignment over Per-Lane Register Files

Status: **idea, recorded 2026-12-20. Not yet ruled as the DAGGER design; unevaluated.**
Origin: proposed by Chen Peng, 2026-12-20; feasibility analysis in the DAGGER study chat of the same date.
Depends on: `fiber-issue.md` (fibers, heads, fork/head-buffer mechanism).

## Motivation

A monolithic physical register file (PRF) does not scale: port count
grows with total issue width (every functional unit wants two reads and
one write), and multiported register files grow superlinearly in area,
power, and access latency. Conventional ISAs hide lane/cluster
allocation from the ISA, so where a value lives and who may read it
cheaply is a microarchitectural accident the compiler cannot control.

DAGGER's premise is the opposite: what the compiler knows, the ISA
should say. The DAG and its fiber decomposition are already
compiler-visible (see `fiber-issue.md`); this idea makes *placement*
compiler-visible too.

## Mechanism

1. **Compute lanes.** The core is split into L compute lanes. Each lane
   has its own dedicated compute units and its own PRF, ported only for
   that lane's needs. There is no monolithic PRF.
2. **Per-lane heads.** Each lane has its own fiber head array and issue
   selection, independent of the other lanes. Issue selection is
   decentralised: no global select over all in-flight instructions.
3. **Fiber id encodes the lane.** The high bits of a fiber id are the
   lane id. A fiber lives entirely in one lane: its fiber register is
   in that lane's PRF, its chain executes on that lane's units, its
   head sits in that lane's head array.
4. **Cross-lane reads are a scarce, arbitrated resource.** Each lane
   reserves a small number of dedicated read ports for cross-lane
   operand reads. A fiber head whose operand lives in another lane
   must win arbitration for a cross-lane read port before it can
   issue; if it loses, it remains head and retries. Contention becomes
   head latency — never incorrectness, never replay.
5. **The compiler schedules for locality.** Fiber-to-lane assignment is
   a partitioning of the DAG (fibers as nodes, cross-fiber value edges
   as weighted cut edges) that minimises cross-lane reads. Edge weight
   is latency slack, not just traffic count: critical edges are
   effectively uncuttable, slack edges may cross.

## Why fibers make clustering cheap here

- **Most edges never leave the lane by construction.** A fiber is a
  dependence chain; assigned to one lane, every internal edge is local,
  and the running fiber value normally travels on the lane's bypass
  network rather than being read from the PRF at all. Only cross-fiber
  operands can ever be cross-lane, and they are the minority of edges,
  already explicit in the DAG.
- **Fork is the cross-lane copy mechanism.** When a fiber forks into a
  fiber in another lane, the fork (per `fiber-issue.md`) writes the
  value into the target lane's head buffer. The cross-lane transfer
  therefore happens once, at the fork; every subsequent read by that
  fiber is local. The arbitrated cross-lane read ports serve only the
  residual case — a head reading a value that was not fork-deposited —
  which is why a small number of ports per lane can suffice.
- **Port arithmetic.** Per lane, the PRF needs: read ports for its own
  units' non-fiber operands (the fiber operand is typically a bypass,
  so often one real read per instruction rather than two), one write
  port per local unit result, plus the reserved cross-lane read
  port(s). That is a small file (order 3–4 reads / 2–3 writes)
  replicated L times, instead of one file whose ports scale with total
  width.

## Design choice: lane binding is architectural

For v1, lane assignment is absolute: the fiber id's high bits *are*
the lane, and hardware never re-homes a fiber. The alternative —
lane id as a strong hint with hardware migration when a lane saturates
— requires building the migration path anyway and contradicts the
project's contract (the compiler asked for the structure; the hardware
keeps it simple). Revisit only if evaluation shows imbalance losses
dominating.

## What stays shared

Lanes partition the compute + PRF side only. The LSQ and L1 cache stay
shared and central: a load executes on its fiber's lane but orders
through the single LSQ. Partitioning the memory path per lane is a
different problem and is not part of this idea.

## Compiler obligations

- DAG partitioning (fiber-to-lane assignment) minimising
  slack-weighted cross-lane edges, under per-lane capacity balance.
- Treat fork targets in other lanes as one-time copy costs (head-buffer
  deposits), distinct from repeated cross-lane reads; prefer forking a
  value into a lane over reading it remotely many times.
- Keep enough fibers live per lane for statistical cover of stalls
  (see risks): partitioning for locality and partitioning for balance
  are both objectives, and they can conflict.

## Open parameters (to size first)

- Lane count L. Proven clustered designs are modest (2–4); cross-lane
  cost and imbalance risk grow with L.
- Cross-lane read ports per lane (and the arbitration topology:
  per-lane-pair vs a shared crossbar among lanes).
- Per-lane unit mix (symmetric lanes vs specialised lanes — v1:
  symmetric).
- Head-buffer sizing per lane, now also the cross-lane fork target.

## Fork-deposit bandwidth (counted 2026-12-21)

The fork mechanism above writes into target lanes' head buffers;
that traffic is counted here. A deposit consumes **no PRF port**:
the value rides the producer's result bypass (no read port) and
lands in the head buffer, not the PRF (no write port). The lane
PRF arithmetic (3–4 reads / 2–3 writes) stands unchanged. What a
deposit does consume, per lane:

- **One head-buffer write port** (plus the head entry's own read
  path), and
- **One inbound data channel**, arbitrated with cross-lane read
  returns — the two travel the same direction but use different
  ports at both ends, and at the rates below a single shared
  arbitrated channel is not the bottleneck.

Rates, with W = issue width per lane and f = average fiber length:
deposits are minted only at fork-target fiber starts, a subset of
all fiber starts, so the average is **≤ W/f per cycle per lane**
(inbound the same, when partitioning is balanced; L does not enter
the average). The structural worst case — every lane forking into
one lane, L·W per cycle — is **not** provisioned in ports; it is
absorbed by a small **deposit queue** per lane plus backpressure
(queue full stalls the forking fiber's continuation). That is
tolerable by construction: cross-lane edges are the slack edges
(the partitioner keeps critical edges uncut), so deposit queueing
delay lands on latency-tolerant edges.

Three rules the mechanism requires:

- **Value lifetime.** The continuing fiber overwrites its fiber
  register at the next hop, so a queued deposit cannot point back
  at the register: the deposit queue entry **captures the data**
  (value + target identity). Entry identity comes from the
  dispatch-allocated buffer position (or a generation tag), never
  the fiber id alone — a late deposit must not land in a reused
  fiber register's new fiber.
- **Deposits write data, never readiness.** A speculatively
  executed fiber forks garbage on a miss; confirmed-only scoreboard
  release already prevents any consumer issuing on it, and replay
  re-deposits the correct value into the same entry — provided the
  deposit itself sets no ready state.
- **Fork-target cap (encoding decision).** Uncapped, one
  instruction mints N−1 deposits for fan-out N, and the worst case
  above becomes unbounded per instruction. ISA design must cap
  deposits per instruction (cap at 1 with relay chaining for high
  fan-out, or encode k targets and pay a broadcast write). Open;
  recorded here because the encoding, not the hardware, decides it.

## Risks

- **Static partition vs dynamic imbalance.** Fibers are bound to lanes
  and their state lives in the lane PRF: there is no work stealing. If
  one lane's fibers stall (e.g. on cache misses) while another idles,
  the idle lane cannot help. Mitigations are statistical — modest L,
  many fibers per lane — not structural. Serial code (one long chain)
  uses one lane regardless; that is a property of the DAG, not of the
  partitioning, but it caps the benefit there.
- **Cross-lane latency on critical edges.** A cross-lane read costs
  interconnect cycles plus the remote ready latency. If a critical
  edge crosses, the design pays latency a monolithic PRF would not.
  The partitioner's slack weighting is the only defence.
- **Cross-lane ready visibility.** A result produced in lane A must
  update the scoreboard view of heads in lane B. Because only heads
  monitor operands (see `fiber-issue.md`), this traffic is
  per-head-operand, not per-instruction — but its latency adds to the
  cross-lane read budget.

## Relation to prior art

Clustered register files are proven: Alpha 21264 (two integer
clusters, one-cycle cross-cluster bypass penalty), TI C6x (two
clusters, restricted cross-path reads), GPU SM sub-partitions. In all
of those, cluster assignment is hidden or fixed and the operand graph
is implicit, so the compiler partitions blind. The new element here is
the composition: assignment is ISA-visible via the fiber id, the graph
being partitioned is the explicit DAG, and the fork/head-buffer
mechanism converts most would-be repeated remote reads into one-time
copies. Clustering failed to generalise in RISC designs largely on
cross traffic and compiler blindness; both are directly addressed by
the fiber structure this idea builds on.

## Reconciliation (2026-12-21): hand map and the export model

The ISA outline (isa-outline.md) fixes the hand map this note
assumed, and supersedes the fork-deposit mechanism:

- **Hands per lane are 0–12.** Hand 0 is the lane's mailbox
  (interlane window plus the special registers); hands 1–12 are
  general rotating hands. Hands 13–15 are not per-lane at all:
  they are the global memory hands (LDA/STA/STD) shared by all
  lanes, feeding the central LSQ — consistent with "What stays
  shared" above, now made architectural in the encoding.
- **The deposit queue is superseded by hand export.** A fork no
  longer deposits a value into the target lane's head buffer. The
  producer writes the value to its own hand 0 (destination mode
  DUAL or HAND in isa-outline.md), and consumers in other lanes
  read that lane's hand 0 through the remote operand form. The
  deposit-queue paragraphs in "Fork-deposit bandwidth" above are
  superseded; the count itself stands as the record, with its
  channel cost reinterpreted: the scarce resource is now hand-0
  export write bandwidth (and the arbitrated cross-lane read
  return path), not a deposit channel. The structural worst case
  the count identified — many lanes exporting at once — is
  absorbed by hand 0's rotating window (28 slots) and by
  backpressure on the export write, rather than by a queue.
