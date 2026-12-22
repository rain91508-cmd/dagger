#!/usr/bin/env python3
"""DAGGER Phase 4 stage 4e density metrics (design section 7.3).

Compiles the C/IR test corpus allocated and with -dagger-alloc=off
(memory-home baseline, ruling D2), measures static text bytes,
instruction count, width histogram (llvm-objdump), and aggregates
compiler-emitted allocator statistics (-dagger-alloc-stats): relay/PAD
rates, chain-local fraction, delta histogram, fallback rate by failure
mode. Sail is functional; these are counts and bytes, not cycles.
Run on whss5 from the dagger repo root.
"""
import os
import re
import subprocess
import sys
import tempfile

BIN = os.environ.get(
    "LLVM_BUILD", "/Local/chenpeng/dagger-upstream/llvm-build-dagger") + "/bin"
TRIPLE = "dagger64-unknown-elf"

C_CORPUS = ["hello", "fib", "mem", "fp", "abi"]
IR_CORPUS = ["arith", "fib", "args", "varargs", "mem", "indirect",
             "libcalls", "libc"]
RUNTIME_C = ["llvm/runtime/string.c", "llvm/runtime/divti3.c"]


def run(cmd):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if p.returncode != 0:
        sys.stderr.write(p.stdout + p.stderr)
        raise SystemExit(f"command failed: {cmd}")
    return p


def measure(obj):
    out = run(f"{BIN}/llvm-objdump -d {obj}").stdout
    insns = 0
    nbytes = 0
    widths = {2: 0, 4: 0, 6: 0, 8: 0}
    for line in out.splitlines():
        m = re.match(r"\s*[0-9a-f]+:\s+((?:[0-9a-f]{2} )+)\s", line)
        if not m:
            continue
        size = len(m.group(1).split())
        insns += 1
        nbytes += size
        if size in widths:
            widths[size] += 1
    return insns, nbytes, widths


def compile_corpus(tmp, alloc, streams=True):
    """Return {name: (insns, bytes, widths)} and aggregated stats."""
    results = {}
    stats = {}
    flag_llc = f"-dagger-alloc={alloc}"
    flag_clang = f"-mllvm -dagger-alloc={alloc}"
    if not streams:
        flag_llc += " -dagger-alloc-streams=off"
        flag_clang += " -mllvm -dagger-alloc-streams=off"
    if alloc == "on" and streams:
        flag_llc += " -dagger-alloc-stats"
        flag_clang += " -mllvm -dagger-alloc-stats"

    def collect(name, obj, stderr):
        results[name] = measure(obj)
        for line in stderr.splitlines():
            if line.startswith("DAGGER-ALLOC-STATS"):
                for kv in line.split()[1:]:
                    if "=" in kv:
                        k, v = kv.split("=", 1)
                        if v.lstrip("-").isdigit():
                            if (k.startswith("max_") or k.endswith("_max")
                                    or k == "classes_used"):
                                stats[k] = max(stats.get(k, 0), int(v))
                            else:
                                stats[k] = stats.get(k, 0) + int(v)

    for name in IR_CORPUS:
        obj = f"{tmp}/{name}-{alloc}.o"
        p = run(f"{BIN}/llc -mtriple={TRIPLE} {flag_llc} -filetype=obj "
                f"llvm/tests/{name}.ll -o {obj}")
        collect(f"{name}.ll", obj, p.stderr)
    for name in C_CORPUS:
        obj = f"{tmp}/{name}-{alloc}.o"
        p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib "
                f"-Illvm/runtime -O2 -fno-builtin {flag_clang} "
                f"-c llvm/tests/{name}.c -o {obj}")
        collect(f"{name}.c", obj, p.stderr)
    for src in RUNTIME_C:
        name = os.path.basename(src)
        obj = f"{tmp}/{name}-{alloc}.o"
        p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib "
                f"-Illvm/runtime -O2 -fno-builtin {flag_clang} "
                f"-c {src} -o {obj}")
        collect(name, obj, p.stderr)
    return results, stats


def measure_functions(obj):
    out = run(f"{BIN}/llvm-objdump -d {obj}").stdout
    fns, cur = {}, None
    for line in out.splitlines():
        m = re.match(r"^[0-9a-f]+ <([^>]+)>:", line)
        if m:
            cur = m.group(1)
            fns[cur] = [0, 0]
            continue
        m = re.match(r"\s*[0-9a-f]+:\s+((?:[0-9a-f]{2} )+)\s", line)
        if m and cur:
            fns[cur][0] += 1
            fns[cur][1] += len(m.group(1).split())
    return fns


def condmem_overhead(tmp):
    """O12: conditional vs unconditional access, allocated + baseline."""
    lines = ["", "Conditional-access overhead (condmem.c, O12 branch+PAD):"]
    for opt in ("-O2", "-O0"):
        per = {}
        for alloc in ("on", "off"):
            obj = f"{tmp}/condmem-{alloc}{opt}.o"
            run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib "
                f"-Illvm/runtime {opt} -fno-builtin "
                f"-mllvm -dagger-alloc={alloc} "
                f"-c llvm/tests/condmem.c -o {obj}")
            per[alloc] = measure_functions(obj)
        for cond, uncond in (("cond_store", "uncond_store"),
                             ("cond_load", "uncond_load")):
            a, u = per["on"][cond], per["on"][uncond]
            b, bu = per["off"][cond], per["off"][uncond]
            lines.append(f"  {opt} {cond}: alloc {a[0]} insns/{a[1]} B "
                  f"(overhead +{a[0]-u[0]} insns/+{a[1]-u[1]} B vs "
                  f"{uncond}); baseline {b[0]} insns/{b[1]} B "
                  f"(overhead +{b[0]-bu[0]} insns/+{b[1]-bu[1]} B)")
    return lines


def main():
    with tempfile.TemporaryDirectory() as tmp:
        alloc, stats = compile_corpus(tmp, "on")
        nostream, _ = compile_corpus(tmp, "on", streams=False)
        base, _ = compile_corpus(tmp, "off")
        condmem_lines = condmem_overhead(tmp)
    print("| corpus | insns alloc | insns base | bytes alloc | bytes base "
          "| B/insn alloc | B/insn base |")
    print("|---|---:|---:|---:|---:|---:|---:|")
    tot = [0, 0, 0, 0]
    widths_a = {2: 0, 4: 0, 6: 0, 8: 0}
    widths_b = {2: 0, 4: 0, 6: 0, 8: 0}
    for name in alloc:
        ia, ba, wa = alloc[name]
        ib, bb, wb = base[name]
        for k in widths_a:
            widths_a[k] += wa[k]
            widths_b[k] += wb[k]
        tot[0] += ia; tot[1] += ib; tot[2] += ba; tot[3] += bb
        print(f"| {name} | {ia} | {ib} | {ba} | {bb} | "
              f"{ba/max(ia,1):.2f} | {bb/max(ib,1):.2f} |")
    print(f"| **total** | **{tot[0]}** | **{tot[1]}** | **{tot[2]}** | "
          f"**{tot[3]}** | **{tot[2]/tot[0]:.2f}** | "
          f"**{tot[3]/tot[1]:.2f}** |")
    print()
    print(f"Width histogram allocated: 16b={widths_a[2]} 32b={widths_a[4]} "
          f"48b={widths_a[6]} 64b={widths_a[8]}")
    print(f"Width histogram baseline:  16b={widths_b[2]} 32b={widths_b[4]} "
          f"48b={widths_b[6]} 64b={widths_b[8]}")
    print()
    nodes = max(stats.get("nodes", 0), 1)
    print("Allocator statistics (allocated corpus aggregate):")
    for k in sorted(stats):
        print(f"  {k}={stats[k]}")
    print(f"  chain_local_fraction={stats.get('chain_local',0)/nodes:.3f}")
    print(f"  relays_per_100_nodes={100*stats.get('relays',0)/nodes:.2f}")
    print(f"  pads_per_100_nodes={100*stats.get('pads',0)/nodes:.2f}")
    joins = max(stats.get("joins", 0), 1)
    phis = max(stats.get("phis", 0), 1)
    print(f"  republishes_per_phi={stats.get('republishes',0)/phis:.2f}")
    print(f"  pads_per_join={stats.get('pads',0)/joins:.2f}")
    print(f"  pad_plus_republish_per_join="
          f"{(stats.get('pads',0)+stats.get('republishes',0))/joins:.2f}")
    print(f"  agreements={stats.get('agreements',0)} "
          f"pad_agreements={stats.get('pad_agreements',0)} "
          f"(agreement-by-construction saving vs republish baseline)")
    cross = max(stats.get("cross_values", 0), 1)
    print(f"  hand_resident_fraction="
          f"{stats.get('hand_resident',0)/cross:.3f} "
          f"homed={stats.get('homed_values',0)} remats={stats.get('remats',0)}")
    print(f"  boundary_homes={stats.get('boundary_homes',0)} "
          f"(call={stats.get('boundary_call',0)} "
          f"barrier={stats.get('boundary_barrier',0)} "
          f"reach={stats.get('boundary_reach',0)} "
          f"phi={stats.get('boundary_phi',0)} "
          f"other={stats.get('boundary_other',0)})")
    print(f"  invariant_exports={stats.get('invariant_exports',0)} "
          f"invariant_loop_writes={stats.get('invariant_loop_writes',0)} "
          f"backedge_pads={stats.get('backedge_pads',0)} "
          f"backedge_republishes={stats.get('backedge_republishes',0)} "
          f"induction_chains={stats.get('induction_chains',0)}")
    print(f"  captures={stats.get('captures',0)} "
          f"publishes={stats.get('publishes',0)} "
          f"publish_bursts={stats.get('publish_bursts',0)} "
          f"call_live_across_homed={stats.get('call_live_across_homed',0)} "
          f"call_live_across_remat={stats.get('call_live_across_remat',0)}")
    fb = (stats.get("value_fallback", 0) + stats.get("block_fallback", 0)
          + stats.get("function_fallback", 0))
    modes = {m: stats.get(f"mode_{m}", 0)
             for m in ("none", "unknown", "guaranteed", "chained")}
    loads = max(sum(modes.values()), 1)
    print("  contract mode distribution (user loads): " + " ".join(
        f"{m}={modes[m]} ({100*modes[m]/loads:.1f}%)" for m in modes)
        + f" of {sum(modes.values())}")
    modes_nv = {m: stats.get(f"mode_{m}_nv", 0)
                for m in ("none", "unknown", "guaranteed", "chained")}
    loads_nv = max(sum(modes_nv.values()), 1)
    print("  contract mode distribution (non-volatile user loads): "
          + " ".join(f"{m}={modes_nv[m]} ({100*modes_nv[m]/loads_nv:.1f}%)"
                     for m in modes_nv)
          + f" of {sum(modes_nv.values())}")
    print(f"  store classes: class0={stats.get('store_class0',0)} "
          f"classn={stats.get('store_classn',0)} "
          f"classes_used_max={stats.get('classes_used',0)} "
          f"overflow={stats.get('class_overflow',0)}")
    lead_n = max(stats.get("desc_lead_count", 0), 1)
    print(f"  descriptor lead: avg={stats.get('desc_lead_sum',0)/lead_n:.2f} "
          f"max={stats.get('desc_lead_max',0)} over {lead_n} phases; "
          f"max_window_dist={stats.get('max_window_dist',0)}")
    print(f"  reuse: loads={stats.get('reuse_loads',0)} "
          f"stores={stats.get('reuse_stores',0)} "
          f"chain_max={stats.get('reuse_chain_max',0)} "
          f"dep_max={stats.get('dep_max',0)} "
          f"walk_max={stats.get('walk_max',0)}")
    print(f"  equalisation pads: sta={stats.get('sta_pad_amount',0)} "
          f"lda={stats.get('lda_pad_amount',0)} "
          f"cond_load={stats.get('cond_load_pads',0)} "
          f"phase_relax_skipped={stats.get('phase_relax_skipped',0)}")
    print(f"  downgrades to unknown: "
          f"noproof={stats.get('downgrade_noproof',0)} "
          f"dep={stats.get('downgrade_dep',0)} "
          f"callgap={stats.get('downgrade_callgap',0)} "
          f"link={stats.get('downgrade_link',0)} "
          f"volatile={stats.get('downgrade_volatile',0)} "
          f"class={stats.get('downgrade_class',0)}")
    # Stage 4d multi-lane summary (design section 6.1).
    act = max(stats.get("lane_activity", 0), 1)
    load0 = stats.get("lane_load0_centi", 0)
    load1 = stats.get("lane_load1_centi", 0)
    print(f"  multi-lane: segments_multi={stats.get('segments_multi',0)} "
          f"declined={stats.get('segments_declined',0)} "
          f"lane_fallback={stats.get('lane_fallback',0)} "
          f"remote_reads={stats.get('remote_reads',0)} "
          f"({stats.get('remote_reads',0)/max(tot[0],1):.4f}/insn) "
          f"imports={stats.get('imports',0)} "
          f"fork_exports={stats.get('fork_exports',0)} "
          f"hand0_exports={stats.get('hand0_exports',0)}")
    print(f"  lane balance: activity-weighted cut="
          f"{stats.get('cut_milli',0)/1000.0:.1f} "
          f"imbalance(max/mean)="
          f"{stats.get('imbalance_centi',0)/100.0/act:.3f} "
          f"lane0 load share={load0/max(load0+load1,1):.1%} "
          f"lane1 load share={load1/max(load0+load1,1):.1%}")
    print(f"  fallback_events={fb} "
          f"(reach={stats.get('fb_reach',0)} fiber={stats.get('fb_fiber',0)} "
          f"join={stats.get('fb_join',0)} "
          f"loopdrift={stats.get('fb_loopdrift',0)} "
          f"window={stats.get('fb_window',0)} "
          f"cursor={stats.get('fb_cursor',0)})")
    # Stage 4e prefetch-stream summary (design section 6.2).
    # Emission cost only: Sail is functional and cannot measure
    # stream benefit. Overhead is allocated-with-streams minus
    # allocated-streams-off (the 4d codegen) over the corpus.
    ns_insns = sum(v[0] for v in nostream.values())
    ns_bytes = sum(v[1] for v in nostream.values())
    regions = max(stats.get("stream_regions", 0), 1)
    loops = max(stats.get("stream_loops", 0), 1)
    print(f"  streams: regions={stats.get('stream_regions',0)} "
          f"streams={stats.get('streams',0)} "
          f"triggers={stats.get('stream_triggers',0)} "
          f"ldesc={stats.get('stream_ldesc',0)} "
          f"pfconf={stats.get('stream_pfconf',0)} "
          f"push={stats.get('stream_push',0)} "
          f"pop={stats.get('stream_pop',0)} "
          f"sparse={stats.get('stream_sparse',0)} "
          f"kind3={stats.get('stream_kind3',0)} "
          f"split_edges={stats.get('stream_split_edges',0)} "
          f"fallback={stats.get('stream_fallback',0)}")
    print(f"  stream emission: config_insns="
          f"{stats.get('stream_config_insns',0)} "
          f"config_bytes={stats.get('stream_config_bytes',0)} "
          f"({stats.get('stream_config_bytes',0)/regions:.1f} B/region, "
          f"{stats.get('streams',0)/loops:.2f} streams/loop, "
          f"trigger rate {stats.get('stream_triggers',0)}/"
          f"{sum(modes.values())} user loads)")
    print(f"  density vs streams-off (4d): insns {tot[0]} vs "
          f"{ns_insns} (+{tot[0]-ns_insns}), bytes {tot[2]} vs "
          f"{ns_bytes} (+{tot[2]-ns_bytes})")
    declines = {k: stats.get(f"stream_decline_{k}", 0) for k in
                ("volatile", "frame", "unknown_trip", "short_trip",
                 "footprint", "nonaffine", "shape", "window", "base",
                 "stride", "store_only")}
    print(f"  stream candidates={stats.get('stream_candidates',0)} "
          f"declines: " + " ".join(f"{k}={v}" for k, v in
                                   declines.items()))
    for line in condmem_lines:
        print(line)


if __name__ == "__main__":
    main()
