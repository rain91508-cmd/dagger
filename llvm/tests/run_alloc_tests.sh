#!/bin/sh
# DAGGER Phase 4 stage 4a directed allocator tests (design section 7.2):
# reach exhaustion forcing relay, fiber exhaustion forcing false
# chaining (-mattr=+fibersN, ruling D3), distance/ordinal checker
# corruption tests, and the -dagger-alloc=off baseline. Run on whss5
# from the dagger repo root.
set -eu
LLVM_BUILD=${LLVM_BUILD:-/Local/chenpeng/dagger-upstream/llvm-build-dagger}
BIN=$LLVM_BUILD/bin
TRIPLE=dagger64-unknown-elf
EMU=${SAIL_EMU:-sail/dagger-sim}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

$BIN/llvm-mc -triple=$TRIPLE -filetype=obj llvm/crt0/crt0.s -o $TMP/crt0.o
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -filetype=obj \
  llvm/tests/libc.ll -o $TMP/libc.o

run_elf() {
  # $1 = object, $2 = label
  $BIN/ld.lld -m elf64ldagger -T llvm/crt0/dagger.ld \
    $TMP/crt0.o "$1" $TMP/libc.o -o $TMP/test.elf
  if [ -x "$EMU" ]; then
    set +e
    $EMU -e $TMP/test.elf
    rc=$?
    set -e
    if [ $rc -ne 0 ]; then
      echo "FAIL: $2 exit $rc"
      exit 1
    fi
    echo "$2: exit 0"
  fi
}

# Reach exhaustion: 320 values live across the block, exported to the
# nine free hands; early values fall out of reach (distance > 31) and
# must relay (or home) before expiry.
python3 - "$TMP/relay.ll" <<'PYEOF'
import sys
n = 320
lines = ['target triple = "dagger64-unknown-elf"',
         'define i64 @f(i64 %x) {']
for i in range(n):
    lines.append(f'  %a{i} = add i64 %x, {i}')
# Sum in reverse order: early values wait longest, forcing relay.
lines.append(f'  %s0 = add i64 %a{n-1}, %a{n-2}')
for i in range(2, n):
    lines.append(f'  %s{i-1} = add i64 %s{i-2}, %a{n-1-i}')
lines.append(f'  ret i64 %s{n-2}')
lines.append('}')
expected = sum(1 + i for i in range(n))
lines.append('define i64 @main() {')
lines.append('  %r = call i64 @f(i64 1)')
lines.append(f'  %ok = icmp eq i64 %r, {expected}')
lines.append('  br i1 %ok, label %pass, label %fail')
lines.append('pass:')
lines.append('  ret i64 0')
lines.append('fail:')
lines.append('  ret i64 1')
lines.append('}')
open(sys.argv[1], 'w').write('\n'.join(lines) + '\n')
PYEOF

echo "== relay (reach exhaustion) =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-stats \
  -filetype=obj $TMP/relay.ll -o $TMP/relay.o 2> $TMP/relay.stats
cat $TMP/relay.stats
grep -Eq 'relays=[1-9]|value_fallback=[1-9]' $TMP/relay.stats || {
  echo "FAIL: expected relay or value fallback under reach exhaustion"
  exit 1
}
grep -Eq 'checker_failed=0' $TMP/relay.stats || {
  echo "FAIL: checker failure in relay test"; exit 1; }
run_elf $TMP/relay.o relay

echo "== fiber exhaustion (-mattr=+fibers2) =="
$BIN/llc -mtriple=$TRIPLE -mattr=+fibers2 -verify-machineinstrs \
  -dagger-alloc-stats -filetype=obj $TMP/relay.ll -o $TMP/fibers.o \
  2> $TMP/fibers.stats
cat $TMP/fibers.stats
grep -Eq 'false_chains=[1-9]' $TMP/fibers.stats || {
  echo "FAIL: expected false chaining under fiber exhaustion"; exit 1; }
run_elf $TMP/fibers.o fibers2

echo "== checker corruption: distance =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-stats \
  -dagger-alloc-corrupt=distance -filetype=obj llvm/tests/mem.ll \
  -o $TMP/corrupt.o 2> $TMP/corrupt.stats
cat $TMP/corrupt.stats
grep -Eq 'checker_rejected=[1-9]' $TMP/corrupt.stats || {
  echo "FAIL: distance checker did not reject corrupted sequence"
  exit 1
}
run_elf $TMP/corrupt.o corrupt-distance

echo "== checker corruption: ordinal =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-stats \
  -dagger-alloc-corrupt=ordinal -filetype=obj llvm/tests/mem.ll \
  -o $TMP/corrupt2.o 2> $TMP/corrupt2.stats
cat $TMP/corrupt2.stats
grep -Eq 'checker_rejected=[1-9]' $TMP/corrupt2.stats || {
  echo "FAIL: ordinal checker did not reject corrupted sequence"
  exit 1
}
run_elf $TMP/corrupt2.o corrupt-ordinal

echo "== baseline -dagger-alloc=off =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc=off \
  -filetype=obj llvm/tests/mem.ll -o $TMP/off.o
run_elf $TMP/off.o alloc-off

echo "ALL ALLOC TESTS PASS"
