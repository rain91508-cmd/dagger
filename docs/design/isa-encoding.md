# ISA Encoding — DAGGER Instruction Encoding Specification

Status: implementer's encoding specification, December 2026. This
note pins every encoding decision needed to build (a) an LLVM
MC-layer backend and (b) an ISA simulator: format layouts with
exact bit ranges, the opcode map, operand classes, and simulator
state/hooks. It is consistent with, and subordinate to,
`isa-outline.md`; mechanism rationale lives in the design notes
(`fiber-issue.md`, `clustered-lanes.md`, `lsq-hands.md`,
`pad-equalisation.md`, `prefetch-streams.md`) and is not
re-derived here. Where this note had to pin something the outline
left open, the pin is marked **[pin]**.

## 0. Conventions

- Bits are numbered [n−1:0], bit 0 = least significant. Parcel 0
  (bits [15:0]) sits at the lowest address; multi-parcel
  instructions are little-endian in memory.
- Length code = bits [1:0] of parcel 0: 00 = 16, 01 = 32,
  10 = 48, 11 = 64. All instructions are 2-byte aligned.
  One form is variable-length: LDESC (§5.5) is a 64-bit
  header followed by n 64-bit literal descriptor templates;
  its total length is 8 + 8n bytes and sequential fetch skips
  the literal block.
- PC-relative offsets (branches, calls) are signed and in units
  of parcels (2 bytes): target = PC + offset × 2, where PC is the
  byte address of the instruction itself.
- The opcode field starts at bit 2 in every format of every
  length class. Opcode widths vary per format (tables below);
  two formats (CALL32, RR3) occupy an aligned *pair* of values in
  the next-wider opcode field because one of their field bits
  overlaps it — stated where it occurs.
- Field order is canonical within a class: opcode, fiber,
  destination, src1, src2, src3, then the format tail
  (funct / immediate / offset) at the top. Within each
  (length class, fiber kind) group the fiber and destination
  fields sit at fixed bit positions:
  - 32-bit RR/RI: dst at [12:7]; delta anchored with its LSB at
    bit 13 (width 2 in both).
  - 48-bit RR/RI/FP and all 64-bit fiber-bearing forms: absolute
    fiber at [15:8], dst at [21:16]. **[corrected: at 64 bits
    the dst position holds only in LI64 — PFCONF and CALL.X
    carry no dst, and their [21:16] bits belong to the
    base/target source field.]**
  - 16-bit delta forms: delta at bit [7].
- Sources are ordered src1, then src2, then src3, upward from
  their anchor.
- Reserved bits are **MBZ** (must be zero). An instruction with a
  reserved bit set, or matching an illegal-encoding rule in §10,
  raises an illegal-instruction trap.
- Lane count is an implementation parameter (1–8; 8 is the
  encoding maximum). Any lane field — absolute fiber, SETF, or a
  remote operand's lane — naming a lane ≥ the implemented count
  is an illegal-instruction trap (§10). **[Ambiguity ruling 3,
  2026-12-22 — ambiguity-rulings.md.]**
- Source-operand context: a local source reads in its
  instruction's placement lane/fiber if fiber-bearing (delta
  forms: cursor + delta, BR.CMP included; absolute forms: the
  named fiber), otherwise in the fiber-select cursor's lane/fiber
  at the instruction's program point (BR32, JMP48, SYS64
  SETTLS/SETSP/SETLR). The `fib` special names that same fiber.
  Remote operands are context-free. **[Ambiguity ruling 5.]**
- "Fiber-bearing" instructions carry a fiber field (delta or
  absolute) and re-base the fiber-select cursor to their own
  fiber. Control forms at 32/64 bits (BR, CALL, CALL.X is
  fiber-bearing — see its table), descriptors, PAD, and SYS forms
  are fiber-less unless their table says otherwise.

## 1. Operand encodings

### 1.1 Full source operand (10 bits)

    [9]    locality
    [8:5]  hand | lane field (4)
    [4:0]  distance (5)

- locality = 0: `hand` (0–15) of the executing lane; `distance`
  counts back from that hand's RP (0 = most recent write).
- locality = 1: the low 3 bits of the hand|lane field are a lane
  id, the field's top bit is 0 (MBZ — §10); the operand reads that
  lane's hand 0 rotating window. Remote specials are illegal.
  Distance counts back from the producer lane's hand-0 write
  counter **as of the consuming instruction's program point**:
  hardware binds the absolute slot at dispatch and the scoreboard
  waits on that slot, so producer exports dispatched after the
  consumer cannot shift its meaning. There is no per-fiber anchor
  snapshot and no fork event in the ISA. **[Ambiguity ruling 1,
  user-confirmed 2026-12-22.]**
- Hand 0, distance 28–31, names the specials: 28 = LR, 29 = SP,
  30 = current fiber register, 31 = const 0. The special test is
  `hand == 0 && distance ≥ 28`, local operands only.
- Source operands naming hands 13–15 read the combined
  load-result window: combined distance = (hand − 13) × 32 +
  distance (0–95), counting result-allocating load descriptors
  since the target load's descriptor (isa-outline.md).
  Prefetch-only descriptors (kind = 3, §7.5) allocate no result
  slot and are not counted: the hand-13 phase-ordinal count
  (which includes non-reuse kind = 3 descriptors) and the
  load-result distance count diverge by exactly the kind = 3
  population between the two points counted over.

### 1.2 Short source operand (7 bits, RR32 only)

    [6:3]  hand (4)
    [2:0]  distance (3)

Local only: no locality bit, no remote form, and distance ≤ 7
cannot reach the hand-0 specials (28–31). The compiler places the
operand that needs specials, remote reach, or distance > 7 in
src1 (the full operand).

### 1.3 Destination field (6 bits, where present)

    [5:4]  mode
    [3:0]  payload

| Mode | Name | Semantics |
|---|---|---|
| 00 | FIBER | Fiber register only; payload is MBZ (nonzero illegal). |
| 01 | DUAL | Fiber register **and** next slot of hand `payload`. |
| 10 | HAND | Next slot of hand `payload` only; fiber register unchanged. |
| 11 | SPEC | Special destination; payload[1:0] = special index (distance − 28: 0 = LR, 1 = SP, 2 = fiber register, 3 = const 0), payload[3:2] MBZ. Only SP (index 1), and only from the stack-adjust class (§7.2), is legal. |

Destination writes to hands 13–15 (DUAL/HAND modes) are the
memory address/data phase writes of §7.5 — they are ordinary
destination writes whose hand number makes them phases. The FIBER
payload has no defined use in any v1 format and is MBZ under the
§0 reserved-bit rule. **[Ambiguity ruling 4.]**

### 1.4 Fiber fields

- **Delta** (1–3 bits, per format): new fiber = cursor fiber +
  delta (mod 32), in the cursor's lane. Deltas are forward only;
  a backward or cross-lane placement uses an absolute form or
  SETF. Delta 0 = the cursor's own fiber.
- **Absolute fiber** (8 bits): the fiber-select value itself —
  [7:5] = lane, [4:0] = fiber within the lane.
- Every fiber-bearing instruction re-bases the cursor to its own
  fiber (delta forms: cursor fiber += delta, lane unchanged).

### 1.5 Immediates

| Name | Width | Interpretation |
|---|---|---|
| imm5 (CHAIN) | 5 | Per funct (§7.1): sign-extended for CADD/CSUB, zero-extended for logic, shift amount for shifts. |
| imm7 (RI32) | 7 | Sign-extended for ADDI/SLTI/SLTIU/SELI; zero-extended for ANDI/ORI/XORI; shifts use imm7[5:0], imm7[6] MBZ. |
| imm16 (RI48) | 16 | Same rules as imm7, at 16 bits; shifts use imm16[5:0], imm16[15:6] MBZ. |
| imm26 (LI48) | 26 | Sign-extended to 64 bits. |
| imm42 (LI64) | 42 | Sign-extended to 64 bits. |
| offset9 (descriptor) | 9 | Signed byte offset, −256..+255 (§7.5). |

## 2. Format tables — 16-bit class (length code 00)

Opcode field: op5 at [6:2] for every 16-bit format **[pin: the
outline's 4-bit-opcode formats (SETF, PAD, LDOP/STOP) are carried
in the same 5-bit field; their spare bit is absorbed into the
opcode space]**.

### 2.1 SETF — set fiber-select cursor (fiber-less effect: it *is* the anchor)

| Bits | Field | Notes |
|---|---|---|
| [15] | rsv | MBZ |
| [14:7] | absfiber 8 | [14:12] lane, [11:7] fiber |
| [6:2] | op5 = 0x00 | |
| [1:0] | 00 | |

Sum: 1 + 8 + 5 + 2 = 16 ✓. Sets the cursor to absfiber; carries
no delta and does not itself belong to a fiber.

### 2.2 PAD — advance a hand's RP

| Bits | Field | Notes |
|---|---|---|
| [15:11] | n 5 | 0–31; n = 0 is a legal no-op |
| [10:7] | hand 4 | |
| [6:2] | op5 = 0x01 | |
| [1:0] | 00 | |

Sum: 5 + 4 + 5 + 2 = 16 ✓. Fiber-less; does not move the cursor.
PAD carries no lane field: for the per-lane hands 0–12 it
advances the hand of the fiber-select cursor's lane; the
global hands 13/14 are lane-independent. Hand 15 is illegal
(§10, item 18). Semantics per hand in §7.6 (O13, ruled —
§11).

### 2.3 LDOP16 / STOP16 — memory descriptors

The 32-bit descriptor forms (§3.5) share these field
*positions* in bits [15:7] (LDOP: size/mode/stream/kind;
STOP: size and class), but they are not bit-identical: the
opcode differs (LDOP 0x02 vs 0x1A; STOP 0x03 vs 0x1B), the
length code differs, and in STOP.X bits [13:12] are MBZ where
STOP16 carries the link (the extended link is in dep, §3.5).
**[corrected: an earlier draft claimed a bit-identical low
half; only the field positions above bit 6 are shared.]**

LDOP16:

| Bits | Field | Notes |
|---|---|---|
| [15:14] | size 2 | §7.5 size table |
| [13:12] | mode 2 | contract mode, §7.5 |
| [11:9] | stream 3 | 0 = no stream; 1–7 = stream id |
| [8:7] | kind 2 | §7.5 kind table |
| [6:2] | op5 = 0x02 | |
| [1:0] | 00 | |

STOP16:

| Bits | Field | Notes |
|---|---|---|
| [15:14] | size 2 | §7.5 size table |
| [13:12] | link 2 | store chain link, §7.5 |
| [11:8] | class 4 | alias class (repurposed stream+kind positions) |
| [7] | rsv | MBZ |
| [6:2] | op5 = 0x03 | |
| [1:0] | 00 | |

Sums: 2 + 2 + 3 + 2 + 5 + 2 = 16 ✓ (LDOP); 2 + 2 + 4 + 1 + 5 +
2 = 16 ✓ (STOP).

### 2.4 CHAIN — chain-value ALU with immediate

| Bits | Field | Notes |
|---|---|---|
| [15:11] | imm 5 | per funct, §1.5 |
| [10:8] | funct 3 | §7.1 chain funct table |
| [7] | delta 1 | |
| [6:2] | op5 = 0x04 | |
| [1:0] | 00 | |

Sum: 5 + 3 + 1 + 5 + 2 = 16 ✓. Operates on the placement
fiber's register (the chain value) and imm; result to the fiber
register. No destination field, no full source.

### 2.5 BR.S — branch on chain value

| Bits | Field | Notes |
|---|---|---|
| [15:8] | offset 8 | signed, parcels: −128..+127 |
| [7] | delta 1 | |
| [6:2] | op5 | 0x05 = BRS.NZ, 0x08 = BRS.Z |
| [1:0] | 00 | |

Sum: 8 + 1 + 5 + 2 = 16 ✓. Fiber-bearing (it terminates the
fiber whose chain value it tests, and re-bases the cursor to
that fiber). Tests the placement fiber's register: NZ branches
if ≠ 0, Z if = 0.

### 2.6 TAP.S — export the chain value to a hand

| Bits | Field | Notes |
|---|---|---|
| [15:12] | rsv 4 | MBZ |
| [11:8] | dst hand 4 | any hand, including 13–15 (a phase write) |
| [7] | delta 1 | |
| [6:2] | op5 = 0x06 | |
| [1:0] | 00 | |

Sum: 4 + 4 + 1 + 5 + 2 = 16 ✓. Writes the placement fiber's
register value to the next slot of `dst hand`; the fiber
register is unchanged (a HAND-mode tap with the chain value as
the implicit source).

### 2.7 RDSPEC — special-read moves

| Bits | Field | Notes |
|---|---|---|
| [15:11] | rsv 5 | MBZ |
| [10:8] | spec 3 | 0 = RDTLS, 1 = RDLANE, 2 = RDPC, 3 = RDCURSOR, 4–7 reserved |
| [7] | delta 1 | |
| [6:2] | op5 = 0x07 | |
| [1:0] | 00 | |

Sum: 5 + 3 + 1 + 5 + 2 = 16 ✓. Writes the named special value
to the placement fiber's register. For RDPC the value written
is the address of the RDPC instruction itself (the AUIPC/ADR
convention — its own address, not the next instruction's).
RDPC is a special-read move, not a PC operand (§11, O3).
RDCURSOR writes the fiber-select cursor value (lane 3 +
fiber 5, zero-extended) naming its own placement fiber —
i.e. the cursor after this instruction's delta is applied,
so a delta-0 RDCURSOR reads the current cursor. It exists
so context save can capture the cursor (§7.12); SETF
restores it. **[O17 ruled (a), 2026-12-22.]**

### 2.8 SYS16

| Bits | Field | Notes |
|---|---|---|
| [15:7] | sysop 9 | table below |
| [6:2] | op5 = 0x1F | |
| [1:0] | 00 | |

Sum: 9 + 5 + 2 = 16 ✓. Fiber-less.

| sysop | Name | Semantics |
|---|---|---|
| 0 | ECALL | Trap to the runtime. |
| 1 | EBREAK | Breakpoint trap. |
| 6–13 | PUSH n | n = sysop − 5 (1–8): shift the stream-descriptor window (§7.10). |
| 14–21 | POP n | n = sysop − 13 (1–8): shift the window back (§7.10). |
| 22 | TRET | Trap return: PC := tepc, cursor := tcursor (§7.11). |
| rest | — | Reserved (2–5, 23, 24 are SYS64-only sysops, §5.4; illegal here). |

PUSH/POP live in the 16-bit SYS form because they sit at
region boundaries and call sites, where density matters, and
the 9-bit sysop field encodes the count in the sysop value
itself — no separate count field is needed. **[Descriptor
stack, 2026-12-21.]**

## 3. Format tables — 32-bit class (length code 01)

Opcode field op5 at [6:2], except CALL (op4 at [5:2], §3.4).

### 3.1 RR32 — integer register-register (one full + one short source)

| Bits | Field | Notes |
|---|---|---|
| [31:25] | src2-short 7 | §1.2 |
| [24:15] | src1 10 | full operand |
| [14:13] | delta 2 | steps 0..+3; O1 ruled (§11) |
| [12:7] | dst 6 | §1.3 |
| [6:2] | op5 | per-operation values, §6.2 |
| [1:0] | 01 | |

Sum: 7 + 10 + 2 + 6 + 5 + 2 = 32 ✓. Field positions match
RI32 (§3.2) exactly. There is no funct field at
32 bits: the operation is enumerated in the opcode space (§6.2;
O7, ruled — §11).

### 3.2 RI32 — integer register-immediate

| Bits | Field | Notes |
|---|---|---|
| [31:25] | imm 7 | §1.5 |
| [24:15] | src1 10 | full operand |
| [14:13] | delta 2 | |
| [12:7] | dst 6 | §1.3 |
| [6:2] | op5 | per-operation values, §6.2 |
| [1:0] | 01 | |

Sum: 7 + 10 + 2 + 6 + 5 + 2 = 32 ✓.

### 3.3 BR32 — branch on a predicate operand

| Bits | Field | Notes |
|---|---|---|
| [31:17] | offset 15 | signed, parcels: −16384..+16383 (±32 KiB) |
| [16:7] | pred src 10 | full operand |
| [6:2] | op5 | 0x18 = BRZ, 0x19 = BRNZ |
| [1:0] | 01 | |

Sum: 15 + 10 + 5 + 2 = 32 ✓. Fiber-less control form: it
terminates the cursor's fiber (isa-outline.md). BR32 carries
no bias-prior field: the 2 bits an earlier draft reserved for
a prior are assigned to the offset (**O11 ruled (split),
2026-12-21**, §11). Prior/target-set fields survive only in
the 48-bit-and-above control forms (§4.5, §5.3), where they
stay MBZ in v1.

### 3.4 CALL32 — direct call

| Bits | Field | Notes |
|---|---|---|
| [31:6] | offset 26 | signed, parcels: −2^25..2^25−1 (±64 MiB) |
| [5:2] | op4 = 0xF | |
| [1:0] | 01 | |

Sum: 26 + 4 + 2 = 32 ✓. Writes LR := PC + 4 as a side effect;
target = PC + offset × 2. In the 5-bit opcode field CALL
occupies the aligned pair {0x0F, 0x1F} — bit [6] is offset
bit 0. Fiber-less.

### 3.5 LDOP.X / STOP.X — extended memory descriptors

Field positions in bits [15:7] as in §2.3, with op5 = 0x1A /
0x1B and the extension fields above bit 15 (see §2.3 for
exactly what is and is not shared):

LDOP.X extension:

| Bits | Field | Notes |
|---|---|---|
| [31:23] | offset 9 | signed byte offset; MBZ if reuse = 0 |
| [22] | reuse 1 | §7.5 |
| [21:16] | dep 6 | mode-interpreted, §7.5 |
| [15:0] | as LDOP16 | with op5 = 0x1A |

STOP.X extension:

| Bits | Field | Notes |
|---|---|---|
| [31:23] | offset 9 | signed byte offset; MBZ if reuse = 0 |
| [22] | reuse 1 | §7.5 (STA address reuse) |
| [21:16] | dep 6 | store chain link offset 0–63 (0 = head) |
| [15:14] | size 2 | |
| [13:12] | rsv 2 | MBZ (the 16-bit link field is unused here) |
| [11:8] | class 4 | |
| [7] | rsv | MBZ |
| [6:2] | op5 = 0x1B | |
| [1:0] | 01 | |

Sums: 9 + 1 + 6 + 16 = 32 ✓ (both).

### 3.6 FENCE32 / SYS32

FENCE32: op5 = 0x1C at [6:2]; bits [31:7] MBZ. Encoding
reserved; semantics deferred to the memory model (O5,
ruled — §11). In v1 it traps as an illegal instruction
(tcause 0, tfaddr 0, tepc = the FENCE32, no state change):
it is not a nop and not a descriptor drain point.
**[Ambiguity ruling 30, 2026-12-22.]**

SYS32: op5 = 0x1D at [6:2]; sysop 9 at [15:7] (same space as
SYS16, §2.8: 0 = ECALL, 1 = EBREAK, 6–13 = PUSH n,
14–21 = POP n, 22 = TRET; 2–5, 23, 24 are SYS64-only and
illegal here); bits [31:16] MBZ. Fiber-less.
**[corrected: sysop 0/1 were swapped between the 16/32-bit
forms and SYS64; unified to the SYS64 assignment (0 = ECALL,
1 = EBREAK) in all three.]**

## 4. Format tables — 48-bit class (length code 10)

Opcode field op6 at [7:2], except RR3 (op5 at [6:2], §4.4).

### 4.1 RR48 — integer register-register (two full sources)

| Bits | Field | Notes |
|---|---|---|
| [47:42] | funct 6 | §7.1 integer funct table (incl. M extension) |
| [41:32] | src2 10 | |
| [31:22] | src1 10 | |
| [21:16] | dst 6 | |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 = 0x00 | |
| [1:0] | 10 | |

Sum: 6 + 10 + 10 + 6 + 8 + 6 + 2 = 48 ✓.

### 4.2 RI48 — integer register-immediate

| Bits | Field | Notes |
|---|---|---|
| [47:32] | imm 16 | §1.5 |
| [31:22] | src1 10 | |
| [21:16] | dst 6 | |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 | per-operation values, §6.3 |
| [1:0] | 10 | |

Sum: 16 + 10 + 6 + 8 + 6 + 2 = 48 ✓. Like RI32, RI48 has no
funct field; operations enumerate in the opcode space (O7,
ruled — §11).

### 4.3 FP48 — floating-point (the RR48 frame)

Bit-identical layout to RR48. op6 selects the FP group
(§6.3); funct is interpreted per group:

- FP-ARITH (op6 = 0x02): funct [47:45] = fop 3, funct [44:42]
  = rm 3 (§7.4).
- FP-MISC (op6 = 0x03): funct [47:42] = fop 6 (§7.4).
- FP-CHAIN (op6 = 0x13): funct as FP-ARITH (§7.4).

Integer frames are integer-only in v1: no FP operation exists
in RR32/RI32/RR48/RI48 funct or opcode spaces.

### 4.4 RR3 — three full sources

| Bits | Field | Notes |
|---|---|---|
| [47:46] | rsv 2 | MBZ |
| [45:36] | src3 10 | |
| [35:26] | src2 10 | |
| [25:16] | src1 10 | |
| [15:10] | dst 6 | |
| [9:7] | delta 3 | |
| [6:2] | op5 | 0x04 = FMA, 0x05 = SEL |
| [1:0] | 10 | |

Sum: 2 + 10 + 10 + 10 + 6 + 3 + 5 + 2 = 48 ✓. RR3 carries a
delta, not an absolute fiber (isa-outline.md). In the 6-bit
opcode field RR3 occupies the aligned pairs {0x04, 0x24}
(FMA) and {0x05, 0x25} (SEL) — bit [7] is delta bit 0, so
each pair is {v, v + 32} over the op5 value v.
**[corrected: an earlier draft printed {0x04, 0x05} /
{0x06, 0x07}, which do not decode as RR3.]**

Semantics: FMA: dst = fma(src1, src2, src3) over binary64,
rounded per the dynamic rounding mode in frm (§7.9 — RR3
has no rm field, and its rsv bits stay MBZ). SEL:
dst = (src1 ≠ 0) ? src2 : src3, bitwise, type-agnostic.

### 4.5 BR.CMP — compare and branch

| Bits | Field | Notes |
|---|---|---|
| [47:45] | prior 3 | MBZ in v1, nonzero illegal (parked predictor partition; O11 ruled (split), §11) |
| [44:31] | offset 14 | signed, parcels: −8192..+8191 |
| [30:21] | src2 10 | |
| [20:11] | src1 10 | |
| [10:8] | delta 3 | |
| [7:2] | op6 | per-condition values, §6.3 |
| [1:0] | 10 | |

Sum: 3 + 14 + 10 + 10 + 3 + 6 + 2 = 48 ✓. Compares src1 vs
src2 (condition in the opcode) and branches; writes nothing.
Fiber-bearing via its delta (it terminates the fiber that
produced the compared values).

### 4.6 JMP48 — indirect jump / call **[pin: form added by this specification]**

| Bits | Field | Notes |
|---|---|---|
| [47:43] | rsv 5 | MBZ |
| [42] | link 1 | 1 = call (LR := PC + 6), 0 = jump |
| [41:18] | offset 24 | signed **byte** offset, added to the target operand |
| [17:8] | target src 10 | full operand |
| [7:2] | op6 = 0x20 | |
| [1:0] | 10 | |

Sum: 5 + 1 + 24 + 10 + 6 + 2 = 48 ✓. Target address =
src value + offset. Fiber-less control form: it terminates
the cursor's fiber. RET is the pseudo with target = LR,
offset = 0, link = 0 (§8).

### 4.7 LI48 — load immediate

| Bits | Field | Notes |
|---|---|---|
| [47:22] | imm 26 | sign-extended |
| [21:16] | dst 6 | |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 = 0x12 | |
| [1:0] | 10 | |

Sum: 26 + 6 + 8 + 6 + 2 = 48 ✓.

Semantics: as LI64 (§5.1), at 48 bits — the sign-extended
imm26 is written to the destination named by the dst field
(§1.3; by default the fiber register). LI48 is the
materialisation tier between RI48's imm16 and LI64's imm42
(§8.3): constants of 17–26 bits take LI48, while 27–42-bit
constants still take LI64. As a long form with an absolute
fiber, LI48 re-bases the fiber-select cursor to its own
fiber, so it can serve as a block-prologue anchor in place
of a separate SETF (isa-outline.md). **[O2 ruled (b),
2026-12-21.]**

## 5. Format tables — 64-bit class (length code 11)

Opcode field op6 at [7:2].

### 5.1 LI64 — load immediate

| Bits | Field | Notes |
|---|---|---|
| [63:22] | imm 42 | sign-extended |
| [21:16] | dst 6 | |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 = 0x00 | |
| [1:0] | 11 | |

Sum: 42 + 6 + 8 + 6 + 2 = 64 ✓.

### 5.2 PFCONF — configure a prefetch stream

| Bits | Field | Notes |
|---|---|---|
| [63:60] | rsv 4 | MBZ — stays reserved (O9, ruled §11) |
| [59] | intent 1 | 0 = demand, 1 = read-for-ownership **[pin: carved from the outline's rsv]** |
| [58:47] | count 12 | per form, value−1 encodings, §7.7 |
| [46:45] | form 2 | §7.7 stream-form table |
| [44:29] | stride 16 | signed byte stride |
| [28:19] | base src 10 | full operand; its value at execution is the stream base |
| [18:16] | stream 3 | 1–7 selects a descriptor in the current window (§7.10); 0 is illegal |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 = 0x01 | |
| [1:0] | 11 | |

Sum: 4 + 1 + 12 + 2 + 16 + 10 + 3 + 8 + 6 + 2 = 64 ✓.
Fiber-bearing (it is a long form; it re-bases the cursor).
PFCONF remains the stream-configuration mechanism; moving
stream configuration into the CSR space was considered and
not taken (O9, ruled §11).

### 5.3 CALL.X — far / indirect call

| Bits | Field | Notes |
|---|---|---|
| [63] | rsv 1 | MBZ |
| [62] | link 1 | 1 = call (LR := PC + 8), 0 = far jump |
| [61:30] | offset 32 | signed **byte** offset, added to the target operand |
| [29:26] | set id 4 | MBZ in v1, nonzero illegal (parked indirect-target machinery; O11 ruled (split), §11) |
| [25:16] | target src 10 | full operand |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 = 0x02 | |
| [1:0] | 11 | |

Sum: 1 + 1 + 32 + 4 + 10 + 8 + 6 + 2 = 64 ✓. Target address =
src value + offset. Fiber-bearing (absolute form).

### 5.4 SYS64 — system group

| Bits | Field | Notes |
|---|---|---|
| [63:46] | rsv 18 | MBZ |
| [45:34] | csr 12 | RDCSR/WRCSR only; MBZ otherwise |
| [33:24] | src1 10 | WRCSR, SETTLS, SETSP, SETLR only; MBZ otherwise |
| [23:16] | sysop 8 | table below |
| [15:8] | abs fiber 8 | RDCSR/WRCSR only; MBZ otherwise |
| [7:2] | op6 = 0x03 | |
| [1:0] | 11 | |

Sum: 18 + 12 + 10 + 8 + 8 + 6 + 2 = 64 ✓. SYS64 is fiber-less
and does not move the cursor (TRET restores it from tcursor,
§7.11), **except** RDCSR/WRCSR, which
are fiber-bearing long forms: absolute fiber at the canonical
[15:8] position (§0), re-basing the cursor like LI64/PFCONF/
CALL.X. RDCSR writes the CSR value (zero-extended) to its
placement fiber's register — the RDSPEC destination convention
(§2.7); it has no dst field. WRCSR writes the src1 value to
the CSR and leaves the chain value unchanged. The CSR map and
access rules are §7.9.

The CSR instructions live here and not in SYS32 because SYS32
has only 16 bits above its sysop field — a 12-bit CSR number
plus a 10-bit source operand does not fit — while SYS64
already carries src1 at [33:24] (the SETTLS precedent) and has
the absolute-fiber position free. The cost is that a CSR
access is a 64-bit instruction; accepted, because the users
(fesetround, fetestexcept, context switch, cycle reads) are
rare or can pay 8 bytes. **[O8 ruled (d), 2026-12-21.]**

| sysop | Name | Semantics |
|---|---|---|
| 0 | ECALL | Trap to the runtime (system-call analogue). |
| 1 | EBREAK | Breakpoint trap. |
| 2 | FENCE | Encoding reserved; semantics deferred to the memory model (O5, ruled — §11). Traps as an illegal instruction in v1 (ambiguity ruling 30); csr/src1/abs-fiber fields MBZ. |
| 3 | SETTLS | TLS pointer := src1 value. The designated thread-setup instruction (isa-outline.md). |
| 4 | RDCSR | Placement fiber register := CSR[csr] (zero-extended). §7.9. |
| 5 | WRCSR | CSR[csr] := src1 value. Chain value unchanged. §7.9. |
| 22 | TRET | Trap return: PC := tepc, cursor := tcursor (§7.11). csr/src1/abs-fiber fields MBZ. |
| 23 | SETSP | SP := src1 value. Designated arbitrary-SP writer (§7.12). csr/abs-fiber fields MBZ. |
| 24 | SETLR | LR := src1 value. Designated arbitrary-LR writer (§7.12). csr/abs-fiber fields MBZ. |
| 6–21, 25–255 | — | Reserved (6–21 are the SYS16/SYS32 PUSH/POP sysops, illegal here). |

Sysop values 4, 5, 23, and 24 exist only in SYS64; in
SYS16/SYS32 they are reserved and illegal (§10, item 13).
SETSP/SETLR sit with SETTLS in SYS64 because they take the
same src1 operand at [33:24] and are fiber-less (abs-fiber
field MBZ, cursor unmoved), like SETTLS; stack switching
and context restore are rare enough to pay 8 bytes. Conversely the
PUSH/POP sysops (6–21, §2.8) exist only in SYS16/SYS32 and
are illegal in SYS64. ECALL, EBREAK, and TRET (sysops 0, 1,
22) exist at all three SYS widths with the same sysop value;
TRET is fiber-less at every width and its csr/src1/abs-fiber
fields (SYS64) are MBZ. Trap causes, trap-entry state, and
TRET semantics are pinned in §7.11 (**O16 ruled (a),
2026-12-22**); SETSP/SETLR semantics, the context-switch
inventory, and the ECALL ABI are §7.12 (**O17 ruled (a),
2026-12-22**).

### 5.5 LDESC — inline literal descriptor load

| Bits | Field | Notes |
|---|---|---|
| [63:29] | rsv 35 | MBZ |
| [28:19] | src1 10 | full operand; its value is the group base |
| [18:16] | cnt−1 3 | n = cnt + 1 templates follow (1–7; cnt = 7 illegal) |
| [15:8] | abs fiber 8 | |
| [7:2] | op6 = 0x04 | |
| [1:0] | 11 | |

Sum: 35 + 10 + 3 + 8 + 6 + 2 = 64 ✓ (header). Field
positions mirror PFCONF (§5.2): cnt sits where PFCONF's
stream field sits, src1 where its base source sits.
Fiber-bearing (absolute form, re-bases the cursor).

Immediately following the header in the instruction stream
are n 64-bit literal descriptor templates (§7.10), so the
instruction's total length is 8 + 8n bytes; the next
instruction is at PC + 8 + 8n and sequential fetch skips the
literal block. Semantics: PUSH n (§7.10), then load the n
templates into window descriptors 1–n, each template's base
= src1 value + its signed offset. One dispatch slot thus
replaces n PFCONF instructions at a region entry. Branching
into a literal block is a compiler contract violation
(§10). **[Descriptor stack, 2026-12-21.]** Templates are
validated at LDESC execution, before any state change: a template
with valid = 1 and form ≥ 2 is an illegal-instruction trap and
the whole LDESC has no effect (no window shift, no template
loaded); a template with valid = 0 is a sparse placeholder and
its other bits are ignored. Illegal-encoding checks precede the
descriptor-stack overflow trap. **[Ambiguity ruling 8.]**
An overflowing or illegal-template LDESC changes no state at
all — no window shift, no template loaded, cursor unmoved —
so TRET re-executes it from the pre-instruction state
(**[ambiguity ruling 29]**).

## 6. Opcode map

Reserved ranges are marked and are illegal in v1 unless a later
note activates them. Ranges marked **[atomics]** are the
reserved descriptor space for atomic operations (O4, ruled
deferred until the memory model — §11);
**[sys]** ranges are reserved for system expansion.

### 6.1 16-bit class (op5 at [6:2])

| op5 | Format |
|---|---|
| 0x00 | SETF |
| 0x01 | PAD |
| 0x02 | LDOP16 |
| 0x03 | STOP16 |
| 0x04 | CHAIN |
| 0x05 | BRS.NZ |
| 0x06 | TAP.S |
| 0x07 | RDSPEC |
| 0x08 | BRS.Z |
| 0x09–0x0F | reserved |
| 0x10–0x13 | reserved **[atomics]** (short atomic descriptors) |
| 0x14–0x1E | reserved **[sys]** |
| 0x1F | SYS16 |

### 6.2 32-bit class (op5 at [6:2]; CALL is op4 at [5:2])

RR32 operations (RR32 frame, §3.1):

| op5 | Op |
|---|---|
| 0x00 | ADD |
| 0x01 | SUB |
| 0x02 | AND |
| 0x03 | OR |
| 0x04 | XOR |
| 0x05 | SLL |
| 0x06 | SRL |
| 0x07 | SRA |
| 0x08 | SLT |
| 0x09 | SLTU |
| 0x0A | SEL (chain predicate: dst = chain ≠ 0 ? src1 : src2-short) |

RI32 operations (RI32 frame, §3.2):

| op5 | Op |
|---|---|
| 0x0B | ADDI |
| 0x0C | ANDI |
| 0x0D | ORI |
| 0x0E | XORI |
| 0x10 | SLLI |
| 0x11 | SRLI |
| 0x12 | SRAI |
| 0x13 | SLTI |
| 0x14 | SLTIU |
| 0x16 | SELI (chain predicate: dst = chain ≠ 0 ? src1 : imm) |

Other 32-bit formats:

| op5 | Format |
|---|---|
| 0x0F / 0x1F | CALL32 (aligned pair; bit [6] is offset bit 0) |
| 0x15 | reserved **[atomics]** (AMOP.X) |
| 0x17 | reserved |
| 0x18 | BRZ |
| 0x19 | BRNZ |
| 0x1A | LDOP.X |
| 0x1B | STOP.X |
| 0x1C | FENCE32 (reserved; traps illegal in v1, O5 / ruling 30) |
| 0x1D | SYS32 |
| 0x1E | reserved **[sys]** |

### 6.3 48-bit class (op6 at [7:2]; RR3 is op5 at [6:2])

| op6 | Format |
|---|---|
| 0x00 | RR48 (funct = integer op, §7.1) |
| 0x01 | reserved (RR48 group extension) |
| 0x02 | FP-ARITH (§7.4) |
| 0x03 | FP-MISC (§7.4) |
| 0x04 / 0x24 | RR3 FMA (aligned pair; bit [7] is delta bit 0) |
| 0x05 / 0x25 | RR3 SEL (aligned pair) |
| 0x06 / 0x07 | reserved |
| 0x08 | ADDI (RI48) |
| 0x09 | ANDI (RI48) |
| 0x0A | ORI (RI48) |
| 0x0B | XORI (RI48) |
| 0x0C | SLLI (RI48) |
| 0x0D | SRLI (RI48) |
| 0x0E | SRAI (RI48) |
| 0x0F | SLTI (RI48) |
| 0x10 | SLTIU (RI48) |
| 0x11 | SELI (RI48, chain predicate) |
| 0x12 | LI48 |
| 0x13 | FP-CHAIN (§7.4) |
| 0x14–0x17 | reserved |
| 0x18 | BEQ (BR.CMP) |
| 0x19 | BNE (BR.CMP) |
| 0x1A | BLT (BR.CMP) |
| 0x1B | BGE (BR.CMP) |
| 0x1C | BLTU (BR.CMP) |
| 0x1D | BGEU (BR.CMP) |
| 0x1E–0x1F | reserved |
| 0x20 | JMP48 |
| 0x21–0x23 | reserved |
| 0x26–0x2F | reserved |
| 0x30–0x37 | reserved **[atomics]** (48-bit atomic forms) |
| 0x38–0x3F | reserved **[sys]** |

### 6.4 64-bit class (op6 at [7:2])

| op6 | Format |
|---|---|
| 0x00 | LI64 |
| 0x01 | PFCONF |
| 0x02 | CALL.X |
| 0x03 | SYS64 |
| 0x04 | LDESC (header; + n literal templates, §5.5) |
| 0x05–0x0F | reserved |
| 0x10–0x17 | reserved **[atomics]** |
| 0x18–0x3F | reserved **[sys]** |

## 7. Semantics pins

Mechanism rationale is in the design notes; this section pins
only what an implementer must match.

### 7.1 Integer operations and funct tables

Semantics follow RISC-V RV64I/RV64M for the operation of the
same name, over 64-bit slots: shift amounts are the low 6 bits
of the shift operand; DIV/DIVU by zero yields −1 / 2^64−1
respectively (all-ones quotient), REM/REMU by zero yields the
dividend, and the DIV overflow case (−2^63 ÷ −1) yields −2^63
with remainder 0.

RR48 funct 6 (op6 = 0x00):

| funct | Op |
|---|---|
| 0x00 | ADD |
| 0x01 | SUB |
| 0x02 | AND |
| 0x03 | OR |
| 0x04 | XOR |
| 0x05 | SLL |
| 0x06 | SRL |
| 0x07 | SRA |
| 0x08 | SLT |
| 0x09 | SLTU |
| 0x0A | MUL |
| 0x0B | MULH |
| 0x0C | MULHU |
| 0x0D | MULHSU |
| 0x0E | DIV |
| 0x0F | DIVU |
| 0x10 | REM |
| 0x11 | REMU |
| 0x12 | SEL.C (chain predicate: dst = chain ≠ 0 ? src1 : src2) |
| 0x13–0x3F | reserved |

The M extension exists only in this funct space in v1 — there
is no 32-bit M form (O7, ruled — §11).

Operand order: all source operands and the chain value (SEL.C/
SELI predicate) read the pre-instruction state; the destination
write happens after every read. **[Ambiguity ruling 21,
2026-12-22.]**

CHAIN funct 3 (16-bit, §2.4); both operands are the chain value
and imm5, result to the fiber register:

| funct | Op | imm5 reading |
|---|---|---|
| 0 | CADD | sign-extended |
| 1 | CSUB (chain − imm) | sign-extended |
| 2 | CAND | zero-extended |
| 3 | COR | zero-extended |
| 4 | CXOR | zero-extended |
| 5 | CSLL | shift amount (0–31) |
| 6 | CSRL | shift amount (0–31) |
| 7 | CSRA | shift amount (0–31) |

### 7.2 The stack-adjust class (the only legal SPEC destination)

A SPEC destination (§1.3) is legal only when **all** of these
hold: the instruction is RI32 ADDI or RI48 ADDI; dst mode =
SPEC with payload = SP (index 1); src1 is the SP special
operand (hand 0, distance 29, local). The assembler pseudo is
`addsp imm`. Every other SPEC encoding is illegal (§10). CALL
writes LR as a side effect; no instruction writes LR, TLS, the
fiber register, or const 0 through a destination field. The
stack-adjust class writes SP only — the fiber register is
unchanged, as in HAND mode (DUAL is the only mode that writes the
fiber register plus something else) **[ambiguity ruling 10]**. The
stack-adjust class is the *incremental* SP writer; arbitrary
SP (and LR) values are written only by the designated SYS64
forms SETSP/SETLR (§5.4, §7.12), under the same special-write
policy as SETTLS for the TLS pointer.

### 7.3 Compares and branches

Compares (SLT/SLTU family, FP compares §7.4) write a predicate
value (0 or 1) through an ordinary destination field; there is
no flags state. BR.S tests the chain value; BR32 tests its
predicate operand (BRZ = 0, BRNZ ≠ 0); BR.CMP compares two full
operands with the condition in its opcode (§6.3). Branch
targets are PC + offset × 2 (parcels). BR32's offset is
15 bits (−16384..+16383 parcels) and it carries no bias
prior; BR.CMP's 3-bit prior field stays MBZ in v1 (nonzero
illegal), reserved for the parked predictor partition
(O11 ruled (split), §11). BR.S (§2.5) has no prior field
either.

### 7.4 Floating-point

FP arithmetic is binary64 in 64-bit slots. There are no FP
forms at 16 or 32 bits in v1 (O6, ruled — §11).

FP-ARITH (op6 = 0x02), funct = {fop 3 at [47:45], rm 3 at
[44:42]}:

| fop | Op |
|---|---|
| 0 | FADD |
| 1 | FSUB |
| 2 | FMUL |
| 3 | FDIV |
| 4 | FSQRT (src2 field MBZ) |
| 5 | FMIN |
| 6 | FMAX |
| 7 | reserved |

rm: 0 = RNE, 1 = RTZ, 2 = RDN, 3 = RUP, 4 = RMM, 5–6
reserved, 7 = DYN (the dynamic rounding mode in frm, §7.9).
FMIN/FMAX follow RISC-V semantics (a single NaN operand
yields the other operand; −0 < +0). FP operations accumulate
the sticky IEEE exception flags into fflags (§7.9), with
RISC-V flag behaviour (e.g. FMIN/FMAX and FEQ raise NV on a
signalling NaN input; FLT/FLE raise NV on any NaN input).
NaN results are the canonical quiet NaN (binary64
0x7FF8000000000000, binary32 0x7FC00000): an operation with a
NaN operand, or an invalid operation, produces the canonical
NaN and never propagates an operand payload; tininess is
detected after rounding. **[Ambiguity ruling 22.]** The
FMIN/FMAX rm field is ignored (the operations do not round).
The FSQRT and FMV.D src2 fields are MBZ and are not operands:
they are not read.

FP-MISC (op6 = 0x03), funct = fop 6:

| fop | Op | Notes |
|---|---|---|
| 0x00 | FEQ | predicate result (0/1) via dst |
| 0x01 | FLT | predicate result via dst |
| 0x02 | FLE | predicate result via dst |
| 0x03 | FCVT.W.D | binary64 → int64 |
| 0x04 | FCVT.WU.D | binary64 → uint64 |
| 0x05 | FCVT.D.W | int64 → binary64 |
| 0x06 | FCVT.D.WU | uint64 → binary64 |
| 0x07 | FCVT.S.D | binary64 → binary32, stored in the slot's low 32 bits, high bits zero **[pin]** |
| 0x08 | FCVT.D.S | binary32 (slot low 32 bits) → binary64 |
| 0x09 | FMV.D | bit copy src1 → dst; src2 field MBZ |
| 0x0A–0x3F | reserved | |

Sub-64-bit FP loads (descriptor kind = 2, §7.5) place the bit
pattern in the result slot's low bits and zero-fill the upper
bits — the FCVT.S.D convention above; there is no NaN-boxing.
**[Ambiguity ruling 18.]**

Conversions are always-dynamic: they round per frm (§7.9).
The FP-MISC funct space has no rm field, so there is no
static-mode conversion encoding.
Float-to-integer conversions saturate RISC-V style: a result
outside the destination range, and a NaN input, clip to the
nearest range end (NaN converts to the maximum, signed or
unsigned; a negative input to FCVT.WU.D clips to 0 once it
rounds below zero), with NV set; an inexact in-range result
sets NX. **[Ambiguity ruling 22.]** FCVT.D.S reads the
binary32 pattern from the slot's low 32 bits and ignores the
high 32 bits, whatever they hold. **[Ambiguity ruling 23.]**
FMV.D is a bit copy: it preserves NaN payloads and raises no
flags.

FP-CHAIN (op6 = 0x13), funct = {fop 3, rm 3} as FP-ARITH
(rm values as FP-ARITH, including 7 = DYN):

| fop | Op |
|---|---|
| 0 | FMA.C: dst = fma(src1, src2, chain value) |
| 1 | FSEL.C: dst = chain ≠ 0 ? src1 : src2 |
| 2–7 | reserved |

The FSEL.C chain predicate, like the RR3 SEL src1 predicate
and integer SEL, tests the bit pattern: any nonzero pattern
(including −0.0 and NaNs) selects the first operand, and
selection is bitwise. **[Ambiguity ruling 23.]**

Chain-implicit integer select is SEL/SELI (§6.2, §6.3) and
SEL.C (RR48 funct 0x12). There is no integer chain-implicit
FMA; integer multiply-accumulate is MUL followed by ADD, or
RR3-shaped code at 48 bits if a later note adds it.

### 7.5 Memory descriptors — full field pins

Descriptors are dispatch-time, fiber-less instructions
(isa-outline.md). A descriptor allocates an LSQ entry when it
dispatches; the address/data phases arrive as later destination
writes to hands 13 (LDA) / 14 (STA) / 15 (STD), bound at
dispatch by tag (§9.3).

size 2 (both descriptor kinds):

| size | Access width |
|---|---|
| 0 | B — 8 bits |
| 1 | H — 16 bits |
| 2 | W — 32 bits |
| 3 | D — 64 bits |

kind 2 (LDOP only; STOP repurposes these bits, below):

| kind | Meaning |
|---|---|
| 0 | Sign-extend the loaded value to 64 bits (for D: no extension). |
| 1 | Zero-extend. |
| 2 | FP load: no extension; the value is a bit pattern for FP consumers. |
| 3 | **Prefetch-only** (O15 ruled (a′) — §11): allocates an LSQ/LDA entry and consumes an address phase (unless reuse, below), but allocates **no result slot** and does not advance the load-result count. The stream field is live (below). Requires mode = none; any other mode with kind = 3 is illegal. |

**Faults, alignment, cacheability [ambiguity ruling 12].** The
memory map is platform-defined: load/store faults (causes 1/2,
§7.11) occur exactly where the platform map says an access is
unmapped or lacks permission, with tfaddr = the access base
address. Unaligned accesses are allowed at every size — no
alignment fault; implementations may split them but must produce
the byte-addressed result. An access crossing into a faulting
region faults as a whole, with no partial store effect visible.
Cacheability is a platform/page attribute: kind = 3 and stream
prefetches fill only from cacheable pages and drop silently
elsewhere (§7.10). The concrete platform map and MMIO semantics
are deferred (O5); the simulator's map is recorded in
sail/README.md.

mode 2 (LDOP contract mode; numeric assignment **[pin]**):

| mode | Contract |
|---|---|
| 0 | none |
| 1 | unknown |
| 2 | guaranteed |
| 3 | chained |

Semantics of the four contracts: isa-outline.md and
lsq-hands.md.

stream 3 (LDOP): 0 = no stream; 1–7 = the PFCONF stream this
access triggers (§7.7). STOP: stream is 0 in v1 — the field
positions carry class instead (below).

**Prefetch-only descriptor (kind = 3, O15 ruled (a′) — §11).**
A kind = 3 descriptor is a software-prefetch access: it
allocates an LSQ/LDA entry so its address phase binds by
ordinal exactly as a load's does, but allocates **no result
slot**, produces no value, and is excluded from load-result
distance counting (§1.1) — phase-ordinal and result-distance
counts diverge by exactly the kind = 3 population. The
**stream field is live**: stream = 0 is a one-off prefetch of
the descriptor's own address; stream ≠ 0 is that one-off
prefetch plus a trigger of the named stream, with trigger
binding to the absolute stack slot at dispatch and element
granularity latching exactly as for a load descriptor
(§7.7, §7.10). Field readings: mode must be none (any other
mode is illegal, §10 item 5) and the dep field is therefore
MBZ (LDOP.X; §10 item 6); size is meaningful — it is the
fill-granularity hint for the one-off fill and, when a stream
is triggered, the element size that latches/agrees per §7.7.
Lifecycle: a kind = 3 descriptor takes **no anchor and no
class-frontier snapshot** (there is no contract to resolve),
is carved out of the fault-at-retire rule — it drops silently
on any fault, fills only from cacheable pages, and a
non-cacheable/MMIO address drops silently, RFO intent
included, exactly as a stream prefetch (§7.7, §7.10) — and
it **retires on fill-issue, not fill-return**: once its
address is known (phase arrived, or reuse-bound below) and
the fill request has been issued or dropped, the descriptor
may retire; a slow fill never blocks the ROB head. A reuse
kind = 3 descriptor binds positionally to the preceding load
descriptor's address plus offset and awaits no address phase,
consuming no phase ordinal.

**Store class field.** In STOP16 and STOP.X the bits that are
stream [11:9] + kind [8:7] in a load descriptor are instead:
class 4 at [11:8], rsv MBZ at [7]. Class 0 is the ISA-reserved
global/unknown class; classes 1–15 are compiler-assigned
(isa-outline.md). Every store descriptor carries its class,
16-bit forms included — the per-class frontier table (§9.2) is
updated by every store *descriptor* allocation. PAD-minted
null store pairs carry no class and update no frontier
(§7.6, O13 ruled).

**Store link field.** The link is the offset in STA positions
from the store's own position down to the newest on-chain store
of its class strictly below it; 0 = head (no on-chain store
below).

- STOP16 link 2 (bits [13:12], the mode position): 0 = head,
  1 = offset 1, 2 = offset 2, 3 = **illegal** — a store whose
  link is not 0/1/2 must be encoded as STOP.X. **[pin: value 3
  is an illegal encoding, not an escape marker.]**
- STOP.X: the link is the dep field [21:16], 0–63 (0 = head).
  Bits [13:12] are MBZ in STOP.X.

**Load dep field (LDOP.X only).** Mode-interpreted:

| mode | dep interpretation |
|---|---|
| none (0) | MBZ; nonzero is illegal |
| unknown (1) | MBZ; nonzero is illegal |
| guaranteed (2) | Dependency distance 0–63: the named store is `dep` positions below the newest older store (dep 0 = the anchor store itself). LDOP16 has no dep field; its guaranteed name is hardwired to dep 0. Naming a position before the first store (anchor − dep < 0) names a non-producer: all bytes come from memory, exactly as naming a PAD null pair **[ambiguity ruling 13]**. |
| chained (3) | dep [3:0] = alias class id (1–15; 0 selects the class-0-only walk); dep [5:4] MBZ. LDOP16 chained is class-0 only. |

**Chained dual walk (O14, ruled — §11).** A chained load of
class k ≠ 0 snapshots **both frontier[k] and frontier[0] at
allocation**, at the same point as its anchor; younger stores
on either chain are never walked. The walk is a **merge-walk**:
the two chains are interleaved by decreasing STA position
(always step the newer chain head; positions compared by age
relative to the anchor, epoch-aware), which is a single-chain
walk over the union k∪0. Per byte, the newest covering store
wins by that position order — bytes already covered are never
overwritten by an older store — and the walk stops at full
byte coverage; bytes still uncovered when both chains exhaust
read from memory, subject to the drain rules. Motivating case:
class-k store S5 covers all 8 bytes of the load and a newer
class-0 store S7 covers bytes 0–3; the value takes bytes 0–3
from S7 and 4–7 from S5. A walk that finished chain k before
checking chain 0 above S5 would return S5's stale bytes 0–3;
the merge order makes that shadowing impossible. The walk
stalls on an entry on either chain whose address has not
arrived, or whose data has not arrived for bytes it covers
that are still uncovered, and walk-budget degradation to
drain behaviour (the unknown-mode wait) applies to the merged
walk unchanged. The budget is microarchitectural and
value-transparent: an implementation may degrade at any point
(any budget, including zero) and the load value must be
identical to the full merge-walk; budget sizing is deferred to
the cycle-level model. A chain entry already committed and
overwritten in the STA ring is exhausted (its bytes are in the
memory image); overwritten before commit is window overflow
(§9.2), never a value change. A walk reaching a real store of a
different alias class than the chain being walked is a compiler
contract breach with undefined result (equalisation produces
only null entries at such positions); hardware need not check
the class, a checked simulator flags it. **[Ambiguity rulings
17, 20.]** A class-0 chained load walks chain 0 only —
no dual walk. Null/PAD entries pass through on either chain
(§7.6, O13). The simulator hook is §9.3, Chain walk.

**Reuse and offset (LDOP.X / STOP.X).** With reuse = 1, the
descriptor does not await a new address-phase write: it binds
to the address of the immediately preceding descriptor of the
same kind (load → previous load, store → previous store) plus
the signed byte offset9. Rules:

- Reuse chains restart at block boundaries: the predecessor
  must be in the same basic block. This is a compiler contract;
  hardware binds to the preceding entry regardless, and a
  cross-block reuse is a contract breach (undefined result),
  not a trap.
- PAD-minted null entries do not become the reuse predecessor:
  reuse binds to the most recent real (non-null) descriptor of
  the same kind (kind = 3 counts as a real load descriptor).
  Reuse with no preceding real descriptor is a contract breach.
  **[Ambiguity ruling 14.]**
- offset is MBZ when reuse = 0 (nonzero is illegal).
- A reuse load allocates a result slot exactly like a normal
  load; load-result distance counts it (§1.1). A reuse
  descriptor's own dependence resolution (mode/dep) applies to
  the reused address unchanged. A reuse kind = 3 descriptor
  is the exception: it allocates no result slot, is not
  counted in load-result distance, and awaits no address
  phase (above).
- Exceptions are per-descriptor: a fault on a reused address
  traps at the reusing descriptor, not the original — except
  kind = 3, which drops silently on any fault (above).

**Phases and pairing.** A non-reuse load descriptor awaits
exactly one hand-13 write; a store descriptor awaits one
hand-14 write (address) and one hand-15 write (data), in either
arrival order (dispatch-tag binding, §9.3). A store's entry is
complete when both phases have arrived, and a store fault is
delivered at descriptor retire only once the entry is complete;
a load fault needs only its address. A store whose data phase
never arrives blocks retire (contract breach) and its fault is
never delivered. **[Ambiguity ruling 15.]** A non-reuse
prefetch-only descriptor (kind 3) likewise awaits one
hand-13 write — consuming a phase ordinal — and no result
is ever produced; a reuse kind = 3 descriptor awaits no
phase write.

**Conditional memory operations (O12, ruled — §11).**
Predicated allocation is deferred: no descriptor form
carries a predicate in v1. The pinned v1 compilation
strategy is branch+PAD equalisation. A conditional store
compiles to a branch around its descriptor and phases on
one path and STPAD (PAD 14, a null pair born ready) on the
other; a conditional load compiles to a branch around its
descriptor and address phase on one path and PAD 13 (a
null load entry carrying the null value, §7.6) on the
other, with a select on the result. STA/LQ allocation
counts therefore stay path-invariant across the join, so
anchors, guaranteed/chained resolution, and chain walks
see the same positions on both paths and already handle
the null entries; speculation is ordinary branch flush.
The cost against true predication is a branch per
conditional memory operation. PAD on the memory hands is
§7.6.

### 7.6 PAD semantics per hand

PAD hand, n (§2.2) advances hand `hand`'s RP by n, minting n
null entries. PAD is fiber-less, carries no lane field, does
not move the fiber-select cursor, and takes effect in
dispatch (program) order, like descriptor allocation. For
the per-lane hands 0–12, PAD advances the hand of the
**fiber-select cursor's lane**; the global hands 13/14 are
shared across lanes and lane-independent. Compiler
discipline: a SETF (or an absolute-fiber long form)
establishes the cursor lane before equalisation pads — the
join prologue already requires this before any relative
form, so per-lane pads ride the same anchor (O13, ruled —
§11).

- Hands 0–12: null rotating slots in the cursor lane (hand
  0: rotating region only — RP0 advances over rotating slots
  only; specials are absolute and unaffected). Null rotating
  slots read as **zero**.
- Hand 13: n null load entries, born ready, each occupying
  a result slot and carrying the null value — **zero** — in it (the
  conditional-load null entry of the branch+PAD strategy,
  §7.5). A null load entry is mode-none-equivalent: it
  triggers no stream, awaits no address phase (and consumes no
  LDA phase ordinal), cannot
  fault, and takes no anchor or class-frontier snapshot
  pair —
  there is no contract to resolve.
- Hand 14: advances STA **and** STD together by n (the
  STPAD of lsq-hands.md), minting n null store pairs, born
  ready. A null STA entry carries **no alias class and no
  chain link**, and PAD 14 updates **no per-class
  frontier** — the frontier table (§9.2) tracks store
  descriptors only. Null pairs are non-producers: a
  guaranteed-mode load naming one takes all its bytes from
  memory, and a chain walk that reaches one passes through
  it, stepping to the next older STA position (step by 1;
  §9.3).
- Hand 15: **illegal** (§10, item 18). Advancing STD alone
  would desynchronise STA/STD ordinal pairing for every
  subsequent store; STD advances only together with STA,
  via PAD 14.

Null values are zero throughout (PAD13 result, PAD rotating
slots). **[Ambiguity rulings 2, 9.]**

### 7.7 PFCONF stream forms

form 2 (PFCONF, §5.2):

| form | Pattern | Parameter reading |
|---|---|---|
| 0 | Affine 1D: base + i·stride | count = element count − 1 (1–4096 elements); stride = signed byte stride per element |
| 1 | 2D tiled | stride = signed byte row stride; count [11:6] = rows − 1 (1–64 rows), count [5:0] = row length in elements − 1 (1–64 elements) **[pin: rows/rowlen packed into count; value−1 encodings, O9 ruled §11]** |
| 2–3 | reserved | illegal in v1 |

The count subfields are value−1 encodings throughout: a
0-row, 0-length, or 0-element pattern is empty and has no
defined meaning, so the field value 0 encodes one row / one
element instead. This applies to the 1D form's count 12 as
well as to the 2D form's two 6-bit subfields, for one
uniform reading of the field. Tiles larger than 64×64 are
split by the compiler across multiple stream configurations
— which costs stream descriptors (only 7 exist), not merely
extra PFCONF instructions. PFCONF's rsv 4 at [63:60] stays
reserved; it is not spent on wider dimensions or on a
granularity field.

**Element granularity** comes from the triggering load, not
from PFCONF: a stream's element size is the size field
(§7.5: B/H/W/D) of the load descriptor that carries its
stream id — a kind = 3 descriptor with stream ≠ 0 triggers
and latches/agrees on granularity exactly as a result-
allocating load does (O15, §7.5). Row length and the 1D element count are in those
elements; stride remains a signed byte stride (per element
in the 1D form, per row in the 2D form), so the 2D address
set is base + r·stride + j·(element size) for r < rows and
j < row length. The granularity is fixed by the first
triggering load after the stream is configured (a PFCONF
clears any previously latched size) and latched in the
descriptor; every load that triggers the stream must agree
on element size. Triggering with a different size is a
compiler contract violation with unspecified hardware
behaviour, not a trap — the compiler must not share one
stream between loads of different element sizes.

Stream ids are 1–7 in PFCONF and in load descriptors
(kind = 3 included) and index the current descriptor
window (§7.10); descriptor stream 0 = none. PFCONF with stream = 0 is illegal. PFCONF
configures the named window descriptor, resets its watermark,
and clears its latched granularity. The trigger fires at
load-descriptor allocation (dispatch), where the stream id
binds to its absolute stack slot and granularity latches, for
result-allocating loads and kind = 3 alike; the kind = 3
one-off fill still issues when its address is known (§7.5).
The watermark advances as fills issue under the hardware
degree policy: the exact advance is implementation-defined,
monotonic within a configuration, and capped at the pattern
total (1D count + 1 elements; 2D rows × row length).
Triggering an invalid descriptor, a descriptor refilled with
a reserved form (≥ 2), or any stream before the runtime
configures pfsp/pflimit is a compiler contract violation with
unspecified hardware behaviour, like a granularity mismatch —
not a trap; a checked simulator flags them.
**[Ambiguity rulings 24–25.]**
The intent bit (PFCONF bit [59]): 0 = demand fills, 1 =
read-for-ownership intent (v1 streams are load-triggered
only; the intent bit applies to load-triggered streams
configured for ownership — store-triggered streams are
deferred, O10 ruled, §11).
Prefetch-streams.md owns the timing/degree policy; this note
pins only the configured state: {form, base value, stride,
count, intent, latched element size (from the first
triggering load; cleared by PFCONF)} per descriptor. How
descriptors are stacked, saved, and bulk-loaded is §7.10.

### 7.8 Calls and jumps

- CALL32: LR := PC + 4; target = PC + offset × 2.
- JMP48: target = src + offset (byte offset); link = 1 writes
  LR := PC + 6.
- CALL.X: target = src + offset (byte offset); link = 1 writes
  LR := PC + 8; link = 0 is a far jump. The set-id field is
  reserved for the compiler-declared indirect target set of
  the parked indirect-target machinery
  (branch-prediction.md); in v1 it is MBZ and nonzero is
  illegal (O11 ruled (split), §11).
- No call or jump reads a fiber field except CALL.X (absolute
  form, fiber-bearing) — CALL32 and JMP48 are fiber-less and
  terminate the cursor's fiber.
- The target operand reads the pre-instruction state: with
  link = 1 and target operand `lr`, JMP48/CALL.X jump to the old
  LR and then write the return address over it. **[Ambiguity
  ruling 21, 2026-12-22.]**

### 7.9 User-mode CSRs and rounding **[O8 ruled (d), 2026-12-21]**

A minimal user-mode CSR mechanism: RDCSR/WRCSR in the SYS64
group (§5.4) access a small set of architectural registers.
These are user-mode state, not privileged control state — the
core is user-mode only and the OS interface remains a call
(ECALL). The defined addresses are the RISC-V ones, to ease
LLVM porting:

| CSR | Name | Access | Semantics |
|---|---|---|---|
| 0x001 | fflags | RW | 5 sticky IEEE exception bits: [4] NV, [3] DZ, [2] OF, [1] UF, [0] NX. |
| 0x002 | frm | RW | 3-bit dynamic rounding mode; values 0–4 (as the rm field: RNE/RTZ/RDN/RUP/RMM). |
| 0x003 | fcsr | RW | Combined view: fflags at [4:0], frm at [7:5]. |
| 0xC00 | cycle | RO | 64-bit core cycle counter. |
| 0xC01 | time | RO | 64-bit wall-clock counter; frequency implementation-defined (a simulator may tie it to cycle). |
| 0xC02 | instret | RO | 64-bit count of retired instructions. |
| 0x7C0 | pfsp | RW | Stream-descriptor stack pointer: byte address of window descriptor 1 in descriptor-stack memory (§7.10). 16-byte aligned. |
| 0x7C1 | pflimit | RW | Descriptor-stack lower bound: PUSH/LDESC may not move pfsp below it (§7.10). 16-byte aligned. |
| 0x7C2 | tcause | RW | Trap cause (§7.11): low 8 bits; written by hardware on trap entry, writable by the handler. |
| 0x7C3 | tfaddr | RW | Trap fault address (§7.11): faulting address for load/store faults, attempted pfsp for descriptor-stack overflow, else 0. |
| 0x7C4 | tepc | RW | Trap return PC (§7.11): faulting instruction/descriptor PC, or next PC for ECALL/EBREAK. |
| 0x7C5 | tvec | RW | Trap vector: handler PC, set by the runtime; trap entry sets PC := tvec (§7.11). |
| 0x7C6 | tcursor | RW | Saved fiber-select cursor (§7.11): low 8 bits (lane 3 + fiber 5); TRET restores the cursor from it. |
| all else | — | — | Reserved. |

pfsp/pflimit and the trap CSRs sit in the RISC-V custom
read/write CSR range (0x7C0–0x7FF) because they have no
user-mode RISC-V counterpart; the rest of the map keeps
RISC-V addresses. **[Descriptor stack, 2026-12-21; trap
CSRs O16 ruled (a), 2026-12-22.]**

Rules:

- RDCSR zero-extends the CSR value into the placement fiber's
  register. WRCSR writes the src1 value: for fflags only bits
  [4:0] are taken, for frm bits [2:0], for fcsr bits [7:0],
  for tcause and tcursor bits [7:0]; tfaddr, tepc, and tvec
  take the full 64 bits. Higher written bits are ignored
  where a width is stated.
- Reading an undefined CSR traps (illegal instruction).
  Writing a read-only CSR (cycle/time/instret) traps. Writing
  frm, or the frm field of fcsr, with a value of 5–7 traps
  (§10, item 16).
- Reset state: SP = LR = TLS pointer = 0, hand write counters,
  fiber registers, result/descriptor counters, and cursor zero
  (PC is the platform entry point; the runtime owns stack/TLS/
  handler setup) **[ambiguity ruling 6]**; frm = RNE (0),
  fflags = 0, pfsp = pflimit = 0
  (descriptor stack unconfigured: any PUSH/LDESC traps as
  overflow until the runtime sets pfsp/pflimit at thread
  start, TLS-like, and PFCONF, a stream trigger, or POP in
  that state is a contract violation; pfsp = pflimit = 0 is
  the unconfigured sentinel, so writing both back to zero
  returns to it — ambiguity ruling 25), and tcause = tfaddr =
  tepc = tvec = tcursor = 0 (no handler installed: a trap before the
  runtime sets tvec transfers to PC 0 — installing tvec is
  part of thread setup, §7.11). Counters are
  monotonic and are not restored on flush or context switch
  (the runtime may snapshot them for accounting; it cannot
  write them).
- fflags accumulates: each FP operation ORs its IEEE
  exception flags into fflags. The accumulation is precise
  with respect to flush — flags from FP operations on a
  flushed path never become visible, as if accumulation
  happened in program order at retire.
- Rounding model: FP-ARITH and FP-CHAIN carry a static rm
  field, with rm = 7 (DYN) selecting frm (§7.4). RR3 FMA and
  the FCVT conversions have no rm field and are
  always-dynamic: they round per frm.
- Ordering: accesses to the same CSR are program-ordered. A
  write to frm (or fcsr) is ordered against FP issue: an FP
  operation's rounding mode is frm as of its issue, so
  operations issued before the write use the old mode and
  those issued after use the new one; an implementation may
  serialise FP issue around a frm write (fesetround is a
  barrier in practice). A read of fflags/fcsr observes the
  accumulated flags of all FP operations older than the
  RDCSR in program order; a write to fflags/fcsr is likewise
  ordered, so younger FP operations accumulate onto the
  written value. A WRCSR on a flushed path has no effect:
  frm and pfsp are branch-checkpointed (§7.11), so a
  speculative write is undone by the squash restore; writes
  to the remaining CSRs (fflags/fcsr flag bits, pflimit,
  trap CSRs) are commit-point-only and a flushed write
  never becomes visible at all.
- CSR state is per thread, not per lane (like LR/SP/TLS,
  §9.2): FP operations in any lane use the one frm and
  accumulate into the one fflags. Save/restore across a
  context switch is the runtime's job, via RDCSR/WRCSR
  (§7.12 inventory) — for the descriptor stack that is pfsp + pflimit
  plus the window-writeback protocol of §7.10 (the window
  is dirty cached state; the two CSRs alone do not save
  it), and writing pfsp refills the window from stack
  memory (§7.10) with no writeback of the old window, even
  when the written value equals the current pfsp
  (ambiguity ruling 27).

### 7.10 Stream-descriptor stack, PUSH/POP, and LDESC **[2026-12-21]**

Design record: user-proposed and accepted 2026-12-21
(prefetch-streams.md owns the rationale). Problem: with a
flat 7-descriptor file, a stream cannot survive large code
distance — id contention across regions, watermark loss
across calls, invalidation on context switch. The fix is a
memory-backed descriptor stack with a sliding window, in
the register-window pattern.

**Window and stack memory.** Descriptor-stack memory is an
array of 16-byte descriptor slots in the thread's memory.
`pfsp` (CSR 0x7C0) is the byte address of window descriptor
1; window descriptor i (1–7) lives at pfsp + (i−1)×16.
Stream ids in PFCONF and load descriptors index this window
(id 0 = none, as before). Hardware caches the window; the
memory image is the architectural backing store and is
coherent at PUSH/POP/LDESC commit and WRCSR-pfsp
boundaries (spill writeback is commit-ordered, below) —
between boundaries hardware may cache descriptor state
(including the watermark) without writing through, and a
program reading descriptor-stack memory directly sees
unspecified (possibly stale) contents. The stack region is
runtime-owned: program loads/stores aliasing it are a
contract violation, and spill/refill traffic sits outside
the STA/LQ contract sequence by design — no contract mode
orders against it. Descriptor state is hint state
throughout: stale, corrupted, or forged contents can cause
useless prefetches, never wrong execution, because
prefetches are non-binding fills that drop on fault (§7.7,
prefetch-streams.md) **and fill only from cacheable pages**:
the engine checks the TLB page attributes, and a
non-cacheable/MMIO address drops silently, RFO intent
included — a forged descriptor can never provoke a device
read. (MMIO ordering itself remains deferred, O5 ruled,
§11; this rule only keeps prefetches out of MMIO space.)

**PUSH n / POP n** (SYS16/SYS32 sysops, §2.8; n = 1–8)
shift the window over the stack:

- PUSH n: pfsp := pfsp − n×16. The n descriptors entering
  the window at ids 1–n are fresh slots and are invalidated
  in the window and in their stack image (for PUSH 8 the
  eighth entering slot, below the window, is invalidated
  likewise);
  descriptors formerly at ids 1–(7−n) remain visible at ids
  n+1–7 (deterministic overlap — a caller that allocates its
  most-live streams at low ids keeps them visible, renumbered
  by +n); descriptors formerly at ids (8−n)–7 leave the
  window and are preserved in stack memory above it, full
  state including watermark. If pfsp − n×16 < pflimit, or
  pfsp < n×16 at all (unsigned underflow, including the
  reset state), PUSH traps (descriptor-stack overflow, to
  the runtime, which may grow the stack) with no state
  change and tfaddr the attempted pfsp pfsp − n×16 modulo
  2^64. **[Ambiguity ruling 29.]**
- POP n: pfsp := pfsp + n×16, discarding window ids 1–n and
  refilling the window from stack memory; descriptors that
  left the window at the matching PUSH resume with their
  saved state and watermark — a stream that survives a call
  resumes prefetching where it left off. There is no upper
  bound and no POP underflow trap (there is no top-of-stack
  CSR to check against): popping more than was pushed is a
  compiler contract violation (unbalanced POP) whose window
  contents are unspecified hint garbage, never wrong
  execution; POP in the reset state is the same violation
  with known-zero depth. A checked simulator flags the
  detectable reset-state case; after WRCSR pfsp the depth is
  runtime-owned and a legitimate context-restore POP 8 is
  indistinguishable from an unbalanced POP, so the mechanical
  refill is what executes. **[Ambiguity ruling 26.]**

**Push discipline.** The entering region pushes — push
ownership is the entering region's, never the caller's —
and the push count n is set by the entering region's own
descriptor need (how many fresh ids it will configure),
not by the caller's live set. A contiguous window shift
cannot protect an arbitrary live set, and does not need
to: caller descriptors at high ids spill to stack memory
with full state including watermark and resume on POP, so
survival is never at stake. What the shift decides is
*visibility*: caller ids 1–(7−n) remain in the window,
renumbered by +n, and stay triggerable during the inner
region; spilled ids are not triggerable until POP. Id
placement by lifetime class therefore matters only where
a caller stream must remain triggerable during callee
execution (allocate those at low ids); otherwise the cost
of a push is spill/refill traffic (16 bytes per spilled
descriptor each way), and the compiler pushes only where
the region needs descriptors of its own. Id allocation is
per-region from 1, constrained only by that visibility
choice.

**Boundary coherence.** At PUSH/POP/LDESC commit the whole
window image in stack memory is coherent, not only the
descriptors leaving the window: a renumbered survivor updated
while visible (watermark advance, PFCONF at its renumbered
id) must resume through its stack slot on POP, so its updates
are written back at the boundary. LDESC template and sparse
slot images are likewise in stack memory at LDESC commit.
Between boundaries PFCONF/trigger updates may dirty the
cached window only. WRCSR pfsp is the exception: it refills
the window from stack memory with no writeback, so a skipped
window writeback loses the dirty top window as pinned below.
**[Ambiguity ruling 27.]** Spill/refill traffic itself has no
fault cause: the stack region is runtime-owned and assumed
mapped, and an unmapped region is a runtime obligation
failure, not a trap path for hint state. A refilled image
keeps its fields as stored (rsv ignored): a valid descriptor
with form ≥ 2 is inert until overwritten or invalidated
(triggering it is a contract violation, §7.7), and a
watermark above the pattern total is preserved and never
advances. **[Ambiguity ruling 28.]**

**Speculation and binding.** pfsp moves speculatively in
program order at dispatch and is branch-checkpointed
(§9.3), so a flushed PUSH/POP/LDESC leaves no window
state. Descriptor-stack *memory writes* — spill writeback
of descriptors leaving the window — are **commit-ordered**:
they happen only when the PUSH/LDESC commits, in program
order, never speculatively; a speculative PUSH must not
write stack memory a flush cannot unwrite. Stream ids
bind to **absolute stack slots at dispatch**: a triggering
load binds to pfsp + (id−1)×16 as of its allocation, and
a PFCONF binds its target slot at its dispatch (not when
its base source arrives), so a later PUSH/POP — or a flush
and re-dispatch — cannot retarget either to a different
descriptor. PUSH/POP are fiber-less and do not move the
cursor.

**LDESC n** (§5.5; n = 1–7) is PUSH n plus bulk setup: it
loads n literal templates from the instruction stream into
window descriptors 1–n. Each template is 64 bits:

| Bits | Field | Notes |
|---|---|---|
| [63:32] | offset 32 | signed byte offset; base = src1 value + offset |
| [31:20] | count 12 | as PFCONF (§7.7, value−1 encodings) |
| [19:4] | stride 16 | signed byte stride, as PFCONF |
| [3:2] | form 2 | as PFCONF; 2–3 illegal |
| [1] | intent 1 | as PFCONF |
| [0] | valid 1 | 0 = leave the slot invalid (sparse setup) |

Sum: 32 + 12 + 16 + 2 + 1 + 1 = 64 ✓. One runtime base
(src1) serves the whole group, with per-template offsets —
the multi-field streaming case over one allocation;
unrelated bases use PFCONF or several LDESCs. Loading a
template resets the descriptor's watermark and clears its
latched granularity (granularity still comes from the first
triggering load, O9 ruled — the template does not carry
it). If the PUSH part would overflow, LDESC traps whole:
no window shift, no template loaded. LDESC issues as a
member of its placement fiber and waits for src1 like
PFCONF waits for its base source. The matching POP n at
region exit restores the caller's descriptors.

**Descriptor memory format** (stack spill image, 16 bytes,
little-endian):

| Bits | Field | Notes |
|---|---|---|
| [127:112] | rsv 16 | written zero; ignored on refill |
| [111:99] | watermark 13 | linearised element position prefetched up to (1D: element index; 2D: r×rowlen + j), 0–4096 |
| [98] | gran-valid 1 | latched granularity present |
| [97:96] | granularity 2 | latched element size (B/H/W/D), §7.7 |
| [95] | valid 1 | descriptor configured |
| [94] | intent 1 | as PFCONF |
| [93:92] | form 2 | as PFCONF |
| [91:80] | count 12 | as PFCONF |
| [79:64] | stride 16 | signed byte stride |
| [63:0] | base 64 | stream base address |

Sum: 16 + 13 + 1 + 2 + 1 + 1 + 2 + 12 + 16 + 64 = 128 ✓.
The watermark is saved and restored — that is the point of
the stack. The usefulness counter and degree state are
microarchitectural, are not saved, and reset on refill.

**Runtime and context switch.** The runtime allocates the
descriptor-stack region and sets pfsp/pflimit at thread
start (TLS-like): pfsp near the top of the region (window
descriptors occupy pfsp..pfsp+112), pflimit at its bottom.
The top window is dirty cached state, so the two CSRs
alone do not save it: context-switch survival requires a
**window writeback** before pfsp/pflimit are saved. There
is no dedicated writeback operation; the mechanism is a
runtime PUSH 8 before the switch, which spills the whole
window (all 7 descriptors, watermarks included) into stack
memory above the shifted pfsp — the runtime must keep
128 bytes of headroom below the live pfsp for this, or
accept the overflow trap. The runtime then saves the
shifted pfsp + pflimit; on restore it writes them back
(WRCSR pfsp refills the window from stack memory; WRCSR
pflimit sets the bound) and POPs 8, refilling the saved
window with watermarks intact. A runtime that skips the
writeback loses the top window only — descriptors below
the window survive in stack memory — which is hint loss,
never incorrectness; but the survival claim (streams as
persistent hints across context switches, superseding
invalidate-on-context-switch) holds only with the
writeback. The same obligation applies wherever frames
are abandoned without POP: pfsp must be saved/restored
alongside SP by setjmp/longjmp, exception unwinding, and
coroutine switching, or the window depth leaks. Trap
entry/return is pinned in §7.11 (O16 ruled (a)); context
save/restore in general — inventory, SETSP/SETLR, ECALL
ABI — is §7.12 (O17 ruled (a)), and this paragraph pins
the descriptor-stack part of that protocol. Writing pfsp or pflimit with a
non-16-byte-aligned value traps (§10).
Stream use before the runtime configures the stack (PFCONF,
a stream trigger, POP, while pfsp = pflimit = 0) is a
contract violation a checked simulator flags, except that
PUSH/LDESC overflow traps as specified above
(ambiguity ruling 25).

### 7.11 Checkpoint-or-commit state model and traps **[O16 ruled (a), 2026-12-22]**

**The model.** Every piece of ISA-visible state is in
exactly one of two classes:

1. **Checkpointed by hardware** at branch dispatch and
   restored on squash. Speculative updates are visible to
   younger speculative execution and are undone by the
   restore.
2. **Commit-point-only.** Speculative updates never become
   visible; the state changes only when the updating
   instruction commits (retires), in program order.

Hint state (stream-descriptor window contents and
watermarks, §7.10) is in neither class: it is not
ISA-visible correctness state, and losing it on a squash
is hint loss, never incorrectness. The counters
(cycle/time/instret) are likewise outside the model:
monotonic, never restored (§7.9).

**Positional state needs no value checkpointing.** Hand
values are shadowed in the ring, Clockhands-style: a
speculative write goes to a fresh position (RP advances),
the older values it shadows remain in their entries, and
restoring RP on squash makes the shadowed values current
again — distance naming only ever reaches back from the
restored RP, so flushed positions are future allocation
targets, overwritten before any read can name them. The
same holds for load-result slots (restore the allocation
counter; flushed slots are reallocated before they are
read). Soundness condition: allocation must not wrap onto
a slot still nameable from the oldest live checkpoint —
a hand write (or result-slot allocation) that would
overwrite a shadowed value reachable by distance from a
live checkpoint RP stalls (wrap-pinning backpressure)
until that checkpoint commits or squashes. Readiness
follows the counters: confirmed-ready bits at or below a
checkpoint RP were set by older instructions and stay
valid across the squash; speculative-ready bits set by
flushed writes, and speculative-ready debt tags held by
flushed consumers, are cleared/cancelled by the restore
(epoch compare against the checkpoint). LSQ entries
allocated after the checkpoint are deallocated; a phase
fill delivered by a flushed instruction into an older
entry is revoked with it (the entry returns to awaiting
that phase), so phase-arrival state needs no checkpoint
either.

**Per-branch checkpoint inventory** (logical contents;
hardware may save an item lazily on its first speculative
modification after the checkpoint, which is
indistinguishable):

- Write counters W[h] — equivalently RP — for hands 0–12,
  all lanes (§9.2: the counters are the state).
- STA/STD/LQ allocation pointers and their epochs.
- The per-class frontier table (16 × (7-bit position +
  valid), §7.5).
- `pfsp` (§7.10; descriptor-stack memory writes are
  commit-ordered, so the stack image needs no restore,
  and the window is refilled from it at the restored
  pfsp — unspilled window configuration may be lost,
  hint loss only).
- Fiber head state, per fiber: head position and chain
  value. The fiber is the replay unit (fiber-issue.md);
  squash restarts each affected fiber from its
  checkpointed head. (Chain values are overwritten in
  place, unlike hand slots, so they cannot ride the
  shadowed-ring argument and are checkpointed as values.)
- The fiber-select cursor (8 bits). Restoring it makes
  the squash state exact; it does not remove the block
  prologue discipline (isa-outline.md) — the redirect
  target still establishes its own cursor with SETF or a
  long absolute form, because the restored cursor is the
  one at the branch, not the target's.
- `frm` (3 bits), so a speculative WRCSR frm is visible
  to younger FP issue (mode sampled at issue, §7.9) and
  undone by squash.
- LR, SP, and the TLS pointer (in-place specials written
  by CALL/SETLR, the stack-adjust class/SETSP, and SETTLS;
  §7.12). A speculative SETSP/SETLR is undone by the
  squash restore like any checkpointed write.

**Commit-point-only state** includes: `fflags`
accumulation (precise under flush, §7.9 — flags from
flushed FP operations never become visible, as if
accumulation happened at retire; the flag bits of a
WRCSR fcsr likewise, while its frm bits are
checkpointed as above); descriptor fault delivery (a
fault is recorded in the entry and raised at the
descriptor's retire, never at a reader, §7.5); stores
applying to memory (at descriptor retire with both
phases arrived, §9.3); descriptor-stack spill writeback
(§7.10); WRCSR writes to `pflimit` and the trap CSRs;
and the trap-entry writes to tcause/tfaddr/tepc/tcursor
themselves. A flushed instruction in this class has no
effect whatsoever.

**Trap state** lives in CSRs (§7.9): `tcause` (0x7C2),
`tfaddr` (0x7C3), `tepc` (0x7C4), `tvec` (0x7C5),
`tcursor` (0x7C6), continuing the custom range after
pfsp/pflimit. Causes:

| tcause | Cause | tepc | tfaddr |
|---|---|---|---|
| 0 | Illegal instruction (incl. CSR violations, §10 item 16) | faulting instruction | 0 |
| 1 | Load fault (at descriptor retire) | faulting descriptor | faulting address |
| 2 | Store fault (at descriptor retire) | faulting descriptor | faulting address |
| 3 | ECALL | next instruction | 0 |
| 4 | EBREAK | next instruction | 0 |
| 5 | Descriptor-stack overflow (PUSH/LDESC) | faulting instruction | attempted pfsp (pfsp − n×16) |
| 6 | Instruction-fetch fault (odd PC, or unmapped/non-executable fetch) | faulting PC | faulting PC |
| 7+ | Reserved (incl. any future interrupt cause; no interrupt delivery is defined in v1) | — | — |

Fetch faults (cause 6) are taken before decode: an odd PC
faults without fetching, and a fetch crossing into a faulting
region faults at the first faulting parcel, with tepc = tfaddr =
that parcel's address for a crossing fetch and the PC itself
otherwise. **[Ambiguity ruling 7.]**

**Trap entry** is precise and commit-ordered: it happens
at the trapping instruction's commit point (descriptor
retire for load/store faults), older instructions have
committed, younger speculative state is squashed by the
checkpoint machinery above, and the architectural state
the handler sees is exactly the program-order state at
the trap. For faults, illegal instructions, and overflow
the trapping instruction itself has not taken effect
(state is as of just before it, so TRET re-executes it —
for a descriptor, re-dispatch allocates a fresh entry and
the phase writes after it in the stream re-execute with
it); for ECALL/EBREAK the instruction is consumed and
tepc names the next instruction. Hardware writes tcause,
tfaddr, and tepc per the table, writes tcursor with the
fiber-select cursor in program order at the trap point
(the cursor the resumed stream expects), sets PC := tvec,
and resets the cursor to 0 — the handler establishes its
own cursor (SETF or a long absolute form) before any
relative form, as at any block entry. Reset state is
tvec = 0: a trap before the runtime installs a handler
transfers to PC 0, so installing tvec is part of thread
setup, alongside pfsp/pflimit and TLS. There is one trap
save set and no nesting protection: a trap taken inside
the handler overwrites tcause/tfaddr/tepc/tcursor, so a
handler that may itself trap (or call code that may) saves
the trap CSRs first, via RDCSR, and restores them via
WRCSR before returning. The handler may adjust tepc or
tcursor by WRCSR (e.g. to skip a faulting instruction);
TRET uses the values as they stand.

**Trap return** is TRET, sysop 22 at all three SYS
widths (§2.8, §3.6, §5.4; fiber-less, all other fields
MBZ): PC := tepc and cursor := tcursor, resuming
mid-block — the one path that does so, which is why the
cursor is saved at all. TRET does not clear the trap
CSRs. Executing TRET outside a handler is not illegal;
it transfers to whatever tepc/tcursor hold (reset: PC 0,
cursor 0) — keeping them meaningful is the runtime's
contract, as with tvec.

### 7.12 Stack switching, context-switch inventory, ECALL ABI **[O17 ruled (a), 2026-12-22]**

**SETSP / SETLR.** Arbitrary SP and LR values are written
only by the designated SYS64 forms SETSP (sysop 23) and
SETLR (sysop 24), §5.4: SP/LR := src1 value, fiber-less,
cursor unmoved. This is the special-write policy applied
uniformly — each special has designated writers, never the
destination field: SP by the stack-adjust class
(incremental, §7.2) and SETSP (arbitrary); LR by CALL
(side effect) and SETLR (arbitrary); TLS by SETTLS. A
SETSP/SETLR write is program-ordered against reads of the
special (operand reads of `sp`/`lr`, stack-adjusts, CALL
link writes): older instructions see the old value,
younger see the new one; an implementation may serialise
around them (they sit at switch points, not in hot code).
Both are branch-checkpointed state (§7.11 inventory), so
a speculative SETSP/SETLR is undone by squash. Descriptor
allocation does not read SP — stack-relative addresses are
computed by ordinary instructions reading the `sp` operand
into address phases — so no descriptor-ordering rule is
needed beyond program order of the operand reads
themselves. SETLR exists because the inventory below is
otherwise not restorable: LR is readable as an operand but
CALL is its only other writer and writes a fixed
PC-relative value, so a saved LR (longjmp, coroutine
resume) could never be put back.

**Context-switch state inventory.** The complete
per-thread architectural state a context switch must
account for, and the mechanism for each item. Save/restore
is the runtime's job with existing instructions; there is
no dedicated save/restore instruction. At a cooperative
switch point (call boundary) the *live subset* is the
ABI's choice — the inventory is what may be live, not
what must be moved.

- **Hand windows** (hands 0–12, all lanes): the live
  values, read as ordinary distance operands in each lane
  (SETF to the lane first) and stored with ordinary
  descriptor + phase writes; restored by republishing the
  saved values in their original write order (DUAL/HAND
  destinations), with PAD filling unwritten positions, so
  distance relations — not absolute counter values — are
  re-established. Which hands/distances are live is the
  ABI's callee-saved decision.
- **Fiber chain values / head state**: chain value per
  live fiber, read via the `fib` special operand with the
  cursor on that fiber, restored by an ordinary
  fiber-register write. At a cooperative switch point
  fibers are quiescent and head position is the resume-PC
  convention below; a switch that must capture in-flight
  fiber progress is a trap-handler save, not a cooperative
  switch.
- **Fiber-select cursor**: read by RDCURSOR (spec 3,
  §2.7), restored by SETF (or a long absolute form).
- **SP / LR / TLS pointer**: read as the `sp`/`lr`
  operands and RDTLS; restored by SETSP / SETLR / SETTLS.
- **Resume PC**: not architectural state to read — the
  runtime saves the return address it will resume at
  (conventionally the saved LR or an explicit slot) and
  resumes with an indirect jump (JMP48/CALL.X link = 0).
- **`frm` / `fflags`**: RDCSR/WRCSR `fcsr` (§7.9).
- **`pfsp` / `pflimit` + descriptor window**: the §7.10
  writeback protocol (runtime PUSH 8, save shifted
  pfsp + pflimit, restore by WRCSR + POP 8). Skipping the
  writeback loses the top window only (hint loss).
- **Trap CSRs**: `tvec` is per-thread handler state and
  is saved/restored (RDCSR/WRCSR) whenever the handler
  differs per thread; `tcause`/`tfaddr`/`tepc`/`tcursor`
  are handler state, saved only if the switch can happen
  inside a handler (§7.11 nesting rule).
- **Counters** (`cycle`/`time`/`instret`): monotonic,
  never saved or restored (§7.9).

Consequences, as conventions the runtime can now write:
**longjmp** is SETSP to the saved stack pointer, SETLR to
the saved link register, pfsp restore (§7.10 obligation),
and an indirect jump to the saved return address — LR is
restored by SETLR, never by a destination field.
**Coroutine / green-thread switch** is the inventory's
live subset saved at a call boundary, SETSP to the other
stack, and an indirect jump to its resume point.
**Preemptive switch** enters through the trap path
(§7.11): the handler saves the inventory (trap CSRs
included) and TRETs into the next thread's restored
state.

**ECALL ABI (minimal).** ECALL traps with tcause = 3
(§7.11); the handler is runtime/OS-interface code at
`tvec`. Arguments travel in the mailbox hand (hand 0) of
the cursor lane at the ECALL point. The caller publishes
arguments first and the syscall number last, so at the
ECALL instruction the most recent hand-0 rotating writes
are, by distance: **0 = syscall number, 1 = arg0,
2 = arg1, …, 6 = arg5** (at most six arguments; wider
interfaces pass a pointer argument). The handler reads
them as `h0.0`–`h0.6` after establishing the cursor lane
from `tcursor`. The handler publishes exactly one return
value to the same hand 0 before TRET; on resume the
caller reads it at **distance 0** (the number/argument
slots shift to distances 1–7 and are dead). Error
convention is negative-errno style: a return value in
[−4095, −1] is −errno; any other value is a successful
result. Syscall numbers are runtime-defined; this ABI
pins only the transport. The handler preserves all other
architectural state it does not deliberately change (it
saves what it uses, per the inventory above); the
mailbox publication itself is the one defined clobber.

## 8. LLVM MC-layer notes

### 8.1 Operand classes

| Class | Bits | Encoding | Range / notes |
|---|---|---|---|
| `SrcFull` | 10 | §1.1 | locality, hand|lane, distance |
| `SrcShort` | 7 | §1.2 | RR32 src2 only; local, distance ≤ 7 |
| `Dst` | 6 | §1.3 | mode + payload |
| `FiberDelta1/2/3` | 1/2/3 | §1.4 | unsigned, forward only |
| `FiberAbs` | 8 | §1.4 | lane 3 + fiber 5 |
| `Imm5Chain` | 5 | §7.1 | per-funct reading |
| `Imm7` | 7 | §1.5 | signed or zero-extended per op |
| `Imm16` | 16 | §1.5 | |
| `Imm42` | 42 | §1.5 | sign-extended |
| `BrOff8` | 8 | parcels | −128..+127 |
| `BrOff15` | 15 | parcels | −16384..+16383 (BR32; no prior field, O11) |
| `BrOff14` | 14 | parcels | −8192..+8191 |
| `CallOff26` | 26 | parcels | ±64 MiB |
| `JmpOff24` | 24 | bytes | added to target operand |
| `CallXOff32` | 32 | bytes | added to target operand |
| `DescSize/Kind/Mode` | 2 each | §7.5 | |
| `DescStream` | 3 | §7.5 | 0 = none |
| `DescClass` | 4 | §7.5 | stores only |
| `DescDep` | 6 | §7.5 | mode-interpreted |
| `DescOffset9` | 9 | §7.5 | signed bytes |
| `PFStride` | 16 | §7.7 | signed bytes |
| `PFCount` | 12 | §7.7 | per form; value−1 encodings (1D: 1–4096 elements; 2D: rows/rowlen each 1–64) |
| `CsrNum` | 12 | §7.9 | defined addresses only; named or numeric |
| `PushCnt` | 3 | §2.8 | PUSH/POP count 1–8, encoded in the sysop value |
| `LdescCnt` | 3 | §5.5 | LDESC template count − 1 (1–7 templates) |
| `PadHand/PadCnt` | 4 / 5 | §2.2 | hand 0–14 (15 illegal, §10 item 18); n 0–31, 0 = no-op |

### 8.2 Assembler syntax conventions (assumed)

- Full operand: `h<hand>.<dist>` (e.g. `h3.5`); remote:
  `L<lane>.<dist>` (that lane's hand 0). Specials by name:
  `zero` (h0.31), `fib` (h0.30), `sp` (h0.29), `lr` (h0.28).
  Short operand: `s<hand>.<dist>`.
- Load-result window operands are written with their encoding
  hand: `h13.<d>` / `h14.<d>` / `h15.<d>` read the window at
  combined distance (§1.1) — the assembler does not translate;
  the compiler emits the (hand, distance) pair that encodes the
  combined distance it wants.
- Destination: omitted = FIBER. `&h<n>` appended for DUAL
  (fiber + hand n), `>h<n>` for HAND-only. Memory phase writes
  are ordinary destinations naming h13/h14/h15.
- Branches: `brz <pred>, <label>` / `brnz <pred>, <label>`
  (BR32, `BrOff15`); BR32 has no prior operand. The BR.CMP
  prior field and the CALL.X set-id field are not written in
  v1 syntax — the assembler emits them as zero (MBZ, O11).
- Fiber placement prefix: `@+<k>` for a delta, `@<lane>.<fiber>`
  for an absolute placement (SETF and long forms). A block
  prologue is written `setf <lane>.<fiber>`.
- PAD: `pad h<hand>, <n>` (n = 0–31). Hand 15 is rejected
  by the assembler (illegal encoding, §10 item 18). For
  hands 0–12 the lane is the fiber-select cursor's lane at
  that point in the stream (§7.6) — the syntax names no
  lane, so the compiler must have established the cursor
  lane (SETF / absolute form) before the pad.
- Descriptors: `ldop.<size>.<mode>`, `stop.<size>`, with
  `.x` for the extended forms and bracketed fields for
  dep/class/reuse, e.g. `ldop.x.w.guaranteed [dep=3]`,
  `stop.x.d [class=2, link=5]`, `ldop.x.b.none [reuse, off=-8]`.
- CSR access: `rdcsr <csr>` (writes the placement fiber
  register) and `wrcsr <csr>, <src>`, with the fiber placement
  prefix as usual; `<csr>` is a defined name (`fflags`, `frm`,
  `fcsr`, `cycle`, `time`, `instret`, `pfsp`, `pflimit`,
  `tcause`, `tfaddr`, `tepc`, `tvec`, `tcursor`) or a
  numeric address.
- Trap return: `tret` (sysop 22, §7.11); `ecall` / `ebreak`
  are sysops 0 / 1. The assembler emits the 16-bit SYS form
  unless a wider form is forced.
- Special writes/reads: `setsp <src>` / `setlr <src>`
  (SYS64 sysops 23/24, §7.12), `settls <src>` (sysop 3);
  `rdtls` / `rdlane` / `rdpc` / `rdcursor` are the RDSPEC
  spec values 0–3 (§2.7), writing the placement fiber
  register with the usual placement prefix.
- Descriptor stack: `push <n>` / `pop <n>` (n = 1–8). LDESC:
  `ldesc <src>, <n>` followed by n template lines
  `.pfdesc form=<f>, stride=<s>, count=<c>, off=<o>[, intent=rfo]`
  which the assembler packs into the literal block; the
  instruction's size is 8 + 8n bytes and no branch target may
  fall inside the block.

### 8.3 Pseudos and expansions

| Pseudo | Expansion |
|---|---|
| `mov dst, src` (32-bit) | RI32 ADDI with imm 0 (full src in src1) |
| `mov dst, src` (48-bit) | RR48 ADD with src2 = `zero` |
| `neg dst, src` | RR32/RR48 SUB with src1 = `zero` |
| `nop` | PAD h1, 0 |
| `ret` | JMP48 target = `lr`, offset 0, link 0 |
| `call <sym>` | CALL32 if in range, else LI64 + CALL.X sequence (linker-relaxed) |
| `li dst, imm` | imm ∈ [−64, 63]: RI32 ADDI from `zero`; imm ∈ [−2^15, 2^15): RI48 ADDI from `zero`; imm ∈ [−2^25, 2^25): LI48; else LI64; wider or multi-piece constants: LI64 + RI48/CHAIN sequences chosen by the assembler |
| `addsp imm` | RI32/RI48 ADDI, dst = SPEC/SP, src1 = `sp` (§7.2) — the only SPEC form |
| `ld/st` of a static address | PC-relative: `rdpc` writes the PC base into the fiber register (§2.7) and an immediate form applies the offset into a hand; or the address is materialised absolutely via `li` into a hand — then descriptor + phase writes either way |

There are no load/store instructions other than the
descriptors: a "load" in the backend is an LDOP(.X) plus its
hand-13 phase write (emitted by the instruction scheduler where
the address is produced) plus window reads at the use points.

CSR access maps directly onto RDCSR/WRCSR (§5.4, §7.9):
LLVM's CSR read/write intrinsics lower to them with the
RISC-V CSR numbers unchanged. The C `fenv` surface is
`fesetround` = WRCSR frm, `fegetround` = RDCSR frm,
`fetestexcept` = RDCSR fflags, `feclearexcept` = WRCSR
fflags. The compiler emits rm = 7 (DYN) for FP-ARITH/FP-CHAIN
operations by default, so `fesetround` is honoured; a static
rm is emitted only under rounding-math assumptions that permit
it. FMA and FCVT always read frm, so they honour
`fesetround` unconditionally. Saving and restoring fcsr
across a context switch is the runtime's job, via RDCSR/WRCSR
alongside the TLS pointer and the fiber-select cursor
(full inventory §7.12).

Stream-descriptor allocation is local to a region (§7.10):
the entering region owns the push — the backend assigns
ids from 1 within the region, emits PUSH n at region entry
where n is the region's own descriptor need (LDESC when
several streams share one runtime base — one dispatch slot
and a literal block instead of n PFCONFs), and POP n at
exit. The push count is not sized to the caller's live
set: caller high ids spill to stack memory with their
watermarks and resume on POP regardless; only caller
streams that must stay triggerable during the region need
low-id placement (they remain visible, renumbered by +n).
The MC layer must size LDESC as 8 + 8n bytes in
branch-offset computation and must not relax or split across
its literal block.

## 9. Simulator notes

### 9.1 Decode order

1. Fetch parcel 0; length from bits [1:0]; fetch remaining
   parcels. For LDESC (§5.5), the header's cnt field gives
   the literal-block size: total length 8 + 8n bytes, and
   the templates are data, never decoded.
2. Extract the opcode field at bit 2 (width per class; for
   CALL32 and RR3, decode the aligned pair in the wider field).
3. Select the format from the opcode map (§6); extract fields
   per §2–§5; check MBZ bits and the illegal-encoding rules
   (§10) — violations trap as illegal instruction before any
   state change.
4. Fiber-bearing forms compute their fiber (delta from the
   cursor, or absolute) and re-base the cursor at decode.

### 9.2 Architectural state

Per lane (× 8):

- Write counters W[h] for hands 0–12 (monotonic); the value at
  distance d is write #(W[h] − d), held in slot (W[h] − d) mod
  depth(h). Depths: hand 0 rotating region 28 (specials are
  separate registers, not slots), hands 1–12: 32. A read with
  d ≥ W[h] or d ≥ depth is a contract breach (undefined value;
  a checked simulator should flag it).
- RP per hand is W[h] mod depth(h) — the counters are the
  state; RPs are derived.
- Fiber registers: 32 per lane, one per fiber, plus fiber
  head state (head position + chain value) per fiber — the
  replay unit, branch-checkpointed (§7.11).
- Hand slot values are shadowed in the ring: speculative
  writes take fresh positions and older values remain until
  overwritten; allocation stalls rather than overwrite a
  slot still nameable from a live checkpoint (§7.11).
- Scoreboard: two bits per hand slot and per fiber register —
  speculative-ready and confirmed-ready (fiber-issue.md).
- Specials: LR, SP, TLS pointer per thread (not per lane —
  specials live in every lane's hand 0 as views of the thread's
  values **[pin]**); lane id is a constant per lane.

Global:

- Fiber-select cursor (8 bits): branch-checkpointed, and
  saved to tcursor on trap entry (§7.11).
- Per-class frontier table: 16 × (7-bit STA position + valid) =
  128 bits. Updated at store *descriptor* allocation only;
  PAD 14 null pairs carry no class and update no frontier
  (§7.6).
- Capacities (load entries 96, store entries 64, live
  descriptors 160, hand-ring depths) are implementation
  parameters with these §9.2 values as the v1 reference sizes.
  Overflow stalls allocation/dispatch until retire or commit
  frees capacity (wrap-pinning backpressure, §7.11) — including
  overwriting an entry still referenced by an unresolved
  guaranteed/chained/reuse descriptor. Overflow is never a trap
  or an architectural contract breach, and correctness must not
  depend on the capacity numbers. **[Ambiguity ruling 19.]**
- LSQ entries (one per live descriptor): {kind load/store,
  size, mode/kind or class, anchor (result-allocating loads:
  STA frontier at allocation; kind = 3 takes no anchor),
  class-frontier snapshot pair (chained loads:
  frontier[k] and frontier[0] at allocation; a class-0 load
  holds frontier[0] only — O14, §7.5; kind = 3 takes no
  snapshot), dep,
  reuse source, address-phase {arrived, value}, data-phase
  {arrived, value} (stores), link (stores), result slot index
  (loads, kind ≠ 3), fault record (kind = 3: none — faults
  drop, §7.5), descriptor PC}. PAD-minted
  null entries are the degenerate case: a null store pair has
  no class, no link, and no phases to await; a null load
  entry has no anchor, no class-frontier snapshot pair, no
  stream, and a born-ready null result (§7.6). STA/STD
  positions are modulo 64 with an epoch bit; load entries are
  bounded by the 96-deep result window.
- Load-result window: 96 slots × {value, speculative-ready,
  confirmed-ready, fault flag}, indexed by descriptor order.
- Stream-descriptor window × 7 (ids 1–7): {form, base value,
  stride, count, intent, latched element size (from the
  first triggering load after configuration; cleared by
  PFCONF/LDESC — §7.7), watermark (monotonic within a
  configuration, capped at the pattern total; exact advance
  is the implementation degree policy — ambiguity ruling 24)}
  plus microarchitectural usefulness/degree state
  (prefetch-streams.md). The window
  is a cached view of descriptor-stack memory at pfsp
  (§7.10); slots above the window live only in stack
  memory. Hint state: contents not checkpointed (pfsp is,
  §9.3); the window is dirty cached state and survives a
  context switch only via the §7.10 writeback protocol
  (runtime PUSH 8, then pfsp/pflimit save/restore, POP 8
  on return).
- CSR state (per thread, §7.9): frm (3 bits, reset RNE),
  fflags (5 sticky bits, reset 0), the 64-bit counters
  cycle / time / instret, pfsp/pflimit (reset 0), and the
  trap CSRs tcause/tfaddr/tepc/tvec/tcursor (reset 0).
  Checkpoint classification is §7.11: frm and pfsp are
  branch-checkpointed; fflags accumulation and writes to
  pflimit/trap CSRs are commit-point-only; counters are
  monotonic and never restored. Saved and restored by the
  runtime on context switch (trap CSRs included if the
  switch can happen inside a handler).
- PC, and the ROB/recovery state of fiber-issue.md (the ROB is
  the recovery anchor; its internals are not encoding state).

Hands 13–15 have no distance-visible RP: their "writes" are
the LSQ phase fills (§9.3), and their allocation counters are
the LQ/STA/STD allocation pointers above.

### 9.3 Semantic hooks

- **Operand binding.** Source operands bind their absolute slot
  at dispatch (remote hand-0 operands included, §1.1); execution
  waits on the bound slot's readiness. A result consumer whose
  load has not resolved stalls; pending descriptors retire in
  program order before an ECALL effect. Neither is a contract
  breach architecturally. **[Ambiguity rulings 1, 16.]**
- **Descriptor dispatch (allocation).** On LDOP/STOP dispatch,
  in program order: allocate the LSQ entry; for a
  result-allocating load, snapshot the STA frontier as its
  anchor and (chained) both frontier[k] and frontier[0] at
  the same allocation point (class-0 chained: frontier[0]
  only — O14, §7.5) and allocate a result slot; a kind = 3
  descriptor takes no anchor, no frontier snapshot, and no
  result slot (O15, §7.5), but a non-reuse kind = 3 still
  consumes a hand-13 phase ordinal;
  record the descriptor's ROB tag. Descriptors do not issue to
  a lane and do not move the cursor.
- **PAD dispatch.** PAD takes effect in program order at
  dispatch and does not move the cursor. Hands 0–12: advance
  the cursor lane's hand counter by n (hand 0: rotating
  region only). Hand 13: allocate n null load entries with
  born-ready null result slots; no anchor/frontier snapshot,
  no stream trigger. Hand 14: allocate n null STA/STD pairs,
  born ready, no class, no link, no frontier-table update.
  Hand 15 traps as an illegal encoding (§10, item 18) and
  changes no state. Wrong-path PADs are undone by the flush
  checkpoint restore of the counters/allocation pointers
  (Flush hook, below) like any other allocation.
- **Phase binding.** A destination write to hand 13/14/15 is
  tagged at its instruction's dispatch with the oldest
  unfilled entry awaiting that phase (per kind, in allocation
  order); at completion the value fills the tagged entry,
  regardless of completion order across lanes. A reuse
  descriptor (kind = 3 included) performs no phase wait: its
  address is its predecessor's address + offset, available at
  allocation, and it consumes no phase ordinal.
- **Load execution.** When a load's address has arrived (or was
  reused): resolve the contract — none: read memory; unknown:
  wait until the STA drain reaches the anchor; guaranteed:
  compare exactly the named store's entry (anchor − dep), take
  covered bytes from it, the rest from memory; chained: run
  the walk (Chain walk hook, below). On completion write the result slot:
  speculative-ready was set at issue on the assumed L1 hit
  (fiber-issue.md); confirmed-ready sets on arrival. A fault
  is recorded in the entry and raised at the descriptor's
  retire, never at a reader. **Kind = 3 is carved out of
  this hook** (O15, §7.5): no contract resolution, no result
  slot, no fault record — its stream trigger, if stream ≠ 0,
  already fired at allocation (ambiguity ruling 24); when its
  address is known (phase arrived or reuse-bound), issue the
  one-off fill subject to the cacheable-pages-only rule,
  dropping silently on any fault
  or non-cacheable/MMIO address, RFO intent included; the
  descriptor then retires on fill-issue, never awaiting
  fill-return.
- **Store execution.** A store applies to memory when its
  descriptor retires and both phases have arrived. A store
  whose phases never arrive blocks retire (contract breach by
  the compiler; a checked simulator should flag it at drain).
- **Chain walk (merge-walk, O14 ruled — §7.5, §11).** Start
  from the load's snapshot pair: frontier[k] and frontier[0]
  for class k ≠ 0, frontier[0] only for a class-0 load (no
  dual walk). Younger stores on either chain are never
  walked. Interleave the two chains by decreasing STA
  position — at each step, visit whichever chain head is
  newer (positions compared by age relative to the anchor,
  epoch-aware) — so the dual walk k∪0 is a single-chain walk
  over the union. At each visited entry: if it is a null
  entry (PAD-minted; predicated allocation is deferred,
  O12 §11), it carries no class and no link (§7.6) — pass
  through it without a check, stepping that chain to the
  next older STA position (step by 1); if its address has
  not arrived, stall the walk; else compare addresses, and
  if it covers still-uncovered bytes whose data has not
  arrived, stall the walk; otherwise take its covered bytes
  for the still-uncovered positions only. Per byte, the
  newest covering store wins by position order: bytes
  covered by a newer store (e.g. class-0 S7 covering bytes
  0–3 above an older class-k S5 covering all 8) are never
  overwritten when the walk later reaches the older store.
  Advance the visited chain by its entry's link (STA
  positions). Stop when all bytes are covered; when both
  chains are exhausted (chain heads reached), remaining
  bytes come from live-in memory subject to the drain rules;
  if the walk budget is exhausted first, fall back to the
  unknown-mode wait (drain to the anchor) for the uncovered
  bytes — budget degradation applies to the merged walk
  unchanged, and stalls apply on either chain.
- **Flush / checkpoint restore (O16 ruled — §7.11).** A
  branch checkpoint holds the §7.11 inventory: all W[h]
  (hands 0–12, all lanes), the STA/STD/LQ allocation
  pointers and epochs, the frontier table, pfsp, fiber
  head state (head position + chain value) per fiber, the
  fiber-select cursor, frm, and LR/SP/TLS. On flush:
  restore those; deallocate LSQ entries and result slots
  allocated after the checkpoint; revoke phase fills
  delivered by flushed instructions into older entries;
  clear speculative-ready bits set by flushed writes and
  cancel their debt tags (confirmed-ready bits at or below
  the checkpoint counters stand); refill the descriptor
  window from stack memory at the restored pfsp. Hand and
  result-slot *values* are not restored — they are
  shadowed in their rings and the counter restore makes
  the shadowed values current again (§7.11); allocation
  stalls rather than wrap onto a slot a live checkpoint
  can still name. Descriptor contents and watermarks are
  hint state and are not restored beyond the window
  refill. The redirect target's block prologue still
  establishes its own cursor (isa-outline.md): the
  restored cursor is the branch-point cursor, not the
  target's.
- **Traps (O16 ruled — §7.11).** Trap entry is precise at
  the trapping instruction's commit point: squash younger
  speculation (Flush hook above), write tcause/tfaddr/
  tepc/tcursor per the §7.11 cause table, PC := tvec,
  cursor := 0. TRET (sysop 22) restores PC := tepc and
  cursor := tcursor, resuming mid-block — the one path
  that does so.
- **Descriptor-stack operations.** PUSH/POP/LDESC move
  pfsp speculatively in program order at dispatch
  (pfsp is branch-checkpointed, Flush hook above) and
  refill/invalidate the window per §7.10; LDESC
  additionally loads its templates once src1 is
  confirmed-ready, bases computed as src1 + offset.
  Descriptor-stack memory writes (spill writeback) are
  commit-ordered: a PUSH/POP/LDESC writes stack memory only
  when it commits, in program order — a flushed PUSH
  writes nothing — and at commit the whole window image is
  coherent (ambiguity ruling 27). Stream ids bind to
  absolute stack slots at dispatch: a triggering descriptor
  (load or kind = 3) captures pfsp + (id−1)×16 at allocation,
  fires its trigger and latches granularity there
  (ambiguity ruling 24), and a PFCONF captures its target
  slot at dispatch, so later window shifts (or flush +
  re-dispatch) do not retarget either. PUSH/LDESC overflow
  traps precisely at the instruction with no state change,
  cursor included (ambiguity ruling 29); POP has no
  underflow trap (ambiguity ruling 26). On context switch
  the runtime writes the window back (PUSH 8), saves
  pfsp+pflimit, and on restore writes them back (WRCSR pfsp
  refills the window, no writeback) and POPs 8 (§7.10).
- **CSR access.** RDCSR/WRCSR issue as members of their
  placement fiber: RDCSR produces the chain value (scoreboard
  as any fiber-register write), WRCSR consumes src1 as a
  cross input and passes the chain value through unchanged.
  Ordering is §7.9: same-CSR accesses program-ordered; an FP
  operation's rounding mode is frm sampled at its issue; an
  fflags/fcsr read observes the flags of all FP operations
  older in program order, and flag accumulation is precise
  under flush (flushed-path FP operations contribute no
  flags; a flushed WRCSR has no effect — frm/pfsp writes
  are undone by the checkpoint restore, the rest are
  commit-point-only and never become visible, §7.11). A
  simulator may
  implement all of this by serialising around CSR accesses
  and FP retire; the architectural rules are the contract.

- **Designated special writes (O17 ruled — §7.12).**
  SETTLS/SETSP/SETLR (SYS64 sysops 3/23/24) write the TLS
  pointer / SP / LR from src1, fiber-less, cursor unmoved,
  program-ordered against reads of the special; all three
  are branch-checkpointed (§7.11), so a flushed write is
  undone by squash. RDCURSOR (RDSPEC spec 3) writes the
  cursor naming its placement fiber to that fiber's
  register, scoreboarded as any fiber-register write.

## 10. Illegal encodings (consolidated)

An implementation must trap (illegal instruction) on:

1. Any MBZ bit set, in any format (including the BR.CMP
   prior field, the CALL.X set-id field, and descriptor
   fields marked MBZ). BR32 has no prior field (O11 ruled
   (split), §11) — its top bits are offset bits.
2. A source operand with locality = 1 and the hand|lane
   field's top bit set.
3. A source operand with locality = 1 and distance ≥ 28
   (remote special).
4. A SPEC destination other than §7.2's stack-adjust pattern;
   SPEC with payload[3:2] ≠ 0; SPEC naming LR, the fiber
   register, or const 0 (any class).
5. LDOP with kind = 3 (prefetch-only) and mode ≠ none
   (§7.5, O15 ruled; its dep field is MBZ under item 6).
6. LDOP.X with dep ≠ 0 in modes none/unknown; LDOP.X chained
   with dep [5:4] ≠ 0.
7. Any descriptor with reuse = 0 and offset ≠ 0.
8. STOP16 with link = 3.
9. PFCONF with stream = 0, or form ≥ 2.
10. RDSPEC with spec ≥ 4 (§2.7; spec 3 = RDCURSOR, O17).
11. RI32/RI48 shift forms with the MBZ immediate bits set
    (§1.5).
12. FP-ARITH FSQRT or FP-MISC FMV.D with a nonzero src2 field.
13. SYS opcodes outside the assigned tables (§5.4, §2.8,
    §3.6 — ECALL/EBREAK/TRET are sysops 0/1/22 at all SYS
    widths; PUSH/POP sysops 6–21 are illegal in SYS64 and
    RDCSR/WRCSR/SETSP/SETLR sysops 4/5/23/24 are illegal
    in SYS16/SYS32),
    and any opcode in a reserved range of §6. FENCE32 and
    SYS64 sysop 2 (FENCE) are reserved encodings under this
    item in v1 and trap likewise (O5; ambiguity ruling 30).
14. SETF and PAD exist only in their 16-bit forms; the same
    operations in wider frames are reserved (no 32-bit
    SETF/PAD in v1). LDOP/STOP are not covered by this rule —
    their extended forms are §3.5. **[corrected: an earlier
    draft swept the descriptors into this rule, which would
    have made every LDOP.X/STOP.X illegal.]**
15. A reserved funct/fop/rm value: RR48 funct 0x13–0x3F
    (§7.1); FP-ARITH fop 7 or rm 5–6; FP-MISC fop 0x0A–0x3F;
    FP-CHAIN fop 2–7 or rm 5–6 (§7.4; rm 7 = DYN is legal).
    **[corrected: §7 reserved these values but this list
    previously omitted the trap rule.]**
16. RDCSR/WRCSR naming an undefined CSR; WRCSR to a
    read-only CSR (cycle/time/instret); WRCSR writing frm, or
    the frm field of fcsr, with a rounding-mode value of 5–7
    (§7.9).
17. LDESC with cnt = 7 (8 templates); an LDESC template with
    valid = 1 and form ≥ 2 (valid = 0 templates are sparse
    placeholders, other bits ignored; §5.5, ambiguity ruling 8);
    PUSH/POP sysops (6–21) in SYS64; WRCSR writing
    pfsp or pflimit with a non-16-byte-aligned value (§7.10).
    (PUSH/LDESC descriptor-stack overflow is a separate
    precise trap to the runtime, not an illegal encoding.)
18. PAD with hand = 15 (STD alone): advancing STD without
    STA would desynchronise STA/STD ordinal pairing (§7.6,
    O13 ruled). STD advances only via PAD 14.
19. A destination field in FIBER mode with nonzero payload
    (§1.3; ambiguity ruling 4).
20. A lane field (absolute fiber, SETF, remote operand lane)
    naming a lane ≥ the implemented lane count (§0; ambiguity
    ruling 3).

Contract breaches that are **not** traps (undefined result, a
checked simulator should flag them where detectable): reading
a hand slot beyond its written depth; cross-block reuse;
reuse with no preceding real descriptor; a load-result
read beyond the 96-descriptor window; a phase write with no
awaiting entry; branching into an LDESC literal block;
unbalanced POP (popping more than was pushed — detectable
only in the reset state, ambiguity ruling 26); stream use
before the runtime configures pfsp/pflimit (PFCONF, trigger,
or POP while pfsp = pflimit = 0); a stream trigger on an
invalid or reserved-form descriptor; a stream trigger whose
size differs from the latched granularity (§7.7, ambiguity
ruling 25); a chain walk reaching a real store of the wrong
alias class (§7.5, ambiguity ruling 20).

## 11. Open items

Each item: the question, the options, and this note's
recommendation. **All items O1–O17 are ruled
(2026-12-21/22)**; the entries below are retained as the
ruling record, and the encoding above stands as ruled.

- **O1 — RR32 fiber delta width — RULED 2026-12-21:
  option B.** RR32's fiber delta is 2 bits (steps 0..+3),
  paid for by the short source: its distance field is 3
  bits (reach 8), so the short source is 7 bits (hand 4 +
  distance 3). As propagated: RR32's field positions moved
  to match RI32 (§3.1 — src2-short at [31:25], src1 at
  [24:15], delta at [14:13]); the §1.2 short-source
  definition and its §8.1 operand class are narrowed to
  match; and the reach of every short-source consumer,
  SEL's second operand included, is now 8. (Option A —
  delta 1 with short-source distance 4, reach 16 — was the
  encoding until this ruling.) **[corrected: an earlier
  draft claimed nothing else depends on these bits; the
  short source's distance field is load-bearing in all of
  the above.]**
- **O2 — 48-bit LI. RULED (b), 2026-12-21: LI48 added.**
  LI48 (§4.7, op6 = 0x12) carries an absolute fiber (8) +
  dst (6) + imm26 — 26 bits is the largest immediate that
  fits this frame (an imm32 LI48 is arithmetically
  impossible here: 32 + 6 + 8 + 6 + 2 = 54 > 48). The
  constant band is now: 17–26 bits take LI48, 27–42 bits
  still take LI64. As a long form, LI48 also re-bases the
  fiber-select cursor and can anchor a block prologue.
- **O3 — Code model / PIC — RULED 2026-12-21:
  option B.** RDSPEC spec 2 is activated as RDPC (§2.7):
  a special-read move that writes the address of the RDPC
  instruction itself into the placement fiber's register
  (the AUIPC/ADR convention — its own address, not the
  next instruction's). Spec 2 is consumed; spec 3–7 remain
  reserved, and spec ≥ 3 is illegal (§10, item 10). The
  code model is PC-relative: PIC/PIE addressing is RDPC
  plus the ordinary immediate forms (§8.3). There is still
  no PC *operand* — RDPC is an instruction, not an operand
  encoding — so the operand space is unchanged. (Option A,
  absolute-only v1, was the encoding until this ruling.)
- **O4 — Atomics — RULED 2026-12-21: option (a), deferred
  until the memory model.** Only reserved descriptor opcode
  space exists (16-bit 0x10–0x13, 32-bit 0x15, 48-bit
  0x30–0x37, 64-bit 0x10–0x17); no atomic semantics are
  defined, the contract modes exclude atomics, and the
  reserved ranges stay reserved and illegal in v1. The
  reason, as corrected during the ruling discussion: an AMO
  would be the first dual-kind (load+store) descriptor, and
  the machinery is partitioned by kind everywhere it would
  touch. Phase binding is per-kind (§9.3), so a
  load-classified AMO's operand write would steal the next
  store's STD entry. Younger guaranteed/none loads resolve
  against store entries and the STA frontier, so an AMO
  that allocates no STA position is invisible to them — a
  younger load can bypass it and read pre-AMO memory —
  while allocating one forces a class and a chain link on
  the AMO, plus a distinction between the old value it
  returns and the new value it forwards. Its execution
  point is likewise undecided: executed early like a load
  it writes memory speculatively, which a flush cannot
  unwrite; executed at retire like a store, every consumer
  of its result stalls to retire. And any AMO pinned
  without ordering (FENCE is O5, ruled deferred) would be
  relaxed-only. The deferred design must settle dual-kind
  entry, STA allocation, execution point, and ordering
  together with the memory model for the global LSQ;
  LR/SC is deferred with it.
- **O5 — FENCE / MMIO ordering — RULED 2026-12-21:
  option (a), deferred to the memory model.** FENCE32 and
  SYS64 FENCE encodings stay reserved, with no semantics
  defined in v1; the contracts cover ordinary memory of
  the own thread only, and MMIO and device accesses have
  no defined ordering or contract treatment in v1. The
  reason: in v1's single thread, descriptor allocation
  order, the single STA drain, and the unknown-mode
  drain-wait already totally order LSQ memory operations
  with respect to each other, so a drain fence would be
  nearly a no-op. What a fence would actually order
  against — other harts, DMA, or a device observing writes
  out of drain order — is outside v1 scope, and MMIO is
  an OS activity on a user-mode-only core. The reserved
  encoding is what protects the future either way. FENCE
  semantics and the MMIO rules are to be settled with the
  memory model, alongside O4's atomics. Until then both
  FENCE encodings trap as illegal instructions in v1 — not
  nops, not drain points (ambiguity ruling 30, 2026-12-22).
- **O6 — No FP below 48 bits — RULED 2026-12-21:
  option (a), accepted for v1.** FP arithmetic lives in
  the FP48 frame and RR3; FP-heavy code pays 48 bits for
  every FP operation, including chain-local ones — a
  standing density tax of 2 bytes per FP operation against
  a hypothetical 32-bit form. The reason: a 32-bit FP
  form would spend the nearly exhausted 32-bit opcode
  space (O7: 29 of 32 op5 values already assigned) and
  has no rounding-mode field; a 16-bit FP chain form
  does not fit the CHAIN frame, which has no source field
  — FP chain operations need a second operand from a
  hand, not a 5-bit immediate. The benefit is unmeasured
  until the compiler emits real code: it depends on what
  fraction of FP code is simple operations that could use
  a short form. The tax is known and bounded, and the
  reserved space (e.g. the 16-bit 0x09–0x0F range) keeps
  the decision reversible — a short FP group can be added
  later without disturbing any existing encoding, if
  compiler density data says it pays.
- **O7 — Operations enumerated in opcode space at 32 bits
  (and in RI48) — RULED 2026-12-21: option (a), the
  nearly exhausted 32-bit opcode space is accepted.**
  RR32 and RI32 (and RI48) have no funct field, so
  operations enumerate in major-opcode space: 29 of 32
  op5 values are assigned at 32 bits, and the M extension
  lives only in the RR48 funct space. The 32-bit tier is
  closed for v1: no operation is added to it, and none is
  evicted to bank headroom for unspecified future
  operations. If a future operation needs a 32-bit home,
  it either displaces SEL — whose 48-bit form exists, and
  which is the named first candidate to move, being the
  least frequent of the enumerated operations — or enters
  through a reserved-value funct-escape (one reserved op5
  value becoming an escape prefix into a funct space
  inside the form); which route is taken is decided when
  a concrete need exists. The reserved values are what
  keep both routes open, so they stay reserved.
- **O8 — Rounding modes beyond RNE in FMA and FCVT —
  RULED 2026-12-21: option (d), add a minimal user-mode
  CSR mechanism.** The root cause was not the missing rm
  fields but the missing home for this class of state:
  there was no CSR mechanism at all, which also left
  fflags (so C's `fenv` had nothing to read) and the
  cycle/time/instret counters homeless. Ruled in: RDCSR/
  WRCSR in the SYS64 group (§5.4 — SYS32 cannot fit a
  12-bit CSR number plus a source operand) and the defined
  CSR map at the RISC-V addresses (§7.9: fflags 0x001,
  frm 0x002, fcsr 0x003, cycle/time/instret 0xC00–0xC02;
  undefined reads and read-only writes trap). FP-ARITH and
  FP-CHAIN gain rm = 7 (DYN, use frm); RR3 FMA and the
  FCVT conversions, which have no rm field, are
  always-dynamic and round per frm — so directed rounding
  works everywhere and `fesetround` is honoured
  unconditionally by the forms that cannot encode a static
  mode. Superseded: (a) accept RNE-only FMA/FCVT; (b)
  spend RR3's rsv 2 on a partial rm select for FMA only —
  2 bits encode at most four of the five modes and do
  nothing for FCVT **[corrected: an earlier draft implied
  the rsv bits could carry an rm select; they cannot carry
  all five modes]**; (c) a dynamic rounding-mode register
  without a CSR mechanism around it — (d) is (c) with the
  mechanism, which is what makes fflags and the counters
  free in the same stroke. RR3's rsv bits stay MBZ.
- **O9 — PFCONF 2D packing limits — RULED 2026-12-21:
  option (a′), accept 64×64 via value−1, keep rsv 4,
  granularity from the triggering load.** PFCONF stays the
  stream-configuration mechanism. The 2D form's two 6-bit
  count subfields encode rows−1 and row-length−1, so each
  dimension ranges 1–64 (§7.7); the 1D form's count 12
  takes the same value−1 reading (1–4096 elements), since
  a 0-element pattern was equally undefined there. Tiles
  beyond 64×64 are split by the compiler across multiple
  stream configurations, at a cost in stream descriptors
  (only 7 exist), not merely extra PFCONF instructions.
  Element granularity — previously nowhere in the encoding,
  though prefetch-streams.md defined the descriptor as
  carrying it — comes from the triggering load descriptor's
  size field, latched by the first trigger after
  configuration; all triggers of one stream must agree on
  element size (§7.7). PFCONF's rsv 4 at [63:60] stays
  reserved. Considered and not taken: (b′) spend rsv 4 as
  granularity 2 + 1 bit per dimension (128×128, granularity
  in the descriptor); (c′) spend rsv 4 as 2 bits per
  dimension (256×256, granularity from the trigger); the
  originally posed stride rebalance and PFCONF2 extension
  (both dominated once the rsv bits were accounted); and
  moving stream configuration into the CSR space entirely
  (which would have dissolved the cap, at the price of
  deleting PFCONF and materialising parameters as values —
  PFCONF remains the mechanism).
- **O10 — Store streams — RULED 2026-12-21: option (a),
  deferred.** V1 prefetch streams are load-triggered only:
  stream ids live on load descriptors, and PFCONF's RFO
  intent bit (§7.7) applies to load-triggered streams
  configured for ownership — the compiler covers the
  read-for-ownership pattern with a load-triggered stream
  when it knows a region is about to be written. Store
  descriptors carry no stream field (their stream positions
  carry the alias class), so nothing can trigger a stream
  from the store side, and no encoding changes for this
  ruling. Considered and not taken: (b) spending STOP.X
  [13:12] as a 2-bit store stream id — none plus stream
  ids 1–3 only, asymmetric against the 1–7 ids of PFCONF
  and load descriptors and available only in the extended
  descriptor form, a poor shape to standardise early
  **[corrected: the 2-bit space was previously described as
  if it could carry the stream space; it cannot]**; and
  (c) rebalancing the store descriptor for a full 3-bit
  stream field, which spends contract-machinery bits
  (class/link space) on a hint. Store-triggered RFO
  (memset/memcpy destinations, streaming writes — which
  often want non-temporal/bypass treatment rather than
  RFO-into-cache in any case) is deferred until stream
  usage data says it pays; the stream mechanism is still
  unvalidated, and demand streams are the v1 mechanism of
  prefetch-streams.md.
- **O11 — Prior fields — RULED (split), 2026-12-21: at
  32-bit length the prior bits go to offset; at 48 bits and
  above the prior/target-set fields stay reserved (MBZ).**
  BR32 (§3.3) no longer has a bias-prior field: its offset
  widens 13 → 15 bits (−16384..+16383 parcels, ±32 KiB;
  `BrOff15`, §8.1). The 32-bit tier is density-critical, so
  reach wins there and BR32 branches carry no prior. The
  48-bit-and-above forms keep the parked
  branch-prediction partition's encoding home where density
  pressure is lower: BR.CMP's 3-bit prior (§4.5) and
  CALL.X's 4-bit set id (§5.3) stay MBZ in v1 with nonzero
  illegal (§10, item 1) — the set id's earlier
  nonzero-legal treatment (0 = unchecked, optional
  simulator validation) is withdrawn, so both
  parked-machinery fields are now treated consistently.
  Checked for other carriers: JMP48 (§4.6) has no
  prior/target-set field (only rsv 5, MBZ as before) and
  BR.S (§2.5) has no prior field. If branch prediction is
  un-parked, it lives in the 48-bit-and-above forms; a
  32-bit branch that needs a prior must use a longer form.
  Options (a) keep all priors MBZ, (b) reassign all prior
  bits to offset, and (c) legal-but-ignored hints are
  superseded by the split.
- **O12 — Predicated allocation: RULED 2026-12-21,
  option (c), deferred; branch+PAD equalisation pinned.**
  No descriptor form carries a predicate in v1, and no
  encoding change is made. Conditional memory operations
  compile by branch+PAD equalisation (§7.5): a conditional
  store is a branch around descriptor+phases on one path
  and STPAD (PAD 14, null pair born ready) on the other; a
  conditional load is a branch around descriptor+address
  phase on one path and PAD 13 (null entry carrying the
  null value) on the other, with a select on the result.
  STA/LQ counts stay path-invariant across the join, so
  anchors, guaranteed/chained resolution, and chain walks
  already handle the null entries, and speculation is
  ordinary branch flush. Predicated allocation as a
  hardware mechanism is deferred until compiler density /
  performance data shows the branch per conditional memory
  operation binding. Options considered and not taken:
  (a) a 48-bit predicated descriptor form with an explicit
  predicate source operand (branch-free conditional memory
  operations at 48 bits each), and (b) a fiber-placed
  predicated descriptor testing the chain value (uniform
  with the DAG model, but descriptors stop being
  fiber-less and it still needs a new form).
- **O13 — PAD semantics: RULED 2026-12-21, option (a),
  pinned as sketched; no encoding change.** §7.6 now pins:
  PAD is fiber-less, takes effect in dispatch order, does
  not move the cursor, and for the per-lane hands 0–12
  advances the hand of the **fiber-select cursor's lane**
  (the join prologue's SETF already establishes that lane;
  hands 13/14 are global and lane-independent; hand 0
  advances over rotating slots only). PAD 13 mints null
  load entries — born ready, null value in an allocated
  result slot, mode-none-equivalent, no stream trigger, no
  anchor or class-frontier snapshot pair taken. PAD 14
  (STPAD)
  mints null STA/STD pairs — born ready, **no alias class,
  no chain link, no per-class frontier update** (the
  frontier table tracks store descriptors only, §7.5/§9.2);
  chain walks pass through null entries stepping by 1
  (§9.3, correcting the earlier "follow its link" wording),
  and a guaranteed-mode load naming a null pair reads all
  bytes from memory. **PAD 15 is illegal** (§10, item 18):
  advancing STD alone would desynchronise STA/STD ordinal
  pairing; STD advances only with STA via PAD 14. Options
  considered and not taken: (b) a PAD32 form with an
  explicit lane field (per-lane equalisation pays 32 bits
  to drop a cursor coupling the join discipline already
  imposes), and (c) a fiber-placed PAD carrying a delta
  (lane from the fiber, at the cost of n range and of
  PAD's fiber-less dispatch-order character).
- **O14 — Dual k∪0 walk: RULED 2026-12-21, option (a),
  merge-walk semantics pinned; no encoding change.** §7.5
  and §9.3 now pin: a chained load of class k ≠ 0 snapshots
  **both frontier[k] and frontier[0] at allocation**, at the
  same point as its anchor (the LSQ entry holds the snapshot
  pair, §9.2), and younger stores on either chain are never
  walked. The walk **interleaves the two chains by
  decreasing STA position** (always step the newer chain
  head, epoch-aware) — a single-chain walk over the union —
  so per byte the newest covering store wins by position
  order, covered bytes are never overwritten by an older
  store, and the walk stops at full byte coverage; bytes
  uncovered when both chains exhaust read from memory
  subject to the drain rules. The shadowing case that
  motivated the item — class-k S5 covering all 8 bytes, a
  newer class-0 S7 covering bytes 0–3, value taking 0–3
  from S7 and 4–7 from S5 — is recorded in §7.5. The walk
  stalls on address/data not yet arrived on either chain,
  walk-budget degradation to drain behaviour applies to the
  merged walk unchanged, a class-0 chained load walks chain
  0 only, and null/PAD entries pass through on either chain
  (O13). Options considered and not taken: (b) sequential
  full walks of each chain with per-byte position
  arbitration afterwards (simpler control, but no early
  stop — worst-case latency is the sum of both chains), and
  (c) no class-0 walk for class-k loads (compiler proves no
  class-0 aliasing — unsound across the ABI boundary, since
  escaped stores are class 0 by rule and may alias
  anything).
- **O15 — kind = 3 (prefetch-only): RULED 2026-12-21,
  option (a′), kept with the stream field live.** The
  [provisional] mark is removed; §7.5 pins the semantics
  and isa-outline.md no longer reserves kind 3. A kind = 3
  descriptor allocates an LSQ/LDA entry (address phase binds
  by ordinal as usual) but no result slot, so load-result
  distance counts result-allocating descriptors only and
  phase-ordinal vs result-distance counts diverge by exactly
  the kind = 3 population (§1.1). Stream = 0 is a one-off
  prefetch; stream ≠ 0 is one-off plus stream trigger, with
  trigger binding and granularity latching as for load
  descriptors. Lifecycle pinned: no anchor/class-frontier
  snapshot; carved out of fault-at-retire (drop on fault,
  cacheable pages only, non-cacheable/MMIO drops silently,
  RFO intent included); retires on fill-issue, not
  fill-return; reuse form binds positionally and awaits no
  address phase. Mode must be none and dep is MBZ; size is
  the fill-granularity hint and the stream element size
  when triggering. Option (b), reverting kind = 3 to
  reserved and expressing one-off prefetch as
  load-and-discard, was considered and not taken — a load
  can fault, so it cannot cover speculative pointer-chase
  prefetch. Note the originally posed (a)/(c) split
  (stream field must-be-0 vs stream-trigger-only) was
  false: the standing text already applied the stream field
  to kind = 3, so keeping both readings is one option, (a′),
  not two.
- **O16 — Trap return/cause and flush value state:
  RULED 2026-12-22, option (a), in the user's framing:
  ISA-visible state is either checkpointed by hardware or
  only commits at the commit point.** §7.11 pins the
  two-class model. Checkpointed at branch dispatch and
  restored on squash: hand write counters/RPs (values are
  shadowed in the ring, Clockhands-style — speculative
  writes take fresh positions, squash restores RP and the
  shadowed values are current again, with wrap-pinning
  backpressure so allocation never overwrites a slot a
  live checkpoint can still name; no value checkpointing),
  STA/STD/LQ pointers and epochs, the frontier table,
  pfsp, fiber head state (head position + chain value —
  the replay unit), the fiber-select cursor, frm, and
  LR/SP/TLS. Load-result slots are positional like hands;
  confirmed-ready bits at or below the checkpoint counters
  stand, speculative-ready bits/debt from flushed writes
  are cleared/cancelled, and phase fills from flushed
  instructions are revoked. Commit-point-only (speculative
  updates never visible): fflags accumulation, descriptor
  fault delivery at retire, stores applying to memory,
  descriptor-stack spill writeback, and WRCSR writes to
  pflimit/trap CSRs. Stream-descriptor window contents
  are hint state in neither class. Trap state is CSRs in
  the custom range (§7.9): tcause 0x7C2, tfaddr 0x7C3,
  tepc 0x7C4, tvec 0x7C5, tcursor 0x7C6, with the cause
  table, precise trap entry (PC := tvec, cursor := 0,
  tepc = faulting instruction/descriptor for
  faults/illegal/overflow, next instruction for
  ECALL/EBREAK), single save set with no nesting
  protection, and TRET (sysop 22 at all SYS widths)
  restoring PC := tepc and cursor := tcursor — all pinned
  in §7.11, with §9.2/§9.3 hooks rewritten to match.
  Options considered and not taken: (b) full value
  checkpointing of hand windows and fiber registers per
  branch (state cost defeats the positional design — the
  shadowed ring already holds the values), and (c) pin
  flush semantics only and defer trap encoding to the
  runtime/OS-interface design (fault delivery at
  descriptor retire already commits the design to traps
  existing, so their state is defined now; the ECALL ABI
  itself was O17, since ruled).
- **O17 — No arbitrary SP set; no context save/restore —
  RULED 2026-12-22: option (a), SETSP + context-switch
  state inventory + minimal ECALL ABI (§7.12).** SETSP
  (SYS64 sysop 23, with SETTLS in the SYS64 group) is the
  designated arbitrary-SP writer under the special-write
  policy; the stack-adjust class remains the incremental
  writer. SETLR (sysop 24) was added alongside it: the
  inventory is otherwise not restorable, since LR's only
  other writer (CALL) writes a fixed PC-relative value.
  RDCURSOR (RDSPEC spec 3) reads the fiber-select cursor
  for context save; SETF restores it. The §7.12 inventory
  lists the complete per-thread state (hand windows' live
  subset, fiber chain values, cursor, SP/LR/TLS, resume
  PC convention, fcsr, pfsp/pflimit + window writeback,
  trap CSRs; counters excluded) with save/restore as the
  runtime's job via existing instructions — no dedicated
  save/restore instruction. ECALL ABI pinned: number and
  up to six arguments in cursor-lane hand-0 distances
  0–6 (number published last), one return value published
  to hand 0 before TRET and read at distance 0 on resume,
  negative-errno error convention, syscall numbers
  runtime-defined. Options (b) SETSP only and (c) defer
  all were considered and not taken (the inventory/ABI
  pins are cheap now, expensive to retrofit under a
  runtime). This closes the O1–O17 queue.
