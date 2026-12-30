#!/usr/bin/env python3
"""Trace-chunk variant A sweep (docs/design/trace-chunks.md §7).

Replays candidate/current traces under packet / layout /
trace-chunk fetch at current and scaled machine points.
Traces: <dir>/{corpus,coremark,dhrystone}-{candidate,current}*.dgtr
(corpus may be per-file traces, summed).
"""
import argparse, glob, json, os, subprocess, sys, tempfile
from concurrent.futures import ThreadPoolExecutor

TIMING = "timing/target/release/dagger-timing"
BASE = "timing/profiles/dagger-base-v1.toml"
ENDPOINT = "timing/profiles/dagger-exp-endpoint-v1.toml"

def delta_text(encoding, point, mode):
    lines = []
    if point == "scaled":
        bpc = 128 if encoding == "candidate" else 32
        lines += ["[fetch]", "insn_per_cycle = 8", f"bytes_per_cycle = {bpc}",
                  "[rob]", "dispatch_width = 8", "commit_width = 8",
                  "rob_entries = 384",
                  "[issue]", "head_width_lane = 4", "fu_int = 4",
                  "fu_fp = 2", "fu_branch = 2", "fu_mem = 4", "fu_sys = 2",
                  "[core]", "checkpoint_cap = 64"]
    if mode != "width":
        lines += ["[fetch]"]
        if mode in ("packet", "layout"):
            lines.append(f'impl = "{mode}"')
        else:
            n = mode.replace("chunk", "").replace("meta", "")
            lines += ['impl = "trace-chunk"', f"chunk_insns = {n}",
                      "chunk_delivery_insns = 16",
                      "chunk_header_slots = 1",
                      "chunk_exit_penalty = 1",
                      "chunk_cache_entries = 1024",
                      "branches_per_chunk = 4"]
            if mode.endswith("meta"):
                lines += ["chunk_metadata = true", "[core]",
                          "promote_latency = 0"]
    return "\n".join(lines) + "\n"

def run_one(trace, encoding, point, mode, tmp):
    deltas = []
    if encoding == "candidate":
        deltas.append(ENDPOINT)
    text = delta_text(encoding, point, mode)
    if text.strip():
        path = os.path.join(tmp, f"{encoding}-{point}-{mode}.toml")
        with open(path, "w") as f:
            f.write(text)
        deltas.append(path)
    cmd = [TIMING, "--profile", BASE]
    for d in deltas:
        cmd += ["--delta", d]
    cmd += ["--stall-counters", "--json", trace]
    p = subprocess.run(cmd, capture_output=True, text=True)
    if p.returncode != 0:
        sys.stderr.write(p.stdout + p.stderr)
        raise SystemExit(f"timing failed: {' '.join(cmd)}")
    return json.loads(p.stdout)

def aggregate(results):
    agg = {"cycles": 0, "ideal": 0, "fetch_stall": 0, "instructions": 0,
           "stats": {}}
    for r in results:
        agg["cycles"] += r["cycles"]
        agg["instructions"] += r["instructions"]
        agg["ideal"] += r["stall_counters"]["ideal_cycles"]
        agg["fetch_stall"] += r["stall_counters"]["stalls"].get("fetch_width", 0)
        for k, v in r["stats"].items():
            if k.endswith("_x100"):
                continue  # derived ratio; recompute from raw sums
            agg["stats"][k] = agg["stats"].get(k, 0) + v
    return agg

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--trace-dir", required=True)
    ap.add_argument("--json", default="")
    args = ap.parse_args()
    modes = ["width", "packet", "layout", "chunk8", "chunk16",
             "chunk32", "chunk16meta"]
    out = {}
    jobs = []
    with tempfile.TemporaryDirectory() as tmp:
        for encoding in ("candidate", "current"):
            for prog in ("corpus", "coremark", "dhrystone"):
                traces = sorted(glob.glob(os.path.join(
                    args.trace_dir, f"{prog}-{encoding}*.dgtr")))
                if not traces:
                    raise SystemExit(f"no traces {prog}-{encoding} in {args.trace_dir}")
                for point in ("current", "scaled"):
                    for mode in modes:
                        jobs.append((encoding, prog, point, mode, traces))
        def work(job):
            encoding, prog, point, mode, traces = job
            agg = aggregate([run_one(t, encoding, point, mode, tmp)
                             for t in traces])
            return f"{encoding}/{prog}/{point}/{mode}", agg
        with ThreadPoolExecutor(max_workers=4) as ex:
            for key, agg in ex.map(work, jobs):
                out[key] = agg
                print(f"{key:45} cycles={agg['cycles']:>9} "
                      f"ideal={agg['ideal']:>9} fetch_stall={agg['fetch_stall']:>8}",
                      flush=True)
    if args.json:
        with open(args.json, "w") as f:
            json.dump(out, f, indent=1)
    # Summary deltas vs layout and packet.
    print("\n== delta vs layout (%) / vs packet (%) ==")
    for encoding in ("candidate", "current"):
        for prog in ("corpus", "coremark", "dhrystone"):
            for point in ("current", "scaled"):
                lay = out[f"{encoding}/{prog}/{point}/layout"]["cycles"]
                pkt = out[f"{encoding}/{prog}/{point}/packet"]["cycles"]
                row = []
                for mode in ("chunk8", "chunk16", "chunk32", "chunk16meta"):
                    c = out[f"{encoding}/{prog}/{point}/{mode}"]["cycles"]
                    row.append(f"{mode} {100*(c-lay)/lay:+.2f}/{100*(c-pkt)/pkt:+.2f}")
                print(f"{encoding:9} {prog:9} {point:7} layout-vs-packet "
                      f"{100*(lay-pkt)/pkt:+.2f}%  " + "  ".join(row))

if __name__ == "__main__":
    main()
