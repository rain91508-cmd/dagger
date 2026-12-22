# DAGGER crt0 (ruling 38): minimal runtime entry for the Phase 3
# GlobalISel skeleton. Establishes lane 0 fiber 0, stack, zeroed .bss,
# a dummy TLS block, descriptor-stack bounds, fcsr = 0, walks
# .init_array, calls main(argc=0, argv, envp=0) with descending mailbox
# publication, and exits via ECALL 93 with the return value as the code.
#
# Hand conventions here follow the skeleton templates: h1/h2 scratch,
# h3 frame scratch (unused), h0 mailbox only at the call/exit boundary.
	.text
	.globl	_start
	.type	_start,@function
_start:
	setf	0.0
	# Prime mailbox depth: varargs callees capture all eight mailbox
	# slots into the save area unconditionally (ABI v1), and reading
	# a hand slot beyond its written depth is a contract breach.
	# Eight null writes at entry make every later slot capture
	# defined (stale/null for unpublished slots); the counter is
	# monotonic, so this once is enough (2026-12-22).
	pad	h0, 8
	# SP := __stack_top (16-byte aligned by the linker script).
	li.64	@0.0, &h1, __stack_top
	setsp	h1.0
	# Zero .bss [__bss_start, __bss_end): unknown-mode stores, class 0.
	li.64	@0.0, &h1, __bss_start
	li.64	@0.0, &h2, __bss_end
	sub	@0.0, &h2, h2.0, h1.0
	brz	h2.0, .Lbss_done
.Lbss_loop:
	stop.d
	addi	>h14, h1.0, 0
	addi	>h15, zero, 0
	addi	&h1, h1.0, 8
	addi	&h2, h2.0, -8
	brnz	h2.0, .Lbss_loop
.Lbss_done:
	# TLS: dummy block (static TLS globals are rejected by the
	# skeleton selector; the pointer is still established).
	li.64	@0.0, &h1, __tls_block
	settls	h1.0
	# Descriptor stack: pflimit := bottom, then pfsp := top - 112.
	li.64	@0.0, &h1, __pfstack_bottom
	wrcsr	@0.0, pflimit, h1.0
	li.64	@0.0, &h1, __pfstack_top
	addi	@0.0, &h1, h1.0, -112
	wrcsr	@0.0, pfsp, h1.0
	# fcsr := 0 (frm = RNE, flags clear).
	wrcsr	@0.0, fcsr, zero
	# Walk .init_array: call each function pointer. The pointer table
	# cursor lives in memory (h1/h2 do not survive calls), at
	# __crt0_cursor in .bss.
	li.64	@0.0, &h1, __init_array_start
	li.64	@0.0, &h2, __crt0_cursor
	stop.d
	addi	>h14, h2.0, 0
	addi	>h15, h1.0, 0
.Linit_loop:
	li.64	@0.0, &h2, __crt0_cursor
	ldop.d.se.unknown
	addi	>h13, h2.0, 0
	addi	&h1, h13.0, 0
	li.64	@0.0, &h2, __init_array_end
	sub	@0.0, &h2, h2.0, h1.0
	brz	h2.0, .Linit_done
	ldop.d.se.unknown
	addi	>h13, h1.0, 0
	addi	&h2, h13.0, 0
	addi	&h1, h1.0, 8
	li.64	@0.0, &h1, __crt0_cursor
	stop.d
	addi	>h14, h1.0, 0
	addi	>h15, h1.1, 0
	callr	h2.0, 0
	setf	0.0
	jmp.x	@0.0, zero, .Linit_loop
.Linit_done:
	# main(argc=0, argv, envp=0): publish descending, slot 0 last.
	li.48	@0.0, &h0, 0
	li.64	@0.0, &h0, __argv
	li.48	@0.0, &h0, 0
	call	main
	# Exit code is the return value at h0.0; capture before setf.
	addi	&h1, h0.0, 0
	setf	0.0
	addi	&h0, h1.0, 0
	li.48	@0.0, &h0, 93
	ecall
.Lhang:
	jmp.x	@0.0, zero, .Lhang
	.size	_start, .Lhang-_start

	.data
	.globl	__argv
__argv:
	.quad	0
	.quad	0

	.bss
	.globl	__crt0_cursor
	.align	8
__crt0_cursor:
	.quad	0
	.globl	__tls_block
	.align	16
__tls_block:
	.space	16
