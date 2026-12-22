#!/usr/bin/env python3
"""Generate an assembly corpus covering every DAGGER MC form once.
Used for assemble -> objdump -> re-assemble byte-identity round-trip."""
lines = []
def a(s): lines.append("\t" + s)

a(".text")
a(".globl _start")
lines.append("_start:")
# 16-bit
a("setf 1.7")
a("pad h3, 5")
a("pad h13, 1")
a("pad h14, 2")
a("ldop.b.se.none")
a("ldop.h.ze.unknown [stream=3]")
a("ldop.w.fp.guaranteed")
a("ldop.d.ze.chained")
a("ldop.d.pf.none [stream=7]")
a("stop.b")
a("stop.h [class=2, link=1]")
a("stop.w [class=15, link=2]")
a("stop.d [class=1]")
for m, imm in [("cadd", -3), ("csub", 4), ("cand", 9), ("cor", 10),
               ("cxor", 31), ("csll", 5), ("csrl", 6), ("csra", 7)]:
    a(f"{m} @+1, {imm}")
a("brs.nz Lnear")
a("brs.z @+1, Lnear")
lines.append("Lnear:")
a("tap.s h5")
a("tap.s @+1, h13")
for m in ["rdtls", "rdlane", "rdpc", "rdcursor"]:
    a(m)
    a(f"{m} @+1")
a("ecall"); a("ebreak"); a("tret"); a("push 3"); a("pop 8")
# 32-bit RR/RI
for m in ["add", "sub", "and", "or", "xor", "sll", "srl", "sra",
          "slt", "sltu", "sel"]:
    a(f"{m} @+2, &h2, h3.5, s1.0")
    a(f"{m} >h4, L2.9, s0.7")
for m, imm in [("addi", -5), ("andi", 99), ("ori", 3), ("xori", 127),
               ("slli", 63), ("srli", 1), ("srai", 32), ("slti", 7),
               ("sltiu", -1), ("seli", 42)]:
    a(f"{m} @+3, &h0, sp, {imm}")
a("brz h1.0, L1")
a("brnz zero, L1")
a("call L1")
a("ldop.x.d.ze.guaranteed [dep=3, stream=1]")
a("ldop.x.w.se.chained [class=5]")
a("ldop.x.b.ze.none [reuse, off=-8]")
a("ldop.x.d.pf.none [stream=2, reuse, off=16]")
a("stop.x.d [class=2, link=5]")
a("stop.x.b [class=0, link=63, reuse, off=255]")
a("fence")
a("ecall.32"); a("ebreak.32"); a("tret.32"); a("push.32 1"); a("pop.32 2")
# 48-bit RR/RI/M
for m in ["add", "sub", "and", "or", "xor", "sll", "srl", "sra",
          "slt", "sltu", "mul", "mulh", "mulhu", "mulhsu", "div",
          "divu", "rem", "remu"]:
    a(f"{m} @1.3, &h6, h7.8, L0.27")
a("sel.c @0.0, h1.0, h2.0")
for m, imm in [("addi", -30000), ("andi", 60000), ("ori", 3),
               ("xori", 65535), ("slli", 63), ("srli", 1),
               ("srai", 32), ("slti", 7), ("sltiu", -1), ("seli", 42)]:
    a(f"{m} @2.31, >h9, lr, {imm}")
# FP
for m in ["fadd", "fsub", "fmul", "fdiv", "fmin", "fmax"]:
    a(f"{m} @0.1, &h1, h2.0, h3.0")
    a(f"{m}.rne @0.1, h2.0, h3.0")
a("fsqrt @0.1, &h1, h2.0")
a("fsqrt.rtz @0.1, h2.0")
for m in ["feq", "flt", "fle"]:
    a(f"{m} @0.1, &h1, h2.0, h3.0")
for m in ["fcvt.w.d", "fcvt.wu.d", "fcvt.d.w", "fcvt.d.wu",
          "fcvt.s.d", "fcvt.d.s", "fmv.d"]:
    a(f"{m} @0.1, &h1, h2.0")
a("fma.c @0.1, &h1, h2.0, h3.0")
a("fma.c.rup @0.1, h2.0, h3.0")
a("fsel.c @0.1, h2.0, h3.0")
a("fma @+5, &h1, h2.0, h3.0, h4.0")
a("sel3 @+7, >h2, fib, h3.0, zero")
for m in ["beq", "bne", "blt", "bge", "bltu", "bgeu"]:
    a(f"{m} @+4, h1.0, h2.0, L1")
a("jmp lr, 0")
a("jmp h1.0, -16")
a("callr h1.0, 4096")
a("li.48 @0.0, &h0, -1234567")
a("li.48 @3.31, >h12, 33554431")
# 64-bit
a("li.64 @0.0, &h0, -1234567890123")
# Numeric, not a label: a relocatable LI/JMP.X field prints as 0 in
# objdump, so label operands cannot round-trip through text. LI42 /
# CALLX32 relocations are covered by mem.s/fp.s instead.
a("li.64 @0.0, 123456789")
a("pfconf @0.0, 1, h2.0, form=0, stride=64, count=100")
a("pfconf @0.0, 7, h2.0, form=1, stride=-128, rows=64, rowlen=64, intent=rfo")
a("jmp.x @0.0, zero, 4096")
a("call.x @1.2, h1.0, -8")
a("ecall.64"); a("ebreak.64"); a("fence.64"); a("tret.64")
a("settls h1.0"); a("setsp sp"); a("setlr lr")
for csr in ["fflags", "frm", "fcsr", "cycle", "time", "instret",
            "pfsp", "pflimit", "tcause", "tfaddr", "tepc", "tvec",
            "tcursor"]:
    a(f"rdcsr @0.0, {csr}")
a("wrcsr @0.0, frm, h1.0")
a("wrcsr @0.0, pfsp, h1.0")
a("ldesc @0.0, h2.0, 3")
a(".pfdesc form=0, stride=64, count=100, off=0")
a(".pfdesc valid=0")
a(".pfdesc form=1, stride=256, rows=8, rowlen=16, off=-4096, intent=rfo")
# pseudos
a("nop")
a("ret")
a("mov &h1, h2.0")
a("mov @0.0, &h1, h2.0")
a("neg &h1, s2.0")
a("neg @0.0, &h1, h2.0")
a("addsp -16")
a("addsp.48 @0.0, -4096")
a("li @0.0, &h1, 100")
lines.append("L1:")
a("ret")
print("\n".join(lines))
