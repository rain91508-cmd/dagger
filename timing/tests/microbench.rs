//! Analytic microbenchmark gates (timing-model.md §5.2, stage-2
//! gate 1): predicted cycles must match hand-derived values.
//!
//! Common test machine unless overridden: fetch ideal (ready at
//! cycle 0), predictor ideal, cache fixed-latency 4, ROB unbounded
//! (commit = complete), promote latency 0, ALU latency 1, chain
//! cadence 1. Total cycles = last commit + 1 (cycle 0 is
//! dispatch/issue of the first instruction).

use dagger_timing::trace::{cls, dst_kind, src_kind, Record, Trace};
use dagger_timing::{run, Profile};

fn rec(seq: u64, class: u16, lane: u8, fiber: u8) -> Record {
    Record {
        seq,
        pc: 0x1000 + seq * 4,
        next_pc: 0x1000 + (seq + 1) * 4,
        len: 4,
        class,
        lane,
        fiber,
        desc_seq: -1,
        src_prod: [-1; 4],
        ..Default::default()
    }
}

fn dst_fiber(r: &mut Record) {
    r.ndst = 1;
    r.dst_meta[0] = dst_kind::FIBER | ((r.lane as u32) << 8) | ((r.fiber as u32) << 24);
}

fn src(r: &mut Record, idx: usize, kind: u32, prod: i64, lane: u8) {
    r.nsrc = r.nsrc.max(idx as u8 + 1);
    r.src_prod[idx] = prod;
    r.src_meta[idx] = kind | ((lane as u32) << 8);
}

fn trace(records: Vec<Record>) -> Trace {
    let instructions = records.iter().filter(|r| !r.is_event()).count() as u64;
    Trace {
        nlanes: 2,
        meta: "microbench".into(),
        elf: "synthetic".into(),
        records,
        instructions,
        events: 0,
    }
}

fn profile(extra: &str) -> Profile {
    let base = "
[core]
promote_latency = 0
mispredict_drain_cap = 0
[fetch]
impl = \"ideal\"
[predictor]
impl = \"ideal\"
[cache]
impl = \"fixed-latency\"
fixed_latency = 4
l1_latency = 4
[rob]
impl = \"unbounded\"
[issue]
head_width_lane = 8
fu_int = 8
fu_mem = 8
";
    let mut p = Profile::parse("microbench", base).unwrap();
    if !extra.is_empty() {
        p.merge(&Profile::parse("delta", extra).unwrap());
    }
    p
}

fn check_stack(r: &dagger_timing::Report) {
    let sum: i64 = r.cpi_stack.values().sum();
    assert_eq!(sum, r.cycles, "CPI stack must sum to total cycles: {r:?}");
}

#[test]
fn dependent_chain_latency_bound() {
    // 10-instruction fiber chain: issue i at cycle i (cadence 1),
    // complete i+1, last commit 10, cycles 11.
    let mut recs = Vec::new();
    for i in 0..10u64 {
        let mut r = rec(i, if i == 0 { cls::RR32 } else { cls::CHAIN }, 0, 0);
        dst_fiber(&mut r);
        if i > 0 {
            src(&mut r, 0, src_kind::CHAIN, (i - 1) as i64, 0);
        }
        recs.push(r);
    }
    let r = run(&trace(recs), &profile("")).unwrap();
    assert_eq!(r.cycles, 11);
    check_stack(&r);
}

#[test]
fn independent_wide_width_bound() {
    // 8 independent heads, head width 2/lane: issue pairs at
    // 0,1,2,3; complete 1..4; cycles 5.
    let mut recs = Vec::new();
    for i in 0..8u64 {
        let mut r = rec(i, cls::RR32, 0, i as u8);
        dst_fiber(&mut r);
        recs.push(r);
    }
    let r = run(&trace(recs), &profile("[issue]\nhead_width_lane = 2\n")).unwrap();
    assert_eq!(r.cycles, 5);
    check_stack(&r);
}

fn load_chain() -> Vec<Record> {
    // Load descriptor (mode none, 8B), address phase, then a
    // 3-instruction dependent cone on the result.
    let mut desc = rec(0, cls::LDOPX, 0, 0);
    desc.aux = 3; // size 8, mode none, stream 0, kind 0, dep 0
    desc.aux2 = -1;
    desc.desc_seq = 0;
    desc.ndst = 1;
    desc.dst_meta[0] = dst_kind::DESC_LOAD;
    let mut phase = rec(1, cls::RI32, 0, 0);
    phase.mem_ea = 0x1_0000;
    phase.desc_seq = 0;
    phase.ndst = 1;
    phase.dst_meta[0] = dst_kind::PHASE | (13 << 16);
    let mut recs = vec![desc, phase];
    for i in 0..3u64 {
        let mut r = rec(2 + i, cls::CHAIN, 0, 1);
        dst_fiber(&mut r);
        if i == 0 {
            src(&mut r, 0, src_kind::RESULT, 0, 0);
        } else {
            src(&mut r, 0, src_kind::CHAIN, (1 + i) as i64, 0);
        }
        recs.push(r);
    }
    recs
}

#[test]
fn load_chain_l1_hit() {
    // Phase completes cycle 1, gate 1, fixed-latency return 5.
    // Cone issues 5,6,7 completes 6,7,8; cycles 9. No replay.
    let r = run(&trace(load_chain()), &profile("")).unwrap();
    assert_eq!(r.cycles, 9);
    assert_eq!(r.stats.get("core.replay_instructions"), None);
    check_stack(&r);
}

#[test]
fn load_chain_l1_miss_replay_cone() {
    // Exact-tags cold cache: gate 1, DRAM return 1+80=81.
    // Ideal speculation issues cone at assumed hit (5,6,7); on
    // miss all 3 replay, completing 82,83,84; cycles 85, wasted
    // issue slots 3. This is ruling 6 accounting.
    let p = profile("[cache]\nimpl = \"exact-tags\"\ndram_latency = 80\nl1_latency = 4\n");
    let r = run(&trace(load_chain()), &p).unwrap();
    assert_eq!(r.cycles, 85);
    assert_eq!(r.stats["core.replay_instructions"], 3);
    assert_eq!(r.stats["issue.replay_wasted_slots"], 3);
    assert_eq!(r.stats["cache.l1_misses"], 1);
    check_stack(&r);
    // No-speculation bound: cone waits for return 81, issues
    // 81,82,83 completes 82,83,84 — same total here, zero waste.
    // (Speculation wins only when the load hits; the bracket is
    // the point.)
    let p2 = profile(
        "[cache]\nimpl = \"exact-tags\"\ndram_latency = 80\n[core]\nspeculative_issue = false\n",
    );
    let r2 = run(&trace(load_chain()), &p2).unwrap();
    assert_eq!(r2.cycles, 85);
    assert_eq!(r2.stats.get("core.replay_instructions"), None);
}

#[test]
fn branch_mispredict_penalty() {
    // Taken branch + 4 independent instructions. Width fetch
    // (4/cycle, latency 0), penalty 12, drain 0.
    let mut recs = Vec::new();
    let mut br = rec(0, cls::BRS, 0, 0);
    br.flags |= dagger_timing::trace::F_TAKEN;
    br.next_pc = 0x2000;
    recs.push(br);
    for i in 1..5u64 {
        let mut r = rec(i, cls::RR32, 0, i as u8);
        dst_fiber(&mut r);
        recs.push(r);
    }
    let fetch = "[fetch]\nimpl = \"width\"\ninsn_per_cycle = 4\nbytes_per_cycle = 64\nfetch_latency = 0\n[issue]\nhead_width_lane = 8\n[core]\nmispredict_penalty = 12\n";
    // Ideal predictor: fetch starts 0,0,0,0,1; completes <=2;
    // cycles 3.
    let r = run(&trace(recs.clone()), &profile(fetch)).unwrap();
    assert_eq!(r.cycles, 3);
    check_stack(&r);
    // Static-not-taken: mispredict, redirect floor dispatch+12;
    // followers fetch at 12, issue 12, complete 13; cycles 14.
    let p = profile(&format!("{fetch}[predictor]\nimpl = \"static-not-taken\"\n"));
    let r = run(&trace(recs), &p).unwrap();
    assert_eq!(r.cycles, 14);
    assert_eq!(r.stats["predictor.mispredicts"], 1);
    assert!(r.cpi_stack["branch"] > 0);
    check_stack(&r);
}

fn store_then_load(mode: i64, dep: i64, slow_data: bool) -> Vec<Record> {
    // Optional 5-long chain feeding store data (ready cycle 5).
    let mut recs = Vec::new();
    let mut seq = 0u64;
    if slow_data {
        for i in 0..5u64 {
            let mut r = rec(seq, if i == 0 { cls::RR32 } else { cls::CHAIN }, 0, 0);
            dst_fiber(&mut r);
            if i > 0 {
                src(&mut r, 0, src_kind::CHAIN, (seq - 1) as i64, 0);
            }
            recs.push(r);
            seq += 1;
        }
    }
    let store_desc = seq;
    let mut sd = rec(seq, cls::STOPX, 0, 0);
    sd.aux = 3 | (1 << 2); // size 8, alias class 1
    sd.desc_seq = seq as i64;
    sd.ndst = 1;
    sd.dst_meta[0] = dst_kind::DESC_STORE;
    sd.dst_slot[0] = 0; // STA position 0
    recs.push(sd);
    seq += 1;
    let mut sta = rec(seq, cls::RI32, 0, 0);
    sta.mem_ea = 0x1_0000;
    sta.desc_seq = store_desc as i64;
    sta.ndst = 1;
    sta.dst_meta[0] = dst_kind::PHASE | (14 << 16);
    recs.push(sta);
    seq += 1;
    let mut std_ = rec(seq, cls::RI32, 0, 0);
    std_.desc_seq = store_desc as i64;
    std_.ndst = 1;
    std_.dst_meta[0] = dst_kind::PHASE | (15 << 16);
    if slow_data {
        src(&mut std_, 0, src_kind::HAND, 4, 0);
    }
    recs.push(std_);
    seq += 1;
    let load_desc = seq;
    let mut ld = rec(seq, cls::LDOPX, 0, 0);
    ld.aux = 3 | (mode << 2) | (dep << 9);
    ld.aux2 = 0; // anchor = store position 0
    ld.desc_seq = seq as i64;
    ld.ndst = 1;
    ld.dst_meta[0] = dst_kind::DESC_LOAD;
    recs.push(ld);
    seq += 1;
    let mut phase = rec(seq, cls::RI32, 0, 0);
    phase.mem_ea = 0x1_0000;
    phase.desc_seq = load_desc as i64;
    phase.ndst = 1;
    phase.dst_meta[0] = dst_kind::PHASE | (13 << 16);
    recs.push(phase);
    recs
}

#[test]
fn contract_guaranteed_forward() {
    // Fast store: STA/STD ready cycle 1, load addr ready 1,
    // guaranteed gate max(1,1,1)+forward 1 = 2, fully covered,
    // return 2; cycles 3. No cache access.
    let r = run(&trace(store_then_load(2, 0, false)), &profile("")).unwrap();
    assert_eq!(r.cycles, 3);
    assert_eq!(r.stats["lsq.forwarded"], 1);
    assert_eq!(r.stats["cache.accesses"], 0);
    check_stack(&r);
}

#[test]
fn contract_unknown_drain_vs_guaranteed() {
    // Slow store data: chain ready 5, STD issue 5 complete 6,
    // store complete/commit 6. Load addr ready 1.
    // Unknown: gate = drain to anchor = 6, cache return 10,
    // cycles 11.
    let r = run(&trace(store_then_load(1, 0, true)), &profile("")).unwrap();
    assert_eq!(r.cycles, 11);
    check_stack(&r);
    // Guaranteed same shape: gate max(1, STA 1, STD 6)+forward 1
    // = 7, return 7, cycles 8. Contract value = 3 cycles here.
    let r = run(&trace(store_then_load(2, 0, true)), &profile("")).unwrap();
    assert_eq!(r.cycles, 8);
    check_stack(&r);
    // None: gate = addr ready 1, cache return 5; but commit order
    // still waits the store (commit 6) before the load descriptor
    // commits at max(5, ...) — cycles 7. (None is only sound when
    // the compiler proves no aliasing; timing still serializes
    // commit.)
    let r = run(&trace(store_then_load(0, 0, true)), &profile("")).unwrap();
    assert_eq!(r.cycles, 7);
    check_stack(&r);
}

#[test]
fn contract_chained_walk_steps() {
    // Three class-1 stores positions 0,1,2; only position 0
    // covers the load EA. Chained load (class 1, anchor 2) walks
    // 2,1,0 = 3 steps before forwarding.
    let mut recs = Vec::new();
    let mut seq = 0u64;
    for pos in 0..3i64 {
        let desc = seq;
        let mut sd = rec(seq, cls::STOPX, 0, 0);
        sd.aux = 3 | (1 << 2);
        sd.desc_seq = seq as i64;
        sd.ndst = 1;
        sd.dst_meta[0] = dst_kind::DESC_STORE;
        sd.dst_slot[0] = pos as i32;
        recs.push(sd);
        seq += 1;
        let mut sta = rec(seq, cls::RI32, 0, 0);
        sta.mem_ea = if pos == 0 { 0x1_0000 } else { 0x2_0000 + pos as u64 * 0x100 };
        sta.desc_seq = desc as i64;
        sta.ndst = 1;
        sta.dst_meta[0] = dst_kind::PHASE | (14 << 16);
        recs.push(sta);
        seq += 1;
        let mut std_ = rec(seq, cls::RI32, 0, 0);
        std_.desc_seq = desc as i64;
        std_.ndst = 1;
        std_.dst_meta[0] = dst_kind::PHASE | (15 << 16);
        recs.push(std_);
        seq += 1;
    }
    let load_desc = seq;
    let mut ld = rec(seq, cls::LDOPX, 0, 0);
    ld.aux = 3 | (3 << 2) | (1 << 9); // chained, class 1
    ld.aux2 = 2; // anchor
    ld.desc_seq = seq as i64;
    ld.ndst = 1;
    ld.dst_meta[0] = dst_kind::DESC_LOAD;
    recs.push(ld);
    seq += 1;
    let mut phase = rec(seq, cls::RI32, 0, 0);
    phase.mem_ea = 0x1_0000;
    phase.desc_seq = load_desc as i64;
    phase.ndst = 1;
    phase.dst_meta[0] = dst_kind::PHASE | (13 << 16);
    recs.push(phase);
    // All phases ready cycle 1; gate = 1 + 3 walk steps + forward
    // 1 = 5; return 5; cycles 6.
    let r = run(&trace(recs), &profile("")).unwrap();
    assert_eq!(r.stats["lsq.walk_steps"], 3);
    assert_eq!(r.cycles, 6);
    check_stack(&r);
}

#[test]
fn remote_read_latency_and_plugin_delta() {
    // Producer lane 0 completes cycle 1; consumer lane 1 remote
    // read: port slot 1 + latency 2 = ready 3, issue 3,
    // complete 4, cycles 5.
    let mut prod = rec(0, cls::RR32, 0, 0);
    dst_fiber(&mut prod);
    let mut cons = rec(1, cls::RR32, 1, 0);
    dst_fiber(&mut cons);
    src(&mut cons, 0, src_kind::REMOTE, 0, 0);
    let recs = vec![prod, cons];
    let r = run(&trace(recs.clone()), &profile("")).unwrap();
    assert_eq!(r.cycles, 5);
    assert_eq!(r.stats["interlane.remote_reads"], 1);
    check_stack(&r);
    // Plugin delta only: ideal interlane -> issue 1, cycles 3.
    let p = profile("[interlane]\nimpl = \"ideal\"\n");
    let r = run(&trace(recs), &p).unwrap();
    assert_eq!(r.cycles, 3);
}

#[test]
fn limiting_case_unbounded() {
    // Infinite resources: 16 independent instructions, all issue
    // cycle 0, complete 1, cycles 2 (critical path + commit).
    let mut recs = Vec::new();
    for i in 0..16u64 {
        let mut r = rec(i, cls::RR32, (i % 2) as u8, (i / 2) as u8);
        dst_fiber(&mut r);
        recs.push(r);
    }
    let p = profile("[issue]\nimpl = \"unbounded\"\n[interlane]\nimpl = \"ideal\"\n[lsq]\nimpl = \"ideal\"\n");
    let r = run(&trace(recs), &p).unwrap();
    assert_eq!(r.cycles, 2);
    check_stack(&r);
}

#[test]
fn unknown_impl_rejected() {
    let p = profile("[predictor]\nimpl = \"tage-9000\"\n");
    let err = run(&trace(vec![rec(0, cls::RR32, 0, 0)]), &p).unwrap_err();
    assert!(err.contains("registered"), "{err}");
}

#[test]
fn packet_layout_chunk_fetch_truncation() {
    // Loop body 6 insns (5 independent + taken branch back),
    // 4 iterations. Packet fetch 4/cycle truncates after the
    // taken branch: 2 packets/iteration, starts 0..7, last
    // complete 8, cycles 9. Layout (contiguous hot path) packs
    // across iterations: 6 packets, cycles 7. Trace chunk of 6:
    // first iteration builds (packet-paced cycles 0-1), then one
    // entry/cycle hits at 2,3,4, cycles 6.
    let mut recs = Vec::new();
    for i in 0..24u64 {
        let pos = i % 6;
        let class = if pos == 5 { cls::BR32 } else { cls::RR32 };
        let mut r = rec(i, class, 0, pos as u8);
        r.pc = 0x1000 + pos * 4;
        r.next_pc = if pos == 5 { 0x1000 } else { 0x1000 + (pos + 1) * 4 };
        if pos == 5 {
            r.flags |= dagger_timing::trace::F_TAKEN;
        } else {
            dst_fiber(&mut r);
        }
        recs.push(r);
    }
    let fetch = "[fetch]\ninsn_per_cycle = 4\nbytes_per_cycle = 16\nfetch_latency = 0\n";
    let packet = run(
        &trace(recs.clone()),
        &profile(&format!("{fetch}impl = \"packet\"\n")),
    )
    .unwrap();
    assert_eq!(packet.cycles, 9, "{packet:?}");
    let layout = run(
        &trace(recs.clone()),
        &profile(&format!("{fetch}impl = \"layout\"\n")),
    )
    .unwrap();
    assert_eq!(layout.cycles, 7, "{layout:?}");
    let chunk = run(
        &trace(recs),
        &profile(&format!(
            "{fetch}impl = \"trace-chunk\"\nchunk_insns = 6\nchunk_delivery_insns = 16\n"
        )),
    )
    .unwrap();
    assert_eq!(chunk.cycles, 6, "{chunk:?}");
    let hits = chunk
        .stats
        .iter()
        .find(|(k, _)| k.as_str() == "chunk.hits")
        .map(|(_, v)| *v);
    assert_eq!(hits, Some(3));
    check_stack(&packet);
    check_stack(&layout);
    check_stack(&chunk);
}

#[test]
fn trace_chunk_mismatch_exit() {
    // Chunk template built on first path A B C D; second entry
    // A B X diverges at position 2: one mismatch exit, hits=1.
    let pcs = [0x1000u64, 0x1004, 0x1008, 0x100c, 0x1000, 0x1004, 0x2000, 0x2004];
    let mut recs = Vec::new();
    for (i, pc) in pcs.iter().enumerate() {
        let mut r = rec(i as u64, cls::RR32, 0, (i % 4) as u8);
        r.pc = *pc;
        r.next_pc = pc + 4;
        dst_fiber(&mut r);
        recs.push(r);
    }
    let r = run(
        &trace(recs),
        &profile(
            "[fetch]\nimpl = \"trace-chunk\"\ninsn_per_cycle = 4\nbytes_per_cycle = 16\nfetch_latency = 0\nchunk_insns = 4\n",
        ),
    )
    .unwrap();
    let get = |k: &str| {
        r.stats
            .iter()
            .find(|(name, _)| name.as_str() == k)
            .map(|(_, v)| *v)
    };
    assert_eq!(get("chunk.hits"), Some(1));
    assert_eq!(get("chunk.mismatch_exits"), Some(1));
    check_stack(&r);
}
