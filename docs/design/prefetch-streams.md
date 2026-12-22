# Architecture Idea: Prefetch Streams — Compiler-Configured Patterns, Hardware-Controlled Timing

Status: **idea, recorded 2026-12-20; descriptor-stack
mechanism user-proposed, evaluated, and accepted
2026-12-21** (see "Descriptor stack" below; encoding in
isa-encoding.md §5.5, §7.10). The core stream mechanism
remains unevaluated.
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
instruction; stream ids are 1–7 and index the current
descriptor window (below).

Reconciliation (2026-12-21, O15 ruled (a′) —
isa-encoding.md §7.5, §11): the kind = 3 prefetch-only
descriptor is kept with its stream field live. Stream = 0
is a one-off software prefetch for irregular accesses the
stream mechanism does not cover; stream ≠ 0 is that one-off
plus a trigger of the named stream, with the same trigger
binding and granularity latching as a triggering load. It
allocates an LSQ/LDA entry but no result slot (excluded
from load-result distance counting), takes no anchor or
frontier snapshot, drops on fault, fills only from
cacheable pages, and retires on fill-issue.

Reconciliation (2026-12-22, ambiguity rulings 24–29 —
isa-encoding.md §7.7/§7.10): the trigger fires at descriptor
allocation, latching granularity there (the kind = 3 one-off
fill still issues when its address is known); watermark
advance is the implementation degree policy, monotonic and
capped at the pattern total, with the Sail model using degree
1 (one element per trigger). Triggering an invalid or
reserved-form descriptor, a granularity mismatch, and stream
use before pfsp/pflimit are configured are contract
violations a checked simulator flags, not traps. POP has no
underflow trap or top bound; an unbalanced POP refills
unspecified hint contents. The whole window image is coherent
at PUSH/POP/LDESC commit, WRCSR pfsp refills with no
writeback, spill/refill traffic has no fault cause, and
PUSH/LDESC overflow includes unsigned underflow at the reset
state with tfaddr the wrapped attempted pfsp.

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

1. **Pattern auxiliary registers.** A window of 7 stream
   descriptors (ids 1–7; id 0 = none) over a memory-backed
   descriptor stack (below). A configuration instruction
   (PFCONF, or LDESC for bulk setup) writes one descriptor:
   pattern form and parameters and an intent bit
   (demand-read vs read-for-ownership). Element granularity
   comes from the triggering load, per the reconciliation
   note above.
   - v1 pattern forms: **affine 1D** (base + i·stride) and **2D
     tiled** (row length, row stride, rows) — covering the dominant
     regular loop nests.
   - Descriptors are auxiliary architectural state in the same spirit
     as the hand conventions: configured by the compiler at
     loop-nest entry, amortised over the whole nest, never paid per
     access.
2. **Triggering loads carry a stream id.** A few bits on the load
   encoding name the stream this access belongs to ("none" is one
   value); a kind = 3 prefetch-only descriptor with stream ≠ 0
   triggers likewise, in addition to its own one-off fill
   (O15, above). When a triggering load is allocated, its stream's pattern
   engine generates prefetch addresses ahead of the load's address
   along the configured pattern.
3. **Hardware decides when and how far.** Per stream, hardware keeps
   a **prefetched-up-to watermark**. A trigger advances the stream's
   target; the engine fills toward (watermark + degree), where
   **degree is dynamically throttled** by MSHR availability, memory
   bandwidth headroom, and a per-stream **usefulness counter**
   (demand hits on prefetched lines vs unused prefetches). The
   compiler does not encode a prefetch distance anywhere.
4. **Prefetches are non-binding fills.** Stream-generated
   prefetches take no LQ entry, no destination PRF, and no
   interaction with the LSQ dependence contract
   (`lsq-hands.md`); a kind = 3 descriptor's one-off fill
   rides its own LSQ/LDA entry but likewise has no result
   slot and no contract interaction. A prefetch drops silently on a translation
   fault, stops at a page boundary without a known next-page
   translation, and never raises an exception. Fills come
   **only from cacheable pages** (TLB attribute check): a
   non-cacheable/MMIO address drops silently, RFO intent
   included — this is what makes a corrupted or forged
   descriptor harmless (useless prefetches only, never a
   device read). MMIO ordering itself remains deferred
   (isa-encoding.md O5, ruled).

## "No learning" — stated precisely

The claim is **no pattern learning**: no stride/pattern tables, no
training, no pattern misprediction, because the pattern is stated,
not inferred. The per-stream usefulness counter is *gain control* —
a few counters adapting degree — not pattern discovery. That
distinction is the area/power argument: the expensive part of a
modern prefetcher is the pattern machinery, and that is what this
deletes.

## Descriptor stack — streams that survive distance (accepted 2026-12-21)

User-proposed, evaluated, and accepted 2026-12-21. The flat
descriptor file has a lifetime problem: a stream configured
in an outer loop or caller does not survive large code
distance. Ids contend globally across regions, a callee that
reconfigures an id destroys the caller's stream and its
watermark, and context switch invalidates everything — so
in practice streams would be confined to leaf-ish regions,
exactly where long patterns are rarest.

The fix is a **memory-backed descriptor stack** with a
sliding window, in the register-window pattern (encoding:
isa-encoding.md §7.10):

- Descriptors live in stack memory (16 bytes each, full
  state including the watermark). The 3-bit stream id
  indexes the top visible window: ids 1–7 at
  pfsp + (id−1)×16, where `pfsp` and the stack bound
  `pflimit` are user-mode CSRs (0x7C0/0x7C1) set by the
  runtime at thread start, TLS-like.
- **PUSH n / POP n** (16-bit SYS forms, n = 1–8) shift the
  window. The entering region owns the push, and n is set
  by the entering region's own descriptor need, not by the
  caller's live set: a contiguous shift spills caller high
  ids to stack memory with watermarks intact and they
  resume on POP, so survival is never at stake — only
  visibility during the inner region and spill traffic
  are. Overlap is deterministic: caller streams at ids
  1–(7−n) stay visible and triggerable, renumbered by +n,
  so id placement by lifetime class matters only for a
  caller stream that must remain triggerable during callee
  execution (allocate it at a low id). A stream that
  survives a call resumes prefetching where it left off
  instead of restarting from base. Push beyond pflimit
  traps to the runtime to grow the stack. Speculation:
  pfsp is branch-checkpointed, spill writeback to stack
  memory is commit-ordered (a flushed PUSH writes
  nothing), and stream ids bind to absolute stack slots
  at dispatch (triggering loads and PFCONF alike), so
  flush + re-dispatch cannot rebind an id.
- **LDESC n** is bulk setup: one 64-bit header plus n
  64-bit literal templates in the instruction stream. It
  pushes n and loads the templates into window ids 1–n,
  each base = one runtime source operand + a per-template
  signed offset — multi-field streaming over one allocation
  in one dispatch slot instead of n PFCONFs. The matching
  POP n at region exit restores the caller.
- Context switch: the top window is dirty cached state,
  so saving pfsp/pflimit alone loses it. Survival requires
  a window writeback first — no dedicated op exists, so
  the runtime PUSHes 8 before the switch (spilling the
  whole window, watermarks included; 128 bytes of headroom
  below the live pfsp), saves the shifted pfsp + pflimit,
  and on restore writes them back (WRCSR pfsp refills the
  window) and POPs 8. Skipping the writeback loses the top
  window only (below-window descriptors survive in stack
  memory) — hint loss, never incorrectness. Streams are
  persistent hints now, not volatile ones — still never
  correctness state: stale, corrupted, or forged descriptor
  contents can only cause useless prefetches, since fills
  are non-binding, drop on fault, and fill only from
  cacheable pages (never MMIO/device reads). The stack
  region is runtime-owned; program accesses aliasing it
  are a contract violation, and spill/refill sits outside
  the LSQ contract sequence. pfsp must likewise be
  saved/restored alongside SP across setjmp/longjmp,
  exception unwinding, and coroutine switches (the general
  trap/context protocols are isa-encoding.md O16/O17, still
  open).

This supersedes invalidate-on-context-switch and
caller-saved-by-re-emission: the compiler no longer
re-emits PFCONF after calls to recover a stream, and
descriptor allocation is a local, per-region decision.

## State and context rules

- Stream descriptors are **hint state** on a memory-backed
  stack (above): they survive calls, and context switches
  under the writeback protocol above (runtime PUSH 8 +
  pfsp/pflimit), but correctness never depends on them —
  losing or corrupting descriptor state costs prefetch
  coverage only.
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
- Descriptor allocation: local to a region — the entering
  region PUSHes n at entry, n set by its own descriptor
  need (LDESC for bulk setup over one base), ids assigned
  from 1, POP n at exit; choosing which loads trigger
  (normally the demand load at the pattern's current
  position). Caller high ids spill and resume on POP
  regardless of n; only a caller stream that must remain
  triggerable during the region needs low-id placement.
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

- Window size is pinned at 7 usable descriptors (3-bit
  stream id, 0 = none) with unbounded nesting depth via the
  descriptor stack; whether 7 visible streams suffice in
  stream-rich nests is the remaining sizing question.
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
- **Window pressure** in stream-rich nests (many concurrent
  arrays): streams beyond the 7-descriptor window spill to
  stack memory via PUSH and resume with watermarks, like a
  register spill with state — but the compiler still needs
  a cost model for push/pop traffic (16 bytes per spilled
  descriptor each way).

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
