#!/usr/bin/env python3
"""DAGGER experimental endpoint measurement (Stage X1c).

Design: docs/design/experimental-encoding.md sections 8/12.
Compiles the C corpus (hello/fib/mem/fp/abi/condmem) in four
variants -- current ISA 1-lane / 2-lane, experimental endpoint
1-lane / 2-lane (plus optional endpoint 4-lane) -- validates
each under Sail (endpoint: DAGGER_EXP=1, contract checking on,
stdout/exit must match the current encoding), captures a binary
trace per run, and replays it through dagger-timing with
--stall-counters: current variants on dagger-base-v1, endpoint
variants on base + dagger-exp-endpoint-v1 (fetch/I-cache
normalised, LSQ capacities at endpoint maxima). Endpoint
2-lane is also replayed on base + dagger-exp-fetchonly-v1 and
on unmodified base, decomposing width normalisation from
capacity scaling and exhibiting the 16 B/cycle fetch artifact.

Knob utilisation is read back from each trace (section 7.5
compiler honesty): lanes/fibers/hands/distances actually used,
remote-source share, result distances, alias classes, stream
ids, dep/link, and a count of descriptors whose wide fields
exceed the timing model's truncated aux decode (stream > 7,
dep/link > 63, alias class > 15 -- section 9 owed item), so a
trace that hits the owed decode is flagged, not trusted.

Usage (whss5, dagger repo root):
  python3 llvm/tests/exp_measure.py [--work DIR] [--exp4]
      [--json OUT.json]
  python3 llvm/tests/exp_measure.py --trace-stats TRACE.dgtr

Env: LLVM_BUILD, SAIL_EMU as in run_exp_tests.sh.
"""
import argparse
import json
import os
import re
import struct
import subprocess
import sys
from collections import Counter

BIN = os.environ.get(
    "LLVM_BUILD", "/Local/chenpeng/dagger-upstream/llvm-build-dagger") + "/bin"
TRIPLE = "dagger64-unknown-elf"
EMU = os.environ.get("SAIL_EMU", "sail/dagger-sim")
TIMING = os.environ.get("DAGGER_TIMING", "timing/target/release/dagger-timing")
CORPUS = [("hello", "hello dagger"), ("fib", "610"), ("mem", ""),
          ("fp", ""), ("abi", "abi ok -42 123456789 3.250 %"),
          ("condmem", "")]
# label -> (extra -mllvm flags, sail env, timing deltas)
VARIANTS = {
    "cur1": (["-dagger-alloc-lanes=1"], {}, []),
    "cur2": (["-dagger-alloc-lanes=2"], {}, []),
    "exp1": (["-dagger-exp", "-dagger-alloc-lanes=1"],
             {"DAGGER_EXP": "1"}, ["timing/profiles/dagger-exp-endpoint-v1.toml"]),
    "exp2": (["-dagger-exp", "-dagger-alloc-lanes=2"],
             {"DAGGER_EXP": "1"}, ["timing/profiles/dagger-exp-endpoint-v1.toml"]),
    "exp4": (["-dagger-exp", "-dagger-alloc-lanes=4"],
             {"DAGGER_EXP": "1"}, ["timing/profiles/dagger-exp-endpoint-v1.toml"]),
    # Control point (section 7 step 2): current restrictions
    # re-imposed in the wide format. Fetch normalisation
    # applies (16 B/insn); LSQ capacities stay at base, so
    # the fetchonly delta is the right profile.
    "ctrl2": (["-dagger-exp-preset=current", "-dagger-alloc-lanes=2"],
              {"DAGGER_EXP": "1",
               "DAGGER_EXP_LIMITS":
               "lanes=4,hands=16,fibers=32,reach=32,remote=1,"
               "remotewrite=0,dest=0,alias=16,stream=7,result=96,"
               "loadwin=96,storewin=64,descwin=160,mailbox=8,"
               "dep=63,link=63,offset=256"},
              ["timing/profiles/dagger-exp-fetchonly-v1.toml"]),
}
REC = struct.Struct("<QQQQQqqq4q4I2I2iHBBBBBB")
assert REC.size == 136
CLS_LDOP = (7, 18)      # LDOP16, LDOPX
CLS_STOP = (8, 19)      # STOP16, STOPX
CLS_EVENT_STREAM = 1
SRC_HAND, SRC_REMOTE, SRC_RESULT, SRC_CHAIN = 1, 2, 3, 4


def run(cmd, env=None, timeout=900):
    p = subprocess.run(cmd, capture_output=True, text=True,
                       env={**os.environ, **(env or {})}, timeout=timeout)
    return p


def must(cmd, env=None):
    p = run(cmd, env)
    if p.returncode != 0:
        sys.stderr.write(p.stdout + p.stderr)
        raise SystemExit(f"command failed: {' '.join(cmd)}")
    return p


def trace_stats(path):
    """Knob utilisation + aux-truncation hazard count from a trace."""
    st = {"dyn_insns": 0, "events": 0, "max_lane": 0, "max_fiber": 0,
          "lanes_used": set(), "fibers_used": set(),
          "src_kinds": Counter(), "max_hand": -1, "max_dist": -1,
          "max_remote_dist": -1, "max_result_dist": -1,
          "max_alias": -1, "max_stream": 0, "max_dep": -1,
          "max_link": -1, "aux_trunc_hazards": 0, "classes": Counter()}
    with open(path, "rb") as f:
        header = f.read(256)
        assert header[:4] == b"DGTR", path
        while True:
            buf = f.read(REC.size)
            if len(buf) < REC.size:
                break
            (_seq, _pc, _npc, _insn, _ea, _desc, aux, _aux2,
             _sp0, _sp1, _sp2, _sp3, sm0, sm1, sm2, sm3,
             _dm0, _dm1, _ds0, _ds1, cls, length, lane, fiber,
             flags, nsrc, _ndst) = REC.unpack(buf)
            if cls == 0:  # END trailer
                st["end_insns"] = aux
                continue
            if flags & 0x08 or length == 0:
                st["events"] += 1
                if cls == CLS_EVENT_STREAM:
                    st["max_stream"] = max(st["max_stream"],
                                           (aux >> 8) & 0xff)
                continue
            st["dyn_insns"] += 1
            st["classes"][cls] += 1
            st["max_lane"] = max(st["max_lane"], lane)
            st["max_fiber"] = max(st["max_fiber"], fiber)
            st["lanes_used"].add(lane)
            st["fibers_used"].add((lane, fiber))
            for meta in (sm0, sm1, sm2, sm3)[:nsrc]:
                kind = meta & 0xff
                hand = (meta >> 16) & 0xff
                dist = (meta >> 24) & 0xff
                st["src_kinds"][kind] += 1
                if kind in (SRC_HAND, SRC_REMOTE):
                    st["max_hand"] = max(st["max_hand"], hand)
                    st["max_dist"] = max(st["max_dist"], dist)
                    if kind == SRC_REMOTE:
                        st["max_remote_dist"] = max(
                            st["max_remote_dist"], dist)
                elif kind == SRC_RESULT:
                    st["max_result_dist"] = max(st["max_result_dist"], dist)
            if cls in CLS_LDOP:
                # Wide fields ride aux high bits (sail/trace.h);
                # low packing holds the truncation the timing
                # model still decodes.
                stream = (aux >> 25) & 0x1f
                dep = (aux >> 30) & 0xff
                if stream == 0 and dep == 0:  # current-ISA trace
                    stream = (aux >> 4) & 0x7
                    dep = (aux >> 9) & 0x3f
                st["max_stream"] = max(st["max_stream"], stream)
                st["max_dep"] = max(st["max_dep"], dep)
                if stream > 7 or dep > 63:
                    st["aux_trunc_hazards"] += 1
            elif cls in CLS_STOP:
                alias = (aux >> 22) & 0x3f
                link = (aux >> 28) & 0xff
                if alias == 0 and link == 0:
                    alias = (aux >> 2) & 0xf
                    link = (aux >> 6) & 0x3f
                st["max_alias"] = max(st["max_alias"], alias)
                st["max_link"] = max(st["max_link"], link)
                if alias > 15 or link > 63:
                    st["aux_trunc_hazards"] += 1
    remote = st["src_kinds"].get(SRC_REMOTE, 0)
    total_src = sum(st["src_kinds"].values())
    st["remote_src_share"] = remote / total_src if total_src else 0.0
    st["lanes_used"] = sorted(st["lanes_used"])
    st["fibers_used"] = len(st["fibers_used"])
    st["src_kinds"] = dict(sorted(st["src_kinds"].items()))
    st["classes"] = dict(sorted(st["classes"].items()))
    return st


def timing(trace, deltas):
    cmd = [TIMING, "--profile", "timing/profiles/dagger-base-v1.toml"]
    for d in deltas:
        cmd += ["--delta", d]
    cmd += ["--stall-counters", "--json", trace]
    return json.loads(must(cmd).stdout)


def build_variant(label, work):
    flags, sail_env, deltas = VARIANTS[label]
    mllvm = [x for f in flags for x in ("-mllvm", f)]
    clang = [f"{BIN}/clang", "-target", TRIPLE, "-ffreestanding",
             "-nostdlib", "-Illvm/runtime", "-Wall", "-Wextra"] + mllvm
    out = os.path.join(work, label)
    os.makedirs(out, exist_ok=True)
    runtime = []
    for src, extra in [("llvm/crt0/crt0.s", []),
                       ("llvm/runtime/syscalls.s", []),
                       ("llvm/runtime/string.c", ["-O2", "-fno-builtin"]),
                       ("llvm/runtime/divti3.c", ["-O2", "-fno-builtin"])]:
        obj = os.path.join(out, os.path.basename(src) + ".o")
        must(clang + extra + ["-c", src, "-o", obj])
        runtime.append(obj)
    results = {}
    for name, expected in CORPUS:
        elf = os.path.join(out, name + ".elf")
        must(clang + ["-O2", f"llvm/tests/{name}.c"] + runtime +
             ["-T", "llvm/crt0/dagger.ld", "-o", elf])
        # Static instruction count + .text bytes from disassembly.
        dis = must([f"{BIN}/llvm-objdump", "-d"] +
                   (["-mllvm", "-dagger-exp"] if not label.startswith("cur") else []) +
                   [elf]).stdout
        static = len(re.findall(r"^\s*[0-9a-f]+:\s+(?:[0-9a-f]{2} )+", dis, re.M))
        hdr = must([f"{BIN}/llvm-objdump", "-h", elf]).stdout
        m = re.search(r"\.text\s+([0-9a-f]+)", hdr)
        text_bytes = int(m.group(1), 16) if m else -1
        trace = os.path.join(out, name + ".dgtr")
        env = {**sail_env, "DAGGER_CHECK_CONTRACT": "1",
               "DAGGER_TRACE_FILE": trace,
               "DAGGER_TRACE_META": f"x1c {label} {name}",
               "DAGGER_TRACE_ELF": elf}
        p = run([EMU, "-e", elf], env, timeout=600)
        ok = p.returncode == 0 and p.stdout.strip() == expected
        if not ok:
            raise SystemExit(
                f"FAIL {label} {name}: exit {p.returncode} "
                f"output {p.stdout!r} expected {expected!r} {p.stderr!r}")
        rep = timing(trace, deltas)
        entry = {"static_insns": static, "text_bytes": text_bytes,
                 "stdout": p.stdout.strip(), "timing": rep,
                 "trace": trace_stats(trace)}
        if label == "exp2":
            entry["timing_fetchonly"] = timing(
                trace, ["timing/profiles/dagger-exp-fetchonly-v1.toml"])
            entry["timing_base_artifact"] = timing(trace, [])
        results[name] = entry
        sc = rep["stall_counters"]
        print(f"{label} {name}: static {static} dyn "
              f"{entry['trace']['dyn_insns']} cycles {rep['cycles']} "
              f"ideal {sc['ideal_cycles']} fetch_width "
              f"{sc['stalls'].get('fetch_width', 0)}", flush=True)
    return results


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", default="/tmp/dagger-exp-measure")
    ap.add_argument("--exp4", action="store_true")
    ap.add_argument("--control", action="store_true")
    ap.add_argument("--json", default=None)
    ap.add_argument("--trace-stats", default=None)
    args = ap.parse_args()
    if args.trace_stats:
        print(json.dumps(trace_stats(args.trace_stats), indent=1,
                         default=str))
        return
    labels = ["cur1", "cur2", "exp1", "exp2"] + (["exp4"] if args.exp4 else []) \
        + (["ctrl2"] if args.control else [])
    all_results = {label: build_variant(label, args.work) for label in labels}
    if args.json:
        with open(args.json, "w") as f:
            json.dump(all_results, f, indent=1, default=str)
    # Summary table: cycles / ideal per corpus program.
    print("\n| program | " + " | ".join(
        f"{l} cyc/ideal" for l in labels) + " | exp2 fetchonly | exp2 base(artifact) |")
    print("|---|" + "---|" * (len(labels) + 2))
    for name, _ in CORPUS:
        cells = []
        for label in labels:
            e = all_results[label][name]
            cells.append(f"{e['timing']['cycles']}/"
                         f"{e['timing']['stall_counters']['ideal_cycles']}")
        e2 = all_results["exp2"][name]
        cells.append(str(e2["timing_fetchonly"]["cycles"]))
        cells.append(str(e2["timing_base_artifact"]["cycles"]))
        print(f"| {name} | " + " | ".join(cells) + " |")


if __name__ == "__main__":
    main()
