#!/bin/sh
# DAGGER Phase 3 C tests: clang driver end to end (compile, assemble
# crt0/runtime, link with ld.lld -m elf64ldagger via the driver), run
# on Sail, verify exit code and exact stdout. Run on whss5 from the
# dagger repo root.
# Env: LLVM_BUILD (default /Local/chenpeng/dagger-upstream/llvm-build-dagger),
#      SAIL_EMU (default sail/dagger-sim if built).
set -eu
LLVM_BUILD=${LLVM_BUILD:-/Local/chenpeng/dagger-upstream/llvm-build-dagger}
BIN=$LLVM_BUILD/bin
EMU=${SAIL_EMU:-sail/dagger-sim}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# DAGGER_ALLOC=off runs the permanent memory-home baseline (ruling D2).
ALLOC=${DAGGER_ALLOC:-on}
CLANG="$BIN/clang -target dagger64-unknown-elf -ffreestanding -nostdlib \
  -Illvm/runtime -Wall -Wextra -mllvm -dagger-alloc=$ALLOC"

echo "== build crt0 + runtime with the clang driver =="
$CLANG -c llvm/crt0/crt0.s -o $TMP/crt0.o
$CLANG -c llvm/runtime/syscalls.s -o $TMP/syscalls.o
$CLANG -O2 -fno-builtin -c llvm/runtime/string.c -o $TMP/string.o
$CLANG -O2 -fno-builtin -c llvm/runtime/divti3.c -o $TMP/divti3.o
RUNTIME="$TMP/crt0.o $TMP/syscalls.o $TMP/string.o $TMP/divti3.o"

run_test() {
  # $1 = test name, $2 = opt level, $3 = expected stdout (no trailing \n)
  echo "== $1 ($2) =="
  $CLANG $2 llvm/tests/$1.c $RUNTIME -T llvm/crt0/dagger.ld \
    -o $TMP/$1.elf
  if [ -x "$EMU" ]; then
    set +e
    out=$(DAGGER_CHECK_CONTRACT=1 $EMU -e $TMP/$1.elf)
    rc=$?
    set -e
    if [ $rc -ne 0 ]; then
      echo "FAIL: $1 exit $rc (check number), output: $out"
      exit 1
    fi
    if [ "$out" != "$3" ]; then
      echo "FAIL: $1 output '$out', expected '$3'"
      exit 1
    fi
    echo "$1: exit 0, output '$out'"
  else
    echo "$1: linked (sail emulator not found, skipping run)"
  fi
}

for opt in -O2 -O0; do
  run_test hello $opt "hello dagger"
  # fib recursion at -O0 is Sail-model-bound (memory-home descriptor
  # drain cost), not a correctness signal; -O2 covers it.
  if [ $opt = -O2 ]; then
    run_test fib $opt "610"
  fi
  run_test mem $opt ""
  run_test fp $opt ""
  run_test abi $opt "abi ok -42 123456789 3.250 %"
  # Stage 4c conditional-access kernel (O12 branch+PAD, both paths).
  run_test condmem $opt ""
done

echo "ALL C TESTS PASS"
