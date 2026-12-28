# Experimental Encoding — 128-bit Upper-Boundary Format

Status: experimental design + Sail/compiler support +
endpoint measurement (section 12) and attribution
sweep (section 13), December 2026.
Companion to `isa-encoding.md` (the current ISA, spec of
record) and `timing-model.md` (measurement). This note pins a
wide fixed 128-bit encoding whose only job is to find the
upper boundary of the DAGGER design space: compile the same
programs with the current ISA's restrictions removed, measure
how much performance the restrictions were costing, then
re-impose restrictions one at a time as limit parameters
below the field maxima and measure what each one costs.

## 1. Purpose and rulings

- **Upper boundary, not a product.** The 128-bit format is
  never proposed as an encoding to ship. Code density is
  deliberately unmeasured at the endpoint (16 bytes per
  instruction); density enters only later, when a restriction
  that turns out to be free is re-imposed and the question
  becomes what encoding width buys it back (§8).
- **Full-stack.** Every restriction the current encoding
  imposes — operand locality, reach, hand/fiber/lane counts,
  destination rules, descriptor field widths, window depths —
  is lifted in one format, so the endpoint is the whole
  design with no encoding-imposed constraint left. Anything
  still constrained at the endpoint is either a semantic
  invariant of the architecture (descriptor/phase structure,
  alias-class contract modes, fiber chain) or a ruled
  exclusion (§5.3).
- **Restrictions are limit parameters.** Each lifted
  restriction is a named knob with three values: the current
  ISA's value, the endpoint value (the Sail state maximum),
  and the field maximum (what the 128-bit layout can spell).
  A sweep point is a knob assignment; the compiler must
  respect it and the Sail model traps on violation, so a
  sweep point cannot silently drift (§6).
- **Unrestricted endpoint first.** The first measurement is
  the endpoint (all knobs at maximum, except remote-write,
  §5.3). Re-imposition is ablation from the endpoint, not
  relaxation from the current ISA, so each restriction is
  priced against the unconstrained design (§7).
- **Semantics = current ISA.** Execution semantics are
  exactly `isa-encoding.md` §7 with the restrictions in §5
  lifted and nothing else changed. The Sail implementation
  reuses the existing execute/memory machinery; an
  experimental instruction is the current instruction with
  wider fields and lifted checks. Where the current ISA has
  no form at all (ternary integer ops, spec destinations),
  the addition is stated explicitly in §5.2.

## 2. Format layout

Fixed 128-bit little-endian instructions, 2-byte aligned PC,
sequential fetch advances 16 bytes (LDESC: 16 + 8n, §4).
One frame for every operation; fields an operation does not
use are MBZ and trap if set, so compiler bugs fail loudly
instead of being silently ignored.

| Bits | Field | Notes |
|---|---|---|
| [7:0] | op | §3 opcode map |
| [9:8] | pmode | placement mode: 0 fiber-less (cursor context, no re-base), 1 absolute lane/fiber, 2 delta fiber; 3 reserved |
| [13:10] | lane | pmode 1 placement lane; PAD target lane |
| [20:14] | fiber | pmode 1 fiber; pmode 2 delta (forward, wraps at `fibers`) |
| [23:21] | dst_mode | §2.2 |
| [29:24] | dst_hand | dual/hand hand, spec id, or PAD hand |
| [33:30] | dst_lane | destination lane, valid iff bit 34 |
| [34] | dst_lane_valid | remote-write form (§5.3) |
| [42:35] | funct | per-op group, §3 |
| [62:43] | src1 | 20-bit source operand, §2.1 |
| [82:63] | src2 | |
| [102:83] | src3 | descriptor block overlay for LDOP/STOP, §4 |
| [127:103] | tail | overlay fields, §4 |

Placement is uniform: pmode 1/2 instructions re-base the
fiber-select cursor to their placement fiber exactly as
current absolute/delta forms do; pmode 0 instructions read
sources in the cursor's lane/fiber and do not move it
(descriptors, PAD, PUSH/POP, TRET are pmode 0 only; SETF is
pmode 1 only). The architectural cursor packing in
experimental mode is `lane * 256 + fiber` (RDCURSOR,
tcursor); the current packing is unchanged in current mode.

### 2.1 Source operand (20 bits)

| Bits | Field |
|---|---|
| [1:0] | kind |
| [5:2] | lane |
| [11:6] | hand |
| [19:12] | dist |

- kind 0, **ring**: `lane`/`hand`/`dist` name a rotating
  hand slot in any lane. Local and remote are the same form;
  locality is just whether `lane` equals the placement lane.
  Hands 13–15 are illegal here (they are phase hands, not
  rings; load results are kind 1). Distance counts back from
  that hand's write counter as of the consuming instruction's
  program point — the current remote-binding rule
  (ambiguity ruling 1) generalised to every ring source.
- kind 1, **result**: `dist` is the combined load-result
  distance (0 = most recent result-allocating descriptor);
  lane/hand MBZ. This replaces the current hands-13/14/15
  distance encoding with a direct distance.
- kind 2, **special**: `dist` is the special id — 0 LR,
  1 SP, 2 placement fiber register, 3 const 0, 4 TLS,
  5 lane id, 6 PC, 7 cursor. Lane/hand MBZ. (Ids match the
  trace format's special ids.)
- kind 3, **fiber register**: `lane` + `dist` (= fiber)
  name any fiber's chain register; hand MBZ. Reading the
  placement fiber this way is the explicit chain source;
  the implicit chain read of RR/RI/FP forms (SEL.C predicate
  etc.) is unchanged.

### 2.2 Destination field

| dst_mode | Name | Semantics |
|---|---|---|
| 0 | none | dst_hand/dst_lane MBZ |
| 1 | fiber | placement fiber register only |
| 2 | dual | fiber register and next slot of hand `dst_hand` |
| 3 | hand | next slot of hand `dst_hand` only |
| 4 | spec | special `dst_hand` only (LR/SP/fiber/TLS) |
| 5 | fiber+spec | fiber register and special |
| 6–7 | — | reserved, illegal |

Dual/hand writes to hands 13/14/15 are the memory phase
writes, as in the current ISA. `dst_lane_valid` names a
destination lane other than the placement lane — the
remote-write form, gated by its own knob (§5.3). Source
reads all complete before the destination write (ruling 21),
unchanged.

## 3. Opcode map

| op | Group | funct | Sources | Tail/overlay |
|---|---|---|---|---|
| 0x00 | RR integer | RR48 funct table 0x00–0x12, plus 0x13 SEL3, 0x14 MADD | src1, src2 (+src3 for SEL3/MADD) | MBZ |
| 0x01 | RI integer | 0 ADDI, 1 ANDI, 2 ORI, 3 XORI, 4 SLLI, 5 SRLI, 6 SRAI, 7 SLTI, 8 SLTIU, 9 SELI | src1 | imm32 [127:96] |
| 0x02 | FP-ARITH | {fop, rm} as FP48 | src1, src2 (MBZ for FSQRT) | MBZ |
| 0x03 | FP-MISC | fop as FP48 | src1, src2 (MBZ for FMV.D) | MBZ |
| 0x04 | FP-CHAIN | {fop, rm} as FP48 | src1, src2 | MBZ |
| 0x05 | RR3 | 0 FMA, 1 SEL | src1, src2, src3 | MBZ |
| 0x06 | LI | MBZ | — | imm64 [127:64] |
| 0x07 | BRCMP | 0 BEQ … 5 BGEU | src1, src2 | offset32 [127:96], bytes |
| 0x08 | BR | 0 BRZ, 1 BRNZ | src1 | offset32, bytes |
| 0x09 | BRS | 0 chain Z, 1 chain NZ | — | offset32, bytes |
| 0x0A | CALL | link | — | offset32, bytes; LR = PC + 16 |
| 0x0B | JMP | link | src1 | offset32 bytes added to src1; LR = PC + 16 if link |
| 0x0C | LDOP | MBZ | — | descriptor block, §4 |
| 0x0D | STOP | MBZ | — | descriptor block, §4 |
| 0x0E | PAD | MBZ | — | count8 [110:103]; lane field = target lane, dst_hand = hand |
| 0x0F | SETF | MBZ | — | pmode 1 only |
| 0x10 | TAP | MBZ | src1 | MBZ; destination required |
| 0x11 | RDSPEC | spec id 4–7 | — | MBZ |
| 0x12 | CHAIN | chain funct 0–7 | — | imm32 [127:96] |
| 0x13 | PFCONF | MBZ | src1 = base | §4 |
| 0x14 | LDESC | MBZ | src1 = group base | n−1 [107:103], templates follow |
| 0x15 | SYS | sysop, below | per sysop | csr12 [114:103] / n [110:103] |
| rest | — | reserved, illegal | | |

SYS funct: 0 ECALL, 1 EBREAK, 2 FENCE (reserved, illegal,
as in v1), 3 SETTLS, 4 RDCSR (destination required),
5 WRCSR, 22 PUSH n, 23 POP n, 24 TRET, 25 SETSP, 26 SETLR.
PUSH/POP n is a count field, not encoded in the sysop.

Immediate readings follow the current rules at the wider
widths: imm32 sign-extended for ADDI/SLTI/SLTIU/SELI and
CHAIN add/sub, zero-extended for logic, low 6 bits for
shifts; LI imm64 is the full 64-bit pattern (no
sign-extension tiers, no hi/lo materialisation sequences).
Control offsets are signed **bytes** (not parcels) added to
the instruction's own PC; the target must be 2-byte aligned
by construction of the compiler, and an odd target faults
at fetch exactly as today.

## 4. Descriptor and stream overlays

LDOP descriptor block at [102:83] upward (src1/src2 MBZ,
pmode 0, no destination):

| Bits | Field |
|---|---|
| [84:83] | size |
| [86:85] | contract mode |
| [88:87] | kind |
| [93:89] | stream id (0 = none) |
| [101:94] | dep (guaranteed distance / chained alias class) |
| [102] | reuse |
| [118:103] | reuse offset, signed 16-bit bytes |
| [127:119] | MBZ |

STOP descriptor block:

| Bits | Field |
|---|---|
| [84:83] | size |
| [90:85] | alias class |
| [98:91] | chain link |
| [99] | reuse |
| [115:100] | reuse offset, signed 16-bit bytes |
| [127:116] | MBZ |

Field legality is the current §7.5 legality at the wider
widths: kind 3 requires mode none; modes none/unknown
require dep 0; chained dep is an alias class (< 64, so dep
≥ 64 is illegal in chained mode); reuse 0 requires offset 0.
Descriptor allocation, phase binding, contract resolution,
frontier snapshots, and retire/fault delivery are unchanged;
only the field widths and window depths (§6) grow.

PFCONF: stream [107:103], form [109:108], intent [110],
count [126:111] (16-bit), stride signed 32-bit at [95:64],
bit 127 MBZ. LDESC: n−1 at [107:103], then n 8-byte literal
templates in the current template format; total length
16 + 8n. n is capped at 29 (not 31) so the trace record's
u8 `len` field holds the total length (§9); the stream
window itself is 31 deep and reachable via PFCONF/PUSH.
PAD count is 8 bits (0–255) and PAD names its lane
explicitly; PAD 13/14 null allocation is unchanged, PAD 15
remains illegal.

## 5. Semantics: what is lifted, precisely

### 5.1 Lifted restrictions

Each item states the current restriction and the endpoint
rule. Knob names are §6.

1. **Cross-lane operand locality** (`remote`). Current: a
   remote source reads only the producer lane's hand 0,
   distance < 28, no specials; every other source is local.
   Endpoint: a ring source names any lane, any rotating
   hand, any distance < `reach`; a fiber-register source
   names any lane's fiber. Specials and load results remain
   context values (kind 2/1), readable from any placement.
2. **Reach** (`reach`). Current: distance ≤ 31 (≤ 27 on
   hand 0, specials above), ring depth 32/28. Endpoint:
   distance < 128 on every rotating hand including hand 0
   (specials are kind 2, so hand-0 distances 28–127 are
   ordinary ring slots), ring depth 128.
3. **Hands per lane** (`hands`). Current: hand ids 0–15,
   rotating 0–12. Endpoint: ids 0–31, rotating except the
   phase hands 13/14/15.
4. **Fibers per lane** (`fibers`). Current: 32; delta
   placement 1–3 bits forward. Endpoint: 64; delta is a
   7-bit field wrapping at `fibers`, absolute placement
   names any fiber directly.
5. **Lanes** (`lanes`). Current: 4 implemented (8 encoding
   maximum). Endpoint: 8.
6. **Destination freedom** (`dest`). Current: fiber/dual/
   hand in the placement lane; SPEC destination only for
   the SP stack-adjust pattern. Endpoint: any destination
   mode in §2.2 from any operation, including spec writes
   (LR/SP/TLS/fiber) and fiber+spec dual writes.
7. **Source count and form.** Current: RR32 has one full +
   one short (local, distance ≤ 7) source; two full sources
   need RR48; three full sources exist only as RR3 FMA/SEL.
   Endpoint: every operation carries up to three full
   sources; RR gains SEL3 (src1 predicate) and MADD
   (src1·src2 + src3) as the integer ternary forms.
8. **Immediates and offsets.** Current: imm7/imm16,
   LI imm26/imm42 sign-extended, branch offsets ≤ 15 bits
   of parcels. Endpoint: imm32, LI imm64, offset32 bytes.
9. **Alias classes** (`alias`). Current: 16 classes (4-bit
   class, chained dep low 4 bits). Endpoint: 64 classes.
10. **Descriptor dep/link/offset** (`dep`, `link`,
    `offset`). Current: dep/link 6 bits, reuse offset
    9 bits. Endpoint: dep/link 8 bits, offset 16 bits.
11. **Stream window** (`stream`). Current: ids 1–7, PFCONF
    stride 16 / count 12, LDESC ≤ 7 templates, PUSH/POP
    n ≤ 8. Endpoint: ids 1–31, stride 32 / count 16,
    LDESC ≤ 29 templates, PUSH/POP n ≤ `stream` + 1.
12. **Load-result window** (`result`, `loadwin`,
    `storewin`, `descwin`). Current: 96 results / 96 load
    entries / 64 store entries / 160 live descriptors.
    Endpoint: 256 / 256 / 128 / 384, result distance direct
    (kind 1) instead of hand-encoded.
13. **Mailbox** (`mailbox`). Current ABI: 8 argument slots
    in lane-0 hand 0. Endpoint: 32 slots. This is an ABI
    convention, not an encoding restriction; the knob is
    compiler-side (§6) and the ECALL simulator convention
    (number/args at hand-0 distances) is unchanged.
14. **PAD.** Current: n ≤ 31, cursor lane only, hand ≤ 14.
    Endpoint: n ≤ 255, explicit lane, any hand except 15.

### 5.2 Additions with no current form

SEL3 and MADD (above), spec/fiber+spec destinations,
fiber-register sources, TAP with an arbitrary source and
destination (current TAP.S exports only the chain value),
RDSPEC/CHAIN with arbitrary destinations and imm32, and
RDCSR with an arbitrary destination. These exist so the
endpoint is not silently constrained by a missing form; if
the endpoint measurement shows one is load-bearing, that is
a finding about the current ISA, recorded as such.

### 5.3 Not lifted

- **Remote write** (`remotewrite`, separate knob, **OFF at
  the endpoint** by ruling). A destination in another lane
  is illegal at the endpoint; it is swept later, on its
  own. Equivalence argument: with free instruction
  placement per lane and remote read of any hand, a remote
  write is placement-symmetric to a remote read — an
  instruction placed in the producer lane writing remotely
  into the consumer lane versus the same instruction placed
  in the consumer lane reading remotely from the producer
  lane produce the same value flow, and if interlane read
  and write costs are equal the two placements are
  equivalent. The residual value of remote write is only
  where the symmetry breaks: **broadcast** (one producer
  writing into several lanes, where remote read needs one
  read per consumer — though each consumer still needs its
  own instruction to consume, so the saving is the export
  slot, not the instruction), **FU specialization** (the
  producing operation must execute on a lane with a
  particular functional unit while consumers sit elsewhere),
  and **memory-lane affinity** (a value produced by the
  memory system in one lane deposited directly into another
  lane's hand). Endpoint writes stay lane-local so the
  endpoint measures the read-side design; `remotewrite=1`
  prices the residual separately.
- **Descriptor/phase structure, contract modes, alias-class
  chains, fiber chain semantics, trap/checkpoint model**:
  architectural invariants, unchanged.
- **FENCE/atomics**: still reserved/illegal (O4/O5 deferred
  to the memory model); the experiment does not smuggle in
  a memory-model decision.
- **Specials as ring slots**: LR/SP/TLS remain thread
  specials, not per-lane ring values.

## 6. Limit parameters and the mode interface

Experimental mode is selected by environment, not by an ELF
flag: the same ELF sweeps across knob assignments without
relinking, and the precedent is `DAGGER_CHECK_CONTRACT`.
The ELF format is unchanged (EM_DAGGER, same entry
convention); in experimental mode every instruction fetch
is 128-bit.

```
DAGGER_EXP=1                          # enable; 0/absent = current ISA
DAGGER_EXP_LIMITS=lanes=8,reach=64    # per-knob overrides
```

Defaults under `DAGGER_EXP=1` are the endpoint column.
Unknown keys and out-of-range values are fatal (exit 70):
a sweep point that silently differs from the requested one
is worse than none. A field naming a value beyond its knob
(e.g. distance ≥ `reach`, lane ≥ `lanes`, remote source
under `remote=0`) is an illegal-instruction trap, checked
before any state change. `DAGGER_EXP_LIMITS` without
`DAGGER_EXP=1` is parsed (and validated) but does not
enable the mode.

| Knob | Meaning | Current | Endpoint | Field max | Sail-enforced |
|---|---|---|---|---|---|
| `lanes` | lanes | 4 | 8 | 16 | yes |
| `hands` | hand ids/lane (incl. 13–15) | 16 | 32 | 64 | yes |
| `fibers` | fibers/lane | 32 | 64 | 128 | yes |
| `reach` | ring depth / max distance+1 | 32 (28 hand 0) | 128 | 256 | yes |
| `remote` | 0 local only, 1 hand-0 only, 2 any hand | 1 | 2 | 2 | yes |
| `remotewrite` | destination in another lane | 0 | **0** | 1 | yes |
| `dest` | 0 current dst rules, 1 free | 0 | 1 | 1 | yes |
| `alias` | alias classes | 16 | 64 | 64 | yes |
| `stream` | stream window ids 1..n | 7 | 31 | 31 | yes |
| `result` | load-result distance bound | 96 | 256 | 256 | yes |
| `loadwin` | live load entries | 96 | 256 | — | yes (capacity) |
| `storewin` | live store entries | 64 | 128 | — | yes (capacity) |
| `descwin` | live descriptors | 160 | 384 | — | yes (capacity) |
| `mailbox` | ABI argument slots | 8 | 32 | — | no (compiler ABI) |
| `dep` | guaranteed dep bound | 63 | 255 | 255 | yes |
| `link` | store chain link bound | 63 | 255 | 255 | yes |
| `offset` | reuse offset in [−n, n) | 256 | 32768 | 32768 | yes |
| `remotehands` | remote-readable hand count (§14) | 1 | 28 | 28 | yes |
| `freehands` | allocator free-hand pool (§14) | 9 | 25 | 25 | no (allocator) |

Re-imposing current values through the knobs
(`lanes=4,hands=16,fibers=32,reach=32,remote=1,dest=0,
alias=16,stream=7,result=96,loadwin=96,storewin=64,
descwin=160,dep=63,link=63,offset=256`) reproduces the
current restriction set inside the wide format — the
control point that separates "wide format" effects
(placement freedom, three sources, imm64) from restriction
effects. Note `reach=32` gives hand 0 depth 32, not 28;
the specials no longer occupy ring distances, so exact
current hand-0 reach is `reach=28` for hand 0 only, which
the single knob does not express — recorded, not hidden.

Compiler-stage interface: `sail/tests/xasm.py` is the
assembler of record for the format (opcode/funct maps,
source/destination operand constructors, label-resolving
emitter); the LLVM experimental target emits the same
layout and takes the knob assignment as its restriction
set. A compiled variant is identified by its knob string,
which belongs in `DAGGER_TRACE_META` for every trace.

## 7. Sweep methodology

1. **Endpoint first.** Compile at the endpoint, measure
   (§8). This is the upper boundary: no encoding restriction
   remains, so any remaining gap to the ideal bound is
   machine structure or compiler quality, not encoding.
2. **Control point.** Compile at the re-imposed current
   restriction set (above) in the wide format. The delta
   endpoint−control is the total price of the current
   restrictions; control−current-ISA is the wide-format
   residue (placement/ternary/imm64 freedom).
3. **One-knob ablation.** From the endpoint, re-impose one
   knob at a time toward its current value (intermediate
   values where the knob is a depth: reach 64/32, fibers
   32, hands 24/16, result 128/96, …). Each delta prices
   that restriction against the unconstrained design.
4. **Interaction pairs.** Single-knob deltas do not sum:
   restrictions substitute for each other (reach vs hands —
   both are value-retention; remote vs lanes — remote read
   is worthless at one lane; alias vs link/dep — chain
   length vs class count; result vs loadwin — distance vs
   live entries; fibers vs lanes — total chain contexts).
   Price the named pairs jointly before drawing conclusions
   from the single-knob ranking, and report the frontier
   (Pareto set of knob assignments), not a single ranking.
5. **Compiler honesty.** A knob the compiler cannot yet
   exploit (e.g. it never emits distance > 31) measures
   compiler quality, not the restriction. Each sweep point
   reports knob utilisation from the trace (max distance,
   hands/fibers/lanes actually used, remote-source share)
   alongside performance; a knob with no utilisation change
   between endpoint and re-imposed is unmeasured, not free.

## 8. Measurement

Per compiled variant, from one binary trace (format v1, §9):

- **Dynamic instruction count** (trace END record) and its
  decomposition: placement/SETF/PAD overhead, spill/recompute
  (hand-ring eviction traffic), materialisation (LI/RI
  chains), descriptor/phase instructions. The endpoint
  should show which of these the restrictions were causing.
- **Ideal bound and stall counters** (`timing-model.md`,
  `dagger-ideal-v1`): the ISA-bound share at the endpoint is
  the dataflow limit of the unconstrained program; the
  drain categories show what the machine still loses.
- **Cycles on `dagger-base-v1`**, reported two ways:
  fixed machine (same profile for every variant — isolates
  the ISA/compiler effect) and scaled machine (profile
  deltas for the structures the knobs name: lanes, LSQ
  entries, interlane ports/latency, fiber heads — prices
  the hardware the endpoint assumes). Conflating the two
  credits the encoding with machine growth.
- **Encoding tax delta**: cycles(endpoint, fixed machine)
  − cycles(current ISA, fixed machine), decomposed into
  instruction-count delta, placement delta, and
  producer-distance (interlane/reach latency) delta from
  the stall counters. Density is reported separately as
  static bytes and bytes/dynamic-instruction (16 at the
  endpoint vs the current mix) and priced only through a
  fetch-bandwidth sensitivity sweep, never folded into the
  headline delta. Concretely, the endpoint timing profile
  must lift the fetch byte limit: at 16 bytes per
  instruction, the current 16 B/cycle fetch cap would admit
  one instruction per cycle and charge encoding width as a
  fetch bottleneck in every endpoint number, confounding
  restriction pricing. Fetch sensitivity is measured
  separately by re-imposing byte caps on the endpoint
  profile.

## 9. Trace compatibility

Experimental traces are format v1, same 136-byte records,
no version bump. Placement fits because the record's
lane/fiber/hand/dist fields are u8 each and endpoint maxima
(8/64/32/128) sit inside them; `len` = 16 (LDESC 16+8n,
n ≤ 29); class is the semantic-equivalent current class
(RR→RR48, RI→RI48, LDOP→LDOPX, …) so the timing model
needs no new classes; `insn` holds the low 64 bits of the
128-bit instruction (the high half is not recoverable from
the trace — producer/placement fields carry what replay
needs). Wide descriptor fields ride the formerly-zero aux
high bits with the v1 low packing holding their truncation
(`sail/trace.h`); stream config/template wide stride/count
ride aux2. Old readers ignore both. The trace validator's
bounds are widened to the endpoint maxima; current traces
sit strictly inside them. The timing model decodes the
wide stream/dep/alias-class fields from the aux high bits
(section 12.1); wide link/offset remain undecoded because
replay does not consume them.

## 10. Implementation map and limitations

- `sail/experimental.sail`: decode/validate/execute for the
  128-bit path; validation completes before any state
  change. `sail/main.sail` fetches 128-bit instructions
  only under `exp_mode`; the current path is unchanged.
- State arrays are sized to endpoint maxima
  (`sail/state.sail`); limit registers hold current values
  in current mode, so capacities, depths, and window bounds
  reproduce the current ISA exactly (live-entry counters
  enforce `loadwin`/`storewin`/`descwin`).
- `sail/platform.c`: `DAGGER_EXP` / `DAGGER_EXP_LIMITS`
  parsing. `sail/tests/xasm.py` + `make_x_test.py`:
  assembler and directed tests (`make test-exp` in `sail/`):
  remote any-hand read, distance 100, hand 31, fiber 63,
  lane 7, SEL3/MADD, spec destinations, alias class 40
  chained load, result distance 100, stream 31, plus
  remote-write and reach re-imposition traps.
- Limitations, recorded: LDESC ≤ 29 templates (trace len,
  §4); descriptor-stack memory image keeps the current
  16-byte slot format, so wide stride/count truncate in the
  spill image (window state is full-width; hint state only);
  `mailbox` is not Sail-enforced; hand-0 reach under a
  single `reach` knob (§6).

## 11. Compiler support (Stage X1b)

The LLVM target implements the format end to end: MC
assembler/disassembler (`x.` syntax, e.g.
`x.add @7.63, >h31, r7.31.100, r0.0.127`), allocator limit
plumbing, and experimental emission executable under
`DAGGER_EXP=1`. Current-syntax assembly (crt0, runtime)
assembles to the wide format when the mode is on, so one
flag set builds a whole program; every object in a link
must share the assignment (the ELF carries no mode flag).

Interface (options live in the MC descriptor library, so
clang `-mllvm`, llc, llvm-mc, and llvm-objdump agree):

- `-dagger-exp`: experimental mode at endpoint limits.
- `-dagger-exp-preset=endpoint|current`: endpoint, or the
  control point (current restrictions re-imposed, §7).
- `-dagger-exp-limits=lanes=8,hands=32,...`: per-knob
  overrides on either preset; without enabling the mode
  they are parsed and validated but inert, mirroring Sail.
  Unknown keys and out-of-range values are fatal, and the
  encoder rejects emission beyond the assignment (e.g.
  remote write at the endpoint, distance >= reach).

Knob status in the compiler (honesty rule, §7.5):

| Knob | Status |
|---|---|
| lanes | real, as a cap: allocator lane count stays `-dagger-alloc-lanes` (default 2); raise it explicitly to use more lanes. `remote=0` forces one lane |
| hands | real: free-hand pool extends over hands 16..hands-1 |
| fibers | real: fiber budget cap |
| reach | real: hand distance bound (all hands; §6 inexactness at the control point) |
| remote | real: 0 one lane, 1 cross-lane exports via hand 0, 2 any-hand remote read |
| alias | real: alias-class bound, frame class = alias-1 |
| stream | real: region stream cap, effectively min(stream, 29) (LDESC bound, §4) |
| result | real: load-result distance bound |
| dep, link, offset | real: descriptor field bounds in planning/checking |
| dest | emission-only: encoder/Sail validation; allocator does not exploit spec or fiber+spec destinations beyond SP (frame SP adjust is spec-SP form at every dest value, §13.1) |
| remotewrite | emission-only: assemblable/validated, never emitted; OFF at the endpoint |
| loadwin, storewin, descwin | emission-only: descriptor capacities; allocator live-entry counts stay inside current capacities, endpoint only raises them |
| mailbox | not yet exploited: parsed/validated, but the ABI still uses 8 slots in call/frame lowering and crt0 priming |

Verified (`llvm/tests/run_exp_tests.sh`): MC round-trip
byte-identical over endpoint-only field values; limit
validation negatives; C corpus (hello/fib/mem/fp/abi/
condmem) at the endpoint and at the control preset under
Sail `DAGGER_EXP=1` with matching limits and contract
checking, output identical to the current encoding.
Allocator lane counts 4 and 8 and an intermediate
hands/reach point also run the corpus clean. Known
limitations: `h<hand>.<dist>` source syntax covers hands
0-15 only (use `r<lane>.<hand>.<dist>` above that);
placement syntax caps lane at 7 (endpoint), below the
field maximum 16; skeleton (`-dagger-alloc=off`) fib is
Sail-bound slow at the endpoint and was not run to
completion there.

## 12. Endpoint measurement (Stage X1c)

First endpoint numbers, December 2026. Method:
`llvm/tests/exp_measure.py` compiles the C corpus
(hello/fib/mem/fp/abi/condmem, runtime included in static
counts) as current 1-lane/2-lane, endpoint 1-lane/2-lane/
4-lane, and the §7 control point at 2 lanes; validates each
under Sail with contract checking (endpoint/control under
`DAGGER_EXP=1`, control with matching `DAGGER_EXP_LIMITS`;
stdout and exit identical to the current encoding in every
variant); and replays one binary trace per run through
`dagger-timing --stall-counters`. Current variants run on
`dagger-base-v1`; endpoint variants on base +
`timing/profiles/dagger-exp-endpoint-v1.toml`; control on
base + `dagger-exp-fetchonly-v1.toml`.

### 12.1 Endpoint profile normalisation

The endpoint delta prices restrictions, not width or machine
growth. Width artifacts removed: fetch byte cap 16 → 64
B/cycle (4 insn/cycle × 16 B; the instruction cap stays 4),
fetch line 64 → 256 B and L1I 32 → 128 KB with a 256 B L1I
line (16 insn/line, 128 sets × 4 ways, same instruction
capacity and compulsory-miss count as base; the D-side line
stays 64 B), and predictor index shift `pc >> 4` in place of
`pc >> 1` (alignment bits are not predictor entropy).
Capacities the base profile tied to encodable maxima follow
their knobs: `lda_entries` 96 → 256 (result/loadwin),
`sta_entries` 64 → 128 (storewin); descwin has no timing
parameter (live descriptors are bounded by lda+sta and the
ROB, below descwin at both points). Everything else is a
deliberate constant, named in the profile: dispatch/commit
4, head width 2/lane, FU counts, interlane ports 2 and
latency 2, ROB 192, checkpoint cap 32, per-fiber FIFO 16,
prefetcher degree/MSHR 4 (stream ids are naming, not
bandwidth), all latencies, predictor table/BTB, L1D/L2/DRAM.
Hands/reach/remote/alias/stream/dep/link/offset have no
timing capacity parameter; their price appears only through
the compiled program. The fetchonly delta is the endpoint
delta minus the LSQ capacities, for decomposition.

Two normalisation failures were found and fixed by this
measurement, and are recorded because they are the kind of
artifact §8 warns about. First, scaling L1I capacity without
its line size left compulsory-miss granularity at 64 B:
endpoint totals were worse than current on most of the
corpus despite a better ideal bound, charged mostly to
branch-mispredict drain on refill. The 256 B L1I line (new
`l1i_line_bytes` parameter, default = shared line) and
`pc_shift` (new predictor parameter, default 1) removed it;
current-ISA replays are bit-identical before and after.
Second, the timing trace validator still rejected endpoint
records (`len` 16, fiber ≥ 32); bounds now match §9. The §9
aux-extension decode is also implemented: wide stream/dep/
alias-class fields are read from the aux high bits (zero in
current traces, and a wide zero truncates to the low value,
so the decode is exact for both encodings), and the chained
walk class mask is 6 bits. Link/offset wide fields remain
undecoded because replay does not consume them.

Sanity gate (§8): replaying an endpoint trace on unmodified
base — the 16 B/cycle artifact — inflates fib from 66,249 to
107,723 cycles (+63%); the endpoint profile removes that
charge. Fetch-width stall per dynamic instruction at the
endpoint is comparable to base where the program is large
enough to judge; on fib the width categories rotate
(fetch 17,408 → 23,667, dispatch 21,953 → 10,203, fiber-head
10,456 → 15,911) while their sum is unchanged
(49,817 → 49,781), i.e. attribution movement among width
limits, not a new fetch bottleneck. Endpoint and fetchonly
replays are identical on every corpus trace: the scaled LSQ
capacities are inert because the allocator stays inside
current live-entry counts (§11), so no headline number
credits capacity growth.

### 12.2 Corpus results

Cycles / ideal cycles on the profiles above; dynamic
instruction count in parentheses where it changes.

| program | cur1 | cur2 | ctrl2 | exp1 | exp2 | exp4 |
|---|---|---|---|---|---|---|
| hello | 950/166 | 1026/166 | 1094/190 | 1025/166 | 1025/166 | 1025/166 |
| fib | 66871/12620 | 66871/12620 | 80043/23435 | 66249/10008 | 66249/10008 | 66249/10008 |
| mem | 13814/3635 | 13365/3134 | 13349/2883 | 13466/2792 | 13222/2695 | 13466/2792 |
| fp | 1380/256 | 1286/238 | 1377/246 | 1338/197 | 1296/165 | 1338/197 |
| abi | 4597/721 | 4559/708 | 4949/732 | 4409/718 | 4192/688 | 4409/718 |
| condmem | 1540/89 | 1540/89 | 1335/179 | 1284/89 | 1284/89 | 1284/89 |
| **total** | **89152/17487** | **88647/16955** | **102147/27665** | **87771/13970** | **87268/13811** | **87771/13970** |

Dynamic counts: fib 99,032 in cur/exp (101,008 control);
mem 18,718 cur2 → 18,749 exp2; fp 516 → 474; abi
2,674 → 2,294; hello/condmem unchanged. Static counts fall
slightly at the endpoint (e.g. abi 6,029 → 5,819, fib
5,110 → 5,053) while `.text` grows ~3.7× (16 B/insn against
a ~4.2 B/insn current mix). Endpoint 4-lane is identical to
1-lane on this corpus: the allocator accepts no wider
partition here, so lanes > 2 are unmeasured by the corpus,
not free.

Reading: the ideal bound improves 18.5% in aggregate
(16,955 → 13,811 at 2 lanes; fib int-chain 7,672 → 6,220
and load-L1 chain 3,944 → 3,016 at identical dynamic count),
but total cycles improve only 1.6% (88,647 → 87,268). The
corpus is width/head-bound at base-v1, so most of the
dataflow gain is absorbed by the fixed machine; the
encoding tax at this machine width is small on these
programs even though the ISA-bound share moves a lot. That
gap — ideal vs total — is the machine-structure residue §7
step 1 predicts, and it bounds what any encoding change can
win without wider dispatch/head issue.

The control point as compiled is worse than the current
encoding (total 102,147, ideal 27,665; fib ideal 23,435
against 12,620 current at +2% dynamic count). Re-imposing
current restrictions inside the wide format does not
reproduce current-ISA code quality — dest=0/remote=1 paths
in the allocator generate worse dependency shapes than the
current encoding's native forms — so endpoint−control
overstates the restriction price and control−current is not
a clean wide-format residue. The headline delta remains
endpoint−current; the control point is usable for ablation
only after its codegen gap is understood (§12.4).
[Superseded by §13.1: the gap was the dest=0 spec-SP
artifact, fixed; post-fix control is 87,800/14,000 and
control−current is a favourable wide-format residue.]

### 12.3 Knob utilisation and honesty (§7.5)

Read back from the endpoint traces (maxima over the corpus;
private-scratch programs agree qualitatively):

| knob | endpoint | used | verdict |
|---|---|---|---|
| hands | 32 | hand 31 | exploited |
| alias | 64 | class 63 (frame) | exploited (frame class) |
| remote | 2 | remote share ≤ 1.9% of sources, dist ≤ 1 | lightly used |
| lanes | 8 | ≤ 2 (alloc-lanes cap; exp4 = exp1) | unmeasured > 2 |
| fibers | 64 | fiber ≤ 25 | unmeasured > 32 |
| reach | 128 | max distance 7 | unmeasured |
| result | 256 | max result distance 10 | unmeasured |
| stream | 31 | stream ≤ 2 | unmeasured |
| dep/link | 255 | dep 0, link ≤ 1 | unmeasured |
| dest | 1 | emission-only (§11) | unmeasured |
| mailbox | 32 | not exploited (§11) | unmeasured |
| loadwin/storewin/descwin | 256/128/384 | inside current counts | unmeasured |

The measured endpoint gain therefore comes from the hands
pool (value retention without distance), the wide-format
residue (three full sources, imm32/imm64, placement), and
any-hand remote read at short distance. Reach, fibers,
result window, streams, dep/link, dest, and mailbox are
compiler-unexploited at the endpoint: their restrictions
are unmeasured, not free, and an ablation sweep that
re-imposes them today would price compiler quality. The
allocator's distance-7 ceiling is the single largest
honesty gap: no source in any endpoint trace reads beyond
distance 7, current or endpoint.

Fetch-density sensitivity (separate from the headline, §8):
re-imposing byte caps on the endpoint profile, fib cycles
are 66,249 at 64 B/cycle, 66,267 at 48, 66,363 at 32
(a 2-insn/cycle byte cap, i.e. an 8 B/insn encoding at
4-wide fetch), 74,855 at 24, and 107,286 at 16. Density
down to ~8 B/insn is nearly free on this trace; the cliff
is between 32 and 16 B/cycle.

### 12.4 Limitations and next steps

Limitations carried into these numbers: mailbox not
exploited and dest emission-only (§11), so call/frame and
spec-destination gains are absent; remote write OFF by
ruling (§5.3); L2 footprint unnormalised (shared I+D
deliberate constant — a sensitivity sweep is owed before
any L2-bound claim); corpus programs are small and
width-bound, so totals understate the ideal-bound movement.

Attribution sweep, in order:
1. Hands ablation first (32 → 24 → 16): the one heavily
   exploited knob; prices value retention directly.
2. Control-point codegen gap: find why ctrl2 fib ideal
   nearly doubles before using control as the ablation base;
   until then ablate from the endpoint against current.
3. Compiler reach exploitation (distance > 7 sources) or
   an explicit decision that reach is priced by hands
   substitution (§7.4 pair) — without it reach/fibers/result
   ablations measure nothing.
4. Remote 2 → 1 → 0 and lanes 2 → 4 on a program whose
   allocator accepts wider partitions; corpus exp4 shows
   the corpus cannot price lanes.
5. Interaction pairs (§7.4): hands×reach, remote×lanes,
   alias×link/dep once dep is emitted, result×loadwin once
   live entries exceed current counts.
6. Fetch byte-cap frontier per program (32 B/cycle point
   above) to turn the winning restriction set into an
   encoding-width budget.

## 13. Attribution sweep

One-knob re-imposition from the endpoint (§7 step 3),
December 2026, plus the named interaction pairs (§7
step 4). Method as §12: same corpus, same profiles,
contract checking on, stdout/exit identical in every
variant; two larger private-scratch programs (CM, DH
below) run the same points. Percentages are total-cycle
change against the 2-lane endpoint unless stated; ideal
and dynamic-count deltas are noted where they carry the
mechanism. Endpoint reference: corpus 87,268 cycles /
13,811 ideal, CM 1,068,692 / 507,953, DH 417,612 /
93,199.

### 13.1 Control point: the dest artifact, fixed

The §12.2 control anomaly (fib ideal 23,435 against
12,620 current) was one mechanism, not general codegen
quality. `dest=0` forbade every spec destination, but
the current ISA has the `addsp` spec-SP form; frame
lowering therefore fell back to addi-to-scratch-hand +
SETSP, whose `sys_latency` 8 serialises every call
chain (fib ideal 23,435 against 10,008). The control
point was pricing a lowering artifact the current ISA
does not have.

Fix: `dest=0` now admits `dst_mode=4`, spec=SP only —
in Sail validation (`valid_xdst`), in the encoder
destination check, and frame lowering always emits the
spec-SP stack adjust. Spec destinations beyond SP
(LR/fiber/TLS, fiber+spec) still require `dest=1`.
Re-measured post-fix, the control point is exactly the
pre-fix `ctrl_dest1` point on every program:

| program | control (post-fix) | current 2-lane | endpoint 2-lane |
|---|---|---|---|
| corpus total | 87,800 / 14,000 | 88,647 / 16,955 | 87,268 / 13,811 |
| fib | 66,245 / 10,008 | 66,871 / 12,620 | 66,249 / 10,008 |
| CM | 1,169,989 / 471,912 | 1,171,151 / 664,064 | 1,068,692 / 507,953 |
| DH | 422,416 / 93,199 | 422,700 / 103,782 | 417,612 / 93,199 |

Control−current is now a clean wide-format residue and
it is favourable: corpus −847 cycles / −2,955 ideal,
CM −1,162 / −192,152 ideal, DH −284 / −10,583 ideal.
The wide format alone (placement freedom, three full
sources, wide immediates) buys almost no total cycles
at this machine width but a large ideal-bound gain,
absorbed by width/head limits as in §12.2. One
inversion is worth recording: CM control ideal
(471,912) is better than endpoint ideal (507,953) —
endpoint allocator choices lengthen load chains — while
width-bound total cycles still favour the endpoint by
9.5%. Ideal and total rank these points oppositely;
neither alone is the restriction price.

The corrected `dest` price follows: post-fix `dest=0`
from the endpoint is exactly the endpoint on corpus,
CM, and DH (0 cycles, 0 ideal, identical dynamic
counts). The pre-fix readings (CM +0.98%, DH +1.83%,
corpus +16.37% fib-driven) were the artifact above.
What `dest=0` now prices is spec destinations beyond
SP, and the allocator emits none (§11), so that price
is unmeasured, not zero in principle — but the SP form
the current ISA already has is not a restriction at
all and must not be charged as one.

### 13.2 Ranked per-knob prices

Re-imposing one knob from the endpoint toward its
current value, ranked by CM total-cycle price:

| re-imposition | CM | DH | corpus | notes |
|---|---|---|---|---|
| remote 2→1 (any-hand → hand-0 only) | +5.45% | +0.97% | +0.92% | CM ideal −8.5% (export copies break chains) but dynamic +2.39%, width-charged; remote=1 CM total is worse than the 1-lane endpoint |
| hands 32→16 | +4.22% | +0.01% | +1.13% | CM dynamic +7.10%, ideal +1.61% |
| lanes 2→1 (endpoint) | +4.65% | +3.21% | — | ideal −7.03% CM / +30.97% DH; remote=0 equals exp1 exactly on every program |
| hands 32→24 | +0.17% | 0 (identical) | abi only | saturation ≈24 hands |
| dest 1→0 (post-fix) | 0 | 0 | 0 | §13.1; spec-beyond-SP unemitted |
| reach 128→32 | 0 | 0 | 0 | exactly 0 everywhere (§13.3) |
| fibers 64→32, alias 64→16, stream 31→7, result/loadwin →96, mailbox 32→8, dep/link 255→63, offset →256 | 0 | 0 | 0 | exactly 0; ELF diffs are SP-immediate-only, utilisation below current limits |

Two knobs carry essentially the whole measured
restriction price: any-hand remote read and the hand
pool. Everything else the current encoding restricts
is, at measured scale, either already sufficient
(fibers/alias/stream/result/loadwin/mailbox/dep/link/
offset utilisation sits below current limits — the
§12.3 "unmeasured" verdict resolves to "not binding",
not merely unexploited) or priced at zero for a
structural reason (§13.3, reach).

Remote is the subtle one: hand-0-only export copies
*improve* the CM ideal bound by 8.5% (copies break
dependency chains) while adding 2.39% dynamic
instructions, and at base-v1 width the instruction
count is what total cycles charge. Any-hand remote is
therefore a width-relief mechanism first and a latency
mechanism second; on a wider machine its price would
fall toward the ideal-bound reading, and could invert.
Hands are the opposite shape: 32→16 costs CM 7.10%
more dynamic instructions (value retention lost,
recompute/spill traffic) for only 1.61% ideal, and
32→24 is nearly free everywhere — the pool saturates
at about 24 hands, so the priced step is 16→24, not
24→32. DH barely prices hands at all (+0.01% at 16):
its live-value count fits the current pool.

Lanes price as expected and validate the harness:
remote=0 reproduces the 1-lane endpoint exactly on
every program, and the 2→1 total price (+4.65% CM,
+3.21% DH) sits well below the DH ideal price
(+30.97%) — the second lane's dataflow gain is mostly
absorbed by width, CM's ideal even improving at one
lane. Lanes >2 remain unmeasured (§12.2: the allocator
accepts no wider partition on this corpus).

### 13.3 Reach: free, because hands buy agreement

Reach 128→32 is exactly zero on every program (one
cluster variant showed CM −172 dynamic instructions of
allocator noise, no cycle movement). Endpoint trace
utilisation explains why: maximum source distance is
7 — the mailbox slot — free-hand maximum distance is
2, mean distance 0.078, and 93.5% of sources are
distance 0. The allocator spreads values across hands
to reach own-hand distance-0 establishment agreement;
reach is only an expiry bound on values it never
intends to read late, and there is no packing objective
that would trade hand occupancy for distance. Hands
buy agreement, not distance, so the hands×reach
frontier is hands-only: hands=16 × reach=32 equals
hands=16 exactly, and hands=24 × reach=64 sits within
+0.12% cycles of the endpoint on every program.

This bounds a compiler change, recorded as future work
and not implemented: a packing allocator that reuses
hands at distance >0 instead of spreading for
distance-0 agreement could recover at most the
hands=16 price — ceiling CM −4.1% cycles — and only
then would reach above 32 acquire a price. Until that
allocator exists, reach 32 is free to keep and larger
reach buys nothing; pricing reach today prices the
allocator's agreement strategy, exactly the §7.5
honesty trap.

### 13.4 Interactions and remote write

- hands=16 × remote=1: CM +9.48% against a singles
  sum of ≈+9.67% — subadditive, as §7.4 predicts
  (the restrictions partly substitute), but the pair
  still erases essentially the whole endpoint gain,
  landing at ≈current-2-lane CM total. DH +1.15%.
  The two priced knobs together are the encoding tax;
  neither alone is.
- hands=16 × reach=32: exactly hands=16 (§13.3).
- Remote write ON (`remotewrite=1`): the knob exists
  in Sail and MC and is never emitted by the
  allocator; measured exactly the endpoint. The
  residual-value bound is the `remote_latency` stall
  share it could at most remove — CM 0.19%, DH 3.0%
  of total cycles — with expected value ≈0 under the
  §5.3 placement-symmetry argument. The prior is
  confirmed at measured scale: remote write stays OFF
  and unpriced, its broadcast/FU-specialisation/
  memory-affinity residue below measurement.

### 13.5 Encoding-width budget and recommendation

Fetch density (§12.3): the knee is ≈8 B/instruction at
4-wide fetch (32 B/cycle nearly free on fib; cliff
between 32 and 16 B/cycle). Against that budget, the
sweep says where encoding bits earn: the priced knobs
are hand identity (pool to ≈24), the remote hand
field (any-hand read), and the spec-SP destination
form the current ISA already spells. Spend bits on
hand id and the remote hand field before reach,
fibers, or window depths: reach 32 is already free to
keep and larger reach buys nothing without the packing
allocator (§13.3); fibers/alias/stream/result/loadwin/
mailbox/dep/link/offset current limits are sufficient
at measured scale and widening their fields buys
nothing measurable.

Recommendation only — no ISA change is made or implied
by this section. Candidates for a current-encoding
revision discussion, in price order: (1) hands 16→24
(saturation point; 32 buys +0.17% CM at most beyond
it); (2) remote any-hand read, or a subset form if the
hand field is too wide at the density knee — noting
its price is width-dependent and falls on wider
machines (§13.2); (3) keep reach 32. Everything else:
current limits stand. The open compiler items are the
packing allocator (§13.3, bounded CM −4.1% at
hands=16) and lanes >2 measurement on a program whose
allocator accepts wider partitions.

## 14. Boundary sweeps: fibers down, remote hands up, hands below 16

User-ordered boundary exploration (2026-12-23), same method
and profiles as §13 (endpoint reference: corpus 87,268
cycles / 13,811 ideal, CM 1,068,692 / 507,953, DH 417,612 /
93,199; current 2-lane: corpus 88,647, CM 1,171,151,
DH 422,700). Two new knobs were implemented for this sweep,
mirrored in Sail `DAGGER_EXP_LIMITS` and
`-dagger-exp-limits`:

- `remotehands=N` (1..28, endpoint 28, current 1): the first
  N hands of the remote-readable order
  `0,1,2,4,5,6,7,8,9,10,11,12,16..31` may be read
  cross-lane (with `remote=2`). N=1 is hand-0-only. The
  allocator exports cross-lane values to a remote-readable
  free hand when one exists, else hand 0.
- `freehands=N` (1..25, endpoint 25, current 9): size of
  the allocator free-hand pool, ordered
  `1,2,4,5,6,7,8,9,10,16..31`. This is the honest form of
  "hands below 16": `hands` counts total hand ids including
  mailbox h0, frame scratch h3, invariant h11/h12 and memory
  hands h13–15 (7 reserved), so total-equivalent =
  freehands + 7. Endpoint freehands=25 is hands=32;
  freehands=9 is hands=16 (the current encoding);
  freehands below 9 prices total-equivalent 14 down to 8
  with memory/invariant hands kept functional. Sail parses
  and range-checks `freehands` but does not enforce it
  (allocator-only knob, like `mailbox`).

### 14.1 Fibers per lane: 64 → 1 (powers of two)

Δ total cycles vs endpoint (ideal/dynamic in text):

| fibers | CM | DH | corpus |
|---|---:|---:|---:|
| 64 (endpoint) | 0 | 0 | 0 |
| 32 | 0 | 0 | 0 |
| 16 | **+22.81%** | 0 | +0.05% |
| 8 | +23.55% | 0 | −0.01% |
| 4 | +23.67% | +10.92% | +1.04% |
| 2 | nonterminating | trap (store fault) | fib traps |
| 1 | nonterminating | trap (store fault) | fib traps |

The boundary is workload-shaped, not gradual. CM uses
36 distinct (lane,fiber) colours, max fiber id 30, and up
to 32 distinct fibres inside a 192-instruction window at
the endpoint: the current 32 is exactly its working set,
and 16 forces colour reuse that costs +18.0% dynamic
instructions (ideal +29.9%). DH uses 11 colours (max id 7,
10 in-window): free down to 8, +10.9% at 4 (dynamic
+8.0%). Corpus is flat to 8 (fp uses 28 colours but is
tiny; fib/mem/abi ≤21) and +1.0% at 4. At 2 and 1 the
allocator miscompiles: DH traps on a store fault, corpus
fib traps, CM does not terminate within 1200 s. That is an
allocator correctness boundary, not an architecture price —
below 4 fibers/lane the allocator's colour-reuse/scratch
discipline (h3 frame scratch clobbered across reused
colours) is broken and no fallback fires. Recorded as a
defect to fix or floor; no cycle number below 4 is quoted.

Reading: 32 fibers/lane is not slack for CM-class code, it
is the measured working set; the §13 "fibers not binding"
verdict was an artifact of stopping at the current value.
Encoding implication: fiber id needs its 5 bits at
2 lanes; a 16-fiber (4-bit) variant would need the
allocator to prove colour pressure ≤16 per program.

### 14.2 Remote-readable hands: 1 → all

Δ total cycles vs endpoint (remotehands=28):

| N | readable set ends at | CM | DH | corpus |
|---|---|---:|---:|---:|
| 1 | h0 | +5.45% | +0.97% | +0.92% |
| 2 | h1 | +5.09% | −0.00% | +0.68% |
| 4 | h4 | +4.98% | +0.09% | +0.14% |
| 8 | h7 | +1.21% | +0.09% | +0.19% |
| 12 | h12 | +0.44% | +0.05% | +0.08% |
| 16 | h19 | +0.10% | 0 | +0.08% |
| 24 | h27 | −0.02% | 0 | 0 |
| 28 | h31 | 0 | 0 | 0 |

CM remote sources at the endpoint (40,376) spread over
hands 1–10 mostly (h7 7,803; h2 6,917; h6 6,908; h4
4,771; h5 4,228; h9 3,653) with a tail into 16–28. The
price curve matches: N≤4 buys almost nothing (+4.98%
remains), the step is 4→8 (readable through h7, +1.21%
remains), then 8→12 (+0.44%) and 12→16 (+0.10%)
saturate. DH remote sources concentrate on h1 (6,925 of
8,224), so N=2 already saturates DH. Corpus saturates
by N=4–12 (mem remote hands 1,2,4,5,11; abi tail to h22
is 14 sources).

Encoding implication: a subset remote form does not need
any-hand. Remote-readable through the base general hands
(h0–h12, N=12) captures all but +0.44% CM; through h7
(N=8) all but +1.21%. If the remote hand field must be
narrower than the local hand field, 3 bits of remote-hand
select over a fixed subset is the priced compromise;
hand-0-only (1 bit) leaves the full +5.45% on the table.

### 14.3 Hands below 16 (free pool down)

Δ total cycles vs endpoint; total-equivalent = freehands+7:

| freehands | total-equiv | CM | DH | corpus |
|---|---:|---:|---:|---:|
| 25 | 32 | 0 | 0 | 0 |
| 21 | 28 | −0.10% | 0 | +0.16% |
| 17 | 24 | +0.17% | 0 | +0.25% |
| 13 | 20 | +1.01% | +0.03% | +0.97% |
| 9 | 16 (current) | +4.22% | +0.01% | +1.13% |
| 7 | 14 | +6.06% | +0.08% | +1.21% |
| 5 | 12 | +10.83% | +0.73% | +1.94% |
| 4 | 11 | +12.91% | +2.71% | +2.52% |
| 3 | 10 | +16.56% | +8.15% | +3.76% |
| 2 | 9 | +21.69% | +8.79% | +4.36% |
| 1 | 8 | +30.79% | +8.95% | +4.33% |

CM dynamic instructions track the cycle curve (+7.1% at
16, +10.2% at 14, +20.4% at 11, +43% at 8): the pool is
value retention, and below 16 every removed hand is paid
in spill/recompute traffic at roughly +2% cycles per hand
down to 12, steepening below. DH is flat to 14, then
+0.7% at 12, +2.7% at 11, +8.2% at 10 — its live-value
working set fits ~12 total. Corpus (fib-dominated) rises
smoothly to +4.3% at 8. No correctness failures in this
sweep: the allocator degrades gracefully to a single free
hand, unlike the fiber sweep. 16 is therefore not a floor
of the mechanism, only of the current encoding's id space;
it sits on the steep part of the CM curve, which is why
16→24 was the priced step in §13.

### 14.4 Revised encoding implication

- Fibers: keep 32/lane (5 bits). 16 is a cliff for
  CM-class colour pressure, not a saving. (Diagnosed
  in §15.2: the cliff is one allocator checker
  failure, not colour demand; verdict revised there.)
- Remote: subset form viable — readable through h12
  (N=12) leaves +0.44% CM; through h7 leaves +1.21%;
  any-hand beyond h19 buys ≤0.10%.
- Hands: saturation ≈24 total stands; below 16 the curve
  steepens (+2%/hand CM), so hand-id bits are the last
  place to economise. A 12-total-hand encoding would pay
  +10.8% CM / +0.7% DH for one saved bit — a bad trade
  at the §12.3 density knee.
- Allocator defect recorded: fibers ≤2 miscompiles
  (trap/nontermination); fix or floor the fiber budget
  before any small-fiber configuration is used.

## 15. Distance sweep and the fiber cliff, diagnosed

User-ordered follow-up (2026-12-27): sweep reach below 32
(§13 stopped at 128→32), and investigate the §14.1 fiber
cliff (CM fibers 32→16, +22.81% cycles). Same method and
profiles as §13–14. Endpoint reference re-measured:
corpus 87,268 cycles / 13,811 ideal, CM 1,068,724 /
507,963, DH 417,612 / 93,199 (CM +32 cycles against §13
from the private build's flags string; every delta below
is against the re-measured point). Stdout identical in
every variant except tick counts and one printed pointer
address; CRCs and final values unchanged.

### 15.1 Reach: 128 → 1

Knob semantics first, because they bound the sweep.
`reach=N` admits source distances `< N` (max distance
N−1), enforced in Sail and in the MC encoder. Two
allocator floors sit inside that: the mailbox capture
distance `mailbox−1` must be `< reach`, so the endpoint
mailbox=32 forbids reach ≤ 31 outright (compile-time
fatal, "mailbox exceeds reach"); and the agreed-distance
assignment for cross-block hand-resident values searches
distances 0..15 without capping at reach, so below
reach=8 it emits distances the encoder then rejects
("source distance >= reach limit", fatal, no fallback).
The sweep therefore fixes mailbox=8 for reach ≥ 8
(mailbox 32→8 priced exactly 0 in §13, re-verified here:
mb8/mb4/mb2/mb1 controls are all exactly the endpoint on
every program), and mailbox=reach below that.

Δ total cycles vs endpoint (ideal/dynamic in text):

| reach | CM | DH | corpus |
|---|---:|---:|---:|
| 128 (endpoint) | 0 | 0 | 0 |
| 64 | 0 | 0 | 0 |
| 32 | 0 | 0 | 0 |
| 24 | 0 | 0 | 0 |
| 16 | **+3.38%** | **+3.66%** | **+2.47%** |
| 8 | +3.38% | +3.66% | +2.47% |
| 4 | compile-fail | compile-fail | abi compile-fail; rest = reach8 point |
| 2, 1 | compile-fail | compile-fail | compile-fail (all) |

The step is between 24 and 16, and 16→8 is free. It is
not a distance price. Endpoint distance utilisation:
hand sources max distance 7 (the mailbox slot; free-hand
max 2, mean 0.068, 93.2% at distance 0 on CM; DH free
max 1, mean 0.027), remote max 1, result-window max 4
(CM) / 6 (DH). At reach=16 the emitted distances are
unchanged (max 7, free max 2), dynamic instructions move
by +117 CM / −50 DH, and partition statistics are
identical (segments multi/declined, cut, lane loads).
What changes is schedule order. The scheduler orders
candidates by expiry slack `reachMax − age`, but only
treats slack ≤ 16 as urgent (above that, level/height
order). At reach ≥ 24 urgency almost never fires; at
reach=16, reachMax=15, every hand-resident value is
permanently "urgent" and the ordering degenerates to
expiry-first. The cost lands in width, not dataflow:
CM ideal +0.22% while fiber-head +21,738, FU contention
+11,376 and remote latency +9,302 stall cycles appear;
DH ideal actually *improves* 30.3% (load-L1 chain
−22,400, descriptor phase −5,600 — expiry-first happens
to shorten its chains) while fetch-width +32,800 and
fiber-head +21,697 make total cycles worse. Corpus
shows the same shape (ideal −3.67%, total +2.47%,
dynamic −1.62%). This is the §7.5 honesty trap in pure
form: the measured "reach price" below 24 prices a
scheduler threshold constant, not the encoding. A
reach-aware urgency threshold (scale the 16 with
reachMax, or order by age directly) would be expected
to return reach=16/8 to ≈endpoint, since no emitted
distance exceeds 7 anywhere.

Hands × reach at low reach (substitution check): the
reach step stacks additively on the hands price rather
than substituting. CM hands=16 is +4.24% (reproducing
§13), hands=16 × reach=32 is exactly hands=16,
hands=16 × reach=16/8 is +7.99%/+7.98% (≈ hands price +
reach step, dynamic +7.11% unchanged from hands alone);
DH +3.72%, corpus +3.16%. Below reach=8 the same
compile floor applies at hands=16. So at measured
scale there is no hands↔reach substitution to price:
hands buy agreement (§13.3), reach below 24 buys a
scheduler artifact, and neither trades against the
other.

Encoding implication: reach=32 (5 distance bits) is
already past the knee — 24 is exactly free, and the
16/8 step is compiler-fixable, not architectural.
Nothing here argues for reach above 32, and a future
reach=16 encoding (4 bits) is not ruled out by this
data; it is ruled out only by the current scheduler
threshold and the agreed-distance cap bug, both
allocator-side. Fixing those two is the prerequisite
for pricing reach below 8 at all.

### 15.2 Fiber cliff: one segment, one checker failure

Reproduced: fibers=32 is exactly the endpoint on every
program; fibers=16 is CM +22.81% cycles / +29.85%
ideal / +17.95% dynamic, DH and corpus ≈0. The added
dynamic instructions are entirely in one function:
`core_state_transition` grows 299,896 → 575,288 dynamic
instructions (+275,392, the whole delta), as RI48
+198,272, LDOPX +53,728, STOPX +30,560, SETF −7,252.
That is memory-home expansion traffic (slot load/store
address arithmetic + descriptors), not false-chain
serialisation, relays (+0), PADs (+0) or republishes
(−20). Static instruction count barely moves; the
segment that falls back is hot.

Mechanism, in order:

1. **Colour demand is not DAG width.** Chain formation
   is greedy critical-path path cover; colouring is
   interval colouring in chain-dependency topological
   order, where a chain whose tail value is live-out or
   exit-used holds its colour to segment end. Raw
   interval overlap (head..tail) maxes at 6 on CM and
   9 on DH — no segment needs more than 6 colours for
   its chains as intervals. With the live-out hold,
   demand exceeds 16 in exactly four CM segments:
   `number` seg0 (31), `core_list_init` seg0 (22),
   `core_state_transition` seg0 (20), `ee_printf`
   seg105 (19, split across lanes, no false chains).
   The CST entry segment is 17 singleton constant
   chains (rematerialisable, live-out cross-block
   values) plus a short tail chain: its DAG width is
   ~1, but each singleton export holds a colour to
   segment end, so demand is 20.
2. **False chaining absorbs most of it.** When the
   budget is exhausted the allocator reuses the
   earliest-ending colour and serialises the new chain
   behind the previous one (`chainColourFree`). At
   fibers=16 that fires 21 times (number 15,
   core_list_init 6) with no measurable cost — those
   functions are cold, and DH/corpus show the same
   absorption (DH exact endpoint at 16 and at 8).
3. **CST breaks the checker instead.** At fibers=16
   (and 17) CST records checker_failed=2: the emitted
   segment fails the distance/agreement re-walk,
   escalation homes cross-block values (value_fallback
   +1), retries, fails again, and falls back the whole
   block to memory-home expansion (block_fallback +1,
   agreements 438→36, descriptors 59→134 in that
   function, contract mode_none 17→0). The threshold
   is exact: fibers=18 compiles CST with 2 false
   chains, no checker failure, and CM total is
   1,063,944 cycles — 0.45% *better* than endpoint;
   fibers=17 is the full cliff (1,312,533, ≈fibers=16).
   Three or more false-chain reuses in that segment is
   where the checker/scheduler path breaks. Fibers=8
   adds one more checker-failed block
   (`core_init_matrix`, cold) and 50 false chains, for
   only +0.74pt over fibers=16 — the cliff is the one
   hot fallback, everything below it is nearly free.

Ideal vs width split at fibers=16: ideal +151,618
(load-L1 chain +80,448, int chain +51,058, descriptor
phase +20,112 — the memory-home round trips are on the
critical path), total +243,820, the remainder width
(fiber-head +60,490, fetch +17,955, dispatch +17,175).
Both terms trace to the same fallback block.

Verdict: **compiler, not architecture.** A 16-fiber
encoding does not need 32 colours for CM-class code:
true interval demand is ≤6, the 20-colour demand is
singleton exports holding colours past their export
write, and the false-chain mechanism already absorbs
reuse everywhere except one checker path. Any of (a)
releasing a colour once its tail export is written,
(b) not colour-holding singleton rematerialisable
exports, or (c) fixing the false-chain checker failure
at ≥3 reuses in a segment, would be expected to move
fibers=16 to ≈fibers=18's number (≈endpoint). Until
one lands, §14.4's "keep 32 fibers" stands as a
statement about this allocator, not about the
encoding: 5 fiber bits are load-bearing today, 4 bits
are unpriced, not disproven. Recorded as allocator
defects alongside the fibers ≤2 miscompile (§14.1):
false-chain checker failure, agreed-distance reach
cap (§15.1), scheduler urgency threshold (§15.1).

## 16. Allocator fixes and re-sweep

User-ordered follow-up (2026-12-28): implement the section 15
allocator fixes, measure each, re-sweep fibers and reach, and
price a combined candidate point. Same method and profiles as
section 13-15 (endpoint profile, private benchmarks numbers
only, stdout normalised for ticks/pointer). Endpoint reference
moved with the fixes (below), so deltas are against the new
endpoint unless stated.

### 16.1 Per-fix effect (fibers=16, CoreMark/Dhrystone)

Fix 1, release colour after tail export: colouring held a
chain's colour to segment end whenever its tail was live-out
or exit-used. It now holds only when the tail stays
fiber-resident; a tail exporting to a hand (cross-fiber
consumer, agreed hand residence, non-zero-lane join -- the
assignHands NeedsExport predicate) releases at the tail node.
First form regressed the endpoint itself (CM 1,084,285,
+1.46% against section 15): first-fit colour choice reused
released colours and serialised chains behind PrevOnColour
edges under an ample budget. Preferring never-used colours
over released ones restored parallelism. With that, fix 1
alone: endpoint CM 1,029,792 / ideal 439,163 (section 15
endpoint 1,068,724 / 507,963: -3.64% cycles, -13.5% ideal --
the hold was taxing every configuration, not only fibers=16),
DH 402,720 / 73,536 (section 15: 417,612 / 93,199).
fibers=16 CM 1,030,818 (+0.10% against the fix-1 endpoint,
was +22.81%), DH +0.05%, corpus identical to endpoint. The
cliff is gone with fix 1 alone; checker_failed=0,
false_chains=0, agreements identical to endpoint.

Fix 2, singleton rematerialisable exports colour last:
colouring order defers singleton remat live-out chains behind
real chains in the topological ready set. Measured slightly
negative at the points priced: endpoint CM 1,032,304
(+0.24% against fix 1), fibers=16 CM 1,035,211 (+0.28%
against the fix-2 endpoint), DH +0.09%/+0.07%. Retained as
pressure insurance for scarcer budgets; the measured cost is
recorded here and reverting it is a priced option (+0.24% CM
at endpoint/fibers=16), not yet taken.

Fix 3, false-chain checker + graceful fallback: a chain tail
read at exit establishment whose colour a later chain reuses
is force-exported to a hand in assignHands, so reuse cannot
clobber the fiber register before establishment reads it (the
section 15.2 checker failure at >=3 reuses); chainColourFree
gains the matching safety gate. Escalation homes cross-block
values in stages (produced-in/exiting segment first, then
remaining touching values) before whole-block fallback.
Measured inert at endpoint/fibers=16 (identical cycles to
fix 2, as expected: no false chains there), and no checker
failure at fibers=8 (4 false chains CM) or fibers=4 (25).

Reach fixes (section 15.1): agreed-distance assignment caps
its search at min(15, reachMax) instead of 0..15 uncapped
(no slot homes the value); scheduler urgency threshold
scales as min(16, max(1, reachMax/2)) in experimental mode
(current encoding keeps 16 exactly). Reach 16 and 8 now
measure exactly the endpoint (below), confirming the
section 15 step was the threshold constant.

### 16.2 Re-sweep: fibers 32/16/8/4/2, reach 32/16/8/4

Delta total cycles against the new endpoint (CM 1,032,304 /
ideal 442,225; DH 403,073 / 74,732; corpus 86,693 / 6,850):

| point | CM | DH | corpus |
|---|---:|---:|---:|
| fibers=32 | 0 | 0 | 0 |
| fibers=16 | +0.28% | +0.07% | -0.04% |
| fibers=8 | +0.44% | +0.25% | -0.13% |
| fibers=4 | +11.87% | +0.11% | +0.12% |
| fibers=2 | +35.98% | +24.22% | +2.36% |
| reach=32 | 0 | 0 | 0 |
| reach=16 | 0 | 0 | 0 |
| reach=8 | -0.01% | 0 | 0 |
| reach=4 | compile-fail | compile-fail | abi compile-fail |

Fibers: 16 is now free (4 fiber bits priced, not disproven),
8 nearly free, 4 is the new cliff on CM (block_fallback=5,
dynamic +6.4%), 2 degrades steeply but terminates and
validates -- the section 14.1 fibers<=2 miscompile no longer
reproduces at 2 on these programs. Reach: 16 (4 distance
bits) and 8 are exactly free. Reach=4 still compile-fails,
now diagnosed as an ABI floor, not the agreed-distance bug:
mailbox capture distance is the ABI slot index (0..7), so
reach must exceed 7 with the current mailbox ABI; emission
fatals with "source distance >= reach limit" instead of a
clean diagnostic or fallback (recorded defect).

### 16.3 Combined candidate point

fibers=16, reach=16, hands=24, remotehands=12 (remote
readable through h12), mailbox=8, endpoint otherwise:
CM 1,043,794 (+1.11% against endpoint), DH 403,309
(+0.06%), corpus 87,163 (+0.54%). Against the current
encoding at 2 lanes on the base profile (CM 1,130,718,
DH 407,983, corpus 88,601): candidate is -7.69% CM,
-1.15% DH, -1.62% corpus. The candidate keeps nearly all of
the endpoint gain at 4 fiber bits, 4 distance bits, 24
hands, and remote-through-h12; the residual +1.11% CM is
mostly the hands/remote terms priced in section 13-14.

### 16.4 Regression and gates

Clean-room regression in llvm/tests/run_alloc_tests.sh:
24 singleton argument-offset exports live-out to a use block;
at experimental fibers=16 it asserts checker_failed=0 and
block_fallback=0 (the section 15.2 cliff shape), plus
current-encoding allocated/baseline runs. Gates: see commit
message; all suites green including corruption tests.

Remaining defects: reach<8 emission fatal (ABI capture
floor, no graceful diagnostic); a pre-existing allocator
miscompile found by the first regression shape (ptrtoint of
globals live-out across blocks, allocated exit 1 at n>=4,
baseline correct, reproduces without the section 16 fixes;
checker passes, so it is an emission/agreement bug outside
this sweep's scope); fix 2 measured -0.24% CM
retained pending a scarcer-budget ablation; fibers=4 CM
cliff is block fallback under real colour pressure
(demand >4), not diagnosed further here.

## 17. Lanes sweep at the candidate point

User-ordered (2026-12-28): sweep lanes 1/2/4/8 at the
section 16.3 candidate sweet point, FU per lane as-is, no
acceptance-gate fix (diagnose only). Candidate limits
`fibers=16,reach=16,hands=24,remotehands=12,mailbox=8`,
endpoint otherwise (lanes limit 8; `-dagger-alloc-lanes`
swept). Per-lane resources are fixed at every lane count:
hands 24/lane, fibers 16/lane, reach 16, head width 2/lane,
FU int2/fp1/br1/mem2/sys1 per lane. Global resources do not
scale: fetch 4 insn/cycle (endpoint profile byte cap),
dispatch 4/cycle, commit 4/cycle, ROB 192, LSQ/cache/MSHR
at endpoint profile values. Total FU/head capacity therefore
scales linearly with lanes while the front end stays 4-wide;
lane deltas below include that FU scaling. Same method as
sections 13-16: corpus (6 C programs) + private
CoreMark/Dhrystone scratch, numbers only, Sail validated
(contract checking on, normalised stdout identical across
lane counts, CoreMark CRCs validated), trace replay on the
endpoint profile; current encoding at 2 lanes on the base
profile for the vs-current delta. Reproduction: corpus
candidate 87,163 and Dhrystone candidate 403,309 / current
407,983 match section 16 exactly; CoreMark candidate
1,043,521 / current 1,130,394 are 0.03% below section 16
(harness runtime-flag difference, internal to this sweep).

### 17.1 Cycles / ideal / dynamic instructions

Delta vs 2-lane candidate; vs-current is cycles vs current
encoding 2-lane.

| program | lanes | cycles | vs 2L | vs current | ideal | vs 2L | dyn insns | vs 2L |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| corpus | 1 | 87,429 | +0.31% | -1.32% | 7,079 | +3.42% | 121,565 | -0.10% |
| corpus | 2 | 87,163 | 0 | -1.62% | 6,845 | 0 | 121,689 | 0 |
| corpus | 4 | 87,429 | +0.31% | -1.32% | 7,079 | +3.42% | 121,565 | -0.10% |
| corpus | 8 | 87,429 | +0.31% | -1.32% | 7,079 | +3.42% | 121,565 | -0.10% |
| CoreMark | 1 | 1,088,751 | +4.33% | -3.68% | 446,981 | +0.43% | 1,540,339 | -0.14% |
| CoreMark | 2 | 1,043,521 | 0 | -7.69% | 445,051 | 0 | 1,542,436 | 0 |
| CoreMark | 4 | 1,088,198 | +4.28% | -3.73% | 446,827 | +0.40% | 1,541,022 | -0.09% |
| CoreMark | 8 | 1,088,751 | +4.33% | -3.68% | 446,981 | +0.43% | 1,540,339 | -0.14% |
| Dhrystone | 1 | 419,412 | +3.99% | +2.80% | 82,564 | +5.67% | 658,142 | -0.02% |
| Dhrystone | 2 | 403,309 | 0 | -1.15% | 78,134 | 0 | 658,286 | 0 |
| Dhrystone | 4 | 419,798 | +4.09% | +2.90% | 82,564 | +5.67% | 658,141 | -0.02% |
| Dhrystone | 8 | 419,412 | +3.99% | +2.80% | 82,564 | +5.67% | 658,142 | -0.02% |

2 lanes is the measured optimum at the candidate point.
4/8 lanes collapse to the 1-lane result (corpus and
Dhrystone exactly or within 0.1%, CoreMark 4L -0.05% vs
1L): the sweep measures the acceptance gate at K>=4, not
lane benefit. The 1->2 lane gain is structural width, not
dataflow: ideal moves only +0.43% (CoreMark) / +5.67%
(Dhrystone) at 1 lane while cycles move +4.33% / +3.99%;
dynamic instructions rise slightly at 2 lanes (+0.14% /
+0.02%, export/remote traffic). Stall movement 1L->2L
CoreMark: dispatch_width 304,420 -> 276,102, fu_contention
34,960 -> 15,851, branch_mispredict 43,811 -> 35,329,
fiber_head_width worsens 78,221 -> 92,568 (heads spread
over lanes but total head issues rise); Dhrystone:
fetch_width 85,517 -> 74,960, fu_contention 32,089 ->
14,589, remote_latency 0 -> 15,610 appears. Dispatch/fetch
remain the top drains at every lane count: they are global
4-wide and lanes do not relieve them.

### 17.2 Acceptance, balance, cut, remote

Eligible = segments reaching the partition gate
(chains>=2, live nodes>=8); uptake = accepted/eligible.
Stats over corpus+runtime TUs (corpus) and benchmark TUs
(private, numbers only). Cut/segment and imbalance are
activity-weighted means over accepted segments; load shares
are slack-weighted accepted-segment load (lane0/lane1/
lanes>=2); dyn shares are dynamic instructions by lane.

| program | lanes | elig | accepted | uptake | declined | cut/seg | imbalance | load shares | dyn shares | remote/dyn |
|---|---:|---:|---:|---:|---:|---:|---:|---|---|---:|
| corpus | 2 | 70 | 20 | 28.6% | 50 | 4.29 | 1.04 | 51/49/0 | 99.1/0.9 | 0.0037 |
| corpus | 4 | 70 | 0 | 0% | 70 | - | - | - | 100/0 | 0 |
| corpus | 8 | 70 | 0 | 0% | 70 | - | - | - | 100/0 | 0 |
| CoreMark | 2 | 286 | 124 | 43.4% | 162 | 6.46 | 1.10 | 51/49/0 | 85.4/14.6 | 0.0262 |
| CoreMark | 4 | 286 | 7 | 2.4% | 279 | 12.94 | 1.20 | 29/30/42 | 99.5/0.2/0.3/0.0 | 0.0012 |
| CoreMark | 8 | 287 | 0 | 0% | 287 | - | - | - | 100/0 | 0 |
| Dhrystone | 2 | 93 | 27 | 29.0% | 66 | 4.77 | 1.06 | 50/50/0 | 96.2/3.8 | 0.0125 |
| Dhrystone | 4 | 94 | 2 | 2.1% | 92 | 10.50 | 1.25 | 29/31/40 | 100/0/0/0 | 0.0000 |
| Dhrystone | 8 | 94 | 0 | 0% | 94 | - | - | - | 100/0 | 0 |

At 1 lane the gate is not entered (eligible 0 by
construction). Accepted 2-lane segments balance well
(load 51/49, imbalance 1.04-1.10) but dynamic lane-1 share
is far smaller (CoreMark 14.6%, Dhrystone 3.8%, corpus
0.9%): accepted segments are a minority of dynamic work
and lane 0 carries all pinned/declined code. The few
4-lane accepted segments balance across lanes (29/30/42)
at double the cut per segment, but cover ~0.5% of dynamic
instructions.

### 17.3 Gate collapse vs true lane benefit

Decline-reason split (new stats-only counters
`decline_noofflane/infeasible/makespan/imbalance`, primary
reason in gate order; no acceptance change, multi/declined
identical to the sweep): the imbalance term
`Max/Mean(K) <= 1.4` is the collapse mechanism. It caps
the heaviest lane at 70% of segment load at K=2, 35% at
K=4, 17.5% at K=8, pinned lane-0 load included.

| program | lanes | declined | no-offlane | infeasible | makespan | imbalance-only |
|---|---:|---:|---:|---:|---:|---:|
| corpus | 2 | 50 | 45 | 0 | 0 | 5 |
| corpus | 4 | 70 | 45 | 0 | 0 | 25 |
| corpus | 8 | 70 | 44 | 0 | 0 | 26 |
| CoreMark | 2 | 162 | 132 | 0 | 14 | 16 |
| CoreMark | 4 | 279 | 132 | 0 | 14 | 133 |
| CoreMark | 8 | 287 | 132 | 0 | 10 | 145 |
| Dhrystone | 2 | 66 | 49 | 0 | 11 | 6 |
| Dhrystone | 4 | 92 | 49 | 0 | 12 | 31 |
| Dhrystone | 8 | 94 | 51 | 0 | 10 | 33 |

Imbalance-only declines pass feasibility and the makespan
proxy (`Max+Cut <= 0.85*Total`); they fail only the
unrescaled imbalance cap. Removing/rescaling that term
alone would raise uptake to at most (accepted +
imbalance-only)/eligible: CoreMark 49.0% at 4L and 50.5%
at 8L (vs 43.4% at 2L), Dhrystone 35.1% at both, corpus
35.7%/37.1% (vs 28.6%). The second limiter is
no-offlane (partitioner objective places nothing off lane
0; constant across K, e.g. 132 CoreMark segments): gate
fix alone does not make those segments multi-lane.

True 4/8-lane benefit is therefore unmeasured by this
sweep. Estimate only, labelled as such: scale the measured
1->2 lane cycle saving by (1-1/K) (saving fraction 0.5 at
K=2, 0.75 at K=4, 0.875 at K=8), i.e. 4L saving = 1.5x and
8L saving = 1.75x the 2L saving against 1L. That gives
CoreMark ~1,020,906 at 4L (-2.17% vs 2L) and ~1,009,598
at 8L (-3.25%), Dhrystone ~395,258 (-2.00%) and ~391,232
(-2.99%), corpus ~87,030 (-0.15%) and ~86,964 (-0.23%).
This is an upper-bound-shaped extrapolation, not a
measurement: it assumes gate-fixed uptake at the
imbalance-only ceiling, partition quality holding at
double cut per segment, and it ignores the fixed 4-wide
fetch/dispatch/commit front end, which is already the top
stall drain at 2 lanes and caps how much per-lane FU/head
scaling can return. DAG width also bounds it: corpus width
median 2 / p90 5 (section 6.1 measurement), so most
segments cannot fill 4 lanes regardless of the gate.
Pricing 4/8 lanes honestly needs the section 6.4 gate fix
(rescale imbalance with K, exclude pinned lane-0 from the
cap) plus a wider-DAG workload; until then 2 lanes remains
the default and the candidate point is a 2-lane point.

## 18. Why 2 lanes execute more instructions than 1

User-ordered (2026-12-28): analyse the 2-lane dynamic
instruction increase and whether ISA or compiler can
reduce it. Method: section 17 traces (candidate
`fibers=16,reach=16,hands=24,remotehands=12,mailbox=8`,
1L vs 2L; current encoding 2L) plus new Sail traces for
current-encoding 1L and candidate-with-any-hand-remote
(`remotehands=28`, "any2") on the private benchmarks
(numbers only, CRCs/final values validated, contract
checking on), allocator stats per TU, and dynamic counts
by mnemonic/function from trace PC + disassembly. Copies
are `addi` with immediate 0, split by whether the source
operand is remote (trace source kind). One harness
artifact is corrected for: the new CoreMark builds carry
a 4-character shorter compiler-flags string, worth 549
printf instructions; corrected totals are quoted where it
matters (it does not touch any kernel function).

### 18.1 The increase, decomposed

Candidate point, 2L minus 1L dynamic instructions:

| program | total | copy, remote src | copy, local src | setf | pad/descriptor/other |
|---|---:|---:|---:|---:|---:|
| CoreMark | +2,097 (+0.14%) | +1,852 | +319 | -74 | 0 |
| Dhrystone | +144 (+0.02%) | +471 | -283 | -44 | 0 |
| corpus | +124 (+0.10%) | (in addi +11) | | +113 | 0 |

Everything else is exactly unchanged: descriptors,
PAD equalisation, mailbox publish/capture, branch,
memory-home traffic and all arithmetic execute identical
counts at 1 and 2 lanes. The whole increase is copies,
partly offset by fewer SETF cursor moves (partitioned
segments need fewer absolute cursor re-bases). Static
instruction count actually *falls* at 2 lanes (CoreMark
-19, Dhrystone -9 in the full ELF): the added copies sit
in hot loops, the saved SETFs in cold code. Per function
(CoreMark): `matrix_test` +1,620 all local-source copies;
`core_init_state` +623 (445 local, 178 remote);
`core_bench_list` +194; `calc_func` -492 (remote copies
+508 replace 948 local copies and 52 SETFs — partition
can also *remove* copies). Dhrystone: `printf` +253,
`main` -109. Corpus is the exception shape: +113 SETF
(one static SETF in a hot loop) and only +11 copies.

Allocator stats (static, benchmark TUs) name the
mechanism. A planned cross-lane export is free: the
producer writes fiber+hand in one instruction (DUAL
destination), and the consumer remote-reads the hand —
that is the 326 static remote reads (CoreMark) costing
zero extra instructions. Extra instructions appear only
as *relays*: a copy inserted when the value was not
exported to a hand the consumer can read. Candidate 2L
vs 1L: relays 0 -> 20 static (fork-exports 16, imports
5), exports +14, republishes -3, SETFs -37. The 20
static relays execute 2,171 times: 1,852 read a remote
source (import copy into the consuming lane), 319 net
local-source (fork-export copy into producer-lane hand 0
or a remote-readable hand, minus local copies partition
eliminated elsewhere). Why relays exist at
`remotehands=12`: a value whose agreed/export hand is
above h12, or a capture value that cannot export into
the mailbox without shifting pending capture slots,
must be copied to a remote-readable hand at first
cross-lane use. `matrix_test` is the pure case: 3 static
relays, 1,620 dynamic local copies, agreements 149 ->
147.

Current encoding, 2L minus 1L, is the same mechanism
without the candidate's reliefs: CoreMark +37,578
corrected (+2.29%; raw +38,127), of which local-source
copies +37,297, remote-source copies +744, PAD +324,
SETF -99. `matrix_test` alone is +31,788 (local copies
+31,464, PAD +324); static relays 0 -> 92, fork-exports
91, hand-0 exports 186, republishes +33. Dhrystone
current: +6,575 (+1.00%), local copies +6,218, remote
copies +436, SETF -77. Hand-0-only remote forces every
cross-lane value through a hand-0 export or fork relay,
and hand-0 ring pressure then forces republishes/PADs;
that is the +2.3% the candidate encoding already removed
(section 13.2 priced hand-0-only at +2.39% dynamic).

### 18.2 Inherent, compiler artifact, or ISA restriction

- **Inherent to partition: almost nothing.** A cross-lane
  value must materialise in a hand the consumer can read,
  but with DUAL destination that write rides the producer
  instruction, and the consumer remote-reads it directly.
  40,373 dynamic remote-source operands on CoreMark 2L
  cost zero extra instructions. The inherent floor is
  therefore ~0 added instructions; everything measured
  above is restriction or compiler.
- **ISA restriction (`remotehands=12`): the bulk.**
  any2 (`remotehands=28`, otherwise candidate) removes
  all 16 fork-exports (relays 20 -> 6 static) and
  executes 2,476 fewer dynamic instructions than cand2
  corrected (local copies -2,569 raw, `matrix_test`
  -1,620 and `core_init_state` -623 exactly their
  candidate increases), landing 379 *below* cand1.
  Dhrystone any2 removes 124 of the 144 added
  instructions (86%). So full any-hand remote does not
  merely recover the 2-lane increase, it overshoots:
  partition plus any-hand is instruction-negative vs
  1 lane. Timing replay: CoreMark any2 1,036,865 cycles
  raw (-0.64% vs cand2; ~-0.59% after the printf
  correction), Dhrystone 403,372 vs 403,309 (+0.02%,
  flat — 124 instructions is below its width noise).
  This is the section 14 remote-hands curve read at the
  instruction level: through-h12 left +0.44% cycles,
  and the residue is precisely these relays.
- **Compiler artifact: the remainder, and the choice to
  pay.** 6 static relays survive any-hand (imports of
  capture/agreed values whose residence was fixed before
  partition); corpus +113 SETF is cursor placement in
  accepted segments. The partition objective also does
  not charge relays at dynamic weight: `matrix_test`
  accepted segments whose 3 relays execute 1,620 times
  for a makespan gain the gate estimated statically.
  A partition that priced dynamic relay copies against
  parallelism gain would decline or re-place those
  segments; the cycle cost of the copies is small
  (2,097 instructions at 4-wide dispatch is ~0.05% of
  CoreMark cycles if perfectly packed, more where they
  serialise on hand-0) but it is not zero, and at
  current encoding it was the whole 2-lane loss.

### 18.3 Ranked reductions

1. **ISA: remote any-hand (or remotehands beyond 12).**
   Measured, not estimated: -2,476 dynamic instructions
   CoreMark (-0.16%), -124 Dhrystone, ~-0.6% CoreMark
   cycles, and it deletes the fork-export mechanism
   entirely. Cost is encoding bits for the remote hand
   field (section 14: through h19 already buys all but
   0.10% of cycles; the instruction residue concentrates
   in hands h13-h19 exports). This is the same
   recommendation as section 13.5, now with the
   mechanism named.
2. **Compiler: charge relays dynamically in the partition
   gate/objective.** Estimate: declining or re-placing
   the `matrix_test`/`core_init_state` segments recovers
   up to ~2,243 of 2,097 net added instructions (the
   rest is offset by copy savings elsewhere), at some
   makespan cost the current gate cannot see. Needs
   activity weights per segment (the cut is already
   activity-weighted; relay count is not).
3. **Compiler: export capture/agreed values to
   remote-readable hands at assignment time** instead of
   fork-relaying at first cross-lane use, where mailbox
   slot ordering permits (the capture exception exists
   because hand-0 writes shift pending captures; a
   non-hand-0 remote-readable hand does not). Bounded by
   the 6 surviving any-hand relays plus, at
   remotehands=12, the fork-exports whose value could
   have been assigned a low hand initially — overlaps
   option 1, worth less if any-hand lands.
4. **ISA: remote write.** Still priced ~0 (section 13.4:
   placement equivalence; bound is remote-latency stall
   0.19% CoreMark). It would not remove relays — the
   copy exists because of *which hand*, not which lane
   writes it. Not recommended for this problem.
5. **Wider mailbox / dest-free:** measured 0 in
   section 13.2 and unchanged here (publish/capture
   counts identical 1L vs 2L). No effect on the increase.

Net: at the candidate point the 2-lane instruction
increase is already only +0.14%/+0.02% and is not
inherent — it is the remotehands=12 restriction
(measured recoverable in full, with overshoot, by
any-hand) plus a partition objective that does not
charge dynamic relay copies. Under current encoding
the same mechanism is +2.29% and is what made 2 lanes
lose in the original MVP measurement.

## 19. Compiler recovery first, then the ISA re-check

User-ordered (2026-12-28): implement the section 18.3 compiler
items 2-3 first, measure each separately and combined at the
candidate point and under the current encoding, then re-sweep
remote-readable hands with the optimized compiler and re-price
candidate vs endpoint vs current. Same method as sections
16-18: corpus (6 C programs) + private CoreMark/Dhrystone
scratch, numbers only, Sail with contract checking, normalised
stdout identical (CoreMark CRCs validated; Dhrystone differs
only in the printed pointer), trace replay on the endpoint
profile for candidate/endpoint and the base profile for the
current encoding. One harness correction against section 17:
the CoreMark compiler-flags string is fixed at `-O2` for every
variant, so the baseline candidate CoreMark is 1,541,392
dynamic instructions / 1,043,005 cycles / 444,991 ideal
(section 17: 1,542,436 / 1,043,521 / 445,051, the difference
being printf of the longer flags string); corpus and
Dhrystone baselines reproduce sections 16-17 exactly. Each
optimization is a bisection flag in the contract/streams
pattern (`-dagger-alloc-relay-charge`,
`-dagger-alloc-remote-agreed`, `-dagger-alloc-fork-remote-hand`),
so baseline/opt1/opt2/both are one binary.

### 19.1 Relay charge in the partition objective/gate (item 2)

The partitioner now predicts relay copies under a candidate
assignment and charges them in both the FM objective and the
acceptance gate (`Max + Cut + Relay <= 0.85 * Total`). A fork
copy is predicted when a value whose lane-0 residence is not
remote-readable (agreed/entry hand above the remote set, or a
capture value when no remote-readable free hand exists, since
capture cannot export into the mailbox) is consumed cross-lane
from a lane-0 producer; an import copy when every consumer
sits on one other lane, at least two of them, with no lane-0
join remaining (the scheduler import-once shape).
Rematerialisable values are not charged. The charge is
dynamically weighted: weight 1.0 per fork copy, 0.5 per
import copy (it replaces at least two remote reads), scaled
by `1 + min(loop depth, 2)` because a hot relay copy executes
per iteration and consumes the global fetch/dispatch width
the makespan proxy does not price (section 17: dispatch/fetch
are the top drains at 2 lanes). Prediction is exact for
forks at the baseline points (candidate CoreMark predicted
16 = actual fork-exports 16; current 91 = 91) and partial
for imports (predicted 1 of 5 candidate CoreMark; expiry
imports are not predicted). In practice the declines happen
through objective re-placement, not the gate term:
`decline_relay` (would pass without the charge) is 0 at every
measured point, and objective-only charging is identical.

Measured alone (delta vs baseline; uptake = accepted/eligible):

| point | program | dyn | cycles | ideal | uptake |
|---|---|---:|---:|---:|---|
| candidate | corpus | 0 | 0 | 0 | 20/70 -> 20/70 |
| candidate | CoreMark | -356 | +404 (+0.04%) | -280 | 124/286 -> 123/285 |
| candidate | Dhrystone | -186 | -235 (-0.06%) | -12 | 27/93 -> 26/93 |
| current | corpus | -71 | -421 (-0.48%) | +4 | 19/70 -> 17/70 |
| current | CoreMark | -29,116 | -3,228 (-0.29%) | -13,523 | 111/278 -> 85/275 |
| current | Dhrystone | -6,649 | **+12,035 (+2.95%)** | +3,590 | 25/91 -> 22/90 |

Fork-exports fall candidate CoreMark 16 -> 11, current
91 -> 35. The search is two-seeded: greedy+FM under the
full objective can stick at the all-lane-0 local optimum
(the first chain move pays the fork charge in isolation;
the wide-DAG directed test split J 26 vs all-lane-0 J 42
was missed), so a second seed optimises cut+imbalance
only and FM-refines under the full objective, better
objective wins. That seed is what the directed alloc
gate now passes on. The Dhrystone current-encoding regression is the
recorded cost: its declined segments' parallelism gain is
real and the proxy undervalues it. Weight tuning (measured on the single-seed search) does
not separate the programs: weight 0.5/0.25 keeps the Dhrystone
regression (+11,952/+11,784 cycles) and turns CoreMark
current positive (+9,510/+11,789); a first-fork-free density
threshold preserves Dhrystone (-231 cycles) but gives back
most of the CoreMark gain (current +11,169 cycles alone).
Weight 1.0, no free forks is kept on aggregate cycles; the
threshold/weight flags remain for re-census.

### 19.2 Remote-readable agreed residence (item 3)

First form, blind: penalise every non-remote-readable agreed
hand. It removes all fork-exports (candidate CoreMark
16 -> 0) and loses: agreed writes concentrate on the nine
remote-readable free hands, establishment republishes rise
1,062 -> 1,358 static (pads 0 -> 78), corpus cycles +0.68%.
Rejected as measured.

Shipped form, demand-targeted: a cross-block value consumed
in a hot segment large enough to partition (loop depth >= 1,
live nodes >= 8, the gate eligibility floor) is demand;
demand values assign first in agreed assignment and take a
penalty for a non-remote-readable hand, the rest spread over
all free hands as before. The penalty is capacity-scaled
with the remote-readable free pool (64 at the candidate pool
of nine, proportionally less below; at remotehands=4 the
unscaled penalty concentrated agreed writes on three hands
and republishes rose to 1,364 static). Capture values
already export to a remote-readable free hand at assignment
(DUAL destination on the capture copy); a fork-export that
still fires now targets the quietest remote-readable
non-hand-0 hand instead of hand 0, so it does not shift
pending mailbox capture slots or age the hand-0 ring (the
copy is still paid; measured effect small). Demand ordering
alone (penalty 0) already removes part of the forks
(candidate CoreMark 16 -> 10) and is the whole effect under
the current encoding, where no free hand is remote-readable:
hot values simply take agreed slots first.

Measured alone:

| point | program | dyn | cycles | ideal | uptake |
|---|---|---:|---:|---:|---|
| candidate | corpus | +25 | +133 (+0.15%) | -23 | 20/70 -> 20/70 |
| candidate | CoreMark | -962 | -6,372 (-0.61%) | -3,705 | 124/286 -> 123/285 |
| candidate | Dhrystone | +10 | +55 (+0.01%) | -2 | 27/93 -> 27/93 |
| current | corpus | +82 | -139 (-0.16%) | -11 | 19/70 -> 19/70 |
| current | CoreMark | -63,607 | -24,005 (-2.12%) | -7,232 | 111/278 -> 111/278 |
| current | Dhrystone | +121 | +806 (+0.20%) | 0 | 25/91 -> 25/91 |

Candidate CoreMark fork-exports 16 -> 1, relays 20 -> 7
(imports 5 -> 7: fork copies become import copies once the
value is remote-readable), republishes 1,062 -> 1,107.
Corpus fork-exports 4 -> 0 with republishes 199 -> 174, yet
cycles +0.15%: the remaining corpus cost is placement, not
copies. One checker failure appears in CoreMark `main`
under demand ordering (also at the endpoint), recovered by
lane/block fallback with Sail output identical; recorded
below as a defect, not hidden in the numbers (its cost is
inside them).

### 19.3 Combined, keep/revert

| point | program | dyn | cycles | ideal | uptake |
|---|---|---:|---:|---:|---|
| candidate | corpus | +25 | +133 (+0.15%) | -23 | 20/70 |
| candidate | CoreMark | -962 | -6,372 (-0.61%) | -3,705 | 123/285 |
| candidate | Dhrystone | +10 | +55 (+0.01%) | -2 | 27/93 |
| current | corpus | +22 | -240 (-0.27%) | -38 | 17/70 |
| current | CoreMark | -92,413 | -28,637 (-2.53%) | -20,641 | 85/275 |
| current | Dhrystone | -6,528 | **+12,710 (+3.12%)** | +3,680 | 22/90 |

At the candidate point combined equals item 3 alone: once
agreed residence is remote-readable there is one fork copy
left and the relay charge has nothing to decline. The two
optimizations substitute, as section 7.4 warned. Both are
kept: aggregate cycles improve at both encodings
(candidate -6,184 over the three programs, current
-16,167), dynamic instructions fall everywhere except
corpus/Dhrystone candidate (+25/+10), and the one
regression, Dhrystone under the current encoding
(+3.12% cycles for -6,528 dynamic instructions), is the
relay charge declining segments whose gain the proxy
undervalues; the measured alternatives that preserve it
(weight 0.25-0.5, first-fork-free) cost more CoreMark
cycles than they save. That is a keep-with-recorded-cost
decision, revisitable if the gate proxy improves.

### 19.4 Remote-readable hands re-sweep, optimized compiler

Candidate limits otherwise (`fibers=16,reach=16,hands=24,
mailbox=8`, 2 lanes), both optimizations on. N is the
`remotehands` knob (first N of `0,1,2,4,5,6,7,8,9,10,11,12,
16..31`); hands=24 caps the readable set at h23, so N=24
and N=28 (all) are identical in every number.

| N | readable through | corpus cycles | CoreMark cycles | CoreMark dyn | CoreMark ideal | Dhrystone cycles | CM fork/uptake |
|---:|---|---:|---:|---:|---:|---:|---|
| 1 | h0 | 87,448 | 1,086,778 | 1,547,848 | 422,143 | 418,814 | 35, 85/273 |
| 4 | h4 | 87,586 | 1,083,027 | 1,556,141 | 461,374 | 402,983 | 22, 111/282 |
| 8 | h7 | 87,497 | 1,045,047 | 1,561,815 | 441,186 | 403,473 | 7, 119/284 |
| 12 | h12 | 87,296 | 1,036,633 | 1,540,430 | 441,286 | 403,364 | 1, 123/285 |
| 16 | h19 | 86,947 | 1,034,531 | 1,538,954 | 440,696 | 403,318 | 0, 123/285 |
| 19 | h22 | 87,026 | 1,033,555 | 1,539,803 | 440,696 | 403,318 | 0, 123/285 |
| 24 | h27 (all <=h23) | 87,013 | 1,037,908 | 1,539,942 | 440,729 | 403,318 | 0, 124/286 |
| 28 | h31 (all) | 87,013 | 1,037,908 | 1,539,942 | 440,729 | 403,318 | 0, 124/286 |

The residual price curve is flat from h12: through-h12
leaves +0.30% CoreMark cycles against the best point
(N=19, through h22), +0.31% corpus, Dhrystone flat; through
h19 leaves +0.09%. Any-hand (N=24/28) is *worse* than
through-h19 by 0.42% CoreMark cycles: with every hand
readable the demand penalty is inert and agreed assignment
spreads again, while the fork copies it was buying are
already zero at N=16. The steep part is unchanged in shape
from section 14.2 (h0/h4 leave ~+4.7% CoreMark, h7 +1.11%
against N=19) but the compiler has moved the knee: section
14.2 left +0.44% at through-h12 against any-hand at the
endpoint; now through-h12 is within noise of any-hand and
ahead of it. Remote restriction is no longer the bottleneck
at the candidate point; the remaining fork copy count is 1
static and relays are 7 (6 import/expiry class).

### 19.5 Candidate vs endpoint vs current, optimized compiler

2 lanes, both optimizations on; endpoint profile for
candidate/endpoint, base profile for current.

| point | corpus cycles | CoreMark cycles | CoreMark dyn | CoreMark ideal | Dhrystone cycles |
|---|---:|---:|---:|---:|---:|
| candidate (rh12) | 87,296 | 1,036,633 | 1,540,430 | 441,286 | 403,364 |
| endpoint | 87,057 | 1,028,838 | 1,532,790 | 440,336 | 403,203 |
| current | 88,361 | 1,101,248 | 1,587,418 | 511,929 | 420,693 |

Candidate is +0.76% CoreMark cycles against the endpoint
(section 16.3: +1.11% before the compiler work; endpoint
itself moved 1,031,488 -> 1,028,838 under demand ordering)
and -5.87% against the current encoding (section 16.3:
-7.69%, because the current encoding gained more from the
compiler: -2.53% CoreMark cycles combined). Dhrystone
candidate is +0.04% against endpoint and -4.12% against
current; corpus +0.27% / -1.21%.

Verdict on any-hand encoding bits: not worth it. The
section 18.3 item 1 measurement (-2,476 dynamic
instructions, ~-0.6% CoreMark cycles for any-hand at the
candidate) is now recovered by the compiler at through-h12
(-962 dynamic, -0.61% cycles, fork-exports 16 -> 1), and
the residual curve shows any-hand buying nothing further
(-0.42% against through-h19, i.e. a small loss). A remote
hand field covering through h12 (the section 14.4 subset
form) captures the measured value; through h19 is the
priced ceiling if the field is wider anyway. The remaining
candidate-to-endpoint gap (+0.76% CoreMark) is hands/fibers/
reach residue and placement, not remote readability.

### 19.6 Gates and remaining defects

All suites green on the shipped defaults: MC parity
(`run_parity.sh`), IR codegen allocated and baseline
(`run_codegen.sh` on/off, identical exit/output), C corpus
allocated and baseline (`run_c_tests.sh` on/off, identical
stdout), allocator directed tests (`run_alloc_tests.sh`,
ALL ALLOC TESTS PASS, including the distance/ordinal/
contract/lane/capture/stream corruption tests still
catching and the section 16 singleton-export regression),
experimental tests (`run_exp_tests.sh`: MC round-trip,
limit negatives, corpus endpoint/control differential),
and Sail (`make -C sail test` including checked-contract
pass/bad cases, `make -C sail test-exp`). The first alloc
run failed the wide-DAG signature under the single-seed
relay charge; the two-seed search in 19.1 is the fix and
the rerun passes.

Remaining defects: (1) Dhrystone current-encoding +3.12%
cycles from the relay charge (19.3, kept with cost
recorded); (2) one internal checker failure in CoreMark
`main` under demand ordering, at candidate and endpoint,
recovered by lane/block fallback, Sail output identical --
the assignment order exposes a checker/establishment
interaction not yet diagnosed; (3) import-copy prediction
is partial (expiry imports uncharged); (4) corpus candidate
+0.15% cycles under item 3 despite fork-exports 4 -> 0;
(5) reach<8 emission fatal and the ptrtoint-of-globals
allocator miscompile from section 16.4 are unchanged.
