# DAGGER syscall wrappers (ECALL ABI, isa-encoding.md section 7.12).
# At entry the C ABI mailbox holds the arguments at h0.0, h0.1, ...;
# capture them into scratch hands before writing hand 0, then publish
# the ECALL sequence descending so the syscall number lands at h0.0
# (published last) and arguments at fixed distances 1..3. The ECALL
# return value is published back to hand 0, which is exactly the C
# ABI return slot, so wrappers return without moving it.
	.text

	.globl	dagger_syscall3
	.type	dagger_syscall3,@function
dagger_syscall3:
	addi	&h1, h0.0, 0	# num
	addi	&h2, h0.1, 0	# a
	addi	&h4, h0.2, 0	# b
	addi	&h5, h0.3, 0	# c
	addi	&h0, h5.0, 0
	addi	&h0, h4.0, 0
	addi	&h0, h2.0, 0
	addi	&h0, h1.0, 0
	ecall
	ret
	.size	dagger_syscall3, .-dagger_syscall3

	.globl	dagger_write
	.type	dagger_write,@function
dagger_write:
	addi	&h1, h0.0, 0	# fd
	addi	&h2, h0.1, 0	# buf
	addi	&h4, h0.2, 0	# count
	addi	&h0, h4.0, 0
	addi	&h0, h2.0, 0
	addi	&h0, h1.0, 0
	li.48	@0.0, &h0, 64
	ecall
	ret
	.size	dagger_write, .-dagger_write
	.globl	write
	.set	write, dagger_write

	.globl	dagger_exit
	.type	dagger_exit,@function
dagger_exit:
	addi	&h1, h0.0, 0	# code
	addi	&h0, h1.0, 0
	li.48	@0.0, &h0, 93
	ecall
.Lexit_hang:
	jmp.x	@0.0, zero, .Lexit_hang
	.size	dagger_exit, .-dagger_exit
	.globl	exit
	.set	exit, dagger_exit
	.globl	_exit
	.set	_exit, dagger_exit
