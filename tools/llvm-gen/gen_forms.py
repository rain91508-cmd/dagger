#!/usr/bin/env python3
"""Generate DAGGER TableGen instruction defs + C++ form table.

Single source of truth for MC form encodings, derived from
docs/design/isa-encoding.md format tables. Outputs:
  DAGGERInstrInfo.td   (opcode enum + sizes + operand counts)
  DAGGERForms.inc      (C++ table: fixed bits, fields, syntax category)
"""
import sys

# Field kinds
RAW, SRC, SRCS, DST, DELTA, ABS, SIMM, UIMM, TARGET, IMMABS, BYTEOFF = range(11)
KIND = ["Raw", "Src", "SrcShort", "Dst", "Delta", "Abs", "SImm", "UImm",
        "Target", "ImmAbs", "ByteOff"]

forms = []  # (opcode_name, mnemonic, size, fixed_bits, syntax, fields, aux)
# fields: list of (operand_index, bitpos, width, kind)
# aux: integer semantic tag (op index within family / sysop / etc.)

def F(name, mnem, size, fixed, syn, fields, aux=0):
    forms.append((name, mnem, size, fixed, syn, fields, aux))

def op5(v): return v << 2
def op6(v): return v << 2

# ---- 16-bit (length 00) ----
F("SETF", "setf", 2, op5(0x00), "Setf", [(0, 7, 8, ABS)])
F("PAD", "pad", 2, op5(0x01), "Pad", [(0, 7, 4, RAW), (1, 11, 5, RAW)])
F("LDOP16", "ldop", 2, op5(0x02), "Ldop16",
  [(0, 14, 2, RAW), (1, 12, 2, RAW), (2, 9, 3, RAW), (3, 7, 2, RAW)])
F("STOP16", "stop", 2, op5(0x03), "Stop16",
  [(0, 14, 2, RAW), (1, 12, 2, RAW), (2, 8, 4, RAW)])
for i, mn in enumerate(["cadd", "csub", "cand", "cor", "cxor",
                        "csll", "csrl", "csra"]):
    kind = SIMM if i < 2 else UIMM
    F(mn.upper(), mn, 2, op5(0x04) | (i << 8), "Chain",
      [(0, 7, 1, DELTA), (1, 11, 5, kind)], i)
F("BRS_NZ", "brs.nz", 2, op5(0x05), "Brs", [(0, 7, 1, DELTA), (1, 8, 8, TARGET)])
F("TAP_S", "tap.s", 2, op5(0x06), "TapS", [(0, 7, 1, DELTA), (1, 8, 4, RAW)])
for i, mn in enumerate(["rdtls", "rdlane", "rdpc", "rdcursor"]):
    F(mn.upper(), mn, 2, op5(0x07) | (i << 8), "Rdspec", [(0, 7, 1, DELTA)], i)
F("BRS_Z", "brs.z", 2, op5(0x08), "Brs", [(0, 7, 1, DELTA), (1, 8, 8, TARGET)])
# SYS16 sysop at [15:7]
for name, mn, sysop, syn in [("ECALL16", "ecall", 0, "SysNone"),
                             ("EBREAK16", "ebreak", 1, "SysNone"),
                             ("TRET16", "tret", 22, "SysNone")]:
    F(name, mn, 2, op5(0x1F) | (sysop << 7), syn, [], sysop)
F("PUSH16", "push", 2, op5(0x1F), "PushPop", [(0, 7, 9, RAW)], 5)   # sysop=n+5
F("POP16", "pop", 2, op5(0x1F), "PushPop", [(0, 7, 9, RAW)], 13)   # sysop=n+13

# ---- 32-bit (length 01) ----
RR32 = ["add", "sub", "and", "or", "xor", "sll", "srl", "sra",
        "slt", "sltu", "sel"]
for i, mn in enumerate(RR32):
    F(mn.upper() + "32", mn, 4, 1 | op5(i), "RR32",
      [(0, 13, 2, DELTA), (1, 7, 6, DST), (2, 15, 10, SRC),
       (3, 25, 7, SRCS)], i)
RI32 = [(0x0B, "addi", SIMM), (0x0C, "andi", UIMM), (0x0D, "ori", UIMM),
        (0x0E, "xori", UIMM), (0x10, "slli", UIMM), (0x11, "srli", UIMM),
        (0x12, "srai", UIMM), (0x13, "slti", SIMM), (0x14, "sltiu", SIMM),
        (0x16, "seli", SIMM)]
for op, mn, kind in RI32:
    w = 6 if mn in ("slli", "srli", "srai") else 7
    F(mn.upper() + "32", mn, 4, 1 | op5(op), "RI32",
      [(0, 13, 2, DELTA), (1, 7, 6, DST), (2, 15, 10, SRC),
       (3, 25, w, kind)], op)
F("BRZ", "brz", 4, 1 | op5(0x18), "Br32", [(0, 7, 10, SRC), (1, 17, 15, TARGET)])
F("BRNZ", "brnz", 4, 1 | op5(0x19), "Br32", [(0, 7, 10, SRC), (1, 17, 15, TARGET)])
F("CALL32", "call", 4, 1 | (0xF << 2), "Call32", [(0, 6, 26, TARGET)])
F("LDOPX", "ldop.x", 4, 1 | op5(0x1A), "LdopX",
  [(0, 14, 2, RAW), (1, 12, 2, RAW), (2, 9, 3, RAW), (3, 7, 2, RAW),
   (4, 16, 6, RAW), (5, 22, 1, RAW), (6, 23, 9, SIMM)])
F("STOPX", "stop.x", 4, 1 | op5(0x1B), "StopX",
  [(0, 14, 2, RAW), (1, 8, 4, RAW), (2, 16, 6, RAW), (3, 22, 1, RAW),
   (4, 23, 9, SIMM)])
F("FENCE32", "fence", 4, 1 | op5(0x1C), "Fence", [])
for name, mn, sysop in [("ECALL32", "ecall", 0), ("EBREAK32", "ebreak", 1),
                        ("TRET32", "tret", 22)]:
    F(name, mn, 4, 1 | op5(0x1D) | (sysop << 7), "SysNone", [], sysop)
F("PUSH32", "push", 4, 1 | op5(0x1D), "PushPop", [(0, 7, 9, RAW)], 5)
F("POP32", "pop", 4, 1 | op5(0x1D), "PushPop", [(0, 7, 9, RAW)], 13)

# ---- 48-bit (length 10) ----
RR48 = ["add", "sub", "and", "or", "xor", "sll", "srl", "sra", "slt",
        "sltu", "mul", "mulh", "mulhu", "mulhsu", "div", "divu", "rem",
        "remu", "sel.c"]
for i, mn in enumerate(RR48):
    name = mn.upper().replace(".", "_") + ("48" if i < 10 else "")
    F(name, mn, 6, 2 | op6(0x00) | (i << 42), "RR48",
      [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 10, SRC),
       (3, 32, 10, SRC)], i)
RI48 = [(0x08, "addi", SIMM), (0x09, "andi", UIMM), (0x0A, "ori", UIMM),
        (0x0B, "xori", UIMM), (0x0C, "slli", UIMM), (0x0D, "srli", UIMM),
        (0x0E, "srai", UIMM), (0x0F, "slti", SIMM), (0x10, "sltiu", SIMM),
        (0x11, "seli", SIMM)]
for op, mn, kind in RI48:
    w = 6 if mn in ("slli", "srli", "srai") else 16
    F(mn.upper() + "48", mn, 6, 2 | op6(op), "RI48",
      [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 10, SRC),
       (3, 32, w, kind)], op)
FPARITH = ["fadd", "fsub", "fmul", "fdiv", "fsqrt", "fmin", "fmax"]
for i, mn in enumerate(FPARITH):
    fields = [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 10, SRC),
              (4, 42, 3, RAW)]
    if mn != "fsqrt":
        fields.insert(3, (3, 32, 10, SRC))
    F(mn.upper(), mn, 6, 2 | op6(0x02) | (i << 45),
      "FPArith1" if mn == "fsqrt" else "FPArith", fields, i)
FPMISC = [("feq", 2), ("flt", 2), ("fle", 2), ("fcvt.w.d", 1),
          ("fcvt.wu.d", 1), ("fcvt.d.w", 1), ("fcvt.d.wu", 1),
          ("fcvt.s.d", 1), ("fcvt.d.s", 1), ("fmv.d", 1)]
for i, (mn, nsrc) in enumerate(FPMISC):
    fields = [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 10, SRC)]
    if nsrc == 2:
        fields.append((3, 32, 10, SRC))
    F(mn.upper().replace(".", "_"), mn, 6, 2 | op6(0x03) | (i << 42),
      "FPMisc" if nsrc == 2 else "FPMisc1", fields, i)
for i, mn in enumerate(["fma.c", "fsel.c"]):
    F(mn.upper().replace(".", "_"), mn, 6, 2 | op6(0x13) | (i << 45),
      "FPChain",
      [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 10, SRC),
       (3, 32, 10, SRC), (4, 42, 3, RAW)], i)
F("FMA", "fma", 6, 2 | op5(0x04), "RR3",
  [(0, 7, 3, DELTA), (1, 10, 6, DST), (2, 16, 10, SRC),
   (3, 26, 10, SRC), (4, 36, 10, SRC)])
F("SEL3", "sel3", 6, 2 | op5(0x05), "RR3",
  [(0, 7, 3, DELTA), (1, 10, 6, DST), (2, 16, 10, SRC),
   (3, 26, 10, SRC), (4, 36, 10, SRC)])
for i, mn in enumerate(["beq", "bne", "blt", "bge", "bltu", "bgeu"]):
    F(mn.upper(), mn, 6, 2 | op6(0x18 + i), "BrCmp",
      [(0, 8, 3, DELTA), (1, 11, 10, SRC), (2, 21, 10, SRC),
       (3, 31, 14, TARGET)], i)
F("JMP48", "jmp", 6, 2 | op6(0x20), "Jmp48",
  [(0, 8, 10, SRC), (1, 18, 24, BYTEOFF)])
F("CALLR48", "callr", 6, 2 | op6(0x20) | (1 << 42), "Jmp48",
  [(0, 8, 10, SRC), (1, 18, 24, BYTEOFF)])
F("LI48", "li", 6, 2 | op6(0x12), "Li",
  [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 26, IMMABS)])

# ---- 64-bit (length 11) ----
F("LI64", "li", 8, 3 | op6(0x00), "Li",
  [(0, 8, 8, ABS), (1, 16, 6, DST), (2, 22, 42, IMMABS)])
F("PFCONF", "pfconf", 8, 3 | op6(0x01), "Pfconf",
  [(0, 8, 8, ABS), (1, 16, 3, RAW), (2, 19, 10, SRC),
   (3, 45, 2, RAW), (4, 29, 16, SIMM), (5, 47, 12, RAW),
   (6, 59, 1, RAW)])
F("JMPX", "jmp.x", 8, 3 | op6(0x02), "CallX",
  [(0, 8, 8, ABS), (1, 16, 10, SRC), (2, 30, 32, BYTEOFF)])
F("CALLX", "call.x", 8, 3 | op6(0x02) | (1 << 62), "CallX",
  [(0, 8, 8, ABS), (1, 16, 10, SRC), (2, 30, 32, BYTEOFF)])
for name, mn, sysop in [("ECALL64", "ecall", 0), ("EBREAK64", "ebreak", 1),
                        ("FENCE64", "fence", 2), ("TRET64", "tret", 22)]:
    F(name, mn, 8, 3 | op6(0x03) | (sysop << 16), "SysNone", [], sysop)
for name, mn, sysop in [("SETTLS", "settls", 3), ("SETSP", "setsp", 23),
                        ("SETLR", "setlr", 24)]:
    F(name, mn, 8, 3 | op6(0x03) | (sysop << 16), "SysSrc",
      [(0, 24, 10, SRC)], sysop)
F("RDCSR", "rdcsr", 8, 3 | op6(0x03) | (4 << 16), "Rdcsr",
  [(0, 8, 8, ABS), (1, 34, 12, RAW)])
F("WRCSR", "wrcsr", 8, 3 | op6(0x03) | (5 << 16), "Wrcsr",
  [(0, 8, 8, ABS), (1, 34, 12, RAW), (2, 24, 10, SRC)])
F("LDESC", "ldesc", 8, 3 | op6(0x04), "Ldesc",
  [(0, 8, 8, ABS), (1, 19, 10, SRC), (2, 16, 3, RAW)])

# operand count per form (max operand index + 1), LDESC variable (+templates)
def nops(f):
    return max([x[0] for x in f[5]], default=-1) + 1

def mask(f):
    m = (1 << (f[2] * 8)) - 1
    for (_, pos, w, _) in f[5]:
        m &= ~(((1 << w) - 1) << pos)
    return m

# sanity: fixed bits only inside mask; no duplicate (size, fixed&mask) collisions
seen = {}
for f in forms:
    assert f[3] & ~mask(f) == 0, f[0]
    key = (f[2], f[3])
    if f[0] not in ("PUSH16", "POP16", "PUSH32", "POP32"):
        assert key not in seen, (f[0], seen.get(key))
    seen[key] = f[0]
# decoder match uniqueness: no form's fixed pattern matches another's mask
for a in forms:
    for b in forms:
        if a is b or a[2] != b[2]:
            continue
        if (a[3] & mask(b)) == b[3] and (b[3] & mask(a)) == a[3]:
            # PUSH/POP share pattern, distinguished by sysop field value
            if {a[0], b[0]} <= {"PUSH16", "POP16", "PUSH32", "POP32",
                                "ECALL16", "EBREAK16", "TRET16",
                                "ECALL32", "EBREAK32", "TRET32"}:
                continue
            raise AssertionError(f"ambiguous decode {a[0]} {b[0]}")

td = []
td.append("//===-- DAGGERInstrInfo.td - DAGGER Instruction Definitions -*- tablegen -*-===//")
td.append("// Generated by gen_forms.py from docs/design/isa-encoding.md format")
td.append("// tables (dagger repo). Do not edit by hand; regenerate instead.")
td.append("// Operands are immediates: DAGGER has no LLVM register operands in")
td.append("// the MC layer (hands/fibers are encoded fields, parsed/printed by")
td.append("// the custom AsmParser/InstPrinter).")
td.append("")
td.append('include "DAGGERRegisterInfo.td"')
td.append("")
td.append("class DAGGERInst<int size, dag outs, dag ins, string asm> : Instruction {")
td.append("  let Namespace = \"DAGGER\";")
td.append("  let Size = size;")
td.append("  let OutOperandList = outs;")
td.append("  let InOperandList = ins;")
td.append("  let AsmString = asm;")
td.append("  bits<64> Inst;")
td.append("}")
td.append("")
# Codegen flags (Phase 3). Every emitted form has side effects: hand /
# fiber / descriptor state is invisible to LLVM, so no pass may move,
# duplicate, or delete these instructions. Descriptor forms carry the
# memory flags; control forms are branches/terminators/calls.
CALLS = {"CALL32", "CALLR48", "CALLX"}
BRANCHES = {"BRZ", "BRNZ", "BRS_Z", "BRS_NZ", "BEQ", "BNE", "BLT", "BGE",
            "BLTU", "BGEU", "JMP48", "JMPX"}
INDIRECT = {"JMP48", "JMPX"}
LOADS = {"LDOP16", "LDOPX"}
STORES = {"STOP16", "STOPX"}

def flags(name):
    fl = ["hasSideEffects = 1"]
    if name in CALLS:
        fl.append("isCall = 1")
    if name in BRANCHES:
        fl += ["isBranch = 1", "isTerminator = 1"]
    if name in INDIRECT:
        fl.append("isIndirectBranch = 1")
    if name in LOADS:
        fl.append("mayLoad = 1")
    if name in STORES:
        fl.append("mayStore = 1")
    return fl

for f in forms:
    n = nops(f)
    ins = ", ".join(["i64imm:$op%d" % i for i in range(n)])
    td.append('def %s : DAGGERInst<%d, (outs), (ins %s), "%s"> {'
              % (f[0], f[2], ins, f[1]))
    for fl in flags(f[0]):
        td.append("  let %s;" % fl)
    td.append("}")
td.append("")
open(sys.argv[1], "w").write("\n".join(td))

inc = []
inc.append("//===-- DAGGERForms.inc - DAGGER MC form table -------------*- C++ -*-===//")
inc.append("// Generated by gen_forms.py from docs/design/isa-encoding.md format")
inc.append("// tables (dagger repo). Do not edit by hand; regenerate instead.")
inc.append("")
for f in forms:
    fields = ", ".join("{%d, %d, %d, FieldKind::%s}" % (o, p, w, KIND[k])
                       for (o, p, w, k) in f[5])
    inc.append('  {DAGGER::%s, "%s", %d, 0x%XULL, 0x%XULL, Syntax::%s, %d, {%s}},'
               % (f[0], f[1], f[2], f[3], mask(f), f[4], f[6], fields))
open(sys.argv[2], "w").write("\n".join(inc) + "\n")
print(f"{len(forms)} forms")
