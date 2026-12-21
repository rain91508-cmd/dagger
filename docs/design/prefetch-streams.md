# Architecture Idea: Prefetch Streams — Compiler-Configured Patterns, Hardware-Controlled Timing

Status: **idea, recorded 2026-12-20. Not yet ruled as the DAGGER design; unevaluated.**
Origin: proposed by Chen Peng, 2026-12-20; feasibility analysis in the DAGGER study chat of the same date.

Reconciliation (2026-12-21, O9 ruled — isa-encoding.md §7.7,
§11): the encoding as landed differs from the mechanism
sketch below in two particulars. Element granularity is
**not** written into the descriptor by the configuration
instruction; it comes from the triggering load descriptor's
size field, latched by the first trigger after
configuration, and all triggers of one stream must agree on
it. And the 2D tiled form's dimensions are value−1 encoded
in 6 bits each — tiles to 64×64, with larger tiles split
across stream descriptors (7 exist); PFCONF's reserved bits
were not spent on wider dimensions or a granularity field,
and stream configuration was not moved into the CSR space.
PFCONF (isa-encoding.md §5.2) is the configuration
instruction; stream ids are 1–7.

## Motivation

Conventional data prefetchers spend most of their area and power on
*learning*: stride tables, pattern histories, training state — all to
rediscover at run time, imperfectly and after a training delay, a
fact that is statically known: most regular access patterns are
visible in the code. Hardware-supported patterns, meanwhile, are
hardened to whatever the prefetcher was designed to detect.

The compiler usually *does* know the pattern. This idea states it
architecturally and splits the problem along the information
boundary:

- **Pattern (static fact) → compiler.** It identifies the pattern and
  configures it once.
- **Timing (dynamic fact) → hardware.** When to issue, and how far
  ahead (degree), depends on run-time latency, bandwidth, and queue
  occupancy, which the compiler cannot predict. Hardware owns it.

## Mechanism

1. **Pattern auxiliary registers.** A small file of stream
   descriptors (target: 8–16 streams). A configuration instruction
   writes one descriptor: pattern form and parameters, element
   granularity, and an intent bit (demand-read vs read-for-ownership,
   for store streams).
   - v1 pattern forms: **affine 1D** (base + i·stride) and **2D
     tiled** (row length, row stride, rows) — covering the dominant
     regular loop nests.
   - Descriptors are auxiliary architectural state in the same spirit
     as the hand conventions: configured by the compiler at
     loop-nest entry, amortised over the whole nest, never paid per
     access.
2. **Triggering loads carry a stream id.** A few bits on the load
   encoding name the stream this access belongs to ("none" is one
   value). When a triggering load is allocated, its stream's pattern
   engine generates prefetch addresses ahead of the load's address
   along the configured pattern.
3. **Hardware decides when and how far.** Per stream, hardware keeps
   a **prefetched-up-to watermark**. A trigger advances the stream's
   target; the engine fills toward (watermark + degree), where
   **degree is dynamically throttled** by MSHR availability, memory
   bandwidth headroom, and a per-stream **usefulness counter**
   (demand hits on prefetched lines vs unused prefetches). The
   compiler does not encode a prefetch distance anywhere.
4. **Prefetches are non-binding fills.** No LQ entry, no destination
   PRF, no interaction with the LSQ dependence contract
   (`lsq-hands.md`). A prefetch drops silently on a translation
   fault, stops at a page boundary without a known next-page
   translation, and never raises an exception.

## "No learning" — stated precisely

The claim is **no pattern learning**: no stride/pattern tables, no
training, no pattern misprediction, because the pattern is stated,
not inferred. The per-stream usefulness counter is *gain control* —
a few counters adapting degree — not pattern discovery. That
distinction is the area/power argument: the expensive part of a
modern prefetcher is the pattern machinery, and that is what this
deletes.

## State and context rules

- Stream descriptors are **hint state**: invalidated on context
  switch; the compiler reconfigures lazily at region entry. (Saving
  and restoring them like FP state is possible but not required for
  correctness, and v1 does not.)
- ASID/privilege follow the triggering load's context: the engine
  translates with the current address-space identity and permission
  checks of a speculative read. A stream may only be configured for
  ranges the program could legitimately read — the same discipline
  as inserting a software prefetch instruction today, and the
  compiler's obligation, since a configured stream is a deliberate
  access pattern (with the usual prefetch side-channel caveats).

## Compiler obligations

- Pattern identification: affine/2D analysis of loop nests (the same
  dependence/affine machinery — LoopAccessAnalysis / polly-style —
  that already proves these patterns for vectorisation).
- Descriptor allocation: assigning concurrently live streams to the
  finite descriptor file, configuring at region entry, choosing
  which loads trigger (normally the demand load at the pattern's
  current position).
- Restraint: configure only where the pattern is proven and the
  range is safe to touch speculatively; short-trip loops where the
  configuration cost cannot amortise are left unconfigured — the
  hardware degree control will also throttle a useless stream to
  zero, but it cannot refund the configuration instructions.

## Phase 2 (explicitly out of v1): indirect streams

The valuable hard case is indirection, `A[B[i]]` (graph, sparse,
gather code), where the pattern is the contents of an index array.
The extension is **chained streams**: a pattern register in
"indirect via stream k" mode, whose engine consumes values produced
by an affine index stream and generates gather addresses from them.
It reuses the same descriptor file and watermark machinery, but the
address generation is data-dependent and the engine must buffer
index values — a materially bigger engine. v1 does not claim to
cover irregular code; for it, this mechanism is simply absent (no
stream configured), not wrong.

## What it eliminates — and what it does not

Eliminates: pattern-learning tables and their training behaviour in
the data prefetcher, for every pattern the compiler can state.

Does not eliminate: a conventional learning prefetcher may still be
justified for irregular code if the product wants one — that is a
product decision, not part of this idea. This idea also does not
replace demand-miss handling, the TLB, or the cache hierarchy; it
only changes who states the pattern and who times the fills.

## Open parameters (to size first)

- Number of stream descriptors (and stream-id bits on the load —
  note the load encoding already carries dependence mode and
  distance; the stream id competes for those bits, and spending
  3–4 bits on it is the recommended resolution).
- Per-stream hardware state budget: watermark pointer + degree +
  usefulness counter.
- Pattern-form set beyond v1 affine/2D (e.g. affine with a
  run-length/segment list), if evaluation shows a dominant uncovered
  form.

## Risks

- **Encoding pressure on loads** (see above) — the main cost paid
  by every load for a benefit only some loads use.
- **Configuration overhead on short loops**, mitigated by compiler
  restraint and hardware degree throttling, never fully zero.
- **Descriptor-file pressure** in stream-rich nests (many concurrent
  arrays): spilling a stream means reconfiguring it, like a register
  spill — acceptable, but the compiler needs a cost model.

## Relation to prior art

The two poles are Mowry-style software prefetching (compiler knows
the pattern but pays an instruction and a compiler-guessed fixed
distance per access — the descriptor + hardware degree remove both
costs) and learning stream/stride prefetchers (hardware owns
everything and pays the pattern machinery). Production precedent for
software-written pattern descriptors with hardware-scheduled
transfers exists in NVIDIA's Tensor Memory Accelerator (TMA):
software writes a descriptor describing a tile pattern; hardware
executes the movement asynchronously. Prodigy (MICRO 2021) is the
academic near-relative for software-directed prefetch with
hardware-managed issue. This idea's distinct element is the trigger
living on an ordinary load inside DAGGER's positional LSQ, with
streams as auxiliary architectural state alongside the hands.
