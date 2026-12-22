#!/usr/bin/env python3
"""Hand-encode the DAGGER Sail model tests and wrap them in ELF64.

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


# --- Memory descriptor/phase/contract tests -------------------------
# Each program checks exact values in-program: a failed check exits
# with a distinct nonzero code (the fail argument), success exits 0
# (mem_basic also prints "mem-ok"). Fault/breach programs are
# expected to trap/breach; the Makefile checks cause and exit code.
# Data segment at DATA (0x20000) carries initial patterns.

HAND13 = dst(2, 13)
HAND14 = dst(2, 14)
HAND15 = dst(2, 15)


def pad_enc(hand, n):
    return struct.pack("<H", ((n & 0x1F) << 11) | ((hand & 0xF) << 7)
                       | (0x01 << 2))


def ldop16(size, mode, stream, kind):
    v = (size << 14) | (mode << 12) | (stream << 9) | (kind << 7) | (0x02 << 2)
    return struct.pack("<H", v)


def stop16(size, link, cls):
    v = (size << 14) | (link << 12) | (cls << 8) | (0x03 << 2)
    return struct.pack("<H", v)


def ldopx(size, mode, stream, kind, dep, reuse, offset):
    v = (((offset & 0x1FF) << 23) | (reuse << 22) | (dep << 16)
         | (size << 14) | (mode << 12) | (stream << 9) | (kind << 7)
         | (0x1A << 2) | 0b01)
    return struct.pack("<I", v)


def stopx(size, cls, link, reuse, offset):
    v = (((offset & 0x1FF) << 23) | (reuse << 22) | (link << 16)
         | (size << 14) | (cls << 8) | (0x1B << 2) | 0b01)
    return struct.pack("<I", v)


def li64_enc(absfiber, d, imm42):
    v = ((imm42 & ((1 << 42) - 1)) << 22) | (d << 16) | (absfiber << 8) | 0b11
    return struct.pack("<Q", v)


def tap_enc(hand):
    return struct.pack("<H", ((hand & 0xF) << 8) | (0x06 << 2))


def brs_enc(nz, delta, off_parcels):
    op = 0x05 if nz else 0x08
    return struct.pack("<H", ((off_parcels & 0xFF) << 8) | (delta << 7)
                       | (op << 2))


def br32_enc(nz, pred, off_parcels):
    op = 0x19 if nz else 0x18
    v = ((off_parcels & 0x7FFF) << 17) | (pred << 7) | (op << 2) | 0b01
    return struct.pack("<I", v)


def result_src(dist):
    return src(0, 13 + dist // 32, dist % 32)


class Prog:
    """Tiny label-resolving emitter over the hand encoders."""

    def __init__(self):
        self.items = []    # (size, fn(addr, labels) -> bytes)
        self.labels = {}   # name -> item index

    def emit(self, size, fn):
        self.items.append((size, fn))
        return self

    def fixed(self, data):
        return self.emit(len(data), lambda a, L, d=data: d)

    def label(self, name):
        self.labels[name] = len(self.items)
        return self

    def build(self):
        addrs = []
        a = BASE
        for size, _ in self.items:
            addrs.append(a)
            a += size
        labels = {name: (addrs[i] if i < len(addrs) else a)
                  for name, i in self.labels.items()}
        code = b"".join(fn(addrs[i], labels)
                        for i, (_, fn) in enumerate(self.items))
        assert len(code) == a - BASE
        return code

    def setf0(self):
        return self.fixed(setf(0, 0))

    def li48(self, d, imm):
        return self.fixed(li48(0, d, imm))

    def set_fiber(self, imm):
        return self.fixed(ri32(0x0B, 0, FIBER, ZERO, imm))

    def brs(self, nz, label):
        return self.emit(2, lambda a, L: brs_enc(nz, 0, (L[label] - a) // 2))

    def br_always(self, label):
        return self.emit(4, lambda a, L: br32_enc(False, ZERO,
                                                  (L[label] - a) // 2))

    def exit_code(self, code):
        self.li48(DUAL_H0, code)
        self.li48(DUAL_H0, 93)
        return self.fixed(ecall())

    def load_const(self, value):
        """Fiber = hand1.0 = value (arbitrary 64-bit, via hi/lo)."""
        value &= (1 << 64) - 1
        self.fixed(li64_enc(0, DUAL_H1, value >> 32))
        self.fixed(ri32(16, 0, DUAL_H1, src(0, 1, 0), 32))   # SLLI 32
        self.fixed(li64_enc(0, DUAL_H1, value & 0xFFFFFFFF))
        self.fixed(rr32(3, 0, DUAL_H1, src(0, 1, 1), short(1, 0)))  # OR
        return self

    def check_result(self, dist, expected, fail):
        ok = "ok_%d_%d" % (len(self.items), fail)
        self.load_const(expected)
        self.fixed(rr32(1, 0, FIBER, result_src(dist), short(1, 0)))  # SUB
        self.brs(False, ok)
        self.exit_code(fail)
        return self.label(ok)

    def ldop(self, size, mode, kind=1, stream=0, dep=0, reuse=0, offset=0):
        if dep or reuse or offset:
            return self.fixed(ldopx(size, mode, stream, kind, dep,
                                    reuse, offset))
        return self.fixed(ldop16(size, mode, stream, kind))

    def stop(self, size, cls, link=0, reuse=0, offset=0):
        if link > 2 or reuse or offset:
            return self.fixed(stopx(size, cls, link, reuse, offset))
        return self.fixed(stop16(size, link, cls))

    def lda(self, addr):
        return self.li48(HAND13, addr)

    def sta(self, addr):
        return self.li48(HAND14, addr)

    def std(self, value):
        self.load_const(value)
        return self.fixed(tap_enc(15))

    def pad(self, hand, n):
        return self.fixed(pad_enc(hand, n))


def make_data(qwords, size=0x100):
    data = bytearray(size)
    for off, value in qwords.items():
        struct.pack_into("<Q", data, off, value & ((1 << 64) - 1))
    return bytes(data)


NONE, UNKNOWN, GUARANTEED, CHAINED = 0, 1, 2, 3
SEXT, ZEXT, FP, PREFETCH = 0, 1, 2, 3
B, H, W, D = 0, 1, 2, 3


def build_mem_basic():
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1122334455667788)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.check_result(0, 0x1122334455667788, 11)
    p.stop(H, 1, link=1).sta(DATA + 16).std(0x80FF)
    p.ldop(H, UNKNOWN, kind=SEXT).lda(DATA + 16)
    p.check_result(0, 0xFFFFFFFFFFFF80FF, 12)
    p.ldop(B, UNKNOWN, kind=ZEXT).lda(DATA + 17)
    p.check_result(0, 0x80, 13)
    p.ldop(W, UNKNOWN, kind=FP).lda(DATA + 16)
    p.check_result(0, 0x000080FF, 14)
    p.stop(D, 1, link=1).std(0xDEADBEEFCAFEF00D).sta(DATA + 32)
    p.ldop(D, UNKNOWN).lda(DATA + 32)
    p.check_result(0, 0xDEADBEEFCAFEF00D, 15)
    p.stop(D, 1, link=1).stop(D, 1, link=1)
    p.sta(DATA + 48).sta(DATA + 56)
    p.std(0x1111222233334444).std(0x5555666677778888)
    p.ldop(D, UNKNOWN).ldop(D, UNKNOWN)
    p.lda(DATA + 48).lda(DATA + 56)
    p.check_result(1, 0x1111222233334444, 16)
    p.check_result(0, 0x5555666677778888, 17)
    # Byte store truncation, then a DUAL destination phase write
    # (fiber register and LDA phase in one write).
    p.stop(B, 1, link=1).sta(DATA + 80).std(0x1FF)
    p.ldop(B, UNKNOWN, kind=ZEXT).lda(DATA + 80)
    p.check_result(0, 0xFF, 18)
    p.load_const(DATA)
    p.ldop(D, UNKNOWN)
    p.li48(dst(1, 13), DATA)
    p.fixed(rr32(1, 0, FIBER, src(0, 0, 30), short(1, 0)))
    p.brs(False, "dual_ok")
    p.exit_code(19)
    p.label("dual_ok")
    p.check_result(0, 0x1122334455667788, 20)
    p.stop(D, 1, link=1).sta(DATA + 64)
    p.std(int.from_bytes(b"mem-ok\n\0", "little"))
    p.li48(DUAL_H0, 7).li48(DUAL_H0, DATA + 64)
    p.li48(DUAL_H0, 1).li48(DUAL_H0, 64).fixed(ecall())
    p.exit_code(0)
    return p.build(), make_data({})


def build_mem_guaranteed():
    pat0 = 0xA7A6A5A4A3A2A1A0
    pat48 = 0x3F3E3D3C3B3A3938
    pat64 = 0x4F4E4D4C4B4A4948
    p = Prog().setf0()
    p.stop(W, 1).sta(DATA + 2).std(0x11223344)
    p.ldop(D, GUARANTEED).lda(DATA)
    p.check_result(0, 0xA7A611223344A1A0, 21)
    p.stop(D, 1, link=1).sta(DATA + 16).std(0xAAAA000000000001)
    p.stop(D, 1, link=1).sta(DATA + 32).std(0xBBBB000000000002)
    p.ldop(D, GUARANTEED, dep=1).lda(DATA + 16)
    p.check_result(0, 0xAAAA000000000001, 22)
    p.ldop(D, GUARANTEED).lda(DATA + 48)
    p.check_result(0, pat48, 23)
    p.pad(14, 1)
    p.ldop(D, GUARANTEED).lda(DATA + 64)
    p.check_result(0, pat64, 24)
    p.stop(D, 1, link=1)
    p.ldop(D, GUARANTEED).lda(DATA + 80)
    p.sta(DATA + 80).std(0xCCCC000000000003)
    p.check_result(0, 0xCCCC000000000003, 25)
    # Anchor snapshot: a younger store to the same address,
    # allocated after the load, is not the named store.
    p.stop(D, 1, link=1).sta(DATA + 96).std(0x1111000000000001)
    p.ldop(D, GUARANTEED)
    p.stop(D, 1, link=1)
    p.lda(DATA + 96).sta(DATA + 96).std(0x2222000000000002)
    p.check_result(0, 0x1111000000000001, 26)
    p.exit_code(0)
    return p.build(), make_data({0: pat0, 48: pat48, 64: pat64})


def build_mem_chained():
    pat80 = 0x5F5E5D5C5B5A5958
    p = Prog().setf0()
    # S5/S7 shadowing shape (O14): older class-1 D store, newer
    # class-0 W store over bytes 0-3; merge-walk takes bytes 0-3
    # from class 0 and 4-7 from class 1. The class-2 store between
    # them is a different chain, not walked for a class-1 load.
    p.stop(D, 1).sta(DATA).std(0x1111111111111111)
    p.stop(D, 2).sta(DATA + 16).std(0x2222222222222222)
    p.stop(W, 0).sta(DATA).std(0x33333333)
    p.ldop(D, CHAINED, dep=1).lda(DATA)
    p.check_result(0, 0x1111111133333333, 31)
    p.ldop(D, CHAINED, dep=2).lda(DATA + 16)
    p.check_result(0, 0x2222222222222222, 32)
    p.ldop(D, CHAINED).lda(DATA)
    p.check_result(0, 0x1111111133333333, 33)
    p.stop(W, 1, link=3).sta(DATA + 32).std(0xAAAAAAAA)
    p.stop(W, 1, link=1).sta(DATA + 36).std(0xBBBBBBBB)
    p.ldop(D, CHAINED, dep=1).lda(DATA + 32)
    p.check_result(0, 0xBBBBBBBBAAAAAAAA, 34)
    p.ldop(D, CHAINED, dep=2).lda(DATA + 80)
    p.check_result(0, pat80, 35)
    p.stop(D, 1, link=1)
    p.ldop(D, CHAINED, dep=1).lda(DATA + 96)
    p.sta(DATA + 96).std(0xDDDD000000000004)
    p.check_result(0, 0xDDDD000000000004, 36)
    # Frontier snapshot: a younger class-1 store allocated after
    # the chained load is never walked.
    p.ldop(D, CHAINED, dep=1)
    p.stop(D, 1, link=1)
    p.lda(DATA + 96).sta(DATA + 96).std(0xEEEE000000000009)
    p.check_result(0, 0xDDDD000000000004, 37)
    p.exit_code(0)
    return p.build(), make_data({80: pat80})


def build_mem_unknown_none():
    pat32 = 0x6F6E6D6C6B6A6968
    pat48 = 0x7F7E7D7C7B7A7978
    pat64 = 0x8F8E8D8C8B8A8988
    p = Prog().setf0()
    p.stop(D, 1)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.sta(DATA).std(0x9999000000000005)
    p.check_result(0, 0x9999000000000005, 41)
    p.ldop(D, NONE).lda(DATA + 32)
    p.check_result(0, pat32, 42)
    p.ldop(D, NONE)
    p.stop(D, 1, link=1)
    p.lda(DATA + 48).sta(DATA + 48).std(0xEEEE000000000006)
    p.check_result(0, pat48, 43)
    p.ldop(D, UNKNOWN).lda(DATA + 48)
    p.check_result(0, 0xEEEE000000000006, 44)
    p.ldop(D, NONE).lda(DATA + 64)
    p.check_result(0, pat64, 45)
    # Unknown anchor bounds the drain: a younger store allocated
    # after the load does not affect its value, but a later load
    # sees it through memory.
    p.ldop(D, UNKNOWN)
    p.stop(D, 1, link=1)
    p.lda(DATA + 80).sta(DATA + 80).std(0xFFFF00000000000A)
    p.check_result(0, 0, 46)
    p.ldop(D, UNKNOWN).lda(DATA + 80)
    p.check_result(0, 0xFFFF00000000000A, 47)
    p.exit_code(0)
    return p.build(), make_data({32: pat32, 48: pat48, 64: pat64})


def build_mem_reuse():
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1000000000000001)
    p.stop(D, 1, link=1, reuse=1, offset=8).std(0x1000000000000002)
    p.stop(D, 1, link=1, reuse=1, offset=8).std(0x1000000000000003)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.check_result(0, 0x1000000000000001, 51)
    p.ldop(D, UNKNOWN, reuse=1, offset=8)
    p.check_result(0, 0x1000000000000002, 52)
    p.ldop(D, UNKNOWN, reuse=1, offset=8)
    p.check_result(0, 0x1000000000000003, 53)
    p.ldop(D, UNKNOWN, reuse=1, offset=-16)
    p.check_result(0, 0x1000000000000001, 54)
    p.ldop(D, GUARANTEED, reuse=1, offset=16)
    p.check_result(0, 0x1000000000000003, 55)
    p.exit_code(0)
    return p.build(), make_data({})


def build_mem_cond():
    pat = 0x9F9E9D9C9B9A9998
    val = 0x7777000000000007
    p = Prog().setf0()
    # Conditional store, PAD path (branch+PAD, O12): STPAD
    # equalises the STA count; guaranteed load naming the null
    # pair reads memory.
    p.set_fiber(0).brs(False, "pad_store1")
    p.stop(D, 1).sta(DATA).std(val)
    p.br_always("join1")
    p.label("pad_store1").pad(14, 1)
    p.label("join1")
    p.ldop(D, GUARANTEED).lda(DATA)
    p.check_result(0, pat, 61)
    # Conditional store, taken path: real store at the same position.
    p.set_fiber(1).brs(False, "pad_store2")
    p.stop(D, 1, link=1).sta(DATA).std(val)
    p.br_always("join2")
    p.label("pad_store2").pad(14, 1)
    p.label("join2")
    p.ldop(D, GUARANTEED).lda(DATA)
    p.check_result(0, val, 62)
    # Chained walk through a null: conditional class-1 W store on
    # the PAD path, then a class-1 W store at +4 whose link (1)
    # lands on the null position and passes through to the real
    # store below it.
    p.set_fiber(0).brs(False, "pad_store3")
    p.stop(W, 1, link=1).sta(DATA).std(0xCCCCCCCC)
    p.br_always("join3")
    p.label("pad_store3").pad(14, 1)
    p.label("join3")
    p.stop(W, 1, link=1).sta(DATA + 4).std(0xDDDDDDDD)
    p.ldop(D, CHAINED, dep=1).lda(DATA)
    merged = (0xDDDDDDDD << 32) | (val & 0xFFFFFFFF)
    p.check_result(0, merged, 63)
    # Conditional load, PAD path: null result value.
    p.set_fiber(0).brs(False, "pad_load1")
    p.ldop(D, UNKNOWN).lda(DATA)
    p.br_always("join_load1")
    p.label("pad_load1").pad(13, 1)
    p.label("join_load1")
    p.check_result(0, 0, 64)
    # Conditional load, taken path: real value at the same distance.
    p.set_fiber(1).brs(False, "pad_load2")
    p.ldop(D, UNKNOWN).lda(DATA)
    p.br_always("join_load2")
    p.label("pad_load2").pad(13, 1)
    p.label("join_load2")
    p.check_result(0, merged, 65)
    # Multi-entry PADs mint that many null entries/slots.
    p.pad(13, 3)
    p.check_result(0, 0, 66)
    p.check_result(2, 0, 67)
    p.pad(14, 2)
    p.ldop(D, GUARANTEED).lda(DATA)
    p.check_result(0, merged, 68)
    p.exit_code(0)
    return p.build(), make_data({0: pat})


def build_mem_prefetch():
    pat0 = 0xA0A0A0A0A0A0A0A0
    pat16 = 0xB0B0B0B0B0B0B0B0
    pat32 = 0xC0C0C0C0C0C0C0C0
    p = Prog().setf0()
    # Kind=3 to a faulting address drops silently and allocates no
    # result slot: the next load is still at result distance 0.
    p.ldop(D, NONE, kind=PREFETCH).lda(0)
    p.ldop(W, NONE, kind=PREFETCH, stream=1).lda(DATA)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.check_result(0, pat0, 71)
    # Kind=3 consumes an LDA phase ordinal.
    p.ldop(D, NONE, kind=PREFETCH)
    p.ldop(D, UNKNOWN)
    p.lda(DATA + 16).lda(DATA + 32)
    p.check_result(0, pat32, 72)
    # Reuse kind=3 awaits no phase, allocates no result; a reuse
    # load binds to the prefetch descriptor's address.
    p.ldop(D, NONE, kind=PREFETCH, reuse=1, offset=8)
    p.ldop(D, UNKNOWN, reuse=1, offset=-8)
    p.check_result(0, pat32, 73)
    p.stop(D, 1).sta(DATA + 48).std(0x1234000000000008)
    p.ldop(D, GUARANTEED).lda(DATA + 48)
    p.check_result(0, 0x1234000000000008, 74)
    # Reuse kind=3 binding to a faulting address drops silently.
    p.ldop(D, NONE, kind=PREFETCH).lda(8)
    p.ldop(D, NONE, kind=PREFETCH, reuse=1, offset=-8)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.check_result(0, pat0, 75)
    p.exit_code(0)
    return p.build(), make_data({0: pat0, 16: pat16, 32: pat32})


def build_mem_fault_load():
    # Descriptor at BASE+2; load fault cause 1, tepc = BASE+2.
    p = Prog().setf0()
    p.ldop(D, UNKNOWN).lda(0)
    p.exit_code(0)   # unreachable
    return p.build(), make_data({})


def build_mem_fault_store():
    # Descriptor at BASE+2; store fault cause 2, tepc = BASE+2.
    p = Prog().setf0()
    p.stop(D, 1).sta(0).std(0x5555)
    p.exit_code(0)   # unreachable
    return p.build(), make_data({})


def build_mem_breach():
    # Phase write with no awaiting descriptor: contract breach.
    p = Prog().setf0()
    p.lda(DATA)
    p.exit_code(0)   # unreachable
    return p.build(), make_data({})



def sys64_enc(sysop, absfiber, s1, csr):
    v = ((csr & 0xFFF) << 34) | (s1 << 24) | (sysop << 16) \
        | (absfiber << 8) | (3 << 2) | 0b11
    return struct.pack("<Q", v)


def build_mem_loop():
    # 100 store/load iterations: descriptor, STA, result and
    # retire rings all wrap; each iteration retires before the
    # next allocates. Fiber register is the counter/value.
    p = Prog().setf0()
    p.pad(14, 1)   # equalisation null so link=1 is valid in-loop
    p.li48(FIBER, 100)
    p.label("loop")
    p.stop(D, 1, link=1).sta(DATA).fixed(tap_enc(15))
    p.ldop(D, UNKNOWN).lda(DATA)
    # hand2 = counter - result; branch if zero (equal).
    p.fixed(rr32(1, 0, dst(2, 2), src(0, 0, 30), short(13, 0)))
    p.emit(4, lambda a, L: br32_enc(False, src(0, 2, 0),
                                    (L["equal"] - a) // 2))
    p.exit_code(81)
    p.label("equal")
    p.fixed(chain(0, 0, 31))   # counter -= 1
    p.brs(True, "loop")
    p.exit_code(0)
    return p.build(), make_data({})


def build_mem_fault_handler():
    # Install a handler, fault a load, handler checks tcause == 1
    # and exits 42 (43 if the cause is wrong).
    p = Prog().setf0()
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["handler"]))
    p.fixed(sys64_enc(5, 0, src(0, 1, 0), 1989))   # WRCSR tvec
    p.ldop(D, UNKNOWN).lda(0)
    p.exit_code(44)   # unreachable if the trap is delivered
    p.label("handler")
    p.fixed(sys64_enc(4, 0, 0, 1986))           # RDCSR tcause
    p.fixed(ri32(0x0B, 0, FIBER, src(0, 0, 30), -1))
    p.brs(False, "cause_ok")
    p.exit_code(43)
    p.label("cause_ok")
    # Clear tvec so the exit ECALL is a simulator syscall again.
    p.li48(DUAL_H1, 0)
    p.fixed(sys64_enc(5, 0, src(0, 1, 0), 1989))   # WRCSR tvec = 0
    p.exit_code(42)
    return p.build(), make_data({})


def build_mem_breach_ecall():
    # Pending descriptor at ECALL: contract breach in the
    # sequential model (phase not program-order before ECALL).
    p = Prog().setf0()
    p.ldop(D, UNKNOWN)
    p.exit_code(0)   # unreachable
    return p.build(), make_data({})


def build_mem_breach_result():
    # Result read before the address phase: contract breach.
    p = Prog().setf0()
    p.ldop(D, UNKNOWN)
    p.check_result(0, 0, 91)   # unreachable
    p.exit_code(0)
    return p.build(), make_data({})


def build_ambig_core():
    """Ambiguity-ruling directed checks (docs/design/
    ambiguity-rulings.md): guaranteed naming before the first
    store (13), reset specials zero (6), remote dispatch binding
    (1), PAD rotating zero (2), SPEC stack-adjust fiber unchanged
    (10), reuse skipping PAD nulls (14), unaligned access (12)."""
    pat = 0x1020304050607080
    p = Prog().setf0()
    # 13: guaranteed dep 0 with no older store = non-producer.
    p.ldop(D, GUARANTEED).lda(DATA)
    p.check_result(0, pat, 101)
    # 6: SP/LR/TLS reset to zero.
    p.fixed(ri32(0x0B, 0, FIBER, src(0, 0, 29), 0))   # fiber = SP
    p.brs(False, "sp0"); p.exit_code(102); p.label("sp0")
    p.fixed(ri32(0x0B, 0, FIBER, LR, 0))              # fiber = LR
    p.brs(False, "lr0"); p.exit_code(103); p.label("lr0")
    p.fixed(struct.pack("<H", (0 << 8) | (0x07 << 2)))  # RDTLS
    p.brs(False, "tls0"); p.exit_code(104); p.label("tls0")
    # 1: publish 77 to lane 1 hand 0, read it remotely from lane 0.
    p.fixed(setf(1, 0))
    p.fixed(li48(32, DUAL_H0, 77))                    # lane 1, fiber 0
    p.fixed(setf(0, 0))
    p.li48(DUAL_H1, 77)
    p.fixed(rr32(1, 0, FIBER, src(1, 1, 0), short(1, 0)))  # remote - 77
    p.brs(False, "rem0"); p.exit_code(105); p.label("rem0")
    # 2: PAD rotating slot reads zero.
    p.pad(2, 1)
    p.fixed(ri32(0x0B, 0, FIBER, src(0, 2, 0), 0))
    p.brs(False, "pad0"); p.exit_code(106); p.label("pad0")
    # 10: addsp writes SP only; chain value preserved.
    p.fixed(ri32(0x0B, 0, FIBER, ZERO, 9))            # fiber = 9
    p.fixed(ri32(0x0B, 0, dst(3, 1), src(0, 0, 29), 16))  # addsp 16
    p.fixed(chain(0, 0, 23))                          # chain += -9 -> 0 if preserved
    p.brs(False, "sp_ok"); p.exit_code(107); p.label("sp_ok")
    p.fixed(ri32(0x0B, 0, FIBER, src(0, 0, 29), -16))  # fiber = SP-16
    p.brs(False, "sp16"); p.exit_code(108); p.label("sp16")
    # 14: reuse binds last real descriptor, skipping PAD nulls.
    p.stop(D, 1).sta(DATA).std(0xAAAA000000000001)
    p.pad(14, 1)
    p.stop(D, 1, link=2, reuse=1, offset=8).std(0xAAAA000000000002)
    p.ldop(D, UNKNOWN).lda(DATA + 8)
    p.check_result(0, 0xAAAA000000000002, 109)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.pad(13, 1)
    p.ldop(D, UNKNOWN, reuse=1, offset=8)
    p.check_result(0, 0xAAAA000000000002, 110)
    # 12: unaligned D store/load at DATA+1.
    p.stop(D, 1, link=1).sta(DATA + 1).std(0x1122334455667788)
    p.ldop(D, UNKNOWN).lda(DATA + 1)
    p.check_result(0, 0x1122334455667788, 111)
    p.exit_code(0)
    return p.build(), make_data({0: pat})


def build_illegal_fiber_payload():
    # Ruling 4: FIBER destination payload nonzero is illegal.
    return setf(0, 0) + ri32(0x0B, 0, dst(0, 1), ZERO, 1)


def build_illegal_lane():
    # Ruling 3: SETF to lane 4 with nlanes = 4 is illegal.
    return setf(4, 0)


def build_fetch_odd():
    # Ruling 7: jump to an odd PC -> fetch fault cause 6.
    return setf(0, 0) + jmp48(0, ZERO, BASE + 1)


def build_ldesc_illegal():
    # Ruling 8: valid template with form 2 is illegal at LDESC.
    header = struct.pack("<Q", (0 << 19) | (0 << 16) | (0 << 8)
                         | (4 << 2) | 0b11)
    template = struct.pack("<Q", (2 << 2) | 1)   # form 2, valid 1
    return setf(0, 0) + header + template


# --- RR48/RI48/M/BR.CMP/CALL.X tests -------------------------------
# Same in-program exact-check pattern: distinct failure exit code
# per check. Expected values come from the Python RV64M/RV64I
# oracle below, with the pinned edge cases (S7.1) asserted against
# literals so an oracle bug cannot mask a model bug.

DUAL_H2 = dst(1, 2)
SP_SRC = src(0, 0, 29)
FIB_SRC = src(0, 0, 30)
M64 = (1 << 64) - 1
INT_MIN = 1 << 63


def s64(x):
    x &= M64
    return x - (1 << 64) if x >> 63 else x


def oracle_mulh(a, b):
    return ((s64(a) * s64(b)) >> 64) & M64


def oracle_mulhu(a, b):
    return (((a & M64) * (b & M64)) >> 64) & M64


def oracle_mulhsu(a, b):
    return ((s64(a) * (b & M64)) >> 64) & M64


def _tdiv(a, b):
    q = abs(a) // abs(b)
    return q if (a < 0) == (b < 0) else -q


def oracle_div(a, b):
    if s64(b) == 0:
        return M64
    if (a & M64) == INT_MIN and s64(b) == -1:
        return INT_MIN
    return _tdiv(s64(a), s64(b)) & M64


def oracle_rem(a, b):
    if s64(b) == 0:
        return a & M64
    if (a & M64) == INT_MIN and s64(b) == -1:
        return 0
    return (s64(a) - _tdiv(s64(a), s64(b)) * s64(b)) & M64


def oracle_divu(a, b):
    return M64 if (b & M64) == 0 else (a & M64) // (b & M64)


def oracle_remu(a, b):
    return a & M64 if (b & M64) == 0 else (a & M64) % (b & M64)


# Pinned S7.1 edges, as literals.
assert oracle_div(5, 0) == M64 and oracle_div(-5, 0) == M64
assert oracle_rem(5, 0) == 5 and oracle_rem(-5, 0) == M64 - 4
assert oracle_divu(5, 0) == M64 and oracle_remu(5, 0) == 5
assert oracle_div(INT_MIN, M64) == INT_MIN
assert oracle_rem(INT_MIN, M64) == 0
assert oracle_div(-7, 2) == M64 - 2 and oracle_rem(-7, 2) == M64
assert oracle_div(7, -2) == M64 - 2 and oracle_rem(7, -2) == 1


def rr48_enc(funct, absfiber, d, s1, s2):
    v = ((funct << 42) | (s2 << 32) | (s1 << 22) | (d << 16)
         | (absfiber << 8) | (0x00 << 2) | 0b10)
    return struct.pack("<Q", v)[:6]


def ri48_enc(op, absfiber, d, s1, imm16):
    v = (((imm16 & 0xFFFF) << 32) | (s1 << 22) | (d << 16)
         | (absfiber << 8) | (op << 2) | 0b10)
    return struct.pack("<Q", v)[:6]


def brcmp_enc(op, delta, s1, s2, off_parcels):
    v = (((off_parcels & 0x3FFF) << 31) | (s2 << 21) | (s1 << 11)
         | (delta << 8) | (op << 2) | 0b10)
    return struct.pack("<Q", v)[:6]


def callx_enc(absfiber, link, s, off_bytes):
    v = ((link << 62) | ((off_bytes & 0xFFFFFFFF) << 30) | (s << 16)
         | (absfiber << 8) | (0x02 << 2) | 0b11)
    return struct.pack("<Q", v)


def rdspec_enc(delta, spec):
    return struct.pack("<H", (spec << 8) | (delta << 7) | (0x07 << 2))


# Prog helpers for the core tests. load_hand publishes value to
# hand.0 (and the fiber register); check_h1 expects the value
# under test at hand1.0, loads the expected value into hand2
# (clobbering any operand there), and compares exactly.
def _load_hand(p, hand, value):
    value &= M64
    if -(1 << 25) <= s64(value) < (1 << 25):
        return p.fixed(li48(0, dst(1, hand), s64(value)))
    p.fixed(li64_enc(0, dst(1, hand), value >> 32))
    p.fixed(ri32(16, 0, dst(1, hand), src(0, hand, 0), 32))
    p.fixed(li64_enc(0, dst(1, hand), value & 0xFFFFFFFF))
    return p.fixed(rr32(3, 0, dst(1, hand), src(0, hand, 1),
                        short(hand, 0)))


def _check_h1(p, expected, fail):
    ok = "ok_%d_%d" % (len(p.items), fail)
    _load_hand(p, 2, expected)
    p.fixed(rr32(1, 0, FIBER, src(0, 1, 0), short(2, 0)))  # SUB
    p.brs(False, ok)
    p.exit_code(fail)
    return p.label(ok)


def _check_rr48(p, funct, a, b, expected, fail):
    _load_hand(p, 1, a)
    _load_hand(p, 2, b)
    p.fixed(rr48_enc(funct, 0, DUAL_H1, src(0, 1, 0), src(0, 2, 0)))
    return _check_h1(p, expected, fail)


def _check_ri48(p, op, a, imm16, expected, fail):
    _load_hand(p, 1, a)
    p.fixed(ri48_enc(op, 0, DUAL_H1, src(0, 1, 0), imm16))
    return _check_h1(p, expected, fail)


def _check_cursor(p, expected, fail):
    ok = "cur_%d_%d" % (len(p.items), fail)
    p.fixed(rdspec_enc(0, 3))                    # RDCURSOR -> fiber
    p.fixed(ri32(0x0B, 0, FIBER, FIB_SRC, -expected))
    p.brs(False, ok)
    p.exit_code(fail)
    return p.label(ok)


class FailCodes:
    def __init__(self, base):
        self.next = base

    def __call__(self):
        code = self.next
        self.next += 1
        assert code < 256
        return code


def build_rr48_ri48():
    f = FailCodes(150)
    p = Prog().setf0()
    # RR48 base functs 0x00-0x09.
    _check_rr48(p, 0x00, 0x123456789, 0x987654321,
                (0x123456789 + 0x987654321) & M64, f())       # ADD
    _check_rr48(p, 0x01, 5, 9, M64 - 3, f())                 # SUB
    _check_rr48(p, 0x02, 0xFF0F, 0x0FF0, 0x0F00, f())        # AND
    _check_rr48(p, 0x03, 0xFF0F, 0x0FF0, 0xFFFF, f())  # OR
    _check_rr48(p, 0x04, 0xFF0F, 0x0FF0, 0xF0FF, f())        # XOR
    _check_rr48(p, 0x05, 1, 63, INT_MIN, f())                 # SLL
    _check_rr48(p, 0x06, INT_MIN, 63, 1, f())                 # SRL
    _check_rr48(p, 0x07, INT_MIN, 63, M64, f())               # SRA
    _check_rr48(p, 0x08, M64, 1, 1, f())                      # SLT -1<1
    _check_rr48(p, 0x08, 1, M64, 0, f())                      # SLT 1<-1
    _check_rr48(p, 0x09, M64, 1, 0, f())                      # SLTU
    _check_rr48(p, 0x09, 1, M64, 1, f())                      # SLTU
    # Shift amounts are the low 6 bits (S7.1): 64->0, 65->1,
    # 127->63, and a shift operand with high bits set.
    _check_rr48(p, 0x05, 3, 64, 3, f())                       # SLL by 64
    _check_rr48(p, 0x05, 3, 65, 6, f())                       # SLL by 65
    _check_rr48(p, 0x06, INT_MIN, 127, 1, f())                # SRL by 127
    _check_rr48(p, 0x07, INT_MIN, (1 << 63) | 4, (M64 << 59) & M64, f())
    # SEL.C (0x12): chain is the placement fiber value.
    _load_hand(p, 1, 111)
    _load_hand(p, 2, 222)
    p.fixed(ri32(0x0B, 0, FIBER, ZERO, 0))                    # chain = 0
    p.fixed(rr48_enc(0x12, 0, DUAL_H1, src(0, 1, 0), src(0, 2, 0)))
    _check_h1(p, 222, f())
    _load_hand(p, 1, 111)
    _load_hand(p, 2, 222)
    p.fixed(ri32(0x0B, 0, FIBER, ZERO, 7))                    # chain = 7
    p.fixed(rr48_enc(0x12, 0, DUAL_H1, src(0, 1, 0), src(0, 2, 0)))
    _check_h1(p, 111, f())
    # RI48 op6 0x08-0x11; imm16 readings per S1.5.
    _check_ri48(p, 0x08, 1000, -32768, 1000 - 32768 & M64, f())  # ADDI
    _check_ri48(p, 0x08, 1000, 32767, 33767, f())             # ADDI
    _check_ri48(p, 0x09, M64, 0x8000, 0x8000, f())           # ANDI zext
    _check_ri48(p, 0x0A, 0x0F, 0x8000, 0x800F, f())          # ORI zext
    _check_ri48(p, 0x0B, M64, 0x8000, M64 ^ 0x8000, f())     # XORI zext
    _check_ri48(p, 0x0C, 1, 63, INT_MIN, f())                 # SLLI 63
    _check_ri48(p, 0x0D, INT_MIN, 63, 1, f())                 # SRLI 63
    _check_ri48(p, 0x0E, INT_MIN, 63, M64, f())               # SRAI 63
    _check_ri48(p, 0x0F, M64, 1, 1, f())                      # SLTI -1<1
    _check_ri48(p, 0x0F, 5, -10, 0, f())                      # SLTI 5<-10
    _check_ri48(p, 0x10, 5, -1, 1, f())                       # SLTIU vs 2^64-1
    _check_ri48(p, 0x10, M64, -1, 0, f())                     # SLTIU equal
    # SELI: chain predicate, imm sign-extended.
    _load_hand(p, 1, 333)
    p.fixed(ri32(0x0B, 0, FIBER, ZERO, 0))
    p.fixed(ri48_enc(0x11, 0, DUAL_H1, src(0, 1, 0), -12345))
    _check_h1(p, (-12345) & M64, f())
    _load_hand(p, 1, 333)
    p.fixed(ri32(0x0B, 0, FIBER, ZERO, 3))
    p.fixed(ri48_enc(0x11, 0, DUAL_H1, src(0, 1, 0), -12345))
    _check_h1(p, 333, f())
    # RI48 stack-adjust: SPEC/SP destination, fiber unchanged
    # (ruling 10 at 48 bits).
    p.li48(DUAL_H1, 0x4000)
    p.fixed(sys64_enc(23, 0, src(0, 1, 0), 0))                # SETSP
    p.fixed(ri32(0x0B, 0, FIBER, ZERO, 9))                    # chain = 9
    p.fixed(ri48_enc(0x08, 0, dst(3, 1), SP_SRC, 0x1000))     # addsp
    p.fixed(ri32(0x0B, 0, FIBER, FIB_SRC, -9))
    ok = "sp48_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    p.fixed(ri48_enc(0x08, 0, FIBER, SP_SRC, -0x5000))        # SP-0x5000
    ok = "sp48b_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    # Absolute placement + cursor re-base: RR48 into fiber 5.
    _load_hand(p, 1, 42)
    p.fixed(rr48_enc(0x00, 5, FIBER, src(0, 1, 0), ZERO))
    p.fixed(ri32(0x0B, 0, FIBER, FIB_SRC, -42))               # fiber5 = 42
    ok = "fib5_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    _check_cursor(p, 5, f())
    p.setf0()
    # Cross-lane placement: publish 77 to lane 1 hand 0 via RR48
    # absfiber 32, read it back remotely (ruling 1 binding).
    p.li48(DUAL_H1, 0)                                        # lane0 h1 = 0
    p.fixed(li48(32, DUAL_H1, 77))                            # lane1 h1 = 77
    p.fixed(rr48_enc(0x00, 32, DUAL_H0, src(0, 1, 0), ZERO))  # lane1 h0
    p.setf0()
    _load_hand(p, 1, 77)
    p.fixed(rr32(1, 0, FIBER, src(1, 1, 0), short(1, 0)))     # remote - 77
    ok = "rem48_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    # HAND destination: fiber register unchanged, hand written.
    _load_hand(p, 1, 55)                                      # fiber = 55
    p.fixed(rr48_enc(0x00, 0, dst(2, 3), src(0, 1, 0), ZERO))
    p.fixed(ri32(0x0B, 0, FIBER, FIB_SRC, -55))
    ok = "hand48_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    p.fixed(rr32(1, 0, FIBER, src(0, 3, 0), short(1, 0)))     # h3 - 55
    ok = "hand48b_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    p.exit_code(0)
    return p.build(), make_data({})


def build_m_ext():
    f = FailCodes(190)
    p = Prog().setf0()
    big1, big2 = 0x123456789ABCDEF0, 0xFEDCBA9876543210
    _check_rr48(p, 0x0A, big1, big2, (big1 * big2) & M64, f())  # MUL
    _check_rr48(p, 0x0A, M64, M64, 1, f())                      # MUL -1*-1
    _check_rr48(p, 0x0A, INT_MIN, 2, 0, f())                    # MUL wrap
    _check_rr48(p, 0x0B, big1, big2, oracle_mulh(big1, big2), f())
    _check_rr48(p, 0x0B, M64, M64, 0, f())                      # MULH -1*-1
    _check_rr48(p, 0x0B, M64, 1, M64, f())                      # MULH -1*1
    _check_rr48(p, 0x0B, INT_MIN, INT_MIN, 1 << 62, f())        # MULH
    _check_rr48(p, 0x0C, M64, M64, M64 - 1, f())                # MULHU
    _check_rr48(p, 0x0C, big1, big2, oracle_mulhu(big1, big2), f())
    _check_rr48(p, 0x0D, M64, M64, M64, f())                    # MULHSU -1*u
    _check_rr48(p, 0x0D, 2, M64, 1, f())                        # MULHSU
    _check_rr48(p, 0x0D, big1, big2, oracle_mulhsu(big1, big2), f())
    _check_rr48(p, 0x0D, (-3) & M64, 5, M64, f())               # MULHSU -3*5
    # DIV/REM sign rules (truncating, remainder sign of dividend).
    _check_rr48(p, 0x0E, 100, 7, 14, f())
    _check_rr48(p, 0x10, 100, 7, 2, f())
    _check_rr48(p, 0x0E, (-7) & M64, 2, M64 - 2, f())           # -3
    _check_rr48(p, 0x10, (-7) & M64, 2, M64, f())               # -1
    _check_rr48(p, 0x0E, 7, (-2) & M64, M64 - 2, f())           # -3
    _check_rr48(p, 0x10, 7, (-2) & M64, 1, f())
    _check_rr48(p, 0x0E, big1, 0x12345, oracle_div(big1, 0x12345), f())
    _check_rr48(p, 0x10, big2, 0x12345, oracle_rem(big2, 0x12345), f())
    _check_rr48(p, 0x0F, M64, 3, M64 // 3, f())                 # DIVU
    _check_rr48(p, 0x11, M64, 3, M64 % 3, f())                  # REMU
    _check_rr48(p, 0x0F, big1, big2, oracle_divu(big1, big2), f())
    _check_rr48(p, 0x11, big1, big2, oracle_remu(big1, big2), f())
    # Pinned edges: divide/remainder by zero, INT_MIN / -1.
    _check_rr48(p, 0x0E, 5, 0, M64, f())                        # DIV by 0
    _check_rr48(p, 0x0E, (-5) & M64, 0, M64, f())
    _check_rr48(p, 0x10, 5, 0, 5, f())                          # REM by 0
    _check_rr48(p, 0x10, (-5) & M64, 0, M64 - 4, f())
    _check_rr48(p, 0x0F, 5, 0, M64, f())                        # DIVU by 0
    _check_rr48(p, 0x11, 5, 0, 5, f())                          # REMU by 0
    _check_rr48(p, 0x0E, INT_MIN, M64, INT_MIN, f())            # overflow
    _check_rr48(p, 0x10, INT_MIN, M64, 0, f())
    _check_rr48(p, 0x0E, INT_MIN, 1, INT_MIN, f())
    _check_rr48(p, 0x10, INT_MIN, 2, 0, f())
    p.exit_code(0)
    return p.build(), make_data({})


def _check_brcmp(p, op, a, b, taken, fail):
    _load_hand(p, 1, a)
    _load_hand(p, 2, b)
    take = "bt_%d_%d" % (len(p.items), fail)
    done = "bd_%d_%d" % (len(p.items), fail)
    p.emit(6, lambda addr, L: brcmp_enc(op, 0, src(0, 1, 0),
                                        src(0, 2, 0),
                                        (L[take] - addr) // 2))
    if taken:
        p.exit_code(fail)          # fallthrough is wrong
    else:
        p.br_always(done)
    p.label(take)
    if not taken:
        p.exit_code(fail)          # taken is wrong
    return p.label(done)


def build_brcmp_callx():
    f = FailCodes(225)
    p = Prog().setf0()
    BEQ, BNE, BLT, BGE, BLTU, BGEU = 0x18, 0x19, 0x1A, 0x1B, 0x1C, 0x1D
    _check_brcmp(p, BEQ, 5, 5, True, f())
    _check_brcmp(p, BEQ, 5, 6, False, f())
    _check_brcmp(p, BNE, 5, 6, True, f())
    _check_brcmp(p, BNE, 5, 5, False, f())
    _check_brcmp(p, BLT, M64, 1, True, f())       # -1 < 1 signed
    _check_brcmp(p, BLT, 1, M64, False, f())
    _check_brcmp(p, BLT, 5, 5, False, f())
    _check_brcmp(p, BGE, 5, 5, True, f())
    _check_brcmp(p, BGE, M64, 1, False, f())
    _check_brcmp(p, BGE, 1, M64, True, f())
    _check_brcmp(p, BLTU, M64, 1, False, f())     # -1 huge unsigned
    _check_brcmp(p, BLTU, 1, M64, True, f())
    _check_brcmp(p, BGEU, M64, 1, True, f())
    _check_brcmp(p, BGEU, 1, M64, False, f())
    _check_brcmp(p, BGEU, 5, 5, True, f())
    # Backward branch loop: count hand1 down 10 -> 0 with BNE.
    p.li48(DUAL_H1, 10)
    p.label("count_loop")
    p.fixed(ri32(0x0B, 0, DUAL_H1, src(0, 1, 0), -1))
    p.emit(6, lambda a, L: brcmp_enc(BNE, 0, src(0, 1, 0), ZERO,
                                     (L["count_loop"] - a) // 2))
    p.fixed(ri32(0x0B, 0, FIBER, src(0, 1, 0), 0))
    ok = "loop_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    # Delta placement: cursor re-bases taken or not (S4.5).
    p.setf0()
    _load_hand(p, 1, 5)
    _load_hand(p, 2, 5)
    p.emit(6, lambda a, L: brcmp_enc(BEQ, 2, src(0, 1, 0),
                                     src(0, 2, 0),
                                     (L["delta_next"] - a) // 2))
    p.exit_code(f())                              # must be taken
    p.label("delta_next")
    _check_cursor(p, 2, f())
    p.emit(6, lambda a, L: brcmp_enc(BNE, 3, src(0, 1, 0),
                                     src(0, 2, 0),
                                     (L["delta_bad"] - a) // 2))
    _check_cursor(p, 5, f())                      # 2 + 3, not taken
    p.br_always("delta_done")
    p.label("delta_bad")
    p.exit_code(f())
    p.label("delta_done")
    p.setf0()
    # CALL.X link=1, src=ZERO + absolute offset, absfiber 3:
    # LR = return address, cursor re-based to fiber 3 in the
    # callee and still 3 after the JMP48 return.
    p.emit(6, lambda a, L: li48(0, DUAL_H2, L["callx_ret"]))
    p.emit(8, lambda a, L: callx_enc(3, 1, ZERO, L["callx_sub"]))
    p.label("callx_ret")
    _check_cursor(p, 3, f())
    p.br_always("callx_after")
    p.label("callx_sub")
    _check_cursor(p, 3, f())
    p.fixed(rr32(1, 0, FIBER, LR, short(2, 0)))   # LR - expected ret
    ok = "lr_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    p.fixed(jmp48(0, LR, 0))
    p.label("callx_after")
    p.setf0()
    # CALL.X link=0 is a far jump: LR unchanged, target from a
    # hand operand; then a negative byte offset form.
    p.li48(DUAL_H1, 0x1234)
    p.fixed(sys64_enc(24, 0, src(0, 1, 0), 0))    # SETLR sentinel
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["far_tgt"]))
    p.fixed(callx_enc(0, 0, src(0, 1, 0), 0))
    p.exit_code(f())                              # must jump
    p.label("far_tgt")
    p.fixed(ri32(0x0B, 0, DUAL_H1, LR, 0))
    _check_h1(p, 0x1234, f())
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["far_tgt2"] + 16))
    p.fixed(callx_enc(0, 0, src(0, 1, 0), -16))
    p.exit_code(f())                              # must jump
    p.label("far_tgt2")
    # CALL.X src=LR with link=1 reads the pre-instruction LR
    # (ruling 21): target is the old LR, LR becomes the return.
    p.li48(DUAL_H2, 0)                            # visited flag
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["lr_sub"]))
    p.fixed(sys64_enc(24, 0, src(0, 1, 0), 0))    # SETLR = lr_sub
    p.fixed(callx_enc(0, 1, LR, 0))
    p.label("lr_ret")
    p.fixed(ri32(0x0B, 0, FIBER, src(0, 2, 0), -1))  # flag - 1
    ok = "flag_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    p.br_always("lr_after")
    p.label("lr_sub")
    p.li48(DUAL_H2, 1)                            # visited
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["lr_ret"]))
    p.fixed(rr32(1, 0, FIBER, LR, short(1, 0)))   # LR - expected ret
    ok = "lr2_%d" % f.next
    p.brs(False, ok); p.exit_code(f()); p.label(ok)
    p.fixed(jmp48(0, LR, 0))
    p.label("lr_after")
    p.exit_code(0)
    return p.build(), make_data({})


CORE_TESTS = [
    ("rr48_ri48", build_rr48_ri48),
    ("m_ext", build_m_ext),
    ("brcmp_callx", build_brcmp_callx),
]

MEM_TESTS = [
    ("mem_basic", build_mem_basic),
    ("mem_guaranteed", build_mem_guaranteed),
    ("mem_chained", build_mem_chained),
    ("mem_unknown_none", build_mem_unknown_none),
    ("mem_reuse", build_mem_reuse),
    ("mem_cond", build_mem_cond),
    ("mem_prefetch", build_mem_prefetch),
    ("mem_fault_load", build_mem_fault_load),
    ("mem_fault_store", build_mem_fault_store),
    ("mem_breach", build_mem_breach),
    ("mem_loop", build_mem_loop),
    ("mem_fault_handler", build_mem_fault_handler),
    ("mem_breach_ecall", build_mem_breach_ecall),
    ("mem_breach_result", build_mem_breach_result),
    ("ambig_core", build_ambig_core),
]

DATA = 0x20000


def write_elf(path, payload, data=None):
    ehdr_size, phdr_size = 64, 56
    load_off = 0x1000
    data_off = 0x2000
    phnum = 2 if data is not None else 1
    assert len(payload) < data_off - load_off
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
        ehdr_size, phdr_size, phnum, 0, 0, 0,
    )
    phdrs = struct.pack(
        "<IIQQQQQQ",
        1,          # PT_LOAD
        7,          # R|W|X
        load_off, BASE, BASE,
        len(payload), len(payload),
        0x1000,
    )
    if data is not None:
        phdrs += struct.pack(
            "<IIQQQQQQ",
            1,          # PT_LOAD
            6,          # R|W
            data_off, DATA, DATA,
            len(data), len(data),
            0x1000,
        )
    with open(path, "wb") as f:
        f.write(ehdr + phdrs)
        f.write(bytes(load_off - ehdr_size - phdr_size * phnum))
        f.write(payload)
        if data is not None:
            f.write(bytes(data_off - load_off - len(payload)))
            f.write(data)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    write_elf(os.path.join(here, "test.elf"), build_test())
    write_elf(os.path.join(here, "illegal.elf"), build_illegal())
    write_elf(os.path.join(here, "illegal_fiber_payload.elf"),
              build_illegal_fiber_payload())
    write_elf(os.path.join(here, "illegal_lane.elf"),
              build_illegal_lane())
    write_elf(os.path.join(here, "fetch_odd.elf"), build_fetch_odd())
    write_elf(os.path.join(here, "ldesc_illegal.elf"),
              build_ldesc_illegal())
    names = []
    for name, builder in MEM_TESTS + CORE_TESTS:
        code, data = builder()
        write_elf(os.path.join(here, name + ".elf"), code, data)
        names.append(name + ".elf")
    print("wrote test.elf, illegal.elf, " + ", ".join(names))


if __name__ == "__main__":
    main()
