# Sweep Closure: Speculative, CAM, and Multiport Structures

Status: **sweep closed 2026-12-21.** Inventory of the speculative,
CAM, and multiport-RAM structures of a conventional OoO core, and
the disposition of each under the DAGGER design ideas. Sources:
`docs/studies/ooo-cam-multiport-speculative-structures-2026-12-20.md`
(capacities/ports; XiangShan Kunminghu is the only fully inspectable
modern reference — vendors publish capacities, not internal port or
comparator counts) and
`docs/studies/tage-sc-l-predictor-anatomy-2026-12-20.md`.

## Dispositions

| Structure | Verdict |
|---|---|
| Issue-queue wakeup CAM | **Replaced** — fiber issue, head-only wakeup (`fiber-issue.md`) |
| Rename (RAT, free list, checkpoints) | **Absent by construction** — positional allocation, RP-restore recovery |
| PRF multiport + bypass crossbar | **Attacked** — clustered lanes (`clustered-lanes.md`); fork-deposit write bandwidth still uncounted (open) |
| LSQ RAW CAM + store-set predictor | **Replaced** — LSQ hands, compiler contract (`lsq-hands.md`) |
| Learning prefetcher tables | **Replaced** — compiler-configured streams (`prefetch-streams.md`) |
| Branch predictor (TAGE-SC-L) | **Partitioned** — compiler states bias priors, loop trip counts, indirect target sets; the TAGE/SC mapping and value-based H2P features stay in hardware. Parked by decision 2026-12-20; partition written up in `branch-prediction.md` 2026-12-21 |
| Branch masks | **Not a target** (see corrections) |
| Age-matrix select | **Not a target** (see corrections) |
| Replay / speculative wakeup | **Split verdict** (below) |
| ROB | **Retained** — the recovery anchor; mostly a FIFO, little CAM |
| TLB | **Stays hardware** — translations are not compiler-known |
| BTB / RSB | **Retained** — cached static facts / a pure mechanism with no learning |

## Replay and speculative wakeup: split verdict

The conventional machinery services two speculations:

- **Order speculation** (loads issued past unresolved older stores):
  **dissolved** by the LSQ contract. A guaranteed-mode load waits
  only on its named store; an unknown-mode load waits for the anchor
  drain. There is no violation event to replay.
- **Latency speculation** (dependents woken on an assumed L1 hit):
  **retained, in bounded form.** A fiber head whose sole unready
  operand is an in-flight load may issue speculatively at
  load-issue + assumed L1 latency, hiding select + operand-read
  latency on load→use chains. Containment rules:
  - Scoreboard ready bits are set only by **confirmed** results;
    speculative results release no head in another fiber
    (cross-fiber speculation depth = 0).
  - The **fiber is the replay unit**: on a miss, restart the fiber
    from that head. No CAM search for dependents, no per-entry
    cancel bits.
  - Branch outcomes and other effects of an unconfirmed fiber are
    provisional and held until the load confirms.
  - The compiler may mark assume-hit eligibility per head (and
    leave miss-prone chains unmarked).
- The **LQ-internal replay queue** (bank conflicts, line splits,
  forwarding failures, miss-under-miss — XiangShan carries one,
  72 entries) is ordinary retry of the load itself and is
  **retained** in any design, including this one.

## Corrections made during the sweep (on the record)

1. **Branch masks are not a compiler-information target.** The set
   of branches guarding an instruction, in the flush-relevant
   sense, is exactly the unresolved branches older than it in the
   fetch sequence — identified by branch sequence numbers and the
   live set at dispatch, which the front end already has. The
   compiler's static control-dependence set is a different set
   (it ends at joins; the fetched instance still dies). The one
   compiler-shaped idea in the area, control-independence
   (surviving a mispredict past a reconvergence point), is a
   recovery-cost optimisation largely subsumed by if-conversion,
   not a structure elimination. Predictor-state repair (GHR, RAS,
   speculative local histories) is the machine rewinding its own
   guesses and stays hardware regardless. In DAGGER, flush itself
   is a position+epoch comparison against machinery the positional
   substrate already carries.
2. **Age is not readable from head slot position.** Head slots are
   compiler-coloured fiber registers, reused on fiber death, and
   heads advance by promotion — slot order is not time order.
   Oldest-ready select among heads runs on per-head dispatch
   sequence numbers (min-compare over tens of heads, or an age
   matrix of ~496 bits at 32 heads). The saving over a conventional
   scheduler is the fiber contender reduction only; the compiler
   adds nothing to age. Compiler criticality (remaining DAG height)
   may serve as a tie-break only, per-instruction rather than
   per-fiber, and only under an age guard — pure criticality-first
   can starve the oldest head and block ROB drain.
3. **Latency speculation was first declared designed-out, then
   re-derived** (see split verdict above): the transitive-
   cancellation objection only applies if speculative results may
   release other fibers, which the confirmed-only scoreboard rule
   forbids. The general lesson, applied throughout this sweep:
   check what the machine already knows for free (sequence numbers,
   allocation position, program order, the live set at dispatch)
   before claiming compiler information eliminates a structure.

## What remains open after the sweep

- Fiber cross-operand readiness rule: **ruled and folded into
  `fiber-issue.md` 2026-12-21** (promotion check, stall in place,
  two-tier speculative/confirmed scoreboard with speculation
  debt). Fork-deposit write bandwidth in `clustered-lanes.md`:
  counted 2026-12-21 (PRF arithmetic stands; the uncounted cost is
  one head-buffer write port + one inbound channel per lane, plus
  a fork-target cap owed to the encoding); folded into
  `clustered-lanes.md` 2026-12-21.
- Quantifying the load→use latency price of non-speculative issue
  vs the bounded speculative issue above (evaluation, not analysis).
- Area/power pricing of the eliminated structures: no citable
  current-core vendor breakdown exists; XiangShan synthesis is the
  only fully open path to real numbers.
