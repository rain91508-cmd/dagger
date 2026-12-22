# FP load + fadd + compare bit pattern; exit 0 on success, 9 on mismatch.
	.text
	.globl	_start
_start:
	setf	0.0
	ldop.d.fp.none
	li.64	@0.0, &h1, a
	addi	>h13, h1.0, 0
	ldop.d.fp.none
	li.64	@0.0, &h1, b
	addi	>h13, h1.0, 0
	fadd	@0.0, &h1, h13.1, h13.0
	ldop.d.fp.none
	li.64	@0.0, &h1, expect
	addi	>h13, h1.0, 0
	sub	h1.1, s13.0
	brs.z	ok
	li.48	@0.0, &h0, 9
	li.48	@0.0, &h0, 93
	ecall
ok:
	li.48	@0.0, &h0, 0
	li.48	@0.0, &h0, 93
	ecall
	.data
a:
	.quad	0x3FF8000000000000
b:
	.quad	0x4002000000000000
expect:
	.quad	0x400E000000000000
