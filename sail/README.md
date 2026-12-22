# DAGGER Sail model

Executable Sail specification of the DAGGER ISA, following
`docs/design/isa-encoding.md`. The full encoding space decodes, the
integer/control core and the memory descriptor/phase/contract
semantics execute end-to-end, and everything else is an explicit
not-implemented stub (distinct from an illegal-encoding trap). The
model is the semantics oracle for the future assembler/LLVM work;
where the encoding doc does not pin a behaviour, the choice made
here is listed under "Ambiguities" below and marked `AMBIGUITY` in
the source.

## Build and run

Requires Sail 0.20.x with z3 on `PATH` (the Sail typechecker shells
out to z3), a C compiler, libgmp and zlib.

```sh
. ./env.sh        # point at a Sail install (SAIL_ENV_ROOT overrides)
make              # typecheck, generate C, build ./dagger-sim
make test         # build and run the hand-encoded tests
./dagger-sim -e tests/test.elf
DAGGER_TRACE=1 ./dagger-sim -e tests/test.elf   # per-instruction trace
```

The C emulator is linked manually against the Sail runtime
(`sail.c sail_config.c rts.c sail_failure.c elf.c cJSON.c -lgmp -lz`);
`sail --c-build` is not used (it omits `-lgmp`). ELF files are loaded
by the Sail runtime (`-e file`); the entry point comes from the ELF
header. Generated files (`dagger.c/h`, `dagger-sim`, `sail_smt_cache`,
test ELFs) are git-ignored.

## Layout

| File | Contents |
|---|---|
| `types.sail` | parameters (`nlanes`, default 4, encoding max 8), LSQ/stream entry types, model exceptions |
| `state.sail` | architectural state inventory and operand read semantics |
| `platform.sail` | memory interface, trap entry, ECALL simulator syscalls |
| `memory.sail` | descriptor allocation, phase binding, contract resolution, store commit, descriptor retire/fault delivery, destination writes |
| `decode.sail` | parcel-length decode, AST, field extraction, illegal-encoding checks |
| `execute.sail` | execute semantics; stubs raise `Error_not_implemented` |
| `platform.c` | host hooks: putchar, exit, trace flag |
| `main.sail` | reset, fetch/decode/execute step loop |
| `tests/make_test.py` | hand encoder + ELF writer for the test programs |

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
derived modulo depth.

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
none; the stream field is recorded. Reuse descriptors bind to the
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

## Implemented

- Decode: all 16/32/48/64-bit forms, field extraction and the doc's
  illegal-encoding rules (reserved opcodes, MBZ fields, destination-mode
  legality, PFCONF stream/form, SYS64 sysop/CSR rules, LDESC count, ...).
  Illegal encodings raise architectural trap cause 0.
- Execute: CHAIN (all functs), RR32/RI32 integer ALU (incl. SEL/SELI),
  SETF, PAD (hands 0-12, PAD13 null loads, PAD14 null store pairs),
  BR.S (BRS.Z/BRS.NZ), BR32 (BRZ/BRNZ), CALL32, JMP48, LI48, LI64,
  RDSPEC (RDTLS/RDLANE/RDPC/RDCURSOR), TAP.S (incl. phase writes),
  SYS16/SYS32/SYS64 ECALL/EBREAK/TRET, SETTLS/SETSP/SETLR,
  RDCSR/WRCSR over the doc's CSR map. Full operand semantics:
  locality/hand/distance, remote hand-0 window, specials,
  load-result window reads, FIBER/DUAL/HAND/SPEC destination modes.
- Memory: LDOP16/LDOP.X/STOP16/STOP.X descriptor allocation
  (anchor/frontier snapshots, alias class + link, reuse+offset,
  kind = 3 prefetch-only), LDA/STA/STD phase binding by ordinal,
  all four contract modes (none/unknown/guaranteed/chained with
  the O14 dual merge-walk), store commit in STA order, load/store
  faults recorded on the descriptor and delivered at descriptor
  retire, ECALL drain. See "Memory semantics" above.
- Traps: precise entry per S7.11 (tcause/tfaddr/tepc/tcursor, cursor = 0,
  PC = tvec), TRET return. With no handler installed (tvec = 0) the
  platform reports the trap and halts with exit code 128 + cause instead of
  transferring to PC 0 (platform convention, see Ambiguities).
- ECALL with no handler installed is a simulator syscall using the O17
  mailbox ABI (number at hand-0 distance 0, args at distances 1-6, return
  published to hand 0): `write` = 64 (fd, buf, len), `exit` = 93 (code).
  Unknown numbers publish -38 (ENOSYS). With a handler installed, ECALL
  traps with cause 3 as specified.

## Stubbed (decode + illegal checks done, execute raises not-implemented)

- RR48/RI48 (incl. M extension), FP48 (FP-ARITH/FP-MISC/FP-CHAIN), RR3
  (FMA/SEL), BR.CMP, CALL.X, PFCONF, LDESC, PUSH/POP, FENCE32.
- Stream-descriptor window refill on pfsp writes; stream watermark
  engine and PFCONF configuration. Descriptor stream fields are
  recorded and kind = 3 fills issue, but stream state is hint state
  with no architectural effect in the functional model, and element
  granularity latching is not modelled.
- Speculation/checkpoint-or-commit squash (S7.11): the sequential
  model delivers faults at descriptor retire in allocation order
  but does not roll back younger program-order state, so a handler
  that TRETs to re-execute a faulting descriptor does not see the
  precise pre-descriptor state.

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
  (result distance unshifted), stream field, LDA phase ordinal
  consumption, reuse kind = 3 with no phase/result, reuse load
  binding to a prefetch address, reuse kind = 3 fault drop.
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

The ELF `e_machine` is the RISC-V placeholder 0xF3 (no DAGGER machine
number exists); the Sail runtime loader ignores it. Memory tests
use a second PT_LOAD data segment at 0x20000 for initial patterns.

## Ambiguities found while modelling

These feed the encoding audit's second tier. Each is marked
`AMBIGUITY` at the relevant source site.

1. **Remote-read anchor.** The design record says a cross-lane fork
   captures the producer lane's hand-0 write counter into the new fiber
   head, and remote operands count from that snapshot; neither
   `isa-encoding.md` nor `isa-outline.md` pins the fork event or the
   snapshot rule. The model inventories per-fiber anchor state but reads
   the producer's current counter.
2. **Null values.** The value read from a PAD13 null load result, and from
   PAD-advanced rotating hand slots, is not pinned. The model uses zero.
3. **Lane count.** Behaviour of lane fields >= the implemented lane count
   is not pinned. The model traps illegal; state is sized for 8 lanes.
4. **FIBER destination payload.** Whether a nonzero spare payload in FIBER
   mode is illegal is not stated in one place. The model ignores it.
5. **Fiber-less source context.** Which lane/fiber a fiber-less form's
   source operand reads in (BR32 predicate, JMP48 target, SYS64
   SETTLS/SETSP/SETLR source) is not explicitly pinned for every form. The
   model uses the cursor lane/fiber.
6. **Reset values.** SP/LR/TLS reset values are not pinned; the model
   zeroes them (frm = RNE, fflags = 0, pfsp/pflimit = 0, tvec = 0,
   cursor = 0 are pinned and followed).
7. **Fetch faults.** Instruction-fetch fault/alignment trap cause and
   tfaddr are not pinned. The model fetches from runtime memory and does
   not specially trap odd PCs.
8. **LDESC template validation.** Template form/valid legality cannot be
   checked from the 64-bit header alone; with execute stubbed, templates
   are not validated yet.
9. **PAD13 phase counting.** Resolved by S7.6: a PAD13 null entry awaits
   no address phase, so it consumes no LDA phase ordinal. The model
   follows that; kept here for numbering stability.
10. **SPEC stack-adjust.** The fiber register is assumed unchanged by a
    SPEC-mode stack-adjust write.
11. **Platform conventions (not ISA).** ECALL simulator syscalls
    (write 64 / exit 93, -38 for unknown) and the no-handler trap
    report/halt (exit 128 + cause) are simulator choices.
12. **Fault predicate / memory map.** The doc pins load/store fault
    causes but no memory map, alignment rule or cacheability map.
    The platform faults only address 0, allows unaligned accesses,
    and treats every address as cacheable (so kind = 3 fills are
    never dropped for non-cacheability here).
13. **Guaranteed naming before the first store.** A guaranteed load
    whose anchor - dep is negative names no store; the model treats
    it as a non-producer (all bytes from memory), like naming a PAD
    null pair.
14. **Reuse predecessor across PAD.** Whether a PAD-minted null entry
    becomes the reuse predecessor is not pinned. The model binds
    reuse to the last real descriptor of the same kind; PAD entries
    do not replace it. Reuse with no preceding descriptor is a
    contract breach.
15. **Fault delivery completeness.** A load fault is delivered at
    retire once its address is known; a store fault once both
    phases have arrived. Whether a store fault must wait for the
    data phase is not pinned.
16. **Sequential readiness.** Phase/contract inputs must be
    program-order before a result consumer or ECALL; otherwise the
    model flags a contract breach where hardware would stall the
    consumer fiber / retire. Younger state is not squashed on trap
    entry (see Stubbed).
17. **Chain walk budget.** The walk budget and degradation point are
    not pinned; the model walks the full chain (value-equivalent to
    drain degradation under the alias-class contract). A chain entry
    overwritten in the STA ring after committing is treated as
    exhausted, its bytes coming from memory.
18. **FP load upper bits.** Sub-64-bit kind = 2 loads zero-fill the
    upper result bits; the doc pins only "no extension".
19. **Window overflow.** Allocating beyond 96 live load entries, 64
    live store entries or 160 live descriptors, or overwriting an
    entry still referenced by an unresolved guaranteed/chained/reuse
    descriptor, is flagged as a contract breach where hardware
    would stall allocation (wrap-pinning backpressure, S7.11).
20. **Chain class mismatch.** A chain walk reaching a real store of
    a different alias class than the chain being walked is flagged
    as a contract breach; the doc's equalisation story only
    produces null entries at such positions.
