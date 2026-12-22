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
    # Stream 1 is configured before it is triggered (S7.7/S7.10):
    # descriptor stack window at DATA+0x700, bound DATA+0x400.
    _setup_stack(p, DATA + 0x700, DATA + 0x400)
    _pfconf(p, 1, DATA, 4, 0, 15, 0)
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


# --- FP48/RR3 tests --------------------------------------------------
# Directed checks for FP-ARITH/FP-MISC/FP-CHAIN and RR3 FMA/SEL
# (encoding doc S7.4/S4.4, ambiguity rulings 22-23). Expected bit
# patterns and fflags are literals derived from IEEE 754 /
# RISC-V semantics; a failed check exits with a distinct code.

def fp48_enc(op6, absfiber, d, s1, s2, funct):
    v = ((funct << 42) | (s2 << 32) | (s1 << 22) | (d << 16)
         | (absfiber << 8) | (op6 << 2) | 0b10)
    return struct.pack("<Q", v)[:6]


def rr3_enc(is_fma, delta, d, s1, s2, s3):
    op5 = 0x04 if is_fma else 0x05
    v = ((s3 << 36) | (s2 << 26) | (s1 << 16) | (d << 10)
         | (delta << 7) | (op5 << 2) | 0b10)
    return struct.pack("<Q", v)[:6]


DUAL_H3 = dst(1, 3)
H1_SRC, H2_SRC, H3_SRC = src(0, 1, 0), src(0, 2, 0), src(0, 3, 0)

F_ZERO = 0x0000000000000000
F_NEGZERO = 0x8000000000000000
F_HALF = 0x3FE0000000000000
F_ONE = 0x3FF0000000000000
F_ONE_ULP = 0x3FF0000000000001
F_NEGONE = 0xBFF0000000000000
F_NEGONE_ULP = 0xBFF0000000000001
F_1P5 = 0x3FF8000000000000
F_TWO = 0x4000000000000000
F_2P25 = 0x4002000000000000
F_2P5 = 0x4004000000000000
F_THREE = 0x4008000000000000
F_3P5 = 0x400C000000000000
F_3P75 = 0x400E000000000000
F_FOUR = 0x4010000000000000
F_SEVEN = 0x401C000000000000
F_TEN = 0x4024000000000000
F_13 = 0x402A000000000000
F_INF = 0x7FF0000000000000
F_NEGINF = 0xFFF0000000000000
F_QNAN = 0x7FF8000000000000          # canonical NaN (ruling 22)
F_QNAN_PAY = 0x7FFC000000000000
F_SNAN = 0x7FF4000000000000
F_EPS53 = 0x3CA0000000000000         # 2^-53, half ulp of 1.0
F_3EPS54 = 0x3CA8000000000000        # 3 * 2^-54, 3/4 ulp of 1.0
F_MAXFIN = 0x7FEFFFFFFFFFFFFF
F_MINNORM = 0x0010000000000000       # 2^-1022
F_MINSUB = 0x0000000000000001        # 2^-1074
F_2M1023 = 0x0008000000000000        # subnormal 2^-1023

NV, DZ, OF, UF, NX = 16, 8, 4, 2, 1
RNE, RTZ, RDN, RUP, RMM, DYN = 0, 1, 2, 3, 4, 7
FADD, FSUB, FMUL, FDIV, FSQRT, FMIN, FMAX = range(7)
FEQ, FLT, FLE = 0, 1, 2
FCVT_W_D, FCVT_WU_D, FCVT_D_W, FCVT_D_WU = 3, 4, 5, 6
FCVT_S_D, FCVT_D_S, FMV_D = 7, 8, 9


def _load_hand_fp(p, hand, value):
    """_load_hand with a short form for patterns whose low 22
    bits are zero (most FP constants): LI64 of value >> 22,
    then SLLI 22 (the sign extension shifts out)."""
    value &= M64
    if value & ((1 << 22) - 1) == 0 and value != 0:
        p.fixed(li64_enc(0, dst(1, hand), value >> 22))
        return p.fixed(ri32(16, 0, dst(1, hand), src(0, hand, 0), 22))
    return _load_hand(p, hand, value)


def _check_h1_fp(p, expected, fail):
    ok = "ok_%d_%d" % (len(p.items), fail)
    _load_hand_fp(p, 2, expected)
    p.fixed(rr32(1, 0, FIBER, H1_SRC, short(2, 0)))  # SUB
    p.brs(False, ok)
    p.exit_code(fail)
    return p.label(ok)


def _farith(p, fop, rm, a, b, expected, fail):
    _load_hand_fp(p, 1, a)
    _load_hand_fp(p, 2, b)
    s2 = 0 if fop == FSQRT else H2_SRC      # src2 field MBZ
    p.fixed(fp48_enc(0x02, 0, DUAL_H1, H1_SRC, s2, (fop << 3) | rm))
    return _check_h1_fp(p, expected, fail)


def _fmisc(p, fop, a, b, expected, fail):
    _load_hand_fp(p, 1, a)
    _load_hand_fp(p, 2, b)
    s2 = 0 if fop == FMV_D else H2_SRC      # src2 field MBZ
    p.fixed(fp48_enc(0x03, 0, DUAL_H1, H1_SRC, s2, fop))
    return _check_h1_fp(p, expected, fail)


def _wrcsr(p, csr, value):
    _load_hand_fp(p, 1, value)
    return p.fixed(sys64_enc(5, 0, H1_SRC, csr))


def _check_csr(p, csr, expected, fail):
    p.fixed(sys64_enc(4, 0, 0, csr))                 # RDCSR -> fiber
    p.fixed(ri32(0x0B, 0, DUAL_H1, FIB_SRC, 0))      # fiber -> hand1
    return _check_h1_fp(p, expected, fail)


def _check_fflags(p, expected, fail):
    return _check_csr(p, 1, expected, fail)


def _clear_fflags(p):
    return _wrcsr(p, 1, 0)


def _set_frm(p, rm):
    return _wrcsr(p, 2, rm)


def build_fp_arith():
    f = FailCodes(30)
    p = Prog().setf0()
    # Exact basics.
    _farith(p, FADD, RNE, F_1P5, F_2P25, F_3P75, f())
    _farith(p, FSUB, RNE, F_ONE, F_TWO, F_NEGONE, f())
    _farith(p, FMUL, RNE, F_1P5, F_1P5, F_2P25, f())
    _farith(p, FDIV, RNE, F_ONE, F_THREE, 0x3FD5555555555555, f())
    _farith(p, FSQRT, RNE, F_TWO, 0, 0x3FF6A09E667F3BCD, f())
    _farith(p, FSQRT, RNE, F_FOUR, 0, F_TWO, f())
    _farith(p, FMUL, RNE, 0x5F30000000000000, 0x5F30000000000000,
            0x7E70000000000000, f())                  # 2^500 squared
    _farith(p, FADD, RNE, F_MINSUB, F_MINSUB, 2, f())
    _farith(p, FMUL, RNE, F_MINNORM, F_HALF, F_2M1023, f())
    # Rounding: 1 + 2^-53 is an exact tie at 1.0.
    _farith(p, FADD, RNE, F_ONE, F_EPS53, F_ONE, f())
    _farith(p, FADD, RTZ, F_ONE, F_EPS53, F_ONE, f())
    _farith(p, FADD, RDN, F_ONE, F_EPS53, F_ONE, f())
    _farith(p, FADD, RUP, F_ONE, F_EPS53, F_ONE_ULP, f())
    _farith(p, FADD, RMM, F_ONE, F_EPS53, F_ONE_ULP, f())
    # Negative tie: -1 - 2^-53.
    _farith(p, FADD, RNE, F_NEGONE, 0xBCA0000000000000, F_NEGONE, f())
    _farith(p, FADD, RDN, F_NEGONE, 0xBCA0000000000000,
            F_NEGONE_ULP, f())
    _farith(p, FADD, RUP, F_NEGONE, 0xBCA0000000000000, F_NEGONE, f())
    _farith(p, FADD, RMM, F_NEGONE, 0xBCA0000000000000,
            F_NEGONE_ULP, f())
    # Above the tie: 1 + 3*2^-54 rounds up under RNE, down RTZ.
    _farith(p, FADD, RNE, F_ONE, F_3EPS54, F_ONE_ULP, f())
    _farith(p, FADD, RTZ, F_ONE, F_3EPS54, F_ONE, f())
    # DYN (rm = 7) follows frm; a static rm overrides frm.
    _set_frm(p, RUP)
    _farith(p, FADD, DYN, F_ONE, F_EPS53, F_ONE_ULP, f())
    _farith(p, FADD, RNE, F_ONE, F_EPS53, F_ONE, f())
    _set_frm(p, RTZ)
    _farith(p, FADD, DYN, F_ONE, F_EPS53, F_ONE, f())
    _set_frm(p, RNE)
    # Overflow result by rounding mode.
    _farith(p, FADD, RNE, F_MAXFIN, F_MAXFIN, F_INF, f())
    _farith(p, FADD, RTZ, F_MAXFIN, F_MAXFIN, F_MAXFIN, f())
    _farith(p, FADD, RDN, F_MAXFIN, F_MAXFIN, F_MAXFIN, f())
    _farith(p, FADD, RUP, 0xFFEFFFFFFFFFFFFF, 0xFFEFFFFFFFFFFFFF,
            0xFFEFFFFFFFFFFFFF, f())
    _farith(p, FADD, RDN, 0xFFEFFFFFFFFFFFFF, 0xFFEFFFFFFFFFFFFF,
            F_NEGINF, f())
    # Division by zero signs.
    _farith(p, FDIV, RNE, F_ONE, F_ZERO, F_INF, f())
    _farith(p, FDIV, RNE, F_NEGONE, F_ZERO, F_NEGINF, f())
    _farith(p, FDIV, RNE, F_ONE, F_NEGZERO, F_NEGINF, f())
    # Invalid operations yield the canonical NaN (ruling 22),
    # as does any NaN operand, payload not propagated.
    _farith(p, FDIV, RNE, F_ZERO, F_ZERO, F_QNAN, f())
    _farith(p, FSUB, RNE, F_INF, F_INF, F_QNAN, f())
    _farith(p, FMUL, RNE, F_ZERO, F_INF, F_QNAN, f())
    _farith(p, FDIV, RNE, F_INF, F_INF, F_QNAN, f())
    _farith(p, FSQRT, RNE, F_NEGONE, 0, F_QNAN, f())
    _farith(p, FADD, RNE, F_QNAN_PAY, F_ONE, F_QNAN, f())
    _farith(p, FADD, RNE, F_SNAN, F_ONE, F_QNAN, f())
    # FMIN/FMAX: values, signed zeros, NaN operand rules.
    _farith(p, FMIN, RNE, F_TWO, F_ONE, F_ONE, f())
    _farith(p, FMAX, RNE, F_TWO, F_ONE, F_TWO, f())
    _farith(p, FMIN, RNE, F_NEGZERO, F_ZERO, F_NEGZERO, f())
    _farith(p, FMAX, RNE, F_NEGZERO, F_ZERO, F_ZERO, f())
    _farith(p, FMIN, RNE, F_QNAN, F_ONE, F_ONE, f())
    _farith(p, FMAX, RNE, F_ONE, F_QNAN_PAY, F_ONE, f())
    _farith(p, FMIN, RNE, F_QNAN, F_QNAN_PAY, F_QNAN, f())
    _farith(p, FMAX, RNE, F_SNAN, F_ONE, F_ONE, f())
    # Absolute placement: FP48 into fiber 5 re-bases the cursor.
    _load_hand_fp(p, 1, F_1P5)
    _load_hand_fp(p, 2, F_2P25)
    p.fixed(fp48_enc(0x02, 5, FIBER, H1_SRC, H2_SRC, (FADD << 3) | RNE))
    p.fixed(ri32(0x0B, 0, DUAL_H1, FIB_SRC, 0))
    _check_cursor(p, 5, f())   # before the check load re-bases to 0
    _check_h1_fp(p, F_3P75, f())
    p.setf0()
    # HAND destination: hand written, fiber unchanged.
    _load_hand_fp(p, 1, F_ONE)
    _load_hand_fp(p, 2, F_TWO)               # fiber = 2.0 pattern
    p.fixed(fp48_enc(0x02, 0, dst(2, 3), H1_SRC, H2_SRC,
                     (FADD << 3) | RNE))
    p.fixed(ri32(0x0B, 0, DUAL_H1, FIB_SRC, 0))
    _check_h1_fp(p, F_TWO, f())
    p.fixed(ri32(0x0B, 0, DUAL_H1, H3_SRC, 0))
    _check_h1_fp(p, F_THREE, f())
    p.exit_code(0)
    return p.build(), make_data({})


def build_fp_flags():
    f = FailCodes(90)
    p = Prog().setf0()
    _clear_fflags(p)
    _check_fflags(p, 0, f())
    _farith(p, FADD, RNE, F_1P5, F_2P25, F_3P75, f())   # exact
    _check_fflags(p, 0, f())
    _farith(p, FDIV, RNE, F_ONE, F_THREE, 0x3FD5555555555555, f())
    _check_fflags(p, NX, f())
    _farith(p, FADD, RNE, F_ONE, F_ONE, F_TWO, f())     # exact, sticky
    _check_fflags(p, NX, f())
    _clear_fflags(p)                                    # CSR clear
    _check_fflags(p, 0, f())
    _farith(p, FDIV, RNE, F_ONE, F_ZERO, F_INF, f())
    _check_fflags(p, DZ, f())
    _farith(p, FDIV, RNE, F_ONE, F_THREE, 0x3FD5555555555555, f())
    _check_fflags(p, DZ | NX, f())                      # accumulates
    _clear_fflags(p)
    _farith(p, FADD, RNE, F_MAXFIN, F_MAXFIN, F_INF, f())
    _check_fflags(p, OF | NX, f())
    _clear_fflags(p)
    _farith(p, FDIV, RNE, F_MINSUB, F_TWO, F_ZERO, f())
    _check_fflags(p, UF | NX, f())
    _clear_fflags(p)
    _farith(p, FDIV, RUP, F_MINSUB, F_TWO, F_MINSUB, f())
    _check_fflags(p, UF | NX, f())
    _clear_fflags(p)
    _farith(p, FSQRT, RNE, F_NEGONE, 0, F_QNAN, f())
    _check_fflags(p, NV, f())
    # Comparisons: FEQ quiet (NV only on sNaN), FLT/FLE signal
    # on any NaN; FMIN/FMAX NV only on sNaN (S7.4).
    _clear_fflags(p)
    _fmisc(p, FEQ, F_SNAN, F_ONE, 0, f())
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _fmisc(p, FEQ, F_QNAN, F_ONE, 0, f())
    _check_fflags(p, 0, f())
    _clear_fflags(p)
    _fmisc(p, FLT, F_QNAN, F_ONE, 0, f())
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _fmisc(p, FLE, F_ONE, F_SNAN, 0, f())
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _farith(p, FMIN, RNE, F_SNAN, F_ONE, F_ONE, f())
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _farith(p, FMIN, RNE, F_QNAN, F_ONE, F_ONE, f())
    _check_fflags(p, 0, f())
    # Comparison values.
    _fmisc(p, FEQ, F_ONE, F_ONE, 1, f())
    _fmisc(p, FEQ, F_NEGZERO, F_ZERO, 1, f())
    _fmisc(p, FLT, F_NEGZERO, F_ZERO, 0, f())
    _fmisc(p, FLE, F_NEGZERO, F_ZERO, 1, f())
    _fmisc(p, FLT, F_ONE, F_TWO, 1, f())
    _fmisc(p, FLE, F_TWO, F_ONE, 0, f())
    _fmisc(p, FEQ, F_INF, F_INF, 1, f())
    _fmisc(p, FLT, F_NEGINF, F_MAXFIN, 1, f())
    # fcsr combined view: frm at [7:5], fflags at [4:0].
    _clear_fflags(p)
    _set_frm(p, RTZ)
    _farith(p, FDIV, RNE, F_ONE, F_ZERO, F_INF, f())
    _check_csr(p, 3, (RTZ << 5) | DZ, f())              # fcsr
    _check_csr(p, 2, RTZ, f())                          # frm
    _wrcsr(p, 3, (RUP << 5) | 0)                        # write fcsr
    _check_csr(p, 2, RUP, f())
    _check_fflags(p, 0, f())
    _set_frm(p, RNE)
    p.exit_code(0)
    return p.build(), make_data({})


def build_fp_cvt():
    f = FailCodes(140)
    p = Prog().setf0()
    # FCVT.W.D: rounding per frm (always-dynamic), NX on inexact.
    _clear_fflags(p)
    _fmisc(p, FCVT_W_D, F_1P5, 0, 2, f())
    _check_fflags(p, NX, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_W_D, F_TWO, 0, 2, f())
    _check_fflags(p, 0, f())
    _fmisc(p, FCVT_W_D, F_2P5, 0, 2, f())               # tie to even
    _fmisc(p, FCVT_W_D, F_3P5, 0, 4, f())
    _fmisc(p, FCVT_W_D, 0xBFF8000000000000, 0, M64 - 1, f())  # -1.5
    _set_frm(p, RTZ)
    _fmisc(p, FCVT_W_D, F_1P5, 0, 1, f())
    _fmisc(p, FCVT_W_D, 0xBFF8000000000000, 0, M64, f())
    _set_frm(p, RNE)
    # Saturation, RISC-V style (ruling 22): overflow and NaN
    # clip to the range end, NV set.
    _clear_fflags(p)
    _fmisc(p, FCVT_W_D, 0x43E0000000000000, 0, (1 << 63) - 1, f())
    _check_fflags(p, NV, f())                           # 2^63
    _fmisc(p, FCVT_W_D, F_QNAN, 0, (1 << 63) - 1, f())
    _fmisc(p, FCVT_W_D, F_INF, 0, (1 << 63) - 1, f())
    _fmisc(p, FCVT_W_D, F_NEGINF, 0, INT_MIN, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_W_D, 0xC3E0000000000000, 0, INT_MIN, f())
    _check_fflags(p, 0, f())                            # -2^63 exact
    _fmisc(p, FCVT_W_D, 0xC3E0000000000001, 0, INT_MIN, f())
    # FCVT.WU.D.
    _fmisc(p, FCVT_WU_D, F_1P5, 0, 2, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_WU_D, F_NEGONE, 0, 0, f())
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_WU_D, 0xBFE0000000000000, 0, 0, f())  # -0.5 RNE
    _check_fflags(p, NX, f())
    _set_frm(p, RDN)
    _clear_fflags(p)
    _fmisc(p, FCVT_WU_D, 0xBFE0000000000000, 0, 0, f())  # -0.5 RDN
    _check_fflags(p, NV, f())
    _set_frm(p, RNE)
    _fmisc(p, FCVT_WU_D, 0x43F0000000000000, 0, M64, f())  # 2^64
    _fmisc(p, FCVT_WU_D, F_QNAN, 0, M64, f())
    # FCVT.D.W / FCVT.D.WU.
    _fmisc(p, FCVT_D_W, M64, 0, F_NEGONE, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_D_W, (1 << 63) - 1, 0, 0x43E0000000000000, f())
    _check_fflags(p, NX, f())
    _fmisc(p, FCVT_D_W, (1 << 53) + 1, 0, 0x4340000000000000, f())
    _set_frm(p, RUP)
    _fmisc(p, FCVT_D_W, (1 << 53) + 1, 0, 0x4340000000000001, f())
    _set_frm(p, RNE)
    _fmisc(p, FCVT_D_WU, M64, 0, 0x43F0000000000000, f())
    _fmisc(p, FCVT_D_WU, 0, 0, F_ZERO, f())
    # FCVT.S.D: binary32 in the low 32 bits, high bits zero.
    _fmisc(p, FCVT_S_D, F_1P5, 0, 0x3FC00000, f())
    _fmisc(p, FCVT_S_D, 0x3FF0000010000000, 0, 0x3F800000, f())
    _set_frm(p, RUP)                                    # 1 + 2^-24 tie
    _fmisc(p, FCVT_S_D, 0x3FF0000010000000, 0, 0x3F800001, f())
    _set_frm(p, RNE)
    _clear_fflags(p)
    _fmisc(p, FCVT_S_D, 0x4C70000000000000, 0, 0x7F800000, f())
    _check_fflags(p, OF | NX, f())                      # 2^200
    _fmisc(p, FCVT_S_D, F_QNAN_PAY, 0, 0x7FC00000, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_S_D, F_SNAN, 0, 0x7FC00000, f())
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_S_D, F_MINSUB, 0, 0, f())
    _check_fflags(p, UF | NX, f())
    # FCVT.D.S: low 32 bits read, high bits ignored (ruling 23).
    _fmisc(p, FCVT_D_S, 0xDEADBEEF3FC00000, 0, F_1P5, f())
    _fmisc(p, FCVT_D_S, 0x00000001, 0, 0x36A0000000000000, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_D_S, 0x7FA00000, 0, F_QNAN, f())     # sNaN32
    _check_fflags(p, NV, f())
    _clear_fflags(p)
    _fmisc(p, FCVT_D_S, 0x7FC00001, 0, F_QNAN, f())     # qNaN32 payload
    _check_fflags(p, 0, f())
    # FMV.D: bit copy, payload preserved, no flags.
    _clear_fflags(p)
    _fmisc(p, FMV_D, F_SNAN, 0, F_SNAN, f())
    _check_fflags(p, 0, f())
    p.exit_code(0)
    return p.build(), make_data({})


def _set_chain(p, value):
    _load_hand_fp(p, 3, value)
    return p.fixed(ri32(0x0B, 0, FIBER, H3_SRC, 0))


def _fpchain(p, fop, rm, a, b, chain, expected, fail):
    _load_hand_fp(p, 1, a)
    _load_hand_fp(p, 2, b)
    _set_chain(p, chain)
    p.fixed(fp48_enc(0x13, 0, DUAL_H1, H1_SRC, H2_SRC, (fop << 3) | rm))
    return _check_h1_fp(p, expected, fail)


def _rr3(p, is_fma, a, b, c, expected, fail):
    _load_hand_fp(p, 1, a)
    _load_hand_fp(p, 2, b)
    _load_hand_fp(p, 3, c)
    p.fixed(rr3_enc(is_fma, 0, DUAL_H1, H1_SRC, H2_SRC, H3_SRC))
    return _check_h1_fp(p, expected, fail)


def build_fp_chain():
    f = FailCodes(200)
    p = Prog().setf0()
    # FMA.C: dst = fma(src1, src2, chain).
    _fpchain(p, 0, RNE, F_TWO, F_THREE, F_ONE, F_SEVEN, f())
    # Single rounding: (1+2^-52)(1-2^-53) - 1 = 2^-53 - 2^-105,
    # exactly representable (0x3C9FFFFFFFFFFFFE); a separate FMUL
    # rounds the product to 1.0 first and the sum is 0 (below).
    a, b = 0x3FF0000000000001, 0x3FEFFFFFFFFFFFFF
    _fpchain(p, 0, RNE, a, b, F_NEGONE, 0x3C9FFFFFFFFFFFFE, f())
    _farith(p, FMUL, RNE, a, b, F_ONE, f())
    _load_hand_fp(p, 2, F_NEGONE)
    p.fixed(fp48_enc(0x02, 0, DUAL_H1, H1_SRC, H2_SRC, (FADD << 3) | RNE))
    _check_h1_fp(p, F_ZERO, f())
    # FMA.C rm field and DYN: fma(1, 2^-53, 1) is the 1.0 tie.
    _fpchain(p, 0, RNE, F_ONE, F_EPS53, F_ONE, F_ONE, f())
    _fpchain(p, 0, RUP, F_ONE, F_EPS53, F_ONE, F_ONE_ULP, f())
    _set_frm(p, RTZ)
    _fpchain(p, 0, DYN, F_ONE, F_EPS53, F_ONE, F_ONE, f())
    _set_frm(p, RUP)
    _fpchain(p, 0, DYN, F_ONE, F_EPS53, F_ONE, F_ONE_ULP, f())
    _set_frm(p, RNE)
    # FMA.C accumulate: dst FIBER feeds the next chain value.
    _load_hand_fp(p, 1, F_TWO)
    _load_hand_fp(p, 2, F_THREE)
    _set_chain(p, F_ONE)
    p.fixed(fp48_enc(0x13, 0, FIBER, H1_SRC, H2_SRC, (0 << 3) | RNE))
    # Operands still at hand1.0/hand2.0; chain is now 7.0.
    p.fixed(fp48_enc(0x13, 0, DUAL_H1, H1_SRC, H2_SRC, (0 << 3) | RNE))
    _check_h1_fp(p, F_13, f())
    # FSEL.C: chain bit pattern is the predicate (-0.0 selects
    # src1); selection is bitwise, NaN payload preserved.
    _fpchain(p, 1, RNE, F_QNAN_PAY, F_NEGZERO, F_ZERO, F_NEGZERO, f())
    _fpchain(p, 1, RNE, F_QNAN_PAY, F_NEGZERO, 5, F_QNAN_PAY, f())
    _fpchain(p, 1, RNE, F_QNAN_PAY, F_NEGZERO, F_NEGZERO,
             F_QNAN_PAY, f())
    # RR3 FMA: arbitrary triple, always-dynamic, single rounding.
    _rr3(p, True, F_TWO, F_THREE, F_FOUR, F_TEN, f())
    _rr3(p, True, a, b, F_NEGONE, 0x3C9FFFFFFFFFFFFE, f())
    _set_frm(p, RUP)
    _rr3(p, True, F_ONE, F_EPS53, F_ONE, F_ONE_ULP, f())
    _set_frm(p, RTZ)
    _rr3(p, True, F_ONE, F_EPS53, F_ONE, F_ONE, f())
    _set_frm(p, RNE)
    _clear_fflags(p)
    _rr3(p, True, F_INF, F_ZERO, F_ONE, F_QNAN, f())
    _check_fflags(p, NV, f())
    _rr3(p, True, F_TWO, F_THREE, F_NEGINF, F_NEGINF, f())
    _rr3(p, True, F_TWO, F_THREE, F_QNAN_PAY, F_QNAN, f())
    # RR3 SEL: src1 bit pattern predicates, bitwise.
    _rr3(p, False, F_ZERO, F_QNAN_PAY, F_NEGZERO, F_NEGZERO, f())
    _rr3(p, False, F_QNAN_PAY, F_QNAN_PAY, F_NEGZERO, F_QNAN_PAY, f())
    _rr3(p, False, F_NEGZERO, F_ONE, F_TWO, F_ONE, f())
    # RR3 delta placement: delta 1 from fiber 0 lands in fiber 1
    # and re-bases the cursor.
    p.setf0()
    _load_hand_fp(p, 1, 1)
    _load_hand_fp(p, 2, 42)
    _load_hand_fp(p, 3, 43)
    p.fixed(rr3_enc(False, 1, FIBER, H1_SRC, H2_SRC, H3_SRC))
    p.fixed(ri32(0x0B, 0, DUAL_H1, FIB_SRC, 0))
    _check_cursor(p, 1, f())   # before the check load re-bases to 0
    _check_h1_fp(p, 42, f())
    p.setf0()
    p.exit_code(0)
    return p.build(), make_data({})



# --- Stream / descriptor-stack tests (S7.7/S7.10) -------------------
# Descriptor stack window at STACK = DATA+0x700, bound DATA+0x400
# unless a program says otherwise. Watermark/window state is
# observed through the spill image in stack memory after a
# PUSH/POP/LDESC boundary writeback (ordinary loads of the stack
# region are test-only observability; architecturally the region
# is runtime-owned and program accesses aliasing it are a
# contract violation, S7.10). Model watermark policy is degree 1:
# one element per trigger, capped at the pattern total (ruling 24).

PFSP, PFLIMIT, TCAUSE, TFADDR, TEPC, TVEC = 1984, 1985, 1986, 1987, 1988, 1989
STACK = 0x20700            # DATA + 0x700
STACK_LIMIT = 0x20400      # DATA + 0x400


def pfconf_enc(stream, base_src, stride, form, count, intent):
    v = ((intent << 59) | ((count & 0xFFF) << 47) | (form << 45)
         | ((stride & 0xFFFF) << 29) | (base_src << 19)
         | (stream << 16) | (0 << 8) | (0x01 << 2) | 0b11)
    return struct.pack("<Q", v)


def sys16_enc(sysop):
    return struct.pack("<H", (sysop << 7) | (0x1F << 2))


def sys32_enc(sysop):
    return struct.pack("<I", (sysop << 7) | (0x1D << 2) | 0b01)


def push_enc(n):
    return sys16_enc(5 + n)          # PUSH n, sysop 6-13


def pop_enc(n):
    return sys16_enc(13 + n)         # POP n, sysop 14-21


def ldesc_enc(cnt, src1):
    v = (src1 << 19) | ((cnt - 1) << 16) | (0 << 8) | (0x04 << 2) | 0b11
    return struct.pack("<Q", v)


def template_enc(offset, count, stride, form, intent, valid):
    v = (((offset & 0xFFFFFFFF) << 32) | ((count & 0xFFF) << 20)
         | ((stride & 0xFFFF) << 4) | (form << 2) | (intent << 1) | valid)
    return struct.pack("<Q", v)


def _setup_stack(p, pfsp, pflimit):
    _wrcsr(p, PFLIMIT, pflimit)
    return _wrcsr(p, PFSP, pfsp)


def _pfconf(p, stream, base, stride, form, count, intent):
    _load_hand(p, 1, base)
    return p.fixed(pfconf_enc(stream, H1_SRC, stride, form, count, intent))


def _trigger(p, size, stream, kind=ZEXT, addr=None):
    p.ldop(size, NONE, kind=kind, stream=stream)
    return p.lda(DATA if addr is None else addr)


def _check_mem(p, addr, expected, fail):
    p.ldop(D, NONE).lda(addr)
    p.fixed(ri32(0x0B, 0, DUAL_H1, result_src(0), 0))
    return _check_h1(p, expected, fail)


def _desc_hi(stride, count, form, intent, valid, gran, gran_valid, wm):
    return ((stride & 0xFFFF) | (count << 16) | (form << 28)
            | (intent << 30) | (valid << 31) | (gran << 32)
            | (gran_valid << 34) | (wm << 35))


def _check_desc(p, addr, base, stride, count, form, intent,
                gran, gran_valid, wm, f):
    _check_mem(p, addr, base, f())
    return _check_mem(p, addr + 8,
                      _desc_hi(stride, count, form, intent, 1,
                               gran, gran_valid, wm), f())


def _check_desc_invalid(p, addr, f):
    _check_mem(p, addr, 0, f())
    return _check_mem(p, addr + 8, 0, f())


def build_stream_basic():
    f = FailCodes(20)
    p = Prog().setf0()
    _setup_stack(p, STACK, STACK_LIMIT)
    # PFCONF + demand/kind=3 triggers latch granularity D and
    # advance the watermark; stream 0 triggers nothing.
    _pfconf(p, 1, DATA, 8, 0, 15, 1)
    _trigger(p, D, 1)
    _trigger(p, D, 1, addr=DATA + 8)
    _trigger(p, D, 1, kind=PREFETCH)
    _trigger(p, D, 0)
    _pfconf(p, 7, DATA + 0x100, -8, 0, 3, 0)
    _trigger(p, W, 7)
    # PUSH 1 spills id 7 (watermark in the image), id 1 renumbers
    # to id 2, entering id 1 is invalid.
    p.fixed(push_enc(1))
    _check_csr(p, PFSP, STACK - 16, f())
    _check_desc(p, STACK + 96, DATA + 0x100, -8, 3, 0, 0, W, 1, 1, f)
    _check_desc_invalid(p, STACK - 16, f)
    # Fresh id 1 configures independently; caller stream stays
    # triggerable at renumbered id 2 (watermark 3 -> 4).
    _pfconf(p, 1, DATA + 0x200, 4, 0, 7, 0)
    _trigger(p, W, 1)
    _trigger(p, D, 2)
    p.fixed(push_enc(6))
    _check_csr(p, PFSP, STACK - 112, f())
    _check_desc(p, STACK, DATA, 8, 15, 0, 1, D, 1, 4, f)
    _check_desc(p, STACK - 16, DATA + 0x200, 4, 7, 0, 0, W, 1, 1, f)
    # POP round-trip: both descriptors resume with watermarks.
    p.fixed(pop_enc(6))
    _trigger(p, D, 2)
    p.fixed(pop_enc(1))
    _check_csr(p, PFSP, STACK, f())
    _trigger(p, D, 1)
    _trigger(p, W, 7)
    p.fixed(push_enc(7))
    _check_desc(p, STACK, DATA, 8, 15, 0, 1, D, 1, 6, f)
    _check_desc(p, STACK + 96, DATA + 0x100, -8, 3, 0, 0, W, 1, 2, f)
    p.fixed(pop_enc(7))
    # PFCONF resets watermark and granularity: a different size
    # latches, and the watermark caps at the 2-element total.
    _pfconf(p, 1, DATA + 0x80, 2, 0, 1, 0)
    _trigger(p, H, 1)
    _trigger(p, H, 1)
    _trigger(p, H, 1)
    p.fixed(push_enc(7))
    _check_desc(p, STACK, DATA + 0x80, 2, 1, 0, 0, H, 1, 2, f)
    p.fixed(pop_enc(7))
    # 2D form: 2 rows x 4 elements, watermark caps at 8.
    _pfconf(p, 2, DATA + 0x300, 64, 1, (1 << 6) | 3, 1)
    for _ in range(9):
        _trigger(p, B, 2)
    p.fixed(sys32_enc(6))            # PUSH 1 in the SYS32 form
    _check_desc(p, STACK + 16, DATA + 0x300, 64, (1 << 6) | 3,
                1, 1, B, 1, 8, f)
    _check_desc_invalid(p, STACK - 16, f)
    p.fixed(pop_enc(1))
    p.exit_code(0)
    return p.build(), make_data({}, size=0x1000)


def build_stream_stack():
    f = FailCodes(30)
    p = Prog().setf0()
    _setup_stack(p, STACK, STACK_LIMIT)
    _pfconf(p, 1, DATA, 8, 0, 31, 0)
    _trigger(p, D, 1)
    _trigger(p, D, 1)
    # LDESC 2: template 1 base = src1 + (-64), template 2 sparse
    # (valid = 0, garbage bits ignored). Execution continuing at
    # the checks proves the literal block is skipped.
    _load_hand(p, 1, DATA + 0x100)
    p.fixed(ldesc_enc(2, H1_SRC)
            + template_enc(-64, 7, 4, 0, 1, 1)
            + template_enc(12345, 0xABC, -123, 3, 1, 0))
    _check_csr(p, PFSP, STACK - 32, f())
    _check_desc(p, STACK - 32, DATA + 0xC0, 4, 7, 0, 1, 0, 0, 0, f)
    _check_desc_invalid(p, STACK - 16, f)
    _trigger(p, W, 1)                # template stream, id 1
    _trigger(p, D, 3)                # caller renumbered to id 3
    _pfconf(p, 2, DATA + 0x180, 16, 0, 3, 0)
    _trigger(p, D, 2)
    # Nested pushes: PUSH 2, configure inner id 1, PUSH 5 spills
    # template/stream-2/caller with watermarks.
    p.fixed(push_enc(2))
    _pfconf(p, 1, DATA + 0x280, 1, 0, 0, 0)
    _trigger(p, B, 1)
    p.fixed(push_enc(5))
    _check_csr(p, PFSP, STACK - 144, f())
    _check_desc(p, STACK - 32, DATA + 0xC0, 4, 7, 0, 1, W, 1, 1, f)
    _check_desc(p, STACK - 16, DATA + 0x180, 16, 3, 0, 0, D, 1, 1, f)
    _check_desc(p, STACK, DATA, 8, 31, 0, 0, D, 1, 3, f)
    # Nested pops refill in order; watermarks keep advancing.
    p.fixed(pop_enc(5))
    _trigger(p, D, 5)                # caller at id 5
    p.fixed(pop_enc(2))
    _trigger(p, W, 1)                # template back at id 1
    _trigger(p, D, 3)
    p.fixed(pop_enc(2))
    _check_csr(p, PFSP, STACK, f())
    _trigger(p, D, 1)
    p.fixed(push_enc(7))
    _check_desc(p, STACK, DATA, 8, 31, 0, 0, D, 1, 6, f)
    # Entering slots reuse the popped template/stream-2 slots
    # below the window and are invalidated there.
    _check_desc_invalid(p, STACK - 32, f)
    p.fixed(pop_enc(7))
    # Context-switch writeback protocol: PUSH 8 spills the whole
    # window; restore writes pfsp back (refill) and POPs 8.
    p.fixed(push_enc(8))
    _check_csr(p, PFSP, STACK - 128, f())
    _check_desc(p, STACK, DATA, 8, 31, 0, 0, D, 1, 6, f)
    _wrcsr(p, PFSP, STACK - 128)
    p.fixed(pop_enc(8))
    _check_csr(p, PFSP, STACK, f())
    _trigger(p, D, 1)
    # WRCSR pfsp alone refills the window from stack memory.
    p.fixed(push_enc(8))
    _wrcsr(p, PFSP, STACK)
    _check_csr(p, PFSP, STACK, f())
    _trigger(p, D, 1)
    # Unbalanced POP after configuration: mechanical refill from
    # stack memory above the window (ruling 26). A forged image
    # above the window refills into id 7 and triggers as hint
    # state only.
    forged_hi = _desc_hi(8, 7, 0, 1, 1, 0, 0, 3)
    p.stop(D, 1).sta(STACK + 112).std(DATA + 0x380)
    p.stop(D, 1, link=1).sta(STACK + 120).std(forged_hi)
    p.fixed(pop_enc(1))
    _check_csr(p, PFSP, STACK + 16, f())
    _trigger(p, D, 7)
    p.fixed(push_enc(7))
    _check_desc(p, STACK + 112, DATA + 0x380, 8, 7, 0, 1, D, 1, 4, f)
    p.exit_code(0)
    return p.build(), make_data({}, size=0x1000)


def _check_csr_handler(p, csr, expected, fail):
    """CSR check inside a trap handler: on failure clear tvec
    first so the exit ECALL is a simulator syscall again."""
    ok = "hok_%d_%d" % (len(p.items), fail)
    p.fixed(sys64_enc(4, 0, 0, csr))                 # RDCSR -> fiber
    p.fixed(ri32(0x0B, 0, DUAL_H1, FIB_SRC, 0))      # fiber -> hand1
    _load_hand(p, 2, expected)
    p.fixed(rr32(1, 0, FIBER, H1_SRC, short(2, 0)))  # SUB
    p.brs(False, ok)
    p.li48(DUAL_H1, 0)
    p.fixed(sys64_enc(5, 0, H1_SRC, TVEC))           # WRCSR tvec = 0
    p.exit_code(fail)
    return p.label(ok)


def _tret_skip(p, skip):
    p.fixed(sys64_enc(4, 0, 0, TEPC))                # RDCSR tepc
    p.fixed(ri32(0x0B, 0, FIBER, FIB_SRC, skip))     # tepc += skip
    p.fixed(sys64_enc(5, 0, FIB_SRC, TEPC))          # WRCSR tepc
    return p.fixed(sys16_enc(22))                    # TRET


def build_stream_trap():
    f = FailCodes(40)
    p = Prog().setf0()
    _setup_stack(p, STACK, STACK - 32)
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["handler1"]))
    p.fixed(sys64_enc(5, 0, H1_SRC, TVEC))
    _pfconf(p, 1, DATA, 8, 0, 15, 0)
    _trigger(p, D, 1)
    p.fixed(push_enc(2))             # pfsp = pflimit, still legal
    p.fixed(push_enc(1))             # overflow: cause 5 to handler1
    p.fixed(pop_enc(2))
    _trigger(p, D, 1)                # window unchanged by overflow
    # LDESC overflow traps whole: no shift, no template loaded.
    _wrcsr(p, PFLIMIT, STACK)
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["handler2"]))
    p.fixed(sys64_enc(5, 0, H1_SRC, TVEC))
    _load_hand(p, 1, DATA)
    p.fixed(ldesc_enc(1, H1_SRC)
            + template_enc(0x999, 7, 4, 0, 1, 1))
    _wrcsr(p, PFLIMIT, STACK_LIMIT)
    _trigger(p, D, 1)
    p.fixed(push_enc(7))
    _check_desc(p, STACK, DATA, 8, 15, 0, 0, D, 1, 3, f)
    p.fixed(pop_enc(7))
    _wrcsr(p, TVEC, 0)
    p.exit_code(0)
    # Handler 1: PUSH overflow at pfsp = STACK-32, attempted
    # STACK-48; pfsp unchanged; skip the 2-byte PUSH and return.
    p.label("handler1")
    _check_csr_handler(p, TCAUSE, 5, f())
    _check_csr_handler(p, TFADDR, STACK - 48, f())
    _check_csr_handler(p, PFSP, STACK - 32, f())
    _tret_skip(p, 2)
    # Handler 2: LDESC overflow at pfsp = STACK, attempted
    # STACK-16; skip header + literal template (16 bytes).
    p.label("handler2")
    _check_csr_handler(p, TCAUSE, 5, f())
    _check_csr_handler(p, TFADDR, STACK - 16, f())
    _check_csr_handler(p, PFSP, STACK, f())
    _tret_skip(p, 16)
    return p.build(), make_data({}, size=0x1000)


def fence32_enc():
    return struct.pack("<I", (0x1C << 2) | 0b01)   # FENCE32, MBZ = 0


def build_fence_trap():
    # Ruling 30: FENCE32 and SYS64 FENCE (sysop 2) are reserved
    # encodings and trap as illegal instructions in v1 -- not nops,
    # not descriptor drain points. The FENCE32 is issued with a
    # store descriptor pending (phases program-order after it):
    # the trap is cause 0 / tfaddr 0 at the FENCE, the descriptor
    # is neither drained nor breached, and after skip-and-TRET its
    # phases bind and the stored value round-trips.
    f = FailCodes(60)
    p = Prog().setf0()
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["handler1"]))
    p.fixed(sys64_enc(5, 0, src(0, 1, 0), TVEC))
    p.stop(D, 1)                       # pending store descriptor
    p.fixed(fence32_enc())             # traps illegal to handler1
    p.sta(DATA).std(0xF00DF00DF00DF00D)
    p.ldop(D, UNKNOWN).lda(DATA)
    p.check_result(0, 0xF00DF00DF00DF00D, f())
    p.emit(6, lambda a, L: li48(0, DUAL_H1, L["handler2"]))
    p.fixed(sys64_enc(5, 0, src(0, 1, 0), TVEC))
    p.fixed(sys64_enc(2, 0, 0, 0))     # SYS64 FENCE: traps illegal
    p.li48(DUAL_H1, 0)
    p.fixed(sys64_enc(5, 0, src(0, 1, 0), TVEC))
    p.exit_code(0)
    # Handler 1: FENCE32 illegal, skip its 4 bytes and return to
    # the pending store's phase writes.
    p.label("handler1")
    _check_csr_handler(p, TCAUSE, 0, f())
    _check_csr_handler(p, TFADDR, 0, f())
    _tret_skip(p, 4)
    # Handler 2: SYS64 FENCE illegal, skip its 8 bytes.
    p.label("handler2")
    _check_csr_handler(p, TCAUSE, 0, f())
    _check_csr_handler(p, TFADDR, 0, f())
    _tret_skip(p, 8)
    return p.build(), make_data({})


def build_stream_breach_gran():
    # Granularity mismatch: latch D, then trigger with W.
    p = Prog().setf0()
    _setup_stack(p, STACK, STACK_LIMIT)
    _pfconf(p, 1, DATA, 8, 0, 15, 0)
    _trigger(p, D, 1)
    _trigger(p, W, 1)                # contract breach
    p.exit_code(0)                   # unreachable
    return p.build()


def build_stream_breach_invalid():
    # Trigger on an invalid (never configured) descriptor.
    p = Prog().setf0()
    _setup_stack(p, STACK, STACK_LIMIT)
    _trigger(p, D, 1)                # contract breach
    p.exit_code(0)                   # unreachable
    return p.build()


def build_stream_breach_unconf():
    # PFCONF before the runtime configures pfsp/pflimit.
    p = Prog().setf0()
    _pfconf(p, 1, DATA, 8, 0, 15, 0)  # contract breach
    p.exit_code(0)                   # unreachable
    return p.build()


def build_stream_breach_pop():
    # POP in the reset state: depth is known to be zero.
    p = Prog().setf0()
    p.fixed(pop_enc(1))              # contract breach
    p.exit_code(0)                   # unreachable
    return p.build()


def build_stream_overflow_reset():
    # PUSH with pfsp = pflimit = 0 traps overflow, tfaddr wraps.
    p = Prog().setf0()
    p.fixed(push_enc(1))
    p.exit_code(0)                   # unreachable
    return p.build()


def build_stream_overflow_limit():
    # PUSH below pflimit traps overflow, tfaddr = attempted pfsp.
    p = Prog().setf0()
    _setup_stack(p, STACK, STACK)
    p.fixed(push_enc(1))
    p.exit_code(0)                   # unreachable
    return p.build()


STREAM_TESTS = [
    ("stream_basic", build_stream_basic),
    ("stream_stack", build_stream_stack),
    ("stream_trap", build_stream_trap),
]

def build_illegal_fp_rm():
    # FP-ARITH rm = 5 is reserved (S7.4/S10).
    return setf(0, 0) + fp48_enc(0x02, 0, FIBER, ZERO, ZERO,
                                 (FADD << 3) | 5)


def build_illegal_fp_misc():
    # FP-MISC fop 0x0A is reserved (S7.4/S10).
    return setf(0, 0) + fp48_enc(0x03, 0, FIBER, ZERO, ZERO, 0x0A)


def build_illegal_fp_chain():
    # FP-CHAIN fop 2 is reserved (S7.4/S10).
    return setf(0, 0) + fp48_enc(0x13, 0, FIBER, ZERO, ZERO,
                                 (2 << 3) | RNE)


def build_illegal_frm():
    # Writing frm with 5 traps (S7.9/S10 item 16).
    p = Prog().setf0()
    _wrcsr(p, 2, 5)
    p.exit_code(0)   # unreachable
    return p.build()


FP_TESTS = [
    ("fp_arith", build_fp_arith),
    ("fp_flags", build_fp_flags),
    ("fp_cvt", build_fp_cvt),
    ("fp_chain", build_fp_chain),
]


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
    ("fence_trap", build_fence_trap),
]


# --- Checked-simulator contract tests (D11, ruling 73) -------------
# Run by the Makefile both unchecked and with
# DAGGER_CHECK_CONTRACT=1. check_pass is contract-correct and must
# exit 0 in both modes. Each check_bad_* program encodes a wrong
# guaranteed/chained contract: unchecked it silently executes the
# contract value (exit 77/78 where the program checks the true
# value, exit 0 where the bytes coincide or the check is deferred
# past the consumer); checked it must fail loudly with exit 5.

def build_check_pass():
    pat0 = 0xA7A6A5A4A3A2A1A0
    pat80 = 0x5F5E5D5C5B5A5958
    pat96 = 0x6F6E6D6C6B6A6968
    p = Prog().setf0()
    # Guaranteed partial coverage, named store sole producer:
    # bytes 2-5 from the store, the rest from memory.
    p.stop(W, 1).sta(DATA + 2).std(0x11223344)                    # pos 0
    p.ldop(D, GUARANTEED).lda(DATA)
    p.check_result(0, 0xA7A611223344A1A0, 201)
    # Guaranteed dep distance with a newer non-covering store.
    p.stop(D, 1, link=1).sta(DATA + 16).std(0xAAAA000000000001)   # pos 1
    p.stop(D, 1, link=1).sta(DATA + 32).std(0xBBBB000000000002)   # pos 2
    p.ldop(D, GUARANTEED, dep=1).lda(DATA + 16)
    p.check_result(0, 0xAAAA000000000001, 202)
    # Chained dual walk: class-1 D store shadowed on bytes 0-3 by
    # a newer class-0 W store; the class-2 store does not alias.
    p.stop(D, 1, link=1).sta(DATA + 48).std(0x1111111111111111)   # pos 3
    p.stop(D, 2).sta(DATA + 64).std(0x2222222222222222)           # pos 4
    p.stop(W, 0).sta(DATA + 48).std(0x33333333)                   # pos 5
    p.ldop(D, CHAINED, dep=1).lda(DATA + 48)
    p.check_result(0, 0x1111111133333333, 203)
    # Chained walk exhausting both chains to live-in memory.
    p.ldop(D, CHAINED, dep=2).lda(DATA + 80)
    p.check_result(0, pat80, 204)
    # Unknown and none are unaffected by checked mode.
    p.ldop(D, UNKNOWN).lda(DATA + 48)
    p.check_result(0, 0x1111111133333333, 205)
    p.ldop(D, NONE).lda(DATA + 96)
    p.check_result(0, pat96, 206)
    # Deferred guaranteed check: an unrelated older store's phases
    # are program-order after the consumer. Checked mode must not
    # stall the consumer (no false readiness breach); the check
    # completes when the address phase arrives.
    p.stop(D, 1, link=3).sta(DATA + 112).std(0x4444000000000004)  # pos 6
    p.stop(D, 2, link=3)                                          # pos 7
    p.ldop(D, GUARANTEED, dep=1).lda(DATA + 112)
    p.check_result(0, 0x4444000000000004, 207)
    p.sta(DATA + 128).std(0x5555000000000005)
    # Deferred chained check, same shape.
    p.stop(D, 1, link=2).sta(DATA + 144).std(0x6666000000000006)  # pos 8
    p.stop(D, 2, link=2)                                          # pos 9
    p.ldop(D, CHAINED, dep=1).lda(DATA + 144)
    p.check_result(0, 0x6666000000000006, 208)
    p.sta(DATA + 160).std(0x7777000000000007)
    p.exit_code(0)
    return p.build(), make_data({0: pat0, 80: pat80, 96: pat96})


def build_check_bad_guaranteed():
    # Wrong dep distance: dep=1 names the older store, but the
    # newer store is the true producer. Unchecked the load returns
    # the named store's stale value and the true-value check exits
    # 77; checked mode flags it (exit 5) before the consumer.
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1111000000000001)
    p.stop(D, 1, link=1).sta(DATA).std(0x2222000000000002)
    p.ldop(D, GUARANTEED, dep=1).lda(DATA)
    p.check_result(0, 0x2222000000000002, 77)
    p.exit_code(0)
    return p.build(), make_data({})


def build_check_bad_guaranteed_claim():
    # False sole-producer claim with coinciding bytes: both stores
    # write the same value, so unchecked execution is value-correct
    # (exit 0), but the named store is not the producer. Checked
    # mode flags the claim itself (exit 5).
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1111000000000001)
    p.stop(D, 1, link=1).sta(DATA).std(0x1111000000000001)
    p.ldop(D, GUARANTEED, dep=1).lda(DATA)
    p.check_result(0, 0x1111000000000001, 77)
    p.exit_code(0)
    return p.build(), make_data({})


def build_check_bad_chained():
    # Wrong alias class: the producing store is class 2, the load
    # walks class 1 union 0 and misses it. Unchecked the load
    # returns the class-1 value and the true-value check exits 78;
    # checked mode flags the incomplete walk (exit 5).
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1111000000000001)
    p.stop(D, 2).sta(DATA).std(0x2222000000000002)
    p.ldop(D, CHAINED, dep=1).lda(DATA)
    p.check_result(0, 0x2222000000000002, 78)
    p.exit_code(0)
    return p.build(), make_data({})


def build_check_bad_chained_claim():
    # Incomplete walk with coinciding bytes: the missed class-2
    # producer wrote the same value, so unchecked execution is
    # value-correct (exit 0); checked mode flags the walk (exit 5).
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1111000000000001)
    p.stop(D, 2).sta(DATA).std(0x1111000000000001)
    p.ldop(D, CHAINED, dep=1).lda(DATA)
    p.check_result(0, 0x1111000000000001, 78)
    p.exit_code(0)
    return p.build(), make_data({})


def build_check_bad_deferred():
    # Wrong guaranteed contract whose check is deferred past the
    # consumer by an unrelated older store's late address phase.
    # The consumer accepts the contract (stale) value, so unchecked
    # exits 0; checked mode flags it when the phase arrives,
    # before the exit ECALL.
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1111000000000001)                # pos 0
    p.stop(D, 1, link=1).sta(DATA).std(0x2222000000000002)        # pos 1
    p.stop(D, 2)                                                  # pos 2
    p.ldop(D, GUARANTEED, dep=2).lda(DATA)
    p.check_result(0, 0x1111000000000001, 79)
    p.sta(DATA + 64).std(0x3333000000000003)
    p.exit_code(0)
    return p.build(), make_data({})



def build_check_bad_overwritten():
    # False sole-producer claim whose true producer has been
    # overwritten in the 64-deep STA ring: pos 0 produces DATA,
    # 64 intervening stores to DATA+64 push it out of the ring,
    # and dep=63 names a non-covering store. Unchecked the load
    # reads the committed value from memory and exits 0; checked
    # mode judges the producer by history identity and flags it.
    p = Prog().setf0()
    p.stop(D, 1).sta(DATA).std(0x1111000000000001)                # pos 0
    for i in range(64):
        p.stop(D, 1, link=1).sta(DATA + 64).std(i)                # pos 1..64
    p.ldop(D, GUARANTEED, dep=63).lda(DATA)
    p.check_result(0, 0x1111000000000001, 80)
    p.exit_code(0)
    return p.build(), make_data({})


CHECK_TESTS = [
    ("check_pass", build_check_pass),
    ("check_bad_guaranteed", build_check_bad_guaranteed),
    ("check_bad_guaranteed_claim", build_check_bad_guaranteed_claim),
    ("check_bad_chained", build_check_bad_chained),
    ("check_bad_chained_claim", build_check_bad_chained_claim),
    ("check_bad_deferred", build_check_bad_deferred),
    ("check_bad_overwritten", build_check_bad_overwritten),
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
        0xDA66,     # e_machine: EM_DAGGER provisional private value (ruling 32)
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
    write_elf(os.path.join(here, "illegal_fp_rm.elf"),
              build_illegal_fp_rm())
    write_elf(os.path.join(here, "illegal_fp_misc.elf"),
              build_illegal_fp_misc())
    write_elf(os.path.join(here, "illegal_fp_chain.elf"),
              build_illegal_fp_chain())
    write_elf(os.path.join(here, "illegal_frm.elf"),
              build_illegal_frm())
    for name, builder in [
            ("stream_breach_gran", build_stream_breach_gran),
            ("stream_breach_invalid", build_stream_breach_invalid),
            ("stream_breach_unconf", build_stream_breach_unconf),
            ("stream_breach_pop", build_stream_breach_pop),
            ("stream_overflow_reset", build_stream_overflow_reset),
            ("stream_overflow_limit", build_stream_overflow_limit)]:
        write_elf(os.path.join(here, name + ".elf"), builder())
    names = []
    for name, builder in (MEM_TESTS + CORE_TESTS + FP_TESTS
                          + STREAM_TESTS + CHECK_TESTS):
        code, data = builder()
        write_elf(os.path.join(here, name + ".elf"), code, data)
        names.append(name + ".elf")
    print("wrote test.elf, illegal.elf, " + ", ".join(names))


if __name__ == "__main__":
    main()
