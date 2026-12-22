#!/bin/sh
# DAGGER LLVM MC parity checks. Run on whss5 from the dagger repo root.
# Env: LLVM_BUILD (default ../dagger-upstream/llvm-build-dagger relative to
# repo), SAIL_EMU (default sail/dagger-sim if built).
set -eu
LLVM_BUILD=${LLVM_BUILD:-/Local/chenpeng/dagger-upstream/llvm-build-dagger}
BIN=$LLVM_BUILD/bin
TRIPLE=dagger64-unknown-elf
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

echo "== assemble + link hello/mem/fp =="
# Link .text at the Sail fixture base 0x10000 so absolute immediates
# (msg address) match the fixture encoder byte for byte.
cat > $TMP/link.ld <<'LD'
SECTIONS { . = 0x10000; .text : { *(.text) } }
LD
for t in hello mem fp; do
  $BIN/llvm-mc -triple=$TRIPLE -filetype=obj llvm/tests/$t.s -o $TMP/$t.o
  $BIN/ld.lld -m elf64ldagger -T $TMP/link.ld -e _start \
    $TMP/$t.o -o $TMP/$t.elf
  $BIN/llvm-readelf -h $TMP/$t.elf | grep -E "Machine|Entry" | sed "s/^/$t: /"
done

echo "== hello byte parity vs Sail fixture encoder =="
python3 - "$TMP/hello.elf" <<'EOF'
import struct, subprocess, sys
# Reference code+msg bytes from the Sail fixture encoder.
sys.path.insert(0, "sail/tests")
import importlib.util
spec = importlib.util.spec_from_file_location("mt", "sail/tests/make_test.py")
mt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mt)
ref = mt.build_test()
elf = open(sys.argv[1], "rb").read()
# Find the reference byte string inside the linked ELF.
idx = elf.find(ref)
assert idx >= 0, "hello bytes differ from Sail fixture encoding"
print(f"hello: {len(ref)} bytes identical to Sail fixture at file offset {idx}")
EOF

echo "== run on Sail emulator =="
EMU=${SAIL_EMU:-sail/dagger-sim}
if [ -x "$EMU" ]; then
  out=$($EMU -e $TMP/hello.elf)
  [ "$out" = "hello dagger" ] || { echo "hello output: $out"; exit 1; }
  echo "hello: prints 'hello dagger'"
  $EMU -e $TMP/mem.elf && echo "mem: exit 0"
  $EMU -e $TMP/fp.elf && echo "fp: exit 0"
else
  echo "sail emulator not found at $EMU (build sail/ first); skipping run"
fi

echo "== round-trip corpus (all forms) =="
python3 llvm/tests/gen_corpus.py > $TMP/corpus.s
$BIN/llvm-mc -triple=$TRIPLE -filetype=obj $TMP/corpus.s -o $TMP/corpus.o
$BIN/llvm-objdump -d --triple=$TRIPLE $TMP/corpus.o > $TMP/corpus.dump
# Extract disassembly text, re-assemble, compare .text bytes.
python3 - "$TMP/corpus.dump" "$TMP/corpus2.s" <<'EOF'
import re, sys
lines = []
for line in open(sys.argv[1]):
    m = re.match(r"\s*[0-9a-f]+:\s+(?:[0-9a-f]{2} )+\s+(.*\S)\s*$", line)
    if m:
        lines.append("\t" + m.group(1))
    elif line.strip().startswith(".pfdesc"):
        lines.append("\t" + line.strip())
open(sys.argv[2], "w").write(".text\n" + "\n".join(lines) + "\n")
print(f"corpus: {len(lines)} disassembled lines")
EOF
$BIN/llvm-mc -triple=$TRIPLE -filetype=obj $TMP/corpus2.s -o $TMP/corpus2.o
# Printed branch targets are absolute addresses; they resolve through
# relocations at link time, so compare linked .text, not objects.
printf 'SECTIONS { . = 0; .text : { *(.text) } }\n' > $TMP/link0.ld
$BIN/ld.lld -m elf64ldagger -T $TMP/link0.ld $TMP/corpus.o -o $TMP/corpus.elf
$BIN/ld.lld -m elf64ldagger -T $TMP/link0.ld $TMP/corpus2.o -o $TMP/corpus2.elf
python3 - "$TMP/corpus.elf" "$TMP/corpus2.elf" <<'EOF'
import subprocess, sys
def text(path):
    out = subprocess.check_output(
        ["/Local/chenpeng/dagger-upstream/llvm-build-dagger/bin/llvm-objdump",
         "-s", "-j", ".text", path]).decode()
    hexs = []
    for line in out.splitlines():
        parts = line.split()
        if parts and all(c in "0123456789abcdef" for c in parts[0]) \
                and len(parts) > 1:
            for p in parts[1:]:
                if all(c in "0123456789abcdef" for c in p) and len(p) % 2 == 0:
                    hexs.append(p)
                else:
                    break
    return b"".join(bytes.fromhex(h) for h in hexs)
a, b = text(sys.argv[1]), text(sys.argv[2])
assert a == b, f"round-trip mismatch: {len(a)} vs {len(b)} bytes"
print(f"corpus: round-trip identical, {len(a)} bytes")
EOF
echo "== illegal encodings rejected =="
# Assembler must reject, disassembler must fail to decode (section 10).
for bad in "pad h15, 1" "ldop.d.pf.guaranteed" "add @0.0, L0.31, h1.0" \
           "setf 8.0"; do
  printf '.text\n\t%s\n' "$bad" > $TMP/bad.s
  if $BIN/llvm-mc -triple=$TRIPLE -filetype=obj $TMP/bad.s -o $TMP/bad.o \
       2>/dev/null; then
    echo "FAIL: assembler accepted: $bad"; exit 1
  fi
  echo "rejected: $bad"
done
# PAD15 encoding bytes: pad op5(1)<<2 | hand15<<7 | n=1<<11 = 0x0F84.
printf '.text\n\t.short 0x0f84\n' > $TMP/bad2.s
$BIN/llvm-mc -triple=$TRIPLE -filetype=obj $TMP/bad2.s -o $TMP/bad2.o
if $BIN/llvm-objdump -d $TMP/bad2.o | grep -q "pad"; then
  echo "FAIL: disassembler decoded PAD15"; exit 1
fi
echo "disassembler: PAD15 does not decode"

echo "ALL PARITY CHECKS PASS"
