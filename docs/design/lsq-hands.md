# Architecture Idea: LSQ Hands — Positional Load/Store Queues with Compiler-Assigned Memory Dependencies

Status: **idea, recorded 2026-12-20. Not yet ruled as the DAGGER design; unevaluated.**
Origin: proposed by Chen Peng, 2026-12-20; feasibility analysis and corrections in the DAGGER study chat of the same date.
Depends on: the hand/positional naming scheme of Clockhands, and the PAD equalisation primitive (`pad-equalisation.md`), whose store-hand form STPAD is used here.

## Motivation

A conventional LSQ spends its area on two things: a CAM that checks
every load against every older store's address (RAW) and against
ordering constraints (RAR), and a store-set predictor that guesses
which store a load depends on so the load can be scheduled before all
addresses resolve. Both structures exist because the queue's size and
occupancy are invisible to the ISA: the hardware must *discover* at
run time a dependence relation the compiler largely already knows.

This idea applies the DAGGER move to the memory path: make the queues
positional (hands), let the compiler *state* each load's dependence as
a relative position, and eliminate the predictor and the all-stores
CAM search.

## Mechanism

### Positional queues

- **LQ hand.** Loads allocate load-queue entries in circular order.
  Each entry carries an ID and a pre-assigned destination PRF slot, so
  a load's result register is known at allocation with no rename.
- **STA / STD hands.** Store address and store data allocate in two
  separate circular hands, decoupled as they already are inside a
  conventional core (address uop vs data uop). The two streams are
  **paired statically by ordinal**: the k-th STA entry and the k-th
  STD entry are one store. Pairing by sequence replaces pairing by
  ROB tag. A store is complete when both halves are present.
- The hands do **not** expose all entries to the ISA. Positions are
  allocation state, never operands (see Anchors). The compiler
  reasons only about *counts*, which are static.

### Anchors: how a load locates its dependency store

A load never encodes an absolute store position.

1. At load allocation, hardware records the current STA frontier in
   the load's LQ entry — the load's **anchor**: the position of the
   youngest store allocated before this load. The anchor is a frozen
   per-entry snapshot; stores allocated later do not move it.
2. The load encodes a **relative distance d**: the static count of STA
   allocations between its dependency store and itself.
3. Dependency location is hardware arithmetic: target position =
   anchor − d (modulo queue size, with a wrap-epoch bit per position
   to disambiguate recycled slots). The STA entry at that position is
   checked; its STD pair supplies forwarding data on a byte hit.

Keeping positions out of the operand space is deliberate: binaries
carry only distances, so any implementation with window ≥ d is
compatible — the same portability contract as register-hand
distances — and no program value can ever depend on a queue position.

### The dependence assignment is a contract, in three modes

A hint would eliminate nothing (hardware would still have to verify
against all stores, keeping the CAM). The assignment is therefore a
**contract**, compiler-selected per load:

1. **Guaranteed.** The compiler guarantees, **per byte**, that the
   store at the named position is the sole possible producer of this
   load among all older stores: for every byte of the load, either
   that store produces it or no older store does. Hardware checks
   exactly that one entry — one address comparator — and byte-merges
   its data with the cache data on a partial hit. No search, no
   predictor. A violated guarantee is a contract breach (the compiler
   asserts only what it proved, or what a dominating runtime
   versioning check established), with the same status as `restrict`
   in C.
2. **Chained.** The named store is the head of a static alias chain:
   each store additionally names its predecessor — the previous store
   that may alias with it — as a relative offset from its own
   position. Hardware walks the chain, checking each entry. This is
   the compiler's MemorySSA clobber chain made explicit, walked at
   run time when addresses are known. No CAM, no predictor; cost is
   proportional to alias-class size, not queue size.
3. **Unknown.** The conservative floor: the load waits until all STA
   positions ≤ its anchor have resolved addresses (a pointer
   comparison against the anchor), then proceeds against resolved
   state. No speculation, no predictor — and still no CAM search over
   unresolved entries.

A fourth degenerate case, **none** (MemorySSA clobber is
live-on-entry: the producer is in a caller or is initial memory),
simply reads memory; the anchor still bounds the in-function stores.

### Locating the dependency store in the compiler (LLVM)

The compiler-side query already exists: MemorySSA gives every load a
clobbering memory access, and MemoryDependenceAnalysis the per-load
dependence, both driven by alias analysis. Three outcomes:

- **Single store on all paths** → guaranteed mode if the per-byte
  sole-producer clause is provable (dominant case: same base, static
  offsets, provably equal-or-disjoint); else chained.
- **MemoryPhi (a different store per incoming path)** → the encoding
  names a *position*, not an instruction, so this is encodable if the
  compiler aligns the candidate producers to the **same distance** on
  every path (padding the short path, below) and proves the guarantee
  for *each* candidate. Loop-carried phis work the same way when the
  loop body's store count is path-invariant: the producer sits at
  distance = one iteration's store count, a different dynamic store
  each iteration at the same position.
- **Unalignable or unprovable** (conflicting alignment demands on one
  store from two loads; opaque may-alias) → chained or unknown.
  Unlike registers, memory has no free relay copy — a re-store is
  observable by other threads — so genuinely unalignable cases
  downgrade rather than being fixed by insertion.

## Equalisation: PAD and branch+PAD

A static distance is only meaningful if the number of STA allocations
between producer and load is **path-invariant**. Conditional stores
break that (a store that allocates on one path and not the other
shifts every later distance by one, per path). The v1 mechanism that
restores the invariant is branch+PAD equalisation (O12, ruled
2026-12-21 — isa-encoding.md §7.5, §11):

- **STPAD n.** One instruction bumps *both* the STA and STD frontiers
  by n (they must never diverge in count, or ordinal pairing breaks),
  minting n null entry pairs. On the path with fewer stores, STPAD
  equalises the count against the path with more. PAD-minted nulls
  are null *unconditionally at decode* — they are genuinely born
  ready, complete immediately, commit as no-ops, and read as
  non-producers to any load that names their position. Cost: one
  instruction per unbalanced join, plus n entries of queue window
  (space, not time — the same trade as register-hand PAD).
- **Branch+PAD.** A conditional store compiles to a branch around
  its descriptor and phases on one path and STPAD on the other, so
  both paths allocate exactly one STA/STD pair — a real store or a
  null pair — and counts stay path-invariant. Speculation is
  ordinary branch flush. The cost against true predication is a
  branch per conditional memory operation.

**Predicated allocation is deferred** (O12, ruled 2026-12-21). As a
hardware mechanism it would allocate a conditional store's STA/STD
entries on every path with a valid bit gated by a predicate operand —
allocation unconditional, execution not — with entry readiness
**predicate-resolved AND (null OR address/data ready)**, so that
until the predicate resolves a younger load naming that position
cannot treat it as a non-producer. It is deferred until compiler
density/performance data shows the branch per conditional memory
operation binding; the candidate encodings (a 48-bit predicated
descriptor form with explicit predicate source; a fiber-placed
descriptor testing the chain value) are recorded in isa-encoding.md
§11, O12.

Hand allocation (LQ, STA, STD, and the register hands alike) is a
**program-order, serial step** — the allocation frontiers advance in
sequential order even though execution behind them reorders freely
(fibers, lanes). This is the one rename-like serial function the
design retains, and it is pointer arithmetic, not a map table.

### Conditional loads

A conditional load can use neither the ALU dodge (if-conversion would
speculate a possibly-faulting, possibly-MMIO access) nor a plain
branch alone (which would desynchronise both the LQ count and the
destination-hand count). In v1 it takes branch+PAD (O12, ruled
2026-12-21):

- **Branch around descriptor+address phase on one path, PAD 13 on
  the other** — both paths allocate exactly one LQ entry and one
  result slot, so counts stay path-invariant.
- **The null-value rule for the PAD-minted entry**, which stores do
  not need because they produce no value: the null entry is born
  ready and carries the null value in its result slot, and a select
  picks real value vs pass-through/default on the result. Consumers
  reference the slot by distance on both paths and find a value
  there either way.

Predicated LQ allocation (entry on every path, valid bit gated by a
predicate, readiness as in the deferred mechanism above) is the
deferred alternative, under the same O12 ruling.

Stores equalise with PAD alone; loads equalise with PAD plus this
value rule. The asymmetry is intrinsic: a store is an effect (cannot
be speculated), a load is a value (cannot be skipped).

## Window, wrap, and recovery

- A producer store older than the SQ window has committed, so its
  bytes are in the cache and the load simply reads them; distances
  only ever name in-flight stores. The sizing law mirrors the
  register hands: allocation stalls rather than letting a frontier
  lap entries that live references still name, and positions carry a
  wrap-epoch bit.
- RAR needs almost nothing: load-load value hazards do not exist, and
  where the memory model orders loads, LQ hand IDs are sequence
  numbers that provide the order directly.
- Recovery is the family mechanism: squash restores the LQ/STA/STD
  frontier pointers (and the register RPs) from the ROB entry. No
  queue content is correctness-critical beyond the pointers;
  wrong-path entries are discarded with their entries.

## Scope exclusions

- **MMIO / volatile / atomics** carry no guarantee: they take unknown
  mode or barrier form. Device and synchronisation semantics are not
  the compiler's to promise away.
- **Other cores' stores** are untouched: the contract covers this
  thread's older stores only; coherence handles the rest as today.
- The guarantee is per-thread and per-byte, and covers the interval
  between the named store and the load. It says nothing about stores
  younger than the load (impossible producers by program order) or
  about WAR/WAW among stores, which STA hand order already sequences.

## What it eliminates — and what it does not

Eliminates: the store-set predictor (nothing is predicted; the
dependence is stated), and the all-older-stores CAM address search
for RAW (replaced by one comparator in guaranteed mode, a bounded
chain walk in chained mode, a pointer comparison in unknown mode).

Does not eliminate: the queues themselves (they are now positional
state, still finite, still stall on full), the one named-store
address compare, forwarding muxes, or any coherence machinery.

## Compiler obligations (summary)

- MemorySSA-based dependence location per load; mode selection
  (guaranteed / chained / unknown / none) with the per-byte
  sole-producer proof for guaranteed mode.
- Path-invariant STA counts between every named producer and its
  loads: STPAD placement at joins, branch+PAD equalisation for
  conditional memory operations (O12), candidate-producer alignment
  at memory phis.
- Chained-mode link assignment: every store names its clobber-chain
  predecessor.
- Conditional-load lowering per branch+PAD and the null-value rule.

## Open parameters (to size first)

- LQ / STA / STD window depths — they bound encodable distance, as D
  bounds register distance.
- Distance field width in the load encoding, and the STPAD count
  field width.
- Chained-mode walk budget per load (and its interaction with issue
  latency expectations).
- Whether STA/STD pairing permits a shared frontier pointer with two
  data arrays, or two pointers locked by construction.

## Risks

- **Guarantee fragility under weak alias analysis.** Code bases with
  opaque pointers will fall back to chained/unknown often; the design
  wins where static-offset accesses dominate and merely ties a
  conventional LSQ where they do not. It must never be *worse* than
  the fallback it replaces.
- **Queue-window pressure from padding.** PAD spends window to buy
  path-invariance; store-dense joins could make window, not
  correctness, the binding constraint.
- **Contract debugging.** A compiler bug in the guarantee is silent
  data corruption, not a misprediction replay. A checked debug mode
  (full CAM verification in simulation only) is strongly recommended
  during compiler bring-up — the onikiri2 DAGGER flow is the natural
  place for it.

## Relation to prior art

Store sets (Alpha 21264 lineage) are the *dynamic prediction* of the
assignment this idea makes static: the literature already accepts the
load→store dependence relation is sparse and learnable; here the
compiler states it. Itanium's ALAT is the opposite pole — compiler
speculation with full hardware checking — and kept its check
hardware, which is the cautionary data point for choosing contract
over hint. The positional queues themselves are Clockhands' hands
applied to the memory path, with STPAD as the shared equalisation
primitive.

## Reconciliation (2026-12-21): ISA hands, descriptor-first allocation, alias-class chains

The ISA outline (isa-outline.md) makes this note's queues
architectural, and corrects the chained mode:

- **The queues are ISA hands 13/14/15, global across lanes.**
  Hand 13 = LDA (this note's load-address side), hand 14 = STA,
  hand 15 = STD. They are shared by all lanes — the LSQ was
  already central in this design — so allocation order across
  lanes is the thread's single memory order, and a load's
  contract may name any older store in the thread. In source
  position, hands 13–15 form the combined load-result window
  (combined distance 0–95, counting load descriptors).
- **Allocation is descriptor-first.** A 16/32-bit descriptor
  instruction allocates the LSQ entry in program order, snapshots
  the anchor (loads), and records the contract fields; the
  address and data phases arrive afterwards as writes to hands
  13/14/15, bound to their entries at dispatch and filled at
  completion. Exceptions are delivered at the descriptor's
  retire. The extended descriptor adds address reuse (bind to the
  preceding address entry plus a signed offset) for base-plus-
  field access patterns. See isa-outline.md, "Memory".
- **Chained mode is corrected to alias-class chains.** The
  per-load clobber chain described above — each load walking
  exactly its own candidate set over one chain — is superseded:
  one predecessor link per store cannot encode per-load sets, so
  a single global chain's walked set is the union of all chained
  loads' candidates. The adopted form partitions accesses into
  ≤16 alias classes (class 0 = global/unknown, reserved; stores
  escaping the analysed region are class 0 by ABI rule); each
  store's link stays within its class, a per-class frontier table
  gives each chained load its walk start, and a class-k load
  walks its own chain plus class 0's. The dual walk is a
  merge-walk (O14, ruled 2026-12-21 — isa-encoding.md §7.5,
  §9.3, §11): the load snapshots both frontier[k] and
  frontier[0] at allocation (same point as its anchor;
  younger stores on either chain are never walked), the two
  chains interleave by decreasing STA position so the newest
  covering store wins per byte and covered bytes are never
  overwritten by an older store — a newer class-0 store
  covering part of the load is never shadowed by an older
  class-k store covering all of it — stopping at full byte
  coverage, with uncovered bytes from memory after both
  chains exhaust. Stalls on address/data not yet arrived and
  walk-budget degradation to drain behaviour apply to the
  merged walk on either chain; a class-0 load walks chain 0
  only, and null/PAD entries pass through on either chain.
  The contract modes (none / unknown / guaranteed /
  chained), the anchor, and the
  conditional-load null-value rule are unchanged. See
  isa-outline.md, "Alias-class chains".
- **Predicated allocation deferred (O12, ruled 2026-12-21).** No
  descriptor form carries a predicate in v1; conditional memory
  operations compile by branch+PAD equalisation (branch around
  descriptor+phases vs STPAD for stores; branch around
  descriptor+address phase vs PAD 13 plus a select for loads).
  The predicated-allocation mechanism and its readiness rule are
  recorded above as the deferred design. See isa-encoding.md
  §7.5 and §11, O12.
- **STPAD is PAD on hand 14** (advancing STA and STD together,
  minting null pairs with no alias class, no chain link, and no
  per-class frontier update; walks pass through them stepping
  by 1); PAD on hand 13 mints born-ready null load entries (null
  value, no stream, no anchor/frontier snapshot pair); PAD
  on hand
  15 is illegal — STD never advances alone, or ordinal pairing
  desynchronises. PAD on the per-lane hands 0–12 advances the
  fiber-select cursor's lane. (O13, ruled 2026-12-21 —
  isa-encoding.md §7.6, §11.) See pad-equalisation.md as
  reconciled.
