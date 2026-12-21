# OoO speculative / CAM / multi-ported structures — inventory for redesign

## Summary

Every modern out-of-order core is, in inventory terms, the same small set of questions asked in parallel every cycle, each embodied in a CAM, a multi-ported RAM, or both:

| Run-time question | Structure that answers it |
|---|---|
| “Which waiting instructions just became ready because this physical register was written?” | Issue-queue wakeup CAM (or ready-bit / matrix equivalent) |
| “Which architectural register name now means which physical register, and which physical registers are free?” | Rename map table (RAT) + free list |
| “What is the current value of physical register *p*?” (× ~2 per issued instruction) | Physical register file (PRF) |
| “May I commit yet, and what must be undone if the instruction at the head faulted / was mispredicted?” | ROB |
| “Is there an older in-flight store to my address, and may I execute before older store addresses are known?” | Load/store queues + store-set / memory-dependence predictor |
| “Which in-flight instructions die if this branch was mispredicted?” | Branch masks, branch-order buffer, rename checkpoints |
| “Is this line / translation present, and where?” | Cache tag arrays, TLBs, snoop filter/directory |
| “Who else needs this result *this cycle*, without going through the register file?” | Bypass/forwarding network |

Headline verified capacities (vendor primary sources unless flagged):

- **ROB:** Intel Golden Cove 512, Lion Cove 576; AMD Zen 4 320, Zen 5 448; Arm Neoverse V2 “320+ OoO window”, Cortex-X3 320 / X4 384; XiangShan Kunminghu (KMH) 160 entries (with µop compression, up to 6 µops/entry); Apple Firestorm ~630 *(secondary, microbenchmark-measured — AnandTech)*.
- **Schedulers / issue queues:** Zen 5 integer 88 (unified ALU) + 56 AGU + FP 3×38, pre-scheduler queue 96 (AMD Hot Chips); Zen 4 integer 4×24 + FP 2×32; Neoverse V2 multiple independent queues, SX/MX 22 entries, VX 28 entries (Arm Hot Chips); KMH integer 4×24, FP 3×18, Mem 16.
- **PRF:** Zen 5 int 240 (+192 flags) / vector 384; Zen 4 int 224 / FP 192; Golden Cove int 280 / FP 332 *(secondary — Intel did not disclose at Architecture Day)*; KMH int 224 / FP 192 / vector 128.
- **LSQ:** Zen 4 LQ 88 documented (136 measured) / SQ 64; Zen 5 SQ 104, LQ ~202 *(measured, secondary)*; Golden Cove LQ 192 / SQ 114 *(secondary)*; KMH LQ 72 / SQ 56.
- **TLB:** Zen 5 L1 DTLB 96 fully-associative / L2 DTLB 4,096; Neoverse V2 L1 DTLB 48 fully-associative; KMH L1 DTLB 48 fully-associative, L2 TLB 2,048.

**Critical caveat that applies to almost every port count below:** vendors publish *capacities and widths* (rename/dispatch/retire per cycle, execution ports) but almost never publish PRF read/write port counts, RAT port counts, or LSQ comparator counts for current cores. Where a port count is not in a cited source it is marked **unverified**; a *derived lower bound* (e.g. “≥2 reads per issued instruction in a read-after-issue design”) is labelled **inferred**, not published. The one fully inspectable port count in this report is XiangShan's (open RTL/docs).

Confidence: capacities above = **verified (index)** from vendor Hot Chips / manuals as cited per section. PRF/RAT/LSQ internal port and comparator counts for Intel/AMD/Arm commercial cores = **mostly unverified** — see “Could not verify”.

---

## Findings

### 1. Issue queue / reservation stations — CAM wakeup

**Function / what it stores.** Per entry: opcode/FU class, destination physical-register tag (preg), 1–3 source preg tags, a ready bit per source, age/order information, immediate/payload, PC/ROB index, branch mask (see §6), and load/store queue indices for memory ops. Two storage styles: *data-capture* (entry also holds operand values when they arrive — classic Tomasulo / older Intel) vs *non-data-capture / read-after-issue* (entry holds only tags; operands are read from the PRF after issue). Arm explicitly describes Neoverse V2 as “Physical register files, read after issue” and “Late read of physical register file – no data in IQs” (Hot Chips 2023). XiangShan likewise reads the PRF in a separate RegFile-read stage after issue.

**Search / comparison performed.** Wakeup: when a producer completes (or is issued, in speculative wakeup), its destination preg tag is broadcast on one tag bus per writeback/result port; **every entry compares every source tag against every broadcast tag** — i.e. comparators ≈ entries × sources/entry × result buses. A match sets that source's ready bit. Select: a priority/age arbiter picks up to *issue-width* ready entries per cycle, usually oldest-first. Palacharla, Jouppi & Smith (ISCA 1997) modelled wakeup and select (and bypass) as the structures whose delay grows fastest — wakeup delay with a quadratic term in window size × issue width — and proposed dependence-queues to simplify them. That scaling statement is the canonical citation; it is a *delay model from 1997*, not a measurement of a current core.

**Update events.** Enqueue at dispatch (in order); ready-bit set on tag match (writeback wakeup) or earlier on producer issue (speculative wakeup — cancelled via `og0/og1Cancel`-style signals in XiangShan if the producer misses its expected latency, e.g. load cache miss); entry freed on issue; whole entries invalidated on branch-mispredict / exception flush matching their branch mask / ROB index.

**Run-time question.** *“Which instructions are waiting for this result tag, and, of the ready ones, which oldest set may use the free execution ports this cycle?”*

**Capacities — at least two designs:**

| Design | Organisation | Entries | Source |
|---|---|---|---|
| AMD Zen 4 | Distributed: 4 integer schedulers + FP schedulers | Int 4×24 = 96; FP 2×32 = 64; total 160 | AMD Software Optimization Guide, via secondary summary |
| AMD Zen 5 | More unified: one ALU scheduler, separate AGU scheduler, 3 FP schedulers; “Unified with age matrix … simplifying pick” | ALU 88; AGU 56; FP 3×38 = 114; FP pre-scheduler (non-scheduling) queue 96 | AMD Hot Chips 2024 (primary) |
| Intel Golden Cove | Unified scheduler + separate load/store schedulers (secondary reporting) | ~192 total widely reported; Intel itself **did not disclose** scheduler/PRF sizes at Architecture Day | WikiChip Fuse reporting Intel disclosure (primary for the *non*-disclosure); sizes = secondary, **flagged** |
| Intel Lion Cove | Split integer vs vector schedulers (first split since P6), plus non-scheduling queues behind schedulers | LLVM model: int 110, vector 180, store-data 48, memory 72 — **compiler model, not a vendor hardware disclosure; treat as unverified for hardware** | Intel Tech Tour slides via secondary; LLVM schedule model |
| Arm Neoverse V2 | “Multiple independent Issue Queues, some with dual pickers” | SX/MX queues 22 entries (was 20); VX queues 28 (was 20); other queues not sized in the deck | Arm Hot Chips 2023 (primary) |
| XiangShan KMH V2 | Distributed by FU type | Int 4×24 = 96; FP 3×18 = 54; Mem 16; each IQ module 2 enqueue / 2 dequeue ports, speculative + writeback wakeup, AgeDetector oldest-first select | XiangShan User Guide + Design Docs (primary, open) |

**Non-CAM / reduced-CAM wakeup in production and literature:**

- **Age matrix (select, not wakeup) — Zen 5:** AMD's “unified with age matrix” is a triangular bit-matrix of relative ages (entry *i* older than entry *j*) used for oldest-first *pick*. It replaces a priority-encoder chain, not the tag compare. Whether Zen 5 wakeup itself is CAM tag-compare or ready-bit indexed is **not disclosed — unverified**.
- **Ready-bit / preg-indexed wakeup (RAM, not CAM):** at rename, an instruction whose source preg is already marked ready in a *physical-register ready table* (1 bit per preg, RAM-indexed by preg number) dispatches as ready; only not-ready sources need wakeup. On writeback, the broadcast still must find waiters — implementations either keep the CAM compare, or invert it with a *waiter/wakeup matrix* (preg × IQ-entry bit matrix: producer completion reads its matrix row and sets those entries' ready bits). The matrix form trades CAM comparators for a (PRFs × IQ entries)-bit array and its wiring; a 2026 SPAA study of RISC-V backends describes exactly these two canonical options (CAM tag broadcast vs bit-matrix cleared by completion events) and notes both scale poorly, CAM in comparators/broadcast, matrix in array size/wiring. XiangShan's documented design is the hybrid used by most open cores: entries hold `srcState` ready bits, set by wakeup signals carrying the preg number, with speculative wakeup from issue and writeback wakeup as backstop.
- **Dependence chains / queues (literature):** Palacharla et al.'s dependence-queue proposal (instructions chained behind their producer; only queue heads are wakeup/select candidates); Raasch, Binkert & Reinhardt, “A Scalable Instruction Queue Design Using Dependence Chains” (ISCA 2002) — a 512-entry segmented queue using dependence-based promotion between segments achieves 55–98% of a monolithic 512-entry CAM queue's performance with much shorter wakeup wires.
- **Non-scheduling queues (production, capacity without CAM cost):** Zen 4/5's FP NSQ (64 → 96 entries) and Lion Cove's non-scheduling queues hold renamed µops *in order, not considered for execution*, feeding the real schedulers as space frees. This is the industry's main practical answer to CAM scaling: make the *searching* structure small, and put the *buffering* in a FIFO. Neoverse V2's late vector rename after the NSQ (per Chips and Cheese reporting on Zen 5's analogous trick) even delays PRF allocation for queued ops. **Flagged secondary for the rename-timing detail.**

**Published power/area cost of wakeup.** No current vendor publishes a % for a current core (see §9). Literature numbers, all for 1990s–2000s designs and repeatedly re-cited: wakeup+select energy ≈ **18% of core energy (Alpha 21264), 19% (Pentium Pro), up to 40% (Pentium 4)** — as reported in Vandierendonck et al., “By-Passing the Out-of-Order Execution Pipeline…”; and “IQ power accounts for 20–25% of total chip power” as cited in Sharkey et al., ISLPED 2005. **Use these only as order-of-magnitude historical evidence, not as Zen 5 / Lion Cove figures — unverified for any current design.**

### 2. Register renaming — RAT, checkpoints, free list

**Function / stores.** *Speculative (frontend) RAT:* for each architectural register (x86-64: 16 GPR + flags + vector regs, handled as separate maps in AMD/Intel; AArch64: 31 GPR + NZCV + 32 vector), the preg number of its youngest in-flight writer (or the architectural preg if none). *Architectural / retire RAT:* same, but only committed mappings — used to rebuild the speculative RAT after a flush that has no checkpoint. *Free list:* FIFO/queue of unallocated pregs; allocation at rename, freeing at retire of the instruction that overwrote the old mapping (the old preg is freed when its overwriter retires, not when it executes).

**Ports (per rename width W).** A W-wide renamer needs, per cycle: up to 2–3 source-RAT reads + 1 destination read-modify-write per instruction (≤3W reads, W writes to the speculative RAT), W free-list pops, W ROB allocations, plus intra-group bypass/dependence logic so instruction *i+1* in the same rename group sees instruction *i*'s new mapping (this bypass network, not the RAM itself, is usually the critical path; Palacharla modelled rename dependence-check delay as growing with W). **Exact RAT/free-list port counts for Intel/AMD/Arm current cores: not published — unverified.** The structure is small (≈32–80 entries × ~8–9 bits) so it is normally built from flip-flops/latches with many effective ports rather than as an SRAM.

**Checkpointed vs replicated.** 
- *Checkpointed RAT:* a full copy of the speculative RAT (+ free-list head pointer, + branch-history/RAS state) taken at selected branches; recovery = restore one checkpoint (1–few cycles) instead of walking the ROB. Arm Neoverse V2: “Rename … Increased from 5 to **6 total checkpoints**” (Hot Chips 2023, primary). XiangShan KMH: “Recovery via checkpoint + rollback”, with a 256-entry Rename Buffer (RAB) holding per-instruction rename state so recovery can also roll back allocation-by-allocation.
- *Per-instruction replicated / walk-back:* every ROB entry stores the *previous* preg it displaced; recovery walks the ROB backwards restoring mappings — O(window) cycles. Classic extreme: Alpha 21264 kept a rename snapshot per ROB entry (80) enabling single-cycle recovery at any point (textbook/lecture source, **secondary**); MIPS R10000 kept 4 snapshots matching its 4 outstanding speculative branches (same source).
- Modern x86 cores' exact scheme (checkpoint count, walk vs restore) is **not disclosed — unverified** for Golden/Lion Cove and Zen 4/5.

**Update events.** Rename (per instruction, in order); checkpoint taken at a (predicted) branch's rename; checkpoint freed when that branch resolves correctly/retires; restore on mispredict; architectural RAT updated at retire.

**Run-time questions.** *“What is the newest physical name for this architectural register?” / “Give me a fresh physical register nobody else is using.” / “What did the names look like just after that branch?”*

### 3. Physical register file (PRF)

**Function / stores.** The actual values: one wide word per preg (64-bit integer + flags handling varies; 128/256/512-bit vector in a separate file in most designs). Holds both committed (architectural) and speculative values in a *merged* PRF (industry-standard since Sandy Bridge); a preg is garbage once no RAT/checkpoint/ROB entry references it.

**Capacities (verified / flagged):**

| Design | Integer PRF | FP/vector PRF | Flags/other |
|---|---|---|---|
| AMD Zen 4 | 224 | 192 (512-bit capable) | flags ~126–238 reported inconsistently — **flag as uncertain** |
| AMD Zen 5 | 240 | 384 | flags 192 (AMD Hot Chips table) |
| Intel Golden Cove | 280 *(secondary)* | 332 *(secondary)* | Intel did not disclose at Arch Day |
| Intel Lion Cove | ~290 *(secondary, measured)* | ~406 *(secondary, measured)* | mask ~166 *(secondary)* |
| Arm Cortex-X3 / X4 | not published by Arm in TRMs found — **unverified** | — | — |
| XiangShan KMH | 224 × 64b | 192 × 64b (FP), 128 vector | open docs (primary) |

**Read/write ports.** **Not published for any current Intel/AMD/Arm core — unverified.** What can be stated honestly:
- *Inferred lower bound (not a published number):* a read-after-issue design issuing *I* instructions/cycle with 2 sources needs up to 2I PRF reads/cycle unless it banks, replicates, or bypasses heavily; write ports ≥ number of result buses that can complete in one cycle. Neoverse V2's disclosed result buses — **4 × 8-byte integer + 3 × 16-byte FP/SVE result buses** (Arm Hot Chips) — are the closest vendor-published proxy for its PRF write-port demand.
- *Open-design data point:* XiangShan Yanqihu (V1) tutorial slides label the integer register file **14R8W** (14 read, 8 write ports) for a 6-wide machine — a citable illustration of how extreme true multi-porting gets, from the XiangShan ASPLOS'24 tutorial deck. KMH V3 port counts should be read from the RTL, not assumed equal.
- *Textbook anchor:* a plain 4-wide machine already needs 8R/4W, and “port count drives area and power” super-linearly — standard teaching material, not a vendor figure.

**Banking / clustering / replication strategies (the standard escapes, all in production somewhere):**
1. *Split files by type* (int / FP-vector / flags / mask) — every current design above; each file only serves its own pipes.
2. *Banking by preg LSBs with conflict stalls/replay* — used in GPUs and some vector files; in latency-critical int files, more common is…
3. *Replication / clustering:* duplicate the file per cluster, write all copies, read locally (Alpha 21264: two int clusters, each with a replicated register file, 4R4W per bank per the TRIPS comparison paper; cross-cluster result costs +1 cycle). Modern analogue: Zen's int/FP split and Lion Cove's split int/vector register files with separate schedulers, explicitly presented by Intel as allowing each side to scale/power-gate independently (**secondary reporting of Intel's rationale**).
4. *Register cache / operand cache:* small fully-ported cache in front of a banked main file (used in several commercial cores historically; presence in a specific current core = **unverified** unless cited).
5. *Move elimination & zeroing idioms at rename* (XiangShan documents move elimination explicitly): a renamed move needs no PRF read, no execution port, and sometimes no new preg — directly cuts PRF read traffic.
6. *Bypass-first operand delivery:* many operands never read the PRF at all because they are forwarded (see §8); PRF read ports are sized for the *residual* demand.

**Area/power share.** No vendor-published PRF+bypass % for a current core was found — **unverified** (see §9 for the older literature).

**Update events.** Write on result writeback (per result bus); read at issue/regfile-read stage; preg returned to free list at retire of its overwriter.

**Run-time question.** *“Give me, this cycle, the values of up to ~2×(issue width) named physical registers, and accept up to ~(result-bus count) new values.”*

### 4. ROB (reorder buffer)

**Function / per-entry state.** A circular FIFO, allocated in order at rename/dispatch, retired in order at the head. Per entry (typical, from open designs — BOOM/XiangShan RTL and textbook descriptions agree): valid, complete/executed bit, exception flag + cause, is-branch / mispredict bit, destination preg, *old* (displaced) preg to free at retire, PC (often stored once per rename-group row to save area), branch mask or checkpoint id, load/store queue indices, store flag (SQ entry must drain at retire), speculative bits. It stores **status and names, not data** in PRF-based designs (data-in-ROB was the R10000/Pentium-4-era alternative).

**Capacities:**

| Design | ROB entries | Retire width | Source |
|---|---|---|---|
| Intel Golden Cove | 512 | 8 µops/cyc *(secondary)* | Intel Arch Day via WikiChip Fuse (primary for 512) |
| Intel Lion Cove | 576 | 12/cyc | Intel Tech Tour slides (via secondary transcription) |
| AMD Zen 4 | 320 (160/thread SMT2) | 8 entries/cyc | AMD Opt Guide via secondary |
| AMD Zen 5 | 448 (224/thread SMT2) | 8-wide dispatch/rename/retire | AMD Hot Chips 2024 (primary) |
| Arm Neoverse V2 | “320+ OoO window” | 8-wide retire | Arm Hot Chips 2023 (primary; exact ROB depth not stated — **do not quote 320 as exact**) |
| Arm Cortex-X3 / X4 | 320 / 384 | — | Arm disclosures via secondary summaries |
| Arm Cortex-X925 | ~768 claimed as “2× instruction window” vs X4 | 10-wide dispatch | Arm launch material says 2×; 768 = secondary inference — **flagged** |
| Apple Firestorm (A14/M1) | ~630 | — | **Secondary only** — AnandTech microbenchmark measurement; Apple publishes nothing |
| XiangShan KMH V2 | 160 (each entry can compress up to 6 µops) | 8/cyc | XiangShan Hot Chips 2024 + User Guide (primary) |

**How retirement/recovery read it.** Retirement reads only the *head* (up to retire width): complete? exception? — so the retire read is a narrow, banked-by-width FIFO read, **not** a CAM search. Recovery is the opposite: a mispredict/exception must invalidate *all entries younger than X* — implemented by pointer arithmetic on the circular buffer (tail reset to the branch's ROB index + freeing via checkpoints/walk), not by associative search, **except** where a branch mask is broadcast to ROB/IQ/LSQ entries to kill matching entries in place (see §6). The one genuinely associative ROB-adjacent structure in Intel cores is the separate **Branch Order Buffer** (Golden Cove 128 entries, Lion Cove 180 — **secondary, Chips and Cheese table**), which tracks branches in order so the *oldest unresolved* branch and recovery point can be found.

**CAM content?** Essentially none in the ROB proper in modern designs — that is a deliberate design choice (ROB = RAM/FIFO + pointers). Flush matching is done with *age comparisons* (ROB index vs flush index, with wrap bit) in each downstream structure, which is a comparator per entry but on a small index, not a full CAM.

**Update events.** Allocate at rename; complete bit set at writeback (indexed write by ROB id — RAM write, not search); exception bit set by execution/LSU; retire at head; bulk invalidate on redirect.

**Run-time question.** *“What is the oldest in-flight instruction, has it finished, and did anything go wrong — i.e. what may become architectural now?”*

### 5. LSQ, memory disambiguation, TLB

#### 5a. Load queue / store queue

**Function / stores.** LQ per entry: address (virtual and/or physical, often partial bits early, full after translation), size/mask, destination preg (loads), address-valid, data-valid/executed bits, ROB/age index, exception/replay state, store-set id (SSID). SQ per entry: address, store data (held in the SQ until retire in most designs — the SQ *is* the speculative store data buffer), data-valid, address-valid, committed/retired bits. Stores write cache only after retire; loads may execute speculatively past older stores with unknown addresses.

**Searches (this is the second great CAM of the core):**
1. **Store-to-load forwarding (load executes):** load's (physical) address is associatively compared against **all older SQ entries** — comparators ≈ SQ entries × load ports, on address (full physical address for an exact hit; partial/low bits used for a fast first filter in many designs, with false-alias replays as the cost — the mechanism behind the SPOILER side channel). Result must select the *youngest older* matching store (priority encode by age) and check byte-overlap: full overlap → forward; partial overlap → stall/replay in most designs.
2. **Memory-order violation check (store address resolves / store executes):** store's address is compared against **all younger, already-executed LQ entries**; a match means a load read stale data → machine-clear / replay from that load (x86) or flush.
3. **Snoop/coherence check:** external invalidations compare against LQ (and sometimes SQ) addresses to catch a load that has consumed a line another core has since modified.

XiangShan's open documentation states this most explicitly of any source found: SQ entries carry `addrvalid` “used for CAM comparison during load forward checking”, forwarding matches on both virtual and physical address (mismatch between the two → `replayInst`), forwarding range is computed from the load's `sqIdx` vs the SQ tail (age masking), and byte-granular (1-byte unit) data selection picks the youngest matching store's bytes. Its LQ is split into **LoadQueueRAR (72), LoadQueueRAW (32), LoadQueueReplay (72)** sub-queues — i.e. the “load queue” is really three structures: ordering tracking, violation detection, and replay buffering.

**Capacities:**

| Design | Load queue | Store queue | Source |
|---|---|---|---|
| AMD Zen 4 | 88 documented / 136 measured | 64 | AMD Opt Guide / **measured figure secondary (Chips and Cheese)** |
| AMD Zen 5 | ~202 *(measured, secondary)*; AMD slides say only “growth” | 104 (AMD via secondary table); entries still 256-bit, 512-bit stores take 2 entries (AMD Hot Chips Q&A via C&C) | Mixed — **flag LQ as secondary** |
| Intel Golden Cove | 192 | 114 | **Secondary tables** (Intel did not disclose in Arch Day deck found) |
| Intel Lion Cove | ~189–192 | 112–120 | **Secondary / measured, sources disagree by a few entries — treat as approximate** |
| Arm Cortex-X925 | 192 | 96 | **Secondary (ISARef/C&C)** |
| XiangShan KMH | 72 (+RAW 32) | 56, + Store Buffer 16 × 64B | Open docs (primary) |

**Comparator counts:** **not published by Intel/AMD/Arm for any current core — unverified.** The honest derived statement: forwarding comparators scale as (SQ entries × simultaneous load-address checks); for Zen 5 that shape would be 104 × up to 4 load pipes, for KMH 56 × 3 load pipes — **labelled inference from capacities × pipes, not a disclosed number.**

#### 5b. Memory disambiguation prediction — store sets & dependence predictors

**Function.** Decides at dispatch/issue whether a load may bypass older stores whose addresses are not yet known. **Store-set predictor (Chrysos & Emer, ISCA 1998; the canonical design, confirmed present in spirit in XiangShan as SSID):** two tables indexed by load/store PC — *SSIT* (store-set ID table: PC → SSID) and *LFST* (last-fetched store table: SSID → ROB/SQ index of the youngest in-flight store in that set). A load with an SSID must wait for the LFST store of its set; a load with no SSID executes freely. On a violation (a load was squashed because of store X), the load and store are assigned/merged into a common store set. Table sizes for the original paper's proposal are literature values; **SSID/SSIT/LFST sizes in current Intel/AMD cores are not disclosed — unverified.** XiangShan documents the *behaviour* (load hitting an SSID waits for older stores) without, in the pages read, a table size.
Intel's production name for the surrounding machinery is the **Memory Order Buffer (MOB)** — the LSQ + disambiguation + replay logic as one unit (term from Intel manuals/patents; internal table sizes undisclosed).

**Run-time question.** *“Has this load PC ever been burned by that store PC before — and if so, which in-flight store must it wait for this time?”*

#### 5c. TLB and page-walk caches

**Function / structure.** Caches virtual→physical translations + permissions. L1 TLBs in high-performance cores are typically **fully associative (i.e. true CAMs)** because they sit on the load-use critical path and are small; L2 TLBs are set-associative RAM tag/data arrays. Page-walk caches cache upper-level page-table entries (indexed by VPN prefix bits — set-associative, cache-like).

| Design | L1 DTLB | L1 ITLB | L2 TLB | Source |
|---|---|---|---|---|
| AMD Zen 4 | 72, fully assoc, all page sizes | 64 FA | DTLB 3,072, 24-way | AMD Opt Guide via secondary |
| AMD Zen 5 | 96, fully assoc | 64 | DTLB 4,096 (excl. 1GB; +1,024 for 1GB per Opt Guide summary); ITLB 2,048 | AMD Hot Chips 2024 (primary) + Opt Guide summary |
| Intel Lion Cove | 128-entry L1 DTLB (per Intel deck via RWT summary) | — | shared L2 TLB — size **unverified** in sources read | Secondary transcription of Intel deck |
| Arm Neoverse V2 | 48, fully associative | — | not stated in deck read | Arm Hot Chips 2023 (primary) |
| Arm Neoverse N2 | fully associative (size not in TRM excerpt read) | fully associative | L2 cache 512K/1M, 8-way (not a TLB figure) | Arm TRM (primary, partial) |
| Arm Cortex-X925 | 96, fully associative | — | 2,048-entry, 8-way, unified I+D | **Secondary (Chips and Cheese)** |
| XiangShan KMH | 48, fully associative (separate 48-entry load TLB and 48-entry store TLB in LSU docs) | 48 | 2,048-entry L2 TLB; up to 7 outstanding page walks | Open docs + Hot Chips 2024 (primary) |

**Ports:** TLB lookup ports = load/store AGU pipes (Zen 5: 4 addresses/cycle to LS; KMH: 3 load + 2 store) — the L1 DTLB is effectively that many read/lookup ports, with 1 refill/write port from the walker. Stated as *effective* ports; transistor-level port counts **unverified**.

**Update events.** Lookup on every memory op's address generation; fill on page-walk completion; invalidate on TLB shootdown / `sfence.vma` / ASID change (often a full or tagged flush — a bulk CAM invalidation).

**Run-time question.** *“What physical page is this virtual page, and may this access proceed?” — asked in parallel with the L1 cache tag check, on the load-to-use critical path.*

### 6. Branch-order / speculation bookkeeping

**Structures and what they store:**

- **Branch mask (per in-flight instruction).** A bit vector, one bit per *outstanding unresolved branch slot*: instruction X's mask has bit *b* set iff X is control-dependent on branch *b*. On branch resolution: correct → broadcast “clear bit *b*” everywhere; mispredicted → broadcast “kill all entries with bit *b* set” (a CAM-like match on 1 bit, replicated in IQ, ROB, LQ, SQ, PRF-allocation state). Width of the mask = max simultaneous unresolved branches. Textbook anchor: MIPS R10000 used **4 mask bits / 4 branch slots**; modern widths are **not disclosed for Intel/AMD/Arm — unverified** (a design with a 180-entry Branch Order Buffer, if the secondary Lion Cove figure is right, necessarily manages far more in-flight branches, but mask width does not follow directly — do not infer it).
- **Branch Order Buffer (Intel, secondary figures):** Golden Cove 128, Redwood Cove 128, Lion Cove 180 entries; Zen 5 figure of 96 appears in the same secondary table. Stores branches in program order with resolution status; answers *“what is the oldest unresolved branch, and where is the recovery point?”*
- **Rename checkpoints:** see §2 (Neoverse V2: 6; KMH: checkpoint + RAB rollback).
- **Speculative branch-history repair:** global history register (GHR) is updated speculatively at *predict* time, so each fetch block/branch needs its history snapshot restorable — implemented as a circular history buffer where recovery is a pointer restore, plus per-branch stored history in the fetch target queue (XiangShan's FTQ stores per-fetch-block predictor state including history and RAS top, so a redirect restores fetch state from the FTQ entry rather than from a global checkpoint). RAS (return address stack): Zen 5 52 entries (AMD, primary — up from 32); KMH 48 entries; recovery = restore stack pointer (and repair overwritten entries in designs that checkpoint RAS contents).
- **Per-entry speculative bits beyond the mask:** ROB/IQ/LSQ entries commonly carry: speculative/wrong-path bit, “must not retire” until branch resolves is *implicit* in ROB order, store “speculative, do not write cache” (inherent to SQ-until-retire), load “speculatively executed past unknown store” → needs re-check (LQ executed bit + replay state), and in XiangShan, per-entry load `rarViolation`/RAW-violation and replay-cause fields.
- **Store-set / MOB bookkeeping:** see §5b — this is memory speculation bookkeeping, the data-side analogue of branch masks.
- **Value / other speculation:** load value prediction and memory renaming exist in patents/literature; **no current shipping core in the sources read discloses using them — treat as not present / unverified.**

**Update events.** Mask bit allocated at a branch's rename, set into every younger instruction at rename, cleared/killed at that branch's execution; checkpoint taken at branch rename, freed at branch retire/resolve; GHR shifted at prediction, pointer-restored at redirect.

**Run-time question.** *“Exactly which in-flight state is younger than, and dependent on, this one prediction — so it can be erased in one cycle without touching anything older?”*

### 7. Cache associative structures, snoop filters, prefetch tables

#### 7a. Set-associative tag arrays (CAM-like, but not CAMs)

A set-associative cache performs, per access: index a *set* by address bits (RAM read), then compare the stored tag of **every way in that one set** in parallel (4–16 comparators), i.e. it is a *banked, indexed* compare — the scalable alternative to a CAM that the whole report's redesign question should note: you pay comparators = associativity, not = capacity.

| Structure | Geometry (source) |
|---|---|
| Zen 5 L1D / L2 | 48 KB, 12-way / 1 MB, 16-way, inclusive of L1s; 4 mem ops/cyc; L1D “4 read, 2 write” bandwidth noted in Hot Chips deck |
| Zen 4 L1D / L2 | 32 KB, 8-way / 1 MB, 8-way |
| Neoverse V2 / N2 L1D, L1I / L2 | 64 KB, 4-way / private L2 1–2 MB (V2), 512K–1M 8-way (N2 TRM) |
| Golden Cove L1D / L2 | 48 KB, 12-way / 1.25 MB client, 2 MB server *(secondary)* |
| KMH L1D / L2 | 64 KB, 8-way (docs: 64/128 KB configurable) / up to 1 MB, 8-way, inclusive to D$, non-inclusive to I$ |

**Run-time question:** *“Is this line here, in which way, in what coherence state?”* Update: on fill, eviction, snoop/invalidate, and MESI state transitions.

#### 7b. Snoop filter / coherence directory

Tag-only, set-associative directory that records *which private caches may hold each line*, so a coherence request snoops only the listed cores instead of broadcasting; it must be *inclusive* of private-cache contents, so evicting a snoop-filter entry forces back-invalidation of the line from private caches. Intel Xeon Scalable (Skylake-SP onward): snoop filter integrated per-tile with the LLC/CHA; a peer-reviewed reverse-engineering study (SSP 2019, discussed in Intel's own forum) hypothesises a **12-way snoop filter sharing tag storage with an 11-way LLC** — **flagged: reverse-engineered, not Intel-disclosed, and Intel's forum response does not confirm the exact associativity.** Arm CMN / DSU directories and AMD's L3-as-victim-cache + probe filter follow the same principle (AMD's L3 tags effectively act as the snoop filter for its cores' L2 victims — architectural description, exact filter geometry **unverified** in sources read). **No vendor-published snoop-filter entry count for a current part was found — mark capacity unverified.**

#### 7c. Prefetch tables (learning structures)

| Prefetcher | State stored | Capacity | Source quality |
|---|---|---|---|
| Intel DCU IP (stride) prefetcher | Per load-IP: last address, stride, confidence; indexed by low 8 bits of IP per Intel manual | **24 entries — reverse-engineered** (AfterImage, USENIX/arXiv study); Intel discloses the *existence and IP-indexing*, not the size | Mixed: existence primary, size **RE-flagged** |
| Intel L2 streamer + adjacent-line + DCU next-line + next-page | Stream state per page/sequence: direction, degree, within-4KB-page (manual); next-page prefetcher fetches next page's translation near page end | Stream-table size **not disclosed — unverified** | Intel Optimization Manual (primary for behaviour) |
| AMD Zen (4/5) L1/L2 prefetchers | Stream, stride, region and up/down prefetchers listed for Zen cores | Table sizes **not disclosed — unverified** | AMD manuals via secondary summary |
| Arm Neoverse V2 | “Advanced data front-end … prefetchers”, 64 KB D-cache prefetcher mention in Hot Chips deck; Arm's SCP (Spatial Content Prefetcher) is described in Arm research for Neoverse-class cores | Sizes **not disclosed in sources read — unverified** | Arm Hot Chips (existence only) |
| XiangShan KMH | L1D prefetcher + fetch-directed instruction prefetcher; L2 prefetchers in the open L2 (CoupledL2/Huancun lineage) are inspectable in RTL | Read from RTL for exact tables — **not extracted for this report** | Primary (open) but unextracted |

**Run-time question (all prefetchers):** *“Given this access stream's history, which line will be demanded soon enough that fetching it now is worth bandwidth?”* Update: on every demand access / miss in the monitored level.

### 8. Bypass / forwarding networks

**Function.** Delivers a result from a producing FU's output (or load data return) directly to consuming FUs' inputs in the cycle it appears, without a PRF round-trip; also supplies the wakeup timing signal (§1). Structurally: for each FU input, a mux over *all result buses that can feed it* (+ PRF value + immediate). Mux inputs per operand ≈ number of result buses; total cost grows ~ (FU inputs × result buses × data width), and wire delay grows with the physical span — Palacharla identified bypass as the third quadratic-ish structure alongside wakeup and select.

**Published / inspectable numbers:**
- **Neoverse V2 (primary):** 4 × 8-byte integer result buses + 3 × 16-byte FP/SVE result buses — i.e. 7 result buses whose values are candidates at (nearly) every integer/vector operand mux.
- **XiangShan KMH (primary, open docs):** BypassNetwork sits between DataPath and Exu, serving **27 functional units with 71 total source operands**; its documentation tabulates exactly which producer FUs can bypass to which sink FUs (e.g. each ALU result bypasses to all ALU/BJU/LDU/STA/STD sinks; FP results only within the FP cluster) — a worked example of *restricting* the bypass crossbar by cluster to bound mux size, with a two-stage bypass for some paths. This is the single best citable artefact in this report for bypass cost control.
- **Golden Cove / Lion Cove (secondary):** 12 → 18 execution ports; ports are an upper bound on result buses, not a bus count — **do not equate ports with bypass buses; exact bus counts unverified.**
- **Zen 5 (primary for pipes, not buses):** 6 ALU + 4 AGU + 4 FP pipes; result-bus count **not disclosed — unverified.**

**Scaling statement that *is* citable:** with W-wide issue and R result buses, every one of ~2–3W operand inputs needs an R:1 mux of full data width, and every result bus must be routed to every cluster — hence clustering (§3) and bypass-subset restrictions (XiangShan table) are the standard mitigations, at the cost of +1 cycle for cross-cluster operands (Alpha 21264's documented penalty, via the TRIPS operand-network paper).

**Run-time question.** *“The value you need was produced 0–2 cycles ago and may not be in the register file yet — here it is, from whichever producer just made it; pick the right one of ~7–18 candidates, this cycle.”*

### 9. Area / power breakdowns — CAM / multiport share

**What could be verified:**
- **No ISSCC/Hot Chips paper or vendor talk found in this research publishes a current (Zen 4/5, Golden/Lion Cove, Neoverse V2/V3, X925) core area or power breakdown with a CAM/multiport-RAM percentage.** Vendor Hot Chips decks give total core area/power trends and cache sizes, not per-structure splits. **This is the report's biggest verification gap — flagged, not filled.**
- **Historical literature (use with the date attached):**
  - Wakeup + select energy: 18% (Alpha 21264), 19% (Pentium Pro), up to 40% (Pentium 4) of processor energy — as compiled in Vandierendonck et al. (bypassing-the-OoO-pipeline paper). These are *whole-processor energy shares for 1990s–2000s designs*, from secondary citation inside that paper.
  - Issue-queue power “20–25% of total chip power” — figures cited by Sharkey et al., ISLPED 2005, from earlier work.
  - Palacharla et al. (ISCA 1997): delay (not area/power) scaling models — wakeup, select and bypass are the structures whose critical-path delay grows super-linearly with window size and issue width; register renaming grows more slowly.
  - McPAT (Li et al., TACO 2013) models OoO structures (IQ CAMs, multi-ported RF, ROB, LSQ) at circuit level and is the usual tool behind academic “CAM share” numbers; Xi et al. (HPCA 2015, “Quantifying Sources of Error in McPAT…”) validated McPAT against IBM POWER7 industrial models and found large errors possible, with unmodelled control logic a major cause — **i.e. any McPAT-derived CAM % should be quoted with an error caveat, and no specific McPAT % is quoted here because none was verified against a named configuration in the sources read.**
- **Qualitative vendor signal (primary):** both Intel (Lion Cove split schedulers/register files “to grow each side alone and save power” — secondary reporting of Intel's stated rationale) and AMD (Zen 5 FP “slow region” in the oldest scheduler entries, per AMD's own latency spreadsheet as reported by Chips and Cheese — a timing, not power, disclosure) and Arm (V2 “power-optimized” IQ/RF emphasis, “no data in IQs”) treat scheduler + PRF + bypass as the power-critical cluster. That is evidence of *where designers spend effort*, not a percentage.

### 10. Alternatives that replace CAM search / multiport RAM with explicit information

| Design | What replaced the CAM / multiport structure | Cost / what it gave up |
|---|---|---|
| **TRIPS / EDGE (Explicit Data Graph Execution)** — Burger, Keckler et al., UT Austin; prototype 2× 16-wide cores | The *ISA itself* encodes producer→consumer dependences inside a block (≤128 instructions); results are sent directly instruction-to-instruction over an operand network, so most values **never touch a register file** and there is no associative wakeup — an instruction fires when its explicitly-addressed inputs arrive. Register file collapses to **4 banks × 1R1W** (vs Alpha 21264's 2 replicated banks × 4R4W). One I-cache tag check per *block*, not per fetch group. | Compiler must form blocks and place instructions/targets statically; blocks commit atomically (all-or-nothing), wasting work on mispredicts; LSQ actually grew (noted as the exception in the authors' own power comparison vs 21264); new ISA, no binary compatibility. |
| **WaveScalar / WaveCache** — Swanson et al., U. Washington (MICRO 2003) | Dataflow ISA: instructions execute in place in a grid of processing elements and send tokens directly to named consumers; the token store is **decentralised and explicitly designed to do tag matching without CAMs**; wave-ordered memory imposes load/store order by compiler-assigned wave numbers instead of associative LSQ disambiguation. No central IQ, no central PRF, no broadcast buses. | Whole new ISA + binary translation from Alpha in their studies; memory-order waves serialise where waves are coarse; performance competitive in simulation only — never a shipping product; huge distributed control. |
| **Alpha 21264 clustering** (shipping, 1998) | Split the int backend into **2 clusters**, each with its own IQ subset and replicated PRF copy (write both, read local): halves each cluster's wakeup span, PRF ports and bypass span. Steering places an instruction in the cluster of its (predicted) producer. | Cross-cluster operand = +1 cycle bypass penalty; duplicate PRF writes (power) and steering mistakes; replication cost grows with cluster count. The direct ancestor of today's int/FP and per-pipe-pair scheduler splits. |
| **Dependence-chain / segmented IQ** (Raasch et al., ISCA 2002; Palacharla's dependence queues, ISCA 1997) | Instructions are promoted through FIFO segments / chained behind producers; only segment heads participate in wakeup+select, so the CAM (where kept at all) is tiny and local. | Promotion timing can delay ready instructions; variable-latency (load) chains need special handling; 55–98% of monolithic-CAM performance in their simulations, not 100%. |
| **Matrix / ready-bit schedulers** (literature; partial production analogues) | An (in-flight × preg) dependence bit-matrix or per-preg ready table + waiter lists replaces per-entry tag comparators: completion *clears bits by index* (RAM access) instead of *matching tags by content* (CAM). AMD's Zen 5 “age matrix” is the production use of a bit-matrix for the *select* half of the problem. | Matrix area/wiring scales as window × pregs; multi-writer updates and flush recovery on a matrix are awkward; most production cores keep a hybrid (ready bits + limited compare) rather than a pure matrix. |
| **Explicit-dependence / scoreboarded in-order & VLIW hybrids** — Intel Itanium (EPIC), NVIDIA Denver/Carmel-style dynamic-translation cores, Transmeta (historical) | Compiler (or a translation layer) schedules statically with explicit latencies/parallelism bundles; hardware keeps a scoreboard or nothing at all — no wakeup CAM, narrow PRF porting. Denver translates Arm code into wide in-order VLIW µops cached in a translation cache, recovering OoO-like MLP via software reordering and speculation with rollback. | Performance hostage to static predictability (cache misses stall an in-order machine); translation warm-up and rollback complexity replaces hardware complexity; Itanium's commercial failure is the standing warning. |
| **Single-assignment / token-store dataflow (classic: Manchester, Id, Monsoon)** | Programs compiled to single-assignment form; a *matching store* pairs operand tokens by (instruction, iteration) tag — the token store *is* a CAM in the classic machines, which is precisely what WaveScalar set out to avoid; modern descendants (e.g. triggered-instruction / dataflow accelerators) replace it with compiler-placed, SRAM-addressed operand buffers because the compiler knows the matching statically. | Tag-matching hardware or compiler placement rigidity; poor fit to imperative, pointer-heavy, precisely-exceptioned code; none shipped as a general-purpose CPU. |
| **Out-of-order without tag broadcast — “issue-time known-latency” / counting schedulers** | If producer latency is fixed and known, a consumer's readiness can be *counted down* from its producer's issue cycle (a per-entry counter / scheduled-issue-time CAM-free design, used in some DSP/GPU scoreboards and proposed for CPU IQs): wakeup becomes an equality check on a cycle counter, not a tag match. | Breaks on variable latency (cache misses) — needs replay/cancel machinery (cf. XiangShan's speculative-wakeup cancel signals, the production version of this problem); replay storms are the cost. GPUs accept this (warp scoreboards) because threads hide latency instead. |

---

## Could not verify

- **PRF read/write port counts, RAT port counts, free-list implementation, LSQ comparator counts, branch-mask widths, store-set table sizes, and snoop-filter capacities for every current Intel, AMD and Arm commercial core** — none are in the vendor sources found. Numbers circulating for these are reverse-engineered or inferred; this report labels them as such wherever used and does not present any as published.
- **Intel Golden Cove scheduler and PRF sizes as *Intel-disclosed* figures** — Intel's Architecture Day disclosure (per WikiChip Fuse) explicitly withheld them; the widely quoted 280/332 and ~192 figures are secondary.
- **Cortex-X925 exact ROB (768) and LSQ (192/96), Lion Cove BOB (180) and PRF (~290/~406), Zen 5 LQ (~202)** — secondary/measured (Chips and Cheese, ISARef, AnandTech-class sources), internally consistent but not vendor-published.
- **Apple Firestorm/Avalanche anything** — Apple publishes no microarchitecture paper; all figures (~630 ROB, ~354 int pregs) are AnandTech microbenchmark estimates, included only because the mission allowed Apple “from a citable technical source”, and flagged accordingly.
- **Any current-core area/power percentage for CAM + multiport RAM** — no ISSCC/Hot Chips/vendor source found; only 1997–2005 literature figures exist in the sources read (§9).
- **Zen 5 load-queue exact size and store-queue entry growth in AMD's own slides** — AMD says “growth” without a number in the Hot Chips deck; 104 (SQ) comes from AMD's comparison table as transcribed by secondary sources.
- **XiangShan KMH V3 (vs V2) exact configuration** — docs pages read mix V2/V3; figures quoted are the KMH V2 typical configuration from the User Guide / Hot Chips 2024. Exact V3 numbers should be taken from the V3 config in the RTL/docs before use in a design document. Note also an internal discrepancy: User Guide SQ = 56, Hot Chips 2024 slide says 64 in-flight stores.
- **Neoverse V2 exact ROB depth** — Arm's deck says “320+ OoO window”, not a ROB entry count.

## Sources

All read 2026-12-20 via web index (`index`); none verified in a live browser session — vendor PDFs were read as indexed text extractions.

Primary / vendor & open-source:
- AMD, “Next Generation Zen 5 Core”, Hot Chips 2024 — https://hc2024.hotchips.org/assets/program/conference/day2/24_HC2024.AMD.Cohen.Subramony.final.pdf
- AMD Zen 5 Tech Day deep-dive slides (transcription) — https://www.slideshare.net/slideshow/amd-zen-5-architecture-deep-dive-from-tech-day/270466492
- Arm, “Neoverse V2 Platform”, Hot Chips 2023 — https://hc2023.hotchips.org/assets/program/conference/day1/CPU1/HC2023.Arm.MagnusBruce.v04.FINAL.pdf
- Arm Neoverse N2 Core TRM — https://support.arm.com/documentation/102099/0003/Technical-overview/Core-components
- Arm Cortex-X925 / X4 TRMs — https://support.arm.com/documentation/102807/0001/Technical-overview/Core-components?lang=en ; https://support.arm.com/documentation/102484/0003/Technical-overview/Core-components
- XiangShan User Guide, Kunminghu typical configuration — https://docs.xiangshan.cc/projects/user-guide/en/kunminghu-v3/typical-configuration/
- XiangShan, Hot Chips 2024 — https://hc2024.hotchips.org/assets/program/conference/day2/29_HC2024.ChineseAcademy.XiangShan.Kaifan.final.pdf
- XiangShan Design Docs: LSU — https://docs.xiangshan.cc/projects/design/en/kunminghu-v2r2a/memblock/LSU/ ; StoreQueue — https://docs.xiangshan.cc/projects/design/en/kunminghu-v3/memblock/LSU/LSQ/StoreQueue/ ; IssueQueue — https://docs.xiangshan.cc/projects/design/en/kunminghu-v2r2a/backend/Schedule_And_Issue/IssueQueue/ ; IssueQueueEntries — https://docs.xiangshan.cc/projects/design/en/kunminghu-v3/backend/Schedule_And_Issue/IssueQueueEntries/ ; BypassNetwork — https://docs.xiangshan.cc/projects/design/en/kunminghu-v3/backend/DataPath/BypassNetwork/
- XiangShan ASPLOS'24 tutorial deck — https://talks-pubs.xiangshan.cc/tutorial/20240427-ASPLOS24-2-Microarchitecture.pdf
- Palacharla, Jouppi & Smith, “Complexity-Effective Superscalar Processors”, ISCA 1997 — http://www.cs.utah.edu/~rajeev/cs7810/papers/palacharla97.pdf
- Raasch, Binkert & Reinhardt, “A Scalable Instruction Queue Design Using Dependence Chains”, ISCA 2002 — https://static.aminer.org/pdf/PDF/000/419/330/a_scalable_instruction_queue_design_using_dependence_chains.pdf
- Burger & Keckler, “Breaking the GOP/Watt Barrier with EDGE Architectures” (TRIPS vs Alpha 21264) — https://www.cs.utexas.edu/~skeckler/pubs/GOMACTECH05.pdf ; TRIPS Operand Network, NOCS 2007 — https://www.cs.utexas.edu/~skeckler/pubs/nocs07.pdf
- Swanson et al., “WaveScalar”, MICRO 2003 — https://cseweb.ucsd.edu//~swanson/papers/Micro2003WaveScalar.pdf ; UW TR — https://homes.cs.washington.edu/~oskin/WaveScalar.pdf
- Vandierendonck et al., “By-Passing the Out-of-Order Execution Pipeline…” (wakeup/select 18%/19%/40% figures) — https://backoffice.biblio.ugent.be/download/416698/448018
- Sharkey et al., “Instruction Packing: Reducing Power and Delay of the Dynamic Scheduling Logic”, ISLPED 2005 — https://websrv.cecs.uci.edu/~papers/islped05/PAPERS/2005/ISLPED05/PDFFILES/ISLPED05_030.PDF
- Xi et al., “Quantifying Sources of Error in McPAT…”, HPCA 2015 — http://www.samxi.org/papers/xi_hpca2015.pdf
- Sethumadhavan et al., “Scalable Load and Store Processing…”, ISCA 2005 (LSQ CAM cost framing) — https://iscaconf.org/isca2005/papers/07B-01.PDF
- AfterImage (Intel IP-stride prefetcher reverse engineering) — https://ar5iv.labs.arxiv.org/html/2109.00474

Secondary (flagged in text wherever used):
- WikiChip Fuse, Intel Golden Cove Architecture Day report — https://fuse.wikichip.org/news/6111/
- Chips and Cheese: Zen 5 desktop — https://chipsandcheese.com/p/amds-ryzen-9950x-zen-5-on-desktop ; Zen 5 Hot Chips discussion — https://chipsandcheese.com/p/discussing-amds-zen-5-at-hot-chips-2024 ; Lion Cove — https://old.chipsandcheese.com/2024/09/27/lion-cove-intels-p-core-roars/ ; Zen 4 Pt 1 — https://old.chipsandcheese.com/2022/11/05/amds-zen-4-part-1-frontend-and-execution-engine/ ; Cortex-X925 — https://chipsandcheese.com/p/arms-cortex-x925-reaching-desktop
- x86-64.net optimisation summaries citing AMD 57647/58455 and Intel Lion Cove deck — https://x86-64.net/optimize/zen-4/ ; https://x86-64.net/optimize/zen-5/ ; https://x86-64.net/optimize/lion-cove/
- AnandTech, Apple A14/M1 Firestorm (mirror) — https://barrysloane.s3.de.io.cloud.ovh.net/news/apple-s-humongous-cpu-microarchitecture-apple-announces-the-apple.html
- Cornell ECE4750 / CS152 lecture material (branch masks, R10000/21264 snapshots) — https://www.csl.cornell.edu/courses/ece4750/2016f/handouts/ece4750-T14-ap-spec.pdf
- Intel forum discussion of Skylake-SP snoop-filter reverse engineering — https://community.intel.com/t5/Software-Tuning-Performance/Directory-Structure-in-Skylake-Server-CPUs/m-p/1604000#M8356
