# DAGGER leftover: sasm2's 2 failing unit tests classified (2026-12-19)

Verdict: both failures are stale tests, not assembler bugs. The encodings
sasm2 produces match the STRAIGHT onikiri2 decoder; the tests expect
pre-encoding field values the implementation no longer (correctly) stores.
No fix needed in the DAGGER baseline; optionally patch the two test rows
in a DAGGER-owned copy later. Upstream HEADs: sasm2 cf0f94e,
onikiri2 (straight-dev) 85ababb.

## 1. TestFromStringToInstTypeOneReg — RPINC row

- Test expects `RPINC 100` → `imm12: 100, srcReg: 0`
  (sasm2/instTypeOneReg_test.go:33-37).
- Implementation parses the count as 7-bit and stores it in `srcReg`
  (sasm2/instTypeOneReg.go:154-160); `toUInt32` emits
  `op | imm12<<13 | srcReg<<25` (instTypeOneReg.go:135ff), so the count
  lands in bits 25-31 and imm12 stays 0.
- Simulator agrees: INSTTYPE_RPINC decodes
  `Imm[0] = ExtractBits(codeWord, 25, 7, false)`
  (onikiri2/src/Emu/STRAIGHT64Linux/STRAIGHT64Decoder.cpp:75-76), and
  RPINC is recognised only when the low 25 bits are exactly the opcode
  (STRAIGHT64Decoder.cpp:135 area, `(codeWord & 0x1ffffff) == 0b1111`),
  i.e. imm12 must be 0. The test's expected form would not decode as
  RPINC at all.
- All other table rows (NOP, LD.8, SRLi.32, SRAi.64, RMOV) match the
  implementation; this row is the sole mismatch.

## 2. TestFromStringToInstTypeSB — ST.8 row

- Test expects `ST.8 1 2 -10` → `imm12: 0xffffffff - 9` (unmasked -10)
  (sasm2/instTypeSB_test.go:25-28).
- Implementation masks: `i.imm12 = uint32(t) & 0xfff`
  (sasm2/instTypeSB.go:74), giving 0xff6. `toUInt32` emits
  `op | imm12<<6 | srcRegs[1]<<18 | srcRegs[0]<<25`
  (instTypeSB.go:43-44); the unmasked value would spill into both
  srcReg fields.
- Simulator agrees: SB decode sign-extends a 12-bit immediate from
  bit 6 and takes regs at bits 18 and 25
  (STRAIGHT64Decoder.cpp:69-71) — exactly the masked layout.

## Consequence

The end-to-end hello_musl/dhrystone/coremark PASS results stand; nothing
in the toolchain chain is implicated. If DAGGER later vendors sasm2,
fix the two test expectations (`srcReg: 100, imm12: 0` and
`imm12: 0xff6`) rather than the assembler.
