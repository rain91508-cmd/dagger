# ISA Outline — DAGGER Instruction Set Architecture

Status: current design state, December 2026. This note fixes the
encoding-level decisions the design notes below it depend on
(fiber-issue.md, clustered-lanes.md, lsq-hands.md,
pad-equalisation.md, prefetch-streams.md). Where a design note and
this outline disagree, the outline is the later record.

## Basics

Variable length in 16-bit parcels: instruction lengths are 16, 32,
48, or 64 bits. Length is decoded from parcel-0 bits [1:0]
(00 = 16, 01 = 32, 10 = 48, 11 = 64). User-mode only. Scalar
integer and floating-point, in 64-bit slots.

There is no register renaming. Operands name their producers by
(hand, distance) in a rotating register space; parallelism is
carried by fibers (fiber-issue.md), not discovered from a renamed
stream.

## Source operand — 10 bits

Every full source operand is 10 bits:

    [locality 1][hand|lane 4][distance 5]

A hand's register pointer (RP) points at the most recent write to
that hand. A destination write advances the RP, then stores.
Distance 0 names the most recent write, counting back from the RP.

- locality = 0: a hand of the executing lane (hand field, 0–15).
- locality = 1: the low 3 bits of the 4-bit field are a lane id
  (the top bit is 0); the operand reads that lane's hand 0, in its
  rotating window only. Remote reads of specials are illegal.
  Distance counts back from the producer lane's hand-0 write
  counter as of the consuming instruction's program point;
  hardware binds the absolute slot at dispatch (no per-fiber
  anchor snapshot, no fork event in the ISA —
  ambiguity-rulings.md ruling 1, user-confirmed 2026-12-22).
  Lane count is an implementation
  parameter (1–8); naming a lane beyond it traps illegal
  (ruling 3). A fiber-less form's local source reads in the
  cursor lane/fiber (ruling 5).

A "short" source form exists in one 32-bit frame (see Layout
frames): hand 4 + distance 3, local only.

## Hands

Per lane:

- Hand 0 — the mailbox: the lane's interlane window, plus the
  special registers (below).
- Hands 1–12 — general rotating hands.

Hands 13, 14, 15 are shared globally across all lanes. The LSQ is
central, so there is one memory-order sequence for the thread, and
the memory hands are its interface:

- Hand 13 — LDA: load addresses.
- Hand 14 — STA: store addresses.
- Hand 15 — STD: store data.

In destination position, hands 13–15 are write-only (an address or
data phase write; see Memory below). In source position, hands
13–15 form one combined load-result window: an operand naming hand
h (13 ≤ h ≤ 15) at distance d reads the load result at combined
distance

    (h − 13) × 32 + d,    range 0–95,

counting result-allocating load descriptors allocated since
the target load's descriptor. Prefetch-only descriptors
(kind = 3, below) allocate no result slot and are not
counted, so hand-13 phase ordinals and load-result distance
diverge by exactly the kind = 3 population. A load's address
is short-lived (hand 13, reach 32) while its result is
long-lived (the window, reach 96); the
asymmetry is deliberate, and it is why the window spans three hand
numbers while each address hand spans one.

## Hand 0 layout and the special registers

Hand 0 distances 0–27 are rotating slots. Distances 28–31 are the
specials:

| Distance | Special |
|---|---|
| 28 | LR (link register) |
| 29 | SP (stack pointer) |
| 30 | current fiber register |
| 31 | const 0 |

The special test is `hand == 0 && distance ≥ 28`; it sits on the
rare side of the decode, and distance bookkeeping is uniform across
all hands with no offset for hand 0.

Demoted out of the operand space: the TLS pointer and the lane id
are read via 16-bit special-read move instructions (RDTLS/RDLANE
family). RDCURSOR belongs to the same family: it reads the
fiber-select cursor for context save (SETF restores it).
RDPC belongs to the same family: it writes the address
of the RDPC instruction itself into the fiber register, and is
the code-model primitive — PIC addressing is RDPC plus the
ordinary immediate forms. The frame pointer is not architectural — the ABI is
omit-frame-pointer. PAD on hand 0 advances RP0 over the rotating
slots only; the specials are absolute and unaffected.

Special write policy: a special is written as the side effect of
its owning instruction, or by one designated instruction class —
never freely through the destination field.

- LR: written by CALL, as a side effect, and by the
  designated SETLR form (arbitrary value, for context
  restore / longjmp).
- SP: written by the stack-adjust opcode class
  (incremental) and by the designated SETSP form
  (arbitrary value, for stack switching).
- TLS pointer: written only by the designated thread-setup
  instruction (SETTLS).
- Const 0: never written.
- Fiber register: never a SPEC destination (it is the default
  destination; see below).

All specials except the reserved encoding are readable by any
operand.

## User-mode CSRs and rounding

A minimal user-mode CSR mechanism (RDCSR/WRCSR, in the SYS64
group) gives the thread a small set of architectural registers
at the RISC-V addresses: `fflags` (0x001, the five sticky IEEE
exception bits), `frm` (0x002, the dynamic rounding mode),
`fcsr` (0x003, the combined view), and the read-only 64-bit
counters `cycle` / `time` / `instret` (0xC00–0xC02), and the
stream-descriptor stack pointer/bound `pfsp` / `pflimit`
(0x7C0/0x7C1, custom range; see Prefetch streams), and the
trap CSRs `tcause` / `tfaddr` / `tepc` / `tvec` / `tcursor`
(0x7C2–0x7C6, custom range; see Traps and squash below).
Everything else is reserved; reading an undefined CSR or
writing a read-only one traps. These are user-mode registers, not
privileged control state — the OS interface remains a call.
RDCSR writes the value to its placement fiber's register;
WRCSR takes its value from a source operand. CSR state is per
thread, and saving/restoring fcsr across a context switch is
the runtime's job via these instructions (full inventory
below, isa-encoding.md §7.12).

The rounding model mirrors RISC-V's two halves. FP arithmetic
forms carry a static rounding-mode field (RNE/RTZ/RDN/RUP/RMM),
with one value — DYN — selecting the dynamic mode in `frm`, so
`fesetround` is honoured by default. The forms with no room
for a mode field (RR3 FMA, the FCVT conversions) are
always-dynamic: they round per `frm`. FP operations accumulate
their IEEE exception flags into `fflags`, precisely with
respect to flush. (Encoding detail: isa-encoding.md §5.4,
§7.9.)

## Destination

An instruction writes its placement fiber's register by default —
no encoding. Where a destination field exists (32-bit forms and
up) it is 6 bits: mode 2 + payload 4.

| Mode | Meaning |
|---|---|
| 00 FIBER | Fiber register only. The payload is MBZ; nonzero is illegal (ruling 4). |
| 01 DUAL | Fiber register **and** the next slot of hand `payload`. Payload 0 publishes to the lane's mailbox (export with continuation). |
| 10 HAND | The next slot of hand `payload` only; the fiber register is unchanged (a tap, or a terminal export). |
| 11 SPEC | A special destination. Only SP is legal, and only from the stack-adjust class; every other SPEC encoding is illegal. |

16-bit forms have no destination field: fiber register only, or a
fixed function defined by the format.

There is no flags register. A compare writes its predicate as an
ordinary value (FIBER or DUAL mode); a branch consumes it as an
ordinary operand.

## Fiber placement — the fiber-select cursor

There are up to 8 lanes (implementation parameter, 1–8) × 32 fibers per lane. Fiber-select is an 8-bit
auxiliary register (lane 3 + fiber 5) holding the current fiber
cursor.

Every fiber-bearing instruction carries either a relative delta or
(in long forms) an absolute 8-bit fiber, and every fiber-bearing
instruction re-bases the cursor to its own fiber. Deltas are
forward only, modulo 32 within the lane; a backward placement
re-anchors with an absolute form or SETF. The breadth-first stream
makes +1 the common delta.

Discipline: every multi-predecessor block, every call-return
continuation, and every function entry begins by establishing the
cursor — a 16-bit SETF, or a long absolute instruction — before
any relative form appears. Within a block, the compiler tracks the
cursor by linear scan. The cursor is
branch-checkpointed by hardware (below), but that restores
the branch-point cursor on squash, not the redirect target's:
any redirect still lands on a block whose prologue
re-establishes the cursor before a relative form executes. On
a trap the cursor is saved to `tcursor` and restored by
TRET, which makes resume at an arbitrary PC exact — the one
case the prologue discipline cannot cover.

Descriptors (Memory, below) are fiber-less: they carry no
placement and do not move the cursor.

## Layout frames

Usable bits after the 2-bit length code: 14 / 30 / 46 / 62. Every
row sums exactly to its instruction length (length code included
in the totals in parentheses).

### 16-bit (14 usable)

| Form | Fields |
|---|---|
| CHAIN | op 5 · delta 1 · funct 3 · imm 5 |
| SETF | op 4 · absolute fiber 8 · rsv 2 |
| PAD | op 4 · hand 4 · n 5 · rsv 1 |
| BR.S | op 5 · delta 1 · offset 8 — tests the chain value |
| TAP.S | op 5 · delta 1 · dst hand 4 · rsv 4 |
| RDSPEC | special-read moves (RDTLS / RDLANE / RDPC / RDCURSOR family) |
| LDOP / STOP | memory descriptors (see Memory) |

### 32-bit (30 usable)

| Form | Fields |
|---|---|
| RR | op 5 · delta 2 · dst 6 · src1 10 · src2-short 7 |
| RI | op 5 · delta 2 · dst 6 · src1 10 · imm 7 |
| BR | op 5 · pred src 10 · offset 15 |
| CALL | op 4 · offset 26 |
| LDOP.X / STOP.X | extended memory descriptors (see Memory) |

Control forms (BR, CALL) carry no fiber field: a branch or call
terminates the cursor's fiber, and the compiler emits it where the
cursor already sits. BR carries no bias-prior field — its
offset is 15 bits (O11 ruled (split), isa-encoding.md §11);
prior/target-set fields for the (parked) branch-prediction
partition (branch-prediction.md) are reserved only in the
48-bit-and-above control forms, MBZ in v1.

Chain-implicit three-source operations live in the RR/RI frames:
FMA accumulates the chain value (the fiber register is its third
operand), and select takes its predicate from the chain value.

### 48-bit (46 usable)

| Form | Fields |
|---|---|
| RR | op 6 · abs fiber 8 · dst 6 · src1 10 · src2 10 · funct 6 |
| RI | op 6 · abs fiber 8 · dst 6 · src1 10 · imm 16 |
| LI | op 6 · abs fiber 8 · dst 6 · imm 26 |
| FP | the RR frame, rounding mode 3 taken from funct |
| BR.CMP | op 6 · delta 3 · src1 10 · src2 10 · offset 14 · prior 3 (MBZ in v1) |
| RR3 | op 5 · delta 3 · dst 6 · src1 10 · src2 10 · src3 10 · rsv 2 |

RR3 is the only three-source frame. It carries a delta, not an
absolute fiber — that is what pays for the third source.

### 64-bit (62 usable)

| Form | Fields |
|---|---|
| LI | op 6 · abs fiber 8 · dst 6 · imm 42 |
| PFCONF | op 6 · abs fiber 8 · stream 3 · base src 10 · stride 16 · form 2 · count 12 · rsv 5 |
| LDESC | op 6 · abs fiber 8 · cnt 3 · base src 10 · rsv 35, + n 64-bit literal templates |
| CALL.X / indirect | op 6 · abs fiber 8 · target src 10 · target-set id 4 (MBZ in v1) · offset 32 · rsv 2 |

Length buys operands: 0–1 constrained sources at 16 bits, one full
plus one short at 32, two full at 48/64, three only at 48 via RR3.
What never appears at any length: a fiber-register source
specifier (the fiber register is read as the hand-0 special at
distance 30), a remote destination, and a flags field.

## Memory: descriptors plus hands

A load/store operation is split into a descriptor and hand
writes.

The descriptor is a dispatch-time, fiber-less instruction. When
it dispatches it allocates an LSQ entry in program order; a load
descriptor also snapshots the current STA frontier into its entry
as the load's anchor, and records the contract fields (below).
The address phase (a write to hand 13 for a load, hand 14 for a
store) and the store-data phase (a write to hand 15) arrive as
later hand writes from ordinary instructions. Binding is at
dispatch: the machine pairs each memory-hand write with its
pre-allocated entry and tags the writing instruction; the value
fills the tagged entry at completion, in any order across lanes.

Exceptions are recorded in the LSQ entry and delivered at the
descriptor's retire — precise, at the load/store instruction,
never at the reader. Readers of a faulting load's result are
younger instructions and are flushed as usual. The one
carve-out is the prefetch-only descriptor (kind = 3, below),
which drops silently on any fault.

Descriptor encodings:

| Form | Fields |
|---|---|
| LDOP / STOP (16) | op 4 · size 2 · kind 2 · mode 2 · stream 3 · rsv 1 |
| LDOP.X / STOP.X (32) | op 5 · dep 6 · mode 2 · size 2 · kind 2 · stream 3 · reuse 1 · offset 9 |

(size = B/H/W/D; kind = sign-extend / zero-extend / FP /
prefetch-only. For stores, kind is unused and stream is 0 in
v1; the store descriptor's class field occupies the
stream/kind positions — see Alias-class chains.)

Kind = 3 is the **prefetch-only descriptor** (O15 ruled
2026-12-21 — isa-encoding.md §7.5): a software-prefetch
access that allocates an LSQ/LDA entry (its address phase
binds by ordinal as usual) but no result slot and no value,
so it is excluded from load-result distance counting. Its
stream field is live — stream = 0 is a one-off prefetch,
stream ≠ 0 is one-off plus a stream trigger (binding and
granularity latching as for load descriptors). It takes no
anchor or class-frontier snapshot, requires mode = none
(dep MBZ; size is the fill-granularity hint and, when
triggering, the stream element size), drops silently on any
fault, fills only from cacheable pages (non-cacheable/MMIO
drops, RFO intent included), and retires on fill-issue, not
fill-return. Its reuse form binds positionally to the
preceding load descriptor's address plus offset and awaits
no address phase.

Reuse (extended form only): with the reuse bit set, the
descriptor binds to the preceding load/store address entry plus a
signed 9-bit offset instead of awaiting a new address write. This
is base reuse for field access: one hand-13 write, then a run of
descriptors walking a struct's fields. Reuse chains restart at
block boundaries, like the fiber-select cursor, and exceptions
stay per-descriptor (kind = 3 excepted: it drops on fault).
Because a reuse descriptor allocates a load result with no
address write, load-result distance (above) counts
result-allocating descriptors, not address writes — and not
kind = 3 descriptors, reuse or otherwise.

Hands 13–15 are global, so descriptor allocation order across all
lanes is the thread's single memory order, and a load's contract
may name any older store in the thread, whichever lane produced
it.

## Contract modes (per load)

The mode field selects how the load's producer is resolved. These
are contracts, not hints: a hint would keep the LSQ's CAM, and
eliminating the CAM is the point (lsq-hands.md).

| Mode | Meaning |
|---|---|
| none | No older in-window store can alias. The value comes from the memory hierarchy only. |
| unknown | Wait for the STA drain to reach the anchor, then access memory. |
| guaranteed | The named store is the per-byte sole producer among older stores. Hardware checks exactly that store and byte-merges with memory on partial overlap. The name is anchor − dep-distance in the 32-bit form; at 16 bits it is hardwired to the anchor store (the newest older store — the dominant forwarding case). |
| chained | Resolve by walking the per-class store chain (below), collecting per-byte coverage, ending at live-in memory. |

## Alias-class chains (chained mode)

The compiler's alias analysis partitions the program's accesses
into at most 16 alias classes — may-alias connected components.
Class 0 is reserved by the ISA as global/unknown, and by ABI rule
any store that escapes the analysed region is class 0. Classes
1–15 are the compiler's; the hardware treats the ids as opaque.
Class assignment is the compiler's (the alias-analysis pass that
builds the chains and selects contract modes); components above
15 are merged into class 0, least valuable first.

Each store's descriptor carries its class (4 bits, in the store
descriptor's otherwise-unused stream/kind field positions) and a
link. The link is the offset in STA positions from the store's
own position down to the newest on-chain store of its class
strictly below it, or head if there is none. A store is on-chain
if it is a candidate for at least one chained load of its class;
an off-chain store's link is its entry link to the newest
on-chain store below it. Link encodings:

- 16-bit STOP: a 2-bit field — head / offset 1 / offset 2 /
  extended (use STOP.X).
- 32-bit STOP.X: the 6-bit dep field. STA depth is 64 positions,
  so 6 bits spans the whole queue and a link can always reach any
  predecessor.

Hardware keeps a per-class frontier table: 16 entries × (7-bit
position + valid bit) = 128 bits, updated at store allocation and
checkpointed per branch. A chained load snapshots its walk starts
at allocation — the load names no store by distance. A class-k
load (k ≠ 0) snapshots **both frontier[k] and frontier[0]** at
allocation, at the same point as its anchor (younger stores on
either chain are never walked), and walks its own chain and
class 0's chain as a **merge-walk** (the dual walk, k∪0 — the
price of the ABI boundary with unanalysed code; O14, ruled
2026-12-21 — isa-encoding.md §7.5, §9.3): the two chains
interleave by decreasing STA position, always stepping the
newer chain head, so the walk is a single-chain walk over the
union and the newest covering store wins per byte — covered
bytes are never overwritten by an older store, so a newer
class-0 store covering bytes 0–3 is never shadowed by an older
class-k store covering all 8. The walk compares real addresses
per byte, stops at full byte coverage, takes still-uncovered
bytes from memory once both chains exhaust, stalls at an entry
on either chain whose address (or covering data) has not
arrived, and degrades to drain behaviour (unknown mode's wait
set) past a walk budget, unchanged for the merged walk. A
class-0 chained load walks chain 0 only; 16-bit chained loads
are class-0 only and start from the frontier[0] snapshot. Null
entries (PAD pairs) pass through on either chain. Predicated allocation is
deferred (O12, ruled 2026-12-21): conditional memory operations
compile by branch+PAD equalisation, so no predicated entries exist
in v1 (isa-encoding.md §7.5, §11).

Correction on the record: this supersedes the single global chain
with per-load candidate sets originally described in
lsq-hands.md. One predecessor link per store cannot encode
per-load candidate sets — on a single global chain the walked set
is the union of all chained loads' candidates (three stores
S1 `*p`, S2 `*q`, S3 `*r` with loads for q and p anchored at S3
force either an unsound skip of S2 or a walk through it for the p
load). Per-class chains restore per-class walked and waited sets.

## PAD

PAD hand, n advances a hand's RP by n, minting null entries — the
join-equalisation primitive (pad-equalisation.md). The hand field
is 4 bits and n ≤ 31 (the distance width). PAD is fiber-less,
takes effect in dispatch order, and does not move the
fiber-select cursor; for the per-lane hands 0–12 it advances the
hand of the cursor's lane (the join prologue's SETF establishes
that lane), while hands 13/14 are global (O13, ruled
2026-12-21 — isa-encoding.md §7.6). Semantics on the memory
hands:

- PAD on hand 14 advances STA and STD together (the STPAD of
  lsq-hands.md), minting null store pairs, born ready. Null
  pairs carry no alias class and no chain link and update no
  per-class frontier; chain walks pass through them stepping
  by 1, and a guaranteed load naming one reads from memory.
- PAD-advanced rotating slots and PAD13 null results read as
  zero (ruling 2).
- PAD on hand 13 mints null load entries, born ready, each
  carrying the null value (zero) in its result slot — the conditional
  load's null entry under the branch+PAD strategy (O12;
  lsq-hands.md). No stream trigger, no anchor or
  class-frontier snapshot pair.
- PAD on hand 15 is illegal: STD advances only together with
  STA (PAD 14), or ordinal pairing desynchronises.

## Prefetch streams

PFCONF (64-bit, above) configures a stream descriptor: the access
pattern is a compiler-static fact (affine 1D and 2D tiled forms in
v1), the descriptor carries a 3-bit stream id, and hardware owns
timing and degree. Count fields are value−1 encodings (1D:
1–4096 elements; 2D: tiles to 64×64, larger tiles split across
the 7 stream descriptors), and element granularity comes from
the triggering descriptor's size field (a kind = 3 descriptor
with stream ≠ 0 triggers like a load), not from PFCONF
(O9 ruled — isa-encoding.md §7.7). The trigger fires at
descriptor allocation, latching granularity there; watermark
advance is the implementation degree policy, monotonic and
capped at the pattern total (ambiguity ruling 24).
Triggering an invalid descriptor, a mismatched element size,
or any stream before pfsp/pflimit are configured is a
contract violation, not a trap (ruling 25). Prefetches are
non-binding fills only.

Descriptors live on a memory-backed stack (accepted
2026-12-21): the stream id indexes a window of 7 descriptors
at `pfsp` (CSR 0x7C0, bound `pflimit` 0x7C1, set by the
runtime at thread start). PUSH n / POP n (16-bit SYS forms)
shift the window so each region allocates ids locally
(entering region pushes, count set by its own need; caller
high ids spill and resume on POP, low ids stay visible);
descriptors pushed out of the window are preserved in stack
memory with their watermarks and resume on POP, so streams
survive calls and — via a runtime window writeback (PUSH 8)
plus pfsp/pflimit save/restore — context switches. Spill
writeback is commit-ordered (whole window image coherent at
PUSH/POP/LDESC commit; WRCSR pfsp refills with no writeback)
and stream ids bind to absolute stack slots at dispatch.
PUSH/LDESC overflow traps cause 5 with no state change; POP
has no underflow trap or top bound — an unbalanced POP is a
contract violation with unspecified hint contents (rulings
26–29). LDESC bulk-loads n descriptors from
literal templates in the instruction stream (one runtime
base plus per-template offsets) in a single dispatch slot.
Descriptor state remains hint state: stale or forged
contents cost coverage, never correctness — prefetches fill
only from cacheable pages, never MMIO.
See prefetch-streams.md and isa-encoding.md §7.10.

## Traps and squash — checkpoint or commit

ISA-visible state is in exactly one of two classes
(isa-encoding.md §7.11, O16 ruled): **checkpointed by
hardware** at branch dispatch and restored on squash, or
**commit-point-only** — speculative updates never become
visible and the state changes only at retire, in program
order. Hand values need no value checkpointing: they are
shadowed in the ring (Clockhands-style), speculative writes
take fresh positions, and restoring RP on squash makes the
shadowed values current again; allocation stalls rather
than wrap onto a slot a live checkpoint can still name.
Load-result slots are positional the same way. The
checkpoint inventory is: hand write counters/RPs,
STA/STD/LQ pointers and epochs, the alias-class frontier
table, `pfsp`, fiber head state (head position + chain
value — the fiber is the replay unit), the fiber-select
cursor, `frm`, and LR/SP/TLS. Commit-point-only state
includes `fflags` accumulation (precise under flush),
descriptor fault delivery at retire, stores applying to
memory, descriptor-stack spill writeback, and writes to
`pflimit`/trap CSRs. Stream-descriptor window contents are
hint state in neither class; losing them on squash is hint
loss only.

Traps are precise at the trapping instruction's commit
point (descriptor retire for load/store faults — the fault
lands on the descriptor, never the reader). Trap state is
CSRs: `tcause` (illegal instruction, load fault, store
fault, ECALL, EBREAK, descriptor-stack overflow,
instruction-fetch fault — cause 6, including odd PC, ruling 7),
`tfaddr`, `tepc` (faulting instruction/descriptor, or next
instruction for ECALL/EBREAK), `tvec` (handler PC, set by
the runtime at thread setup), and `tcursor` (saved cursor).
Trap entry squashes younger speculation, writes the trap
CSRs, sets PC := `tvec` and cursor := 0; the handler
establishes its own cursor. There is one save set and no
nesting protection — a handler that may trap saves the trap
CSRs first. TRET (a SYS form) returns: PC := `tepc`,
cursor := `tcursor`, resuming mid-block.

## Context switch and ECALL ABI

Stack switching and context save/restore are runtime
conventions over existing instructions — no dedicated
save/restore instruction (isa-encoding.md §7.12, O17
ruled). SETSP/SETLR (designated SYS forms, SETTLS-style)
write arbitrary SP/LR; RDCURSOR reads the fiber-select
cursor and SETF restores it. The per-thread inventory a
switch accounts for: hand windows' live subset (ABI's
callee-saved choice; restored by republishing values in
write order so distances match), fiber chain values,
cursor, SP/LR/TLS, resume PC (saved return address +
indirect jump), `fcsr`, `pfsp`/`pflimit` plus the
descriptor-window writeback, and the trap CSRs (`tvec`
per thread; the rest only for a switch inside a handler).
Counters are monotonic and never restored. longjmp is
SETSP + SETLR + pfsp restore + indirect jump; a coroutine
switch is the live subset saved at a call boundary plus
SETSP to the other stack.

ECALL (tcause = 3) transport is pinned: the caller
publishes up to six arguments then the syscall number
last into the cursor lane's mailbox hand, so at ECALL
distance 0 is the number and distances 1–6 are arg0–arg5;
the handler publishes one return value to hand 0 before
TRET, read at distance 0 on resume; errors are
negative-errno style ([−4095, −1] = −errno). Syscall
numbers are runtime-defined.

## Design notes

- `fiber-issue.md` — fibers, head-only wakeup, speculative head
  issue, the two-tier scoreboard.
- `clustered-lanes.md` — clustered compute lanes, ISA-visible lane
  assignment.
- `lsq-hands.md` — the positional LSQ and the dependence contract
  (its queues are hands 13–15 here).
- `pad-equalisation.md` — PAD and positional equalisation.
- `prefetch-streams.md` — compiler-configured prefetch streams.
- `branch-prediction.md` — the compiler/hardware branch-prediction
  partition (parked).
- `ambiguity-rulings.md` — Sail-modelling ambiguity verdicts
  (2026-12-22), the review surface for items 1–20.
- `speculative-structure-sweep.md` — the structure inventory and
  its dispositions.
