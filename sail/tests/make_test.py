#!/usr/bin/env python3
"""Hand-encode the DAGGER Sail skeleton tests and wrap them in ELF64.

Encodings follow docs/design/isa-encoding.md format tables. This is
a test fixture encoder, not an assembler.
"""
import struct
import os

BASE = 0x10000
MSG = b"hello dagger\n"


def src(locality, field, dist):
    return (locality << 9) | (field << 5) | dist


def short(hand, dist):
    return (hand << 3) | dist


def dst(mode, payload):
    return (mode << 4) | payload


ZERO = src(0, 0, 31)
LR = src(0, 0, 28)
FIBER = dst(0, 0)
DUAL_H0 = dst(1, 0)
DUAL_H1 = dst(1, 1)


def setf(lane, fiber):
    return struct.pack("<H", ((lane << 5 | fiber) << 7) | (0x00 << 2))


def ri32(op, delta, d, s1, imm7):
    v = ((imm7 & 0x7F) << 25) | (s1 << 15) | (delta << 13) | (d << 7) | (op << 2) | 0b01
    return struct.pack("<I", v)


def rr32(op, delta, d, s1, s2):
    v = (s2 << 25) | (s1 << 15) | (delta << 13) | (d << 7) | (op << 2) | 0b01
    return struct.pack("<I", v)


def chain(delta, funct, imm5):
    v = ((imm5 & 0x1F) << 11) | (funct << 8) | (delta << 7) | (0x04 << 2)
    return struct.pack("<H", v)


def brs_nz(delta, off_parcels):
    v = ((off_parcels & 0xFF) << 8) | (delta << 7) | (0x05 << 2)
    return struct.pack("<H", v)


def call32(off_parcels):
    v = ((off_parcels & 0x3FFFFFF) << 6) | (0xF << 2) | 0b01
    return struct.pack("<I", v)


def jmp48(link, s, off_bytes):
    v = ((off_bytes & 0xFFFFFF) << 18) | (s << 8) | (0x20 << 2) | 0b10 | (link << 42)
    return struct.pack("<Q", v)[:6]


def li48(absfiber, d, imm26):
    v = ((imm26 & 0x3FFFFFF) << 22) | (d << 16) | (absfiber << 8) | (0x12 << 2) | 0b10
    return struct.pack("<Q", v)[:6]


def ecall():
    return struct.pack("<H", 0x1F << 2)  # SYS16 sysop 0


def build_test():
    # Fixed-size items; labels resolved by address arithmetic.
    # (size, encoder taking (addr, labels, msg_addr))
    items = [
        (2, lambda a, L, m: setf(0, 0)),
        # fiber = 0 + 5, export to hand 1
        (4, lambda a, L, m: ri32(0x0B, 0, DUAL_H1, ZERO, 5)),
        # fiber = h1.0 + s1.0 = 10
        (4, lambda a, L, m: rr32(0x00, 0, FIBER, src(0, 1, 0), short(1, 0))),
        (2, lambda a, L, m: chain(0, 0, 30)),          # chain = 40
        (2, lambda a, L, m: chain(0, 0, 2)),           # chain = 42
        (4, lambda a, L, m: call32((L["sub"] - a) // 2)),
        (2, lambda a, L, m: brs_nz(0, (L["after_bad"] - a) // 2)),
        (6, lambda a, L, m: li48(0, FIBER, 0)),        # skipped
        # write(1, msg, len): publish arg2, arg1, arg0, number last
        (6, lambda a, L, m: li48(0, DUAL_H0, len(MSG))),
        (6, lambda a, L, m: li48(0, DUAL_H0, m)),
        (6, lambda a, L, m: li48(0, DUAL_H0, 1)),
        (6, lambda a, L, m: li48(0, DUAL_H0, 64)),
        (2, lambda a, L, m: ecall()),
        # exit(0)
        (6, lambda a, L, m: li48(0, DUAL_H0, 0)),
        (6, lambda a, L, m: li48(0, DUAL_H0, 93)),
        (2, lambda a, L, m: ecall()),
        # sub: chain += 0; return via LR
        (2, lambda a, L, m: chain(0, 0, 0)),
        (6, lambda a, L, m: jmp48(0, LR, 0)),
    ]
    # Label addresses: after_bad is item 8, sub is item 16.
    addrs = []
    a = BASE
    for size, _ in items:
        addrs.append(a)
        a += size
    labels = {"after_bad": addrs[8], "sub": addrs[16]}
    msg_addr = a
    code = b"".join(enc(addrs[i], labels, msg_addr)
                    for i, (_, enc) in enumerate(items))
    assert len(code) == msg_addr - BASE
    return code + MSG


def build_illegal():
    # SETF 0.0; reserved 16-bit op5 0x09 (illegal, S6.1/S10).
    return setf(0, 0) + struct.pack("<H", 0x09 << 2)


def write_elf(path, payload):
    ehdr_size, phdr_size = 64, 56
    load_off = 0x1000
    ehdr = struct.pack(
        "<16sHHIQQQIHHHHHH",
        b"\x7fELF" + bytes([2, 1, 1, 0]) + bytes(8),  # 64-bit, LE, SysV
        2,          # ET_EXEC
        0xF3,       # e_machine: RISC-V (no DAGGER number; loader ignores)
        1,          # version
        BASE,       # entry
        ehdr_size,  # phoff
        0,          # shoff
        0,          # flags
        ehdr_size, phdr_size, 1, 0, 0, 0,
    )
    phdr = struct.pack(
        "<IIQQQQQQ",
        1,          # PT_LOAD
        7,          # R|W|X
        load_off, BASE, BASE,
        len(payload), len(payload),
        0x1000,
    )
    with open(path, "wb") as f:
        f.write(ehdr + phdr)
        f.write(bytes(load_off - ehdr_size - phdr_size))
        f.write(payload)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    write_elf(os.path.join(here, "test.elf"), build_test())
    write_elf(os.path.join(here, "illegal.elf"), build_illegal())
    print("wrote test.elf, illegal.elf")


if __name__ == "__main__":
    main()
