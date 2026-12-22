#!/usr/bin/env python3
"""DAGGER stage 4d cut-vs-k measurement (design section 6.1, D8 amended).

Compiles the alloc_metrics corpus with -dagger-alloc-dump-dag and
partitions each segment's chains (the allocator placement unit)
with greedy assignment + FM refinement under the objective
formulation recorded in phase4-allocation.md section 6.1:
mixed hypergraph cut (export 1.0 once per value, per consuming
lane min(1.0, 0.5*consumers), rematerialisation cap), slack-
weighted balance, J = activity*(cut + lambda*imbalance).
Reports DAG width distribution, activity-weighted cut for
k=2/4, imbalance, and best-of-8-restart improvement (the
pre-registered multilevel criterion). Run on whss5 from the
dagger repo root. Sail is functional: no cycle claim.
"""
import os
import random
import subprocess
import sys
import tempfile
from collections import defaultdict

BIN = os.environ.get(
    "LLVM_BUILD", "/Local/chenpeng/dagger-upstream/llvm-build-dagger") + "/bin"
TRIPLE = "dagger64-unknown-elf"
IR_CORPUS = ["arith", "fib", "args", "varargs", "mem", "indirect",
             "libcalls", "libc"]
C_CORPUS = ["hello", "fib", "mem", "fp", "abi"]
RUNTIME_C = ["llvm/runtime/string.c", "llvm/runtime/divti3.c"]
# VOpKind (DAGGERAlloc.h)
VK_LOAD, VK_STORE, VK_CAPTURE, VK_PUBLISH = 11, 12, 13, 14
VK_CAPTURE_STACK, VK_PUBLISH_STACK, VK_BRCOND, VK_BRIND = 15, 16, 17, 18


def run(cmd):
    p = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if p.returncode != 0:
        sys.stderr.write(p.stdout + p.stderr)
        raise SystemExit(f"command failed: {cmd}")
    return p


def dump_corpus(tmp):
    """Yield (corpus_name, stderr) per corpus file."""
    for name in IR_CORPUS:
        p = run(f"{BIN}/llc -mtriple={TRIPLE} -dagger-alloc-dump-dag "
                f"-filetype=obj llvm/tests/{name}.ll -o {tmp}/m.o")
        yield name + ".ll", p.stderr
    for name in C_CORPUS:
        for opt in ("O2",):
            p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib -Illvm/runtime -{opt} -fno-builtin "
                    f"-mllvm -dagger-alloc-dump-dag -c llvm/tests/{name}.c "
                    f"-o {tmp}/m.o")
            yield name + ".c", p.stderr
    for path in RUNTIME_C:
        p = run(f"{BIN}/clang -target {TRIPLE} -ffreestanding -nostdlib -Illvm/runtime -O2 -fno-builtin "
                f"-mllvm -dagger-alloc-dump-dag -c {path} -o {tmp}/m.o")
        yield os.path.basename(path), p.stderr


def parse(stderr):
    segs = {}
    cur = None
    for line in stderr.splitlines():
        parts = line.split()
        if not parts:
            continue
        kv = {}
        for t in parts[1:]:
            if "=" in t:
                k, v = t.split("=", 1)
                kv[k] = v
        if parts[0] == "DAGGER-DAG":
            cur = {"fn": kv["fn"], "seg": int(kv["seg"]),
                   "depth": int(kv["depth"]), "nodes": {}, "values": []}
            segs[(kv["fn"], int(kv["seg"]))] = cur
        elif parts[0] == "DAGGER-NODE" and cur is not None:
            cur["nodes"][int(kv["idx"])] = {
                "kind": int(kv["kind"]), "chain": int(kv["chain"]),
                "level": int(kv["level"]), "height": int(kv["height"]),
                "lat": int(kv["lat"]), "dropped": int(kv["dropped"])}
        elif parts[0] == "DAGGER-VALUE" and cur is not None:
            cons = [int(x) for x in kv["consumers"].split(",") if x != ""]
            cur["values"].append({
                "producer": int(kv["producer"]), "consumers": cons,
                "liveout": int(kv["liveout"]), "cross": int(kv["cross"]),
                "remat": int(kv["remat"])})
    return list(segs.values())


def segment_model(seg):
    """Chains, weights, pinned lane-0 load, value hyperedges."""
    nodes = {i: n for i, n in seg["nodes"].items() if not n["dropped"]}
    if not nodes:
        return None
    cp = max(n["level"] + n["height"] for n in nodes.values())
    def weight(n):
        slack = cp - (n["level"] + n["height"])
        return n["lat"] * (2.0 - slack / (slack + 4.0))
    chains = sorted({n["chain"] for n in nodes.values() if n["chain"] >= 0})
    chain_w = {c: 0.0 for c in chains}
    pinned0 = 0.0
    for n in nodes.values():
        if n["chain"] >= 0:
            chain_w[n["chain"]] += weight(n)
        elif n["kind"] in (VK_LOAD, VK_STORE):
            pass  # phase follows source; descriptor fiber-less
        else:
            pinned0 += weight(n)
    # Value hyperedges: (producer_unit, {consumer_unit: count}, remat)
    # unit = chain id, or -1 for lane-0 pinned; window values free.
    edges = []
    for v in seg["values"]:
        p = v["producer"]
        if p >= 0 and p in nodes and nodes[p]["kind"] in (
                VK_LOAD, VK_CAPTURE_STACK):
            continue  # load-result window: global, any lane reads free
        if p >= 0 and p in nodes and nodes[p]["chain"] >= 0:
            prod = nodes[p]["chain"]
        else:
            prod = -1  # entry / capture / chainless: lane 0 source
        cons = defaultdict(int)
        for c in v["consumers"]:
            if c not in nodes:
                continue
            cn = nodes[c]
            if cn["kind"] in (VK_LOAD, VK_STORE):
                continue  # phase placement follows the source lane
            if cn["chain"] >= 0:
                cons[cn["chain"]] += 1
            else:
                cons[-1] += 1  # branch/publish: lane 0
        if v["liveout"] or v["cross"] >= 0:
            cons[-1] += 1  # join back to agreed lane-0 residence
        if cons:
            edges.append((prod, dict(cons), v["remat"]))
    width_by_level = defaultdict(int)
    for n in nodes.values():
        width_by_level[n["level"]] += 1
    return {"chains": chains, "chain_w": chain_w, "pinned0": pinned0,
            "edges": edges, "nnodes": len(nodes),
            "maxwidth": max(width_by_level.values()),
            "activity": 10 ** min(seg["depth"], 3), "depth": seg["depth"]}


def cut_cost(model, assign):
    """assign: chain -> lane. Pinned unit -1 is lane 0."""
    total = 0.0
    remote_reads = 0
    for prod, cons, remat in model["edges"]:
        prod_lane = 0 if prod < 0 else assign[prod]
        per_lane = defaultdict(int)
        for unit, cnt in cons.items():
            lane = 0 if unit < 0 else assign[unit]
            if lane != prod_lane:
                per_lane[lane] += cnt
        if not per_lane:
            continue
        cost = 1.0 + sum(min(1.0, 0.5 * c) for c in per_lane.values())
        if remat:
            cost = min(cost, 1.0)
        total += cost
        remote_reads += sum(min(c, 2) for c in per_lane.values())
    return total, remote_reads


def objective(model, assign, k, lam=0.5):
    loads = [0.0] * k
    loads[0] += model["pinned0"]
    for c, lane in assign.items():
        loads[lane] += model["chain_w"][c]
    cut, _ = cut_cost(model, assign)
    mean = sum(loads) / k
    imbalance = max(loads) - mean
    return cut + lam * imbalance, cut, loads


def partition(model, k, lam=0.5, rng=None):
    chains = list(model["chains"])
    if rng:
        rng.shuffle(chains)
    else:
        chains.sort(key=lambda c: -model["chain_w"][c])
    assign = {}
    for c in chains:
        best_lane, best_j = 0, None
        for lane in range(k):
            assign[c] = lane
            # Unassigned chains tentatively on lane 0 for evaluation.
            trial = {x: assign.get(x, 0) for x in model["chains"]}
            j, _, _ = objective(model, trial, k, lam)
            if best_j is None or j < best_j:
                best_j, best_lane = j, lane
        assign[c] = best_lane
    # FM refinement: best single-chain move until no improvement.
    cur_j, _, _ = objective(model, assign, k, lam)
    improved = True
    while improved:
        improved = False
        best = (cur_j, None, None)
        for c in model["chains"]:
            orig = assign[c]
            for lane in range(k):
                if lane == orig:
                    continue
                assign[c] = lane
                j, _, _ = objective(model, assign, k, lam)
                if j < best[0] - 1e-9:
                    best = (j, c, lane)
            assign[c] = orig
        if best[1] is not None:
            assign[best[1]] = best[2]
            cur_j = best[0]
            improved = True
    return assign


def main():
    with tempfile.TemporaryDirectory() as tmp:
        all_segs = []
        for name, stderr in dump_corpus(tmp):
            for seg in parse(stderr):
                seg["corpus"] = name
                all_segs.append(seg)
    models = []
    for seg in all_segs:
        m = segment_model(seg)
        if m:
            m["corpus"] = seg["corpus"]
            m["fn"] = seg["fn"]
            models.append(m)
    eligible = [m for m in models if len(m["chains"]) >= 2 and m["nnodes"] >= 8]
    print(f"segments={len(models)} eligible(chains>=2,nodes>=8)={len(eligible)}")
    widths = sorted(m["maxwidth"] for m in models)
    chain_counts = sorted(len(m["chains"]) for m in models)
    def pct(a, q):
        return a[min(len(a) - 1, int(q * len(a)))] if a else 0
    print(f"DAG max level width: median={pct(widths,0.5)} "
          f"p90={pct(widths,0.9)} max={widths[-1] if widths else 0}")
    print(f"chains/segment: median={pct(chain_counts,0.5)} "
          f"p90={pct(chain_counts,0.9)} max={chain_counts[-1] if chain_counts else 0}")
    act_nodes = sum(m["activity"] * m["nnodes"] for m in models)
    act_nodes_e = sum(m["activity"] * m["nnodes"] for m in eligible)
    print(f"activity-weighted nodes={act_nodes} eligible={act_nodes_e} "
          f"({act_nodes_e/max(act_nodes,1):.1%})")
    for k in (2, 4):
        for lam in (0.25, 0.5, 1.0):
            wcut = wcut_e = 0.0
            imb_num = imb_den = 0.0
            remote = 0.0
            for m in models:
                if len(m["chains"]) < 2:
                    continue
                assign = partition(m, k, lam)
                _, cut, loads = objective(m, assign, k, lam)
                _, rr = cut_cost(m, assign)
                wcut += m["activity"] * cut
                remote += m["activity"] * rr
                if m in eligible:
                    wcut_e += m["activity"] * cut
                    mean = sum(loads) / k
                    if mean > 0:
                        imb_num += m["activity"] * (max(loads) / mean)
                        imb_den += m["activity"]
            print(f"k={k} lambda={lam}: activity-weighted cut/node="
                  f"{wcut/max(act_nodes,1):.4f} eligible-only="
                  f"{wcut_e/max(act_nodes_e,1):.4f} "
                  f"imbalance(max/mean, eligible)="
                  f"{imb_num/max(imb_den,1):.3f} "
                  f"remote-reads/node={remote/max(act_nodes,1):.4f}")
    # Best-of-8 restarts vs single greedy+FM (multilevel criterion).
    for k in (2, 4):
        single = multi = 0.0
        for m in models:
            if len(m["chains"]) < 2:
                continue
            a = partition(m, k, 0.5)
            single += m["activity"] * objective(m, a, k, 0.5)[1]
            best = objective(m, a, k, 0.5)[1]
            for seed in range(8):
                a2 = partition(m, k, 0.5, rng=random.Random(seed))
                best = min(best, objective(m, a2, k, 0.5)[1])
            multi += m["activity"] * best
        print(f"k={k} restart improvement: single cut={single:.1f} "
              f"best-of-8={multi:.1f} "
              f"({(single-multi)/max(single,1):.1%} better)")
    acceptance_report(models, act_nodes)



def acceptance_report(models, act_nodes):
    """Per-segment acceptance: split only where predicted makespan
    proxy (max slack load + cut) beats single-lane total load by
    >=15% and imbalance <= 1.4. Declined segments stay single-lane
    and contribute no cut."""
    for k in (2, 4):
        acc_nodes = 0.0
        wcut = remote = imb_num = imb_den = 0.0
        n_acc = 0
        for m in models:
            if len(m["chains"]) < 2 or m["nnodes"] < 8:
                continue
            assign = partition(m, k, 0.5)
            _, cut, loads = objective(m, assign, k, 0.5)
            _, rr = cut_cost(m, assign)
            total = sum(loads)
            mean = total / k
            if max(loads) + cut <= 0.85 * total and max(loads) / mean <= 1.4:
                n_acc += 1
                acc_nodes += m["activity"] * m["nnodes"]
                wcut += m["activity"] * cut
                remote += m["activity"] * rr
                imb_num += m["activity"] * (max(loads) / mean)
                imb_den += m["activity"]
        print(f"acceptance k={k}: segments={n_acc} "
              f"activity-weighted node share={acc_nodes/max(act_nodes,1):.1%} "
              f"cut/node(corpus)={wcut/max(act_nodes,1):.4f} "
              f"remote/node(corpus)={remote/max(act_nodes,1):.4f} "
              f"imbalance(accepted)={imb_num/max(imb_den,1):.3f}")

if __name__ == "__main__":
    main()
