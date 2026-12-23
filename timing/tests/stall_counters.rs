//! Stall-counter gates (user rulings 2026-12-22): ideal machine
//! is pure dataflow at profile latencies; real stalls are
//! binding-constraint attribution on the real critical path;
//! ideal + stalls + interaction_overlap == total exactly.
//!
//! Same test machine as microbench.rs unless overridden: fetch
//! ideal, predictor ideal, cache fixed-latency 4 (= L1 latency),
//! ROB unbounded, promote 0, ALU latency 1.

use dagger_timing::trace::{cls, dst_kind, src_kind, Record, Trace};
use dagger_timing::{run_with_options, Profile, Report};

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
        meta: "stall-microbench".into(),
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
    let mut p = Profile::parse("stall-microbench", base).unwrap();
    if !extra.is_empty() {
        p.merge(&Profile::parse("delta", extra).unwrap());
    }
    p
}

fn run_stall(recs: Vec<Record>, extra: &str) -> Report {
    let r = run_with_options(&trace(recs), &profile(extra), true).unwrap();
    let stall = r.stall.as_ref().expect("stall counters enabled");
    // Exact identities, every gate.
    let ideal_sum: i64 = stall.ideal_breakdown.values().sum();
    assert_eq!(ideal_sum, stall.ideal_cycles, "ideal breakdown: {r:?}");
    let stall_sum: i64 = stall.stalls.values().sum();
    assert_eq!(
        stall.ideal_cycles + stall_sum + stall.interaction_overlap,
        r.cycles,
        "ideal + stalls + interaction == total: {r:?}"
    );
    assert_eq!(
        stall.interaction_overlap, 0,
        "net attribution absorbs overlap: {r:?}"
    );
    r
}

fn stall(r: &Report, cat: &str) -> i64 {
    r.stall.as_ref().unwrap().stalls[cat]
}
fn ideal(r: &Report, cat: &str) -> i64 {
    r.stall.as_ref().unwrap().ideal_breakdown[cat]
}

#[test]
fn pure_chain_all_ideal_zero_stalls() {
    // 10-instruction fiber chain: total 11, all ISA/fixed-latency.
    let mut recs = Vec::new();
    for i in 0..10u64 {
        let mut r = rec(i, if i == 0 { cls::RR32 } else { cls::CHAIN }, 0, 0);
        dst_fiber(&mut r);
        if i > 0 {
            src(&mut r, 0, src_kind::CHAIN, (i - 1) as i64, 0);
        }
        recs.push(r);
    }
    let r = run_stall(recs, "");
    assert_eq!(r.cycles, 11);
    let s = r.stall.as_ref().unwrap();
    assert_eq!(s.ideal_cycles, 11);
    assert_eq!(s.interaction_overlap, 0);
    assert!(s.stalls.values().all(|&v| v == 0), "{s:?}");
    // Ideal breakdown: first latency + 9 chain cadences are the
    // integer chain; terminal commit cycle separate.
    assert_eq!(ideal(&r, "int_chain") + ideal(&r, "chain_cadence"), 10);
    assert_eq!(ideal(&r, "terminal_commit"), 1);
}

#[test]
fn width_bound_issue_width_stall_exact() {
    // 8 independent heads, head width 2: total 5, ideal 2,
    // fiber-head-width stall exactly 3.
    let mut recs = Vec::new();
    for i in 0..8u64 {
        let mut r = rec(i, cls::RR32, 0, i as u8);
        dst_fiber(&mut r);
        recs.push(r);
    }
    let r = run_stall(recs, "[issue]\nhead_width_lane = 2\n");
    assert_eq!(r.cycles, 5);
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 2);
    assert_eq!(stall(&r, "fiber_head_width"), 3);
    assert_eq!(r.stall.as_ref().unwrap().interaction_overlap, 0);
}

fn load_chain() -> Vec<Record> {
    let mut desc = rec(0, cls::LDOPX, 0, 0);
    desc.aux = 3;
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
fn load_l1_hit_all_ideal() {
    // Phase 1 + L1 latency 4 + cone 3 + terminal 1 = 9, no stall.
    let r = run_stall(load_chain(), "");
    assert_eq!(r.cycles, 9);
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 9);
    assert_eq!(ideal(&r, "load_l1_chain"), 4);
    assert_eq!(ideal(&r, "descriptor_phase"), 1);
    assert!(r.stall.as_ref().unwrap().stalls.values().all(|&v| v == 0));
}

#[test]
fn load_dram_miss_and_replay_stall_exact() {
    // Cold exact-tags: DRAM return 81, cone replays completing
    // 82/83/84, total 85. Ideal 9. Net stall: DRAM excess 80-4=76
    // on the descriptor commit advance. Replay re-execution
    // occupies the same cycles the ideal cone latency would, so
    // net replay drain is 0 here (wasted slots are in stats;
    // replay charges cycles only when wasted slots bind others).
    let r = run_stall(
        load_chain(),
        "[cache]\nimpl = \"exact-tags\"\ndram_latency = 80\nl1_latency = 4\n",
    );
    assert_eq!(r.cycles, 85);
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 9);
    assert_eq!(stall(&r, "l2_miss_dram"), 76);
    assert_eq!(stall(&r, "replay_waste"), 0);
    assert_eq!(r.stats["core.replay_instructions"], 3);
}

#[test]
fn load_l2_hit_stall_exact() {
    // Prefetch-only kind=3 fills: A into L1+L2, B evicts A from
    // 1KB/1-way L1D (same set), demand load A hits L2.
    // Demand phase ready 1, L2 return 1+12=13, total 14.
    // Ideal: phase 1 + L1 4 + terminal 1 = 6. Stall L1->L2
    // excess 12-4 = 8 exactly.
    let mut recs = Vec::new();
    let mut seq = 0u64;
    for ea in [0x1_0000u64, 0x1_0400] {
        let desc = seq;
        let mut d = rec(seq, cls::LDOPX, 0, 0);
        d.aux = 3 | (3 << 7); // size 8, kind 3 prefetch-only
        d.aux2 = -1;
        d.desc_seq = seq as i64;
        d.ndst = 1;
        d.dst_meta[0] = dst_kind::DESC_LOAD;
        recs.push(d);
        seq += 1;
        let mut ph = rec(seq, cls::RI32, 0, 0);
        ph.mem_ea = ea;
        ph.desc_seq = desc as i64;
        ph.ndst = 1;
        ph.dst_meta[0] = dst_kind::PHASE | (13 << 16);
        recs.push(ph);
        seq += 1;
    }
    let desc = seq;
    let mut d = rec(seq, cls::LDOPX, 0, 0);
    d.aux = 3;
    d.aux2 = -1;
    d.desc_seq = seq as i64;
    d.ndst = 1;
    d.dst_meta[0] = dst_kind::DESC_LOAD;
    recs.push(d);
    seq += 1;
    let mut ph = rec(seq, cls::RI32, 0, 0);
    ph.mem_ea = 0x1_0000;
    ph.desc_seq = desc as i64;
    ph.ndst = 1;
    ph.dst_meta[0] = dst_kind::PHASE | (13 << 16);
    recs.push(ph);
    let r = run_stall(
        recs,
        "[cache]\nimpl = \"exact-tags\"\nl1d_kb = 1\nl1d_ways = 1\nl1_latency = 4\nl2_latency = 12\n",
    );
    assert_eq!(r.cycles, 14, "{r:?}");
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 6);
    assert_eq!(stall(&r, "l1_miss_l2"), 8);
    assert_eq!(r.stall.as_ref().unwrap().interaction_overlap, 0);
}

#[test]
fn mispredict_stall_exact() {
    // Taken branch + 4 independent, static-not-taken, penalty 12:
    // total 14, ideal 2 (pure dataflow), branch stall exactly 12.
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
    let r = run_stall(
        recs,
        "[fetch]\nimpl = \"width\"\ninsn_per_cycle = 4\nbytes_per_cycle = 64\nfetch_latency = 0\n[core]\nmispredict_penalty = 12\n[predictor]\nimpl = \"static-not-taken\"\n",
    );
    assert_eq!(r.cycles, 14);
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 2);
    assert_eq!(stall(&r, "branch_mispredict"), 12);
    assert_eq!(r.stall.as_ref().unwrap().interaction_overlap, 0);
}

#[test]
fn mshr_capacity_stall_exact() {
    // Two independent cold loads, one L1 MSHR: first DRAM return
    // 81, second waits for the MSHR until 81 then DRAM to 161,
    // total 162. Ideal 6 (phase 1 + L1 4 + terminal 1).
    // Stalls: MSHR wait 80 + DRAM excess 76 = 156 exactly.
    let mut recs = Vec::new();
    let mut seq = 0u64;
    for ea in [0x1_0000u64, 0x2_0000] {
        let desc = seq;
        let mut d = rec(seq, cls::LDOPX, 0, 0);
        d.aux = 3;
        d.aux2 = -1;
        d.desc_seq = seq as i64;
        d.ndst = 1;
        d.dst_meta[0] = dst_kind::DESC_LOAD;
        recs.push(d);
        seq += 1;
        let mut ph = rec(seq, cls::RI32, 0, 0);
        ph.mem_ea = ea;
        ph.desc_seq = desc as i64;
        ph.ndst = 1;
        ph.dst_meta[0] = dst_kind::PHASE | (13 << 16);
        recs.push(ph);
        seq += 1;
    }
    let r = run_stall(
        recs,
        "[cache]\nimpl = \"exact-tags\"\nl1_mshr = 1\ndram_latency = 80\nl1_latency = 4\n",
    );
    assert_eq!(r.cycles, 162, "{r:?}");
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 6);
    assert_eq!(stall(&r, "mshr_capacity"), 80);
    assert_eq!(stall(&r, "l2_miss_dram"), 76);
    assert_eq!(r.stall.as_ref().unwrap().interaction_overlap, 0);
}

#[test]
fn remote_latency_stall_exact() {
    // Producer completes 1, remote latency 2 (+port slot at 1):
    // consumer issue 3 complete 4, total 5. Ideal 3 (producer 1 +
    // consumer 1 + terminal 1). Remote latency stall exactly 2.
    let mut prod = rec(0, cls::RR32, 0, 0);
    dst_fiber(&mut prod);
    let mut cons = rec(1, cls::RR32, 1, 0);
    dst_fiber(&mut cons);
    src(&mut cons, 0, src_kind::REMOTE, 0, 0);
    let r = run_stall(vec![prod, cons], "");
    assert_eq!(r.cycles, 5);
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 3);
    assert_eq!(stall(&r, "remote_latency"), 2);
    assert_eq!(stall(&r, "remote_ports"), 0);
    assert_eq!(r.stall.as_ref().unwrap().interaction_overlap, 0);
}

#[test]
fn contract_unknown_wait_stall() {
    // Slow store data chain (ready 5, STD complete 6), unknown
    // load gate drains to anchor 6, fixed-latency return 10,
    // total 11. Ideal dataflow: store chain 6 vs load phase 1 +
    // L1 4 = 5, terminal 1 => ideal 7. Gross contract wait on
    // the load path is 5 (gate 6 - addr ready 1); interaction
    // absorbs the part hidden under the store chain.
    let mut recs = Vec::new();
    let mut seq = 0u64;
    for i in 0..5u64 {
        let mut r = rec(seq, if i == 0 { cls::RR32 } else { cls::CHAIN }, 0, 0);
        dst_fiber(&mut r);
        if i > 0 {
            src(&mut r, 0, src_kind::CHAIN, (seq - 1) as i64, 0);
        }
        recs.push(r);
        seq += 1;
    }
    let sd = seq;
    let mut d = rec(seq, cls::STOPX, 0, 0);
    d.aux = 3 | (1 << 2);
    d.desc_seq = seq as i64;
    d.ndst = 1;
    d.dst_meta[0] = dst_kind::DESC_STORE;
    d.dst_slot[0] = 0;
    recs.push(d);
    seq += 1;
    let mut sta = rec(seq, cls::RI32, 0, 0);
    sta.mem_ea = 0x1_0000;
    sta.desc_seq = sd as i64;
    sta.ndst = 1;
    sta.dst_meta[0] = dst_kind::PHASE | (14 << 16);
    recs.push(sta);
    seq += 1;
    let mut std_ = rec(seq, cls::RI32, 0, 0);
    std_.desc_seq = sd as i64;
    std_.ndst = 1;
    std_.dst_meta[0] = dst_kind::PHASE | (15 << 16);
    src(&mut std_, 0, src_kind::HAND, 4, 0);
    recs.push(std_);
    seq += 1;
    let ld = seq;
    let mut d = rec(seq, cls::LDOPX, 0, 0);
    d.aux = 3 | (1 << 2); // unknown mode
    d.aux2 = 0;
    d.desc_seq = seq as i64;
    d.ndst = 1;
    d.dst_meta[0] = dst_kind::DESC_LOAD;
    recs.push(d);
    seq += 1;
    let mut ph = rec(seq, cls::RI32, 0, 0);
    ph.mem_ea = 0x1_0000;
    ph.desc_seq = ld as i64;
    ph.ndst = 1;
    ph.dst_meta[0] = dst_kind::PHASE | (13 << 16);
    recs.push(ph);
    let r = run_stall(recs, "");
    assert_eq!(r.cycles, 11);
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 7);
    assert_eq!(stall(&r, "lsq_contract_wait"), 4);
}

#[test]
fn steady_state_promote_inherits_dispatch_width() {
    // Promote is a pipeline stage (user correction 2026-12-22):
    // steady-state dispatch+promote binding inherits the dispatch
    // root cause; only the cold-start refill episode charges
    // promote_latency. 8 independent heads, dispatch width 1,
    // promote 1: dispatch 0..7, issue dispatch+1, complete
    // dispatch+2, total 10, ideal 2. Excess 8 = promote 1 (first
    // dispatch into empty window) + dispatch_width 7 (steady
    // state: window non-empty, last commit after dispatch).
    let mut recs = Vec::new();
    for i in 0..8u64 {
        let mut r = rec(i, cls::RR32, 0, i as u8);
        dst_fiber(&mut r);
        recs.push(r);
    }
    let r = run_stall(
        recs,
        "[core]\npromote_latency = 1\n[rob]\nimpl = \"window\"\ndispatch_width = 1\ncommit_width = 8\nrob_entries = 192\n",
    );
    assert_eq!(r.cycles, 10, "{r:?}");
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 2);
    assert_eq!(stall(&r, "promote_latency"), 1);
    assert_eq!(stall(&r, "dispatch_width"), 7);
    assert_eq!(r.stats["core.promote_binding"], 8);
    assert_eq!(r.stats["core.promote_refill_charged"], 1);
    assert_eq!(r.stats["core.promote_inherited"], 7);
}

#[test]
fn post_mispredict_refill_charges_promote() {
    // Taken branch + 4 independent, static-not-taken, penalty 12,
    // promote 1: branch dispatch 0 issue 1 complete 2 (cold-start
    // refill promote binds); redirect floor 12, next dispatch 12
    // issue 13 complete 14, total 15, ideal 2. Excess 13 splits:
    // promote 2 (cold fill + post-redirect refill stage) +
    // branch_mispredict 11 (redirect penalty remainder; the
    // promote stage is neither swallowed by the branch segment
    // nor double-counted). Remaining refill instructions are
    // pipelined behind the first and charge no promote.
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
    let r = run_stall(
        recs,
        "[fetch]\nimpl = \"width\"\ninsn_per_cycle = 4\nbytes_per_cycle = 64\nfetch_latency = 0\n[core]\nmispredict_penalty = 12\npromote_latency = 1\n[predictor]\nimpl = \"static-not-taken\"\n",
    );
    assert_eq!(r.cycles, 15, "{r:?}");
    assert_eq!(r.stall.as_ref().unwrap().ideal_cycles, 2);
    assert_eq!(stall(&r, "promote_latency"), 2);
    assert_eq!(stall(&r, "branch_mispredict"), 11);
    assert_eq!(r.stats["core.promote_refill_charged"], 2);
}
