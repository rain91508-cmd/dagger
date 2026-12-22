#!/bin/sh
# DAGGER Phase 3 GlobalISel codegen tests. Run on whss5 from the dagger
# repo root. Each .ll test's main returns 0 on pass, else a check number;
# tests link against llvm/crt0/crt0.s + dagger.ld and execute on Sail.
# Env: LLVM_BUILD (default ../dagger-upstream/llvm-build-dagger relative
# to repo), SAIL_EMU (default sail/dagger-sim if built).
set -eu
LLVM_BUILD=${LLVM_BUILD:-/Local/chenpeng/dagger-upstream/llvm-build-dagger}
BIN=$LLVM_BUILD/bin
TRIPLE=dagger64-unknown-elf
EMU=${SAIL_EMU:-sail/dagger-sim}
# DAGGER_ALLOC=off runs the permanent memory-home baseline (ruling D2);
# default is stage-4a allocation.
ALLOC=${DAGGER_ALLOC:-on}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

$BIN/llvm-mc -triple=$TRIPLE -filetype=obj llvm/crt0/crt0.s -o $TMP/crt0.o
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc=$ALLOC -filetype=obj \
  llvm/tests/libc.ll -o $TMP/libc.o

for t in arith fib args varargs mem indirect libcalls; do
  echo "== $t =="
  $BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc=$ALLOC -filetype=obj \
    llvm/tests/$t.ll -o $TMP/$t.o
  $BIN/ld.lld -m elf64ldagger -T llvm/crt0/dagger.ld \
    $TMP/crt0.o $TMP/$t.o $TMP/libc.o -o $TMP/$t.elf
  if [ -x "$EMU" ]; then
    set +e
    DAGGER_CHECK_CONTRACT=1 $EMU -e $TMP/$t.elf
    rc=$?
    set -e
    if [ $rc -ne 0 ]; then
      echo "FAIL: $t exit $rc (check number)"
      exit 1
    fi
    echo "$t: exit 0"
  else
    echo "$t: linked (sail emulator not found, skipping run)"
  fi
done

echo "== libcall symbols (i128 div remains; FP is FP48 now) =="
$BIN/llvm-readelf -s $TMP/libcalls.o | grep -E "__divti3" \
  || { echo "FAIL: expected __divti3 libcall symbol missing"; exit 1; }
if $BIN/llvm-readelf -s $TMP/libcalls.o | grep -E "__adddf3|__mulsf3"; then
  echo "FAIL: FP arithmetic still libcalls instead of FP48 forms"
  exit 1
fi

echo "ALL CODEGEN TESTS PASS"
