#!/bin/sh
# DAGGER experimental 128-bit encoding tests (Stage X1b; design
# docs/design/experimental-encoding.md sections 6 and 11).
#   1. MC round-trip: assemble exp_roundtrip.s at endpoint limits,
#      disassemble, re-assemble the printed text, byte-compare .text.
#   2. Limit validation negatives: remote write at the endpoint
#      (remotewrite=0) and distance 100 under reach=32 must fail;
#      unknown limit keys are fatal. remotewrite=1 must assemble.
#   3. Corpus differential: compile the C corpus at the endpoint
#      and at the control preset (current restrictions re-imposed
#      in the wide format), run both under Sail DAGGER_EXP=1 with
#      matching DAGGER_EXP_LIMITS, and require the same exit code
#      and stdout as the current encoding (run_c_tests.sh).
# crt0/runtime are rebuilt per configuration: the ELF carries no
# mode flag, so every object in a link must share the assignment.
# Run on whss5 from the dagger repo root.
# Env: LLVM_BUILD, SAIL_EMU as in run_c_tests.sh.
set -eu
LLVM_BUILD=${LLVM_BUILD:-/Local/chenpeng/dagger-upstream/llvm-build-dagger}
BIN=$LLVM_BUILD/bin
TRIPLE=dagger64-unknown-elf
EMU=${SAIL_EMU:-sail/dagger-sim}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "== MC round-trip at endpoint limits =="
$BIN/llvm-mc -triple=$TRIPLE -dagger-exp -filetype=obj \
  llvm/tests/exp_roundtrip.s -o $TMP/rt1.o
$BIN/llvm-objdump -d -mllvm -dagger-exp $TMP/rt1.o > $TMP/rt.txt
# Extract instruction text (after the byte columns) into a source
# file at the same layout, so printed absolute branch targets
# re-resolve to the same offsets.
python3 - $TMP/rt.txt $TMP/rt2.s <<'EOF'
import re, sys
out = ["\t.text", "\t.globl _start", "_start:"]
for line in open(sys.argv[1]):
    m = re.match(r"\s*[0-9a-f]+:\s+(?:[0-9a-f]{2} )+\s+(x\..*)$", line)
    if m:
        out.append("\t" + m.group(1).strip())
open(sys.argv[2], "w").write("\n".join(out) + "\n")
print("round-trip instructions:", len(out) - 3)
EOF
$BIN/llvm-mc -triple=$TRIPLE -dagger-exp -filetype=obj \
  $TMP/rt2.s -o $TMP/rt2.o
$BIN/llvm-objcopy --dump-section .text=$TMP/rt1.bin $TMP/rt1.o
$BIN/llvm-objcopy --dump-section .text=$TMP/rt2.bin $TMP/rt2.o
cmp $TMP/rt1.bin $TMP/rt2.bin
echo "round-trip .text byte-identical ($(wc -c < $TMP/rt1.bin) bytes)"

echo "== limit validation =="
printf '\tx.add @0.0, &h1@2, r0.1.0, r0.2.0\n' > $TMP/rw.s
if $BIN/llvm-mc -triple=$TRIPLE -dagger-exp -filetype=obj \
     $TMP/rw.s -o $TMP/rw.o 2>/dev/null; then
  echo "FAIL: remote write assembled at endpoint (remotewrite=0)"
  exit 1
fi
$BIN/llvm-mc -triple=$TRIPLE -dagger-exp \
  -dagger-exp-limits=remotewrite=1 -filetype=obj $TMP/rw.s -o $TMP/rw.o
printf '\tx.add @0.0, &h1, r0.1.100, r0.2.0\n' > $TMP/reach.s
if $BIN/llvm-mc -triple=$TRIPLE -dagger-exp \
     -dagger-exp-limits=reach=32 -filetype=obj \
     $TMP/reach.s -o $TMP/reach.o 2>/dev/null; then
  echo "FAIL: distance 100 assembled under reach=32"
  exit 1
fi
if $BIN/llvm-mc -triple=$TRIPLE -dagger-exp \
     -dagger-exp-limits=bogus=1 -filetype=obj \
     $TMP/reach.s -o $TMP/reach.o 2>/dev/null; then
  echo "FAIL: unknown limit key accepted"
  exit 1
fi
printf '\tx.add @0.0, &h1, r1.2.0, r0.2.0\n' > $TMP/rh.s
if $BIN/llvm-mc -triple=$TRIPLE -dagger-exp \
     -dagger-exp-limits=remotehands=2 -filetype=obj \
     $TMP/rh.s -o $TMP/rh.o 2>/dev/null; then
  echo "FAIL: remote h2 assembled under remotehands=2"
  exit 1
fi
$BIN/llvm-mc -triple=$TRIPLE -dagger-exp \
  -dagger-exp-limits=remotehands=3 -filetype=obj $TMP/rh.s -o $TMP/rh.o
echo "limit validation ok"

# $1 = label, $2 = extra -mllvm flags, $3 = Sail limits (may be "")
run_corpus() {
  label=$1; flags=$2; sail_limits=$3
  clang="$BIN/clang -target $TRIPLE -ffreestanding -nostdlib \
    -Illvm/runtime -Wall -Wextra $flags"
  $clang -c llvm/crt0/crt0.s -o $TMP/crt0.o
  $clang -c llvm/runtime/syscalls.s -o $TMP/syscalls.o
  $clang -O2 -fno-builtin -c llvm/runtime/string.c -o $TMP/string.o
  $clang -O2 -fno-builtin -c llvm/runtime/divti3.c -o $TMP/divti3.o
  runtime="$TMP/crt0.o $TMP/syscalls.o $TMP/string.o $TMP/divti3.o"
  for spec in "hello|hello dagger" "fib|610" "mem|" "fp|" \
              "abi|abi ok -42 123456789 3.250 %" "condmem|"; do
    name=${spec%%|*}; expected=${spec#*|}
    $clang -O2 llvm/tests/$name.c $runtime -T llvm/crt0/dagger.ld \
      -o $TMP/$name.elf
    if [ -x "$EMU" ]; then
      set +e
      out=$(DAGGER_EXP=1 DAGGER_EXP_LIMITS="$sail_limits" \
            DAGGER_CHECK_CONTRACT=1 timeout 120 $EMU -e $TMP/$name.elf)
      rc=$?
      set -e
      if [ $rc -ne 0 ] || [ "$out" != "$expected" ]; then
        echo "FAIL: $label $name exit $rc output '$out', expected '$expected'"
        exit 1
      fi
      echo "$label $name: exit 0, output '$out'"
    else
      echo "$label $name: linked (sail emulator not found, skipping run)"
    fi
  done
}

echo "== corpus at endpoint =="
run_corpus endpoint "-mllvm -dagger-exp" ""
echo "== corpus at control preset =="
run_corpus control "-mllvm -dagger-exp-preset=current" \
  "lanes=4,hands=16,fibers=32,reach=32,remote=1,remotewrite=0,dest=0,alias=16,stream=7,result=96,loadwin=96,storewin=64,descwin=160,mailbox=8,dep=63,link=63,offset=256"

echo "ALL EXP TESTS PASS"
