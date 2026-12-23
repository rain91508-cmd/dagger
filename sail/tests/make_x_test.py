#!/usr/bin/env python3
"""Directed tests for the experimental 128-bit encoding.

Run under DAGGER_EXP=1 (see Makefile test-exp). Each program
checks exact values in-program and exits 0 on success, a
distinct nonzero code on the first failed check.
"""
import os
import struct

from xasm import (XProg, write_elf, src_ring, src_result,
                  src_spec, src_fiber, ZERO, DATA,
                  ADD, SUB, SEL3, MADD, ADDI, BEQ,
                  ECALL, WRCSR, PUSH, POP, LR, SP)


def build_x_core():
    p = XProg()
    # Remote any-hand read + hand > 15 + fiber > 31 + lane 7:
    # producers in lanes 1/2/7 on hands 20/1/31, consumer lane 0.
    p.li(('abs', 1, 40), ('dual', 20), 111)
    p.li(('abs', 2, 41), ('dual', 1), 222)
    p.li(('abs', 7, 63), ('dual', 31), 99)
    p.rr(ADD, ('abs', 0, 0), ('dual', 2),
         src_ring(1, 20, 0), src_ring(2, 1, 0))
    p.expect_eq(src_ring(0, 2, 0), 333, 11)
    p.expect_eq(src_ring(7, 31, 0), 99, 12)
    # Fiber-register source, fiber 63, read from fiber 0.
    p.li(('abs', 0, 63), ('dual', 6), 55)
    p.expect_eq(src_fiber(0, 63), 55, 13)
    # Reach: 40 writes to hand 4, read distances 39 and 32,
    # then PAD 70 and read distance 100 (value 9) and 109 (0).
    for i in range(40):
        p.li(('abs', 0, 0), ('dual', 4), i)
    p.rr(ADD, ('abs', 0, 0), ('dual', 5),
         src_ring(0, 4, 39), src_ring(0, 4, 32))
    p.expect_eq(src_ring(0, 5, 0), 7, 14)
    p.pad(0, 4, 70)
    p.expect_eq(src_ring(0, 4, 100), 9, 15)
    p.expect_eq(src_ring(0, 4, 109), 0, 16)
    # Three sources: SEL3 and MADD.
    p.li(('abs', 0, 0), ('dual', 10), 1)
    p.li(('abs', 0, 0), ('dual', 11), 30)
    p.li(('abs', 0, 0), ('dual', 12), 12)
    p.rr(SEL3, ('abs', 0, 0), ('dual', 8),
         src_ring(0, 10, 0), src_ring(0, 11, 0),
         src_ring(0, 12, 0))
    p.expect_eq(src_ring(0, 8, 0), 30, 17)
    p.rr(MADD, ('abs', 0, 0), ('dual', 8),
         src_ring(0, 11, 0), src_ring(0, 12, 0),
         src_ring(0, 10, 0))
    p.expect_eq(src_ring(0, 8, 0), 361, 18)
    # Destination freedom: spec SP write, fiber+spec LR write.
    p.li(('abs', 0, 0), ('spec', SP), 0x30000)
    p.expect_eq(src_spec(SP), 0x30000, 19)
    p.li(('abs', 0, 0), ('fiber+spec', LR), 77)
    p.expect_eq(src_spec(LR), 77, 20)
    p.expect_eq(src_fiber(0, 0), 77, 21)
    # imm64 full pattern and imm32 sign extension.
    p.li(('abs', 0, 0), ('dual', 8), 0xDEADBEEF12345678)
    p.expect_eq(src_ring(0, 8, 0), 0xDEADBEEF12345678, 22)
    p.ri(ADDI, ('abs', 0, 0), ('dual', 8), ZERO, -5)
    p.expect_eq(src_ring(0, 8, 0), (1 << 64) - 5, 23)
    # Delta placement wraps at lim_fibers (64): fiber 60 + 5.
    p.setf(0, 60)
    p.ri(ADDI, ('delta', 5), ('dual', 8), ZERO, 41)
    p.expect_eq(src_fiber(0, 1), 41, 24)
    # Call/return over 16-byte instructions.
    p.call(('abs', 0, 0), True, 'sub')
    p.brcmp(BEQ, ('abs', 0, 0), src_ring(0, 8, 0),
            src_ring(0, 8, 0), 'done')
    p.label('sub')
    p.li(('abs', 0, 0), ('dual', 8), 1234)
    p.jmp(('abs', 0, 0), False, src_spec(LR))
    p.label('done')
    p.expect_eq(src_ring(0, 8, 0), 1234, 25)
    p.exit_code(0)
    return p.build()


def build_x_mem():
    p = XProg()
    # Plain load, result distance 0.
    p.ldop(3, 0, 1)
    p.li(('abs', 0, 0), ('dual', 13), DATA)
    p.expect_eq(src_result(0), 0x1122334455667788, 31)
    # Store alias class 40, chained load naming class 40.
    p.stop(3, 40)
    p.li(('abs', 0, 0), ('dual', 14), DATA + 16)
    p.li(('abs', 0, 0), ('dual', 15), 0xAABBCCDDEEFF0011)
    p.ldop(3, 3, 1, dep=40)
    p.li(('abs', 0, 0), ('dual', 13), DATA + 16)
    p.expect_eq(src_result(0), 0xAABBCCDDEEFF0011, 32)
    # Result window beyond 96: load, then 100 PAD-13 nulls;
    # the load is at result distance 100.
    p.ldop(3, 0, 1)
    p.li(('abs', 0, 0), ('dual', 13), DATA + 8)
    p.pad(0, 13, 100)
    p.expect_eq(src_result(100), 0x99AABBCCDDEEFF00, 33)
    p.expect_eq(src_result(0), 0, 34)
    # Stream window beyond 7: configure pfsp/pflimit, PFCONF
    # stream 31, trigger it from a load descriptor.
    p.li(('abs', 0, 0), ('dual', 8), DATA + 0x800)
    p.sys(WRCSR, place=('abs', 0, 0), src1=src_ring(0, 8, 0),
          csr=1984)   # pfsp
    p.li(('abs', 0, 0), ('dual', 8), DATA + 0x400)
    p.sys(WRCSR, place=('abs', 0, 0), src1=src_ring(0, 8, 0),
          csr=1985)   # pflimit
    p.li(('abs', 0, 0), ('dual', 8), DATA)
    p.pfconf(('abs', 0, 0), src_ring(0, 8, 0), stream=31,
             form=0, intent=0, stride=8, count=15)
    p.ldop(3, 0, 1, stream=31)
    p.li(('abs', 0, 0), ('dual', 13), DATA)
    p.expect_eq(src_result(0), 0x1122334455667788, 35)
    p.sys(PUSH, n=8)
    p.sys(POP, n=8)
    p.exit_code(0)
    return p.build()


def build_x_remote_write():
    # Illegal at the endpoint (remotewrite=0), legal with
    # DAGGER_EXP_LIMITS=remotewrite=1.
    p = XProg()
    p.li(('abs', 0, 0), ('dual', 1, 1), 42)
    p.exit_code(0)
    return p.build()


def build_x_limit_reach():
    # Legal at endpoint reach=128, illegal with reach=32.
    p = XProg()
    for i in range(41):
        p.li(('abs', 0, 0), ('dual', 1), i)
    p.rr(ADD, ('abs', 0, 0), ('dual', 2),
         src_ring(0, 1, 40), ZERO)
    p.expect_eq(src_ring(0, 2, 0), 0, 41)
    p.exit_code(0)
    return p.build()


def build_x_illegal():
    # Reserved opcode.
    p = XProg()
    p.fixed(struct.pack('<QQ', 0x7F, 0))
    p.exit_code(0)
    return p.build()


def main():
    here = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                        'x')
    os.makedirs(here, exist_ok=True)
    data = bytearray(0x1000)
    struct.pack_into('<Q', data, 0, 0x1122334455667788)
    struct.pack_into('<Q', data, 8, 0x99AABBCCDDEEFF00)
    write_elf(os.path.join(here, 'x_core.elf'), build_x_core())
    write_elf(os.path.join(here, 'x_mem.elf'), build_x_mem(),
              bytes(data))
    write_elf(os.path.join(here, 'x_remote_write.elf'),
              build_x_remote_write())
    write_elf(os.path.join(here, 'x_limit_reach.elf'),
              build_x_limit_reach())
    write_elf(os.path.join(here, 'x_illegal.elf'),
              build_x_illegal())


if __name__ == '__main__':
    main()
