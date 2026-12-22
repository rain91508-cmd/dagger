# DAGGER Sail model -- build the C emulator and run the tests.
# Toolchain: source env.sh first (whss5 Sail install), or provide
# sail/gcc/python3 on PATH.

SAIL    ?= sail
CC      ?= gcc
PYTHON  ?= python3
CFLAGS  ?= -O2 -w

MODEL := types.sail state.sail platform.sail memory.sail decode.sail execute.sail main.sail
SAIL_LIB := $(shell $(SAIL) --dir)/lib
RUNTIME := $(SAIL_LIB)/sail.c $(SAIL_LIB)/sail_config.c $(SAIL_LIB)/rts.c \
           $(SAIL_LIB)/sail_failure.c $(SAIL_LIB)/elf.c $(SAIL_LIB)/cJSON.c

MEM_PASS := mem_basic mem_guaranteed mem_chained mem_unknown_none \
            mem_reuse mem_cond mem_prefetch mem_loop ambig_core
CORE_PASS := rr48_ri48 m_ext brcmp_callx
TEST_ELFS := tests/test.elf tests/illegal.elf \
             $(addprefix tests/,$(addsuffix .elf,$(MEM_PASS) $(CORE_PASS))) \
             tests/mem_fault_load.elf tests/mem_fault_store.elf \
             tests/mem_fault_handler.elf tests/mem_breach.elf \
             tests/mem_breach_ecall.elf tests/mem_breach_result.elf \
             tests/illegal_fiber_payload.elf tests/illegal_lane.elf \
             tests/fetch_odd.elf tests/ldesc_illegal.elf

all: dagger-sim

# sail --c-build does not pass -lgmp on this toolchain; link manually.
dagger.c dagger.h: $(MODEL)
	$(SAIL) -c -o dagger $(MODEL)

dagger-sim: dagger.c dagger.h platform.c
	$(CC) $(CFLAGS) -I$(SAIL_LIB) -o $@ dagger.c platform.c $(RUNTIME) -lgmp -lz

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
	@for t in $(MEM_PASS) $(CORE_PASS); do \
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
	@for t in illegal_fiber_payload illegal_lane ldesc_illegal; do \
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
	@for t in mem_breach mem_breach_ecall mem_breach_result; do \
		out="$$(./dagger-sim -e tests/$$t.elf 2>&1)"; rc=$$?; \
		echo "$$out"; \
		if [ $$rc -ne 4 ]; then echo "FAIL: $$t.elf exit $$rc, want 4"; exit 1; fi; \
		echo "$$out" | grep -q "contract breach" || { echo "FAIL: $$t.elf no breach report"; exit 1; }; \
		echo "PASS: $$t.elf (contract breach, exit $$rc)"; \
	done

clean:
	rm -f dagger.c dagger.h dagger-sim tests/*.elf
	rm -rf sail_smt_cache

.PHONY: all test clean
