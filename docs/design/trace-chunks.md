# Explicit ISA Trace Chunks — Exploration

Status: **idea exploration, not a ruling** (user idea, 2026-12-30).
Question: taken branches limit how many instructions fetch can deliver;
can the compiler arrange instructions into chunks that exactly fit a
trace-cache entry, with branch taken/untaken tags in the chunk, and
attach the trace cache explicitly to the ISA?

Conventions: **[V]** verified from literature/project record with
conditions. **[E]** estimate/judgment, flagged. Numbers from private
benchmarks are numbers only, per standing rule.

## 1. Landscape

### 1.1 Rotenberg trace cache (MICRO-29, 1996) [V]

A trace holds at most `n` instructions and `m` basic blocks, identified
by starting address plus up to `m-1` branch outcomes — lookup key is
entry PC + predicted path, not PC alone. Evaluated `n=16, m=3`, 64
direct-mapped lines, 4 KiB instruction storage + 712 B tags/control.
+28% average over conventional sequential fetch on IBS + SPEC92
integer; tech report: integer +34% vs one-block/cycle fetch, +17% vs
multiple contiguous blocks/cycle; FP +16%/+9%. Old wide-fetch
simulation results, not modern-core expectations.
Sources: https://users.cs.utah.edu/~rajeev/cs7810/papers/rotenberg96.pdf
https://ericrotenberg.wordpress.ncsu.edu/files/2025/06/techreport_MICRO-29_rbs.pdf

Implication: path-keyed identity duplicates code reachable through
different paths/entry points; capacity is charged for duplication.

### 1.2 Pentium 4 execution trace cache [V, partly]

~12K decoded uops as primary L1 instruction cache, up to 3 uops/cycle
delivery; miss fetches from L2 and decodes; Intel claimed hit rate
similar to 8-16 KiB conventional I-cache. 6 uops/line is secondary-
source only, not verified from Intel primary text. No verified Intel
explanation for abandonment; credible inference is area/capacity
inefficiency — decoded uops wider than x86 bytes, same instruction
replicated across traces, large structure with 8-16 KiB-equivalent hit
behaviour. Treat as analysis, not Intel-stated reason.
Sources: https://www.intel.com/pressroom/archive/releases/2000/dp082200.htm
https://old.chipsandcheese.com/2022/06/17/intels-netburst-failure-is-a-foundation-for-success/

### 1.3 Modern uop/op caches — successor, not trace caches [V]

| Core | Capacity | Delivery |
|---|---:|---:|
| Intel Golden Cove | 4K uops | 8 uops/cycle |
| AMD Zen 4 | 6.75K macro-ops | 9/cycle |
| AMD Zen 5 | ~6K (sources differ 6K/6.75K/6144) | 12/cycle (2x6) |

Indexed by code-address window, not dynamic path: avoids most path
duplication, bypasses decode, delivers wider than legacy decode.
Switch back to fetch/decode typically at taken branch.
Sources: https://cdrdv2-public.intel.com/821613/355308-Optimization-Reference-Manual-050-Changes-Doc.pdf
https://x86-64.net/optimize/zen-4/ https://x86-64.net/optimize/zen-5/

### 1.4 Loop stream detector [V]

Nehalem LSD replays <=28 uops from IDQ, no fetch/decode/cache reads
when locked; criteria incl. <=8 branches, no CALL/RET. Golden Cove
IDQ 144 uops, Redwood Cove 192 as improved loop buffer. Cheapest
production "trace chunk": replay of queued loop body; saves frontend
energy/latency, does not solve general multi-block fetch.
Source: https://x86-64.net/optimize/sandy-bridge/

### 1.5 FDIP / UDP fetch-directed prefetch [V]

FDIP (Reinman/Calder/Austin, MICRO-32 1999): decouple predictor from
I-cache fetch via Fetch Target Queue; predictor runs ahead, FTQ
addresses drive instruction prefetch even while demand fetch stalls.
Original headline speedup not verified from retrieved text — do not
quote. UDP (ISCA 2024): learns FDIP candidate utility, adapts FTQ
depth; +3.6% avg IPC, up to +16.1% over state-of-art FDIP, 8 KiB,
10 datacenter workloads.
Sources: https://web.cs.ucla.edu/~reinman/mars/papers/MICRO-99-FDP.pdf
https://5surim.github.io/papers/isca2024_UDP.pdf

### 1.6 Software trace cache (Ramirez et al.) [V]

Profile-guided code layout, not hardware: chain frequently sequential
basic blocks contiguously, map chains to reduce I-cache conflicts.
Large low-loop deterministic codes: STC similar/better than hardware
trace cache; STC + small HTC ~ HTC of double size. Selective
taken-branch traces + STC: 32-entry/2 KiB trace cache performed like
2048-entry/128 KiB in their setup. Compiler layout and hardware
trace storage are substitutes over much of the trace population.
Source: https://experts.illinois.edu/en/publications/software-trace-cache-for-commercial-applications/

### 1.7 Superblock / hyperblock / EDGE-TRIPS [V]

Superblock: single-entry multiple-exit, one frequent path, side
entrances eliminated by tail duplication, internal branches are side
exits. Hyperblock: multiple paths merged by if-conversion/predication,
pays predicated-off slots. EDGE: block-atomic execution + direct
instruction communication in block. TRIPS: predicated hyperblock up to
128 insns, <=32 loads/stores, 32 register reads/writes, constant
outputs + one branch decision; 8 blocks x 128 in flight, up to
16 issue/cycle; larger window at cost of more instructions executed.
Sources: https://cacm.acm.org/federal-funding-of-academic-research/the-trips-project/
https://www.cs.utexas.edu/users/mckinley/papers/trips-cgo-2006.pdf

### 1.8 Landscape reading

Historical sweet spots are small: Rotenberg 16 insns/3 blocks, P4
6 uops/line, LSD 28 uops, modern op-cache entries 6-9 ops. TRIPS
128-insn atomic block is the outlier, requiring predicated hyperblocks
+ constant-output restrictions. Production converged to address-keyed
decoded-op cache + strong prediction/FDIP + loop replay, away from
path-keyed traces; duplication/area inefficiency is the suspected
reason, Intel rationale unverified.

## 2. Measured DAGGER need

Existing §19.5 traces, both compiler optimizations, 2 lanes; replay
reproduces §19.5 cycles exactly (candidate 87,296/1,036,633/403,364;
current 88,361/1,101,248/420,693 corpus/CoreMark/Dhrystone).

### 2.1 Taken branches and run length [V]

Segment = dynamic insns up to and including taken branch.

| point | program | taken/1k | segment mean/median/p90 | segments <=4 |
|---|---|---:|---|---:|
| candidate | corpus | 52.8 | 18.9/22/37 | 20.9% |
| candidate | CoreMark | 48.1 | 20.8/14/61 | 13.9% |
| candidate | Dhrystone | 61.8 | 16.2/12/32 | 8.7% |
| current | corpus | 52.7 | 19.0/22/37 | 20.9% |
| current | CoreMark | 46.7 | 21.4/15/64 | 13.7% |
| current | Dhrystone | 61.8 | 16.2/12/32 | 8.7% |

Composition fact: taken discontinuities dominated by unconditional
jump/call/return (41-43/1k), conditional taken only 5-19/1k.
Distribution bimodal: 9-21% segments <=4 insns, median run 12-22,
p90 32-64. Fetch is not branch-truncation-bound on average at
4-wide: mean run ~16-21 insns = 4-5 fetch cycles per taken branch.

### 2.2 Fetch/dispatch stall share vs relaxation value [V]

Fetch-width stall 12-32% of cycles, dispatch 15-29% (net-drain
attribution). But relaxation: fetch 4->8 insn/cycle gains only
-0.01% to -0.10% cycles (attribution rotates into dispatch);
fetch 4->2 costs +0.29% to +1.56%; dispatch 4->8 gains -0.11% to
-0.53%; fetch8+dispatch8 -0.18% to -0.92%. IPC 1.38-1.63,
head/FU/dispatch-bound; 4-wide fetch already exceeds need, even
2-wide nearly free in this model. Mispredicts 2.0-6.5/1k,
branch-mispredict stall 2.3-5.3% of cycles candidate.

### 2.3 Fetch packet truncation (trace-derived packing) [V, model limit]

Timing model has no fetch packets: width resource + byte token
bucket with credit carryover; taken branches/line boundaries do not
truncate. Greedy packing simulation (<=4 insns, byte cap, stop after
taken): candidate avg fill 3.58-3.69, <4 packets 15-17% ~100% taken
cause; current avg fill 3.18-3.47, <4 packets 33-55%, byte cap main
cause (CoreMark 74% of truncations; dynamic 4.27 B/insn vs 4 B/insn
budget at 16 B/cycle 4-wide). Byte-bucket credit means packet
truncation overstates byte-cap cost vs sustained bandwidth.
I-miss 0.35-1.89/1k, essentially compulsory; delays fetch, does not
truncate packet.

Cannot answer from traces: real candidate fetch density (16 B/insn
normalisation artifact), fetch-buffer/BTB-miss bubbles, wrong-path
pollution (correct-path traces only), wider-machine fetch need
(head/FU bound moves first). Corpus 81% fib by dynamic count.

### 2.4 Need verdict [E]

At current machine point (4-wide fetch/dispatch, head width 2/lane,
IPC <=1.63) trace chunks solve a problem the model says is worth
<0.1% cycles via fetch width. Value case must be one of: (a) wider
machine (dispatch/head scale, fetch becomes bound — chunk delivers
16-32 insns/entry across taken branches); (b) frontend energy/latency
(chunk = one tag lookup + wide read, LSD-like); (c) dispatch-unit
simplification (chunk header carries fiber/lane/branch metadata
compiler already knows — DAGGER-specific, §3.4); (d) I-cache
miss/bandwidth on larger code footprints than measured. Prototype
must price (a)+(c), not naive fetch width at current point.

## 3. Design possibilities for DAGGER

### 3.1 Variant A: compiler-laid chunks in memory image (software trace cache + header)

Compiler lays hot path contiguously as chunk: header word (length in
insns/bytes, branch outcome mask, exit target table pointer/count),
body = existing variable-length insns with embedded branches retained.
Fetch reads header, then whole chunk into trace buffer/entry;
embedded branches checked against outcome mask as they resolve;
mismatch = chunk exit to side target (superblock side exit).
No new instruction encoding; chunk is layout + header convention.
Duplication: tail-duplicated side entrances, profile-dependent hot
path choice; cold paths remain ordinary code (fallback = current
fetch). This is STC + explicit header — lowest ISA risk.

### 3.2 Variant B: ISA chunk descriptor instruction/header word

New encoding: CHUNK header instruction (48/64-bit tier) declaring
following N insns / B bytes as chunk, branch mask, exit count;
or descriptor-like chunk template loaded like LDESC. Hardware may
cache chunk by entry PC in trace cache, tag = PC + outcome mask;
hit delivers chunk insns at dispatch width without per-branch fetch
redirect. Explicit ISA attachment user proposed. Costs encoding
space, header fetch overhead on miss/cold path, SMC/JIT invalidation
(chunk cache coherent with stores to code — P4 lesson), security:
header trusted only after tag/mask verification against actual branch
outcomes; malformed header must trap or fall back, never execute
unverified path.

### 3.3 Variant C: branch tags in chunk, predictor verifies

Chunk body carries per-embedded-branch taken/untaken tag (in header
mask, 1 bit/branch, or in branch encoding spare bit). Predictor
predicts chunk entry + path; fetch streams chunk while predicted
outcomes match tags; first mismatch exits chunk at that branch
target, remainder discarded. Equivalent to Rotenberg tag moved from
cache tag into code image: compiler states path, hardware verifies.
Indirect/call/return: chunk exit points (return address stack /
BTB still needed); call inside chunk either exit or inline target
chunk link (chunk-to-chunk direct link field = trace cache next-trace
pointer in ISA). Precise traps mid-chunk: chunk is fetch unit only,
commit per instruction, trap PC = insn PC inside chunk; header must
not be architectural state. Descriptors/LSQ anchor unchanged if chunk
is fetch-only; descriptor phase binding across chunk boundary must
not assume chunk atomicity.

### 3.4 DAGGER-specific: chunk as dispatch metadata carrier [E]

DAGGER compiler already knows fiber formation, lane partition, hand
agreements at chunk scope. Header could carry: fiber count/heads
bitmap, lane split point, remote-export list, descriptor count —
dispatch reads header instead of rediscovering per instruction,
SETF cursor moves at chunk entry only. This is the differentiated
value vs generic trace cache: chunk = compiler-scheduled region
(superblock) whose header is scheduling metadata, fetch delivery
across taken branches is secondary. Interaction: fibers formed
within chunk, agreements at chunk exits = current segment
agreements; chunk size vs segment size (allocator segments already
exist — chunk could BE the segment, made explicit in code image).

### 3.5 Chunk size

Candidates 8/16/32 insns. Measured segment median 12-22, mean
16-21: 16-insn chunk ~ one taken-branch run, 32 spans ~2 runs
(Rotenberg 16/3 blocks; op-cache entry 6-9). Bytes vs insns:
variable length 16-64b, dynamic ~4 B/insn current — 16 insns ~64 B
= one cache line; chunk entry 64 B aligns fetch line, header in
first 8 B. 32 insns ~128 B = 2 lines, entry read bandwidth doubles.
Size in bytes (line multiple) with insn count in header is the
hardware-friendly form [E]; insn-count cap (<=32) bounds dispatch
bookkeeping.

### 3.6 Costs/risks

Code duplication (tail duplication, multiple hot paths), profile
dependence (chunk layout stale under phase change; fallback path
must stay correct and reasonably fast), I-cache footprint growth vs
hit-rate, SMC/JIT invalidation, indirect-branch exits, precise
exceptions, security header trust, compiler complexity (chunk
formation = superblock formation + layout + agreement placement).
Predicated hyperblock form rejected initially: DAGGER has no
predication, predicated-off slots waste width [E].

## 4. Priced comparison vs alternatives

| Alternative | What it buys | Cost | DAGGER fit |
|---|---|---|---|
| Wider fetch + multi-branch predict | delivery across taken branches | predictor/BTB complexity, fetch power | measured worth <0.1% at current point; needed only if dispatch/head scale |
| Address-indexed uop/op cache | decode bypass, wide delivery | decoded storage, switch at taken branch | DAGGER decode is placement-first, cheap [E]; less to bypass than x86 |
| FDIP/UDP prefetch | I-miss latency hiding | FTQ + prefetcher, wrong-path pollution | I-miss 0.35-1.89/1k measured, compulsory — little to hide at this scale |
| Basic-block layout only (STC) | contiguous hot path, fewer taken truncations | profile layout, duplication | cheapest; variant A without header is this — baseline chunk must beat |
| ISA trace chunk (A/B/C) | chunk delivery + dispatch metadata + explicit path | encoding/header, duplication, invalidation | differentiated only via §3.4 metadata; fetch-only chunk ~ STC+header |

## 5. Measurement plan

Timing model plugin: trace-chunk fetch component (trait per
structure, existing framework): parameters chunk_insns {8,16,32},
branches_per_chunk {1,2,4}, chunk_cache_entries {0=layout-only,
64,256,1024}, header_bytes, exit_penalty, dispatch_metadata on/off
(SETF/agreement rediscovery removed). Sweep at current point AND
scaled point (dispatch 8, head width 4/lane) — decision-relevant
point is scaled. Compiler: chunk formation from allocator segments,
layout + header emission variant A first (no ISA change), Sail
ignores header (NOP-class) or validates mask in checked mode.

Pre-registered decision rule [E]: prototype ISA variant B only if
variant A layout+header at scaled point gains >=2% cycles over STC
layout-only baseline on corpus+private benchmarks, or dispatch-
metadata form gains >=2% at current point; else record as measured
negative, keep layout-only. Fetch-width gain at current point alone
does not justify (measured bound <0.1%).

## 6. Recommendation

Prototype variant A first: compiler-laid chunks with header, fetch
plugin in timing model, scaled-machine sweep. It prices layout,
header, metadata, and chunk-cache effects without encoding commitment;
variant B/C ISA forms only if A clears decision rule. Expectation
flagged: at current machine point gain ~0; case rests on scaled
dispatch/head and dispatch metadata.

## 7. Variant A prototype results (2026-12-30)

Timing-model fetch plugins implemented (`timing/src/components.rs`,
sweep `timing/sweep_trace_chunks.py`): `packet` (realistic no-chunk
baseline: <=insn/cycle and <=bytes/cycle per packet, packet ends
after a taken branch), `layout` (software-trace-cache baseline:
direct taken branches do not truncate), `trace-chunk` (variant A
simulated from the dynamic stream: first execution of an entry PC
builds the template packet-paced, re-entry delivers the entry at
16 insns/cycle across embedded direct branches, PC-sequence
verification, mismatch exit penalty 1 cycle, call/indirect/return
are exit points, header charged 1 instruction-equivalent,
branches/chunk <=4, 1024 entries). Metadata form = chunk16 +
`promote_latency=0` assumption only (header carries fiber/lane
metadata, dispatch does not rediscover; SETF instructions still
dispatch, so this is a lower bound on metadata value, stated).

Formation is oracle-optimistic: templates form from the actual
dynamic stream, not a stale profile. Mismatch exits measured 0
everywhere (mechanism unit-tested; boundary alignment plus oracle
formation), so real compiler-formed chunks would do worse, never
better, than these numbers.

Traces: candidate (fibers16/reach16/hands24/remote-through-h12,
endpoint profile) and current encoding (base profile), 2 lanes,
corpus per-file summed + private benchmarks numbers only. Width
fetch reproduces section 19.5 exactly (candidate
87,296/1,036,633/403,364; current 88,361/1,101,248/420,693
corpus/CoreMark/Dhrystone), validating traces. Scaled point:
fetch 8 insn/cycle (bytes x2), dispatch/commit 8, head width
4/lane, FU x2, ROB 384, checkpoints 64. Ideal cycles are
fetch-mode invariant (dataflow bound): candidate
6,822/441,286/78,132, current 8,656/511,929/88,989.

### 7.1 Cycles: chunk vs layout-only / packet (%)

| encoding | program | point | layout vs packet | chunk8 | chunk16 | chunk32 | chunk16+meta |
|---|---|---|---:|---:|---:|---:|---:|

| candidate | corpus | current | +0.00 | -0.01/-0.01 | -0.01/-0.01 | -0.01/-0.01 | -0.05/-0.05 |
| candidate | corpus | scaled | +0.00 | -0.12/-0.12 | -0.12/-0.12 | -0.12/-0.12 | -0.18/-0.18 |
| candidate | coremark | current | -0.02 | -0.03/-0.05 | -0.03/-0.05 | -0.03/-0.05 | -0.23/-0.25 |
| candidate | coremark | scaled | -0.02 | -0.01/-0.03 | -0.01/-0.03 | -0.01/-0.03 | -0.34/-0.36 |
| candidate | dhrystone | current | -0.00 | +0.00/-0.00 | +0.00/-0.00 | +0.00/-0.00 | -0.05/-0.05 |
| candidate | dhrystone | scaled | +0.00 | -0.00/-0.00 | -0.00/-0.00 | -0.00/-0.00 | -0.12/-0.12 |
| current | corpus | current | +0.00 | -0.04/-0.04 | -0.04/-0.04 | -0.04/-0.04 | -0.10/-0.10 |
| current | corpus | scaled | +0.00 | +0.07/+0.07 | +0.07/+0.07 | +0.07/+0.07 | -0.01/-0.01 |
| current | coremark | current | -0.00 | -0.07/-0.07 | -0.07/-0.07 | -0.07/-0.07 | -0.23/-0.23 |
| current | coremark | scaled | -0.02 | -0.02/-0.03 | -0.03/-0.05 | -0.03/-0.05 | -0.35/-0.36 |
| current | dhrystone | current | -0.00 | -0.01/-0.01 | -0.01/-0.01 | -0.01/-0.01 | -0.07/-0.07 |
| current | dhrystone | scaled | -0.00 | -0.04/-0.04 | -0.04/-0.04 | -0.04/-0.04 | -0.16/-0.16 |

Absolute cycles, current point (width/packet/layout/chunk16/meta):

- candidate corpus: 87,296/90,599/90,599/90,592/90,552
- candidate coremark: 1,036,633/1,045,988/1,045,779/1,045,505/1,043,393
- candidate dhrystone: 403,364/406,097/406,096/406,096/405,882
- current corpus: 88,361/90,922/90,922/90,883/90,831
- current coremark: 1,101,248/1,110,959/1,110,941/1,110,203/1,108,350
- current dhrystone: 420,693/423,248/423,247/423,205/422,967

Scaled point (width/packet/layout/chunk16/meta):

- candidate corpus: 64,546/68,589/68,589/68,510/68,465
- candidate coremark: 858,628/871,114/870,943/870,842/868,006
- candidate dhrystone: 302,108/305,917/305,917/305,916/305,559
- current corpus: 65,191/69,124/69,124/69,171/69,115
- current coremark: 897,708/911,234/911,093/910,781/907,921
- current dhrystone: 317,004/320,563/320,562/320,439/320,063

Packet truncation itself costs +0.6% to +3.8% cycles vs the
shipped width fetch (no truncation, byte-credit carryover), and
layout recovers essentially none of it (layout vs packet
-0.02%..0.00%): at both machine points dispatch/head width, not
taken-branch truncation, binds. Chunk delivery cuts fetch-stall
attribution sharply (e.g. candidate CoreMark current point
151,174 layout -> 103,499 chunk16 fetch-stall cycles) but cycles
move -0.03%: attribution rotates into dispatch/head, confirming
section 2.2 relaxation reading. Chunk size 8/16/32 is
indistinguishable in cycles at nearly every point.

### 7.2 Chunk statistics (current point)

| encoding | program | chunk | hit % | avg len | utilisation % | delivered % | templates | duplication |
|---|---|---:|---:|---:|---:|---:|---:|---:|

| candidate | corpus | 8 | 74.3 | 7.2 | 90 | 93.6 | 417 | 1.05 |
| candidate | corpus | 16 | 65.3 | 11.4 | 71 | 93.5 | 266 | 1.06 |
| candidate | corpus | 32 | 55.5 | 17.4 | 54 | 93.5 | 195 | 1.07 |
| candidate | coremark | 8 | 76.0 | 6.9 | 86 | 95.0 | 1024 | 0.79 |
| candidate | coremark | 16 | 65.0 | 11.8 | 74 | 95.0 | 944 | 1.25 |
| candidate | coremark | 32 | 55.8 | 17.5 | 55 | 95.0 | 618 | 1.25 |
| candidate | dhrystone | 8 | 76.2 | 6.8 | 85 | 95.2 | 501 | 1.10 |
| candidate | dhrystone | 16 | 66.7 | 11.0 | 69 | 95.2 | 307 | 1.11 |
| candidate | dhrystone | 32 | 58.0 | 16.0 | 50 | 95.2 | 220 | 1.11 |
| current | corpus | 8 | 74.3 | 7.2 | 90 | 93.4 | 437 | 1.05 |
| current | corpus | 16 | 65.3 | 11.4 | 71 | 93.4 | 276 | 1.07 |
| current | corpus | 32 | 55.5 | 17.4 | 55 | 93.4 | 199 | 1.07 |
| current | coremark | 8 | 76.3 | 7.0 | 87 | 95.2 | 1024 | 0.80 |
| current | coremark | 16 | 65.3 | 12.0 | 75 | 95.2 | 929 | 1.27 |
| current | coremark | 32 | 56.0 | 17.9 | 56 | 95.2 | 604 | 1.27 |
| current | dhrystone | 8 | 76.2 | 6.8 | 85 | 95.2 | 501 | 1.09 |
| current | dhrystone | 16 | 66.8 | 11.0 | 69 | 95.2 | 310 | 1.11 |
| current | dhrystone | 32 | 58.0 | 16.0 | 50 | 95.2 | 221 | 1.11 |

Hit rate falls with chunk size (76% at 8, 65-67% at 16, 56-58%
at 32) while delivered share stays 93-95%: cold/build and
exit-point instructions are the residue. Utilisation 85-90% at
8, 69-75% at 16, 50-56% at 32 (exit points truncate chunks
before they fill). Duplication 1.05-1.27x template instructions
per distinct PC (chunk8 CoreMark <1 is 1024-entry eviction, not
negative duplication). Mismatch exits 0, redirect aborts 0
(fetch runahead means redirect rarely lands mid-chunk in this
model; both are model limits, flagged).

### 7.3 Verdict against pre-registered rule

Rule (section 5): ISA variant B only if variant A gains >=2%
cycles over layout-only at scaled point, or metadata form >=2%
at current point.

**Rule not met, by an order of magnitude.** Best scaled chunk vs
layout: -0.12% (candidate corpus); all other scaled points
-0.04%..+0.07%. Best metadata at current point: -0.23%
(CoreMark, both encodings); corpus/Dhrystone -0.05%..-0.10%.
Measured negative: keep layout-only, do not prototype ISA
variant B on fetch-delivery or promote-metadata grounds.
Reopen only if a future machine point is fetch-bound in
relaxation terms (not stall share), or metadata carries more
than promote removal (e.g. dispatch-slot elimination for
SETF/agreement instructions, unpriced here), or code footprint
makes I-miss/bandwidth bind at larger scale than measured.

