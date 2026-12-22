#!/usr/bin/env python3
"""DAGGER per-test-case lane usage (stage 4d follow-up measurement).

Breaks the corpus-aggregate 4d lane metrics down per corpus file
(the alloc_metrics corpus: 8 IR + 5 C + 2 runtime C; condmem.c is
the O12 overhead kernel and not in this corpus). For each file:
segments total/eligible/accepted multi-lane, slack-weighted lane
load share, activity-weighted cut/node, remote reads/insn, DAG
width stats, and static density at 2 lanes vs 1 lane vs memory-home
baseline (-dagger-alloc=off). Sorted by multi-lane uptake
(accepted/eligible). Run on whss5 from the dagger repo root:
  python3 llvm/tests/lane_per_test.py
Sail is functional: counts/bytes/shares only, no cycle claim.
CoreMark/Dhrystone are NOT in this corpus (D10 licence ruling).
"""
import os
import re
import subprocess
import sys
import tempfile
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import lane_measure as lm

BIN = lm.BIN
TRIPLE = lm.TRIPLE


def run(cmd):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if p.returncode != 0:
        sys.stderr.write(p.stdout + p.stderr)
        raise SystemExit(f"command failed: {cmd}")
    return p


def measure(obj):
    out = run(f"{BIN}/llvm-objdump -d {obj}").stdout
    insns = nbytes = 0
    for line in out.splitlines():
        m = re.match(r"\s*[0-9a-f]+:\s+((?:[0-9a-f]{2} )+)\s", line)
        if m:
            insns += 1
            nbytes += len(m.group(1).split())
    return insns, nbytes


def corpus_files():
    for name in lm.IR_CORPUS:
        yield name + ".ll", "ll", f"llvm/tests/{name}.ll"
    for name in lm.C_CORPUS:
        yield name + ".c", "c", f"llvm/tests/{name}.c"
    for path in lm.RUNTIME_C:
        yield os.path.basename(path), "c", path


def compile_one(tmp, label, kind, src, mode):
    """mode: 'lanes2' | 'lanes1' | 'off'. Returns (insns, bytes, stats)."""
    obj = f"{tmp}/{label}-{mode}.o"
    if mode == "off":
        alloc = "off"
        extra_llc = extra_clang = ""
    else:
        alloc = "on"
        n = "2" if mode == "lanes2" else "1"
        extra_llc = f" -dagger-alloc-lanes={n} -dagger-alloc-stats"
        extra_clang = (f" -mllvm -dagger-alloc-lanes={n}"
                       f" -mllvm -dagger-alloc-stats")
    if kind == "ll":
        p = run(f"{BIN}/llc -mtriple={TRIPLE} -dagger-alloc={alloc}"
                f"{extra_llc} -filetype=obj {src} -o {obj}")
    else:
        p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib "
                f"-Illvm/runtime -O2 -fno-builtin "
                f"-mllvm -dagger-alloc={alloc}{extra_clang} "
                f"-c {src} -o {obj}")
    stats = defaultdict(int)
    for line in p.stderr.splitlines():
        if line.startswith("DAGGER-ALLOC-STATS"):
            for kv in line.split()[1:]:
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    if v.lstrip("-").isdigit():
                        if k.startswith("max_") or k.endswith("_max"):
                            stats[k] = max(stats[k], int(v))
                        else:
                            stats[k] += int(v)
    insns, nbytes = measure(obj)
    return insns, nbytes, dict(stats)


def pct(sorted_vals, q):
    if not sorted_vals:
        return 0
    return sorted_vals[min(len(sorted_vals) - 1, int(q * len(sorted_vals)))]


def main():
    # DAG shape per file from the dump (same models as lane_measure).
    shape = {}
    with tempfile.TemporaryDirectory() as tmp:
        for name, stderr in lm.dump_corpus(tmp):
            models = []
            for seg in lm.parse(stderr):
                m = lm.segment_model(seg)
                if m:
                    models.append(m)
            widths = sorted(m["maxwidth"] for m in models)
            chains = sorted(len(m["chains"]) for m in models)
            act_nodes = sum(m["activity"] * m["nnodes"] for m in models)
            elig = [m for m in models
                    if len(m["chains"]) >= 2 and m["nnodes"] >= 8]
            act_elig = sum(m["activity"] * m["nnodes"] for m in elig)
            shape[name] = {
                "segs": len(models), "elig": len(elig),
                "width_med": pct(widths, 0.5), "width_p90": pct(widths, 0.9),
                "width_max": widths[-1] if widths else 0,
                "chains_med": pct(chains, 0.5),
                "chains_max": chains[-1] if chains else 0,
                "act_nodes": act_nodes, "act_elig": act_elig,
            }
        rows = []
        for label, kind, src in corpus_files():
            i2, b2, st = compile_one(tmp, label, kind, src, "lanes2")
            i1, b1, _ = compile_one(tmp, label, kind, src, "lanes1")
            i0, b0, _ = compile_one(tmp, label, kind, src, "off")
            s = shape[label]
            multi = st.get("segments_multi", 0)
            declined = st.get("segments_declined", 0)
            load0 = st.get("lane_load0_centi", 0)
            load1 = st.get("lane_load1_centi", 0)
            rows.append({
                "label": label, **s, "multi": multi, "declined": declined,
                "uptake": multi / s["elig"] if s["elig"] else 0.0,
                "share1": (load1 / (load0 + load1)
                           if load0 + load1 > 0 else None),
                "cut_node": (st.get("cut_milli", 0) / 1000.0
                             / max(s["act_nodes"], 1)),
                "remote_insn": st.get("remote_reads", 0) / max(i2, 1),
                "remote": st.get("remote_reads", 0),
                "imports": st.get("imports", 0),
                "fork_exports": st.get("fork_exports", 0),
                "i2": i2, "b2": b2, "i1": i1, "b1": b1, "i0": i0, "b0": b0,
            })
    rows.sort(key=lambda r: (-r["uptake"], -r["multi"], r["label"]))
    print("| test | segs | elig | multi | uptake | lane1 share | "
          "cut/node | remote/insn | width med/p90/max | chains med/max | "
          "insns 2L/1L/base | bytes 2L/1L/base |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|---|---|---|---|")
    for r in rows:
        share = f"{r['share1']:.1%}" if r["share1"] is not None else "—"
        print(f"| {r['label']} | {r['segs']} | {r['elig']} | {r['multi']} "
              f"| {r['uptake']:.0%} | {share} | {r['cut_node']:.4f} "
              f"| {r['remote_insn']:.4f} "
              f"| {r['width_med']}/{r['width_p90']}/{r['width_max']} "
              f"| {r['chains_med']}/{r['chains_max']} "
              f"| {r['i2']}/{r['i1']}/{r['i0']} "
              f"| {r['b2']}/{r['b1']}/{r['b0']} |")
    tot = {k: sum(r[k] for r in rows)
           for k in ("segs", "elig", "multi", "declined", "i2", "b2",
                     "i1", "b1", "i0", "b0", "remote", "act_nodes")}
    print(f"| **total** | **{tot['segs']}** | **{tot['elig']}** | "
          f"**{tot['multi']}** | **{tot['multi']/max(tot['elig'],1):.0%}** "
          f"| | | **{tot['remote']/max(tot['i2'],1):.4f}** | | | "
          f"**{tot['i2']}/{tot['i1']}/{tot['i0']}** | "
          f"**{tot['b2']}/{tot['b1']}/{tot['b0']}** |")
    print()
    print(f"declined={tot['declined']} activity-weighted nodes="
          f"{tot['act_nodes']}")
    for r in rows:
        print(f"  {r['label']}: imports={r['imports']} "
              f"fork_exports={r['fork_exports']} remote={r['remote']} "
              f"act_elig_share={r['act_elig']/max(r['act_nodes'],1):.1%}")


if __name__ == "__main__":
    main()
