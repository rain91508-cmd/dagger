# Open-source status — verified 2026-12-19 (GitHub / project pages, live check)

CORRECTION to the report: the earlier statement "no open-source
compiler release found" for STRAIGHT was WRONG. Correct it wherever
it appears (viability/ecosystem section, could-not-verify list,
summary). The accurate statement is per-case below.

## STRAIGHT — YES, software stack open, dormant since Feb 2022, no RTL
GitHub organisation `straight-dev` (github.com/straight-dev) has
6 public repositories, all last updated February 2022:
- `llvm` — LLVM fork carrying the STRAIGHT compiler backend
- `toolchain` — toolchain repo (C)
- `musl` — the musl libc port for STRAIGHT
- `env` — Docker environment (2 stars, the org's most-starred repo)
- `sasm2` — "An assembler for STRAIGHT" (Go)
- `onikiri2` — the lab's fork of the simulator
Source: https://github.com/orgs/straight-dev/repositories
(live-checked 2026-12-19: 6 repositories listed with the names,
languages and Feb 2022 update dates above).

Upstream simulator: `onikiri/onikiri2`
(github.com/onikiri/onikiri2) — public, cycle-accurate processor
simulator, created 2015-03-14, 442 commits, 38 stars, 32 forks,
LICENSE.md present (license classified "Other / NOASSERTION" by
GitHub). This is the "STRAIGHT-onikiri2" simulator the Register
Bridging paper (ICCD 2025, ref [20]) calls "publicly available"
and built on.

NOT released for STRAIGHT: no RTL — neither the ISCAS 2023 chip
RTL nor the FPL 2020 soft-core RTL was found in any public repo.

## Clockhands — NO release found
GitHub repository search for "clockhands processor": 0 results
(live-checked 2026-12-19). No public release of its cycle-accurate
simulator, first-step compiler, or FPGA implementation was found.
Its conventional baseline IS open, but that is not Clockhands:
RSD (github.com/rsd-devel/rsd) — 32-bit RISC-V OoO superscalar
soft processor, SystemVerilog, Apache License 2.0, copyright
Ryota Shioya and RSD contributors — is the open RISC-V core the
Clockhands FPGA comparison is built against.

## Register Bridging (ICCD 2025) — NO separate release found
It is a decode-stage modification inside onikiri2. The base
simulator is public (above); no repository containing the
bridging modification itself was found.

## TURBULENCE — NO release found
Built on the open-source GPGPU-Sim 4.0.1 (RTX 2060 config), but
no release of the TURBULENCE modifications, or of the manually
converted PTX→TURBULENCE programs its DATE 2023 paper describes,
was found.

## QueueCore / QC-2 — NO code release found
The University of Aizu project page
(u-aizu.ac.jp/~benab/research/projects/QueueCore/) describes a
complete toolchain under development — compiler, assembler,
functional and cycle-accurate simulator, hardware design — but
offers no code download.

## TRIPS / EDGE — historical free distribution, not a living open-source project
MoBS 2007 (Yoder et al., "Software Infrastructure and Tools for
the TRIPS Prototype"): "The current release package of ttools is
TRIPS Tools, Version 1.0. It is freely available by means of a Web
distribution page." Contents: C and Fortran cross-compilers,
binary utilities, ISA and cycle-accurate simulators, performance
analysis tools, source for hand-optimised routines. Explicitly
NOT included: system software / resource manager, system
simulator, debugger, and hardware-specific components.
x86/Linux only. No living repository and no RTL release found.

## WaveScalar — NO release found. Mill — NO (patents/vendor material only, no shipped silicon, no code).

## Bottom line for the page
The only usable open artifact in the distance-based family today
is the STRAIGHT software stack (straight-dev LLVM fork + toolchain
+ musl + sasm2 assembler) plus onikiri2 — enough to reproduce
STRAIGHT / Register-Bridging-style simulation work. It has been
untouched since February 2022, carries ~0 stars, and includes no
RTL. Clockhands, TURBULENCE, and Bridging itself have no public
code. This softens, but does not remove, the ecosystem-viability
criticism: a compiler release exists, it is just dormant,
unmaintained-looking, and software-only.
