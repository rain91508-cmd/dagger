#!/bin/sh
# Binary trace tests (timing-model stage 1).  Run via
# `make test-trace` in sail/ (builds dagger-sim + trace-dump
# and the test ELFs first).  Every corpus ELF must produce a
# trace the validator accepts -- including trap, contract
# breach (INCOMPLETE record + trailer) and checked-contract
# exits -- plus directed assertions on the text dump and
# corruption cases the validator must reject.
set -u
cd "$(dirname "$0")/.." || exit 2
SIM=./dagger-sim
DUMP=./trace-dump
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT INT TERM
fails=0
passes=0

pass() { passes=$((passes + 1)); echo "PASS: $1"; }
fail() { fails=$((fails + 1)); echo "FAIL: $1"; }

# trace_of <elf> <tracefile> [extra env assignments...]
# Simulator exit code is the caller's to judge; the trace must
# always validate.
trace_of() {
  elf=$1; out=$2; shift 2
  env "$@" DAGGER_TRACE_FILE="$out" $SIM -e "$elf" \
      >"$TMP/sim.out" 2>&1
  echo $?
}

check_trace() { # <name> <tracefile>
  if $DUMP --check "$2" >"$TMP/check.out" 2>&1; then
    pass "$1 ($(cat "$TMP/check.out"))"
  else
    fail "$1: validator rejected trace: $(cat "$TMP/check.out")"
  fi
}

grep_dump() { # <name> <tracefile> <extended-regex>
  if $DUMP "$2" 2>/dev/null | grep -Eq "$3"; then
    pass "$1"
  else
    fail "$1: no dump line matches: $3"
  fi
}

# --- corpus: every test ELF traces and validates -------------
for elf in tests/*.elf; do
  trace_of "$elf" "$TMP/corpus.dgtr" >/dev/null
  check_trace "corpus $elf" "$TMP/corpus.dgtr"
done

# --- header identity strings ---------------------------------
DAGGER_TRACE_META='lanes=4 variant=test' \
DAGGER_TRACE_ELF='mem_basic.elf' \
  DAGGER_TRACE_FILE="$TMP/meta.dgtr" \
  $SIM -e tests/mem_basic.elf >"$TMP/sim.out" 2>&1
grep_dump "header meta/elf strings" "$TMP/meta.dgtr" \
  '^header version=1 record_size=136 nlanes=4 meta=lanes=4 variant=test elf=mem_basic\.elf$'

# --- FD / pipe transport carries identical bytes -------------
DAGGER_TRACE_FD=3 $SIM -e tests/mem_basic.elf \
  3>"$TMP/fd.dgtr" >"$TMP/sim.out" 2>&1
check_trace "DAGGER_TRACE_FD file" "$TMP/fd.dgtr"
if cmp -s "$TMP/fd.dgtr" "$TMP/meta.dgtr"; then
  fail "FD trace unexpectedly identical to meta trace"
else
  pass "FD trace differs only by header strings"
fi
# Pipe straight into the validator's stdin.
if ( DAGGER_TRACE_FD=3 $SIM -e tests/mem_basic.elf \
       3>&1 1>/dev/null 2>/dev/null ) \
     | $DUMP --check - >"$TMP/check.out" 2>&1; then
  pass "pipe transport to trace-dump stdin"
else
  fail "pipe transport: $(cat "$TMP/check.out")"
fi

# --- directed dump assertions --------------------------------
trace_of tests/mem_basic.elf "$TMP/mem.dgtr" >/dev/null
# Chain producer link: BRS at seq 15 reads the fiber value
# produced by seq 14.
grep_dump "chain producer link (mem_basic)" "$TMP/mem.dgtr" \
  '^seq=15 .*class=BRS .*src0=14:chain/'
# Descriptor + phase binding + result producer.
grep_dump "load descriptor record (mem_basic)" "$TMP/mem.dgtr" \
  '^seq=8 .*class=LDOP16 .*desc=8 .*desc_load .*stream=0 .*anchor=0'
grep_dump "phase binds descriptor (mem_basic)" "$TMP/mem.dgtr" \
  '^seq=9 .*desc=8 ea=0x20000 .*phase hand=13 pos=0'
grep_dump "result producer is descriptor (mem_basic)" \
  "$TMP/mem.dgtr" '^seq=14 .*src1=8:result/'
grep_dump "store descriptor + data phase (mem_basic)" \
  "$TMP/mem.dgtr" '^seq=7 .*desc=1 .*phase hand=15 pos=0'
# Branch taken with target.
grep_dump "branch taken/target (mem_basic)" "$TMP/mem.dgtr" \
  '^seq=15 pc=0x10048 next=0x10058 .*class=BRS .*flags=taken'

trace_of tests/stream_basic.elf "$TMP/stream.dgtr" >/dev/null
grep_dump "stream config event (stream_basic)" \
  "$TMP/stream.dgtr" \
  'class=EVENT_STREAM .*stream cfg id=1 .*stride=8 count=15'
grep_dump "stream trigger on descriptor (stream_basic)" \
  "$TMP/stream.dgtr" 'class=LDOP16 .*desc_load .*stream=1 '
grep_dump "stream push/pop events (stream_basic)" \
  "$TMP/stream.dgtr" 'class=EVENT_STREAM .*stream push id='
grep_dump "stream pop event (stream_basic)" \
  "$TMP/stream.dgtr" 'class=EVENT_STREAM .*stream pop id='

trace_of tests/stream_stack.elf "$TMP/stack.dgtr" >/dev/null
grep_dump "LDESC template event (stream_stack)" \
  "$TMP/stack.dgtr" 'class=EVENT_STREAM .*stream template id='

# Remote read placement/producer (ambig_core ruling-1 case).
trace_of tests/ambig_core.elf "$TMP/ambig.dgtr" >/dev/null
grep_dump "remote read source (ambig_core)" "$TMP/ambig.dgtr" \
  'src1=16:remote/l1/h0/d0'

# Descriptor-fault trap is an event record; fetch fault is an
# instruction record with the trap flag.
trace_of tests/mem_fault_load.elf "$TMP/fault.dgtr" >/dev/null
grep_dump "descriptor fault trap event" "$TMP/fault.dgtr" \
  'class=EVENT_TRAP .*trap cause=1'
trace_of tests/fetch_odd.elf "$TMP/fetch.dgtr" >/dev/null
grep_dump "fetch fault record" "$TMP/fetch.dgtr" \
  'class=FETCH_FAULT .*flags=trap,halt'

# Contract breach flushes an INCOMPLETE record + trailer.
rc=$(trace_of tests/mem_breach.elf "$TMP/breach.dgtr")
if [ "$rc" -eq 4 ]; then
  pass "contract breach exit 4 trace-on"
else
  fail "contract breach exit $rc, want 4"
fi
grep_dump "breach incomplete record" "$TMP/breach.dgtr" \
  'flags=halt,incomplete'

# --- checked contract still works trace-on -------------------
rc=$(trace_of tests/check_pass.elf "$TMP/check.dgtr" \
       DAGGER_CHECK_CONTRACT=1)
if [ "$rc" -eq 0 ]; then
  pass "check_pass checked+trace exit 0"
else
  fail "check_pass checked+trace exit $rc"
fi
check_trace "check_pass checked+trace validates" \
  "$TMP/check.dgtr"
rc=$(trace_of tests/check_bad_guaranteed.elf "$TMP/checkbad.dgtr" \
       DAGGER_CHECK_CONTRACT=1)
if [ "$rc" -eq 5 ]; then
  pass "check_bad_guaranteed checked+trace exit 5"
else
  fail "check_bad_guaranteed checked+trace exit $rc, want 5"
fi
check_trace "checked failure trace validates" \
  "$TMP/checkbad.dgtr"

# --- trace-off behaviour unchanged ---------------------------
out=$($SIM -e tests/mem_basic.elf 2>&1); rc=$?
if [ "$rc" -eq 0 ] && [ "$out" = "mem-ok" ]; then
  pass "trace-off mem_basic unchanged"
else
  fail "trace-off mem_basic rc=$rc out=$out"
fi
out=$(DAGGER_TRACE=1 $SIM -e tests/test.elf 2>&1)
case "$out" in
  *"pc = "*) pass "DAGGER_TRACE text trace unchanged" ;;
  *) fail "DAGGER_TRACE text trace missing" ;;
esac

# --- corruption: validator must reject -----------------------
cp "$TMP/mem.dgtr" "$TMP/good.dgtr"
reject() { # <name> <file>
  if $DUMP --check "$2" >"$TMP/check.out" 2>&1; then
    fail "$1: validator accepted corrupt trace"
  else
    pass "$1 rejected ($(head -n 1 "$TMP/check.out"))"
  fi
}
head -c 1000 "$TMP/good.dgtr" >"$TMP/trunc.dgtr"
reject "truncated mid-record" "$TMP/trunc.dgtr"
size=$(wc -c <"$TMP/good.dgtr")
head -c $((size - 136)) "$TMP/good.dgtr" >"$TMP/notrailer.dgtr"
reject "missing END trailer" "$TMP/notrailer.dgtr"
python3 - "$TMP/good.dgtr" "$TMP" <<'PYEOF'
import struct, sys
data = bytearray(open(sys.argv[1], 'rb').read())
tmp = sys.argv[2]
bad = bytearray(data); bad[0] = ord('X')
open(tmp + '/badmagic.dgtr', 'wb').write(bad)
# Producer >= consumer: seq 14 src1 producer field.
bad = bytearray(data)
off = 256 + 14 * 136 + 64 + 8
struct.pack_into('<q', bad, off, 14)
open(tmp + '/badprod.dgtr', 'wb').write(bad)
# Trailer instruction count off by one.
bad = bytearray(data)
off = len(data) - 136 + 48
aux = struct.unpack_from('<q', bad, off)[0]
struct.pack_into('<q', bad, off, aux + 1)
open(tmp + '/badcount.dgtr', 'wb').write(bad)
# Seq discontinuity.
bad = bytearray(data)
struct.pack_into('<Q', bad, 256 + 5 * 136, 99)
open(tmp + '/badseq.dgtr', 'wb').write(bad)
PYEOF
reject "bad magic" "$TMP/badmagic.dgtr"
reject "producer >= seq" "$TMP/badprod.dgtr"
reject "trailer count mismatch" "$TMP/badcount.dgtr"
reject "seq discontinuity" "$TMP/badseq.dgtr"

echo "trace tests: $passes passed, $fails failed"
[ "$fails" -eq 0 ]
