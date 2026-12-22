# DAGGER Sail model (skeleton)

Executable Sail specification of the DAGGER ISA, following
`docs/design/isa-encoding.md`. This is a skeleton: the full encoding space
decodes, a core integer/control subset executes end-to-end, and everything
else is an explicit not-implemented stub (distinct from an illegal-encoding
trap). The model is the semantics oracle for the future assembler/LLVM work;
where the encoding doc does not pin a behaviour, the choice made here is
listed under "Ambiguities" below and marked `AMBIGUITY` in the source.

## Build and run

Requires Sail 0.20.x with z3 on `PATH` (the Sail typechecker shells out to
z3), a C compiler, libgmp and zlib.

```sh
. ./env.sh        # point at a Sail install (SAIL_ENV_ROOT overrides)
make              # typecheck, generate C, build ./dagger-sim
make test         # build and run the hand-encoded tests
./dagger-sim -e tests/test.elf
DAGGER_TRACE=1 ./dagger-sim -e tests/test.elf   # per-instruction trace
```

The C emulator is linked manually against the Sail runtime
(`sail.c sail_config.c rts.c sail_failure.c elf.c cJSON.c -lgmp -lz`);
`sail --c-build` is not used (it omits `-lgmp`). ELF files are loaded by the
Sail runtime (`-e file`); the entry point comes from the ELF header.
Generated files (`dagger.c/h`, `dagger-sim`, `sail_smt_cache/`, test ELFs)
are git-ignored.

## Layout

| File | Contents |
|---|---|
| `types.sail` | parameters (`nlanes`, default 4, encoding max 8), LSQ/stream entry types, model exceptions |
| `state.sail` | architectural state inventory and operand read/write semantics |
| `decode.sail` | parcel-length decode, AST, field extraction, illegal-encoding checks |
| `execute.sail` | execute semantics; stubs raise `Error_not_implemented` |
| `platform.sail` | memory interface, trap entry, ECALL simulator syscalls |
| `platform.c` | host hooks: putchar, exit, trace flag |
| `main.sail` | reset, fetch/decode/execute step loop |
| `tests/make_test.py` | hand encoder + ELF writer for the test programs |

## State model

Sequential (single-thread) semantics: no speculation, no checkpointing.
Hands are modelled by monotonic write counters `W` per (lane, hand 0-12);
`RP = W mod depth` is derived (encoding doc S9.2). A read at distance `d`
returns slot `(W - d) mod depth`; reading at `d >= W` is a compiler-contract
breach (model failure, not a trap), matching the doc's "no
defined-on-entry value" rule. Hand 0 rotating depth is 28 with specials at
distances 28-31 (LR, SP, fiber register, const 0). Memory hands 13/14/15
are global: load results live in a 96-entry combined window, and the
LDA/STA/STD queues, per-class frontiers and stream-descriptor window are
inventoried in `state.sail` ahead of descriptor execution.

## Implemented

- Decode: all 16/32/48/64-bit forms, field extraction and the doc's
  illegal-encoding rules (reserved opcodes, MBZ fields, destination-mode
  legality, PFCONF stream/form, SYS64 sysop/CSR rules, LDESC count, ...).
  Illegal encodings raise architectural trap cause 0.
- Execute: CHAIN (all functs), RR32/RI32 integer ALU (incl. SEL/SELI),
  SETF, PAD (hands 0-12, PAD13 null loads, PAD14 null store pairs),
  BR.S (BRS.Z/BRS.NZ), BR32 (BRZ/BRNZ), CALL32, JMP48, LI48, LI64,
  RDSPEC (RDTLS/RDLANE/RDPC/RDCURSOR), TAP.S, SYS16/SYS32/SYS64
  ECALL/EBREAK/TRET, SETTLS/SETSP/SETLR, RDCSR/WRCSR over the doc's CSR
  map. Full operand semantics: locality/hand/distance, remote hand-0
  window, specials, load-result window reads, FIBER/DUAL/HAND/SPEC
  destination modes.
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

- Memory descriptors LDOP16/LDOP.X/STOP16/STOP.X and phase writes
  (destination payload 13/14/15); the LSQ contract machinery (anchors,
  alias-class chain walk, reuse) is state-inventoried only.
- RR48/RI48 (incl. M extension), FP48 (FP-ARITH/FP-MISC/FP-CHAIN), RR3
  (FMA/SEL), BR.CMP, CALL.X, PFCONF, LDESC, PUSH/POP, FENCE32.
- Descriptor-stack window refill on pfsp writes; stream watermark engine.

## Tests

`tests/make_test.py` hand-encodes two ELF programs (no assembler yet):

- `test.elf`: SETF, RI32/RR32 ALU, CHAIN, CALL32 + JMP48 return, BRS.NZ
  skip, LI48 mailbox publication, ECALL write of `hello dagger`, ECALL
  exit 0. `make test` checks exact output and exit code.
- `illegal.elf`: a reserved 16-bit opcode; checks trap cause 0 is reported
  and the exit code is 128.

The ELF `e_machine` is the RISC-V placeholder 0xF3 (no DAGGER machine
number exists); the Sail runtime loader ignores it.

## Ambiguities found while modelling

These feed the encoding audit's second tier. Each is marked `AMBIGUITY` at
the relevant source site.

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
9. **PAD13 phase counting.** PAD13 is assumed to consume no LDA phase
   ordinal (no phase is awaited); the interaction with phase counting
   should be explicit.
10. **SPEC stack-adjust.** The fiber register is assumed unchanged by a
    SPEC-mode stack-adjust write.
11. **Platform conventions (not ISA).** ECALL simulator syscalls
    (write 64 / exit 93, -38 for unknown) and the no-handler trap
    report/halt (exit 128 + cause) are simulator choices.
