# DAGGER timing model (stage 2)

Cycle-approximate RIO earliest-issue replay over Sail binary traces
(format v1, `sail/trace.h`). Design and rulings:
`docs/design/timing-model.md`.

## Build / test

```sh
cd timing
cargo build --release
cargo test --release    # analytic microbenchmark gates + unit tests
```

Toolchain pinned in `rust-toolchain.toml` (1.100.1). No external
crates: builds offline.

## Run

```sh
# trace from Sail (file or pipe, identical bytes)
DAGGER_TRACE_FILE=out.dgtr DAGGER_TRACE_META="variant" \
  ../sail/dagger-sim -e prog.elf
./target/release/dagger-timing --profile profiles/dagger-base-v1.toml out.dgtr

# integrated streaming: Sail feeds the timing model through a pipe
# (DAGGER_TRACE_FD=n on the Sail side; "-" reads stdin here)
cat out.dgtr | ./target/release/dagger-timing \
  --profile profiles/dagger-base-v1.toml -

# sweep = profile delta merged over the base profile
./target/release/dagger-timing --profile profiles/dagger-base-v1.toml \
  --delta ideal-predictor.toml --json out.dgtr
```

Every report cites profile + trace meta/elf (compiler variant):
no unprofiled numbers (ruling 7).

## Extensible component framework

Each major structure is a component behind a Rust trait in
`src/components.rs`; the RIO core (`src/core.rs`) talks only to
traits (occupancy, ready-time contribution, latency, event hooks).
A profile selects an implementation by name plus parameters per
component; an omitted component takes the shipped default. The
interface is timing-only (records/times in, ready-times/occupancy
out), so a plugin cannot alter functional semantics.

Registered implementations:

| component | default | alternates |
|---|---|---|
| fetch | `width` | `ideal`, `packet`, `layout`, `trace-chunk` |
| predictor | `gshare` | `ideal`, `static-not-taken` |
| cache | `exact-tags` | `fixed-latency` |
| prefetcher | `streams` | `off` |
| lsq | `contract` | `ideal` |
| issue | `fiber-heads` | `unbounded` |
| interlane | `latency-ports` | `ideal` |
| rob | `window` | `unbounded` |

Adding an implementation: implement the trait, register the name in
`components::build`, add its parameter keys to `KNOWN_KEYS`. Unknown
impl names and unknown profile keys are errors, never silent
defaults. Later Ratchet detailed blocks swap in behind the same
traits (oracle hookup, timing-model.md §5).

Profiles are a TOML subset (`[component]`, `key = int|bool|"str"`,
`#` comments) parsed in `src/profile.rs`. Shipped profile:
`profiles/dagger-base-v1.toml`, parameters documented inline.
Parameters are assumed microarchitecture, not ISA facts; there is
no calibration oracle yet, so rankings need sensitivity ranges.

## Output

Total cycles, CPI/IPC, CPI stack (base / branch / l1 / l2 / dram /
contract / structural / replay; sums to total cycles), per-component
stats, replay MIPS. `--json` for sweep tooling.

## Stall counters vs ideal machine

```sh
./target/release/dagger-timing --profile profiles/dagger-base-v1.toml \
  --stall-counters [--json] trace.dgtr
```

Ideal machine (user rulings 2026-12-22): pure dataflow issue
(operands ready => issue, no fiber-order constraint), unlimited
fetch/dispatch/issue/ROB/commit, L1 always hit, MSHR/LSQ
capacity and contract gates removed, perfect prediction, remote
reads zero-latency; L1 and arithmetic latencies identical to the
performance profile. Its cycle count is the true-dependency
critical path — the ISA / fixed-latency upper boundary — broken
down by producer class (int/fp/load-L1/forward/descriptor-phase/
branch/call-return/sys/li/chain-cadence/trap chains) to guide ISA
improvement. `profiles/dagger-ideal-v1.toml` is the same machine
as a versioned delta over base, runnable standalone (the
`--stall-counters` dataflow bound is authoritative; standalone
replay retains chain cadence).

Real stalls: per-instruction binding-constraint attribution of
net drain. In commit order, each instruction's real commit
advance is compared with the ideal schedule's advance at the
same commit point; the excess is charged to the constraint that
bound that instruction (each component names its stall category;
queueing waits root-cause to the blocking predecessor's
category). Overlap nets out by construction, so categories sum
exactly to total - ideal. Negative category values are possible
where a mechanism beats the ideal bound (guaranteed forwarding
vs L1 latency). Categories are where drain manifests under the
binding constraint, not relaxation value: price a structure by
profile-delta sensitivity, not by its stall share alone.

Promote latency is a pipeline stage, not a steady-state stall:
steady-state dispatch+promote binding inherits the dispatch
root cause (fetch/dispatch width or occupancy); `promote_latency`
is charged only on refill episodes (first non-descriptor
dispatch after mispredict redirect or trap/serialization, or
into an empty window), as a reserved split of that
instruction's excess. See timing-model.md stall-counter section
for the precise episode definition.
