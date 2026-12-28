#!/bin/sh
# DAGGER Phase 4 directed allocator tests (design section 7.2;
# stage 4a/4b mechanisms, stage 4c memory-contract tests,
# stage 4d multi-lane tests, stage 4e prefetch-stream tests):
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
    # Allocated output must satisfy the memory contract under the
    # checked simulator (D11); baseline unknown-mode is unchecked.
    DAGGER_CHECK_CONTRACT=1 $EMU -e $TMP/test.elf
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

# ---- Stage 4b directed cross-block tests ----
# Each test: compile allocated with stats + verifier, assert the
# mechanism's stats signature and a clean checker, run on Sail;
# compile -dagger-alloc=off and run again (identical exit 0).
run_both() {
  # $1 = .ll file, $2 = label, $3 = stats grep -E pattern
  $BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-stats \
    -filetype=obj "$1" -o $TMP/directed.o 2> $TMP/directed.stats
  cat $TMP/directed.stats
  grep -Eq 'checker_failed=0' $TMP/directed.stats || {
    echo "FAIL: $2 checker failure"; exit 1; }
  grep -Eq "$3" $TMP/directed.stats || {
    echo "FAIL: $2 stats signature not found: $3"; exit 1; }
  run_elf $TMP/directed.o "$2-alloc"
  $BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc=off \
    -filetype=obj "$1" -o $TMP/directed-off.o
  run_elf $TMP/directed-off.o "$2-baseline"
}

cat > $TMP/diamond.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 7
define i64 @main() {
entry:
  %v = load i64, ptr @g
  %c = icmp sgt i64 %v, 0
  br i1 %c, label %then, label %else
then:
  %t = add i64 %v, 1
  br label %join
else:
  %e = add i64 %v, 2
  br label %join
join:
  %p = phi i64 [%t, %then], [%e, %else]
  %s = add i64 %p, %v
  %ok = icmp eq i64 %s, 15
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4b diamond join (phi + live-through) =="
run_both $TMP/diamond.ll diamond 'phis=[1-9].*hand_resident=[1-9]'

cat > $TMP/loopcarried.ll <<'EOF'
target triple = "dagger64-unknown-elf"
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %acc = phi i64 [0, %entry], [%accnext, %loop]
  %prev = phi i64 [1, %entry], [%acc, %loop]
  %accnext = add i64 %acc, %i
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 10
  br i1 %done, label %check, label %loop
check:
  ; last iteration i=9: acc = sum 0..8 = 36; prev = acc at i=8 = 28.
  %ok1 = icmp eq i64 %acc, 36
  %ok2 = icmp eq i64 %prev, 28
  %both = and i1 %ok1, %ok2
  br i1 %both, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4b loop-carried (induction + back-edge agreement) =="
run_both $TMP/loopcarried.ll loopcarried \
  'induction_chains=[1-9].*backedge_(pads|republishes)=[1-9]|backedge_(pads|republishes)=[1-9].*induction_chains=[1-9]'

cat > $TMP/nested.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 7
@h = global i64 3
define i64 @main() {
entry:
  %a = load i64, ptr @g
  %b = load i64, ptr @h
  br label %outer
outer:
  %i = phi i64 [0, %entry], [%inext, %outerlatch]
  %acc0 = phi i64 [0, %entry], [%accnext, %outerlatch]
  br label %inner
inner:
  %j = phi i64 [0, %outer], [%jnext, %inner]
  %acc = phi i64 [%acc0, %outer], [%accnext, %inner]
  %prod = mul i64 %a, %b
  %t = add i64 %prod, %j
  %accnext = add i64 %acc, %t
  %jnext = add i64 %j, 1
  %jdone = icmp eq i64 %jnext, 4
  br i1 %jdone, label %outerlatch, label %inner
outerlatch:
  %inext = add i64 %i, 1
  %idone = icmp eq i64 %inext, 3
  br i1 %idone, label %check, label %outer
check:
  ; per outer iteration: sum_j (21 + j) j=0..3 = 90; three iterations: 270.
  %ok = icmp eq i64 %accnext, 270
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4b nested loops (invariants in h11/h12) =="
run_both $TMP/nested.ll nested 'invariant_exports=[1-9].*invariant_loop_writes=0'

cat > $TMP/calllive.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 7
@arr = global [4 x i64] [i64 10, i64 20, i64 30, i64 40]
define i64 @id(i64 %x) {
  %y = add i64 %x, 1
  ret i64 %y
}
define i64 @main() {
entry:
  %v = load i64, ptr @g
  %p = getelementptr [4 x i64], ptr @arr, i64 0, i64 2
  %r = call i64 @id(i64 41)
  %w = load i64, ptr %p
  %s1 = add i64 %v, %r
  %s = add i64 %s1, %w
  %ok = icmp eq i64 %s, 79
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4b call live-across (home + rematerialise) =="
run_both $TMP/calllive.ll calllive \
  'call_live_across_homed=[1-9].*call_live_across_remat=[1-9]'

cat > $TMP/switchjoin.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 2
define i64 @main() {
entry:
  %v = load i64, ptr @g
  switch i64 %v, label %dflt [
    i64 0, label %c0
    i64 1, label %c1
    i64 2, label %c2
  ]
c0:
  %a = add i64 %v, 10
  br label %join
c1:
  %b = add i64 %v, 20
  br label %join
c2:
  %c = add i64 %v, 30
  br label %join
dflt:
  %d = add i64 %v, 40
  br label %join
join:
  %p = phi i64 [%a, %c0], [%b, %c1], [%c, %c2], [%d, %dflt]
  %s = add i64 %p, %v
  %ok = icmp eq i64 %s, 34
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4b switch join =="
run_both $TMP/switchjoin.ll switchjoin 'joins=[1-9].*phis=[1-9]'

# PAD equalisation: 16 live-through values force agreed distances > 0;
# the join segment's establishment write sequence has an unfilled
# position, filled by a PAD instruction, and several values agree by
# pad-equalisation instead of republishing.
python3 - "$TMP/padjoin.ll" <<'PYEOF'
import sys
n, live = 16, 15
lines = ['target triple = "dagger64-unknown-elf"']
for i in range(n):
    lines.append(f'@g{i} = global i64 {i + 1}')
lines.append('define i64 @main() {')
lines.append('entry:')
for i in range(n):
    lines.append(f'  %v{i} = load i64, ptr @g{i}')
lines.append('  %c = icmp sgt i64 %v0, 0')
lines.append('  br i1 %c, label %then, label %else')
lines.append('then:')
lines.append('  %t = add i64 %v0, 100')
lines.append('  br label %join')
lines.append('else:')
lines.append('  %e = add i64 %v0, 200')
lines.append('  br label %join')
lines.append('join:')
lines.append('  %p = phi i64 [%t, %then], [%e, %else]')
others = [i for i in range(n) if i != live]
for i in others:
    lines.append(f'  %w{i} = mul i64 %v{i}, 3')
lines.append(f'  %s0 = add i64 %p, %w{others[0]}')
for k, i in enumerate(others[1:], 1):
    lines.append(f'  %s{k} = add i64 %s{k - 1}, %w{i}')
lines.append('  br label %check')
lines.append('check:')
lines.append(f'  %tt = add i64 %s{len(others) - 1}, %v{live}')
# p = 101, sum 3*(1..15) = 360, v15 = 16: total 477.
lines.append('  %ok = icmp eq i64 %tt, 477')
lines.append('  br i1 %ok, label %pass, label %fail')
lines.append('pass:')
lines.append('  ret i64 0')
lines.append('fail:')
lines.append('  ret i64 1')
lines.append('}')
open(sys.argv[1], 'w').write('\n'.join(lines) + '\n')
PYEOF
echo "== 4b PAD equalisation at join =="
run_both $TMP/padjoin.ll padjoin 'pads=[1-9].*pad_agreements=[1-9]'

# Loop phis live across a recursive call inside the loop block: the
# phi values must home (ruling 36), not stay hand-resident across the
# call gap between intra-block segments. Tail-recursion accumulator
# shape from fib.c -O2.
cat > $TMP/loopcall.ll <<'EOF'
target triple = "dagger64-unknown-elf"
define i64 @fib(i64 %n) {
entry:
  %cmp6 = icmp slt i64 %n, 2
  br i1 %cmp6, label %return, label %if.end
if.end:
  %n.tr = phi i64 [%sub1, %if.end], [%n, %entry]
  %acc = phi i64 [%add, %if.end], [0, %entry]
  %sub = add i64 %n.tr, -1
  %call = call i64 @fib(i64 %sub)
  %sub1 = add i64 %n.tr, -2
  %add = add i64 %call, %acc
  %cmp = icmp ult i64 %n.tr, 4
  br i1 %cmp, label %return, label %if.end
return:
  %acc.l = phi i64 [0, %entry], [%add, %if.end]
  %n.l = phi i64 [%n, %entry], [%sub1, %if.end]
  %ret = add i64 %n.l, %acc.l
  ret i64 %ret
}
define i64 @main() {
entry:
  %r = call i64 @fib(i64 15)
  %ok = icmp eq i64 %r, 610
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4b loop phis live across recursive call =="
run_both $TMP/loopcall.ll loopcall 'call_live_across_homed=[1-9]'

# --- Stage 4c memory-contract directed tests ---
# Guaranteed forwarding (dep=1 past a disjoint store) + none-mode
# load before any store; chained dual walk past an unknown-address
# store (both aliasing outcomes); reuse+offset field access;
# conditional store/load branch+PAD equalisation (both paths).
cat > $TMP/guaranteed.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 0
@h = global i64 0
@z = global i64 42
define i64 @main() {
entry:
  %z = load i64, ptr @z
  store i64 11, ptr @g
  store i64 22, ptr @h
  %v = load i64, ptr @g
  %s = add i64 %v, %z
  %ok = icmp eq i64 %s, 53
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4c guaranteed forwarding + none =="
run_both $TMP/guaranteed.ll guaranteed 'mode_guaranteed=[1-9].*mode_none=[1-9]|mode_none=[1-9].*mode_guaranteed=[1-9]'

cat > $TMP/chained.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 0
@h = global i64 0
define i64 @f(ptr %q, i64 %v) {
entry:
  store i64 11, ptr @g
  store i64 %v, ptr %q
  %r = load i64, ptr @g
  ret i64 %r
}
define i64 @main() {
entry:
  %a = call i64 @f(ptr @g, i64 99)
  %b = call i64 @f(ptr @h, i64 55)
  %ok1 = icmp eq i64 %a, 99
  %ok2 = icmp eq i64 %b, 11
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4c chained alias class (dual walk) =="
run_both $TMP/chained.ll chained 'mode_chained=[1-9]'

cat > $TMP/reuse.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@s = global [4 x i64] zeroinitializer
define i64 @main() {
entry:
  %p0 = getelementptr inbounds [4 x i64], ptr @s, i64 0, i64 0
  %p1 = getelementptr inbounds [4 x i64], ptr @s, i64 0, i64 1
  %p2 = getelementptr inbounds [4 x i64], ptr @s, i64 0, i64 2
  store i64 10, ptr %p0
  store i64 20, ptr %p1
  store i64 30, ptr %p2
  %a = load i64, ptr %p0
  %b = load i64, ptr %p1
  %c = load i64, ptr %p2
  %s1 = add i64 %a, %b
  %s2 = add i64 %s1, %c
  %ok = icmp eq i64 %s2, 60
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4c reuse+offset field access =="
run_both $TMP/reuse.ll reuse 'reuse_loads=[1-9].*reuse_stores=[1-9]|reuse_stores=[1-9].*reuse_loads=[1-9]'

cat > $TMP/condmem.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 5
@h = global i64 0
define i64 @f(i64 %c) {
entry:
  %cond = icmp ne i64 %c, 0
  br i1 %cond, label %then, label %else
then:
  store i64 7, ptr @h
  %v = load i64, ptr @g
  br label %join
else:
  br label %join
join:
  %p = phi i64 [%v, %then], [3, %else]
  %w = load i64, ptr @h
  %s = add i64 %p, %w
  ret i64 %s
}
define i64 @main() {
entry:
  %a = call i64 @f(i64 1)
  %b = call i64 @f(i64 0)
  %ok1 = icmp eq i64 %a, 12
  %ok2 = icmp eq i64 %b, 10
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4c conditional store/load branch+PAD =="
run_both $TMP/condmem.ll condmem 'sta_pad_amount=[1-9].*lda_pad_amount=[1-9]|lda_pad_amount=[1-9].*sta_pad_amount=[1-9]'

echo "== 4c contract-off bisection (unknown-only) =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-contract=off \
  -dagger-alloc-stats -filetype=obj $TMP/chained.ll \
  -o $TMP/contractoff.o 2> $TMP/contractoff.stats
cat $TMP/contractoff.stats
grep -Eq 'mode_guaranteed=0' $TMP/contractoff.stats && \
grep -Eq 'mode_chained=0' $TMP/contractoff.stats && \
grep -Eq 'mode_none=0' $TMP/contractoff.stats && \
grep -Eq 'store_classn=0' $TMP/contractoff.stats || {
  echo "FAIL: contract-off not unknown-only"; exit 1; }
run_elf $TMP/contractoff.o contract-off

echo "== 4c checker corruption: contract =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs \
  -dagger-alloc-corrupt=contract -dagger-alloc-stats \
  -filetype=obj $TMP/guaranteed.ll -o $TMP/corrupt3.o \
  2> $TMP/corrupt3.stats
cat $TMP/corrupt3.stats
grep -Eq 'checker_rejected=[1-9]' $TMP/corrupt3.stats || {
  echo "FAIL: contract corruption not rejected"; exit 1; }
run_elf $TMP/corrupt3.o corrupt-contract

# --- Section 6.3 attack 2: MemoryPhi aligned-producer proof ---
# Join producers at the same STA distance prove guaranteed (position
# alignment, not identity); a misaligned join with an unknown-address
# store on one path downgrades to unknown; a loop-carried producer
# with an aligned preheader producer proves guaranteed; without the
# preheader producer the first iteration is unproved and downgrades.
cat > $TMP/align_join.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 0
define i64 @f(i64 %c) {
entry:
  %cond = icmp ne i64 %c, 0
  br i1 %cond, label %then, label %else
then:
  store i64 7, ptr @g
  br label %join
else:
  store i64 9, ptr @g
  br label %join
join:
  %v = load i64, ptr @g
  ret i64 %v
}
define i64 @main() {
  %a = call i64 @f(i64 1)
  %b = call i64 @f(i64 0)
  %s = add i64 %a, %b
  %ok = icmp eq i64 %s, 16
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 aligned join producer (guaranteed) =="
run_both $TMP/align_join.ll align-join 'aligned_guaranteed=[1-9]'

cat > $TMP/align_join_mis.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 0
@h = global i64 0
define i64 @f(i64 %c, ptr %q) {
entry:
  %cond = icmp ne i64 %c, 0
  br i1 %cond, label %then, label %else
then:
  store i64 7, ptr @g
  store i64 1, ptr %q
  br label %join
else:
  store i64 9, ptr @g
  br label %join
join:
  %v = load i64, ptr @g
  ret i64 %v
}
define i64 @main() {
  %a = call i64 @f(i64 1, ptr @h)
  %b = call i64 @f(i64 0, ptr @h)
  %s = add i64 %a, %b
  %ok = icmp eq i64 %s, 16
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 misaligned join producer (downgrades) =="
run_both $TMP/align_join_mis.ll align-join-mis 'aligned_guaranteed=0 .*mode_unknown=[1-9]|mode_unknown=[1-9].*aligned_guaranteed=0'

cat > $TMP/align_loop.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 0
define i64 @main() {
entry:
  store i64 1, ptr @g
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %v = load i64, ptr @g
  %vnext = add i64 %v, 1
  store i64 %vnext, ptr @g
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 10
  br i1 %done, label %exit, label %loop
exit:
  %r = load i64, ptr @g
  %ok = icmp eq i64 %r, 11
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 loop-carried aligned producer (guaranteed) =="
run_both $TMP/align_loop.ll align-loop 'aligned_guaranteed=[1-9]'

cat > $TMP/align_loop_nopre.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 5
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %v = load i64, ptr @g
  %vnext = add i64 %v, 1
  store i64 %vnext, ptr @g
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 10
  br i1 %done, label %exit, label %loop
exit:
  %r = load i64, ptr @g
  %ok = icmp eq i64 %r, 15
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 loop-carried without preheader producer (downgrades) =="
run_both $TMP/align_loop_nopre.ll align-loop-nopre 'aligned_guaranteed=0 .*mode_unknown=[1-9]|mode_unknown=[1-9].*aligned_guaranteed=0'

# --- Section 6.3 attack 3: restrict/noalias/TBAA exploitation ---
# Restrict (noalias) parameters make the loop load none-mode; the
# same loop without restrict downgrades. TBAA-disjoint and
# alias-scope-disjoint accesses prove none; same-type TBAA does not.
cat > $TMP/restrict.ll <<'EOF'
target triple = "dagger64-unknown-elf"
define i64 @copy_r(ptr noalias %d, ptr noalias %s, i64 %n) {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sp = getelementptr i64, ptr %s, i64 %i
  %v = load i64, ptr %sp
  %dp = getelementptr i64, ptr %d, i64 %i
  store i64 %v, ptr %dp
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, %n
  br i1 %done, label %out, label %loop
out:
  ret i64 0
}
@src = global [4 x i64] [i64 10, i64 20, i64 30, i64 40]
@dst = global [4 x i64] zeroinitializer
define i64 @main() {
  %r = call i64 @copy_r(ptr @dst, ptr @src, i64 4)
  %p = getelementptr [4 x i64], ptr @dst, i64 0, i64 3
  %v = load i64, ptr %p
  %ok = icmp eq i64 %v, 40
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 restrict loop load (none) =="
run_both $TMP/restrict.ll restrict 'mode_none=[1-9]'

sed 's/ptr noalias/ptr/g' $TMP/restrict.ll > $TMP/norestrict.ll
echo "== 6.3 non-restrict loop load (downgrades) =="
run_both $TMP/norestrict.ll norestrict 'mode_unknown=[1-9]'

cat > $TMP/tbaa.ll <<'EOF'
target triple = "dagger64-unknown-elf"
define i64 @f(ptr %s) {
  %y = getelementptr i8, ptr %s, i64 8
  store double 1.000000e+00, ptr %y, align 8, !tbaa !2
  %v = load i64, ptr %s, align 8, !tbaa !5
  ret i64 %v
}
define i64 @main() {
  %buf = alloca [16 x i8], align 8
  store i64 42, ptr %buf
  %r = call i64 @f(ptr %buf)
  %ok = icmp eq i64 %r, 42
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
!2 = !{!3, !4, i64 8}
!3 = !{!"S", !8, i64 0, !4, i64 8}
!4 = !{!"double", !6, i64 0}
!5 = !{!3, !8, i64 0}
!6 = !{!"omnipotent char", !7, i64 0}
!7 = !{!"Simple C/C++ TBAA"}
!8 = !{!"long", !6, i64 0}
EOF
echo "== 6.3 TBAA-disjoint load (none) =="
run_both $TMP/tbaa.ll tbaa 'mode_none=[1-9]'

cat > $TMP/scope.ll <<'EOF'
target triple = "dagger64-unknown-elf"
define i64 @f(ptr %a, ptr %b) {
  store i64 1, ptr %b, !alias.scope !0
  %v = load i64, ptr %a, !noalias !0
  ret i64 %v
}
@g = global i64 42
@h = global i64 0
define i64 @main() {
  %r = call i64 @f(ptr @g, ptr @h)
  %ok = icmp eq i64 %r, 42
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
!0 = !{!1}
!1 = distinct !{!1, !2, !"scope"}
!2 = distinct !{!2, !"domain"}
EOF
echo "== 6.3 alias-scope-disjoint load (none) =="
run_both $TMP/scope.ll scope 'mode_none=[1-9]'

# --- Section 6.3 attack 4: interprocedural summaries / gap refinement ---
# Pure callee and write-through-other-argument callee stop the
# post-call blanket downgrade (none); unknown callee and
# write-through-this-global callee still downgrade. A va_start gap
# writes frame save area only, so a global load after it is none.
cat > $TMP/summary.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 42
@h = global i64 0
define i64 @pure(i64 %a) {
  %b = add i64 %a, 1
  ret i64 %b
}
define void @writer(ptr %p) {
  store i64 7, ptr %p
  ret void
}
declare i64 @ext(i64)
define i64 @main() {
  %r = call i64 @pure(i64 1)
  %v = load i64, ptr @g
  %ok = icmp eq i64 %v, 42
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 pure callee, global load after (none) =="
run_both $TMP/summary.ll summary-pure 'mode_none=[1-9] mode_unknown=0|mode_unknown=0 mode_none=[1-9]'

sed 's/call i64 @pure(i64 1)/call void @writer(ptr @h)/; s/%r = //' $TMP/summary.ll > $TMP/summary2.ll
echo "== 6.3 writer of other global (none) =="
run_both $TMP/summary2.ll summary-other 'mode_none=[1-9]'

sed 's/call i64 @pure(i64 1)/call void @writer(ptr @g)/; s/%r = //; s/icmp eq i64 %v, 42/icmp eq i64 %v, 7/' $TMP/summary.ll > $TMP/summary3.ll
echo "== 6.3 writer of this global (downgrades) =="
run_both $TMP/summary3.ll summary-this 'mode_unknown=[1-9]'

cat > $TMP/summary4.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 42
@fp = global ptr @pure
define i64 @pure(i64 %a) {
  %b = add i64 %a, 1
  ret i64 %b
}
define i64 @main() {
  %f = load ptr, ptr @fp
  %r = call i64 %f(i64 1)
  %v = load i64, ptr @g
  %ok = icmp eq i64 %v, 42
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 unknown (indirect) callee (downgrades) =="
run_both $TMP/summary4.ll summary-ext 'mode_unknown=[1-9]'

cat > $TMP/vastart.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 42
declare void @llvm.va_start(ptr)
declare void @llvm.va_end(ptr)
define i64 @f(i64 %a, ...) {
  %ap = alloca [8 x i64], align 8
  call void @llvm.va_start(ptr %ap)
  %v = load i64, ptr @g
  call void @llvm.va_end(ptr %ap)
  ret i64 %v
}
define i64 @main() {
  %r = call i64 @f(i64 1, i64 2)
  %ok = icmp eq i64 %r, 42
  br i1 %ok, label %pass, label %fail
pass: ret i64 0
fail: ret i64 1
}
EOF
echo "== 6.3 global load after va_start (none) =="
run_both $TMP/vastart.ll vastart 'mode_none=[1-9]'


# ---- Stage 4d directed multi-lane tests ----
# Wide DAG: four independent chains fork/join; partition must split
# across lanes with remote reads, checker clean, Sail exit 0
# allocated (lanes 2 and 4), single-lane, and baseline.
python3 - "$TMP/wide.ll" <<'PYGEN'
import sys
lines = ['target triple = "dagger64-unknown-elf"',
         'define i64 @f(i64 %a, i64 %b, i64 %c, i64 %d) {']
tails = []
for ci, arg in enumerate(['%a', '%b', '%c', '%d']):
    prev = arg
    for i in range(14):
        name = f'%x{ci}_{i}'
        op = ['add', 'xor', 'mul', 'sub'][i % 4]
        lines.append(f'  {name} = {op} i64 {prev}, {i + ci + 1}')
        prev = name
    tails.append(prev)
lines.append(f'  %s0 = add i64 {tails[0]}, {tails[1]}')
lines.append(f'  %s1 = add i64 {tails[2]}, {tails[3]}')
lines.append('  %r = add i64 %s0, %s1')
lines.append('  ret i64 %r')
lines.append('}')
def wrap(v):
    v &= (1 << 64) - 1
    return v - (1 << 64) if v >= (1 << 63) else v
vals = []
for ci, seed in enumerate([3, 5, 7, 11]):
    v = seed
    for i in range(14):
        k = i + ci + 1
        v = wrap([v + k, v ^ k, v * k, v - k][i % 4])
    vals.append(v)
expected = wrap(wrap(vals[0] + vals[1]) + wrap(vals[2] + vals[3]))
lines += ['define i64 @main() {',
          '  %r = call i64 @f(i64 3, i64 5, i64 7, i64 11)',
          f'  %ok = icmp eq i64 %r, {expected}',
          '  br i1 %ok, label %pass, label %fail',
          'pass:', '  ret i64 0', 'fail:', '  ret i64 1', '}']
open(sys.argv[1], 'w').write('\n'.join(lines) + '\n')
PYGEN
echo "== 4d wide DAG multi-lane (fork/join, remote read) =="
run_both $TMP/wide.ll wide 'segments_multi=[1-9].*remote_reads=[1-9]'
echo "== 4d wide DAG lanes=4 / lanes=1 / +lanes1 cap =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-lanes=4 \
  -mattr=+lanes4 -dagger-alloc-stats -filetype=obj $TMP/wide.ll \
  -o $TMP/wide4.o 2> $TMP/wide4.stats
grep -Eq 'segments_multi=[1-9]' $TMP/wide4.stats && \
grep -Eq 'checker_failed=0' $TMP/wide4.stats || {
  echo "FAIL: lanes=4 signature"; exit 1; }
run_elf $TMP/wide4.o wide-lanes4
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-lanes=1 \
  -dagger-alloc-stats -filetype=obj $TMP/wide.ll \
  -o $TMP/wide1.o 2> $TMP/wide1.stats
grep -Eq 'segments_multi=0' $TMP/wide1.stats && \
grep -Eq 'remote_reads=0' $TMP/wide1.stats || {
  echo "FAIL: lanes=1 not single-lane"; exit 1; }
run_elf $TMP/wide1.o wide-lanes1
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -mattr=+lanes1 \
  -dagger-alloc-stats -filetype=obj $TMP/wide.ll \
  -o $TMP/widecap.o 2> $TMP/widecap.stats
grep -Eq 'segments_multi=0' $TMP/widecap.stats || {
  echo "FAIL: +lanes1 does not cap allocator lanes"; exit 1; }
run_elf $TMP/widecap.o wide-lanes1-cap

# Import-once: one value read three times by a consumer subtree on
# another lane imports once instead of repeated remote reads.
python3 - "$TMP/import.ll" <<'PYGEN'
import sys
lines = ['target triple = "dagger64-unknown-elf"',
         'define i64 @f(i64 %a, i64 %b) {']
prev = '%a'
for i in range(10):
    lines.append(f'  %x{i} = add i64 {prev}, {i+1}')
    prev = f'%x{i}'
x = prev
tails = []
for ci in range(2):
    prev = '%b'
    for i in range(12):
        name = f'%y{ci}_{i}'
        src = x if i % 4 == 3 else prev
        lines.append(f'  {name} = add i64 {src}, {prev}')
        prev = name
    tails.append(prev)
lines.append(f'  %r = add i64 {tails[0]}, {tails[1]}')
lines += ['  ret i64 %r', '}']
def wrap(v):
    v &= (1 << 64) - 1
    return v - (1 << 64) if v >= (1 << 63) else v
xv = 3 + sum(range(1, 11))
tails = []
for ci in range(2):
    prev = 5
    for i in range(12):
        src = xv if i % 4 == 3 else prev
        prev = wrap(src + prev)
    tails.append(prev)
expected = wrap(tails[0] + tails[1])
lines += ['define i64 @main() {',
          '  %r = call i64 @f(i64 3, i64 5)',
          f'  %ok = icmp eq i64 %r, {expected}',
          '  br i1 %ok, label %pass, label %fail',
          'pass:', '  ret i64 0', 'fail:', '  ret i64 1', '}']
open(sys.argv[1], 'w').write('\n'.join(lines) + '\n')
PYGEN
echo "== 4d import-once relaying =="
run_both $TMP/import.ll import 'segments_multi=[1-9].*imports=[1-9]'

echo "== 4d checker corruption: lane =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs \
  -dagger-alloc-corrupt=lane -dagger-alloc-stats \
  -filetype=obj $TMP/wide.ll -o $TMP/corrupt4.o \
  2> $TMP/corrupt4.stats
cat $TMP/corrupt4.stats
grep -Eq 'checker_rejected=[1-9]' $TMP/corrupt4.stats || {
  echo "FAIL: lane corruption not rejected"; exit 1; }
run_elf $TMP/corrupt4.o corrupt-lane



# Capture-slot shift regression (2026-12-22): mailbox captures read
# fixed hand-0 distances, so a lane-0 hand-0 export (cross-lane
# value produced on lane 0) scheduled before a pending capture
# shifts its argument slot. Clean-room table-load chain: two
# rounds of byte-indexed u16 table lookup chained through the
# second argument, plus independent wide chains forcing a
# multi-lane segment with hand-0 exports. The checker must also
# reject a deliberately capture-shifted segment (corrupt=capture),
# falling back to a correct execution.
python3 - "$TMP/capturetab.ll" <<'PYGEN'
import sys
tab = [((i * 0x9e37 + 0x1234) & 0xffff) for i in range(256)]
def step(nv, crc):
    crc = tab[((crc >> 8) ^ (nv & 0xff)) & 0xff] ^ ((crc << 8) & 0xffff)
    crc = tab[((crc >> 8) ^ ((nv >> 8) & 0xff)) & 0xff] ^ ((crc << 8) & 0xffff)
    return crc
crc = 0
for v in [0, 0, 0x66, 666]:
    crc = step(v, crc)
lines = ['target triple = "dagger64-unknown-elf"',
         '@tab = private unnamed_addr constant [256 x i16] [' +
         ', '.join(f'i16 {x}' for x in tab) + ']',
         'define i64 @step(i64 %nv, i64 %crc) {']
for i in range(6):
    lines.append(f'  %k{i} = add i64 %nv, {0x123456789 + i * 0x1111111}')
    lines.append(f'  %x{i} = mul i64 %k{i}, {3 + i * 2}')
    lines.append(f'  %y{i} = xor i64 %x{i}, {0x5a5a5a5a + i}')
    lines.append(f'  %z{i} = add i64 %y{i}, %x{i}')
lines += [
    '  %c1 = lshr i64 %crc, 8', '  %n1 = and i64 %nv, 255',
    '  %i1 = xor i64 %c1, %n1', '  %i1m = and i64 %i1, 255',
    '  %p1 = getelementptr [256 x i16], ptr @tab, i64 0, i64 %i1m',
    '  %t1 = load i16, ptr %p1', '  %t1z = zext i16 %t1 to i64',
    '  %s1 = shl i64 %crc, 8', '  %crc1 = xor i64 %t1z, %s1',
    '  %crc1m = and i64 %crc1, 65535',
    '  %c2 = lshr i64 %crc1m, 8', '  %n2 = lshr i64 %nv, 8',
    '  %n2m = and i64 %n2, 255', '  %i2 = xor i64 %c2, %n2m',
    '  %i2m = and i64 %i2, 255',
    '  %p2 = getelementptr [256 x i16], ptr @tab, i64 0, i64 %i2m',
    '  %t2 = load i16, ptr %p2', '  %t2z = zext i16 %t2 to i64',
    '  %s2 = shl i64 %crc1m, 8', '  %crc2 = xor i64 %t2z, %s2',
    '  %crc2m = and i64 %crc2, 65535',
    '  %f0 = xor i64 %z0, %z1']
for i in range(2, 6):
    lines.append(f'  %f{i-1} = xor i64 %f{i-2}, %z{i}')
lines += ['  %fmask = and i64 %f4, 0', '  %r = xor i64 %crc2m, %fmask',
          '  ret i64 %r', '}',
          'define i64 @main() {',
          '  %a = call i64 @step(i64 0, i64 0)',
          '  %b = call i64 @step(i64 0, i64 %a)',
          '  %c = call i64 @step(i64 102, i64 %b)',
          '  %d = call i64 @step(i64 666, i64 %c)',
          f'  %ok = icmp eq i64 %d, {crc}',
          '  br i1 %ok, label %pass, label %fail',
          'pass:', '  ret i64 0', 'fail:', '  ret i64 1', '}']
open(sys.argv[1], 'w').write('\n'.join(lines) + '\n')
PYGEN
echo "== capture-slot shift regression (table-load chain, 2 lanes) =="
run_both $TMP/capturetab.ll capturetab \
  'captures=[1-9].*segments_multi=[1-9].*hand0_exports=[1-9]'
echo "== checker corruption: capture =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs \
  -dagger-alloc-corrupt=capture -dagger-alloc-stats \
  -filetype=obj $TMP/capturetab.ll -o $TMP/corrupt5.o \
  2> $TMP/corrupt5.stats
cat $TMP/corrupt5.stats
grep -Eq 'checker_rejected=[1-9]' $TMP/corrupt5.stats || {
  echo "FAIL: capture corruption not rejected"; exit 1; }
run_elf $TMP/corrupt5.o corrupt-capture

# ---- Stage 4e directed prefetch-stream tests ----
# Each test: allocated compile with stats + verifier, mechanism
# stats signature, assembly shape grep, Sail run under
# DAGGER_CHECK_CONTRACT=1 (checked trigger validity / granularity
# latching / pfsp discipline), baseline and streams-off runs.
run_stream() {
  # $1 = .ll file, $2 = label, $3 = stats pattern, $4 = asm pattern
  run_both "$1" "$2" "$3"
  $BIN/llc -mtriple=$TRIPLE -verify-machineinstrs "$1" \
    -o $TMP/stream.s
  grep -Eq "$4" $TMP/stream.s || {
    echo "FAIL: $2 asm shape not found: $4"; cat $TMP/stream.s; exit 1; }
  $BIN/llc -mtriple=$TRIPLE -verify-machineinstrs \
    -dagger-alloc-streams=off -filetype=obj "$1" \
    -o $TMP/stream-off.o
  run_elf $TMP/stream-off.o "$2-streams-off"
}

cat > $TMP/stream-single.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [64 x i32] zeroinitializer
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %p = getelementptr [64 x i32], ptr @a, i64 0, i64 %i
  %v = load i32, ptr %p
  %vz = zext i32 %v to i64
  %sumnext = add i64 %sum, %vz
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 64
  br i1 %done, label %exit, label %loop
exit:
  %ok = icmp eq i64 %sumnext, 0
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e affine single stream (PFCONF) =="
run_stream $TMP/stream-single.ll stream-single \
  'stream_regions=1 .*stream_triggers=1 .*stream_pfconf=1' \
  'pfconf .*form=0, stride=4, count=64'
grep -Eq 'ldop.*\[stream=1\]' $TMP/stream.s || {
  echo "FAIL: trigger stream field"; exit 1; }
grep -Eq '^pop 1' $TMP/stream.s || { echo "FAIL: pop"; exit 1; }

cat > $TMP/stream-ldesc.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [192 x i64] zeroinitializer
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %p0 = getelementptr [192 x i64], ptr @a, i64 0, i64 %i
  %v0 = load i64, ptr %p0
  %i1 = add i64 %i, 64
  %p1 = getelementptr [192 x i64], ptr @a, i64 0, i64 %i1
  %v1 = load i64, ptr %p1
  %i2 = add i64 %i, 128
  %p2 = getelementptr [192 x i64], ptr @a, i64 0, i64 %i2
  %v2 = load i64, ptr %p2
  %s1 = add i64 %sum, %v0
  %s2 = add i64 %s1, %v1
  %sumnext = add i64 %s2, %v2
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 64
  br i1 %done, label %exit, label %loop
exit:
  %ok = icmp eq i64 %sumnext, 0
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e multi-stream region (LDESC) =="
run_stream $TMP/stream-ldesc.ll stream-ldesc \
  'stream_regions=1 .*streams=3 .*stream_ldesc=1' \
  'ldesc'
grep -Eq '\.pfdesc' $TMP/stream.s || {
  echo "FAIL: ldesc templates"; exit 1; }

cat > $TMP/stream-sparse.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [128 x i64] zeroinitializer
@b = global [64 x i64] zeroinitializer
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %p0 = getelementptr [128 x i64], ptr @a, i64 0, i64 %i
  %v0 = load i64, ptr %p0
  %i1 = add i64 %i, 64
  %p1 = getelementptr [128 x i64], ptr @a, i64 0, i64 %i1
  %v1 = load i64, ptr %p1
  %p2 = getelementptr [64 x i64], ptr @b, i64 0, i64 %i
  %v2 = load i64, ptr %p2
  %s1 = add i64 %sum, %v0
  %s2 = add i64 %s1, %v1
  %sumnext = add i64 %s2, %v2
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 64
  br i1 %done, label %exit, label %loop
exit:
  %ok = icmp eq i64 %sumnext, 0
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e sparse LDESC slot (PFCONF-filled) =="
run_stream $TMP/stream-sparse.ll stream-sparse \
  'stream_ldesc=1 .*stream_pfconf=1 .*stream_sparse=1' \
  'ldesc'

cat > $TMP/stream-nested.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [32 x i64] zeroinitializer
@b = global [32 x i64] zeroinitializer
define i64 @main() {
entry:
  br label %outer
outer:
  %i = phi i64 [0, %entry], [%inext, %outer.latch]
  %sum = phi i64 [0, %entry], [%sumout, %outer.latch]
  br label %inner
inner:
  %j = phi i64 [0, %outer], [%jnext, %inner]
  %sumin = phi i64 [%sum, %outer], [%sumnext, %inner]
  %pa = getelementptr [32 x i64], ptr @a, i64 0, i64 %i
  %va = load i64, ptr %pa
  %pb = getelementptr [32 x i64], ptr @b, i64 0, i64 %j
  %vb = load i64, ptr %pb
  %s1 = add i64 %sumin, %va
  %sumnext = add i64 %s1, %vb
  %jnext = add i64 %j, 1
  %jdone = icmp eq i64 %jnext, 32
  br i1 %jdone, label %outer.latch, label %inner
outer.latch:
  %sumout = phi i64 [%sumnext, %inner]
  %inext = add i64 %i, 1
  %idone = icmp eq i64 %inext, 32
  br i1 %idone, label %exit, label %outer
exit:
  %ok = icmp eq i64 %sumout, 0
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e nested regions (renumbered outer trigger) =="
run_stream $TMP/stream-nested.ll stream-nested \
  'stream_regions=2 .*stream_triggers=2' \
  'ldop.*\[stream=2\]'

cat > $TMP/stream-2d.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [32 x [32 x i32]] zeroinitializer
define i64 @main() {
entry:
  br label %outer
outer:
  %i = phi i64 [0, %entry], [%inext, %outer.latch]
  %sum = phi i64 [0, %entry], [%sumout, %outer.latch]
  br label %inner
inner:
  %j = phi i64 [0, %outer], [%jnext, %inner]
  %sumin = phi i64 [%sum, %outer], [%sumnext, %inner]
  %p = getelementptr [32 x [32 x i32]], ptr @a, i64 0, i64 %i, i64 %j
  %v = load i32, ptr %p
  %vz = zext i32 %v to i64
  %sumnext = add i64 %sumin, %vz
  %jnext = add i64 %j, 1
  %jdone = icmp eq i64 %jnext, 32
  br i1 %jdone, label %outer.latch, label %inner
outer.latch:
  %sumout = phi i64 [%sumnext, %inner]
  %inext = add i64 %i, 1
  %idone = icmp eq i64 %inext, 32
  br i1 %idone, label %exit, label %outer
exit:
  %ok = icmp eq i64 %sumout, 0
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e 2D tiled stream =="
run_stream $TMP/stream-2d.ll stream-2d \
  'stream_regions=1 .*stream_triggers=1' \
  'form=1'

cat > $TMP/stream-call.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [64 x i64] zeroinitializer
define i64 @sink(i64 %x) {
  %r = add i64 %x, 1
  ret i64 %r
}
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %p = getelementptr [64 x i64], ptr @a, i64 0, i64 %i
  %v = load i64, ptr %p
  %c = call i64 @sink(i64 %v)
  %sumnext = add i64 %sum, %c
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 64
  br i1 %done, label %exit, label %loop
exit:
  %ok = icmp eq i64 %sumnext, 64
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e call inside stream region (pfsp preserved) =="
run_stream $TMP/stream-call.ll stream-call \
  'stream_regions=1 .*stream_triggers=1' \
  'pfconf'

cat > $TMP/stream-kind3.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@g = global i64 41
define i64 @g0() {
  ret i64 1
}
define i64 @f(ptr %p) {
  %c = call i64 @g0()
  %v = load i64, ptr %p
  %r = add i64 %v, %c
  ret i64 %r
}
define i64 @main() {
  %r = call i64 @f(ptr @g)
  %ok = icmp eq i64 %r, 42
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e kind=3 one-off prefetch =="
run_stream $TMP/stream-kind3.ll stream-kind3 \
  'stream_kind3=[1-9]' \
  'ldop\.[a-z]+\.pf\.none'

# Restraint: short trip, unknown trip, volatile, non-affine.
sed 's/eq i64 %inext, 64/eq i64 %inext, 8/' \
  $TMP/stream-single.ll > $TMP/stream-short.ll
echo "== 4e restraint: short trip =="
run_both $TMP/stream-short.ll stream-short \
  'stream_regions=0 .*stream_decline_short_trip=[1-9]'

cat > $TMP/stream-unknown.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [64 x i64] zeroinitializer
define i64 @f(ptr %a, i64 %n) {
entry:
  %nz = icmp eq i64 %n, 0
  br i1 %nz, label %exit0, label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %p = getelementptr i64, ptr %a, i64 %i
  %v = load i64, ptr %p
  %sumnext = add i64 %sum, %v
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, %n
  br i1 %done, label %exit, label %loop
exit:
  ret i64 %sumnext
exit0:
  ret i64 0
}
define i64 @main() {
  %r = call i64 @f(ptr @a, i64 64)
  ret i64 %r
}
EOF
run_both $TMP/stream-unknown.ll stream-unknown \
  'stream_regions=0 .*stream_decline_unknown_trip=[1-9]'

cat > $TMP/stream-unknown.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [64 x i64] zeroinitializer
define i64 @f(ptr %a, i64 %n) {
entry:
  %nz = icmp eq i64 %n, 0
  br i1 %nz, label %exit0, label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %p = getelementptr i64, ptr %a, i64 %i
  %v = load i64, ptr %p
  %sumnext = add i64 %sum, %v
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, %n
  br i1 %done, label %exit, label %loop
exit:
  ret i64 %sumnext
exit0:
  ret i64 0
}
define i64 @main() {
  %r = call i64 @f(ptr @a, i64 64)
  ret i64 %r
}
EOF
echo "== 4e restraint: unknown trip =="
run_both $TMP/stream-unknown.ll stream-unknown \
  'stream_regions=0 .*stream_decline_unknown_trip=[1-9]'

sed 's/%v = load i32, ptr %p/%v = load volatile i32, ptr %p/' \
  $TMP/stream-single.ll > $TMP/stream-volatile.ll
echo "== 4e restraint: volatile =="
run_both $TMP/stream-volatile.ll stream-volatile \
  'stream_regions=0 .*stream_decline_volatile=[1-9]'

cat > $TMP/stream-nonaffine.ll <<'EOF'
target triple = "dagger64-unknown-elf"
@a = global [64 x i64] zeroinitializer
define i64 @main() {
entry:
  br label %loop
loop:
  %i = phi i64 [0, %entry], [%inext, %loop]
  %sum = phi i64 [0, %entry], [%sumnext, %loop]
  %m = and i64 %sum, 63
  %p = getelementptr [64 x i64], ptr @a, i64 0, i64 %m
  %v = load i64, ptr %p
  %sumnext = add i64 %sum, %v
  %inext = add i64 %i, 1
  %done = icmp eq i64 %inext, 64
  br i1 %done, label %exit, label %loop
exit:
  %ok = icmp eq i64 %sumnext, 0
  br i1 %ok, label %pass, label %fail
pass:
  ret i64 0
fail:
  ret i64 1
}
EOF
echo "== 4e restraint: non-affine =="
run_both $TMP/stream-nonaffine.ll stream-nonaffine \
  'stream_decline_nonaffine=[1-9]'

echo "== 4e checker corruption: stream =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs \
  -dagger-alloc-corrupt=stream -dagger-alloc-stats \
  -filetype=obj $TMP/stream-single.ll -o $TMP/corrupt6.o \
  2> $TMP/corrupt6.stats
cat $TMP/corrupt6.stats
grep -Eq 'checker_rejected=[1-9]' $TMP/corrupt6.stats || {
  echo "FAIL: stream corruption not rejected"; exit 1; }
grep -Eq 'stream_fallback=[1-9]' $TMP/corrupt6.stats || {
  echo "FAIL: stream fallback not taken"; exit 1; }
run_elf $TMP/corrupt6.o corrupt-stream

# ---- Section 16 fiber-cliff regression ----
# Clean-room shape of the section 15.2 cliff: a segment with many
# singleton rematerialisable constant exports live-out to the next
# block. At fibers=16 the old colour hold (live-out tail holds its
# colour to segment end) inflated demand past the budget, the
# checker failed on false-chain reuse, and the whole block fell
# back to memory-home. Assert: no checker failure, no block
# fallback at fibers=16 (experimental limits), and correct exit
# under the current encoding.
python3 - "$TMP/singleton-exports.ll" <<'PYGEN'
import sys
# Singleton exports that survive folding: argument-offset
# adds (plain constants fold in GISel; ptrtoint of globals
# hits a pre-existing allocator miscompile, section 16.4).
n = 24
lines = ['target triple = "dagger64-unknown-elf"',
         'define i64 @f(i64 %x) {', 'entry:']
for i in range(n):
    lines.append(f'  %c{i} = add i64 %x, {1000 + i * 37}')
lines.append('  br label %use')
lines.append('use:')
lines.append('  %s0 = add i64 %c0, %c1')
for i in range(2, n):
    lines.append(f'  %s{i-1} = add i64 %s{i-2}, %c{i}')
lines.append(f'  ret i64 %s{n-2}')
lines.append('}')
expected = sum(1000 + i * 37 for i in range(n))
lines.append('define i64 @main() {')
lines.append('  %r = call i64 @f(i64 0)')
lines.append(f'  %ok = icmp eq i64 %r, {expected}')
lines.append('  br i1 %ok, label %pass, label %fail')
lines.append('pass:')
lines.append('  ret i64 0')
lines.append('fail:')
lines.append('  ret i64 1')
lines.append('}')
open(sys.argv[1], 'w').write('\n'.join(lines) + '\n')
PYGEN
echo "== section16 singleton exports at fibers=16 =="
$BIN/llc -mtriple=$TRIPLE -verify-machineinstrs -dagger-alloc-stats \
  -dagger-exp -dagger-exp-limits=fibers=16 \
  -filetype=obj $TMP/singleton-exports.ll \
  -o $TMP/singleton-exp.o 2> $TMP/singleton.stats
cat $TMP/singleton.stats
grep -Eq 'checker_failed=0' $TMP/singleton.stats || {
  echo "FAIL: checker failure in singleton-exports test"; exit 1; }
grep -Eq 'block_fallback=0' $TMP/singleton.stats || {
  echo "FAIL: whole-block fallback at fibers=16 (section 15.2 cliff)"
  exit 1; }
run_both $TMP/singleton-exports.ll singleton-exports 'segments=[1-9]'

echo "ALL ALLOC TESTS PASS"
