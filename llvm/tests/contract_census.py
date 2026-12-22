#!/usr/bin/env python3
"""DAGGER section 6.3 unknown-mode census.

Compiles the alloc_metrics corpus (plus optional extra files given on
the command line) with -dagger-alloc-dump-contract and classifies
every user load: mode distribution over all loads and over
non-volatile loads (the section 6.3 headline), and a cause for every
unknown load. Causes are assigned from the raw proof facts the
allocator dumps, in this priority order:

  volatile          volatile/MMIO barrier load (unknown is the floor)
  post-call         a call gap may precede and the object is
                    accessible to the callee (call/gap downgrade)
  unknown-pointer   address provenance unknown (loop variant split)
  loop-carried      may-alias producer reaches the load only via a
                    back edge (MemoryPhi / per-iteration producer)
  join-phi          may-alias producer on some but not all paths
  cross-region      dominating producer, but a call/loop-header/join
                    region boundary breaks the STA distance
  template-gap      skeleton-template may-store gap may precede
  alias-granularity known base, producers exist, no proof above
  other             none of the above facts

Run on whss5 from the dagger repo root. Extra corpus files may be
passed as arguments (.ll via llc, .c via clang -O2); they are
reported as a separate extended corpus so the alloc_metrics corpus
numbers stay comparable across attacks.
"""
import os
import subprocess
import sys
import tempfile
from collections import Counter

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


def parse(stderr, source):
    loads = []
    for line in stderr.splitlines():
        if not line.startswith("DAGGER-CONTRACT-LOAD"):
            continue
        d = {"source": source}
        for kv in line.split()[1:]:
            k, v = kv.split("=", 1)
            d[k] = v
        for k in ("volatile", "offknown", "off", "bytes", "class",
                  "inloop", "accessible", "alias_precede", "dom_prod",
                  "same_region_prod", "cross_region_prod", "cover_prod",
                  "loop_carried", "join_prod", "gap_call",
                  "gap_template", "gap_unknown_count"):
            d[k] = int(d[k])
        loads.append(d)
    return loads


def cause(d):
    if d["mode"] != "unknown":
        return None
    if d["volatile"]:
        return "volatile"
    if d["gap_call"] and d["accessible"]:
        return "post-call"
    if d["base"] == "unknown":
        return "unknown-pointer-loop" if d["inloop"] else "unknown-pointer"
    if d["loop_carried"] and not d["dom_prod"]:
        return "loop-carried"
    if d["join_prod"] and not d["dom_prod"]:
        return "join-phi"
    if d["cross_region_prod"] and not d["same_region_prod"]:
        return "cross-region"
    if d["gap_template"] and d["accessible"]:
        return "template-gap"
    if d["alias_precede"]:
        return "alias-granularity"
    return "other"


def report(loads, title):
    print(f"== {title}: {len(loads)} user loads ==")
    for label, subset in (("all", loads),
                          ("non-volatile",
                           [d for d in loads if not d["volatile"]])):
        modes = Counter(d["mode"] for d in subset)
        n = max(len(subset), 1)
        print(f"  {label}: " + " ".join(
            f"{m}={modes.get(m, 0)} ({100*modes.get(m,0)/n:.1f}%)"
            for m in ("none", "unknown", "guaranteed", "chained"))
            + f" of {len(subset)}")
    causes = Counter(cause(d) for d in loads if d["mode"] == "unknown")
    print("  unknown causes:")
    for c, n in causes.most_common():
        print(f"    {c}: {n}")
    reasons = Counter(d["reason"] for d in loads
                      if d["mode"] == "unknown")
    print("  allocator downgrade reasons: " + " ".join(
        f"{r}={n}" for r, n in sorted(reasons.items())))
    by_src = {}
    for d in loads:
        by_src.setdefault(d["source"], []).append(d)
    print("  per-source unknown (non-volatile unknown / non-volatile):")
    for src in sorted(by_src):
        sub = by_src[src]
        nv = [d for d in sub if not d["volatile"]]
        unk = sum(1 for d in nv if d["mode"] == "unknown")
        print(f"    {src}: {unk}/{len(nv)}"
              f" (all {sum(1 for d in sub if d['mode']=='unknown')}"
              f"/{len(sub)})")
    return causes


def main():
    extra = sys.argv[1:]
    loads = []
    with tempfile.TemporaryDirectory() as tmp:
        for name in IR_CORPUS:
            p = run(f"{BIN}/llc -mtriple={TRIPLE} -dagger-alloc-dump-contract"
                    f" -filetype=obj llvm/tests/{name}.ll"
                    f" -o {tmp}/{name}.o")
            loads += parse(p.stderr, f"{name}.ll")
        for name in C_CORPUS:
            p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib"
                    f" -Illvm/runtime -O2 -fno-builtin"
                    f" -mllvm -dagger-alloc-dump-contract"
                    f" -c llvm/tests/{name}.c -o {tmp}/{name}.o")
            loads += parse(p.stderr, f"{name}.c")
        for src in RUNTIME_C:
            name = os.path.basename(src)
            p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib"
                    f" -Illvm/runtime -O2 -fno-builtin"
                    f" -mllvm -dagger-alloc-dump-contract"
                    f" -c {src} -o {tmp}/{name}.o")
            loads += parse(p.stderr, name)
        report(loads, "alloc_metrics corpus")
        if extra:
            eloads = []
            for src in extra:
                name = os.path.basename(src)
                if src.endswith(".ll"):
                    p = run(f"{BIN}/llc -mtriple={TRIPLE}"
                            f" -dagger-alloc-dump-contract -filetype=obj"
                            f" {src} -o {tmp}/x.o")
                else:
                    p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding"
                            f" -nostdlib -Illvm/runtime -O2 -fno-builtin"
                            f" -mllvm -dagger-alloc-dump-contract"
                            f" -c {src} -o {tmp}/x.o")
                eloads += parse(p.stderr, name)
            report(eloads, "extended corpus")
            report(loads + eloads, "combined")


if __name__ == "__main__":
    main()
