# Assembler parity equivalent of sail/tests/make_test.py build_test().
	.text
	.globl	_start
_start:
	setf	0.0
	addi	&h1, zero, 5
	add	h1.0, s1.0
	cadd	30
	cadd	2
	call	sub
	brs.nz	after_bad
	li.48	@0.0, 0
after_bad:
	li.48	@0.0, &h0, 13
	li.48	@0.0, &h0, msg
	li.48	@0.0, &h0, 1
	li.48	@0.0, &h0, 64
	ecall
	li.48	@0.0, &h0, 0
	li.48	@0.0, &h0, 93
	ecall
sub:
	cadd	0
	jmp	lr, 0
msg:
	.ascii	"hello dagger\n"
