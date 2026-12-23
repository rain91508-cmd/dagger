# DAGGER Sail model -- build the C emulator and run the tests.
# Toolchain: source env.sh first (whss5 Sail install), or provide
# sail/gcc/python3 on PATH.

SAIL    ?= sail
CC      ?= gcc
PYTHON  ?= python3
CFLAGS  ?= -O2 -w

# Berkeley SoftFloat 3 (FP arithmetic, fp.sail/softfloat.c).
# Not vendored: clone ucb-bar/berkeley-softfloat-3 outside the
# repo and build its C library with the RISCV specialization
# (canonical NaN, tininess after rounding, RISC-V conversion
# saturation), e.g.
#   git clone https://github.com/ucb-bar/berkeley-softfloat-3 \
#       /Local/chenpeng/dagger-upstream/berkeley-softfloat-3
#   make -C /Local/chenpeng/dagger-upstream/berkeley-softfloat-3/build/Linux-x86_64-GCC \
#       SPECIALIZE_TYPE=RISCV
# then point SOFTFLOAT_DIR at the clone (default below) or set
# SOFTFLOAT_LIB/SOFTFLOAT_INC directly. The build directory name
# is platform-specific (Linux-x86_64-GCC on whss5); override
# SOFTFLOAT_BUILD for other hosts.
SOFTFLOAT_DIR   ?= /Local/chenpeng/dagger-upstream/berkeley-softfloat-3
SOFTFLOAT_BUILD ?= $(SOFTFLOAT_DIR)/build/Linux-x86_64-GCC
SOFTFLOAT_LIB   ?= $(SOFTFLOAT_BUILD)/softfloat.a
SOFTFLOAT_INC   ?= -I$(SOFTFLOAT_DIR)/source/include \
                   -I$(SOFTFLOAT_DIR)/source/RISCV \
                   -I$(SOFTFLOAT_BUILD)

MODEL := types.sail state.sail platform.sail memory.sail decode.sail fp.sail execute.sail experimental.sail main.sail
SAIL_LIB := $(shell $(SAIL) --dir)/lib
# elf.c is vendored locally (EM_DAGGER acceptance, ruling 32).
RUNTIME := $(SAIL_LIB)/sail.c $(SAIL_LIB)/sail_config.c $(SAIL_LIB)/rts.c \
           $(SAIL_LIB)/sail_failure.c elf.c $(SAIL_LIB)/cJSON.c

MEM_PASS := mem_basic mem_guaranteed mem_chained mem_unknown_none \
            mem_reuse mem_cond mem_prefetch mem_loop ambig_core \
            fence_trap
CORE_PASS := rr48_ri48 m_ext brcmp_callx
FP_PASS := fp_arith fp_flags fp_cvt fp_chain
STREAM_PASS := stream_basic stream_stack stream_trap
# Checked-simulator contract tests (D11): check_pass must pass in
# both modes; each check_bad_* must silently execute unchecked
# and fail with the distinct checked-contract exit 5 under
# DAGGER_CHECK_CONTRACT=1.
CHECK_TESTS := check_pass check_bad_guaranteed \
               check_bad_guaranteed_claim check_bad_chained \
               check_bad_chained_claim check_bad_deferred \
               check_bad_overwritten
TEST_ELFS := tests/test.elf tests/illegal.elf \
             $(addprefix tests/,$(addsuffix .elf,$(MEM_PASS) $(CORE_PASS) $(FP_PASS) $(STREAM_PASS))) \
             tests/mem_fault_load.elf tests/mem_fault_store.elf \
             tests/mem_fault_handler.elf tests/mem_breach.elf \
             tests/mem_breach_ecall.elf tests/mem_breach_result.elf \
             tests/illegal_fiber_payload.elf tests/illegal_lane.elf \
             tests/fetch_odd.elf tests/ldesc_illegal.elf \
             tests/illegal_fp_rm.elf tests/illegal_fp_misc.elf \
             tests/illegal_fp_chain.elf tests/illegal_frm.elf \
             tests/stream_breach_gran.elf tests/stream_breach_invalid.elf \
             tests/stream_breach_unconf.elf tests/stream_breach_pop.elf \
             tests/stream_overflow_reset.elf tests/stream_overflow_limit.elf \
             $(addprefix tests/,$(addsuffix .elf,$(CHECK_TESTS)))

all: dagger-sim

# sail --c-build does not pass -lgmp on this toolchain; link manually.
dagger.c dagger.h: $(MODEL) fp_foreign.h trace.h
	$(SAIL) -c --c-include fp_foreign.h --c-include trace.h -o dagger $(MODEL)

dagger-sim: dagger.c dagger.h platform.c softfloat.c trace.c trace.h fp_foreign.h $(SOFTFLOAT_LIB)
	$(CC) $(CFLAGS) -I$(SAIL_LIB) $(SOFTFLOAT_INC) -o $@ dagger.c platform.c softfloat.c trace.c $(RUNTIME) $(SOFTFLOAT_LIB) -lgmp -lz

# Binary trace dump / validator (timing-model stage 1).
trace-dump: ../timing/trace_dump.c trace.h
	$(CC) $(CFLAGS) -o $@ ../timing/trace_dump.c

test-trace: dagger-sim trace-dump $(TEST_ELFS)
	./tests/run_trace_tests.sh

# Experimental 128-bit encoding (docs/design/
# experimental-encoding.md): directed tests under DAGGER_EXP=1,
# limit re-imposition, remote-write knob, trace validation.
X_TEST_ELFS := tests/x/x_core.elf tests/x/x_mem.elf \
               tests/x/x_remote_write.elf \
               tests/x/x_limit_reach.elf tests/x/x_illegal.elf
$(X_TEST_ELFS) &: tests/make_x_test.py tests/xasm.py
	$(PYTHON) tests/make_x_test.py

test-exp: dagger-sim trace-dump $(X_TEST_ELFS)
	@for t in x_core x_mem x_limit_reach; do \
		DAGGER_EXP=1 ./dagger-sim -e tests/x/$$t.elf; rc=$$?; \
		if [ $$rc -ne 0 ]; then echo "FAIL: $$t exit $$rc"; exit 1; fi; \
		echo "PASS: $$t (experimental endpoint)"; \
	done
	@DAGGER_EXP=1 ./dagger-sim -e tests/x/x_remote_write.elf >/dev/null 2>&1; rc=$$?; \
	if [ $$rc -ne 128 ]; then echo "FAIL: x_remote_write endpoint exit $$rc, want 128"; exit 1; fi; \
	echo "PASS: x_remote_write illegal at endpoint (remotewrite=0)"
	@DAGGER_EXP=1 DAGGER_EXP_LIMITS=remotewrite=1 ./dagger-sim -e tests/x/x_remote_write.elf; rc=$$?; \
	if [ $$rc -ne 0 ]; then echo "FAIL: x_remote_write remotewrite=1 exit $$rc"; exit 1; fi; \
	echo "PASS: x_remote_write with remotewrite=1"
	@DAGGER_EXP=1 DAGGER_EXP_LIMITS=reach=32 ./dagger-sim -e tests/x/x_limit_reach.elf >/dev/null 2>&1; rc=$$?; \
	if [ $$rc -ne 128 ]; then echo "FAIL: x_limit_reach reach=32 exit $$rc, want 128"; exit 1; fi; \
	echo "PASS: x_limit_reach illegal with reach=32 re-imposed"
	@DAGGER_EXP=1 ./dagger-sim -e tests/x/x_illegal.elf >/dev/null 2>&1; rc=$$?; \
	if [ $$rc -ne 128 ]; then echo "FAIL: x_illegal exit $$rc, want 128"; exit 1; fi; \
	echo "PASS: x_illegal reserved opcode traps"
	@tmp=$$(mktemp); \
	DAGGER_EXP=1 DAGGER_TRACE_FILE=$$tmp ./dagger-sim -e tests/x/x_core.elf && \
	./trace-dump --check $$tmp && \
	DAGGER_EXP=1 DAGGER_TRACE_FILE=$$tmp ./dagger-sim -e tests/x/x_mem.elf && \
	./trace-dump --check $$tmp; rc=$$?; rm -f $$tmp; \
	if [ $$rc -ne 0 ]; then echo "FAIL: experimental trace validation"; exit 1; fi; \
	echo "PASS: experimental traces validate (format v1)"

$(SOFTFLOAT_LIB):
	@echo "FAIL: SoftFloat library not found at $(SOFTFLOAT_LIB)"; \
	echo "Clone and build berkeley-softfloat-3 (SPECIALIZE_TYPE=RISCV)"; \
	echo "and set SOFTFLOAT_DIR; see the Makefile header / README."; \
	exit 1

# One recipe writes every test ELF.
$(TEST_ELFS) &: tests/make_test.py
	$(PYTHON) tests/make_test.py

test: dagger-sim $(TEST_ELFS)
	@out="$$(./dagger-sim -e tests/test.elf)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 0 ]; then echo "FAIL: test.elf exit $$rc"; exit 1; fi; \
	if [ "$$out" != "hello dagger" ]; then echo "FAIL: unexpected output"; exit 1; fi; \
	echo "PASS: test.elf (LI/ALU/branch/CALL/return/ECALL write+exit)"
	@out="$$(./dagger-sim -e tests/illegal.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -eq 0 ]; then echo "FAIL: illegal.elf exited 0"; exit 1; fi; \
	echo "$$out" | grep -q "tcause = 0" || { echo "FAIL: no tcause=0 report"; exit 1; }; \
	echo "PASS: illegal.elf (illegal-instruction trap, tcause=0, exit $$rc)"
	@for t in $(MEM_PASS) $(CORE_PASS) $(FP_PASS) $(STREAM_PASS); do \
		out="$$(./dagger-sim -e tests/$$t.elf 2>&1)"; rc=$$?; \
		if [ -n "$$out" ]; then echo "$$out"; fi; \
		if [ $$rc -ne 0 ]; then echo "FAIL: $$t.elf exit $$rc"; exit 1; fi; \
		if [ "$$t" = mem_basic ] && [ "$$out" != "mem-ok" ]; then \
			echo "FAIL: mem_basic.elf unexpected output"; exit 1; fi; \
		echo "PASS: $$t.elf"; \
	done
	@out="$$(./dagger-sim -e tests/mem_fault_load.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 129 ]; then echo "FAIL: mem_fault_load.elf exit $$rc, want 129"; exit 1; fi; \
	echo "$$out" | grep -q "tcause = 1" || { echo "FAIL: no tcause=1 report"; exit 1; }; \
	echo "$$out" | grep -q "tepc   = 0x0000000000010002" || { echo "FAIL: tepc is not the descriptor"; exit 1; }; \
	echo "PASS: mem_fault_load.elf (load fault at descriptor retire, exit $$rc)"
	@out="$$(./dagger-sim -e tests/mem_fault_store.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 130 ]; then echo "FAIL: mem_fault_store.elf exit $$rc, want 130"; exit 1; fi; \
	echo "$$out" | grep -q "tcause = 2" || { echo "FAIL: no tcause=2 report"; exit 1; }; \
	echo "$$out" | grep -q "tepc   = 0x0000000000010002" || { echo "FAIL: tepc is not the descriptor"; exit 1; }; \
	echo "PASS: mem_fault_store.elf (store fault at descriptor retire, exit $$rc)"
	@out="$$(./dagger-sim -e tests/mem_fault_handler.elf 2>&1)"; rc=$$?; \
	if [ -n "$$out" ]; then echo "$$out"; fi; \
	if [ $$rc -ne 42 ]; then echo "FAIL: mem_fault_handler.elf exit $$rc, want 42"; exit 1; fi; \
	echo "PASS: mem_fault_handler.elf (handler saw tcause=1, exit $$rc)"
	@for t in illegal_fiber_payload illegal_lane ldesc_illegal illegal_fp_rm illegal_fp_misc illegal_fp_chain illegal_frm; do \
		out="$$(./dagger-sim -e tests/$$t.elf 2>&1)"; rc=$$?; \
		echo "$$out"; \
		if [ $$rc -ne 128 ]; then echo "FAIL: $$t.elf exit $$rc, want 128"; exit 1; fi; \
		echo "$$out" | grep -q "tcause = 0" || { echo "FAIL: $$t.elf no tcause=0 report"; exit 1; }; \
		echo "PASS: $$t.elf (illegal-instruction trap, exit $$rc)"; \
	done
	@out="$$(./dagger-sim -e tests/fetch_odd.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 134 ]; then echo "FAIL: fetch_odd.elf exit $$rc, want 134"; exit 1; fi; \
	echo "$$out" | grep -q "tcause = 6" || { echo "FAIL: no tcause=6 report"; exit 1; }; \
	echo "PASS: fetch_odd.elf (fetch fault, tcause=6, exit $$rc)"
	@for t in mem_breach mem_breach_ecall mem_breach_result stream_breach_gran stream_breach_invalid stream_breach_unconf stream_breach_pop; do \
		out="$$(./dagger-sim -e tests/$$t.elf 2>&1)"; rc=$$?; \
		echo "$$out"; \
		if [ $$rc -ne 4 ]; then echo "FAIL: $$t.elf exit $$rc, want 4"; exit 1; fi; \
		echo "$$out" | grep -q "contract breach" || { echo "FAIL: $$t.elf no breach report"; exit 1; }; \
		echo "PASS: $$t.elf (contract breach, exit $$rc)"; \
	done
	@out="$$(./dagger-sim -e tests/stream_overflow_reset.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 133 ]; then echo "FAIL: stream_overflow_reset.elf exit $$rc, want 133"; exit 1; fi; \
	echo "$$out" | grep -q "tcause = 5" || { echo "FAIL: stream_overflow_reset.elf no tcause=5 report"; exit 1; }; \
	echo "$$out" | grep -q "tfaddr = 0xFFFFFFFFFFFFFFF0" || { echo "FAIL: stream_overflow_reset.elf tfaddr is not the wrapped attempted pfsp"; exit 1; }; \
	echo "PASS: stream_overflow_reset.elf (descriptor-stack overflow at reset, exit $$rc)"
	@out="$$(./dagger-sim -e tests/stream_overflow_limit.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 133 ]; then echo "FAIL: stream_overflow_limit.elf exit $$rc, want 133"; exit 1; fi; \
	echo "$$out" | grep -q "tcause = 5" || { echo "FAIL: stream_overflow_limit.elf no tcause=5 report"; exit 1; }; \
	echo "$$out" | grep -q "tfaddr = 0x00000000000206F0" || { echo "FAIL: stream_overflow_limit.elf tfaddr is not the attempted pfsp"; exit 1; }; \
	echo "PASS: stream_overflow_limit.elf (descriptor-stack overflow below pflimit, exit $$rc)"

	@out="$$(./dagger-sim -e tests/check_pass.elf 2>&1)"; rc=$$?; \
	if [ -n "$$out" ]; then echo "$$out"; fi; \
	if [ $$rc -ne 0 ]; then echo "FAIL: check_pass.elf unchecked exit $$rc"; exit 1; fi; \
	echo "PASS: check_pass.elf (unchecked)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_pass.elf 2>&1)"; rc=$$?; \
	if [ -n "$$out" ]; then echo "$$out"; fi; \
	if [ $$rc -ne 0 ]; then echo "FAIL: check_pass.elf checked exit $$rc"; exit 1; fi; \
	echo "PASS: check_pass.elf (checked full-CAM, incl. deferred checks)"
	@for t in mem_guaranteed mem_reuse mem_prefetch ambig_core; do \
		out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/$$t.elf 2>&1)"; rc=$$?; \
		if [ -n "$$out" ]; then echo "$$out"; fi; \
		if [ $$rc -ne 0 ]; then echo "FAIL: $$t.elf checked exit $$rc"; exit 1; fi; \
		echo "PASS: $$t.elf (checked full-CAM)"; \
	done
	@out="$$(./dagger-sim -e tests/check_bad_guaranteed.elf 2>&1)"; rc=$$?; \
	if [ $$rc -ne 77 ]; then echo "FAIL: check_bad_guaranteed.elf unchecked exit $$rc, want 77 (silent wrong value)"; exit 1; fi; \
	echo "PASS: check_bad_guaranteed.elf (unchecked silently wrong, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_bad_guaranteed.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: check_bad_guaranteed.elf checked exit $$rc, want 5"; exit 1; fi; \
	echo "$$out" | grep -q "checked contract failure" || { echo "FAIL: check_bad_guaranteed.elf no checked-failure report"; exit 1; }; \
	echo "$$out" | grep -q "mode = guaranteed" || { echo "FAIL: check_bad_guaranteed.elf report does not name guaranteed mode"; exit 1; }; \
	echo "PASS: check_bad_guaranteed.elf (checked catches wrong dep, exit $$rc)"
	@out="$$(./dagger-sim -e tests/check_bad_guaranteed_claim.elf 2>&1)"; rc=$$?; \
	if [ $$rc -ne 0 ]; then echo "FAIL: check_bad_guaranteed_claim.elf unchecked exit $$rc, want 0 (bytes coincide)"; exit 1; fi; \
	echo "PASS: check_bad_guaranteed_claim.elf (unchecked value-correct, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_bad_guaranteed_claim.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: check_bad_guaranteed_claim.elf checked exit $$rc, want 5"; exit 1; fi; \
	echo "$$out" | grep -q "mode = guaranteed" || { echo "FAIL: check_bad_guaranteed_claim.elf report does not name guaranteed mode"; exit 1; }; \
	echo "PASS: check_bad_guaranteed_claim.elf (checked catches false sole-producer claim, exit $$rc)"
	@out="$$(./dagger-sim -e tests/check_bad_chained.elf 2>&1)"; rc=$$?; \
	if [ $$rc -ne 78 ]; then echo "FAIL: check_bad_chained.elf unchecked exit $$rc, want 78 (silent wrong value)"; exit 1; fi; \
	echo "PASS: check_bad_chained.elf (unchecked silently wrong, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_bad_chained.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: check_bad_chained.elf checked exit $$rc, want 5"; exit 1; fi; \
	echo "$$out" | grep -q "mode = chained" || { echo "FAIL: check_bad_chained.elf report does not name chained mode"; exit 1; }; \
	echo "PASS: check_bad_chained.elf (checked catches wrong class, exit $$rc)"
	@out="$$(./dagger-sim -e tests/check_bad_chained_claim.elf 2>&1)"; rc=$$?; \
	if [ $$rc -ne 0 ]; then echo "FAIL: check_bad_chained_claim.elf unchecked exit $$rc, want 0 (bytes coincide)"; exit 1; fi; \
	echo "PASS: check_bad_chained_claim.elf (unchecked value-correct, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_bad_chained_claim.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: check_bad_chained_claim.elf checked exit $$rc, want 5"; exit 1; fi; \
	echo "$$out" | grep -q "mode = chained" || { echo "FAIL: check_bad_chained_claim.elf report does not name chained mode"; exit 1; }; \
	echo "PASS: check_bad_chained_claim.elf (checked catches incomplete walk, exit $$rc)"
	@out="$$(./dagger-sim -e tests/check_bad_deferred.elf 2>&1)"; rc=$$?; \
	if [ $$rc -ne 0 ]; then echo "FAIL: check_bad_deferred.elf unchecked exit $$rc, want 0 (stale value accepted)"; exit 1; fi; \
	echo "PASS: check_bad_deferred.elf (unchecked silently wrong, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_bad_deferred.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: check_bad_deferred.elf checked exit $$rc, want 5"; exit 1; fi; \
	echo "$$out" | grep -q "mode = guaranteed" || { echo "FAIL: check_bad_deferred.elf report does not name guaranteed mode"; exit 1; }; \
	echo "PASS: check_bad_deferred.elf (checked catches deferred, exit $$rc)"

	@# mem_chained/mem_cond are contract-mechanics tests, not
	@# contract-valid programs: mem_chained's class-0-only load and
	@# mem_cond's guaranteed load naming PAD nulls over older
	@# producers return correct bytes only because those producers
	@# already committed to memory. Checked mode must flag both
	@# false claims (producer identity, bytes equal), exit 5.
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/mem_chained.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: mem_chained.elf checked exit $$rc, want 5 (false class-0 claim)"; exit 1; fi; \
	echo "$$out" | grep -q "mode = chained" || { echo "FAIL: mem_chained.elf checked report does not name chained mode"; exit 1; }; \
	echo "PASS: mem_chained.elf (checked flags false class-0 claim, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/mem_cond.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: mem_cond.elf checked exit $$rc, want 5 (false null-producer claim)"; exit 1; fi; \
	echo "$$out" | grep -q "mode = guaranteed" || { echo "FAIL: mem_cond.elf checked report does not name guaranteed mode"; exit 1; }; \
	echo "PASS: mem_cond.elf (checked flags false null-producer claim, exit $$rc)"

	@out="$$(./dagger-sim -e tests/check_bad_overwritten.elf 2>&1)"; rc=$$?; \
	if [ $$rc -ne 0 ]; then echo "FAIL: check_bad_overwritten.elf unchecked exit $$rc, want 0 (committed value)"; exit 1; fi; \
	echo "PASS: check_bad_overwritten.elf (unchecked value-correct, exit $$rc)"
	@out="$$(DAGGER_CHECK_CONTRACT=1 ./dagger-sim -e tests/check_bad_overwritten.elf 2>&1)"; rc=$$?; \
	echo "$$out"; \
	if [ $$rc -ne 5 ]; then echo "FAIL: check_bad_overwritten.elf checked exit $$rc, want 5"; exit 1; fi; \
	echo "$$out" | grep -q "true_producer = 0" || { echo "FAIL: check_bad_overwritten.elf report does not name overwritten producer"; exit 1; }; \
	echo "PASS: check_bad_overwritten.elf (checked catches overwritten producer, exit $$rc)"

clean:
	rm -f dagger.c dagger.h dagger-sim trace-dump tests/*.elf tests/x/*.elf
	rm -rf sail_smt_cache

.PHONY: all test test-trace test-exp clean
