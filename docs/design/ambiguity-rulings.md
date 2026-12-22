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
Rulings 24–29 were added 2026-12-22 during the streams +
descriptor-stack execute completion, under the same instruction.
Ruling 30 was added 2026-12-22 during the final leftovers sweep
(zero execute stubs for defined encodings), under the same
instruction.
Rulings 31-33 were added 2026-12-22 during the LLVM MC layer
(compiler Phase 2), under the same instruction; they are toolchain
conventions, not ISA.
Rulings 34–39 were added 2026-12-22 during LLVM Phase 3 chunk 1
(codegen design + calling convention), synthesized from three
evaluations under the same instruction; they are toolchain/platform
conventions, not ISA, with ruling 36 (ABI v1) load-bearing for
every compiled object.

Ruling 73 was added 2026-12-22 during Phase 4 stage 4c part 1
(checked-simulator mode, D11), under the same instruction; it is
a simulator convention, not ISA.
Rulings 74-81 were added 2026-12-22 during Phase 4 stage 4c
part 2 (memory contract selection + descriptor scheduling),
under the same instruction; they are toolchain conventions, not
ISA.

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
| 24 | Stream trigger point; watermark advance | Trigger at descriptor allocation; advance is implementation degree policy, monotonic and capped at pattern total; Sail model degree 1 | pinned + model policy |
| 25 | Invalid/unconfigured stream use; granularity mismatch | Contract violations, flagged by checked simulator (PFCONF/trigger/POP at pfsp = pflimit = 0; trigger on invalid/reserved-form descriptor; size mismatch) | pinned |
| 26 | POP underflow / unbalanced POP | No trap and no top bound; contract violation with unspecified hint contents; model flags only pre-configuration POP, otherwise mechanical refill | pinned + model limitation |
| 27 | Descriptor-stack boundary coherence | Whole-window writeback at PUSH/POP/LDESC commit; entering slots invalidated in image; WRCSR pfsp refills with no writeback, even unchanged | pinned |
| 28 | Spill/refill faults; forged descriptor image | No fault cause for spill/refill traffic (runtime region assumed mapped); forged fields preserved, reserved-form descriptor inert, watermark saturates | pinned |
| 29 | Overflow underflow; LDESC trap state | pfsp < n×16 is overflow with tfaddr the wrapped attempted pfsp; overflow/illegal LDESC changes no state incl. cursor | pinned |
| 30 | FENCE execute behaviour in v1 | FENCE32 and SYS64 FENCE (sysop 2) are reserved encodings and trap as illegal instructions (cause 0); not a nop, not a descriptor drain point, until O4/O5 define ordering | pinned |
| 31 | LLVM triple / target registration | dagger64-unknown-elf, experimental target on branch dagger from llvmorg-23.1.8; MC lane validation assumes 8 lanes unless -mattr=+lanesN | platform |
| 32 | ELF e_machine / relocations | EM_DAGGER 0xDA66 provisional private value; R_DAGGER_* 0-12 RELA; lld elf64ldagger; Sail loader vendored elf.c accepts 0xDA66 | platform |
| 33 | Assembler syntax details | Placement first operand, width by operands + .32/.48/.64 force suffixes, descriptor kind/mode names, bracket fields, .pfdesc directive; printed asm re-assembles identical | platform |
| 34 | ISel framework | GlobalISel, stateful C++ selector emitting final-form packed-immediate instructions; no vreg survives selection, regalloc no-op, no post-selection reordering | platform |
| 35 | Skeleton allocation | Memory-home, single lane 0 fiber 0: every vreg a frame slot, operands loaded fresh, compute into hand 1, store result; template-local distances, no PAD | platform, temporary policy |
| 36 | Calling convention ABI v1 | Boundary lane 0 fiber 0, mailbox hand 0, no hand/fiber/window survivors; unified 64-bit slots, slots 0-7 descending publication (slot 0 anchor), slots >=8 stack, sret >16B, varargs save area, 16B-aligned SP, fixed frames | platform, pinned for compiled objects |
| 37 | Skeleton memory contract | All loads mode unknown, all stores alias class 0, descriptor+phases atomic in program order | platform, temporary policy |
| 38 | crt0 obligations | setf 0.0, SP=__stack_top, .bss zero, TLS copy+SETTLS (TP=base, positive offsets), pflimit then pfsp=top-112, fcsr=0, tvec untouched, init_array, main descending mailbox, exit ECALL 93 | platform |
| 39 | Data layout | e-m:e-p:64:64-i64:64-i128:128-n64-S128, verify against backend as implemented | platform |
| 51 | Clang target + driver defaults | LP64, long double = double, va_list = void*, TLS/atomics/PIC/stack-protector loud, BareMetal toolchain + ld.lld -m elf64ldagger, no math errno | platform |
| 52 | Clang ABI classification | Mirror backend slot rules in IR shape only: aggregates <=16B direct, >16B byval/sret, sub-64 integers extend, empty record no slot, va_arg consumes ceil(size/8) slots | platform, pinned for compiled objects |
| 53 | FP48 selection; f32 via binary64 | f32/f64 arith/cmp/convert/sqrt/fma/minnum/maxnum select to FP48 (rm dyn); f32 widens/computes/narrows, exact under RNE, double-rounding caveat under other frm; frem/transcendental/round-to-int/maximum/saturating-convert/i128-convert stay libcalls | platform |
| 54 | Runtime + libcall honesty | ECALL wrappers + string/divti3 runtime in llvm/runtime/; placeholder FP/i128 stubs deleted, missing libcalls are loud link errors | platform |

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

### 24. Stream trigger point and watermark advance

**Choice: the trigger fires at load-descriptor allocation**
(dispatch), for result-allocating loads and kind = 3 alike,
binding the stream id to its absolute stack slot and latching
granularity there; **watermark advance is the hardware degree
policy — implementation-defined architecturally, monotonic
within a configuration and capped at the pattern total**
(1D count + 1 elements, 2D rows × row length). The Sail model
uses the deterministic degree-1 policy: one element per
trigger, saturating at the total. Fills are hint-only with no
architectural memory effect; intent/RFO is recorded state and,
functional memory being all-cacheable (ruling 12), has no
observable fill effect in the model.

Alternatives: trigger when the address phase arrives (the
§9.3 kind = 3 fill-issue point) — rejected as the trigger
point: the stream id and size are known at allocation, §7.10
already binds ids to absolute slots at dispatch, and an
address-time trigger would have to find the descriptor wherever
a later PUSH/POP moved it for no semantic gain; the kind = 3
one-off fill still issues at address-known. Position-derived
watermark (invert base/stride from the trigger address) —
rejected: stride inversion is a division the pattern engine
does not otherwise need, is ill-defined off-pattern and for
stride 0, and the address is not known at the trigger point.
Fill-the-whole-pattern on first trigger and never-advance were
rejected as model policies: the first saturates the watermark
immediately so spill/resume state carries no progress
information, the second makes the saved watermark meaningless.
Degree 1 tracks trigger count, which is the loop-iteration
progress the resume-after-call story needs, and any other
degree is a legal implementation choice under the pin. Pinned
in §7.7/§9.3; model policy in `sail/README.md`. Directed
tests: demand + kind = 3 triggers advance, stream 0 does not,
1D and 2D caps, watermark observable in the spill image.

### 25. Invalid/unconfigured stream use and granularity mismatch

**Choice: contract violations, flagged as breaches by the
checked simulator, never traps.** PFCONF, a stream trigger, or
POP while pfsp = pflimit = 0 (the reset/unconfigured sentinel;
writing both back to zero returns to that state), a trigger
naming an invalid descriptor or one refilled with a reserved
form (≥ 2), and a trigger whose size differs from the latched
granularity are all compiler/runtime contract violations with
unspecified hardware behaviour. PUSH/LDESC in the reset state
remain the exception: they trap as overflow (ruling 29).

Alternatives: silently ignore an invalid/unconfigured trigger
(hint state, so harmless) — rejected: §7.10/§10 already list
stream use before configuration and unbalanced POP as contract
violations, granularity mismatch is explicitly a contract
violation in §7.7, and the checked-simulator breach family
(rulings 16, 20) exists to catch exactly these compiler bugs;
ignoring would also make a renumbering mistake (triggering the
fresh entering slot instead of the renumbered caller stream)
invisible. Trap as illegal instruction — rejected: no cause is
pinned for it, the descriptor contents are hint state that may
be stale or forged, and precise delivery at descriptor retire
would buy machinery solely for compiler bugs (the ruling-20
argument). **Model/test flip:** `mem_prefetch.elf` previously
triggered stream 1 with no configuration (stream execution was
stubbed); it now sets up the descriptor stack and PFCONFs the
stream first, preserving its kind = 3 checks. Pinned in
§7.7/§7.10/§10. Directed breach tests for mismatch, invalid
trigger, unconfigured PFCONF, and reset POP.

### 26. POP underflow and unbalanced POP

**Choice: there is no POP underflow trap and no upper bound.**
POP n always moves pfsp up n×16 and refills the window from
stack memory at the new pfsp. Popping more than was pushed is
a compiler contract violation (§7.10/§10) whose window
contents are unspecified hint garbage — never wrong execution.
The checked model flags only the detectable case, POP in the
reset state where the depth is known to be zero (ruling 25);
after WRCSR pfsp/pflimit it executes the mechanical refill.

Alternatives: extend cause 5 to POP with tfaddr the attempted
pfsp — rejected: the cause table pins cause 5 to PUSH/LDESC
overflow, there is no top-of-stack CSR for hardware to check
against, and a forged/garbage window is harmless by design.
Track push depth in the model and flag any excess POP —
rejected: after a context restore (WRCSR pfsp, then POP 8 per
the §7.10 writeback protocol) the legitimate depth is
runtime-owned and indistinguishable from an unbalanced POP, so
a depth counter either false-positives on the restore protocol
or needs an arbitrary credit that misses real bugs; flagging
only the known-zero reset depth is the sound subset. Pinned in
§7.10/§10. Directed tests: reset POP breach; unbalanced POP
after configuration refills a forged image above the window,
which then triggers as ordinary hint state.

### 27. Descriptor-stack boundary coherence

**Choice: the whole window image is coherent at every
PUSH/POP/LDESC commit.** The model writes back all 7 window
descriptors to their stack slots at the boundary, invalidates
PUSH entering slots in both window and stack image (including
the eighth slot of a PUSH 8, below the window), and writes
LDESC template/sparse slot images at LDESC commit. Between
boundaries PFCONF/trigger updates dirty the cached window
only, so a direct read of stack memory may see stale contents
as §7.10 allows. **WRCSR pfsp refills the window from stack
memory with no writeback of the old window, even when the
written value equals the current pfsp.**

Alternatives: write through on every PFCONF/trigger — legal
(coherence between boundaries is unspecified) but rejected for
the model: it makes PFCONF write stack memory at configuration
time, which the caching design does not require, and hides the
boundary-coherence obligation the tests should pin. Spill only
the leaving descriptors at PUSH and refill at POP without
writeback — rejected as unsound: a renumbered survivor updated
while visible (watermark advance, PFCONF at its renumbered id)
would lose those updates when POP refills it from its stale
stack slot; whole-window writeback at the boundary is the
simplest sound coherence point. Writeback on WRCSR pfsp —
rejected: it would defeat the pinned skipped-writeback
behaviour (top window lost) and write the outgoing context's
dirty window into whatever stack pfsp still named. Pinned in
§7.10/§9.3. Directed tests: spill images after PUSH/POP/LDESC,
entering-slot invalidation, PUSH 8/POP 8 writeback protocol,
WRCSR-pfsp refill both after restore and directly.

### 28. Spill/refill faults and forged descriptor images

**Choice: spill/refill traffic has no fault cause.** The
descriptor-stack region is runtime-owned and assumed mapped;
PUSH/POP/LDESC/WRCSR-pfsp accesses to it never trap in the
model, which reads/writes functional memory directly. A
refilled image keeps its fields as stored: rsv bits are
ignored, a valid descriptor with form ≥ 2 is inert until
PFCONF/LDESC overwrites it or PUSH invalidates the slot
(triggering it is a contract violation, ruling 25), and a
watermark above the pattern total is preserved in the image
and simply never advances.

Alternatives: deliver load/store faults (causes 1/2) or
overflow (cause 5) for an unmapped stack region — rejected:
no cause, tepc, or tfaddr reading is pinned for spill traffic,
the region's mapping is the runtime's obligation like its
allocation, and hint state must never become a correctness
fault path. Sanitise the image on refill (clear reserved
forms, clamp the watermark) — rejected: it invents state the
image does not carry and breaks image round-trip identity for
slots that are spilled and refilled without being triggered;
preservation plus inertness is the smaller rule. Pinned in
§7.10. The forged-image refill path is directed-tested
(ruling 26); spill-fault behaviour is untestable in the
simulator map (only address 0 faults, ruling 12) and is
recorded here as the pin.

### 29. Overflow underflow and LDESC trap state

**Choice: pfsp < n×16 is descriptor-stack overflow**, not
only pfsp − n×16 < pflimit in unsigned arithmetic without
wrap: at the reset state pfsp = pflimit = 0 every PUSH/LDESC
traps cause 5 with tfaddr the wrapped attempted pfsp
(pfsp − n×16 modulo 2^64), as §7.9's reset pin requires. An
overflowing or illegal-template LDESC changes no state at all
— no window shift, no template loaded, and the fiber-select
cursor unmoved — so TRET re-executes it from the pre-instruction
state (§7.11 precision); template validation still precedes
the overflow trap (ruling 8).

Alternatives: compare only the wrapped attempted pfsp against
pflimit — rejected: 0 − 16 wraps to a huge address that is not
below pflimit = 0, so the reset-state trap §7.9 pins would
never fire. Re-base the cursor before the LDESC checks (the
§9.1 decode-order reading) — rejected for the trapping cases:
§7.11 pins the trapping instruction as not having taken
effect, and a moved cursor would make TRET resume in the
LDESC's placement fiber instead of the caller's. Pinned in
§5.5/§7.10. Directed tests: reset PUSH overflow with wrapped
tfaddr, PUSH below pflimit, handler-observed PUSH and LDESC
overflow with pfsp/window unchanged and skip-and-TRET resume.

### 30. FENCE execute behaviour in v1

**Choice: FENCE32 and SYS64 FENCE (sysop 2) trap as illegal
instructions in v1** (tcause 0, tfaddr 0, tepc = the FENCE,
cursor unmoved, no state change), exactly like every other
reserved encoding (§6, §10 item 13). This is the execute
behaviour O5's reservation implies: the encodings stay reserved
with no semantics defined until the memory model (with O4's
atomics) activates them. A pending descriptor does not change
this: the trap is taken at the FENCE's program point, phases
after it still bind to descriptors allocated before it once a
handler skips the FENCE and TRETs, and no descriptor is drained,
retired, or fault-delivered by the FENCE itself.

Alternatives: execute as a nop — rejected: it would give a
defined v1 semantics O5 explicitly withheld, and silently.
Code ported from an ordering ISA (MMIO doorbell sequences,
atomic-adjacent fences) would run with no ordering and no
signal, where the trap fails loudly at the first FENCE; and a
nop definition spends the reservation's freedom, since the
future memory model would have to keep every field reading
compatible with programs that already execute the encoding.
Execute as a descriptor drain point (the ECALL drain:
progress the cascade, retire everything allocated before the
FENCE, deliver recorded faults there) — rejected: in the
single-thread total order O5 already established (allocation
order, the single STA drain, unknown-mode drain-wait), a drain
orders nothing within the thread that is not already ordered,
so it buys no ordering; what it would do is pre-empt the
memory model by pinning fault delivery and retire to the FENCE
program point, and in the sequential model it cannot even
complete for the normal shape — descriptors allocated before
the FENCE whose phases are program-order after it — without
either breaching (making FENCE unusable mid-pipeline, the
opposite of a fence) or stalling machinery the model does not
have (ruling 16). Trap-illegal is also the maximally
forward-compatible choice: no v1 program can depend on FENCE
behaviour, so O4/O5 may later define any ordering semantics
and any use of the currently-MBZ fields without breaking a
defined program. Cost, accepted: a compiler must not emit
FENCE in v1 — correct, since v1 offers no ordering guarantee
for it to express. Pinned in §3.6/§5.4/§6.2/§10 item 13/§11
O5. Directed test: handler-observed FENCE32 (with a store
descriptor pending across the trap; its phases bind after the
skip-and-TRET and the stored value round-trips) and SYS64
FENCE, both cause 0 with tfaddr 0.

### 31. LLVM triple and target registration

**Choice: triple `dagger64-unknown-elf`, arch name `dagger64`,
registered as an LLVM experimental target** on a dedicated
`dagger` branch from the llvmorg-23.1.8 stable tag (external-repo
branch policy). The MC layer is the whole of Phase 2: no codegen,
no clang in the build. Lane-count validation in assembler and
disassembler assumes 8 implemented lanes (the encoding maximum,
ruling 3) unless narrowed with `-mattr=+lanesN`.

Alternatives: `dagger-unknown-elf` without the 64 — rejected:
pointer width is the one fact every LLVM consumer asks the triple
for, and the riscv32/riscv64 precedent names it in the arch.
Registering as a non-experimental target — rejected: experimental
is LLVM's own marker for exactly this maturity, and it keeps
`LLVM_TARGETS_TO_BUILD=all` builds honest. Assuming a smaller
default lane count (the Sail model's default 4) — rejected: MC
must accept every encoding some implementation may execute;
narrowing is opt-in per implementation. Platform/toolchain
convention, recorded in `llvm-backend.md`; not ISA.

### 32. ELF machine number and relocations

**Choice: `e_machine` = EM_DAGGER 0xDA66, a provisional private
value; relocations R_DAGGER_* numbered 0–12** (NONE, 8/16/32/64,
BR8/BR14/BR15/CALL26 parcel-PC-relative, LI26/LI42 absolute,
JMP24/CALLX32 byte-offset), RELA addends, lld emulation
`elf64ldagger`. The Sail loader ignores e_machine; the Sail test
fixture encoder moves from the RISC-V placeholder 0xF3 to 0xDA66
so assembler, linker, disassembler and fixtures agree. Fixups sit
at the instruction address with the field bit position as offset,
so PC-relative values are target − instruction PC, matching the
parcel convention (§0). No relaxation in v1.

Alternatives: keep 0xF3 — rejected: objdump/readelf/lld would
identify DAGGER objects as RISC-V and decode them wrongly; the
placeholder was only ever safe inside the Sail fixtures. Claim an
unassigned low e_machine value — rejected: low values are the
assigned registry's space; a clearly private high value cannot be
mistaken for an assignment and is trivially replaced if a real
number is ever allocated. REL instead of RELA — rejected: field
positions are not byte-aligned, so in-place addends would need
field extraction at every consumer; RELA keeps the addend whole.
Platform convention, recorded in `llvm-backend.md` and
`sail/README.md`; not ISA. Reopens if a registered e_machine is
ever sought.

### 33. Assembler syntax details §8.2 left open

**Choice:** placement is the first operand (`add @+1, &h2, h3.5,
s1.0`; `li.64 @0.0, &h0, msg`), delta 0 omittable, absolute
placement required for absolute forms. Width selected by operands
(short source ⇒ RR32, full ⇒ RR48; placement/immediate range for
RI/LI), forcible with `.32`/`.48`/`.64` suffixes; SYS forms
default to 16-bit, `.32`/`.64` force wider. Descriptor kinds
`se/ze/fp/pf`; bracketed fields `[dep=] [class=] [link=]
[stream=] [reuse, off=]`, omitted fields default 0/none. PFCONF
and `.pfdesc` counts are semantic (elements, rows, rowlen), not
raw value−1 fields. FP rounding suffix `.rne/.rtz/.rdn/.rup/.rmm`,
omitted = dyn. `call <label>` is CALL32 only; far/indirect are
`callr` (JMP48 link) and `call.x`/`jmp.x`. Printed assembly
re-assembles to the identical encoding (round-trip tested over
every form).

Alternatives: placement before the mnemonic (the literal §8.2
"prefix" reading) — rejected: LLVM's parser interface hands the
target parser the mnemonic first, so pre-mnemonic placement would
need lexer surgery for no expressive gain. Defaulting absolute
placement to @0.0 — rejected: absolute forms re-base the cursor,
and a silent default would hide exactly the cursor discipline
the ISA makes the compiler own. Raw value−1 counts in syntax —
rejected: the encoding trick should not leak into source; the
assembler owns it. Linker relaxation for `call` — deferred, not
rejected: it needs a reserved scratch hand convention the ABI
has not pinned. Toolchain convention, recorded in
`llvm-backend.md`; not ISA.

### 34. ISel framework: GlobalISel with a stateful selector

**Choice: GlobalISel, with a hand-written stateful C++
instruction selector emitting final-form instructions directly**
— placement, hand, distance, and descriptor fields packed as
immediates by the selector, reusing the Phase 2 MC encoding. No
virtual register survives selection; register allocation is a
no-op; no post-RA fixup pass exists. No scheduling/reordering
pass runs after selection, because descriptor/phase ordinal
pairing and distance binding are program-order facts. The
legalizer, call lowering, frame lowering, and MC layer are the
durable framework; Phase 4 changes selector policy inside it.
Recorded in `llvm-backend.md` (Phase 3 section).

Alternatives: SelectionDAG — rejected: it forces fictional
physical registers whose distances are only fixable after RA,
loop-invariant distance drift is unfixable post-RA (the distance
at a use inside a loop depends on iteration count, which no
post-RA pass can patch), its scheduler reorders hostile to
descriptor/phase ordinal pairing, and TableGen patterns are
unusable either way because distance state is inexpressible in
them — so SelectionDAG pays the fiction cost and buys nothing.
FastISel — rejected: tied to the same register fiction, with
fallback paths that would need the real selector anyway. Custom
IR→asm bypass outside LLVM's frameworks — rejected: it discards
the legalizer, call lowering, and frame machinery that are
exactly the parts worth keeping, and Phase 4 would inherit a
private compiler instead of a selector policy. Toolchain
convention, not ISA; reopens only if GlobalISel proves unable to
express a Phase 4 policy, which would be a selector-internal
problem first.

### 35. Skeleton allocation: memory-home, lane 0 fiber 0

**Choice: every virtual register gets a frame slot; execution is
pinned to lane 0, fiber 0.** Each operation loads its operands
fresh from their slots (descriptor + phase), computes into
hand 1 (DUAL &h1), and stores the result to its slot. Distances
are template-local constants fixed by the template's own write
sequence. No PAD, no cross-block hand state; `setf 0.0` at block
entries and after calls. Joins, loops, and calls are correct by
construction because every value's home is memory and no location
depends on the path taken. This is the degenerate allocation
policy inside the ruling-34 selector; Phase 4 relaxes the policy
(hands/fibers as storage, PAD equalisation, contract selection)
and keeps the legalizer, call lowering, frame, and MC layer.

Alternatives evaluated: (a) single-fiber chain + one hand,
distances by construction — incomplete alone: reach-32
exhaustion and joins/loops/calls need PAD, republish, and spill
machinery, which is precisely Phase 4 work; adopting it now
front-loads the hardest part before the pipeline is proven.
(b) register-class fiction + post-RA distance fixing — rejected:
strictly more work than (d), loop drift unfixable post-RA
(ruling 34), and Phase 4 discards the fiction entirely.
(c) full vreg→hand-slot custom allocation — the right
architecture, at Phase 4 size; building it as the skeleton
conflates proving the pipeline with proving the allocator.
(d) stack-slot-everything — chosen. A hand-1 cache variant
(keep the last result resident, skip one reload) was also
evaluated: it adds distance tracking across templates for
density only, and is deferred to Phase 4 policy where the
tracking machinery exists anyway. Toolchain convention, not
ISA, and explicitly temporary: the ABI (ruling 36) is written so
no skeleton policy leaks into it.

### 36. Calling convention ABI v1

**Choice: the ABI specified in full in `llvm-backend.md`** —
call boundary pinned lane 0 fiber 0, mailbox lane 0 hand 0, no
hand/fiber/load-window value survives a call (caller keeps
live-across values in memory; callee preserves SP, LR, pfsp
balance, TLS, tvec, frm discipline); LP64 little-endian, long
double = double; unified 64-bit argument slots for int/FP/ptr
(aggregate ≤ 8 B one slot, ≤ 16 B two slots, > 16 B pointer to
caller copy; sret hidden slot 0 for > 16 B return, sret pointer
returned in h0.0); slots 0–7 in the mailbox at hand-0 distance
equal to slot index, published **descending** (slot 7 first,
slot 0 last as anchor), atomically with respect to hand 0;
callee `setf 0.0` at entry and captures arguments before writing
hand 0; slots ≥ 8 on the stack at [SP_entry+(i−8)×8]; sub-64
extended by caller, float in low 32 with high 32 zero; returns
published descending (ret0 at h0.0, ret1 at h0.1); SP down,
16-byte aligned at calls and entry, no red zone, no frame
pointer; frame = incoming stack args / 64 B vararg save / saved
LR / spills+locals / outgoing area; LR saved by non-leaf
functions, restored via SETLR; varargs unified slots, va_list a
plain void*, 64 B save area contiguous with stack arguments,
va_start = SP_entry−64+named×8; FP arguments ordinary slots,
defined and implemented in the skeleton transport; tail calls
ABI-permitted, not implemented in the skeleton, musttail
rejected; fixed frames only, VLA/alloca rejected in the
skeleton. Descending publication mirrors the ECALL fixed-distance
principle (§7.12: anchor last at distance 0, arguments at fixed
distances) without ECALL's dummy number slot — slot 0 is itself
the anchor, so a call's slot distances do not depend on its
arity.

Alternatives: ECALL-identical transport capped at 6 arguments —
rejected: it wastes two mailbox slots to a dummy number the call
does not need and pushes common 7–8-argument calls onto the
stack for no semantic gain. Forward publication (slot 0 first) —
rejected: slot distances become arity-dependent, so callee
capture code and any hand-written assembly must know the arity
to read slot 0, and the anchor property is lost. All-stack
arguments — rejected: it makes the mailbox pointless at exactly
the boundary it exists for, and every call pays store/load
traffic the ISA provides a transport to avoid. Hand-per-argument
(slot i in hand i) — rejected: it spends the hand space on the
boundary, collides with the load-result window hands, and
Phase 4 allocation would have to treat argument hands as
reserved. Callee-saved hands/fiber registers — rejected: a
distance-addressed rotating hand has no stable slot to preserve
across a call whose own writes rotate it; preservation would
mean spill/republish machinery at every boundary, which is the
memory-home policy with extra steps. The no-survivors rule is
the honest form: memory is the only call-surviving storage, and
Phase 4 optimises within functions, not across this boundary.
Platform/toolchain convention, but load-bearing: it is pinned
for every compiled object from Phase 3 on, and changing it
requires a new ruling plus crt0/libc/test-binary migration.

### 37. Skeleton memory contract: unknown mode, class 0

**Choice: every skeleton load is mode unknown, every store is
alias class 0 (global), descriptor+phases emitted atomically in
program order.** Unknown mode waits for the store drain to its
anchor, so loads observe all older stores under any aliasing the
IR permits; the selector needs no alias analysis and no
store-tracking state.

Alternatives: mode none — rejected: a none-mode load reads
memory without waiting for older stores, so any aliased
store→load pair through pointers is a silent miscompile; the
skeleton would be wrong on ordinary C. Guaranteed mode where
trivially provable (same-slot store→load in a template) —
deferred, not rejected: it needs exactness tracking of which
store a load names, the failure mode of getting it wrong is a
silent wrong value, and the correctness benefit over unknown is
zero — Sail tests already exercise guaranteed forwarding through
hand-written code, so the mechanism is covered without the
compiler depending on it. Guaranteed naming and nonzero alias
classes are Phase 4 contract selection, adopted with the
tracking that makes them provably exact. Toolchain policy, not
ISA; the ISA contract (§7.5) is unchanged.

### 38. crt0 obligations

**Choice: crt0 (hand-written asm + linker script) establishes
all runtime state before main**, in the order `llvm-backend.md`
specifies: `setf 0.0`; SP := __stack_top via LI+SETSP; .bss
zeroed; TLS template copied and SETTLS to the block base (TP =
segment base, positive offsets; dummy block if no TLS);
descriptor stack configured WRCSR pflimit := bottom then WRCSR
pfsp := top−112; fcsr := 0; tvec untouched (ECALL remains the
Sail syscall path); .init_array walked; main(argc, argv, envp=0)
called with descending mailbox publication; exit via ECALL 93.
Linker symbols __stack_top, __bss_start, __bss_end,
__init_array_start, __init_array_end, __heap_start; suggested
stack 1 MiB, descriptor stack 4 KiB, overridable in the script.

Alternatives: rely on the Sail loader to pre-initialise state —
rejected: reset state (§7.9) is the ISA contract, and a crt0
that only works because the simulator set up SP/TLS/pfsp for it
proves nothing about the platform contract and breaks on any
other loader. Install a trap handler / take over tvec in crt0 —
rejected for v1: ECALL-as-syscall is the platform definition
(ruling 11), and a crt0 handler would need the full §7.11
save/restore discipline before any C runs. Configure pfsp
before pflimit — rejected: WRCSR pfsp refills the window from
the region (ruling 27), so the limit must be valid first, and
pfsp = top−112 is what makes the 7 window descriptors land
inside the region (§7.10). TP at segment end with negative
offsets (x86-style variant II) — rejected: positive offsets from
the base keep TLS addressing identical in shape to ordinary
base+offset descriptor addressing, with no bias constant for
every access to carry. Platform convention, not ISA.

### 39. Data layout

**Choice: `e-m:e-p:64:64-i64:64-i128:128-n64-S128`** —
little-endian, ELF mangling, 64-bit pointers with 64-bit
alignment, i64/i128 natural alignment, i64 native width,
128-bit stack alignment matching ABI v1's 16-byte SP alignment
(ruling 36). Recorded as the proposed layout, to be verified
against the backend as implemented in Phase 3; once compiled
objects exist, a correction is a new ruling, not a silent edit.

Alternatives: declare smaller native widths (n32/n64 variants
with i32 promotion hints) — rejected: the datapath is 64-bit,
sub-64 values are extended at the ABI boundary by the caller
(ruling 36), and advertising a 32-bit native width invites
legalizer choices the templates do not implement. S64 stack
alignment — rejected: it contradicts the ABI's 16-byte SP
alignment and would let the frame lowerer place 16-byte
aggregates at 8-byte-aligned slots. Omitting i128 alignment —
rejected: i128 aggregates/returns cross the ABI as two slots and
their in-memory alignment must be stated for the legalizer and
for aggregate slot packing to agree. Toolchain convention, not
ISA.

### 40. Packed-struct return demotion

**Choice: `canLowerReturn` simulates slot packing with natural
alignment from the split parts; a packed aggregate whose parts
would pack differently may conservatively demote to sret.**
Consistent within the toolchain (caller and callee agree), so
compiled code is correct; the deviation is only against
hand-written assembly expecting the packed layout in mailbox
slots. Revisit when clang ABI tests exist.

Alternatives: exact packed-layout simulation — rejected for the
skeleton: it duplicates the packing logic in a second form that
must agree with `assignSlots` forever, for an edge case no
current test exercises.

### 41. Float/integer slot canonical form under one bank

**Choice: one register bank; the internal home-slot form is
sign-extended for both narrow integers and float bits (s1 as
0/1). Float values are masked to the ABI form (low 32 bits,
high zero) only at call boundaries.** LLT does not distinguish
f32 from s32, so the selector cannot branch on float-ness; narrow
loads zero-extend in hardware and the template sign-extends to
canonical form for both. Sound because every float consumer
masks or truncates at boundaries (publish/capture kinds, stores,
bitcast normalization).

Alternatives: a second FP bank so RegBankSelect tags float vregs
— rejected: banks carry no allocation meaning in the skeleton
(ruling 35) and a second bank complicates every generic-op
mapping to recover information the canonical form makes
unnecessary. Zero-extended float slots with sign-extended
integer slots — rejected: indistinguishable at load time, which
is exactly where the choice would have to be made.

### 42. Empty aggregate slots

**Choice: an empty aggregate argument or return consumes zero
slots.** No mailbox slot is published or captured for it.

Alternatives: one slot for uniformity — rejected: it shifts
every following slot for a value that carries no bits, and
matches no C ABI precedent (empty structs are a GNU extension
with size 0 in this data layout).

### 43. Frame alignment above 16

**Choice: a frame object requiring alignment > 16 is a loud
diagnostic.** SP is 16-byte aligned at entry and calls (ruling
36) and the skeleton does no stack realignment.

Alternatives: dynamic realignment in the prologue — rejected
for the skeleton: it needs a frame pointer or a second saved
SP, both excluded by ruling 35; revisit if over-aligned locals
appear in real code.

### 44. Switch and jump tables

**Choice: supported.** `G_BRJT` selects to load-entry + `JMP48`;
the table holds absolute addresses, its base materialized by
LI64 relocation like any global. Blockaddress likewise.

Alternatives: reject switches to compare chains — rejected:
the translator already produces the jump-table form and the
template is three instructions; refusing would push a common
construct onto a diagnostic for no correctness gain.

### 45. Prefetch hint dropped

**Choice: `G_PREFETCH` selects to nothing.** A hint with no
architectural effect; dropping it is semantics-preserving and
the skeleton has no stream/prefetch policy (ruling 35).

Alternatives: emit a prefetch descriptor — rejected: descriptor
emission is Phase 4 policy and a stray descriptor would consume
load-window ordinals the templates account for exactly.

### 46. Thread-local globals rejected

**Choice: a thread-local global is a loud selector diagnostic**
until a TLS relocation exists; crt0 still establishes the dummy
TLS block (ruling 38). Materializing the link-time address
would silently read the initial image instead of the thread
copy.

Alternatives: absolute addressing into the single static block
(single-threaded assumption) — rejected: silently wrong the
moment a second thread or a real TLS segment layout exists, and
the failure mode is data corruption, not a diagnostic.

### 47. Dynamic alloca rejection point

**Choice: `G_DYN_STACKALLOC` is illegal in the legalizer**, so
VLA/dynamic alloca (including a static alloca the translator
classifies dynamic because it is not at the entry-block top)
fails with the legalizer diagnostic. Fixed frames only (ruling
36).

Alternatives: lower dynamic alloca to SP arithmetic — rejected:
it breaks the fixed-frame outgoing-area accounting and the
reserved call frame; Phase 4 may revisit with a frame pointer.

### 48. Libcall name registration

**Choice: compiler-rt/libc standard names (`memcpy`, `__adddf3`,
`__divti3`, `__popcountdi2`, …) are registered explicitly in
`initLibcallLoweringInfo`.** The `dagger64-unknown-elf` triple
has no libc personality, so the default availability predicates
mark the standard implementations unavailable and every libcall
legalization would fail. FP arithmetic/comparison/conversion,
i128 div/rem, bit-count intrinsics, and the memory intrinsics
legalize to these names; `cttz` lowers (no RTLIB cttz libcall
exists).

Alternatives: give the triple a fake OS/libc personality —
rejected: it would silently enable unrelated libc assumptions
across LLVM. Custom DAGGER-prefixed names — rejected: the
standard names are what a future compiler-rt/libc port provides.

### 49. Nominal DWARF register numbers

**Choice: SP=1, LR=2, X0–X7=3–10 as DWARF register numbers** so
`.eh_frame` emission has a return-address-register encoding and
does not assert. No unwind consumer exists in the skeleton; the
linker script discards `.eh_frame`.

Alternatives: suppress CFI entirely — rejected: it fights the
AsmPrinter's defaults at several points and breaks again the
moment debug info is requested; nominal numbers are one
TableGen line each.

### 50. Implicit operands on slot pseudos

**Choice: `LOAD_SLOT` carries an implicit use and the addend-0
`STORE_SLOT` an implicit def naming the home vreg; a PHI
destination's implicit def is a discarded temporary-slot load
at the PHI block top, and PHI edge copies carry no implicit
def.** Consumer templates read the slot, not the vreg, so
without these operands the selector's dead-def elimination
deletes producers whose uses were already selected, and the
machine verifier sees uses without defs. The PHI def must
dominate all uses, which no single edge copy does.

Alternatives: mark every generic instruction side-effecting —
impossible, generic descriptors are fixed. FAKE_USE operands —
rejected: the def instruction is erased by selection, leaving
the use def-less for the verifier. Skip `-verify-machineinstrs`
— rejected: the verifier is the cheapest correctness gate the
skeleton has.

### 51. Clang target registration and driver defaults

**Choice: `dagger64-unknown-elf` is a clang Basic/CodeGen target
(LP64, `long double` = `double`, `va_list` = `void*`, data layout
ruling 39 via `Triple::computeDataLayout`) driven by the generic
BareMetal toolchain extended for dagger64: default linker `ld.lld`
with `-m elf64ldagger`, static relocation model, no unwind tables by
default, no math errno (FP builtins select to FP48 instead of libm
calls). Unsupported features are loud, never silent: TLS is rejected
by the front end (`TLSSupported=false`, matching ruling 46), atomics
lower to `__atomic_*` libcalls (no inline width), and explicit
`-fpic`/`-fPIC`/`-fpie`/`-fPIE`/`-fstack-protector*` are driver
errors.** Jump tables stay enabled (ruling 44: the backend supports
them). Inline asm register constraints are unsupported (no register
operands exist to constrain); the integrated assembler handles
`.s` inputs through the MC layer.

Alternatives: a dedicated DAGGER toolchain class — rejected: BareMetal
already provides the freestanding shape (no PIC/PIE/unwind defaults,
crt0.o convention, `-nostdlib` handling); the dagger-specific surface
is three small overrides. Silent PIC/stack-protector acceptance with
link-time failure — rejected: a driver error names the unsupported
option instead of an undefined `__stack_chk_guard` at link.

### 52. Clang ABI classification mirrors backend slot assignment

**Choice: clang classification decides only the IR shape; the backend
assigns unified slots to that shape (ruling 36). Scalars direct
(sub-64-bit integers with signext/zeroext so the caller extends to
the full slot per signedness; float in the low 32 bits, high zero;
`__int128` direct, two slots). Aggregates up to 16 bytes direct as
aggregate values, packed by the backend by byte offset. Aggregates
over 16 bytes indirect: byval argument (pointer slot), sret return
(slot 0). Empty records ignored (zero slots, ruling 42). `va_arg`
reads the contiguous slot array consuming ceil(size/8) slots, or one
pointer slot for an over-16-byte aggregate.**

Alternatives: coercing aggregates to `{i64, i64}` in clang (the
CSKY/Lanai shape) — rejected: the backend already packs aggregate
parts by byte offset, and coercion would duplicate that packing in a
second place that must agree forever, losing field type information
(float parts, padding) the backend uses. Classifying over-16-byte
aggregates direct and letting the backend demote — rejected for
arguments (the backend rejects them; byval is the ABI shape), and
for returns sret is the pinned ABI shape clang must emit so caller
and callee agree without backend demotion.

### 53. FP48 selection; binary32 through binary64

**Choice: G_FADD/FSUB/FMUL/FDIV/FSQRT/FMA/FMAD/FMINNUM/FMAXNUM,
G_FCMP, G_FPTOSI/FPTOUI (s32/s64), G_SITOFP/UITOFP (s32/s64), and
G_FPEXT/FPTRUNC are legal and select to FP48 forms with rm = DYN and
sticky fflags. There are no binary32 forms, so f32 operations widen
both operands with FCVT.D.S, compute in binary64, and narrow with
FCVT.S.D: exact under RNE because 53 >= 2*24+2 significand bits
(the double-rounding bound for +,-,*,/,sqrt,fma). Under a non-RNE
frm the widened computation can double-round in rare cases; that is
a documented limitation, not a silent one — frm is RNE unless the
program changes it, and no fenv interface exists yet to do so from
C. FMIN/FMAX are minimumNum/maximumNum semantics. What FP48 has no
form for stays a libcall: frem, transcendentals, ceil/floor/rint/
nearbyint, canonicalize, NaN-propagating maximum/minimum, saturating
conversions, and i128 conversions.**

Alternatives: f32 arithmetic via compiler-rt libcalls — rejected:
software float would be slower and no more correct under RNE than
widen/compute/narrow, and the FP48 forms exist precisely to be used.
Static rm = RNE instead of DYN — rejected: DYN honours frm like
FCVT/FMA (which have no rm field) and matches RISC-V convention;
the f32 caveat above is the price, recorded here. Implementing
maximum/minimum and round-to-integral from compares/selects —
deferred: no current code needs them, and libcall absence is loud.

### 54. Runtime shape and libcall honesty

**Choice: the C runtime lives in `llvm/runtime/` — `syscalls.s`
(ECALL write/exit/syscall3 wrappers capturing the mailbox before
publishing the ECALL sequence; the ECALL return value lands in hand
0, which is already the ABI return slot), `dagger.h` (syscall +
string declarations for freestanding code), `string.c`
(memcpy/memmove/memset/memcmp/strlen/strcmp byte loops, built
`-fno-builtin`), and `divti3.c` (honest shift-and-subtract
__divti3/__udivti3/__modti3/__umodti3 over the i128 operations the
backend narrows). The placeholder FP/i128 stubs that returned zero
are deleted from `llvm/tests/libc.ll`; a missing libcall is now a
loud undefined-symbol link error.**

Alternatives: keeping zero-returning stubs so everything links —
rejected: a stub that returns 0 for `__adddf3` is a silent
miscompile waiting for a caller; FP48 selection (ruling 53) removed
the need, and i128 division got a real implementation instead.
Implementing the runtime in IR like `libc.ll` — rejected for the C
path: C is the surface being proved, and the runtime must be what a
C user links.

### 55. Stage 4a allocation flag and fiber-budget spelling

**Choice: `-dagger-alloc=off` is the permanent memory-home baseline;
`on`, `block`, `function`, and `full` all enable the stage 4a layered
allocator, defaulting to `on` now that the 4a exit criteria pass. The
fiber budget is `-mattr=+fibersN` for N in 1..31, with no feature
meaning the encoding maximum 32 (ruling D3).** The subtarget field
defaults to 0 and the allocator interprets 0 as 32 because LLVM
subtarget features max-combine into the field; defaulting the field to
32 would make `+fibers2` unable to lower the budget.

Alternatives: distinct semantics for `block`/`function`/`full` in 4a —
rejected: design section 7.1 exercises fallback at value/block scope
in this stage, so separate spellings would promise granularity the
stage does not yet implement; they are accepted as aliases so scripts
written against the design flag shape keep working. A separate
`-dagger-fibers=N` compiler flag — rejected: D3 parameterises through
`-mattr`, matching how lane count is expected to be sized.

### 56. Segment/barrier model and retained frame slots in 4a

**Choice: within a block, skeleton-template instructions (calls,
phis, branches, ABI capture/publish, varargs, traps, s128 and other
barrier forms) bound allocation segments. Eligible generic operations
become virtual `VOP` pseudos carrying operation, virtual operands,
and descriptor ordinal only — no hand, distance, delta, or width
(ruling D1). Values crossing a segment boundary are memory-homed in
their existing frame slots and republished/reloaded at the boundary.
Every virtual value keeps its frame slot in 4a; frame-size shrink is
deferred.** Canonical-form maintenance (mask/sign-extend, f32
widen/narrow, compare composition, load sign-extension, merge/unmerge
up to 64 bits) is explicit virtual nodes so the allocator sees the
true DAG.

Alternatives: allocating across calls/branches in 4a — rejected: that
is stage 4b scope (joins, loops, call boundaries), and boundary homing
is the designed 4a entry state. Dropping frame slots for chain-local
values immediately — rejected for 4a: the slot is the fallback and
boundary home; removing it couples frame layout to allocator success
before cross-block allocation exists to price the saving.

### 57. Reserved hands and free pool (D4 soft partition, pinned)

**Choice: h0 is the mailbox, h3 is frame-address scratch for slot
pseudos, h11/h12 are reserved invariant hands, h13-h15 are memory
phases, and the free export pool is h1, h2, h4-h10. Exported values
are assigned greedily by live-interval length, minimising overlapping
writes/write density on the chosen hand.**

Alternatives: freeing h11/h12 in 4a because loop invariants are 4b —
rejected: D4 reserves invariant hands so quietness is structural, and
4a metrics should be measured under the partition 4b will inherit.
Using h3 as a general export hand — rejected: slot descriptor/address
sequences need a scratch whose writes the allocator can account
exactly without expiring an exported value.

### 58. Descriptor/phase sequencing under unknown mode

**Choice: user load/store descriptors may dispatch early, at
address-computation start, but phases serialise in descriptor-ordinal
order across kinds. Frame-slot load/store pseudos are atomic actions
and never interleave between a user descriptor and its awaiting
phases. Descriptor ordinals are pre-assigned in program order during
selector setup.** Unknown-mode resolution is program-order: a load
phase issued before an older store's phases can resolve against stale
memory, and a store phase before an older load's phase can change that
load's result, so phase order is an ordinal constraint, not a
scheduling freedom, until contract selection (4c). GISel selection
runs bottom-up, so assigning ordinals in `select()` would reverse
store/load pairing.

Alternatives: fully interleaved phases for issue shape — rejected by
Sail contract breach evidence during bring-up. Splitting slot pseudos
into descriptor/phase actions like user memory — rejected: the slot
sequence needs h3 frame-address computation between descriptor and
phases, and atomicity keeps oldest-first phase binding unambiguous.

### 59. COPY aliasing, dead nodes, and immediate folding

**Choice: COPY destinations are alias members of their source value,
not separate values. Dead pure virtual nodes are dropped iteratively.
A single-use LI operand folds into the consuming RI form when the
immediate fits. Block fallback expands every virtual node except
folded LI drops, including COPY and otherwise-dead nodes.**

Alternatives: treating COPY as a real move node — rejected: it would
export values that never leave their fiber and break live-out
detection for branch conditions. Skipping dead/COPY nodes in fallback
expansion — rejected: a consumer can name the COPY destination slot,
so fallback must write every slot a later template may load.

### 60. Relay cost model, chain colouring order, scheduler throttles

**Choice: a value is relayed before hand-reach (31) or window (95)
expiry onto the quietest free hand whose relay write expires no other
pending value; relay moves use HAND destination, never DUAL, so the
placement fiber's chain value survives. After eight relays, or when
every relay target would expire another value, the value is
memory-homed as value fallback. Deadline slack at or below 16 makes a
candidate urgent; above 180 pending exported values, consumers are
preferred over new export-producing nodes. Chains are coloured onto
fiber registers in chain-dependency topological order (producers
first), so a false-chain colour edge cannot close a data-dependency
cycle and deadlock the scheduler under a reduced fiber budget.**
Rematerialisation beyond
immediate folding is not in 4a; constants/address arithmetic
rematerialisation is ruled to 4b (D12).

Alternatives: relaying until reach forces homing with no relay cap —
rejected: unbounded relay chains tax density and can cascade expiry
across hands; eight relays price a relay (one instruction) against
homing (store plus reload descriptors). DUAL relay destination —
rejected: it clobbers the placement fiber register, which the distance
checker caught during bring-up.

### 61. Allocator checkers, stats, and corruption hooks

**Choice: every allocated segment is re-walked by distance and
ordinal checkers against allocator intent (hand stacks, load-result
window, fiber registers, cursor/placement, descriptor/phase queues)
before the block is accepted; rejection falls back the block to
memory-home. `-dagger-alloc-stats` prints one parseable
`DAGGER-ALLOC-STATS` line per function. `-dagger-alloc-corrupt=
distance|ordinal` is a test-only hook that corrupts the first
segment (a hand distance forced to 31, or two same-hand phases of
different descriptors swapped) so directed tests prove the checkers
fire and execution still succeeds via fallback.**

Alternatives: trusting scheduler simulation without an emission
re-walk — rejected: scheduler/emission accounting diverged during
bring-up (export-hand mutation by relay), and the checker is the
designed guard (section 2.5). Corrupting by distance+1 — rejected:
double-write accounting can put the same value at distance+1, making
the corruption ineffective.

### 62. Fallback floor in 4a

**Choice: value fallback memory-homes one value; scheduler, emission,
or checker failure memory-homes the whole block by expanding every
virtual node in program order. That block expansion is the 4a floor:
it is total over the virtual node set, so a separate function-scope
retry in 4a could only re-expand the same nodes. The
`function_fallback` statistic is retained and reported as zero in 4a;
function-scope retry becomes meaningful when cross-block allocation
(4b) can fail at a scope wider than one block.**

Alternatives: implementing a nominal function retry that re-runs the
same expansion — rejected: it would claim D2 layering that does no
work. Failing compilation when allocation fails — rejected outright
by the fallback contract (section 1.4): Phase 4 must never regress
below memory-home correctness.

### 63. Cross-block agreed slots and the phi live-out exception (4b)

**Choice: every hand-resident cross-block value (producer value, phi
destination, or phi-edge source) gets one globally agreed
`(hand, distance)` slot for the whole function. Every predecessor
segment establishes that slot at exit; every consumer segment enters
with the value at that distance. Assignment is greedy by live span,
avoiding `(hand, distance)` collisions among values whose live
segment sets overlap, hands written by gaps the value crosses, and
distances above 15. The one exception is a phi value live out of its
own latch to an exit block: the latch establishes the next
iteration's value in the agreed slot while the old value is preserved
deeper in the same hand ring, and the exit successor's entry
distance for that value is the preserved final distance, tracked
per segment (`EntryDist`/`ExitDist`) rather than the agreed
distance.**

Alternatives: per-edge slots with a join shuffle — rejected: it
reintroduces a parallel-copy problem at every join and makes the
join entry state predecessor-dependent, which is exactly what
agreement-by-construction (D6) prices against. Giving the phi
live-out value its own second agreed slot — rejected: the old and
next values are the same SSA value on different edges; a second slot
would need its own establishment on every edge, while ring
preservation costs nothing when the back-edge write sequence does
not expire it, and expiry escalates to homing under D2. Unbounded
agreed distances — rejected: distance is reach; capping at 15 keeps
establishment write sequences short and leaves headroom under the
31 reach limit for in-segment writes.

### 64. Establishment write sequences: agreement, PAD, republish (4b)

**Choice: exit establishment is planned per hand as a write sequence
of length `W`. A republished value with target distance `D` is
written at position `W-1-D`; unfilled positions are PAD fills; a
value already on the hand at distance `d` agrees without its own
write when `d + W == D` (PAD equalisation where write counts
diverge, plain agreement when `W == 0`). Candidate `W` values are
the all-republish baseline (`maxD+1`, the D6 baseline) and each
pad-agreement `W`; the plan minimises writes, then maximises
agreements. Sources that establishment writes would expire are
relayed first. Duplicate agreed distance within one hand group, an
infeasible `W`, or a non-zero `W` on h11/h12 inside a loop fails
the segment and escalates under ruling 70.**

Alternatives: always republish (pure D6 baseline) — rejected as the
implementation, retained as the priced baseline: the corpus shows
1838 agreements and 34 pad-agreements against 361 republishes, so
agreement-by-construction is where most of the join cost went.
Searching all `W` up to reach — rejected: candidate `W` values from
pad-agreement are the only ones that can beat the baseline, and the
search stays linear in group size. PAD on h13/h14 (load/store null
forms) or h15 (illegal) — rejected: 4b equalisation is general-hand
only; memory-hand null forms belong to contract selection (4c).

### 65. Loop invariant selection for h11/h12 (4b)

**Choice: the top two eligible function-level invariant cross-block
values take h11/h12 at distance 0, ranked by consumer-segment count.
Eligible means produced outside every loop, consumed inside a loop,
no barrier use, no call crossing, not forced homed. The allocator
never writes h11/h12 inside a loop except invariant agreement, and
the checker counts invariant-hand writes inside loops and rejects
any. All other invariants use normal hand residence and
republish/agreement. Back-edge establishment for loop-carried phis
uses the same agreed-slot machinery as joins, with back-edge pads
and republishes counted separately; induction chains (phi latch
input produced by an RIOP/BINOP consuming the phi value) are
detected and counted, not specially scheduled.**

Alternatives: reserving h11/h12 per loop nest level — rejected for
4b: nested-loop invariants defined in an outer loop body are not
function-level invariants, and per-nest reservation needs a
write-count budget proof per iteration that the corpus does not yet
demand; it is recorded as a 4c-era limitation. Putting every
invariant on a quiet hand by spilling the pool — rejected: D4
reserves exactly two hands; quietness is structural or it is not
quiet. Special induction-variable scheduling — rejected: the
agreed-slot back-edge path already keeps induction values resident;
a dedicated form would be an encoding question, not an allocator
one.

### 66. ABI capture/publish virtualisation and ordering (4b)

**Choice: under allocation, mailbox capture/publish decompose into
virtual capture/publish nodes plus explicit shift/mask/sign-extend/
or part-packing nodes replicating the skeleton template semantics
exactly (capture: shift right by byte offset, kind 1 sign-extends
from 32, kind != 2 sign-extends from width, kind 2 raw; publish:
single-part mask by kind, shift left by byte offset, multi-part OR
accumulation from LI 0). Stack argument capture/publish are atomic
descriptor actions (`LOAD_INCOMING2`/`STORE_OUTGOING2` frame
pseudos, fiber-safe h3 frame-address sequences). The scheduler and
checker enforce ruling 36 order: captures before publishes, stack
publishes before the mailbox burst, mailbox publishes descending by
slot so slot `i` lands at hand-0 distance `i`. Wide parts, nonzero
addends, s128, byval, and vararg VA_START/VAARG forms remain
skeleton barriers.**

Alternatives: keeping capture/publish as template gaps — rejected:
that was the 4a boundary-home source at every call; virtualising is
what lets live-across values home/rematerialise selectively instead
of everything homing. Splitting stack capture/publish into
descriptor/phase actions — rejected for the same reason as ruling
58: atomicity keeps phase binding unambiguous until 4c. Treating
publish order as a scheduling preference — rejected: descending
publication is an ABI correctness condition (slot `i` at distance
`i`), so it is a hard constraint in scheduler and checker alike.

### 67. Capture chains, exported chain producers, fiber colour truth (4b)

**Choice: a mailbox capture forms a singleton fiber chain — it gets
a colour and colour sequencing, but no chain edges into or out of
it. A chain successor reads the fiber register only when its chain
producer did not export to a hand; a non-tail live-out producer
exports with HAND destination, leaves the fiber register unchanged,
and its successor reads the hand. The emitter records a value's
fiber colour from the placement colour of the instruction that
actually wrote the fiber register (chainless and capture producers
included), and clears it for hand-only exports.**

Alternatives: chaining capture into its consumer chain — rejected by
evidence: capture -> adds -> sum chain containing the capture closes
a chain-level dependency cycle that breaks colouring order under
fiber exhaustion (the relay directed test deadlocked). Truly
chainless capture writing at the cursor — rejected by evidence: it
clobbered a live fiber value in `varargs.ll` entry, caught by the
distance checker. DUAL destination for non-tail live-out producers
so successors can still read fiber — rejected: DUAL writes both
fiber and hand, which is the relay-clobber failure of ruling 60 in
another form; reading the hand is one source-operand choice, not an
extra instruction.

### 68. Branch virtualisation and the unconditional-jump gap (4b)

**Choice: under allocation, `G_BRCOND` becomes a virtual branch node
(condition use plus true/false block extras, only when a distinct
false successor exists) and `G_BRINDIRECT` a virtual indirect-branch
node; both schedule after exit establishments, and the conditional
branch emits SETF to the condition value's fiber before BRNZ/JMP48
because Sail `SrcFib` reads the cursor/placement fiber. The
unconditional `JMPX`/`JMP48` template gap remains, including the
existing extra unconditional jump after a conditional branch
sequence; jump-table branch forms remain barriers. Phis travel as
generic `PHI` pseudos, not a custom VPHI: TableGen has no `isPHI`
instruction property, and a custom pseudo made the verifier treat
incoming uses as ordinary uses and report dominance errors. Block
entry SETF is emitted after any `G_PHI` instructions, which must
lead the block.**

Alternatives: virtualising unconditional jumps too — deferred: the
gap is transparent to general hands, costs one instruction the
skeleton already paid, and removing it is a selector-shape change
with no allocator-state benefit in 4b. A custom VPHI pseudo —
rejected by verifier evidence above. Reading the branch condition
from a hand instead of SETF-to-fiber — rejected: the branch forms
read SrcFib; the SETF is the honest encoding of that constraint and
is counted in SETF metrics.

### 69. Rematerialisation eligibility and phi-edge clones (4b)

**Choice: rematerialisable producers are LI, LIADDR, FRAMEADDR,
RDSPEC of SP only, and RIOP recursively over a rematerialisable
producer, depth-limited (D12: constants + address arithmetic).
Consumer segments clone the producer computation internally; no
extra MIR def is emitted. In the relay remedy ladder, an LI/LIADDR/
RDSPEC-SP value rematerialises into the relay target hand instead of
a relay move when that is no more expensive. A phi-edge
rematerialisation clones directly into the phi's agreed slot, so
establishment agrees with zero extra writes — including when the
source is produced in the predecessor segment itself, because the
original producer is dropped when every consumer rematerialises and
establishment must read the clone. The producer-drop pass never
drops a remat clone that reuses the source value index in the
producer segment. Values crossing a call rematerialise when eligible
and home otherwise (ruling 36: nothing hand/fiber/window-resident
survives a call).**

Alternatives: rematerialising any cheap pure recomputation —
rejected per D12: evaluated by relay-rate metrics before admission;
corpus relays are 0, so the wider class is unpriced. Rematerialising
RDSPEC of any special — rejected: SP is the only special whose value
is stable across the segment; LR/pfsp/TLS/tvec/frm are callee-
preserved but not segment-stable in general. Cloning into a scratch
hand then republishing to the phi slot — rejected: direct-to-slot
clone makes the common constant-phi edge free, which is most loop
entries.

### 70. Function-level fallback escalation (4b)

**Choice: allocation retries at function scope with cumulative
fallback/checker counters. Escalation homes the cross-block values
touching the failing segment first; if none remain hand-resident,
the failing block falls back to memory-home expansion; then the
whole function. Checker rejection under the corruption hook goes
straight to block fallback, preserving the 4a directed-test
signature, and the corruption hook searches segments until the
corruption actually applies before claiming rejection. Fallback
expansion covers capture/publish/stack/branch nodes and homed-phi
edge copies, with phi edge copies expanded before branch nodes in
fallback blocks.**

Alternatives: block fallback on first failure (4a floor) — rejected
for 4b: a duplicate agreed slot or one expiring source should home
one value, not a block; the corpus reaches zero fallback at every
level, so escalation granularity is priced by directed tests, not
corpus need. Recolouring agreed slots on collision instead of
homing — deferred: greedy assignment with distance cap 15 has not
needed it on the corpus; recorded as a limitation. Restarting the
whole function with a different hand partition — rejected: no
evidence the partition, rather than one value's residence, is ever
the failure cause.

### 71. Homed phi parallel-copy semantics (4b, skeleton defect fix)

**Choice: a homed phi's incoming value is stored by the predecessor
to a per-phi temporary frame slot only; the join block copies
temp -> phi home at entry. This applies in the selector template,
the allocator's homed-phi path, and fallback expansion. The previous
skeleton stored the incoming value directly to the phi home slot in
the predecessor, so on a loop exit edge the latch overwrote the phi
home with the next iteration's value and the exit block read the
wrong iteration. `llvm/tests/fib.ll` encoded that wrong behaviour;
its done compare is corrected 10 -> 11, preserving check values
x=1, y=2 after 10 back-edge swaps over 11 iterations. Hand-resident
phis already implemented correct SSA semantics via ring preservation
(ruling 63).**

Alternatives: keeping direct-to-home stores and documenting
exit-edge clobber as skeleton semantics — rejected outright: it is a
miscompile of ordinary SSA, and the baseline must be correct for
differential testing to mean anything. Edge-split blocks for every
phi edge — rejected: the temp slot is one store plus one join copy,
only on the homed path, with no CFG change.

### 72. Emitter/checker defect fixes carried by 4b

**Choice: four pre-existing or 4a-latent defects are fixed at source
and recorded here rather than silently absorbed. (1) RR3 SEL3/FMA
operand 0 is a 3-bit delta field: the emitter passes
`deltaTo(colour)` (SETF first if delta > 7) and the checker derives
placement as `(cursor + operand) % 32`; previously both treated it
as an absolute colour, landing select results in the wrong fiber.
(2) Chain colour reuse walks producer-chain reachability through
chainless memory/capture-stack nodes, and descriptor/phase ordinal
order adds chain precedence edges (earlier memory node's producer
chains precede later memory node's consumer chains); without both,
colour reuse closed dependency cycles through load nodes. (3) Phi
cross-block live segment sets include each predecessor's last
segment, so agreed-slot assignment cannot collide a phi slot with a
latch live-out source established in the same segment. (4) Direct
calls select to `CALLX`, not the `CALL` pseudo: gap classification
treats `CALL`/`CALLX`/`CALLR48` as writing all hands, so no value is
ever hand-resident across a call by misclassification. (5) Phi
liveness exclusion applies only at block entry: an intra-block
segment successor (e.g. after a call gap inside a loop block) still
carries phi values live, and gap crossing checks apply to every
segment's gap-before, not only the first segment in a block; without
this, loop phis stayed hand-resident across a recursive call and
`fib.c` looped forever, now covered by a directed regression test.**

Alternatives: working around each in the scheduler — rejected in
every case: these are encoding/liveness truths, and the checkers
exist to catch exactly this class; fixing the model the checker
verifies against would have hidden the next instance.

### 73. Checked-simulator full-CAM contract verification (D11)

**Choice: `DAGGER_CHECK_CONTRACT=1` (unset/empty/`0` disables)
enables simulation-only verification of every guaranteed/chained
load against full-CAM semantics, with producer-identity
comparison, deferred completion, and a distinct exit 5 on
failure. Per load byte the true producer is the newest non-null,
non-faulting store at STA position ≤ anchor covering that byte,
or memory; the contract producer is the named store on the bytes
it covers (guaranteed; PAD null / before-first-store covers
nothing) or the newest covering store the `k ∪ 0` merge-walk
reaches (chained), or memory. The check fails if any byte's
producer identity differs or the delivered raw bytes differ from
the true raw bytes (producers merged over the memory image
captured at resolution, the base contract resolution read), and
if the walk reaches a wrong-class entry. Stores shadowed on
every byte they cover violate neither claim. The obligation is
recorded at resolution and completes at the earliest cascade
where every older store that could produce a byte has its
phases — usually at resolution, before the consumer, otherwise
deferred past it, and no later than the ECALL drain. A full STA
history (65,536 positions) and pending-check queue (1,024) are
simulation-only state, populated only when enabled; overflow is
a loud checked-specific contract breach. Unknown and none loads
are not checked. The failure report names mode, descriptor PC,
address, size, anchor, dep or class/frontiers, expected vs
actual raw bytes, first mismatch byte, and true vs contract
producer positions. Platform convention, recorded in
`sail/README.md`; no ISA change.**

Alternatives: (a) value-only comparison — rejected: a false
sole-producer/walk claim whose bytes coincide (same-value
producer, or producer already committed to memory) is exactly
the proof failure D7/D11 exist to catch before guaranteed mode
is default-on; the existing `mem_chained` class-0 load and
`mem_cond` null-naming guaranteed load are this shape and now
flag under checked mode while passing unchecked. (b) Blocking
resolution until all older phases arrive — rejected: an
unrelated older store's phase program-order after the consumer
is contract-correct (phase order is ordinal, §5.1), and blocking
would turn it into a false sequential-readiness breach
(ruling 16) in the very compiler output checked mode must
validate; deferred completion keeps failure before any ECALL
effect or successful exit. (c) Scanning only the live 64-deep
STA ring — rejected: an overwritten producer's identity is lost
and its bytes in committed memory make false claims
undetectable, defeating (a); the bounded history is the price,
flagged loudly past 65,536 STA positions. (d) Reusing contract
breach exit 4 — rejected: a wrong contract must not be confused
with a sequential-model limitation; exit 5 is distinct from
breach (4) and trap halt (128 + cause). (e) Presence-only env
flag like `DAGGER_TRACE` — rejected for this flag: scripts must
be able to force the mode off with `=0`. (f) Checking none loads
too — deferred: D11 scopes guaranteed/chained, where the silent
corruption risk concentrates; none's live-on-entry claim is the
same proof standard (§5.2) and can join later without changing
the mechanism. A check incompletable at a trap halt (phases the
trap squashed) does not mask the trap report; reopen if a
handler-resume flow needs the verdict.

### 74. Contract analysis lives in the allocator backend, not MemorySSA

**Choice: stage 4c contract selection is a backend analysis inside
the allocator pass over the virtual MI — address provenance over
the VOP DAG (frame object / global object / unknown base, static
offset when known), frame-escape analysis, CFG dominance and
reachability, and exact STA offsets from the first schedule —
not an IR MemorySSA query. The GISel pipeline preserves no
MemorySSA to the MachineFunction, the selector has already
discarded MMO alias information into VOPs, and the final
descriptor stream contains slot, gap-template, and frame-lowering
accesses MemorySSA never sees; dep/link/frontier facts are
scheduling facts about that stream, so the proof substrate must
be too. Volatile or nonzero-address-space accesses (carried in
the VOP aux) are barriers: unknown mode, class 0, no reuse, and a
may-alias volatile store defeats every stronger proof. Atomic
accesses remain selector barriers. §5.2's "MemorySSA-driven"
wording is superseded by this equivalent backend analysis; the
proof standard (D7 static proof only) is unchanged.**

Alternatives: (a) Thread MemorySSA through GISel into the
allocator — rejected: it still cannot see slot/gap/frame
descriptors or STA positions, so a second backend proof layer
would be needed anyway, and the IR clobber answer would need
re-validation against the scheduled stream. (b) Annotate VOPs in
the selector from MMO alias scopes — rejected: alias scopes do
not give per-byte sole-producer or path-invariant STA distance,
which are the actual proof obligations.

### 75. Two-phase schedule: descriptor order fixed, phases relaxed

**Choice: each segment is scheduled twice. The first schedule is
the 4b serial-phase schedule; it fixes descriptor allocation
order and STA/LDA counts. Contract analysis runs over the first
schedules. The second schedule must allocate descriptors in
exactly that order (descriptor keys: user, slot load/store,
capture/publish stack) but places phases by operand readiness
under per-hand ordinal order only — cross-hand/cross-kind phase
serialisation is broken. A load consumer is gated on contract
resolution readiness: none on its address phase, guaranteed on
the named store's phases, chained on the walk stores' phases,
unknown on all older in-segment user store phases and older load
resolutions recursively. Segments whose first schedule
relay-homed a value keep the first schedule (serial phases, reuse
address phases removed, equalisation pads inserted), because
re-relaying could insert or remove a store descriptor the
analysis counted; relay homing is forbidden in the second
schedule, and a second-schedule failure escalates through the
existing layered fallback and re-analyses. Descriptor allocation
is early (address-computation start; reuse descriptors need no
address value), and window pressure (pending window value slack
≤ 8) makes consumers/phases win over new descriptors, with the
existing remedy ladder relaying/homing before window expiry.**

Alternatives: (a) Analyse, then schedule once with contract
constraints — rejected: dep/link/anchor arithmetic needs exact
STA positions, which only a completed schedule gives; iterating
to a fixpoint is the two-phase form without the invariant that
makes it exact. (b) Relax descriptor order too — rejected:
anchor/frontier snapshots are allocation-order facts; freeing
them invalidates every proof for no measured need.

### 76. Frame-private class 15; escaping-store class rule

**Choice: under contract selection, allocator/frame-lowering
frame-slot, incoming/outgoing, LR/vararg-save, and frame-object
stores take reserved alias class 15 and no chained load walks
them; user alias classes are 1–14, class 0 global/unknown,
class 15 frame-private (still ≤ 16 classes). The VA_START store
through the va_list pointer stays class 0. An unknown-address,
volatile, gap-template, or fallback store is class 0 (the ABI
escape rule). A known-object store takes its may-alias component
class even if the object escapes, because unknown accesses that
may alias it are class 0 and the chained dual walk `k ∪ 0`
visits them; bridging known accesses merge components by
union-find, and an unknown store bridges through class 0 rather
than merging all components. Components beyond 14 merge to
class 0, largest store-count components first. Contract-off and
`-dagger-alloc=off` keep every store class 0, byte-for-byte the
baseline/bisection form.**

Alternatives: (a) Frame stores class 0 — rejected: every chained
walk would visit slot stores and link arithmetic would span
allocator-internal traffic, defeating most chained proofs for
no semantic gain; frame privacy is provable (non-escaped frame
objects are disjoint from user accesses, and slot objects are
never address-taken by user code). (b) Escaping known-object
stores class 0 — rejected: it collapses every global component
into class 0 although the dual walk already covers the escape
channel.

### 77. Store link truncation

**Choice: a store's link points to the newest same-class
dominating predecessor with no same-class store possibly between
and STA distance 1–63; otherwise the link is 0 (truncated). A
chained load may follow a truncated link only if its proof stops
before needing it — static full coverage by the visited walk, or
proven exhaustion (every may-alias may-precede store visited).
The link field alone may therefore truncate where every admitted
chained walk stops before following it; the contract checker
re-walks dep/link arithmetic and the checked simulator validates
each admitted walk's producer identity.**

Alternatives: (a) Require untruncated chains to the class head —
rejected: one distant or non-dominating store would poison every
later chained load in the class although most walks stop at
full coverage long before. (b) Link to nearest may-precede store
without dominance — rejected: the frontier snapshot and link
target must be path-invariant, or the walk visits a store that
did not execute on this path.

### 78. STA/LDA equalisation regions; conditional branch+PAD form

**Choice: STA offsets are (region, value); dep/link distances are
exact only within a region. At a join whose predecessor exits
share a region with spread ≤ 64 and no fallback predecessor,
shorter paths are equalised with PAD 14 nulls; otherwise the
join starts a new region and cross-join proofs downgrade. Loop
headers start a per-iteration region; multiple latches are
equalised to the maximum per-iteration STA count. A call,
unknown-count gap, or fallback segment starts a new region.
Same-iteration producer/load distances are exact; loop-carried
guaranteed/chained proofs largely downgrade unless same-iteration
or full-coverage proof applies — a recorded 4d limitation.
Conditional memory (O12) is the allocator form of branch+PAD:
the existing CFG branch plus PAD 14 STA equalisation on the
short path for conditional stores, and PAD 13 LDA equalisation
on the non-load predecessor of a load-result phi for conditional
loads. It is not a CFG transform to descriptor+PAD+select inside
one block; the measured overhead is recorded in the stage 4c
record for the O12 reopening.**

Alternatives: (a) PAD 13 at every join — rejected: window values
do not cross segments as window values, so only the
conditional-load phi pattern needs LDA invariance. (b) Runtime
versioning for loop-carried producers — rejected by D7 (static
proof only in 4c).

### 79. Reuse+offset restrictions; contract-off scope

**Choice: reuse binds only the immediately preceding same-kind
descriptor in final descriptor order within the same segment
(restart at block boundaries and segment gaps; a slot/capture/
publish descriptor breaks the chain), same base object, both
static offsets known, difference −256..+255, neither volatile.
The address computation still schedules; only the address phase
is saved (dead address-computation elimination is not attempted
after fiber formation). Reuse and phase relaxation remain enabled
under `-dagger-alloc-contract=off`, because they are descriptor
scheduling, not contract mode selection; contract-off is
unknown-mode/class-0/no-equalisation-pads only, and
`-dagger-alloc=off` is unchanged.**

Alternatives: (a) Cross-segment reuse within a block — rejected:
segment gaps contain descriptor traffic the ordinal proof would
have to span, and the ISA restarts reuse at block boundaries
regardless. (b) Contract-off also disables reuse/relaxation —
rejected: bisection should isolate mode selection, the new
soundness surface, not the scheduling form.

### 80. Producer-identity restrictions: partial cover and walk exhaustion

**Choice: guaranteed partial cover (producer covers some bytes,
memory the rest) is admitted only for a non-escaped frame object
with no older in-function may-alias producer and no gap clobber;
for an accessible object a caller store may be the uncovered
bytes' producer, which is unprovable in-function and would fail
the checked simulator's producer-identity comparison even when
the bytes coincide. Symmetrically, a chained walk that exhausts
without static full coverage is admitted only for a non-escaped
frame object; accessible-object chained loads require static
full coverage by the visited walk. Any gap may-store preceding a
load defeats chained regardless of accessibility, since the
class-0 frontier may point at the gap store. None mode keeps the
§5.2 proof standard in-function (no may-alias store, gap clobber,
or call may precede an accessible load); none is not
checked-simulator verified (ruling 73) and its bytes are the
memory image, into which caller stores have committed by the
call drain.**

Alternatives: (a) Admit partial/exhausted forms on byte-equality
reasoning — rejected: ruling 73 deliberately checks producer
identity, and a proof that only establishes bytes is exactly
the false sole-producer claim D7/D11 exist to catch. (b) Require
full coverage for frame objects too — rejected: frame privacy
plus in-function older-producer absence is a complete proof
there; no caller store can name the object.

### 81. Contract flag and corruption mode

**Choice: `-dagger-alloc-contract=on|off` (default on) disables
contract selection for bisection: unknown mode, class 0, no
STA/LDA equalisation pads, frame stores class 0. A third
corruption mode `-dagger-alloc-corrupt=contract` corrupts an
LDOP.X dep or STOP.X link (else flips an LDOP16 unknown to
guaranteed); the contract checker must reject it and execution
succeeds via fallback, joining the distance/ordinal corruption
tests.**

### 82. Multi-lane objective formulation and prices (stage 4d)

**Choice: mixed hypergraph cut — export 1.0 instruction-equivalent
once per cross-lane value, per consuming lane
`min(1.0, 0.5 * consumers)` (import-once cap), rematerialisation
cap at clone cost; slack-weighted balance
`latency * (2 - slack/(slack+4))`; scalarisation
`J = activity * (cut + 0.5 * max(0, maxload - meanload))` with
activity `10^min(loop_depth,3)`; hand-0 reach (remote distance
<= 27) a feasibility constraint on FM moves, never a cost term.
Recorded in phase4-allocation.md section 6.1 before measurement.**

Alternatives: (a) Pure per-consumer directed cost — rejected: it
charges the export and the import repeatedly for a value the
mechanism exports once and imports once per lane, biasing against
exactly the wide fork/join shapes multi-lane exists for.
(b) Pure hypergraph net cost (one price if any consumer crosses)
— rejected: it undercharges multi-lane fan-out, where each
consuming lane pays its own import or remote reads and hand-0
window pressure is real. (c) Raw instruction-count balance —
rejected per D8 amendment (slack-weighted). Lambda sensitivity
measured: 0.25 leaves imbalance 1.83 (cut/node 0.0033), 1.0
forces balance 1.24 at cut/node 0.29; 0.5 is the knee the
pre-registered rule was judged at.

### 83. Partition unit, pinned nodes, segment acceptance (stage 4d)

**Choice: partition unit is the chain (fiber); capture chains,
publish/branch nodes pin to lane 0 (mailbox/branch context),
memory phases follow their source lane, descriptors fiber-less.
Greedy heaviest-first assignment + FM best-move refinement.
A segment splits only if eligible (chains >= 2, live nodes >= 8)
and predicted makespan proxy `maxload + cut <= 0.85 * total load`
with imbalance <= 1.4 and reach-feasible; otherwise it declines
to single-lane unchanged. A failing multi-lane segment falls
back to single-lane before value homing/block fallback.**

Alternatives: (a) Node-granularity partition — rejected: splitting
a chain destroys chain-local fiber reads, the cheapest operand
form, and the allocator places fibers, not nodes (D8 partition
unit). (b) Split every eligible segment — rejected by measurement:
73% of eligible corpus segments decline under the acceptance
rule, and forcing them split is where the density regression
would come from. (c) Multilevel partitioner — rejected by the
pre-registered criterion: best-of-8-restart FM improves aggregate
weighted cut only 3.6% at k=2 (1.6% at k=4), far under the 20%
that would indict greedy+FM local minima.

### 84. Agreed residence stays lane 0; invariant pinning (stage 4d)

**Choice: cross-block agreed residence (including invariant
h11/h12) is a single lane-0 slot per value in v1. Values produced
on another lane join back by establishment republish reading the
producer lane's hand 0 remotely; entry values consumed cross-lane
fork-export to lane-0 hand 0 at first cross-lane use. Chains
consuming an invariant entry value inside a loop pin to lane 0,
because fork-export would move the value location and force an
in-loop establishment write to h11/h12. Per-lane invariant hands
are reserved by the encoding but unused in v1.**

Alternatives: (a) Agreed lane = majority consumer lane — rejected
for v1: consumer chain lanes are decided per segment after
residence planning, so the agreed lane would need a second
planning pass or duplicated slots; priced as future work if
fork-export counts grow. (b) Duplicate invariant slot per lane —
rejected: establishment would write every lane's h11/h12 and the
quiet-hand invariant becomes per-lane bookkeeping for a measured
fork-export count of 12 on the corpus. (c) Allow in-loop invariant
fork-export with dual location tracking — rejected: two-location
values complicate every remedy path for the same small count;
pinning costs only the partition freedom of those chains.

### 85. Capture fork-export ordering; publish hand-0 accounting (4d)

**Choice: capture values export to a lane-0 free hand, never
directly to hand 0 (that would shift pending mailbox capture
slots); a cross-lane consumer of a capture value waits until all
captures in the segment have read their slots, then fork-exports
by relay. Publish writes count in the scheduler/emitter/checker
hand-0 counter and stack, so remote distances across a publish
burst are exact.**

Alternatives: (a) Capture DUAL-export to hand 0 when consumed
cross-lane — rejected: mailbox slot distances are positional, a
hand-0 write between captures renames every later slot.
(b) Pin capture consumers to lane 0 — rejected: argument values
are the natural fork inputs; fork-export after captures is one
relay. (c) Treat publish as not writing hand 0 for distance
purposes (the 4a-4c single-lane position, where nothing read
hand 0 across a publish) — rejected once remote reads exist:
distance is defined by the counter at the consumer program
point (ruling 1), publishes included.

### 86. Lane count flag and LaneLimit narrowing (stage 4d)

**Choice: `-dagger-alloc-lanes=N` default 2 (D8), capped by the
implemented lane limit from `-mattr=+lanesN`; 1 is single-lane.
`DAGGERSubtarget::LaneLimit` initial value fixed from 8 to 0
(0 = encoding maximum 8, max-combine like FiberBudget): with an
initial 8, max-combine made `+lanesN` a no-op in codegen, so the
allocator could not have honoured a narrowed lane count.
Compiled lane count must not exceed the Sail model parameter
(nlanes=4); tests compile lanes 2 and 4 against it.**

Alternatives: (a) Lane count only from `+lanesN` — rejected: the
feature states implemented lanes (a validation bound), the flag
states allocator policy; sizing experiments need both axes, as
with fibersN. (b) Default lanes = LaneLimit — rejected: D8 ruled
default 2, and measurement shows k=4 acceptance is zero on the
corpus under the acceptance rule (DAGs are narrow; Rent regime
saturates at 2).

### 87. Import-once threshold and rematerialise-on-import (stage 4d)

**Choice: a cross-lane value imports once when at least two
remaining consumers sit on the consuming lane and none elsewhere
(import 1.0 vs remote 0.5 per read, plus hand-0 window relief);
single remaining consumers remote-read. When the imported value
is rematerialisable (constants, address arithmetic incl. RIOP
LIADDR+RIOP and FRAMEADDR forms), the import rematerialises into
the target hand instead of relaying. Co-location by the
partitioner is allowed to win over both: in the directed
rematerialisation shape the producer chain co-locates with its
consumers and no import fires, which is the priced outcome, not
a missed optimisation.**

Alternatives: (a) Import at first cross-lane read always —
rejected: single-consumer values pay 1.0 to save 0.5.
(b) Never import, remote-read always — rejected: repeated remote
reads hold hand-0 window slots and pay per consumer; the
directed import test fires imports=1. (c) Clone rematerialisable
producers per consuming lane at partition time (multi-lane
fan-out) — deferred: single-location value tracking cannot hold
per-lane clones without a value-duplication pass; the objective
caps cut at clone cost, so partition decisions already price it,
and the allocator realises it when consumers sit on one lane.

### 88. Lane checker corruption mode and DAG dump flag (stage 4d)

**Choice: `-dagger-alloc-corrupt=lane` flips one remote
operand's lane field; the per-lane checker (hand stacks and fiber
registers per lane, remote locality/lane/distance validation,
placement lane legality against the implemented count) must
reject it and execution succeeds via fallback, joining the
distance/ordinal/contract corruption tests.
`-dagger-alloc-dump-dag` dumps segment DAGs for the cut-vs-k
measurement (`llvm/tests/lane_measure.py`); both are test/
measurement hooks, not codegen policy.**

### 89. Captures precede every lane-0 hand-0 write (post-4d fix)

**Choice: no lane-0 hand-0 write -- mailbox publish, cross-lane
export produced on lane 0, relay/fork-export to hand 0, PAD --
schedules while a mailbox capture is pending in the segment, and
the segment checker verifies capture-before-hand-0-write plus the
encoded h0.<slot> source exactly. Found by a private benchmark
test (not in repo): a two-argument table-load chain function
misexecuted at 2 lanes because constants exported to hand 0 for
remote reads scheduled before the second argument's capture,
shifting it from h0.1 to a constant; 1-lane and baseline were
correct. Ruling 36 ordered captures before publishes only, and
the checker exempted capture sources, so neither caught it.
Regression: clean-room table-load chain plus
`-dagger-alloc-corrupt=capture` in `run_alloc_tests.sh`.**

Alternatives: (a) Adjust capture distance by intervening hand-0
writes -- rejected: capture distance then depends on scheduling
history, reach (<=27) needs a second constraint, and the checker
must model mailbox identity through exports; ordering is the
ruling-36 shape generalised and captures are ready at segment
entry, so the cost is only delaying exports past them.
(b) Capture all slots at segment entry unconditionally --
rejected as a scheduler policy: same effect with worse issue
shape for segments where captures are genuinely late consumers;
the ordering constraint already forces the minimum.

### 90. Runtime entry primes mailbox depth (post-4d)

**Choice: crt0 mints eight null hand-0 slots (`pad h0, 8`) at
entry. Varargs callees capture all eight mailbox slots into the
save area unconditionally (ABI v1), and reading beyond written
depth is a contract breach in the Sail model; on the first call
with fewer than eight published slots that breach fired. The
hand counter is monotonic, so priming once at entry makes every
later capture defined (null/stale for unpublished slots).**

Alternatives: (a) Sail model returns zero beyond written depth
-- rejected: weakens the distance checker that catches real
capture bugs (ruling 89). (b) Varargs prologue captures only
named slots -- rejected: callee cannot know the published count;
the save area contract is all eight slots.

### 91. Checked-contract history capacity; publish ordering ledger

**Choice: checked-simulator store history raised 65536 ->
1048576 STA positions after a long checked run exceeded it.
The history is a flat vector scanned to position 0 per check, so
this is a capacity raise, not a design: a ring/epoch history
(producer identity only needed back to the oldest pending check's
anchor/walk) is the recorded follow-up, reopening when checked
runs approach the new bound or checked-mode runtime matters.**

Ledgered, not fixed here: an allocated %f formatting path
(private test) store-faults through a publish whose slot-load
reads a homed pointer slot before the gap template stores it
(publish/slot-store ordering across a segment boundary in the
caller), and the baseline digit output is garbled on the same
path. That is a segment/gap ordering investigation separate
from ruling 89; reopening condition is a clean-room reproducer
for publish-of-homed-value ordering.

### 92. Stream analysis lives in the allocator (stage 4e)

**Choice: machine-level affine reconstruction in the allocator
pass -- induction phis, constant-step/constant-bound trip
counts, and address traces of the form base + coeff*iv + const
over the VOP DAG, phis and cross-value provenance. No SCEV or
LoopAccessAnalysis is available in the backend pipeline: the
GISel pipeline preserves neither to the machine function, and
the selector discards IR load identity into VOPs (descriptor
ordinal and volatile flag only). This is the stage 4c precedent
(ruling 74) applied to loops. The pattern class is deliberately
narrower than LAA: one induction variable per dimension,
constant step, constant bound; anything else is a restraint
decline, never a guess.**

Alternatives: (a) IR SCEV/LAA pass emitting stream metadata
plumbed through GISel -- rejected: metadata survival through
IRTranslator/Legalizer/selector is unproven, load identity
would need a new plumbing channel, and the allocator owns the
final facts the plan needs anyway (segments, descriptor order,
fallback, emission). (b) Selector-side pattern marking --
rejected: the selector is per-instruction stateful lowering
without loop context.

### 93. Proven range only: trip count or known-size object

**Choice: a stream is configured only when the pattern range
is proven -- a constant trip count from an exit comparison, or
a known-size global object bounding the walk. Unknown-trip
pointer loops (string/libc byte loops, the corpus majority
decline) are left unconfigured; count is never set to the
4096 cap on speculation. A proven trip above 4096 caps the
count at 4096, covering a legitimate prefix. Early-exit loops
configure the full proven bound: the range beyond a
data-dependent exit is one the program could legitimately
touch, and fills are non-binding, cacheable-only and
drop-on-fault.**

Alternatives: (a) Cap-count configuration for unknown trips --
rejected: describes a range the program may not legitimately
touch (prefetch-streams.md restraint), and bandwidth waste is
exactly what the compiler-owned pattern truth exists to
prevent. (b) Runtime-guarded configuration (compare trip
against threshold, branch around config) -- deferred: needs a
guarded-region shape with config on one arm and POP on both,
priced only if a memory-bound workload shows unknown-trip
loops dominating.

### 94. Restraint thresholds from corpus census

**Choice: minimum proven trip 16 and minimum pattern
footprint 64 bytes (one cache line), as flags
`-dagger-alloc-stream-min-trip` /
`-dagger-alloc-stream-min-footprint` so the census can be
re-run. Corpus census at 4e: 14 affine candidates, declines
unknown-trip 10, footprint 1, non-affine 16 load sites,
store-only 7; the configured patterns are mem.c trips 32/64
over 128/64-byte footprints. A single-stream region costs
12 bytes (PUSH+PFCONF+POP) and an LDESC region 10+8n, so
trip 16 keeps configuration under one byte per covered
element for a single stream; footprint 64 keeps the pattern
from describing less than a line of traffic (the mem.c
50-byte scan declines on footprint).**

Alternatives: (a) Trip-only threshold -- rejected: a
16-iteration byte scan (16-byte footprint) would configure
for less than a line. (b) Footprint-only -- rejected: a
4-iteration stride-64 walk has footprint 256 but only four
triggers to amortise config/POP and descriptor-stack traffic.

### 95. Region discipline: edge-split POP, late config/POP

**Choice: region = natural loop; config in the unique
preheader segment; POP on every edge leaving the region
scope, edge-split where the exit predecessor branches
conditionally (shared cleanup exits are the corpus norm).
Balance is verified by CFG depth dataflow at plan time and
again by the stream checker over emitted instructions.
Config and POP schedule after the segment's trigger
descriptors (trigger ids are window-relative to the
pre-config / pre-POP window) and after mailbox
captures/publishes (ruling 89 ordering; config writes no
hand, so capture slots cannot shift). Calls inside a region
are allowed: pfsp balance is preserved across calls (ABI
ruling 36) and callee regions balance themselves. Returns
and indirect branches inside the scope decline the region.
Longjmp/exception unwinding/coroutine switches that abandon
frames must save and restore pfsp alongside SP (runtime
obligation, isa-encoding.md section 7.12); compiler regions
balance on every normal path.**

Alternatives: (a) POP in exit blocks -- rejected: shared
cleanup exits execute POP on paths that never configured, or
twice on paths that already popped (mem.c shape). (b) POP in
the exit predecessor segment without splitting -- rejected:
executes on the staying edge too. Edge splitting costs one
JMPX (8 bytes) per shared exit, counted in emission metrics.

### 96. LDESC grouping, sparse slots, unrelated bases

**Choice: D9 LDESC-first applied as: the largest same-base
group of at least two descriptors configures by one LDESC
(group base materialised at the minimum group offset,
templates carry per-descriptor offsets); remaining
descriptors take sparse LDESC slots (valid=0) filled by
PFCONF, so one PUSH-equivalent window shift covers the
region. A single stream is PUSH 1 + PFCONF (PFCONF without
PUSH would clobber caller id 1). A multi-stream region with
no same-base pair is PUSH n + PFCONF per stream. Slot order
is first-trigger program order.**

Alternatives: (a) Multiple LDESCs, one per base group --
rejected: each LDESC pushes its own window shift, ids
renumber between groups and POP accounting multiplies.
(b) Compact slots instead of sparse -- rejected for the
mixed-base case: the sparse slot is the PFCONF descriptor's
window position; compacting would need a second push.
Sparse slots are never minted for declined candidates.

### 97. Lane interaction: no trigger pinning

**Choice: stream triggers and configuration are not pinned
to lane 0 (resolving the open 4d interaction). The
descriptor window is thread-global (section 7.10), trigger
descriptors are fiber-less, and descriptor allocation order
is lane-independent program order; the address phase follows
its source lane as in 4d. PFCONF/LDESC placement follows
each base value's lane (local hand, window, fiber, or remote
hand-0 read), writes no hand and leaves the chain value
unchanged. Stream consumers do not force lane-0 exports in
hand assignment or partition cut accounting.**

Alternatives: (a) Pin trigger address chains to lane 0 --
rejected: disturbs 4d partitioning for no architectural
reason; the window has no per-lane state to protect.
(b) Per-lane windows -- not the architecture; would need an
ISA change.

### 98. Kind=3 one-off shape; no stream priming

**Choice: kind=3 is emitted only as a one-off prefetch
where the address is known in an earlier segment of the same
block than its unconditional demand load (the call-gap
shape: capture address, call, load), so the fill can start
across the gap. It allocates no result slot, breaks
reuse+offset chaining in contract analysis, and does not
count toward LDA equalisation. Streams are not primed with
kind=3 at config time: the demand trigger is already the
earliest legitimate trigger, and priming a possibly
zero-trip or early-exit range touches memory the program
may not legitimately touch.**

Alternatives: (a) Prime every stream at config -- rejected
above; also costs 6 bytes per stream. (b) One-off prefetch
for conditional/cross-block demand -- rejected on the same
legitimacy ground.

### 99. Stream fallback order and bisection flag

**Choice: `-dagger-alloc-streams=off` is the bisection flag
(`-dagger-alloc=off` baseline never emits streams, and is
byte-identical to 4d). Fallback order: ordinary value
homing runs before stream-plan removal -- a segment failure
unrelated to streams must not lose the plan (a directed
single-stream loop needs one homing retry on its first
attempt). Stream-plan removal precedes block fallback of a
config/trigger/POP segment and follows checker failure in a
stream segment or stream corruption
(`-dagger-alloc-corrupt=stream`), because pfsp balance is a
whole-function property. Regions whose scope contains a
fallback block decline at plan time; other regions survive
unrelated block fallback.**

Alternatives: (a) Stream removal as the first escalation
step -- rejected by the directed-test evidence above: it
silently un-configures streams for ordinary allocation
failures. (b) Block fallback under a live plan -- rejected:
memory-home expansion emits no config/POP/trigger, breaking
balance and granularity agreement.

### 100. 2D tile limits and store patterns

**Choice: 2D tiled form only where both trips are proven
and fit the 64x64 encoding and the inner stride equals the
element size (form-1 row addresses are j*element_size);
otherwise the inner loop falls back to a per-row 1D stream
where provable. One trigger load carries one stream id, so
a tile larger than 64x64 cannot be split across descriptors
without unrolling -- recorded limitation. Store-only affine
patterns decline in v1 (intent is load-triggered only,
counted as store-only declines); where a store walks the
same pattern as a configured load stream, the descriptor
intent is read-for-ownership. Identical patterns with
different element sizes stay separate descriptors:
granularity latches per descriptor and triggers must agree.**

Alternatives: (a) Split oversize tiles by unrolling the
inner loop in the allocator -- rejected: code duplication
belongs to the IR optimiser. (b) Store-triggered streams --
not in the ISA v1 intent model.

### 101. Aligned producer-set admission shapes (section 6.3 attack 2)

**Choice: guaranteed admission is join dep-groups and the
loop-carried shape with an aligned preheader producer; chained
admission is the same covering set in one alias class with no
class-0 may-alias store or gap store preceding. Every admission
requires exact CFG path checks (every entry path passes a member;
no non-member may-alias store or accessible gap store can be last
producer on any path) and static full byte cover by every member.
Partial-cover aligned sets, conditional in-loop producers whose
previous-iteration instance is also a candidate at a different dep,
and sets needing STPAD insertion to align deps all downgrade.**

Alternatives: (a) Insert STPAD to align misaligned join producers
-- rejected for now: pads perturb every other dep/link in the
region and the corpus has no such shape; revisit if a corpus load
prices it. (b) Frontier-head chained proof without full cover --
rejected: walk truncation at link 0 makes exhaustion unprovable
without the visited-set argument full cover provides.

### 102. Alias metadata claim scope (section 6.3 attack 3)

**Choice: noalias-parameter disjointness is claimed against known
objects (frame/global) and other formal arguments only, never
against a loaded pointer. Alias-scope claims require single-scope
lists on both sides. TBAA claims require access types in different
subtrees of the scalar type tree; struct-path offset reasoning and
multi-scope lists make no claim. Metadata ids overflow (more than
15 scopes/tags in a function) encodes no claim rather than
truncating.**

Alternatives: (a) Full BasicAA/MemorySSA in the backend -- rejected:
the final descriptor stream (slot/gap/PEI accesses, STA positions)
is not visible to IR analyses (ruling 74 precedent); the metadata
facts are imported, the proof stays in the allocator. (b) Claiming
noalias disjointness against loaded pointers -- rejected as
unsound: the loaded value could have been based on the argument
through memory.

### 103. Callee summary claim scope (section 6.3 attack 4)

**Choice: summaries claim only (a) no-write callees clobber
nothing, (b) a global load survives a call whose summary writes
neither that global nor an argument publish-proven to be another
object, and (c) va_start gaps do not clobber global/restrict loads.
Frame and unknown-pointer loads keep the blanket downgrade after
any writing callee; chained mode keeps treating all gap stores as
frontier pollution; guaranteed dep across a call is never claimed.
Aggregate returns over 16 bytes count as an argument-0 write (the
hidden sret pointer), even though no IR store exists.**

Alternatives: (a) Frame-load survival when the frame address was
published only in known slots -- rejected for now: escape accounting
through globals and prior calls is not complete enough to price
against the corpus gain (zero loads). (b) Chained across a no-write
callee -- rejected: callee slot/template stores still snapshot into
frontier[0], so the walk head is not the caller's.
