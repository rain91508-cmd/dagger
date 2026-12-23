#!/usr/bin/env python3
"""Assembler for the experimental 128-bit DAGGER encoding.

Encoding of record: docs/design/experimental-encoding.md.
This is the compiler-stage interface in miniature: field
layout, opcode/funct maps, source/destination operand forms.
Limit enforcement is the simulator's (DAGGER_EXP_LIMITS);
this assembler only checks field widths.
"""
import struct

BASE = 0x10000
DATA = 0x20000

# Opcodes
RR, RI, FP_ARITH, FP_MISC, FP_CHAIN, RR3, LI, BRCMP, BR, BRS = range(10)
CALL, JMP, LDOP, STOP, PAD, SETF, TAP, RDSPEC, CHAIN, PFCONF = range(10, 20)
LDESC, SYS = 20, 21

# RR funct (RR48 table + experimental ternary forms)
ADD, SUB, AND, OR, XOR, SLL, SRL, SRA, SLT, SLTU = range(10)
MUL, MULH, MULHU, MULHSU, DIV, DIVU, REM, REMU, SELC = range(10, 19)
SEL3, MADD = 19, 20
# RI funct
ADDI, ANDI, ORI, XORI, SLLI, SRLI, SRAI, SLTI, SLTIU, SELI = range(10)
# BRCMP funct
BEQ, BNE, BLT, BGE, BLTU, BGEU = range(6)
# SYS funct
ECALL, EBREAK, FENCE, SETTLS, RDCSR, WRCSR = range(6)
PUSH, POP, TRET, SETSP, SETLR = 22, 23, 24, 25, 26
# Special ids (source kind 2 / spec destination)
LR, SP, FIB, ZERO_ID, TLS, LANE_ID, PC_ID, CURSOR_ID = range(8)


def src_ring(lane, hand, dist):
    assert 0 <= lane < 16 and 0 <= hand < 64 and 0 <= dist < 256
    return (dist << 12) | (hand << 6) | (lane << 2) | 0


def src_result(dist):
    assert 0 <= dist < 256
    return (dist << 12) | 1


def src_spec(spec_id):
    assert 0 <= spec_id < 8
    return (spec_id << 12) | 2


def src_fiber(lane, fiber):
    assert 0 <= lane < 16 and 0 <= fiber < 256
    return (fiber << 12) | (lane << 2) | 3


ZERO = src_spec(ZERO_ID)


def _place(place):
    """place: None | ('abs', lane, fiber) | ('delta', d)"""
    if place is None:
        return 0, 0, 0
    if place[0] == 'abs':
        return 1, place[1], place[2]
    assert place[0] == 'delta'
    return 2, 0, place[1]


def _dst(dst):
    """dst: None | ('fiber',) | ('dual', hand[, lane]) |
    ('hand', hand[, lane]) | ('spec', id) | ('fiber+spec', id)"""
    if dst is None:
        return 0, 0, 0, 0
    mode = {'fiber': 1, 'dual': 2, 'hand': 3,
            'spec': 4, 'fiber+spec': 5}[dst[0]]
    hand = dst[1] if len(dst) > 1 else 0
    lane = dst[2] if len(dst) > 2 else 0
    valid = 1 if len(dst) > 2 else 0
    return mode, hand, lane, valid


def xenc(op, place=None, dst=None, funct=0, src1=0, src2=0,
         src3=0, imm32=None, imm64=None, extra=0):
    """Encode one 128-bit instruction. extra carries overlay
    fields (descriptor block, PFCONF/LDESC/SYS/PAD tails)
    already shifted to their absolute bit positions."""
    pmode, lane, fiber = _place(place)
    dmode, dhand, dlane, dvalid = _dst(dst)
    v = (op | (pmode << 8) | (lane << 10) | (fiber << 14)
         | (dmode << 21) | (dhand << 24) | (dlane << 30)
         | (dvalid << 34) | (funct << 35) | (src1 << 43)
         | (src2 << 63) | (src3 << 83) | extra)
    if imm32 is not None:
        v |= (imm32 & 0xFFFFFFFF) << 96
    if imm64 is not None:
        v |= (imm64 & ((1 << 64) - 1)) << 64
    assert v < (1 << 128)
    return struct.pack('<QQ', v & ((1 << 64) - 1), v >> 64)


class XProg:
    """Label-resolving emitter; every instruction is 16 bytes
    except LDESC (16 + 8n)."""

    def __init__(self):
        self.items = []   # (size, fn(addr, labels) -> bytes)
        self.labels = {}

    def emit(self, size, fn):
        self.items.append((size, fn))
        return self

    def fixed(self, data):
        return self.emit(len(data), lambda a, L, d=data: d)

    def label(self, name):
        self.labels[name] = len(self.items)
        return self

    def build(self):
        addrs, a = [], BASE
        for size, _ in self.items:
            addrs.append(a)
            a += size
        labels = {n: (addrs[i] if i < len(addrs) else a)
                  for n, i in self.labels.items()}
        code = b''.join(fn(addrs[i], labels)
                        for i, (_, fn) in enumerate(self.items))
        assert len(code) == a - BASE
        return code

    # --- instruction helpers ---
    def setf(self, lane, fiber):
        return self.fixed(xenc(SETF, place=('abs', lane, fiber)))

    def li(self, place, dst, imm):
        return self.fixed(xenc(LI, place=place, dst=dst, imm64=imm))

    def ri(self, funct, place, dst, src1, imm32):
        return self.fixed(xenc(RI, place=place, dst=dst,
                               funct=funct, src1=src1, imm32=imm32))

    def rr(self, funct, place, dst, src1, src2, src3=0):
        return self.fixed(xenc(RR, place=place, dst=dst,
                               funct=funct, src1=src1, src2=src2,
                               src3=src3))

    def brcmp(self, funct, place, src1, src2, label):
        return self.emit(16, lambda a, L: xenc(
            BRCMP, place=place, funct=funct, src1=src1,
            src2=src2, imm32=L[label] - a))

    def br(self, nz, place, src1, label):
        return self.emit(16, lambda a, L: xenc(
            BR, place=place, funct=1 if nz else 0, src1=src1,
            imm32=L[label] - a))

    def call(self, place, link, label):
        return self.emit(16, lambda a, L: xenc(
            CALL, place=place, funct=1 if link else 0,
            imm32=L[label] - a))

    def jmp(self, place, link, src1, offset=0):
        return self.fixed(xenc(JMP, place=place,
                               funct=1 if link else 0,
                               src1=src1, imm32=offset))

    def ldop(self, size, mode, kind, stream=0, dep=0, reuse=0,
             offset=0):
        extra = ((size << 83) | (mode << 85) | (kind << 87)
                 | (stream << 89) | (dep << 94) | (reuse << 102)
                 | ((offset & 0xFFFF) << 103))
        return self.fixed(xenc(LDOP, extra=extra))

    def stop(self, size, class_id, link=0, reuse=0, offset=0):
        extra = ((size << 83) | (class_id << 85) | (link << 91)
                 | (reuse << 99) | ((offset & 0xFFFF) << 100))
        return self.fixed(xenc(STOP, extra=extra))

    def pad(self, lane, hand, count):
        # PAD carries the target lane in the lane field with
        # pmode 0; xenc's place=None zeroes it, so build raw.
        v = (PAD | (lane << 10) | (hand << 24) | (count << 103))
        return self.fixed(struct.pack(
            '<QQ', v & ((1 << 64) - 1), v >> 64))

    def tap(self, place, dst, src1):
        return self.fixed(xenc(TAP, place=place, dst=dst,
                               src1=src1))

    def rdspec(self, place, dst, spec_id):
        return self.fixed(xenc(RDSPEC, place=place, dst=dst,
                               funct=spec_id))

    def pfconf(self, place, src1, stream, form, intent, stride,
               count):
        extra = (((stride & 0xFFFFFFFF) << 64) | (stream << 103)
                 | (form << 108) | (intent << 110)
                 | (count << 111))
        return self.fixed(xenc(PFCONF, place=place, src1=src1,
                               extra=extra))

    def ldesc(self, place, src1, templates):
        n = len(templates)
        hdr = xenc(LDESC, place=place, src1=src1,
                   extra=(n - 1) << 103)
        body = b''.join(struct.pack('<Q', t) for t in templates)
        return self.fixed(hdr + body)

    def sys(self, funct, place=None, dst=None, src1=0, csr=0,
            n=0):
        extra = (csr << 103) | (n << 103)
        return self.fixed(xenc(SYS, place=place, dst=dst,
                               funct=funct, src1=src1, extra=extra))

    # --- program helpers ---
    def exit_code(self, code):
        self.setf(0, 0)
        self.li(('abs', 0, 0), ('dual', 0), code)
        self.li(('abs', 0, 0), ('dual', 0), 93)
        return self.sys(ECALL)

    def expect_eq(self, src, const, fail):
        """Check src == const (src read in lane 0 fiber 0);
        const is materialised into hand 9, so src must not
        name lane-0 hand 9 at a shifting distance."""
        ok = 'ok_%d_%d' % (len(self.items), fail)
        self.li(('abs', 0, 0), ('dual', 9), const)
        self.brcmp(BEQ, ('abs', 0, 0), src, src_ring(0, 9, 0), ok)
        self.exit_code(fail)
        return self.label(ok)


def write_elf(path, payload, data=None):
    ehdr_size, phdr_size = 64, 56
    load_off, data_off = 0x1000, 0x2000
    phnum = 2 if data is not None else 1
    assert len(payload) < data_off - load_off, len(payload)
    ehdr = struct.pack(
        '<16sHHIQQQIHHHHHH',
        b'\x7fELF' + bytes([2, 1, 1, 0]) + bytes(8),
        2, 0xDA66, 1, BASE, ehdr_size, 0, 0,
        ehdr_size, phdr_size, phnum, 0, 0, 0)
    phdrs = struct.pack('<IIQQQQQQ', 1, 7, load_off, BASE, BASE,
                        len(payload), len(payload), 0x1000)
    if data is not None:
        phdrs += struct.pack('<IIQQQQQQ', 1, 6, data_off, DATA,
                             DATA, len(data), len(data), 0x1000)
    with open(path, 'wb') as f:
        f.write(ehdr + phdrs)
        f.write(bytes(load_off - ehdr_size - phdr_size * phnum))
        f.write(payload)
        if data is not None:
            f.write(bytes(data_off - load_off - len(payload)))
            f.write(data)
