# DAGGER Sail model -- build the C emulator and run skeleton tests.
# Toolchain: source env.sh first (whss5 Sail install), or provide
# sail/gcc/python3 on PATH.

SAIL    ?= sail
CC      ?= gcc
PYTHON  ?= python3
CFLAGS  ?= -O2 -w

MODEL := types.sail state.sail platform.sail decode.sail execute.sail main.sail
SAIL_LIB := $(shell $(SAIL) --dir)/lib
RUNTIME := $(SAIL_LIB)/sail.c $(SAIL_LIB)/sail_config.c $(SAIL_LIB)/rts.c \
           $(SAIL_LIB)/sail_failure.c $(SAIL_LIB)/elf.c $(SAIL_LIB)/cJSON.c

all: dagger-sim

# sail --c-build does not pass -lgmp on this toolchain; link manually.
dagger.c dagger.h: $(MODEL)
	$(SAIL) -c -o dagger $(MODEL)

dagger-sim: dagger.c dagger.h platform.c
	$(CC) $(CFLAGS) -I$(SAIL_LIB) -o $@ dagger.c platform.c $(RUNTIME) -lgmp -lz

tests/test.elf tests/illegal.elf: tests/make_test.py
	$(PYTHON) tests/make_test.py

test: dagger-sim tests/test.elf tests/illegal.elf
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

clean:
	rm -f dagger.c dagger.h dagger-sim tests/test.elf tests/illegal.elf
	rm -rf sail_smt_cache

.PHONY: all test clean
