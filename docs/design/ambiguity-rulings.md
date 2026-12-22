# Ambiguity rulings — Sail-model review surface

Status: ruled 2026-12-22 under the user's instruction to use best
judgement, evaluate alternatives, and record the final choice versus
the verdict for review. These entries close the ambiguity list that
accumulated while building the Sail model (`sail/README.md` items
1–20; item 9 was already resolved from the encoding text). They are
subordinate to the O1–O17 rulings and the descriptor-stack design:
where an entry says **pinned**, the architectural choice is also
written into `isa-encoding.md` (and `isa-outline.md` where it
restates the point); where it says **platform**, it is a simulator
convention recorded in `sail/README.md`, not ISA; where it says
**deferred**, the v1 position is explicit and the reopening
condition is named. The Sail model is aligned to every entry; no
`AMBIGUITY` markers remain for ruled items.

Ruling 21 was added 2026-12-22 during the RR48/RI48/M/BR.CMP/
CALL.X execute completion, under the same instruction.
Rulings 22–23 were added 2026-12-22 during the FP48/RR3
execute completion, under the same instruction.

Judgement criteria, in order: consistency with the ruled design
(O1–O17, descriptor stack, checkpoint-or-commit); soundness
(contract violations detectable or harmless); compiler/hardware
cost; reversibility.

## Summary

| # | Question | Choice | Status |
|---|---|---|---|
| 1 | Remote-read anchor | Bind absolute slot at dispatch/program point; no fork snapshot state | pinned, user-confirmed 2026-12-22 |
| 2 | Null values | Zero (PAD13 result, PAD rotating slots) | pinned |
| 3 | Lane fields ≥ implemented lanes | Illegal-instruction trap; lane count is an implementation parameter 1–8 | pinned |
| 4 | FIBER destination payload | MBZ; nonzero illegal | pinned |
| 5 | Fiber-less source context | Cursor lane/fiber at the instruction's program point | pinned |
| 6 | Reset values | SP = LR = TLS = 0; counters/fiber regs zero | pinned |
| 7 | Fetch faults | New cause 6, tepc = tfaddr = faulting PC; odd PC faults | pinned |
| 8 | LDESC template validation | Validate at LDESC before state change; valid=0 templates ignored | pinned |
| 9 | PAD13 phase counting | Consumes no LDA phase ordinal | pinned (already resolved) |
| 10 | SPEC stack-adjust | Fiber register unchanged | pinned |
| 11 | Simulator conventions | Syscall numbers, halt codes, ELF e_machine as platform | platform |
| 12 | Fault predicate / alignment / cacheability | Platform memory map; unaligned allowed; cacheability from platform attributes | pinned + deferred map |
| 13 | Guaranteed naming before first store | Non-producer; all bytes from memory | pinned |
| 14 | Reuse predecessor across PAD | Skip PAD nulls; bind last real same-kind descriptor | pinned |
| 15 | Store-fault delivery completeness | Wait for both phases (complete entry) | pinned |
| 16 | Sequential readiness / squash | ISA stalls and squashes precisely; Sail breach flag is a model limitation | pinned ISA, deferred model |
| 17 | Chain-walk budget | Budget is microarchitectural; degradation must not change value | pinned, sizing deferred |
| 18 | FP load upper bits | Zero-fill | pinned |
| 19 | Window overflow | Allocation stalls (backpressure), never a trap/breach architecturally | pinned ISA, deferred model |
| 20 | Chain class mismatch | Compiler contract breach, undefined result; checked simulator flags | pinned |
| 21 | Operand read vs write order | All sources and the chain value read pre-instruction state; destination/link writes after | pinned |
| 22 | FP NaN results, tininess, conversion saturation | Canonical quiet NaN, no payload propagation; tininess after rounding; RISC-V saturation incl. NaN → maximum | pinned |
| 23 | FCVT.D.S high bits; FP select predicate | High 32 bits ignored; FSEL.C/RR3 SEL predicate is the bit pattern (nonzero incl. −0.0/NaN) | pinned |

## Entries

### 1. Remote-read anchor

**Choice: a remote operand binds at dispatch.** Distance counts
back from the producer lane's hand-0 write counter as of the
consuming instruction's program point; hardware binds the absolute
slot at dispatch and the scoreboard waits on that slot. There is no
per-fiber anchor snapshot state and no fork event in the ISA.

Alternatives: (a) read the producer's current counter at execute —
rejected: younger producer exports dispatched after the consumer
would shift the meaning of its distance, so the value would depend
on issue timing; (b) the design record's fork snapshot (capture
producer RP0 into the new fiber head, count from it) — rejected:
the encoding has no fork instruction, so the capture event is
undefined, and a fixed base makes producer exports after the fork
unnameable from that fiber (negative distance), breaking
producer–consumer streaming across lanes; (c) compiler-bounded skew
— rejected: it makes correctness a scheduling promise hardware
cannot check. Dispatch binding is the same positional discipline
already used for phase binding and stream-slot binding (§7.10),
costs one slot tag per remote operand at dispatch, and is exactly
what the sequential model already computes. Pinned in
isa-encoding.md §1.1/§9.3 and isa-outline.md; the model's unused
anchor registers are removed.

**User-confirmed 2026-12-22.** This ruling superseded the earlier
fork-snapshot ruling; the supersession was flagged for review and
the user confirmed dispatch binding ("absolute slot bound at
dispatch").

### 2. Null values

**Choice: zero.** A PAD13 null load result is 0; PAD-advanced
rotating hand slots (hands 0–12) read as 0.

Alternatives: undefined/stale shadow value (cheaper in hardware —
PAD writes nothing) and a poison value. Zero wins: branch+PAD
conditional loads (§7.5) select on the result, and a defined zero
makes the null path value-safe even before the select; determinism
matters for the formal model and for debugging; the hardware cost
is writing zero into slots PAD already mints. Poison would need a
tag bit everywhere for a case the compiler already handles.
Pinned in §7.6/§9.2 and the outline PAD section. Model unchanged.

### 3. Lane count

**Choice: lane count is an implementation parameter, 1–8.** Any
lane field (absolute fiber, SETF, remote operand lane) naming a
lane ≥ the implemented count is an illegal-instruction trap.

Alternatives: wrap/modulo (silently retargets code — unsound),
undefined (binaries become implementation-fragile), always 8
architectural lanes with some disabled (placement into a disabled
lane then needs a stall/undefined rule, worse than a trap).
Trapping is detectable, matches the reserved-encoding discipline,
and keeps small implementations legal. Portability is the
compiler/runtime's problem, as with any implementation parameter;
discovery (a lane-count CSR) is deferred until a runtime needs it —
reopen then. Pinned in §0/§1.1/§1.4/§10 and the outline (8 is the
encoding maximum, not a mandate). Model unchanged (parameter
default 4).

### 4. FIBER destination payload

**Choice: payload is MBZ in FIBER mode; nonzero is illegal.**

Alternatives: ignore nonzero (leaves a silent extension space whose
meaning future forms would have to fight), format-defined spare
(no format defines a use, so this is the same ambiguity deferred).
§0 already rules reserved bits MBZ; the payload has no defined use
in any current format, so the uniform rule applies. If a future
form needs the bits, it activates them by ruling, like every other
reserved field. Pinned in §1.3/§10 and the outline destination
table. **Model flip:** decode previously ignored the payload; it
now traps. Directed illegal test added.

### 5. Fiber-less source context

**Choice: the cursor lane/fiber at the instruction's program
point.** A local source operand in a fiber-less form (BR32
predicate, JMP48 target, SYS64 SETTLS/SETSP/SETLR source) reads in
the cursor's lane, and the `fib` special (hand 0, distance 30)
names the cursor's fiber. Fiber-bearing forms use their placement
fiber (delta forms: cursor + delta; BR.CMP included); absolute
forms use the named fiber. Remote operands are context-free.

Alternatives: lane 0/fiber 0 fixed (breaks the cursor discipline
that block prologues establish, and makes BR32 unable to test a
predicate published in the current lane without a SETF dance), or
illegal to name `fib`/local hands in fiber-less forms (removes
useful encodings for no soundness gain). Cursor context is what
"terminates the cursor's fiber" already implied for BR32/JMP48.
Pinned as a general rule in §0/§1.1. Model unchanged.

### 6. Reset values

**Choice: SP = LR = TLS = 0 at reset**, with hand write counters,
fiber registers, result/descriptor counters, and cursor zero
(joining the already-pinned frm/fflags/pfsp/pflimit/trap CSRs).
PC is the platform entry point.

Alternatives: undefined (runtime must set before any read — true in
practice, but undefined reset state poisons formal reasoning and
makes early-boot bugs nondeterministic), platform-defined stack
pointer (a boot convention, not ISA; the runtime owns stack setup
via SETSP). Zero is deterministic, detectable (a null SP faults on
first stack access under any sane memory map), and free. Pinned in
§7.9 reset paragraph and §9.2. Model unchanged.

### 7. Fetch faults

**Choice: new trap cause 6, instruction-fetch fault.** tepc =
tfaddr = the faulting PC. An odd PC faults before decode (all
instructions are 2-byte aligned, §0); a fetch from unmapped or
non-executable memory faults at the first faulting parcel. Cause 6
was the first reserved value; interrupts remain unallocated above
it.

Alternatives: fold into illegal instruction (cause 0) — rejected:
the handler response differs (page-in/protect vs bad encoding) and
tfaddr would be meaningless; fold into load fault (cause 1) —
rejected: no descriptor exists, tepc semantics differ. A dedicated
cause is the RISC-V-shaped answer and costs one table row. Pinned
in §7.11 cause table and the outline trap list. **Model flip:**
the model previously fetched odd PCs without trapping; it now
traps cause 6 (platform fault predicate: address 0, item 12).
Directed test added (jump to odd address, exit 128 + 6).

### 8. LDESC template validation

**Choice: validate templates at LDESC execution, before any state
change.** A template with valid = 1 and form ≥ 2 is an
illegal-instruction trap (cause 0, tepc = LDESC PC) and the whole
LDESC has no effect — no window shift, no template loaded (the
same atomicity as overflow, §7.10). A template with valid = 0 is a
sparse placeholder: all its other bits are ignored. Illegal-
encoding checks precede the overflow trap (decode legality before
execution effects, §9.1).

Alternatives: validate only the header and let bad forms configure
garbage descriptors (hint state, so "harmless" — but a reserved
form value silently accepted spends the extension space and hides
compiler bugs), or validate valid = 0 templates too (forces
assemblers to zero placeholders for no benefit). The chosen rule
keeps reserved forms reserved where they mean something and sparse
setup cheap. Pinned in §5.5/§7.10/§10 item 17. **Model flip:**
LDESC execute is still stubbed, but template validation now runs
first, so an illegal template traps instead of raising
not-implemented. Directed test added.

### 9. PAD13 phase counting

**Choice: a PAD13 null entry awaits no address phase and consumes
no LDA phase ordinal** (already resolved from §7.6 text; recorded
here for completeness). The alternative — consuming an ordinal —
would require a dummy phase write per equalisation pad, defeating
branch+PAD. Now stated explicitly in §7.6/§9.3. Model unchanged.

### 10. SPEC stack-adjust

**Choice: the fiber register is unchanged.** The stack-adjust
class (RI ADDI, SPEC/SP destination, src1 = `sp`) writes SP only,
like HAND mode writes a hand only; DUAL is the only mode that
writes fiber register plus something else.

Alternatives: also write the fiber register with the result
(DUAL-like) — rejected: it would clobber the chain value at every
stack adjustment, forcing the compiler to route around prologues,
for a value (new SP) already readable as the `sp` special. Pinned
in §7.2. Model unchanged.

### 11. Platform conventions

**Choice: simulator conventions stay platform, pinned in
sail/README.md, not ISA:** ECALL-with-no-handler syscall numbers
write = 64, exit = 93, unknown → −38 (ENOSYS) under the §7.12
transport; no-handler trap report with halt exit 128 + cause;
not-implemented exit 3, contract-breach exit 4, internal-error
exit 5, step limit; ELF `e_machine` = 0xF3 placeholder; trace via
`DAGGER_TRACE`. Syscall numbers are runtime-defined by the ABI
(O17), so the simulator choosing Linux/RISC-V numbers is a
convention a future runtime may replace without an ISA change.

### 12. Fault predicate, alignment, cacheability

**Choice: the memory map is platform-defined; alignment and
cacheability rules are architectural.** (a) Load/store/fetch
faults occur exactly where the platform memory map says an access
is unmapped or lacks permission; the ISA pins causes and tfaddr
(access base address for load/store, faulting PC for fetch), not
the map. (b) Unaligned accesses are allowed architecturally — no
alignment fault at any size; implementations may split them
(slow path) but must produce the byte-addressed result. (c)
Cacheability is a platform/page attribute; kind = 3 and stream
prefetches fill only from cacheable pages and drop silently
elsewhere (already pinned §7.5/§7.10). (d) An access crossing into
a faulting region faults as a whole; no partial store effect is
visible (descriptor fault delivery, §7.11 precision).

Alternatives: alignment faults (RISC-V-optional style) — rejected:
descriptor sizes plus byte reuse offsets make unaligned field
access a normal compiler output, and the LSQ byte-merge machinery
already handles arbitrary byte ranges; an ISA-pinned memory map —
rejected: user-mode-only core, map belongs to platform/OS, and
MMIO ordering is O5-deferred. **Deferred:** the concrete v1
platform map (simulator: only address 0 faults, everything else
cacheable RAM) and MMIO semantics; reopen with the memory-model /
platform work (O4/O5). Pinned in §7.5; simulator map in
sail/README.md. Model unchanged.

### 13. Guaranteed naming before the first store

**Choice: non-producer.** A guaranteed load whose anchor − dep
names a position before the first store (including anchor = −1,
dep = 0 at thread start) takes all bytes from memory, exactly like
naming a PAD null pair.

Alternatives: contract breach (compiler must prove a store exists —
but equalisation at function entry and dep-0-as-forwarding-attempt
are natural code shapes, and the check is one epoch comparison
hardware already has), or undefined (position arithmetic modulo 64
could alias a stale ring entry — the epoch compare is precisely
what prevents that, so undefined buys nothing). Harmless and
detectable-by-construction wins. Pinned in §7.5. Model unchanged.

### 14. Reuse predecessor across PAD

**Choice: PAD null entries do not become the reuse predecessor.**
Reuse binds to the most recent real (non-null) descriptor of the
same kind — kind = 3 counts as a real load descriptor — subject
to the existing same-basic-block compiler contract (§7.5). Reuse
with no preceding real descriptor is a contract breach.

Alternatives: PAD becomes predecessor (it has no address, so reuse
after equalisation would be meaningless or faulting — breaks
branch+PAD followed by field access), or reuse illegal after PAD
(same breakage, detectable but gratuitous). Skipping nulls keeps
the address value flowing from the last address-bearing descriptor,
which is what reuse means. The same-block rule already bounds how
far back the binding can reach. Pinned in §7.5. Model unchanged.

### 15. Store-fault delivery completeness

**Choice: a store fault is delivered at descriptor retire only
once the entry is complete (both phases arrived).** A load fault
needs only its address. A store whose data phase never arrives
blocks retire — already a compiler contract breach (§9.3) — and
its fault is never delivered.

Alternatives: deliver on address phase alone (earlier trap, but the
store operation is not yet fully specified in the stream; precise
re-execution semantics §7.11 assume the descriptor plus its phase
writes re-execute together, and trapping before the data phase
commits splits that unit). Completeness matches "exceptions land
on the descriptor" as a whole-operation statement. Pinned in
§7.5/§9.3. Model unchanged.

### 16. Sequential readiness and squash

**Choice: architecturally, hardware stalls and squashes; the Sail
breach flag is a model limitation, not ISA.** A result consumer
whose load has not resolved stalls (scoreboard, fiber-issue.md);
pending descriptors at ECALL retire in program order before the
ECALL effect; trap entry squashes younger state precisely
(§7.11). None of these is a contract breach in the ISA.

The sequential Sail model cannot skip a consumer to execute a
later phase write, nor roll back younger program-order state on
trap entry, so it flags the first two as contract breaches and
does not provide precise re-execution after a fault handler
TRETs. **Deferred (model):** dependency-driven execution and
checkpoint/rollback in the Sail model; reopen when the model grows
an OoO/checkpoint layer or when compiler output needs
phase-after-consumer shapes. Compiler discipline until then:
phases program-order before consumers/ECALL (breadth-first
sequencing already does this). Pinned in §9.3; limitation stated
in sail/README.md. Model behaviour unchanged, comments updated.

### 17. Chain-walk budget

**Choice: the budget is microarchitectural and value-transparent.**
An implementation may degrade a chained walk to the unknown-mode
drain wait at any point (any budget, including zero); the load
value must be identical to the full merge-walk under the
alias-class contract. A chain entry already committed and
overwritten in the STA ring is exhausted — its bytes are in the
memory image — provided drain ordering guarantees no younger
aliasing store is bypassed; an entry overwritten before commit is
window overflow (item 19), never a value change.

Alternatives: pin a budget number in the ISA (freezes a
microarchitectural tuning knob into the contract; compilers cannot
rely on walk length for correctness anyway), or no degradation
allowed (forces unbounded walk latency into every implementation).
**Deferred:** budget sizing, reopen with the cycle-level model.
Pinned in §7.5/§9.3. Model unchanged (full walk).

### 18. FP load upper bits

**Choice: zero-fill.** A sub-64-bit kind = 2 (FP) load places the
bit pattern in the low bits of the result slot and zeroes the
upper bits — the same convention FCVT.S.D already pins (§7.4).

Alternatives: NaN-boxing (RISC-V F-extension style — rejected:
DAGGER slots are binary64-native, there is no 32-bit FP register
file to protect, and FCVT.S.D high-zero already chose the other
convention; mixing them would make the same binary32 value have
two slot representations), sign-extension (meaningless for bit
patterns), undefined (formal-model poison for no gain). Pinned in
§7.4/§7.5. Model unchanged; existing mem_basic FP load test
already checks the zero-filled value.

### 19. Window overflow

**Choice: allocation stalls; overflow is never architectural.**
When the load-entry (96), store-entry (64), descriptor (160), or
hand-ring capacity would be exceeded — or an entry still
referenced by an unresolved guaranteed/chained/reuse descriptor
would be overwritten — dispatch/allocation stalls until retire or
commit frees capacity (wrap-pinning backpressure, §7.11). Capacity
numbers are implementation parameters with the §9.2 values as the
v1 reference sizes; correctness must not depend on them.

Alternatives: trap on overflow (turns a performance resource into
a correctness cliff compilers must prove against — the opposite
of the contract design, where distances are bounded but live
descriptor counts are a scheduling outcome), or contract breach
(same cliff, undetectable). Stall is the only choice consistent
with checkpoint-or-commit. **Deferred (model):** the sequential
Sail model flags overflow as a contract breach instead of
stalling; reopen with the OoO model layer (item 16). Pinned in
§9.2/§9.3. Model behaviour unchanged, comments updated.

### 20. Chain class mismatch

**Choice: compiler contract breach, undefined result.** A chain
walk reaching a real store whose alias class differs from the
chain being walked means the link/class assignment is inconsistent
(equalisation produces only null entries at such positions); the
load value is undefined. Hardware is not required to check the
class; a checked simulator flags it.

Alternatives: trap as illegal instruction (detectable, and the
4-bit compare is cheap — but precise delivery would need a fault
record on the load descriptor with cause/tepc semantics for a
condition discovered during resolution, machinery bought solely
for compiler bugs), pass through silently (could skip a real
producer and return stale bytes without any signal), or treat as
a candidate store (mixes chains; the entry's link then leads into
the wrong class chain). Undefined-plus-checked-flag matches the
existing contract-breach family (§10: cross-block reuse, phase
write with no awaiting entry). Pinned in §7.5/§10 contract-breach
list. Model unchanged.

### 21. Operand read vs write order

**Choice: every source operand and the chain value read the
pre-instruction state; the destination write and any link write
happen after all reads.** In particular CALL.X and JMP48 with
link = 1 and target operand `lr` jump to the pre-instruction LR
and then overwrite it with the return address, and SEL.C/SELI
test the chain value as it was before the instruction's own
destination write (including DUAL/HAND writes to a hand a source
also reads, which name the older slot).

Alternatives: write-then-read (link write first, so `callx lr`
would jump to its own return address — a useless encoding that
also breaks the tail-call-through-LR shape), or declare the
overlapping forms illegal/undefined (detectable, but spends
encodings the compiler can use and needs a legality rule per
overlap pair). Read-before-write is the program-order semantics
every other form already assumes (RR32 SEL reads the chain before
writing the fiber register; a DUAL destination publishing to the
hand its source reads is the normal accumulate shape). Pinned in
§7.1/§7.8. Model unchanged in behaviour — the existing clauses
already read before writing; the RR48/RI48/BR.CMP/CALL.X clauses
follow the same order, with a directed CALL.X src = LR test.

### 22. FP NaN results, tininess, and conversion saturation

**Choice: the full RISC-V package.** Every FP operation that
produces a NaN — invalid operation or NaN operand, arithmetic,
FMA, FSQRT, FMIN/FMAX with two NaN operands, FCVT.S.D/FCVT.D.S
— produces the canonical quiet NaN (binary64
0x7FF8000000000000, binary32 0x7FC00000); operand payloads are
never propagated. Tininess is detected after rounding.
Float-to-integer conversions saturate RISC-V style: overflow
and NaN clip to the nearest range end (NaN → maximum, signed
or unsigned; negative → 0 for FCVT.WU.D once the rounded
result is below zero), NV set; inexact in-range results set
NX.

Alternatives: payload propagation (IEEE-permitted and what
x86/ARM do — rejected: §7.4 already adopts RISC-V semantics
for FMIN/FMAX and flag behaviour, the CSR map and rm encoding
are RISC-V's to ease LLVM porting (§7.9), and a payload rule
would need its own pinning for every operation shape);
tininess before rounding (rejected: RISC-V detects after
rounding, and the difference is observable only in UF on
boundary results); NaN → 0 on conversion, or the x86
indefinite value (rejected: both break the RISC-V lowering
the encoding deliberately mirrors, and saturation-to-maximum
is what makes the overflow and NaN cases one rule). This is
exactly Berkeley SoftFloat's RISCV specialization, which the
model links, so the pin costs no fixup logic. Pinned in §7.4.
Directed tests: canonical results for 0/0, ∞−∞, 0×∞, ∞/∞,
√−1, payload and signalling NaN operands, FMIN/FMAX two-NaN,
FCVT.S.D/FCVT.D.S NaNs; saturation at ±2^63, 2^64, ±∞ and
NaN for both integer conversions, with NV.

### 23. FCVT.D.S high bits and the FP select predicate

**Choice: FCVT.D.S ignores the slot's high 32 bits**, reading
only the low-32 binary32 pattern; **the FSEL.C chain
predicate and RR3 SEL src1 predicate test the bit pattern** —
any nonzero pattern, including −0.0 and NaNs, selects the
first operand, and selection is bitwise (payloads preserved,
no flags).

Alternatives: FCVT.D.S requiring high bits zero, trapping or
producing a canonical NaN otherwise (the RISC-V NaN-boxing
rule — rejected: ruling 18 already chose zero-fill over
NaN-boxing for sub-64-bit FP values, so there is no box to
validate, and a check would only punish values the
zero-fill convention already defines); an FP-compare predicate
(chain ≠ 0.0 numerically, so −0.0 and NaN select the second
operand — rejected: §4.4/§7.4 write the predicate as ≠ 0 over
slots that also hold integers, integer SEL tests the pattern,
and a numeric test would make FSEL.C raise NV on a signalling
NaN chain value, a flag side effect no other select has).
Pinned in §7.4. Directed tests: FCVT.D.S with garbage high
bits, FSEL.C/RR3 SEL with −0.0 and NaN-payload predicates and
payload preservation.
