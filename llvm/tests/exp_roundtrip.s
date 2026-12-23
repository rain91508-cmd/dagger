# Experimental 128-bit format directed round-trip source (design
# docs/design/experimental-encoding.md). Assembled with -dagger-exp
# (endpoint limits), disassembled, re-assembled from the printed
# text; .text must be byte-identical (llvm/tests/run_exp_tests.sh).
# Covers endpoint-only field values: lane 7, fiber 63, hand 31,
# distance 100/127, result distance 100, alias class 40/63,
# stream 31, link 200, imm64, spec and fiber+spec destinations,
# fiber-register source, SEL3/MADD, delta placement, wide
# descriptor/stream fields. Not executed; branch targets are
# _start so relocations resolve at link.
	.text
	.globl _start
_start:
	x.setf 7.63
	x.li @7.63, &h31, -1234567890123456789
	x.add @7.63, >h31, r7.31.100, r0.0.127
	x.addi @+3, &h16, f7.63, 2000000000
	x.sel3 @0.0, &h1, r0.1.0, res100, tls
	x.madd @0.0, >h2, r0.1.0, r0.2.0, r0.3.0
	x.addi @0.0, >sp, sp, -16
	x.addi @0.0, &lr, r0.1.0, 0
	x.ldop.d.se.chained [class=40, stream=31]
	x.addi @0.0, >h13, r0.1.0, 0
	x.stop.d [class=63, link=200]
	x.addi @0.0, >h14, r0.1.0, 0
	x.addi @0.0, >h15, r0.2.0, 0
	x.pad 7, h31, 255
	x.tap @0.0, &h3, r7.31.5
	x.rdlane @0.0, &h4
	x.cadd @0.0, &h5, -100000
	x.pfconf @0.0, 31, r0.1.0, form=1, stride=-123456, countfield=60000, intent=1
	x.push 31
	x.pop 31
	x.rdcsr @0.0, &h6, cycle
	x.wrcsr @0.0, fcsr, zero
	x.beq @0.0, r0.1.0, r0.2.0, _start
	x.brnz r0.1.0, _start
	x.calln _start
	x.callr @0.0, zero, _start
	x.jmp lr, 0
	x.ecall
