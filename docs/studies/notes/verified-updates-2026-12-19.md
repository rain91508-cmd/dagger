# Verified updates from user-supplied full texts (2026-12-19)

The user supplied the full texts of the two papers that were previously
abstract-only / unverified. Replace the "unverified" / "abstract-only"
hedges for these two papers with the body-verified facts below.
The other two missing papers (TURBULENCE IEICE extended version,
DOI 10.1587/transinf.2024EDP7203; CoDA Euro-Par 2026,
DOI 10.1007/978-3-032-35248-4_10) could NOT be obtained by the user —
keep them flagged as unverified / not obtained.

## 1. Register Bridging — ICCD 2025 (DOI 10.1109/ICCD65941.2025.00103) — NOW BODY-VERIFIED

Yang, Koizumi, Li, Sugita, Yamauchi, Shioya, Kadomoto, Irie,
"Register Bridging: A Lightweight Microarchitectural Approach for
Skipping Overhead Instructions in Distance-Based ISA Processors",
ICCD 2025, pp.682–689.

- Abstract claim confirmed in body: 41.9% of relay (RMOV) instructions
  bypassed on average; performance improved by up to 5.7%.
- Method: small circular buffer at decode. Each entry = 1 valid bit +
  the RMOV's source distance. A consumer whose operand points at an
  RMOV queries the buffer (index = tail − distance); on a hit its
  operand distance is corrected to initial distance + queried result,
  bridging it directly to the earlier semantically equivalent producer
  so it can execute in parallel with / instead of through the RMOV.
  On a miss it executes normally — bridging is best-effort,
  performance-only, never correctness-critical.
- Rollback: the circular buffer is simply cleared/discarded; its
  contents are not essential to correctness, unlike an RMT which must
  be precisely restored. Explicit contrast with RMT in paper §III-B:
  RMT is correctness-critical for the whole instruction lifecycle;
  bridging buffer is decode-only, cache-like, size set by budget.
- Motivation data: RMOV-induced waits rise from 6.7% of all
  operand-unready waits at fetch width 4 to 19.4% at fetch width 16,
  extreme case 54.0%. Adding execution units alone does not fix this.
- Evaluation: STRAIGHT-onikiri2 cycle-accurate simulator (public,
  github.com/straight-dev/onikiri2), latest optimizing STRAIGHT
  compiler from the STRAIGHT authors. Benchmarks: 401.bzip2,
  605.mcf_s, 619.lbm_s, 657.xz_s, CoreMark — representative regions,
  ~10M instructions each (function-granularity measurement sections
  with stated iteration counts). Configs: fetch width 4/6/8/12/16,
  front latency 6 cycles, ROB 256/640/1024/2048/4096, 8-component
  TAGE, 8192-entry 4-way BTB, RAS 16, L1I/D 128 KiB 8-way 3-cycle,
  L2 8 MiB 16-way 12-cycle, main memory 80 cycles, 64-bit registers,
  127 unified logical registers, physical registers "enough".
  Execution units FW4: Int×4, Float×2, Load×2, Store×1, iMul×1,
  iDiv/fDiv×1; FW6–16: Int×8, Float×4, Load×3, Store×2, iMul×2,
  iDiv/fDiv×1; FW16(A) adds more (Int×12, Load×5, Store×4, iMul×3).
  Baselines: Baseline (conventional STRAIGHT) and Baseline-EU+
  (Baseline + 1 extra integer EU).
- Buffer-size sensitivity (16-fetch + extra EUs, full-width entries):
  bypassed RMOV ratio = 30.4% @8 entries, 44.0% @16, 52.4% @32,
  54.6% @64, 54.7% @128. Diminishing returns beyond 32 entries;
  no noticeable IPC gain beyond 32. At 128 entries / full width
  (Bridge-Opt, relaxed constraints) bridging beats Baseline-EU+
  across almost all configurations.
- Entry-width sensitivity (32 entries fixed): 5-bit entry width
  gives a high bypass ratio on most benchmarks and +3.0% average IPC
  vs Baseline-EU+; wider entries can slightly hurt (401.bzip2 drops
  going 5→7 bits: long-distance RMOVs bridged speculatively are
  often invalidated by branch mispredictions and crowd the pipeline).
- Recommended configurations (paper Table III):
  * Lightweight: entry width 4+1 bits, 16 entries, buffer 80 bits
    (10 bytes), 2 extra registers.
  * Performance-oriented: entry width 5+1 bits, 32 entries, buffer
    192 bits (24 bytes), 2 extra registers.
- Recommended-config results: at 6-fetch (Apple M1-derived model)
  neither bridging config nor Baseline-EU+ significantly improves
  IPC (front-end bound), but operand-unready waits fall 3.4%
  (lightweight) and 8.0% (performance) on benchmarks where bridging
  is effective. At 16-fetch with extra EUs, the performance config
  improves IPC by 1.9% to 5.7% vs Baseline, and the conclusion
  reports operand-unready waits reduced by up to 11.8%.
  In the size-sensitivity study bridging gave up to +5.3% IPC over
  Baseline and +4.7% over Baseline-EU+.
- lbm_s is the weak case throughout: RMOV waits average <0.1% there
  (long FP dependency chains dominate), so bridging gains little.
- Scope limit, explicit: evaluated ONLY on STRAIGHT (onikiri2 +
  STRAIGHT compiler). The paper says the idea is orthogonal and
  "can be readily integrated" with Clockhands/TURBULENCE, but no
  Clockhands evaluation exists in the paper. No area/power synthesis
  numbers — hardware cost is argued in bits only.

## 2. ISCAS 2023 STRAIGHT silicon (DOI 10.1109/ISCAS46773.2023.10181614) — NOW BODY-VERIFIED

Amano, Kadomoto, Mitsuno, Koizumi, Shioya, Irie, Sakai,
"An Out-of-Order Superscalar Processor Using STRAIGHT Architecture
in 28 nm CMOS", ISCAS 2023, pp.1–5.

- First real STRAIGHT chip; fabricated 28 nm CMOS; confirmed to
  correctly execute real programs (CoreMark, Dhrystone).
- Chip specs (paper Table I and Fig.2): 32-bit STRAIGHT ISA;
  8-wide fetch, 6-wide issue, 8-wide commit; ROB 128 entries;
  physical registers 256 entries; scheduler 32 entries;
  issue ports int×4, mul/div/load/store×2 (per Fig.2 caption:
  int 4, mul/div/load/store 2); I-cache 32 KiB 2-way, D-cache
  8 KiB 2-way; branch predictor 64K-entry gshare, BTB 8K entries,
  RAS 16 entries; fetch 32 bytes/cycle.
- Physical: chip size 1.8 mm × 2.7 mm = 4.86 mm² (Table I "Area
  4.86 mm²"), mostly standard cells, only I-cache is SRAM macros.
  Supply voltage 1.0 V.
- Measured on the manufactured chip (memory system via FPGA board,
  Xilinx Zynq-7000 XC7Z020): maximum operating frequency during
  benchmark runs 375 MHz; power consumption 0.93 W while running
  CoreMark; performance 6.17 CoreMark/MHz and 5.59 DMIPS/MHz.
- Timing-closure caveat, stated in the paper: place-and-route under
  typical conditions at 800 MHz constraints had worst negative slack
  0.43 ns, from which the authors say the processor "was confirmed
  to operate at maximum of 1.2 GHz" in P&R terms, but the
  manufactured chip's measured maximum frequency in benchmark runs
  was lower (375 MHz) "due to the lack of optimization of the power
  supply design, such as clock gating and power gating".
  Present 375 MHz as the measured silicon result and 1.2 GHz only
  as the P&R timing estimate — never as a measured chip frequency.
- Area/recovery comparison vs a conventional RISC processor of
  comparable parameters (synthesis/P&R/logic simulation, Fig.7):
  register allocation unit area −77% (the text also gives ratios
  ~0.23×–0.25× in the figure), ROB area −49% (~0.51×),
  recovery cycles in CoreMark −75%. No increase in critical path /
  no reduction in maximum operating frequency from the STRAIGHT
  mechanism.
- Front-end note: an 8-way conventional RMT would need 24 read
  ports + 8 write ports; STRAIGHT replaces it with adders
  proportional to front-end width (linear area/power scaling).
  ROB stores only one RP and one SP value for recovery (plus the
  excepting oldest instruction's info: PC/RP/SP/LQ ptr/SQ ptr/
  ROB ptr), instead of a register-map update history.
- Comparison baselines named for chip scale: BROOM and SonicBOOM
  (conventional chips of similar size typically 2–4-wide front-end).

## Status after this update

Full-text verified core family: STRAIGHT MICRO 2018, ICCD 2021,
CC 2023, FPL 2020, Clockhands MICRO 2023, Register Bridging
ICCD 2025, ISCAS 2023 silicon.
Still NOT obtained (user confirmed they cannot get them; keep
flagged as unverified, do not invent results):
- TURBULENCE extended journal, IEICE Trans. E108-D No.6
  pp.558–569 (2025), DOI 10.1587/transinf.2024EDP7203.
- CoDA, Euro-Par 2026, LNCS 16781 pp.136–150,
  DOI 10.1007/978-3-032-35248-4_10.
