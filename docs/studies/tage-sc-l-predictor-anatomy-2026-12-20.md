# TAGE-SC-L Predictor Anatomy — What Each Component Stores, Learns, and Whether That Knowledge Is Static or Dynamic

## Summary

TAGE-SC-L (Seznec, winner of CBP-4 2014 and CBP-5 2016) is not one predictor but a stack of
learners, each capturing a different correlation class:

| Component | What it stores (per entry) | Updated by | Correlation class captured | Static or dynamic? |
|---|---|---|---|---|
| Base T0 (bimodal) | 2-bit counter (prediction + shared hysteresis) | Every resolved branch at that PC | Per-branch bias | **Mostly static** — a branch's long-run bias is a profile property; only phase changes make it dynamic |
| TAGE tagged tables | 3-bit ctr + partial tag (7–15 b) + useful bit(s) | Allocation on misprediction; ctr on resolution; u on provider-beats-alt | (PC, global-history-prefix) → outcome, at many history lengths | **Mixed** — the *existence* of a correlation with earlier branches is often a CFG/dataflow property, but *which* history length and the outcome pattern are learned dynamically and are phase/input dependent |
| Global/path history registers | 1,000–3,000 bits of history (CBP-5); 27-bit path | Every branch (speculatively) | The context itself — not learned, it is the input feature | **Dynamic by construction** — it *is* the recent execution |
| Statistical Corrector (SC) | 6-bit counters in GEHL/perceptron-like tables over bias, global, backward, local, IMLI features | Dynamic-threshold perceptron training on each branch | Residual statistical bias of TAGE in a given context | **Mixed/dynamic** — learns *when TAGE is wrong*, a workload- and phase-dependent statistic |
| Loop predictor | Past iteration count + current count + tag + confidence + age (39 b/entry in CBP-5 accounting; 52 b in L-TAGE) | Loop executions; confidence after repeated identical trip counts | Constant loop trip count | **Often static-ish** — many trip counts are constants or profile-stable, but data-dependent trip counts are genuinely dynamic |
| IMLI features (in SC) | 8-bit inner-most-loop iteration counter (+ "constant IMLI" histories) | Taken backward branches | Outcome ∝ position inside innermost loop (same-iteration correlation in nested loops) | **Dynamic** — iteration index is runtime state, though loop *structure* is static |
| ITTAGE (indirect targets) | Full target (region-compressed) + tag + 2-bit confidence + useful bit | Indirect-branch resolution; allocation on misprediction | (PC, path/global history) → target address | **Dynamic** — target depends on runtime object type / function pointer value; the *set* of possible targets is static (CFG/call-graph) |
| RSB/RAS | Return addresses (stack) | CALL pushes, RET pops — no learning rule | Call/return matching (LIFO discipline) | **Pure mechanism, not learning** — the return target is *determined* by the dynamic call stack; nothing is inferred |
| BTB / FTB | Branch PC → target, type, offset | Taken branches / first execution | "This PC is a branch, and last time it went here" | **Mostly static for direct branches** (target is in the instruction encoding / CFG); dynamic only for indirects and for capacity/phase behaviour |

Headline numbers (all CBP-5 train traces, Seznec 2016): the 8 KB TAGE-SC-L scores **4.991 MPKI**,
the 64 KB (512 Kbit-class, 523,355 total storage bits) scores **3.986 MPKI**. The SC adds ~6%
(8 KB) to ~8% (64 KB) misprediction reduction on top of TAGE; the loop predictor only ~0.3%.
In CBP2025 (new traces, 192 KB budget) Seznec's updated TAGE-SC scores 3.363 MPKI and the
winner, RUNLTS, 3.197 MPKI — its winning addition is a **register-value** correlator, i.e. the
frontier has moved explicitly toward data values, the thing static analysis cannot see.
Bullseye (CBP2025) quantifies the residue: **over half of TAGE-SC-L's remaining mispredictions
come from fewer than ten static hard-to-predict branches** (in a 30M-instruction SPEC-INT 2017
trace) — a tiny static set with genuinely dynamic behaviour.

A caution that applies to every championship number below: Seznec himself states (CBP2025
paper) that the CBP2016 TAGE-SC-L "can not be directly implemented in hardware… it was designed
to win the Championship" (unreasonable table counts, local histories, latency). His 2024
"realistic" TAGE-SC cookbook design uses 7 physical tagged tables and matches the CBP2016 TAGE
component's accuracy, with SC worth up to 5% there. Commercial cores use the *ideas* at much
smaller, latency-feasible sizes (see §7, XiangShan).

---

## Findings

### 1. TAGE itself: tagged geometric-history tables

**Primary sources:** Seznec & Michaud, "A case for (partially) tagged geometric history length
branch prediction," JILP 8, 2006; Seznec, "The L-TAGE branch predictor," JILP 9, 2007 (CBP-2);
Seznec, "TAGE-SC-L Branch Predictors Again," CBP-5, 2016 (HAL hal-01354253).

**Structure.** A tagless base predictor T0 plus M partially-tagged tables T1…TM. Table Ti is
indexed by a hash of the branch PC and the first L(i) bits of global history, where the lengths
form a geometric series, L(i) = int(α^(i−1)·L(1) + 0.5). The textbook example (α=2, L(1)=2,
8 components) gives lengths {0, 2, 4, 8, 16, 32, 64, 128}. Most storage sits at short histories;
a little reaches very long correlations.

**Entry format (all TAGE variants):** a signed **3-bit prediction counter ctr** (sign = direction),
a **partial tag**, and an unsigned **useful counter u** — 2 bits in L-TAGE and the 8 KB CBP-5
design, only **1 bit in the 64 KB CBP-5 design** (with a compensation trick: entries with
u=0 are replaceable only if |2·ctr+1| < 5, otherwise their ctr magnitude is decremented instead).

**Prediction rule.** All tables are probed in parallel. The hitting table with the *longest*
history (the "provider") predicts; the next-longest hit (or T0) is the alternate prediction
(altpred). If the provider's ctr is weak (newly allocated) and a dynamically-monitored counter
(USEALT / USE ALT ON NA — 8 counters × 5 bits in the 8 KB CBP-5 design, 16 × 5 bits in the 64 KB)
says altpred has been better for such entries on this application, altpred is used instead.

**Update / allocation policy.** On resolution, the provider's ctr is updated (and the alternate's
too when the provider's u = 0). The provider's u is set when provider and altpred disagree and
the provider was right. **On a misprediction, at most one new entry is allocated, in a table with
a longer history than the provider**, chosen among candidate tables whose entry has u = 0
(L-TAGE picks pseudo-randomly among i+1 (p=1/2), i+2 (1/4), i+3 (1/4)); the new entry starts with
weak ctr and u = 0. If no u=0 candidate exists, the u counters of candidates are decremented.
Periodically all u bits are gracefully aged/reset (L-TAGE period 2^19 branches; ITTAGE uses a
TICK counter monitoring allocation success). This is the core learning loop: **a branch earns a
longer-history entry only by mispredicting at shorter history** — the predictor discovers, per
(PC, history) context, how much history that context needs.

**Indexing / folding.** In real implementations the long history is not stored per table; a
folded (compressed) history register per table — history XOR-folded down to index width and to
tag width — is maintained incrementally (rotate/XOR in the incoming bit, XOR out the bit leaving
the L(i) window). The CBP simulators instead keep a circular history buffer (L-TAGE accounts
two 640-bit global-history vectors + two 16-bit path vectors). Index and tag are different
hashes (folds) of PC ⊕ history, so a tag hit means "same branch, same history prefix, with
probability 1 − 2^(−tagwidth)".

**Concrete configurations:**

- **L-TAGE, CBP-2 realistic track, 256 Kbit class (2007):** 12 tagged tables + base; history
  lengths 4, 6, 10, 16, 25, 40, 64, 101, 160, 254, 403, **640**; entries per table 0.5K–2K;
  tag widths grow 7→15 bits with history length; base = 16K prediction bits + 4K shared
  hysteresis bits; TAGE storage **241.5 Kbits**; total predictor 261,952 bits including the
  loop predictor. Accuracy **3.314 mispredictions/KI** on the CBP-2 distributed traces.
- **CBP-5 8 KB (2016):** two bank-interleaved tagged-table groups: 9 banks × 128 entries ×
  13 bits (8-bit tags, short histories) and 17 banks × 128 entries × 17 bits (12-bit tags, long
  histories); global history **1,000 bits**, path history 27 bits; TAGE total **58,165 bits**.
- **CBP-5 64 KB (2016):** 10 banks × 1K entries × 12 bits (8-bit tags) and 20 banks × 1K entries
  × 16 bits (11-bit tags); global history **3,000 bits**, path 27 bits; 2-way associativity only
  for intermediate history lengths (+0.6% — actually reported as 0.6% misprediction reduction);
  bank interleaving worth ~2–3%; TAGE total **463,917 bits**.
- **CBP2025 TAGE-SC (192 KB, Seznec 2025):** base table enlarged to 32K entries of 3-bit counters
  (64 Kbits, low bits shared between adjacent entries); 28 banks × 2K entries × 19 bits shared
  among 28 logical tables, 2-way skewed-associative, 14-bit tags; history lengths **3 to 1,000**
  (geometric series deliberately not strictly followed — mid-range lengths favoured); **5 bits of
  path history per branch** to reduce path aliasing.

**What correlation does it capture?** Outcome of branch B as a function of the outcomes/paths of
the last L branches, for the *right* L per context — i.e., control-flow correlation: "whenever
the path went through X then Y, this check fails." This subsumes per-branch bias (short tables /
T0), local patterns that manifest in global history, and very long-range correlations (hundreds
to thousands of branches) that no per-branch counter can express. It cannot express correlation
with *data values* except insofar as data influenced earlier branch outcomes that are in the
history — which is exactly the gap RUNLTS attacked in 2025 (§9).

**Static or dynamic?** The mapping (PC, history) → outcome is learned at run time, entry by entry,
and entries are evicted/reallocated as phases change. A compiler could in principle know that
branch B is correlated with branch A (dataflow: B tests a flag A set), and profile data could
identify the dominant contexts — but the *set of useful contexts* is exponential in history
length, is input-dependent, and the championship design deliberately lets hardware discover it
by misprediction-driven allocation. Verdict: **the correlation structure is partly a static
program property; the learned table contents are dynamic state.**

### 2. The Statistical Corrector (SC)

**Primary source:** Seznec 2016, §4–5; origin in Seznec's ISL-TAGE (CBP-3, 2011) and MICRO 2011
"A new case for the TAGE predictor"; IMLI from Seznec, San Miguel & Albericio, MICRO 2015.

**Why it exists, in Seznec's words:** "TAGE fails at predicting statistically biased branches,
e.g. branches that have only a small bias towards a direction, but are not strongly correlated
with the global history path." TAGE's per-context counters dilute a weak global bias across
thousands of contexts; a perceptron/GEHL-style sum can pool the bias.

**Mechanism.** The Multi-GEHL Statistical Corrector (MGSC) is a neural/perceptron-like component:
several tables of **6-bit counters** are read, the counters are centred (2·ctr+1), summed
(optionally with per-component dynamic multiplicative factors of 1 or 2, themselves learned via
4–8 monitoring counters), and the **sign of the sum** is the SC prediction. It does not predict
from scratch: its bias tables are indexed by **PC + TAGE's predicted direction + TAGE's
confidence + the number (index) of TAGE's highest matching table** — i.e., the SC learns a model
of *TAGE's error rate conditioned on how TAGE reached its answer*. Training uses the GEHL
dynamic-threshold rule (update only when the sum is wrong or below threshold in magnitude), with
a PC-indexed table of per-branch thresholds (32 entries at 8 KB, 64 at 64 KB; worth ~0.1–0.2%).

**Features (64 KB CBP-5 design — 7 GEHL-like components):**
1. Bias component (PC / TAGE-prediction / TAGE-confidence indexed).
2. Global conditional branch history (2 tables).
3. Global history of **backward branches only** (2 tables) — replacing global path history here
   was worth 0.3%.
4. An **IMLI-indexed table**: IMLI = Inner Most Loop Iteration counter, an 8-bit counter that
   counts consecutive taken backward branches, i.e. the current iteration index of the innermost
   loop, computable at fetch time.
5. A second IMLI component over **"constant IMLI" histories**: 256 histories × 10 bits recording
   outcomes at the same IMLI value across outer iterations — captures *same-iteration correlation*
   in nested loops: Outcome[i][j] ≈ Outcome[i−1][j] (Seznec et al., MICRO 2015).
6–7+. Three **local-history** GEHL components: per-branch local histories with 256-entry,
   16-entry and 16-entry local-history tables (local history lengths 11, 16 and 9 bits
   respectively in the storage accounting). The 2nd local history adds ~0.5%, the 3rd a similar
   marginal amount.

The 8 KB design is a cut-down version: bias (3 tables) + global history (2) + backward-branch
history (2) + one 64-entry local history (2) = 10 tables × 128 entries × 6 bits.

**Chooser.** SC output is used by default, but when SC's |sum| is very low (below threshold/2,
or threshold/4 for medium-confidence TAGE) and TAGE is high/medium confidence, two monitoring
(chooser) counters arbitrate — worth ~0.7% misprediction reduction.

**Benefit:** SC reduces mispredictions by ~6% (8 KB, where it is tiny) to **8% (64 KB)** relative
to TAGE alone (up from 6.5% in CBP-4); in the 2024 "realistic" cookbook design, up to 5%.

**Storage:** 8,872 bits (8 KB design); **58,190 bits ≈ 57 Kbits (64 KB design)** — Seznec's
abstract rounds this to "quite complex (57 Kbits)". Itemised in §10.

**Static or dynamic?** The bias component is close to static: "branches with a small bias" have
that bias as a profile property, and the bias tables could in principle be seeded from PGO
counts. But the SC's actual learned quantity — *the residual error pattern of this TAGE instance,
in this phase, conditioned on history features and IMLI* — is a dynamic statistic of the running
workload. IMLI and local/global history features are runtime values. Verdict: **features are
dynamic; the per-feature weights are learned dynamically; only the pure-bias part is
profile-static.**

### 3. Loop predictor

**Primary sources:** Seznec 2007 (L-TAGE); Seznec 2011 (ISL-TAGE); Seznec 2016 §3.

**Target:** "regular loops with constant number of iterations" — specifically loops whose bodies
are long or contain irregular internal branches, where TAGE wastes entries re-learning the loop
exit every iteration and still misses the exit. The loop predictor overrides TAGE only for the
loop-closing branch, predicting "exit now" exactly when the current count reaches the learned
trip count.

**Entry format:**
- **L-TAGE (2007):** 256 entries, 4-way associative. Per entry: past iteration count 14 bits,
  current iteration count 14 bits, partial tag 14 bits, confidence counter 2 bits, age counter
  8 bits = **52 bits/entry, 13 Kbits total**. It provides the prediction after the loop has been
  executed successively **3 times** with the same iteration count. Replacement by age: an entry
  is replaceable only when age = 0; age starts at 255 and is decremented when the entry fails
  to be a regular loop.
- **ISL-TAGE (2011):** 64 entries, 4-way skewed-associative: past count 10 b, speculative count
  10 b, retire count 10 b, tag 10 b, confidence 3 b, age 3 b, direction 1 b = **47 bits/entry,
  3,008 bits total**; prediction trusted after **7** successive identical executions.
- **CBP-5 (2016):** deliberately tiny — **8 entries (8 KB design) / 32 entries (64 KB design),
  39 bits/entry = 312 / 1,248 bits**. Benefit: only **~0.3%** misprediction reduction in both
  designs. Seznec's CBP2025 entry **dropped the loop predictor entirely** ("would only allow to
  grab very marginal extra accuracy"); his CBP2014 slides credit it with ~0.4–1.2% depending on
  budget class.

**Update event:** each traversal of the loop branch increments the (speculative) current count;
at loop exit the count is compared with the stored past count — equal counts raise confidence,
unequal counts reset it. A separate WITHLOOP counter (7 bits in L-TAGE) globally monitors whether
loop-predictor overrides are currently helping.

**Static or dynamic?** The trip count of a `for (i=0;i<100;i++)` loop is a compile-time constant;
of a `for (i=0;i<n;i++)` loop it is a runtime value that may nevertheless be *stable across
executions* (profile-stable) or vary per call (genuinely dynamic, e.g. strlen-like loops,
data-dependent searches). The loop predictor learns exactly the stable case and its confidence
mechanism refuses the unstable case. Verdict: **learns a per-loop scalar that is static for
constant-bound loops, profile-static for stable loops, and unlearnable (correctly ignored) for
data-dependent loops.**

### 4. Base predictor, global history register, local history

**Base T0.** A PC-indexed bimodal table of 2-bit counters with the hysteresis bit shared among
several counters (the EV8 trick) to save storage: CBP-5 8 KB = 4 Kbits prediction + 1 Kbit
hysteresis; 64 KB = 8 Kbits + 2 Kbits. L-TAGE: 16K prediction + 4K hysteresis bits. CBP2025:
32K entries × 3-bit counters = 64 Kbits (Seznec notes he used 3-bit counters "for the fun").
T0's prediction is the fallback when no tagged table hits, and it is also the altpred in that
case. **What it learns: per-PC bias — the single most static-like quantity in the whole
predictor** (it is precisely what a 1-bit-per-branch PGO annotation encodes).

**Global history register (GHR).** CBP-5: the global history *vector* is not 1 bit/branch —
Seznec 2016 states it consists of **2 bits for direct branches and 3 bits for indirect branches,
combining path and direction**; the history length is **1,000 bits (8 KB) / 3,000 bits (64 KB)**
with a separate **27-bit path history**. L-TAGE used a 640-bit history (all branch types,
including non-conditional) plus a 16-bit path history of 1 address bit per branch, and *two*
history sets (user history updated only on user branches; kernel history on all) to avoid kernel
pollution. The history is updated **speculatively at fetch/predict time** and repaired on
misprediction (circular-buffer implementation makes repair a pointer reset). It is not learned
state — it is the feature vector everything else conditions on. Its *content* is purely dynamic
(the actual recent path); its *design* (which bits per branch type, path vs direction mix) was
tuned offline by the designer on trace suites — a form of static, human-performed learning.

**Local history.** Per-branch outcome histories, used **only inside the SC** in TAGE-SC-L
(main TAGE is global-only): CBP-5 64 KB keeps 256 local histories × 11 bits, 16 × 16 bits,
16 × 9 bits; the 8 KB keeps 64 × 6 bits. Speculative local history is expensive to checkpoint in
real hardware — Seznec 2025 explicitly flags this as a reason the championship SC is not directly
implementable, and notes local-history components buy only ~3% total in CBP2025.

**Perceptron predictors (Jiménez) — the parallel lineage.** Jiménez & Lin (HPCA 2001; ACM TOCS
2002): each branch gets a perceptron — a vector of small signed weights, one per global-history
bit plus a bias weight; prediction = sign(bias + Σ wᵢ·hᵢ); training increments/decrements weights
toward the actual outcome when wrong or below a threshold. Storage scales **linearly** with
history length (vs exponential for counter tables), enabling very long histories. Reported:
4 KB global perceptron = **1.94% misprediction rate on SPEC 2000 integer** (revised tech-report
abstract; the HPCA paper reports ~10–14.7% relative improvement over gshare at 4 KB, and the
global/local variant 36% better than the Alpha 21264 hybrid in the journal version — figures
differ by version, flagged here). Key theoretical result: perceptrons predict exactly the
**linearly separable** branches. Jiménez's fast path-based variant (MICRO 2003) hashes *path*
history (addresses, not just outcomes) into the weights and reports 7% lower misprediction than
the original perceptron, +16% IPC at 64 KB. The SC in TAGE-SC-L is the direct descendant of this
idea (GEHL = perceptron with geometric history tables), and AMD's Zen line began with a hashed
perceptron (Zen 1) before adding TAGE as the second level in Zen 2 (secondary sources; AMD does
not publish full predictor details — see Could-not-verify).

### 5. Indirect branch prediction: ITTAGE

**Primary source:** Seznec, "A 64-Kbytes ITTAGE indirect branch predictor," CBP-3/JWAC-2, 2011;
introduced with TAGE in the 2006 paper.

**Structure.** TAGE with the direction counter replaced by a **target address**. Tagless base T0
(last-target / default), plus **16 tagged tables** in the 64 KB championship design, history
lengths {0, 0, 10, 16, 27, 44, 60, 96, 109, 219, 449, 487, 714, 1313, 2146, **3881**}. Entry:
target + tag (9 bits for short tables, 13, then 15 bits) + **2-bit confidence counter** +
**1 useful bit**. Longest-history tag hit provides the target; if the provider's confidence is
zero (newly allocated), the alternate prediction may be used (USE ALT ON NA, −2% mispredictions).

**Storage trick — target locality:** targets are stored region-compressed: 18-bit offset +
7-bit pointer into a 128-entry target-region table (each entry a 14-bit region base + useful
bit; 240 bytes), saving 7 bits/entry. Tables total **506 Kbits**; plus region table and the IUM
(immediate-update mimicker, 384 bytes, compensates for retire-time update delay) = **65,392 bytes**
total prediction storage (+4,176 bits of history/control).

**History choice:** the submitted design's history vector records **only indirect jumps and
calls**, with **10 bits per indirect branch and 5 bits per call** mixed in (vs 1 bit in early
ITTAGE) — worth ~16% fewer mispredictions than 1-bit-per-branch history. (Seznec is candid that
restricting history to indirects/calls beat all-branch history only because of two specific
traces; the all-branch variant differed by only ~3,000 mispredictions over 40 traces.)

**Update:** on a correct prediction the provider's confidence increments; on a misprediction,
confidence decrements, and if it reaches zero the target field is *replaced* by the actual
target; up to 3 new entries are allocated in longer-history tables on a misprediction (budget
permitting; 1 for small predictors).

**What it learns:** which target a given indirect site takes *in a given calling/history
context* — virtual-call receiver type, function-pointer state, interpreter opcode dispatch.
**Static or dynamic?** The *set* of legal targets is a static property (points-to analysis /
class-hierarchy analysis bounds it, and monomorphic sites are statically obvious), but *which*
target on *this* execution is a runtime data property (the actual object in the variable).
ITTAGE's history conditioning exists precisely because the answer varies dynamically per context.

### 6. Return stack buffer (RSB / RAS)

**Mechanism, not learning.** On CALL, the return address (PC after the call) is pushed; on RET,
the top is popped as the predicted target. There is no training, no confidence, no correlation:
the prediction is *exact* whenever call/return pairing is well-nested and depth ≤ capacity —
it is a hardware mirror of the architectural call stack. Failures are mechanical: overflow
(deep recursion), underflow, unpaired calls (setjmp/longjmp, tail calls, hand-written assembly,
coroutine/fiber switches), and speculative pollution requiring checkpoint/repair (the subject of
Skadron et al., MICRO 1998, which documents Alpha 21164's 12-entry stack, 21264's 32 entries,
and repair mechanisms).

**Sizes (vendor-documented / measured):** Intel: 16 entries Pentium Pro through Skylake
(Intel's retpoline whitepaper); Agner Fog measures 22 on Ice Lake (**measured, not vendor —
unverified**). AMD (optimization guides): Bulldozer family 24; Zen/Zen 2: 32 (31 usable, ~15–16
per thread under SMT); Zen 3/4: 32 per thread; **Zen 5: 52 per thread**. XiangShan Kunminghu:
48 entries. Storage is trivial: depth × address width (e.g. 32 × ~40 bits ≈ 160 bytes).

**Static or dynamic?** Neither — it *copies* dynamic state whose value is architecturally
determined. It is the clearest example in the front end of a structure whose "prediction" a
compiler could in principle also make (return goes to the call site on the stack), but only
hardware sees the actual dynamic stack. Note the security afterlife: RSB underflow/stuffing
became a Spectre-era attack surface (retpoline, RSB stuffing on context switch) — a consequence
of it being trusted mechanism rather than statistical learner.

### 7. BTB / fetch-directed structures

**Function.** The BTB answers, *before decode*, "is there a branch in this fetch block, where
is it, what type, and where does it go if taken?" Without a BTB hit the front end can only fetch
sequentially. Entries store: (partial) tag/PC, target address (often offset-compressed),
branch type, and sometimes offset-within-block and a direction hint/counter. Fetch-directed
variants (XiangShan's FTB — Fetch Target Buffer) store per *fetch block*: start/end, the
branches inside it with types and targets, and per-branch 2-bit counters, so one lookup steers
a whole 64-byte block.

**Concrete published numbers:**
- **AMD Zen 4** (AMD Software Optimization Guide, via secondary summaries): **L1 BTB 1,536
  entries** (each entry can hold up to 2 branches in the same aligned 64-byte line), **L2 BTB
  7,680 entries**; separate Indirect Target Array ~3K entries (measured by Chips and Cheese,
  which measured L2 BTB capacity as 8,192 — **sources disagree, see Could-not-verify**); Zen 5's
  L1 BTB is ~10× larger per AMD's guide. Zen 1 for contrast: L0 BTB 8+8 taken branches, L1 256,
  L2 4,096, ITA 512 (secondary summaries of AMD guides).
- **XiangShan Kunminghu (Hot Chips 2024, open-source, tapeout-class):** 256-entry µBTB,
  2K-entry BTB (+ optional L2 BTB), 16K-entry TAGE-SC, 2K-entry ITTAGE, 48-entry RAS, in a
  3-stage overriding pipeline (BP1 µBTB → BP2 BTB+TAGE → BP3 ITTAGE+SC+RAS). This is the best
  *published* complete front-end budget split for a modern TAGE-SC-L-class core.
- **Intel:** BTB capacities are not officially published for recent cores (**unverified**);
  older manuals describe BTB-miss behaviour only (see §8).

**Overriding hierarchy** is the standard commercial pattern: a tiny fast predictor (µBTB /
bimodal) predicts in cycle 1, larger TAGE/BTB structures override a cycle or two later at the
cost of a small resteer bubble, because a single-cycle 500-Kbit predictor is physically
impossible. Latency, not just storage, is why commercial TAGEs are far smaller than CBP entries.

**Static or dynamic?** For **direct** branches the BTB content is almost purely static
information — target = PC + offset from the instruction encoding; the BTB is effectively a cache
of decode results, and its "learning" is just first-execution discovery. For **indirect**
branches the BTB's last-target entry is a 1-entry dynamic predictor (the degenerate case ITTAGE
generalises). Capacity misses (working-set/phase behaviour) are dynamic.

### 8. Static information already used

**(a) Static prediction rules in decoders (BTB-miss fallback).** Intel's Optimization Reference
Manual (Pentium Pro / Pentium II era, algorithm retained as software guidance since): branches
not in the BTB are predicted — unconditional: taken; **backward conditional: taken; forward
conditional: not taken** (BTFN). Pentium M/Core Solo/Duo dropped static prediction for
conditionals (dynamically predicted from first appearance); Intel still advises arranging code
to match BTFN. The RISC-V unprivileged spec gives the same guidance: on first encounter,
software should assume a **negative-offset (backward) branch is taken and a forward branch not
taken** (spec §2.5, as summarised in secondary sources — index-verified only). This is a purely
static, CFG-derived rule burned into the fetch path.

**(b) ISA branch hints.** x86 Pentium 4 introduced hint prefixes on Jcc: **0x2E = predict not
taken, 0x3E = predict taken**. Intel's own guidance discouraged them ("static hints only… best
to arrange the branch as the static predictor expects"); they have been **ignored by modern
processors for a long time** (Linux KVM patch discussion, Feb 2026, removing them as dead),
with a reported revival of a taken-hint effect on Redwood/Lion Cove-class cores for
predictor-unknown branches (**secondary, unverified from Intel documentation**). AArch64 has
**no direction-hint encoding** for conditional branches in the base ISA (**no primary source
found stating one; treat as absence-of-evidence**); ARM's static element is instead code-layout
convention. RISC-V base ISA likewise has no branch-hint instruction; its hint space (Zihintpause,
Zihintntl) covers pause/non-temporal locality, not direction. GCC/LLVM instead express static
knowledge via `__builtin_expect` / `[[likely]]` → **code layout** (hot path fall-through, cold
blocks moved away), which cooperates with BTFN/fetch-sequential behaviour rather than feeding
the predictor tables.

**(c) Profile-based static prediction accuracy.** Ball & Larus (PLDI 1993, "Branch Prediction
for Free"): program-analysis heuristics alone (loop, pointer, opcode, guard, loop-exit,
loop-header, call, store, return heuristics) achieve **~20% average misprediction including loop
branches, 26% for non-loop branches**; profile-based prediction was already known to be far
better (~10% miss). Fisher & Freudenberger (ASPLOS 1992): predicting each branch by its majority
direction *from a previous run* is **~90% accurate overall**, and cross-input profiles retain
**75–95% of "perfect" (same-input) profile accuracy** (best-matched trace ≈95%) — i.e., per-branch
bias is largely an input-independent, static property of the program. Calder et al.'s summary:
static profile-based methods "accurately predict 80–90% of branches." Young & Smith (ASPLOS
1994) showed even *static correlation* is exploitable at compile time: encoding profiled branch
correlation into code layout (branch reordering/duplication) improved static prediction accuracy
by up to 14.7% over plain profile prediction — a compile-time analogue of what TAGE's history
tables do dynamically.

**(d) Compiler-assisted / profile-seeded dynamic predictors — research only.** No commercial
predictor is known to be *seeded* from PGO data (**no primary source found; flagged
unverified**). The research literature attacks the interface differently: Jiménez & Lin's
*branch path re-aliasing* (compiler sets a hint bit per branch from path profiles so that paths
with different outcomes hash to different predictor entries — a 2048-entry GAg with re-aliasing
hit 6.5% misprediction vs 8.2% for gshare); Mahlke & Natarajan's *compiler-synthesised dynamic
prediction* (compiler emits instructions that compute a per-branch prediction function using
runtime register values — anticipating RUNLTS by ~30 years); hybrid schemes where a 2-bit
compiler hint classifies branches from profiles and hardware applies static prediction to the
always/never class and dynamic prediction to the rest (Zhang et al. 2001). The pattern: compilers
have repeatedly been shown able to supply *bias and classification*; no design has displaced
dynamic tables for *context-dependent* behaviour.

**(e) Static branches inside dynamic predictors.** Modern predictors implicitly special-case
the static extreme: a branch that is always taken/never taken in practice saturates T0 and its
TAGE entries and costs ~zero mispredictions after warmup; Bullseye's measurement (§9) implies
the converse — the *residual* error is concentrated in the non-static tail. One-sided-branch
handling also appears in recent predictor research (e.g. student/teacher "distilled" predictors
with a bypass for one-sided branches, CBP-NG era preprints — **secondary, unverified**).

### 9. Hard-to-predict, data-dependent branches

**The quantitative anchor (Bullseye, CBP2025 — Behrendt, Pun & Nair, arXiv:2506.06773):**
"over half of [TAGE-SC-L's] remaining mispredictions stem from a small set of hard-to-predict
(H2P) branches"; in a 30M-instruction SPEC-INT 2017 trace, **>50% of mispredictions come from
fewer than ten static H2P branches**. An H2P branch "may see hundreds of distinct TAGE entries
within a single millisecond of execution, none surviving long enough to gather confidence" —
i.e., its outcome is *not* a stable function of (PC, control history) at any affordable history
length. Bullseye's fix is still dynamic (per-branch perceptrons on local/global history, chosen
by a dynamic trial), and even it only moves 159 KB TAGE-SC-L from ~3.43 to **3.4045 MPKI**.

**Why they are hard:** the outcome is a function of *data values* — comparisons against input
data (the canonical sorted-vs-unsorted array example: same branch, ~0.1% misses on sorted data,
~50% on random data), hash-table probe outcomes, parser/tokeniser decisions on input bytes,
compression match/no-match decisions, search-tree comparisons. No function of control history
can predict a coin whose bias is in the data; and no static analysis can either, because the
values are not in the program. The strongest evidence is the direction of the 2025 frontier:
CBP2025's winner **RUNLTS** (Koizumi et al., Nagoya/U-Tokyo) is TAGE-SC-L **plus a component
correlating branch direction with register-value digests** — 3.197 MPKI / 140.3 CycWpPKI vs
3.363 for Seznec's TAGE-SC on the same traces, with the register components giving "the largest
and broadest gain, improving every trace category"; 3rd place LVCP similarly correlates with
*load values*. The championship had to add **data values as a new input dimension** (CBP2025
traces for the first time supply register values and memory addresses) to make progress — an
admission that control-history information is exhausted at ~3.4 MPKI on these traces.

**Diminishing returns confirm the wall:** CBP-5: 8 KB → 4.991 MPKI, 64 KB (8× storage) → 3.986.
CBP2025: 64 KB 2016 design = 3.750 on new traces; brute-force scaling to 192 KB = 3.438;
Seznec's re-tuned 192 KB = 3.363. Pruett et al. (cited by Bullseye) showed even a hypothetical
**unbounded-capacity** TAGE-SC-L converges only marginally beyond the 64 KB design — the residual
is information-theoretic (missing input features), not capacity.

**Do papers say no static analysis could predict them?** Not in those words in the sources
verified here (**flagged**). What the sources do establish: (i) Fisher & Freudenberger's ~90%
static ceiling is an *average dominated by biased branches*; the residual branches are those
whose direction varies within a run; (ii) Jiménez's linearly-separable framing bounds what
history-based learners can express; (iii) the CBP2025 field's pivot to register/load values is
behavioural evidence. A branch whose outcome is `a[i] < pivot` on adversarial/unsorted input is
unpredictable by *any* predictor without the data value — that is an information argument, not a
quote, and is presented as such.

### 10. Storage totals and budget split

**CBP-5 TAGE-SC-L (Seznec 2016, §6) — exact accounting:**

| | 8 KB entry | 64 KB entry |
|---|---|---|
| Base T0 | 4 Kbit pred + 1 Kbit hyst | 8 Kbit pred + 2 Kbit hyst |
| Tagged tables | 9 banks×128×13 b + 17 banks×128×17 b (tags 8 / 12 b) | 10 banks×1K×12 b + 20 banks×1K×16 b (tags 8 / 11 b) |
| Global history / path | 1,000 b / 27 b | 3,000 b / 27 b |
| USEALT counters + alloc monitor | 8×5 b + 10 b | 16×5 b + 10 b |
| **TAGE subtotal** | **58,165 bits** | **463,917 bits** |
| Loop predictor | 8 × 39 b = **312 bits** | 32 × 39 b = **1,248 bits** |
| Statistical Corrector | **8,872 bits** (10 tables ×128×6 b; 64×8 b thresholds + 12 b global; 5×8×6 b factors; histories: 64×6 b local, 16 b global, 8 b IMLI, 16 b backward; 2 chooser counters) | **58,190 bits** (20 tables: 2×1K + 8×512 + 9×256 + 1×128, all 6 b; 64×8 b thresholds + 12 b; 8×8×6 b factors; histories: 256×11 b + 16×16 b + 16×9 b local, 40 b global, 16 b backward, 8 b IMLI, 256×10 b constant-IMLI; 2 chooser counters) |
| **TOTAL** | **67,349 bits (~8.4 KB)** | **523,355 bits (~65.4 KB, i.e. the 512-Kbit class)** |

So the mission's "~100–200 Kbit class" guess is wrong for CBP-5: the two entries are **~67 Kbit
and ~523 Kbit**. The split is overwhelmingly TAGE: **86% (8 KB) / 89% (64 KB)**; SC is 13% / 11%;
the loop predictor is a rounding error (0.5% / 0.2%). At small budgets Seznec's stated policy is
to spend nearly everything on TAGE tables and keep SC/LP minimal; SC complexity is bought only
after TAGE saturates.

**Other reference budgets:** L-TAGE CBP-2: 261,952 bits total (TAGE 241.5 Kbit + loop 13 Kbit +
1,344 b control). ITTAGE 64 KB design: 65,392 bytes for target prediction *alone* (506 Kbit of
tables) — indirect prediction at championship scale costs as much as the whole conditional
predictor. CBP2025: 192 KB total budget for all entrants; Bullseye's accounting gives a scaled
TAGE-SC-L baseline of 159 KB + 28 KB H2P subsystem. XiangShan (silicon-class, §7) does not
publish bit totals, but its entry counts (16K TAGE-SC entries, 2K ITTAGE, 2K BTB, 48 RAS) imply
a total front-end prediction store roughly an order of magnitude below the CBP-5 64 KB entry —
the price of 1–3 cycle prediction latency and multi-branch-per-cycle access.

**Per-component "what is learned" summary for the design analysis:**

- **Pure mechanism (no learning):** RSB (copies the call stack), BTB-for-direct-branches
  (caches decode/static target), GHR/path register (records, does not infer).
- **Static / profile property, learned dynamically only for convenience:** T0 bias; loop trip
  counts for constant/stable loops; SC bias tables; BTB indirect last-target for monomorphic
  sites. A PGO-seeded design could in principle initialise all of these — the research record
  (§8d) shows compilers supplying exactly this class of information, and no evidence it has been
  productised in predictor seeding.
- **Genuinely dynamic (phase, input, workload):** TAGE's (PC × history-context) entries and the
  choice of history length per context; SC's residual-error model and IMLI/local-history
  features; ITTAGE's context→target mapping for polymorphic sites; all H2P/data-dependent
  behaviour (§9), which even dynamic control-history learning cannot capture and which the
  2025 frontier attacks only by consuming runtime *data values*.

---

## Could not verify

- **Exact original TAGE (2006) headline MPKI table** — the JILP 2006 paper was reached only via
  search-result excerpts and secondary summaries (e.g. ~2.55 misp/KI for TAGE in Seznec's CBP-1
  retrospective list, vs 2.82 for O-GEHL); the full text was not opened. Treat CBP-1 numbers as
  index-only.
- **Perceptron headline numbers vary by version** (HPCA 2001 vs tech report vs TOCS 2002:
  1.94% / 4.6% misprediction at 4 KB in different abstracts, different baselines). The qualitative
  claims (linear scaling, linearly-separable branches) are consistent across versions.
- **AMD Zen L2 BTB size:** AMD guide summaries say 7,680 entries for Zen 4; Chips and Cheese
  microbenchmarks suggest 8,192. Reported both; unresolved.
- **Intel commercial predictor internals** (TAGE use since Haswell, BTB sizes, RSB beyond
  Skylake's documented 16): widely repeated in secondary sources, **not verified from Intel
  primary documentation** in this run. Same for "Samsung/Arm use perceptron/TAGE" claims.
- **ARM branch-hint absence** and the **Lion Cove taken-hint revival**: secondary sources only.
- **No primary source found** for (a) any commercial predictor initialised/seeded from PGO data,
  or (b) an explicit statement in a predictor paper that H2P branches are unpredictable by static
  analysis *in principle* — §9 presents the information argument as analysis, not quotation.
- **CBP2025 full standings beyond 1st/2nd/3rd** (RUNLTS 3.197, TAGE-SC 3.363, LVCP 3rd) and the
  CBP-NG (2026) results were only index-verified.
- The 39-bit loop entry in CBP-5 is Seznec's accounting figure; the paper does not itemise its
  fields (itemisation given here is from L-TAGE/ISL-TAGE, which use larger entries).

## Sources

All read 2026-12-20 (EST). "Verified" = full text opened via browser_open; "index" = search-result text only.

1. Seznec, "TAGE-SC-L Branch Predictors Again," CBP-5/JWAC-5, 2016 (HAL hal-01354253) — **verified** — https://safari.ethz.ch/digitaltechnik/spring2019/lib/exe/fetch.php?media=cbp2016-tage-sc-lagain2016seznec.pdf
2. Seznec, "A 256 Kbits L-TAGE branch predictor," JILP 9 / CBP-2, 2007 — **verified** — http://www.irisa.fr/caps/people/seznec/L-TAGE.pdf
3. Seznec, "A 64-Kbytes ITTAGE indirect branch predictor," JWAC-2/CBP-3, 2011 — **verified** — https://doczz.net/doc/7611059/a-64-kbytes-ittage-indirect-branch-predictor
4. Seznec, "TAGE-SC for CBP2025," CBP 2025 (SiFive) — **verified** — https://ericrotenberg.wordpress.ncsu.edu/files/2025/06/cbp2025-final37-Seznec.pdf
5. Seznec, "A 64 Kbytes ISL-TAGE branch predictor," CBP-3, 2011 — index — https://jilp.org/jwac-2/program/cbp3_03_seznec.pdf
6. Seznec & Michaud, "A case for (partially) tagged geometric history length branch prediction," JILP 8, 2006 — index — https://www.scribd.com/document/807157516/A-case-for-partially-tagged-geometric-history-length-branch-prediction
7. Seznec, San Miguel & Albericio, "The Inner Most Loop Iteration counter," MICRO 2015 — index — http://www.irisa.fr/alf/downloads/seznec/IMLI.pdf
8. Seznec, "TAGE-SC, an engineering cookbook," Inria RR-9561, Nov 2024 — index (via CBP2025 paper and INRIA page) — https://team.inria.fr/pacap/members/andre-seznec/branch-prediction-research/
9. Koizumi et al., "RUNLTS: Register-value-aware Predictor Utilizing Nested Large Tables," CBP 2025 (1st place) — index — https://ericrotenberg.wordpress.ncsu.edu/files/2025/06/cbp2025-final44-Koizumi.pdf ; award notice — https://www.nitech.ac.jp/eng/news/2025/13288.html
10. Behrendt, Pun & Nair, "Taming Wild Branches… Bullseye Predictor," CBP 2025, arXiv:2506.06773 — index — https://arxiv.org/abs/2506.06773
11. Ros, "A Deep Dive Into TAGE-SC-L," CBP 2025 — index (64 KB TAGE-SC-L = 3.7506 MPKI on CBP2025 105 training traces; optimised variant 3.4120 on CBP-5 traces) — https://ericrotenberg.wordpress.ncsu.edu/files/2025/06/cbp2025-final2-Ros.pdf
12. Jiménez & Lin, "Dynamic Branch Prediction with Perceptrons," HPCA 2001; "Neural Methods for Dynamic Branch Prediction," ACM TOCS 2002 / UT TR01-50 — index — https://www.cs.utexas.edu/ftp/techreports/tr01-50.pdf
13. Jiménez, "Fast Path-Based Neural Branch Prediction," MICRO 2003 — index — http://courses.grainger.illinois.edu/ece511/Fa2004/papers/Jimenez.2003.MICRO.pdf
14. Ball & Larus, "Branch Prediction for Free," PLDI 1993 — index — https://safari.ethz.ch/digitaltechnik/spring2020/lib/exe/fetch.php?media=brfree.pdf
15. Fisher & Freudenberger, ASPLOS 1992, via DEC WRL TN-42 summary and Calder et al., CU-CS-690-93 — index — https://mirrors.pdp-11.ru/_bitsavers/pdf/dec/tech_reports/WRL-TN-42.pdf ; https://spl.cde.state.co.us/artemis/ucbserials/ucb51110internet/1993/ucb51110690internet.pdf
16. Young & Smith, "Improving the Accuracy of Static Branch Prediction Using Branch Correlation," ASPLOS 1994 — index — https://citeseerx.ist.psu.edu/document?doi=fa3d7b4b4daa3b737c24d78db1158209bc758802&repid=rep1&type=pdf
17. Jiménez & Lin, "Branch Path Re-Aliasing" — index — https://people.engr.tamu.edu/djimenez/pdfs/fddo4.pdf ; Mahlke & Natarajan, "Compiler Synthesized Dynamic Branch Prediction" — index — https://www.academia.edu/149212/Compiler_Synthesized_Dynamic_Branch_Prediction
18. Skadron et al., "Improving Prediction for Procedure Returns with Return-Address-Stack Repair Mechanisms," MICRO 1998 — index — https://mrmgroup.cs.princeton.edu/papers/micro31_retstack.pdf
19. RSB sizes compendium (AMD optimization guides; Intel retpoline paper; Agner Fog) — index — https://parallelprogrammer.substack.com/p/covert-caches-return-stack-buffer ; https://x86-64.net/insn/ret/
20. AMD Zen 4 front end (AMD Software Optimization Guide summary; Chips and Cheese measurements) — index — https://x86-64.net/optimize/zen-4/ ; https://chipsandcheese.com/p/amds-zen-4-part-1-frontend-and-execution-engine
21. XiangShan Kunminghu, Hot Chips 2024 — index — https://hc2024.hotchips.org/assets/program/conference/day2/29_HC2024.ChineseAcademy.XiangShan.Kaifan.final.pdf ; XiangShan docs (FTB/TAGE-SC/ITTAGE/RAS roles; Nanhu TAGE table: T0 2048×2 b, T1–T4 4096 entries, tag 8 b, ctr 3 b, u 1 b) — index — https://docs.xiangshan.cc/projects/design/en/kunminghu-v2/frontend/BPU/TAGE-SC/
22. Intel static prediction & branch hints: Intel Architecture Optimization Manual (242816-003) — index — https://www.ardent-tool.com/CPU/docs/Intel/IA/242816-003.pdf ; Pentium 4 hint prefixes (Intel via GCC list; KVM removal discussion 2026) — index — https://gcc.gnu.org/legacy-ml/gcc/2008-02/msg00625.html ; https://lore.kernel.org/kvm/20260225190213.GA2755431@ax162/T/
23. RISC-V first-encounter BTFN guidance — index — https://en.wikipedia.org/wiki/RISC-V
