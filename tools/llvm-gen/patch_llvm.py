#!/usr/bin/env python3
"""Apply DAGGER registration edits to the llvm-project tree (idempotent)."""
import os, sys

ROOT = sys.argv[1] if len(sys.argv) > 1 else "."

def edit(path, pairs):
    p = os.path.join(ROOT, path)
    s = open(p).read()
    orig = s
    for old, new in pairs:
        if new in s:
            continue
        assert old in s, f"{path}: anchor not found: {old[:80]!r}"
        s = s.replace(old, new, 1)
    if s != orig:
        open(p, "w").write(s)
        print("patched", path)

edit("llvm/include/llvm/TargetParser/Triple.h", [
    ("    dxil,        // DXIL 32-bit DirectX bytecode\n",
     "    dxil,        // DXIL 32-bit DirectX bytecode\n"
     "    dagger64,    // DAGGER (64-bit, little endian): dagger64\n"),
])

edit("llvm/lib/TargetParser/Triple.cpp", [
    # getArchTypeName (anchor includes following case: unique)
    ('  case dxil:\n    return "dxil";\n',
     '  case dagger64:\n    return "dagger64";\n  case dxil:\n    return "dxil";\n'),
    # getArchTypePrefix (blank-line separated cases there)
    ('  case avr:\n    return "avr";\n\n  case ppc64:\n',
     '  case avr:\n    return "avr";\n\n  case dagger64:\n    return "dagger";\n\n  case ppc64:\n'),
    # getObjectFormat
    ('  case Triple::dxil:\n    return Triple::DXContainer;\n',
     '  case Triple::dagger64:\n    return Triple::ELF;\n\n'
     '  case Triple::dxil:\n    return Triple::DXContainer;\n'),
    # parseArch
    ('          .Case("msp430", Triple::msp430)\n',
     '          .Case("msp430", Triple::msp430)\n'
     '          .Case("dagger64", Triple::dagger64)\n'),
    # getArchPointerBitWidth: 64-bit list
    ("  case llvm::Triple::aarch64:\n  case llvm::Triple::aarch64_be:\n"
     "  case llvm::Triple::amdgpu:\n",
     "  case llvm::Triple::aarch64:\n  case llvm::Triple::aarch64_be:\n"
     "  case llvm::Triple::amdgpu:\n  case llvm::Triple::dagger64:\n"),
    # isLittleEndian
    ("  case Triple::csky:\n  case Triple::dxil:\n  case Triple::hexagon:\n"
     "  case Triple::hsail64:\n  case Triple::hsail:\n  case Triple::kalimba:\n"
     "  case Triple::loongarch32:\n  case Triple::loongarch64:\n"
     "  case Triple::mips64el:\n",
     "  case Triple::csky:\n  case Triple::dagger64:\n  case Triple::dxil:\n"
     "  case Triple::hexagon:\n  case Triple::hsail64:\n  case Triple::hsail:\n"
     "  case Triple::kalimba:\n  case Triple::loongarch32:\n"
     "  case Triple::loongarch64:\n  case Triple::mips64el:\n"),
])

edit("llvm/include/llvm/BinaryFormat/ELF.h", [
    ("  EM_RISCV = 243,         // RISC-V\n",
     "  EM_RISCV = 243,         // RISC-V\n"
     "  EM_DAGGER = 0xDA66,     // DAGGER (provisional private value)\n"),
    ('// X86_64 relocations.\nenum {\n#include "ELFRelocs/x86_64.def"\n};\n',
     '// DAGGER relocations.\nenum {\n#include "ELFRelocs/DAGGER.def"\n};\n\n'
     '// X86_64 relocations.\nenum {\n#include "ELFRelocs/x86_64.def"\n};\n'),
])

edit("llvm/lib/BinaryFormat/ELF.cpp", [
    ('      .Case("riscv", EM_RISCV)\n',
     '      .Case("riscv", EM_RISCV)\n      .Case("dagger", EM_DAGGER)\n'),
    ("  case Triple::riscv32:\n  case Triple::riscv64:\n    return EM_RISCV;\n",
     "  case Triple::riscv32:\n  case Triple::riscv64:\n    return EM_RISCV;\n"
     "  case Triple::dagger64:\n    return EM_DAGGER;\n"),
    ('  case EM_RISCV:\n    return "riscv";\n',
     '  case EM_RISCV:\n    return "riscv";\n  case EM_DAGGER:\n    return "dagger";\n'),
])

edit("llvm/lib/Object/ELF.cpp", [
    ("""  case ELF::EM_RISCV:
    switch (Type) {
#include "llvm/BinaryFormat/ELFRelocs/RISCV.def"
    default:
      break;
    }
    break;
""",
     """  case ELF::EM_RISCV:
    switch (Type) {
#include "llvm/BinaryFormat/ELFRelocs/RISCV.def"
    default:
      break;
    }
    break;
  case ELF::EM_DAGGER:
    switch (Type) {
#include "llvm/BinaryFormat/ELFRelocs/DAGGER.def"
    default:
      break;
    }
    break;
"""),
])

edit("llvm/include/llvm/Object/ELFObjectFile.h", [
    ("  case ELF::EM_MSP430:\n    return Triple::msp430;\n",
     "  case ELF::EM_MSP430:\n    return Triple::msp430;\n"
     "  case ELF::EM_DAGGER:\n    return Triple::dagger64;\n"),
    ('    case ELF::EM_LOONGARCH:\n      return "elf64-loongarch";\n',
     '    case ELF::EM_LOONGARCH:\n      return "elf64-loongarch";\n'
     '    case ELF::EM_DAGGER:\n      return "elf64-dagger";\n'),
])

edit("llvm/CMakeLists.txt", [
    ("set(LLVM_ALL_EXPERIMENTAL_TARGETS\n  ARC\n",
     "set(LLVM_ALL_EXPERIMENTAL_TARGETS\n  ARC\n  DAGGER\n"),
])

edit("lld/ELF/CMakeLists.txt", [
    ("  Arch/MSP430.cpp\n",
     "  Arch/DAGGER.cpp\n  Arch/MSP430.cpp\n"),
])

edit("lld/ELF/Target.h", [
    ("void setMSP430TargetInfo(Ctx &);\n",
     "void setDAGGERTargetInfo(Ctx &);\nvoid setMSP430TargetInfo(Ctx &);\n"),
])

edit("lld/ELF/Target.cpp", [
    ("  case EM_MSP430:\n    return setMSP430TargetInfo(ctx);\n",
     "  case EM_DAGGER:\n    return setDAGGERTargetInfo(ctx);\n"
     "  case EM_MSP430:\n    return setMSP430TargetInfo(ctx);\n"),
])

edit("lld/ELF/Driver.cpp", [
    ('          .Case("elf64lriscv", {ELF64LEKind, EM_RISCV})\n',
     '          .Case("elf64lriscv", {ELF64LEKind, EM_RISCV})\n'
     '          .Case("elf64ldagger", {ELF64LEKind, EM_DAGGER})\n'),
])

print("done")
