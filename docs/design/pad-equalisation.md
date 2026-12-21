# Primitive: PAD — Positional Equalisation by Frontier Bump

Status: **primitive, recorded 2026-12-20. Not yet ruled as part of the DAGGER design; unevaluated.**
Origin: proposed by Chen Peng, 2026-12-20; analysis in the DAGGER study chat of the same date.
Used by: the register hands (Clockhands base), and `lsq-hands.md` (STPAD).

## Problem

Every positional (distance-based) naming scheme has the same
invariant: **at any control-flow join, for every hand whose contents
are still referenced after the join, all incoming paths must have
advanced that hand by the same count.** If one path writes a hand
three times and the other once, a post-join distance names different
values on the two paths, and the encoding is meaningless.

STRAIGHT paid this in path-length equalisation (NOPs) plus phi
placement moves; its join component measured ~6% of dynamic
instructions (Clockhands §2.2.3 trace study). Clockhands localised
the cost — only destination-bearing instructions advance a hand, and
only per hand — but a path that writes a hand fewer times must still
be padded to match, traditionally with dummy writes (real
instructions that copy some reachable value purely to advance the
pointer). Dummy writes cost fetch bandwidth, an issue slot, a
register write port, and bypass activity — to produce a value nobody
reads.

## The primitive

**PAD hand, n** — advance `RP[hand]` by n, writing nothing.

- The n skipped slots are **dead by construction**: the compiler's
  distance bookkeeping after the join counts them, and no correct
  program references them. (A reference into a skipped slot is a
  compiler bug of the same kind as a wrong distance; the scheme
  already trusts the compiler at that level, and no hardware check is
  added.)
- Cost per unbalanced join is **one instruction**, independent of the
  count difference: equalisation goes from O(difference) dummy writes
  to O(1) per join per hand. The residual dynamic cost is
  proportional to the number of unbalanced joins, not to path-length
  differences.
- PAD is front-end-only work: no source operand, no write port cycle,
  no bypass traffic. Decode recognises it; allocation adds n to one
  pointer.
- **Recovery is free**: RP restore from the ROB entry covers PAD like
  any other allocation; a PAD on a wrong path leaves nothing to undo
  beyond the pointer.

## What PAD does not save: window space

A skipped slot consumes physical window exactly like a written one
(the sizing law is window = max distance + ROB span, regardless of
slot contents). Heavy padding therefore still eats register-file
reach and can push live values out of the distance window sooner,
buying relays elsewhere. PAD makes equalisation cheap in *time*; the
*space* price is unchanged. Consequence for the compiler: prefer
hand-assignment tricks (Clockhands §6.3 style) or a spill when the
required pad is long — for space reasons, not instruction-count
reasons.

## Encoding

- The dsthand field selects the hand; the distance/immediate field —
  unused, since PAD has no source — carries n.
- v1 caps n at D (the per-hand distance window, 16 at the base design
  point) per PAD: a pad longer than the window is almost always a
  sign the value should have been spilled instead. The rare longer
  case is two PADs. (Function-entry alignment is the one plausible
  use for a wider immediate; revisit if it materialises.)

## The store-hand form: STPAD

`lsq-hands.md` uses the same primitive on the memory hands:

- **STPAD n** bumps *both* the STA and STD frontiers by n in one
  instruction — the two counts must never diverge, or ordinal
  STA/STD pairing breaks — minting n null entry pairs.
- PAD-minted nulls are null **unconditionally at decode** and are
  genuinely born ready: complete immediately, commit as no-ops, and
  read as non-producers to any load naming their position. This
  distinguishes them from *predicated* entries (a conditional store
  allocated on every path with a valid bit), whose readiness is
  predicate-resolved AND (null OR address/data ready). PAD handles
  branch-form conditionals (real store in the taken branch, STPAD in
  the other); predicated allocation handles non-branch conditionals.
- An analogous LQ bump exists for conditional loads' queue position,
  but a load additionally needs a defined value in its destination
  slot — PAD alone does not equalise loads. See `lsq-hands.md`.

## Where PAD applies

- Register hands at joins with unequal per-hand write counts, where
  the hand is live across the join. (Hands whose contents die at the
  join need no equalisation at all.)
- STA/STD hands at joins with unequal store counts (STPAD).
- Loop preheaders / function entries, to align a hand or queue
  frontier to the position the body or callee convention assumes.

## Open questions

- n cap: D, or a wider immediate (see Encoding).
- Whether PAD should be allowed to target several hands at once
  (a hand-mask form): saves instructions at joins where several
  hands are unbalanced, at encoding cost. v1: single-hand only.
- Interaction with the allocation stall rule: a PAD that would push
  a frontier within D of the oldest in-flight reference must stall
  like any allocation — stated here so it is not forgotten in the
  microarchitecture.

## Reconciliation (2026-12-21): encoding widths and memory-hand semantics

The ISA outline (isa-outline.md) fixes PAD's encoding parameters
and extends its semantics to the memory hands:

- **Widths.** The hand field is 4 bits (16 hands), and n ≤ 31:
  the distance width is 5 bits, and PAD cannot mint entries
  beyond a hand's addressable reach. The 16-bit PAD form is
  op 4 · hand 4 · n 5 · rsv 1. (Earlier text above assumed the
  pre-outline hand/distance widths; the equalisation argument is
  unaffected — it depends on counts, not on the width of n.)
- **Memory hands.** Hands 13/14/15 are the global LDA/STA/STD
  hands (lsq-hands.md, isa-outline.md). PAD on hand 14 is the
  STPAD form described above: it advances STA and STD together,
  minting null store pairs, born ready. PAD on hand 13 mints null
  load entries (a conditional load's null entry carries the null
  value, per the conditional-load rule in lsq-hands.md). PAD on
  hand 15 advances STD alone.

## Reconciliation (2026-12-21): O13 ruled — PAD semantics pinned

isa-encoding.md §7.6 (O13, ruled 2026-12-21, option (a)) pins
the semantics this note left open, superseding the last
sentence above:

- **Lane.** PAD is fiber-less and carries no lane field; for
  the per-lane hands 0–12 it advances the hand of the
  fiber-select cursor's lane (established by the join
  prologue's SETF), takes effect in dispatch order, and does
  not move the cursor. Hands 13/14 are global. Hand 0
  advances over rotating slots only.
- **PAD 14 (STPAD)** null pairs carry no alias class and no
  chain link and update no per-class frontier; chain walks
  pass through them stepping by 1.
- **PAD 13** null load entries are born ready with the null
  value, trigger no stream, and take no anchor or
  class-frontier snapshot.
- **PAD 15 is illegal** — STD advances only together with
  STA (PAD 14), or ordinal pairing desynchronises. The
  "advances STD alone" reading above is withdrawn.
