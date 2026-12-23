# DAGGER Sail model

Executable Sail specification of the DAGGER ISA, following
`docs/design/isa-encoding.md`. The full defined encoding space
decodes and executes end-to-end — integer/control core, FP48/RR3
floating point, memory descriptor/phase/contract semantics, and
prefetch stream / descriptor-stack semantics — with zero execute
stubs: there is no not-implemented exception in the model, the
execute match is exhaustive with no wildcard, and every reserved
encoding (FENCE32 and SYS64 FENCE included: semantics deferred
to the memory model by O5, so both trap as illegal instructions
in v1 — ambiguity ruling 30) takes the illegal-instruction trap.
What remains unmodelled is enumerated under "Model limitations"
below, each item tied to its ruling. The model is the semantics
oracle for the future assembler/LLVM work.
Behaviours the encoding doc originally left ambiguous were ruled
2026-12-22 in `docs/design/ambiguity-rulings.md` (the review
surface: alternatives, choice, rationale per item) and pinned in
the encoding doc; this README records only the simulator platform
conventions and model limitations that remain.

## Build and run

Requires Sail 0.20.x with z3 on `PATH` (the Sail typechecker shells
out to z3), a C compiler, libgmp, zlib, and Berkeley SoftFloat 3
for FP arithmetic. SoftFloat is not vendored: clone it outside the
repo and build its C library with the RISCV specialization
(canonical NaN results, tininess after rounding, RISC-V conversion
saturation — ambiguity ruling 22):

```sh
git clone https://github.com/ucb-bar/berkeley-softfloat-3 \
    /Local/chenpeng/dagger-upstream/berkeley-softfloat-3
make -C /Local/chenpeng/dagger-upstream/berkeley-softfloat-3/build/Linux-x86_64-GCC \
    SPECIALIZE_TYPE=RISCV
```

The Makefile locates it via `SOFTFLOAT_DIR` (default
`/Local/chenpeng/dagger-upstream/berkeley-softfloat-3`);
`SOFTFLOAT_BUILD` overrides the platform build directory
(`Linux-x86_64-GCC` on whss5), and `SOFTFLOAT_LIB`/`SOFTFLOAT_INC`
can point at a prebuilt library directly. `make` fails with a
pointer here if the library is missing.

```sh
. ./env.sh        # point at a Sail install (SAIL_ENV_ROOT overrides)
make              # typecheck, generate C, build ./dagger-sim
make test         # build and run the hand-encoded tests
./dagger-sim -e tests/test.elf
DAGGER_TRACE=1 ./dagger-sim -e tests/test.elf   # per-instruction trace
DAGGER_TRACE_FILE=out.dgtr ./dagger-sim -e tests/test.elf
# binary timing-model trace (format: trace.h); or DAGGER_TRACE_FD=n
# for a pipe. Inspect/validate: make trace-dump && ./trace-dump --check out.dgtr
DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_pass.elf
# checked-simulator full-CAM contract verification (below)
make test-exp     # experimental 128-bit encoding tests
DAGGER_EXP=1 ./dagger-sim -e tests/x/x_core.elf
# experimental upper-boundary encoding; DAGGER_EXP_LIMITS=
# lanes=8,reach=64,... re-imposes restrictions (below)
```

The C emulator is linked manually against the Sail runtime
(`sail.c sail_config.c rts.c sail_failure.c elf.c cJSON.c -lgmp -lz`)
and `softfloat.a`; `sail --c-build` is not used (it omits
`-lgmp`). FP arithmetic is Berkeley SoftFloat through foreign
calls, the sail-riscv pattern: `fp.sail` declares the wrappers,
`softfloat.c` implements them (set rounding mode, clear flags,
call SoftFloat, return `(fflags, result)`), and `fp_foreign.h`
carries their prototypes into the generated C via Sail's
`--c-include`. The DAGGER rm encoding and fflags bit order are
RISC-V's, which SoftFloat's match numerically. ELF files are loaded
by the Sail runtime (`-e file`); the entry point comes from the ELF
header. Generated files (`dagger.c/h`, `dagger-sim`, `sail_smt_cache`,
test ELFs) are git-ignored.

## Layout

| File | Contents |
|---|---|
| `types.sail` | parameters (`nlanes`, default 4, encoding max 8), LSQ/stream entry types, model exceptions |
| `state.sail` | architectural state inventory and operand read semantics |
| `platform.sail` | memory interface, trap entry, ECALL simulator syscalls |
| `memory.sail` | descriptor allocation, phase binding, contract resolution, store commit, descriptor retire/fault delivery, destination writes, stream descriptors + descriptor stack (PFCONF/LDESC/PUSH/POP, trigger, spill/refill), checked-simulator full-CAM contract verification |
| `decode.sail` | parcel-length decode, AST, field extraction, illegal-encoding checks |
| `fp.sail` | FP48/RR3 semantics over Berkeley SoftFloat foreign calls |
| `execute.sail` | execute semantics for every defined encoding (exhaustive match, no stubs) |
| `experimental.sail` | experimental 128-bit encoding decode/validate/execute (DAGGER_EXP=1; docs/design/experimental-encoding.md) |
| `platform.c` | host hooks: putchar, exit, trace and checked-contract environment flags |
| `softfloat.c` / `fp_foreign.h` | SoftFloat wrappers and their C prototypes |
| `main.sail` | reset, fetch/decode/execute step loop |
| `tests/make_test.py` | hand encoder + ELF writer for the test programs |
| `tests/xasm.py` / `tests/make_x_test.py` | experimental-encoding assembler + directed tests (`make test-exp`) |

## State model

Sequential (single-thread) semantics: no speculation, no
checkpointing. Hands are modelled by monotonic write counters `W`
per (lane, hand 0-12); `RP = W mod depth` is derived (encoding doc
S9.2). A read at distance `d` returns slot `(W - d) mod depth`;
reading at `d >= W` is a compiler-contract breach (model failure,
not a trap), matching the doc's "no defined-on-entry value" rule.
Hand 0 rotating depth is 28 with specials at distances 28-31 (LR,
SP, fiber register, const 0). Memory hands 13/14/15 are global:
load results live in a 96-entry combined window (combined distance
`(hand-13)*32+distance`, counting result-allocating descriptors),
load descriptor entries in a 96-deep ring, store entries in the
64-deep STA ring, with a unified 160-entry descriptor queue giving
allocation (retire) order across loads and stores. Positions,
anchors and frontiers are monotonic counters; ring slots are
derived modulo depth. The stream-descriptor window (ids 1-7) is
a cached view of the 16-byte descriptor slots at `pfsp` in thread
memory: PFCONF/LDESC configuration and trigger updates (latched
granularity, watermark) dirty the cache, and the whole window
image is written back to stack memory at PUSH/POP/LDESC commit,
so window/watermark state is observable in the spill image.
WRCSR `pfsp` refills the window from stack memory with no
writeback. See "Streams and the descriptor stack" below.

## Memory semantics and resolution point

Descriptors (`LDOP16/LDOP.X/STOP16/STOP.X`) allocate LSQ entries in
program order and do not move the cursor. A result-allocating load
snapshots its anchor (STA frontier: the youngest older store
position, -1 if none) and allocates a result slot; a chained load
also snapshots `frontier[k]` and `frontier[0]` at the same point
(class-0 chained: `frontier[0]` only). A store descriptor carries
alias class + chain link and updates its per-class frontier at
allocation. Kind = 3 (prefetch-only, O15) allocates an LDA entry
only: no result slot, no anchor, no frontier snapshot, mode must be
none; its stream field triggers at allocation like a load's
(below). Reuse descriptors bind to the
preceding same-kind descriptor's address plus the signed offset
and await no address phase; a reuse store still awaits its STD
data phase. PAD 13 mints born-ready null load entries (null value
in a result slot, no phase, no snapshot, cannot fault); PAD 14
mints born-ready null STA/STD pairs (no class, no link, no
frontier update).

Phase writes (DUAL/HAND destination writes and TAP.S to hands
13/14/15) bind to the oldest unfilled entry awaiting that phase,
in allocation order — dispatch-tag binding in program order. A
phase write with no awaiting entry is a contract breach.

**Resolution point.** Load values are not resolved lazily at
result-slot read. A progress cascade runs after every descriptor
allocation, phase write and PAD, and as a drain before ECALL,
looping until quiescent:

1. retire descriptors in allocation order, delivering a recorded
   load/store fault as a trap (cause 1/2, `tfaddr` = faulting
   address, `tepc` = descriptor PC, `tcursor` = cursor snapshot at
   descriptor allocation) when the faulting descriptor reaches the
   retire head — the doc's fault-at-descriptor-retire point, never
   at a reader;
2. propagate reuse addresses from predecessor entries;
3. issue kind = 3 fills (no architectural effect, faults drop
   silently, retire-on-fill-issue);
4. resolve load values per contract mode, possibly ahead of older
   store commit: guaranteed checks exactly the named store
   (anchor - dep) and byte-merges covered bytes with memory on
   partial coverage (a named PAD null pair, or a named store
   covering no byte, takes all bytes from memory); chained runs
   the O14 merge-walk over k union 0 by decreasing STA position,
   per-byte newest covering store wins, null entries pass through
   stepping by 1, uncovered bytes from memory once both chains
   exhaust; unknown resolves only once the STA drain has reached
   its anchor, then reads memory; none reads memory (live-on-entry
   clobber: no older in-window store aliases);
5. commit stores to memory in STA order once address+data have
   arrived and older stores have committed, with one extra
   functional barrier: a store does not commit while an older
   result-allocating load is still unresolved, so that load's
   memory bytes are never polluted by a younger store. The barrier
   only delays the memory write until the older load has taken its
   value and is unobservable for contract-compliant programs.

A result-slot read of an unresolved load, and pending descriptors
at ECALL, are contract breaches in this sequential model: the
phase/contract inputs must be program-order before the consumer /
ECALL, where hardware would stall. Sizes B/H/W/D and kinds
sign-extend / zero-extend / FP bit pattern are implemented; store
data truncates to the access size, little-endian.

## Checked-simulator contract verification

`DAGGER_CHECK_CONTRACT=1` enables the checked-simulator mode
ruled by D11 (`docs/design/phase4-allocation.md` §5.2/§8):
simulation-only full-CAM verification of guaranteed and chained
loads, landed before guaranteed mode is default-on in the
compiler (stage 4c). It is off by default; unset, empty, or `0`
disables it, and with it off no verification state is written or
read and behaviour is unchanged. Semantics are pinned by
ambiguity ruling 73.

For every guaranteed/chained load, at contract resolution the
model records a check obligation: descriptor PC, mode, address,
size, anchor, dep/class and frontier snapshots, the raw bytes
the contract delivered, and the memory image at resolution. The
check then independently computes, per load byte, the true
producer — the newest non-null, non-faulting store at STA
position ≤ anchor covering that byte, or memory if there is
none — by scanning the full STA history newest-first (a
simulation-only history of every store descriptor and phase, so
producers already overwritten in the 64-deep STA ring are judged
by identity, not by the committed memory image alone). The true
raw bytes are the producers' bytes merged over the captured
memory image, the same base the contract resolution read. The
contract producer per byte is the named store (`anchor - dep`)
on the bytes it covers and memory elsewhere for guaranteed (a
named PAD null pair, or a position before the first store,
covers nothing), and the newest covering store the
`k ∪ 0` merge-walk reaches, or memory where both chains
exhaust, for chained. A chain walk reaching a wrong-class entry
is also a failure.

The check fails if any byte's true producer differs from its
contract producer **or** the delivered raw bytes differ from the
true raw bytes. A false sole-producer or walk-completeness claim
is therefore flagged even when the bytes coincide — the claim is
the compiler's proof obligation (D7: guaranteed on static proof
only), not the value. Stores shadowed on every byte they cover
by a newer producer violate neither claim. Unknown loads (drain
to anchor by construction) and none loads (live-on-entry claim
outside D11's scope) are not checked.

Completion is deferred, never blocking: the check runs at
resolution if every older store that could produce a byte
already has its phases — the usual case, so failure fires before
any consumer — and otherwise at the earliest progress cascade
where those phases have arrived, so an unrelated older store
whose phase is program-order after the consumer does not add a
false sequential-readiness breach (ruling 16) to a correct
program. A wrong value may be consumed internally before a
deferred check fires, but completion is no later than the ECALL
drain, so failure precedes any ECALL effect or successful exit.
A check still incompletable at a trap halt (phases the trap
squashed) does not mask the trap report.

Failure is loud and distinct: a report naming mode, descriptor
PC, address, size, anchor, dep or class/frontiers, expected
(full-CAM) vs actual (contract) raw bytes, first mismatch byte,
and true vs contract producer STA positions (-1 = memory),
then exit code **5** — distinct from contract breach (4) and
trap halt (128 + cause). Checked-mode capacities are flagged
as contract breaches with checked-specific messages: 65,536 STA
positions of store history and 1,024 simultaneously pending
checks.

Two existing mechanics tests are not contract-valid programs and
are expected to flag under checked mode (asserted in
`make test`): `mem_chained.elf`'s class-0-only load, whose
bytes 4–7 are produced by a class-1 store the walk never
visits, and `mem_cond.elf`'s final guaranteed load naming PAD
nulls over older producers. Both return correct bytes unchecked
only because the producers already committed to memory — exactly
the silent-corruption shape checked mode exists to catch.
Contract-valid existing programs (`mem_guaranteed`, `mem_reuse`,
`mem_prefetch`, `ambig_core`, and every non-contract test) pass
checked with unchanged exit codes.

## Streams and the descriptor stack

PFCONF configures a window descriptor (base/stride/count/form/
intent; stream 0 and form >= 2 are decode-illegal), resetting its
watermark and latched granularity. LDESC is PUSH n plus bulk
template load: n 64-bit literal templates follow the header
(PC skips the literal block), each base = src1 + signed offset32,
valid = 0 templates are sparse invalid slots, and template
validation (ruling 8) precedes the overflow trap. PUSH n / POP n
(SYS16/SYS32 sysops) shift the sliding window over the
memory-backed descriptor stack: `pfsp` is the byte address of
window descriptor 1, PUSH moves it down n*16 (entering ids 1-n
fresh invalid, caller low ids renumber +n and stay triggerable,
high ids spill to stack memory with watermarks), POP refills
from stack memory so spilled descriptors resume where they left
off. Spill/refill uses the doc's 16-byte descriptor image; in
this sequential model the commit-ordered writeback happens at
PUSH/POP/LDESC execution. Overflow (attempted pfsp below
`pflimit`, including unsigned underflow at the pfsp = pflimit = 0
reset state) traps cause 5 with `tfaddr` = attempted pfsp and
no state change. POP has no underflow trap or top bound: an
unbalanced POP is a contract violation whose window contents are
unspecified hint garbage; the model flags only POP in the reset
state and otherwise executes the mechanical refill (rulings
25-26, 29).

A load descriptor with stream id 1-7 (kind = 3 included) triggers
its stream at descriptor allocation, the dispatch binding point;
stream 0 is no trigger. The first trigger after configuration
latches the element granularity from the load size (B/H/W/D);
a mismatched later size, a trigger on an invalid or
reserved-form descriptor, and PFCONF/trigger/POP before the
stack is configured are contract breaches the checked model
flags (ruling 25). Watermark advance is the hardware degree
policy, implementation-defined architecturally (monotonic,
capped at the pattern total: 1D count + 1, 2D rows x row
length); this model uses degree 1, one element per trigger
(ruling 24). Intent/RFO is recorded descriptor state. Prefetch
fills are hint-only: there is no cache model and no
architectural memory effect, and functional memory is
all-cacheable (ruling 12), so the cacheable-pages-only fill rule
never drops a fill here and intent has no observable fill
effect. The observable stream state is the window and its spill
image contents, plus PFCONF/trigger behaviour after renumbering,
spill/refill, and WRCSR-`pfsp` refill.

## Implemented

- Decode: all 16/32/48/64-bit forms, field extraction and the doc's
  illegal-encoding rules (reserved opcodes, MBZ fields, destination-mode
  legality, PFCONF stream/form, SYS64 sysop/CSR rules, LDESC count, ...).
  Illegal encodings raise architectural trap cause 0.
- Execute: CHAIN (all functs), RR32/RI32 integer ALU (incl. SEL/SELI),
  RR48/RI48 integer ALU (incl. the M extension — MUL/MULH/MULHU/
  MULHSU/DIV/DIVU/REM/REMU with the S7.1 div-by-zero and overflow
  pins — and SEL.C/SELI chain selects), FP48 (FP-ARITH
  FADD/FSUB/FMUL/FDIV/FSQRT/FMIN/FMAX with static rm and rm = 7
  DYN via frm; FP-MISC FEQ/FLT/FLE, FCVT.W/WU.D, FCVT.D.W/WU,
  FCVT.S.D/FCVT.D.S, FMV.D, conversions always-dynamic; FP-CHAIN
  FMA.C/FSEL.C) and RR3 FMA (always-dynamic, single rounding) /
  SEL, all binary64 via Berkeley SoftFloat with sticky fflags
  accumulation, canonical NaN results and RISC-V conversion
  saturation (rulings 22-23), BR.CMP (all six conditions),
  CALL.X (link and far-jump forms), SETF, PAD (hands 0-12, PAD13
  null loads, PAD14 null store pairs),
  BR.S (BRS.Z/BRS.NZ), BR32 (BRZ/BRNZ), CALL32, JMP48, LI48, LI64,
  RDSPEC (RDTLS/RDLANE/RDPC/RDCURSOR), TAP.S (incl. phase writes),
  SYS16/SYS32/SYS64 ECALL/EBREAK/TRET, PUSH/POP window shifts,
  SETTLS/SETSP/SETLR, PFCONF, LDESC,
  RDCSR/WRCSR over the doc's CSR map (WRCSR pfsp refills the
  descriptor window). Full operand semantics:
  locality/hand/distance, remote hand-0 window, specials,
  load-result window reads, FIBER/DUAL/HAND/SPEC destination modes.
- Memory: LDOP16/LDOP.X/STOP16/STOP.X descriptor allocation
  (anchor/frontier snapshots, alias class + link, reuse+offset,
  kind = 3 prefetch-only), LDA/STA/STD phase binding by ordinal,
  all four contract modes (none/unknown/guaranteed/chained with
  the O14 dual merge-walk), store commit in STA order, load/store
  faults recorded on the descriptor and delivered at descriptor
  retire, ECALL drain. See "Memory semantics" above.
- Streams: PFCONF configuration, LDESC bulk load (sparse
  templates, base = src1 + offset32, literal skip), PUSH/POP
  sliding window with spill/refill through stack memory,
  trigger-on-allocation with granularity latching and degree-1
  watermark advance, intent recorded. See "Streams and the
  descriptor stack" above.
- Traps: precise entry per S7.11 (tcause/tfaddr/tepc/tcursor, cursor = 0,
  PC = tvec), TRET return, including instruction-fetch fault
  cause 6 for odd/unmapped PC (ambiguity ruling 7),
  descriptor-stack overflow cause 5 (tfaddr = attempted pfsp),
  and reserved-encoding illegal traps (cause 0) for the whole
  reserved space, FENCE32 / SYS64 FENCE (sysop 2) included
  (O5, ambiguity ruling 30: not nops, not drain points).
  With no handler installed (tvec = 0) the platform reports the
  trap and halts with exit code 128 + cause instead of
  transferring to PC 0 (platform convention, ruling 11). LDESC
  template validation (ruling 8) precedes the overflow trap.
- ECALL with no handler installed is a simulator syscall using the O17
  mailbox ABI (number at hand-0 distance 0, args at distances 1-6, return
  published to hand 0): `write` = 64 (fd, buf, len), `exit` = 93 (code).
  Unknown numbers publish -38 (ENOSYS). With a handler installed, ECALL
  traps with cause 3 as specified.

## Model limitations (explicit remainder; no stubs)

Every defined encoding executes; every reserved encoding traps
illegal. The items below are the complete remainder — sequential-
model limitations and implementation-defined policies, not
unimplemented instructions. Contract-breach flags (exit 4) mark
exactly the compiler-contract violations and the model-limitation
cases named here, never a defined encoding the model cannot run;
checked-contract failures (exit 5, checked mode only) mark false
guaranteed/chained claims against full-CAM semantics.

- **Speculation / checkpoint squash (ruling 16).** No speculation
  or checkpointing: trap entry does not roll back younger
  program-order state, so a handler that TRETs to re-execute a
  faulting descriptor does not see the precise pre-descriptor
  state S7.11 pins architecturally. Faults are still delivered
  at descriptor retire in allocation order.
- **Sequential readiness (ruling 16).** Phase/contract inputs
  must be program-order before a result consumer or ECALL; a
  result read before resolution and pending descriptors at ECALL
  flag a contract breach where hardware would stall/drain.
  Reopen with an OoO/checkpoint model layer or when compiler
  output needs phase-after-consumer shapes.
- **Capacities as breach (ruling 19).** Load-entry (96),
  store-entry (64), descriptor (160) and hand-ring capacities,
  and entries still referenced by unresolved
  guaranteed/chained/reuse descriptors, flag a contract breach
  on overflow where hardware allocation stalls (backpressure);
  overflow is never an architectural trap.
- **Chain-walk budget (ruling 17).** Unmodelled: the model runs
  the full O14 merge-walk. The budget is microarchitectural and
  its degradation must be value-transparent, so no observable
  behaviour is missing; sizing is deferred.
- **Stream degree policy (ruling 24).** Watermark advance is
  implementation-defined architecturally (monotonic, capped at
  the pattern total); the model uses degree 1, one element per
  trigger. Prefetch fill timing/usefulness and any cache model
  are absent: fills are hint-only with no architectural effect,
  functional memory is all-cacheable (ruling 12), so
  cacheable-only dropping and RFO intent have no observable
  fill effect here.
- **Fault predicate / platform memory map (ruling 12).** Only
  address 0 faults; every other address is cacheable RAM and
  unaligned accesses are allowed (architecturally required).
  The real fault predicate (page tables, permissions,
  cacheability attributes) is platform-defined and deferred;
  descriptor-stack spill/refill traffic never faults in the
  model (ruling 28).
- **POP underflow (ruling 26).** No underflow trap or top bound
  architecturally; the model flags only POP in the reset state
  (known-zero depth, ruling 25) and otherwise executes the
  mechanical refill, so an unbalanced POP's hint garbage is
  observable here exactly as unspecified state.
- **Checked-simulator capacities (ruling 73).** Checked mode
  only: store history is bounded at 65,536 STA positions and
  pending checks at 1,024, flagged loudly on overflow; a check
  incompletable at a trap halt does not mask the trap. Neither
  bound is architectural and neither applies unchecked.
- **FENCE / ordering (O5, ruling 30).** Not a limitation of the
  model but of v1: FENCE32 and SYS64 FENCE are reserved and
  trap illegal until the memory model (with O4 atomics) defines
  ordering/MMIO semantics. The single-thread total order needs
  no fence; nothing in the model pre-empts that design.

## Tests

`tests/make_test.py` hand-encodes the ELF programs (no assembler
yet). Memory tests check exact values in-program (a failed check
exits with a distinct nonzero code); `make test` checks exit codes
and exact output where a program prints.

- `test.elf`: SETF, RI32/RR32 ALU, CHAIN, CALL32 + JMP48 return, BRS.NZ
  skip, LI48 mailbox publication, ECALL write of `hello dagger`, ECALL
  exit 0.
- `illegal.elf`: a reserved 16-bit opcode; trap cause 0, exit 128.
- `mem_basic.elf`: store/load round-trip through memory, B/H/W/D
  sizes, sign/zero/FP extension kinds, data phase before address
  phase, ordinal phase binding for two stores/two loads (result
  distances 1 and 0), byte-store truncation, DUAL phase write,
  stored bytes visible to ECALL write (`mem-ok`).
- `mem_guaranteed.elf`: partial byte-merge with memory, dep-distance
  naming, named store covering no byte, guaranteed naming a PAD
  null pair, interleaved phases (forwarding wait), anchor snapshot
  excluding a younger store.
- `mem_chained.elf`: O14 S5/S7 shadowing shape (class-1 D store,
  newer class-0 W store over bytes 0-3, class-2 store not walked),
  class-2 chain, class-0-only 16-bit chained, two-link walk,
  chain exhaust to live-in memory, interleaved walk wait, frontier
  snapshot excluding a younger store.
- `mem_unknown_none.elf`: unknown drain with interleaved phases,
  none live-in value, none/unknown loads allocated before a younger
  store not seeing it, later unknown load seeing it through memory
  after drain.
- `mem_reuse.elf`: reuse+offset field stores and loads (positive
  and negative offsets, guaranteed on a reused address).
- `mem_cond.elf`: branch+PAD conditional store on both paths
  (guaranteed naming null vs real store at the same position),
  chained walk passing through a null entry, branch+PAD
  conditional load on both paths (null value vs real value at the
  same result distance), multi-entry PAD 13/14.
- `mem_prefetch.elf`: kind = 3 fault drop with no result slot
  (result distance unshifted), configured-stream trigger, LDA
  phase ordinal consumption, reuse kind = 3 with no phase/result,
  reuse load binding to a prefetch address, reuse kind = 3 fault
  drop.
- `stream_basic.elf`: PFCONF + demand/kind = 3 triggers (stream 0
  no trigger), granularity latch, watermark/intent observable in
  the spill image, PUSH renumbering with the caller stream still
  triggerable at its renumbered id, POP round-trip watermark
  survival, PFCONF watermark/granularity reset, 1D and 2D
  watermark caps, SYS32 PUSH form.
- `stream_stack.elf`: LDESC sparse templates, base = src1 +
  offset32, literal skip, nested PUSH/POP spill/refill with
  watermark survival, entering-slot invalidation, PUSH 8/POP 8
  context writeback protocol, WRCSR-pfsp refill, unbalanced POP
  mechanical refill of a forged image.
- `stream_trap.elf`: handler-observed PUSH and LDESC overflow
  (cause 5, tfaddr = attempted pfsp, pfsp/window unchanged,
  skip-and-TRET resume; LDESC traps whole, no template loaded).
- `stream_breach_gran.elf` / `stream_breach_invalid.elf` /
  `stream_breach_unconf.elf` / `stream_breach_pop.elf`: contract
  breaches (granularity mismatch, trigger on invalid descriptor,
  PFCONF before stack configuration, POP in the reset state),
  exit 4.
- `stream_overflow_reset.elf` / `stream_overflow_limit.elf`:
  descriptor-stack overflow cause 5 with no handler (reset state
  with wrapped tfaddr; PUSH below pflimit), exit 133.
- `mem_loop.elf`: 100 store/load iterations; descriptor/STA/result
  rings wrap and retire in order.
- `mem_fault_load.elf` / `mem_fault_store.elf`: fault trap cause
  1/2 at descriptor retire, `tepc` = descriptor PC, exit 129/130.
- `mem_fault_handler.elf`: installed handler observes `tcause` = 1
  and exits 42.
- `mem_breach.elf` / `mem_breach_ecall.elf` /
  `mem_breach_result.elf`: contract breaches (phase write with no
  awaiting descriptor, pending descriptor at ECALL, result read
  before resolution), exit 4.
- `rr48_ri48.elf`: RR48 base functs, shift amounts >= 64 (low 6
  bits, S7.1), SEL.C both chain states, RI48 all ops with imm16
  sign/zero-extension edges, SELI, RI48 stack-adjust (fiber
  unchanged), absolute placement + cursor re-base, cross-lane
  publish + remote read, HAND destination.
- `m_ext.elf`: MUL/MULH/MULHU/MULHSU sign combinations,
  DIV/REM/DIVU/REMU sign rules, divide/remainder by zero,
  INT_MIN / -1 overflow, INT_MIN / 1.
- `brcmp_callx.elf`: all six BR.CMP conditions taken and not
  taken (signed/unsigned -1 vs 1), backward-branch loop, delta
  cursor re-base taken and not taken, CALL.X link (LR = return
  address, cursor re-base across the call), link = 0 far jump
  (LR unchanged, negative byte offset), CALL.X src = LR with
  link = 1 reading the pre-instruction LR (ruling 21).
- `fp_arith.elf`: FP-ARITH exact basics, FSQRT, subnormals, all
  five rounding modes on exact ties (positive and negative) and
  above-tie, rm = 7 DYN via frm with static-rm override, overflow
  result per mode, division-by-zero signs, canonical NaN for
  invalid operations and NaN operands (payload not propagated),
  FMIN/FMAX values/signed zeros/NaN rules, absolute placement +
  cursor re-base, HAND destination.
- `fp_flags.elf`: fflags accumulation — exact ops set nothing, NX
  stickiness across ops, CSR clear, DZ then DZ|NX accumulation,
  OF|NX, UF|NX (both roundings of min-subnormal/2), NV from
  FSQRT(-1); FEQ quiet vs FLT/FLE signalling vs FMIN sNaN-only NV;
  comparison values incl. -0/+0; fcsr combined read/write.
- `fp_cvt.elf`: FCVT.W.D rounding per frm (tie-to-even, RTZ),
  RISC-V saturation at 2^63/-2^63/2^64/inf/NaN with NV, FCVT.WU.D
  negative edges (-1 NV, -0.5 NX under RNE / NV under RDN),
  FCVT.D.W/WU inexact and frm rounding, FCVT.S.D low-32/high-zero
  with tie, overflow OF|NX, NaN canonicalisation, underflow;
  FCVT.D.S high-bits-ignored, subnormal widening, sNaN/qNaN;
  FMV.D payload copy with no flags.
- `fp_chain.elf`: FMA.C value, single-rounding exactness against
  the FMUL+FADD double-rounding contrast, rm/DYN tie, accumulate
  through the fiber register; FSEL.C bit-pattern predicate (-0.0
  selects src1) and payload preservation; RR3 FMA arbitrary
  triple, exactness, frm-dynamic tie, inf*0 NV, NaN addend; RR3
  SEL predicate shapes; RR3 delta placement + cursor re-base.
- `illegal_fp_rm.elf` / `illegal_fp_misc.elf` /
  `illegal_fp_chain.elf` / `illegal_frm.elf`: reserved rm/fop and
  frm write of 5 trap cause 0, exit 128.
- `ambig_core.elf`: ambiguity-ruling checks — guaranteed naming
  before the first store, reset specials zero, remote dispatch
  binding, PAD rotating zero, SPEC stack-adjust fiber unchanged,
  reuse skipping PAD nulls, unaligned access.
- `fence_trap.elf`: handler-observed FENCE32 with a store
  descriptor pending across the trap (cause 0, tfaddr 0; phases
  bind after skip-and-TRET, stored value round-trips — FENCE is
  neither nop nor drain) and SYS64 FENCE likewise (ruling 30).
- `illegal_fiber_payload.elf` / `illegal_lane.elf` /
  `ldesc_illegal.elf`: illegal-instruction trap cause 0, exit 128
  (rulings 4, 3, 8). `fetch_odd.elf`: fetch fault cause 6,
  exit 134 (ruling 7).

- `check_pass.elf`: contract-correct guaranteed (partial
  sole-producer merge, dep distance past a non-covering store),
  chained (dual-walk shadowing, exhaust to memory), unknown and
  none loads, plus deferred guaranteed/chained checks whose
  unrelated older store phases arrive after the consumer; exit 0
  unchecked and checked.
- `check_bad_guaranteed.elf` / `check_bad_chained.elf`: wrong
  dep distance / wrong alias class missing the true producer.
  Unchecked the load silently returns the stale contract value
  and the in-program true-value check exits 77/78; checked mode
  flags it with exit 5 before the consumer.
- `check_bad_guaranteed_claim.elf` /
  `check_bad_chained_claim.elf`: false sole-producer /
  incomplete-walk claims whose bytes coincide with the true
  value; unchecked exit 0, checked exit 5 on producer identity.
- `check_bad_deferred.elf`: wrong guaranteed contract deferred
  past the consumer by an unrelated older store's late phase;
  unchecked exit 0 (stale value accepted), checked exit 5 when
  the phase arrives, before the exit ECALL.
- `check_bad_overwritten.elf`: false sole-producer claim whose
  true producer was overwritten in the 64-deep STA ring by 64
  intervening stores; unchecked exit 0 (committed value read
  from memory), checked exit 5 by history identity.
- `mem_chained.elf` / `mem_cond.elf` under checked mode: exit 5
  (false class-0 / null-producer claims in the mechanics tests;
  see "Checked-simulator contract verification").

The ELF `e_machine` is EM_DAGGER 0xDA66, a provisional private-use
value (ambiguity ruling 32); the Sail runtime loader ignores it. Memory tests
use a second PT_LOAD data segment at 0x20000 for initial patterns.

## Ambiguity rulings, platform conventions, model limitations

The 20 ambiguities found while modelling were ruled 2026-12-22,
with ruling 21 (read-before-write operand order) added during
the RR48/RI48/M/BR.CMP/CALL.X execute completion, rulings
22-23 (canonical NaN / RISC-V conversion saturation; FCVT.D.S
high bits and the FP select predicate) during the FP48/RR3
execute completion, and rulings 24-29 (trigger point and
degree-1 watermark policy; invalid/unconfigured stream use and
granularity mismatch as flagged contract violations; POP
underflow; boundary coherence; spill/refill faults and forged
images; overflow underflow and LDESC trap state) during the
streams + descriptor-stack execute completion, ruling 30
(FENCE traps illegal in v1) during the final leftovers sweep,
and ruling 73 (checked-simulator full-CAM contract
verification, D11) during Phase 4 stage 4c part 1;
see `docs/design/ambiguity-rulings.md` for alternatives, choice,
and rationale per item, and `isa-encoding.md` for the pins. The
model is aligned to every ruling (behaviour flips: FIBER payload
nonzero now illegal, odd/unmapped PC traps fetch-fault cause 6,
LDESC templates validated before execution, and
`mem_prefetch.elf` now configures the stream it triggers). No
ambiguity markers remain in the source.

**Platform conventions (not ISA, ruling 11).** ECALL with no
handler: simulator syscalls write = 64, exit = 93, unknown
publishes -38 (ENOSYS), using the S7.12 mailbox transport.
No-handler trap: report and halt with exit 128 + cause.
Contract breach exit 4 (there is no not-implemented exit),
checked-contract failure exit 5 under `DAGGER_CHECK_CONTRACT=1`
(ruling 73), step limit 10,000,000 (reported as a breach).
ELF `e_machine` = 0xDA66
(EM_DAGGER provisional private value, ruling 32; loader ignores it). Trace via
`DAGGER_TRACE=1`. Platform memory map (ruling 12): only address 0
faults, every other address is cacheable RAM, unaligned accesses
allowed (architecturally required); `time` is tied to `cycle`.

**Model limitations** are enumerated in full under "Model
limitations" above (squash/readiness ruling 16, capacities
ruling 19, walk budget ruling 17, degree policy ruling 24,
fault-predicate map ruling 12, POP ruling 26, FENCE O5/ruling
30). That list is the complete remainder: zero execute stubs
for defined encodings.
