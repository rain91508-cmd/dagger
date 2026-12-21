# DAGGER — DAG-Guided Execution without Renaming

DAGGER is a rename-free out-of-order processor architecture project.
It improves on the existing distance-based, rename-free lineage
(STRAIGHT, Clockhands, Register Bridging, TURBULENCE).

## Thesis

The compiler lays the program's dataflow DAG out explicitly, in
topological order. Each instruction's operands reference their
producer nodes directly — in the base design, by register hand plus
intra-hand distance, building on Clockhands — so the hardware
executes the DAG as written. There is no register renaming and no
Register Alias Table (RAT): false (WAR/WAW) dependencies are
structurally impossible because no architectural register name is
ever reused for a different value, and physical destinations are
allocated sequentially by construction.

## Base design point

- Clockhands-style partitioned register hands (starting point:
  H = 4 hands, D = 16 entries per hand), one hand reserved for
  stack pointer / arguments, one for loop constants and
  callee-saved values.
- Register Bridging built in from the start, not bolted on: a
  small decode-stage circular buffer redirects consumers past
  relay (RMOV) instructions to the original producer.
- Out-of-order backend per the design notes below (fiber-based
  issue, clustered lanes, positional LSQ); recovery is a
  register-pointer restore from the ROB, not a RAT
  checkpoint/restore.

## Design notes

Architecture ideas under development live in `docs/design/`
(recorded as ideas, not yet ruled as the design):

- `isa-outline.md` — the ISA outline: operand scheme,
  fiber-select placement, layout frames, memory hands and
  descriptors, contract modes, alias-class chains. This is the
  encoding-level design's current state.
- `fiber-issue.md` — compiler-formed dependence chains (fibers)
  with head-only wakeup, replacing the CAM issue queue.
- `clustered-lanes.md` — per-lane compute + register files with
  ISA-visible lane assignment via the fiber id.
- `lsq-hands.md` — positional LQ/STA/STD hands with
  compiler-assigned, contract-based load/store dependencies.
- `pad-equalisation.md` — the PAD/STPAD frontier-bump primitive
  that keeps positional counts path-invariant at joins.
- `prefetch-streams.md` — compiler-configured prefetch pattern
  registers with hardware-controlled degree and timing.
- `branch-prediction.md` — the compiler/hardware partition for
  branch prediction: stated priors and target sets, learned
  mapping retained.
- `speculative-structure-sweep.md` — closure record of the
  speculative / CAM / multiport structure inventory: what each
  structure became under the ideas above, and the corrections
  made on the way.

## Lineage and prior art

- H. Irie et al., "STRAIGHT: Hazardless Processor Architecture
  without Register Renaming", MICRO-51, 2018.
  DOI: 10.1109/MICRO.2018.00019
- T. Koizumi et al., "Compiling and Optimizing Real-World Programs
  for STRAIGHT ISA", ICCD 2021, pp.400–408.
- T. Amano et al., "An Out-of-Order Superscalar Processor Using
  STRAIGHT Architecture in 28 nm CMOS", ISCAS 2023.
  DOI: 10.1109/ISCAS46773.2023.10181614
- T. Koizumi et al., "Clockhands: Rename-free Instruction Set
  Architecture for Out-of-order Processors", MICRO-56, 2023.
  DOI: 10.1145/3613424.3614272
- F. Yang et al., "Register Bridging: A Lightweight
  Microarchitectural Approach for Skipping Overhead Instructions
  in Distance-Based ISA Processors", ICCD 2025.
  DOI: 10.1109/ICCD65941.2025.00103
- R. Matsuo et al., "TURBULENCE: Complexity-Effective Out-of-Order
  Execution on GPU with Distance-Based ISA", IEEE Computer
  Architecture Letters, 2023/2024.
  DOI: 10.1109/LCA.2023.3289317; extended version: IEICE Trans.
  Inf. & Syst. E108-D(6), 2025. DOI: 10.1587/transinf.2024EDP7203
- S. Sugita et al., "CoDA: Constraint-Based Distance Adjustment
  Optimization for Distance-Based ISAs", Euro-Par 2026, LNCS.
  DOI: 10.1007/978-3-032-35248-4_10

## Open design agenda

From the DAGGER study of the lineage (December 2026), in the
order the literature leaves them open:

1. Register Bridging integrated into a Clockhands-style design
   (Bridging is published only for STRAIGHT).
2. Floating-point hand organisation, and vector/SIMD support —
   unspecified in the distance-based literature.
3. Atomics and multiprocessor memory ordering (the published
   musl port removed atomics and ran single-threaded).
4. Privileged architecture and OS story: trap frames, context
   switch, virtualisation, debugger/unwinding over
   distance-referenced state.
5. Code density: a compressed encoding, and static code size
   (the literature reports dynamic counts only).

## Upstream code

Upstream open-source code is NOT vendored into this repository.
It is cloned separately on the development machine (whss5,
`/Local/chenpeng/dagger-upstream/`); see UPSTREAM.md for the
repos, URLs, and verified bring-up status.
