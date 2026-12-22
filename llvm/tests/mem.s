# Store -> guaranteed-forwarding load round trip; exit 0 on success, 7 on
# mismatch. Exercises descriptors, phase writes, contract mode.
	.text
	.globl	_start
_start:
	setf	0.0
	li.64	@0.0, &h1, data
	li.48	@0.0, &h1, 0x1234
	stop.d	[class=1]
	addi	>h14, h1.1, 0
	addi	>h15, h1.0, 0
	ldop.d.ze.guaranteed
	addi	>h13, h1.1, 0
	li.48	@0.0, &h1, 0x1234
	sub	h13.0, s1.0
	brs.z	ok
	li.48	@0.0, &h0, 7
	li.48	@0.0, &h0, 93
	ecall
ok:
	li.48	@0.0, &h0, 0
	li.48	@0.0, &h0, 93
	ecall
	.data
	.globl	data
data:
	.quad	0
