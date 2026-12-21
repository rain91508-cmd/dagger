# Architecture Partition: Branch Prediction — Compiler-Stated Priors, Hardware-Retained Mapping

Status: **partition recorded 2026-12-20/21. Parked by decision 2026-12-20 ("leave it for now"), reaffirmed parked 2026-12-21; written up 2026-12-21 ahead of ISA design because branch encodings depend on it. Not ruled as the DAGGER design; unevaluated.**
Sources: `docs/studies/tage-sc-l-predictor-anatomy-2026-12-20.md` (Seznec CBP-5 primary; storage and MPKI figures below are from it).

## The finding that shapes this partition

TAGE-SC-L is a stack of learners, each capturing a different
correlation class, and they do not split evenly. TAGE's tables are
86–89% of the storage (58 Kbit of 67 Kbit at the 8 KB budget;
464 Kbit of 523 Kbit at 64 KB) — and the biggest structure is the
one the compiler can help with least. This is the first DAGGER
subsystem where the honest answer is "compiler assists, hardware
still learns," because what is being predicted is, at the limit,
the input data itself.

## What the compiler states (structure and priors)

- **Per-branch bias prior.** The base predictor's 2-bit counters
  mostly converge to a per-branch taken-rate — a profile fact.
  Profile-based static prediction is ~90% accurate and retains
  75–95% of that accuracy on inputs other than the profile run
  (Fisher & Freudenberger 1992). Encoding contribution: a static
  direction + confidence class per branch, used to *seed* the
  dynamic counter, which still adapts on top (bias flips by phase
  and input are real). The win is warmup elimination, not area —
  the base tables are only a few Kbit.
- **Loop trip counts.** The loop predictor exists to *discover*
  constant trip counts by re-execution (trust after 3 identical
  runs). For constant-bounded loops the compiler chose the count.
  Encoding contribution: an annotation on the loop-exit branch
  (trip count, or a count class). The *counting mechanism* (a
  per-branch iteration counter, cf. the IMLI feature the
  Statistical Corrector consumes) stays in hardware; only the
  learning is replaced. Note the field is already retreating here:
  the loop predictor is 312 bits at the CBP-5 8 KB budget, worth
  ~0.3%, and was dropped in Seznec's CBP2025 entry.
- **Indirect-branch target sets.** Which targets an indirect
  branch *can* take is a static points-to / class-hierarchy fact;
  ITTAGE spends ~506 Kbit largely learning set membership.
  Encoding contribution: the compiler enumerates the set (one
  target → devirtualised direct branch; a small set → a configured
  target-set table the branch references by id, in the pattern of
  the prefetch stream descriptors). Hardware keeps only the
  *selection* among known candidates — which target this execution
  takes is receiver-object data, genuinely dynamic.
- **Possibly: relevant-context identification.** Which prior
  branches a branch's outcome correlates with is a dataflow fact
  TAGE discovers by trying all geometric history lengths (4 to
  3,000 bits). A compiler dependence analysis could in principle
  name the relevant context per branch and shrink the search.
  Recorded as speculative: even a perfect context identification
  does not shrink the outcome mapping itself (next section), so
  this is a second-order optimisation, not a deletion.

## What stays in hardware (genuinely dynamic)

- **The TAGE mapping itself.** (Branch × folded global-history
  context) → outcome is a function of input data and phase. The
  tables' *contents* are learned or they are nothing; no static
  analysis supplies them. This is the 86–89% of storage above.
- **The Statistical Corrector's residual model.** The SC (~6–8%
  misprediction reduction) models *TAGE's own current errors*,
  indexed partly by TAGE's confidence and provider — a second-order
  dynamic object that cannot exist statically. (Its bias sub-tables
  are the exception, covered by the bias prior above.)
- **Hard-to-predict branches.** Over 50% of TAGE-SC-L's remaining
  mispredictions come from fewer than 10 static branches whose
  outcomes are not a stable function of (PC, control history) at
  all (Bullseye, CBP2025). The current frontier — the CBP2025
  winner — consumes **register-value digests**; third place uses
  load values. Prediction has left control history and moved to
  run-time data values, which neither static analysis nor the
  compiler can supply. Out of scope for compiler assistance,
  permanently.
- **All allocation/confidence machinery** (useful bits, provider
  selection, aliasing adaptation): dynamic resource management
  under the current working set.
- **Predictor-state repair.** GHR, RAS pointer, and speculative
  local histories are the machine rewinding its own guesses;
  checkpoints stay exactly as in a conventional core. (See
  `speculative-structure-sweep.md`, corrections §1.)

## What this partition does NOT claim

- No predictor structure is *eliminated*. Contrast the LSQ, where
  the contract deletes the CAM: here the compiler deletes
  *learning tasks* (bias discovery, trip-count discovery, target
  discovery) and warmup cost, and may shrink ITTAGE-class storage
  by replacing discovery with configured target sets. TAGE and the
  SC stand.
- Diminishing returns bound the whole area: 8 KB → 64 KB of
  TAGE-SC-L buys 4.99 → 3.99 MPKI. Compiler priors attack the
  cold-start and small-structure end of that curve, not the wall.

## Encoding consequences for ISA design

Encoding home (O11 ruled (split), 2026-12-21,
isa-encoding.md §11): prior/target-set fields are reserved
only in the 48-bit-and-above control forms (BR.CMP prior 3,
CALL.X set id 4, both MBZ in v1). BR32 carries no prior —
its former prior bits are offset bits — so if this partition
is un-parked, a branch that needs a prior uses a longer form.

- Branch encoding budget for: static bias (direction + confidence
  class) — small, per-branch.
- Loop-exit annotation: trip-count field or class — only on branches
  the compiler marks as loop exits.
- Indirect branches: a target-set id field (analogous to the
  prefetch stream id), with a configured target-set table as
  auxiliary architectural state; single-target sets collapse to
  direct branches and need nothing.
- All three are *priors and sets*, never predictions: a wrong prior
  costs accuracy, never correctness, and the dynamic machinery
  remains the authority. This is the one DAGGER subsystem where
  compiler input is explicitly advisory rather than contractual
  (contrast `lsq-hands.md`).
