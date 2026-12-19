# Upstream code — clones and bring-up status

Upstream open-source code for the distance-based lineage is cloned
separately (NOT vendored into this repo) on whss5 under
`/Local/chenpeng/dagger-upstream/`. Status verified 2026-12-19 on
whss5 (Ubuntu, g++ 13.3.0, cmake 3.28.3, ninja 1.11.1).
Verdict levels: cloned / configured / built / sample-run-passed.

| Component | Repo | Local path | HEAD | Status |
|---|---|---|---|---|
| Onikiri2 (upstream) | https://github.com/onikiri/onikiri2 | `onikiri2-upstream/` | `83eb8ddb4f9eaec1fdabce7a2d1b687995cc8f01` (2024-09-01) | **built + sample-run-passed** |
| Onikiri2 (STRAIGHT fork) | https://github.com/straight-dev/onikiri2 | `onikiri2-straight-dev/` | `85ababb752d868e9197dd145a672c2128bdbe393` (2022-02-21) | **built + sample-run-passed** (see note) |
| LLVM (STRAIGHT backend) | https://github.com/straight-dev/llvm | `llvm/` | `e82883b36f6fc6a9d437da74a18b4e2b8079df51` (2022-02-24) | **built** — `llc` 12.0.0 with the `straight` target (see below) |
| Toolchain (asm/linker/tests) | https://github.com/straight-dev/toolchain | `toolchain/` | `90fc8fc77e48c517a421850893aa2f7a59ff6725` (2022-02-24) | **end-to-end tests pass**: dhrystone, coremark, hello_musl (see below) |
| musl (STRAIGHT port) | https://github.com/straight-dev/musl | `musl/` | `9ae76e8781f0bd34777f436ba4cbffc29bafae14` (2021-08-01) | **built** as part of the toolchain flow (`build-musl/linked_musl.ll`); hello_musl runs against it |
| sasm2 (STRAIGHT assembler) | https://github.com/straight-dev/sasm2 | `sasm2/` | `cf0f94e3a02cda0c8f9d73b71f0270147e5e9297` (2020-07-22) | **built**; unit tests 2 pass / 2 fail at HEAD |
| env (meta-repo + Dockerfile) | https://github.com/straight-dev/env | `env/` | `805b29594b645ddc1c4889463cf2c39eebb3ba60` (2022-02-24) | cloned; Docker path blocked (no usable Docker daemon on whss5) |

## Details

### Onikiri2, upstream (`onikiri/onikiri2`)
- Recursive clone (lib submodule incl. zlib `abf180a0`).
- Build: `cd project/gcc && make` → exit 0.
  Binary: `onikiri2-upstream/project/gcc/onikiri2/a.out` (68,756,400 B, static).
- Sample: `cd benchmark/HelloWorld && ../../project/gcc/onikiri2/a.out param.xml`
  → exit 0, produced `result.xml` (57,755 B) and `vis.c0.txt.gz`
  (971,369 B); log shows `hello, world`. Build log:
  `onikiri2-build.log` in the upstream directory.

### Onikiri2, STRAIGHT fork (`straight-dev/onikiri2`)
- Needs `git submodule update --init --recursive` first (nested
  `lib/zlib` submodule); without it, make fails with
  `No rule to make target '../../lib/zlib/zlib.h'`.
- Build: `cd project/gcc && make` → exit 0.
  Binary: `onikiri2-straight-dev/project/gcc/onikiri2/a.out`
  (71,903,024 B); the build includes the STRAIGHT64 sources
  (STRAIGHT64Decoder, STRAIGHTSystem, STRAIGHT64LinuxLoader, …).
- Sample HelloWorld run → exit 0, `result.xml` + `vis.c0.txt.gz`
  produced. Note: that sample is the stock (Alpha) HelloWorld
  binary; an end-to-end STRAIGHT-binary run still needs the
  llc + sasm2 chain below. Build log: `onikiri2-sd-build.log`.

### sasm2
- GOPATH-era Go (no go.mod). whss5 has no system Go; a user-local
  Go 1.21.13 was installed at `/Local/chenpeng/tools/go`.
- Build: `GO111MODULE=off go build` → binary
  `/Local/chenpeng/tools/sasm2bin` (2,105,152 B); running it with
  no args reports the expected missing `-file` input.
  For the toolchain tests it was also built in place, producing
  `sasm2/sasm2` where `make.inc` expects it.
- `go test`: TestFromStringToInstTypeMAC and
  TestFromStringToInstTypeNoReg PASS;
  TestFromStringToInstTypeOneReg and TestFromStringToInstTypeSB
  FAIL at HEAD (pre-existing in the dormant upstream; not
  investigated).

### LLVM (`straight-dev/llvm`) — llc built 2026-12-19
- Build: `ninja -j12 llc` in `llvm-build/` (16 cores / 62 GB on
  whss5; the configured build is a Debug build, all targets).
  First attempt failed in `lib/Support/Signals.cpp`:
  `uintptr_t was not declared in this scope` — LLVM-12-era headers
  vs GCC 13 libstdc++, which no longer transitively includes
  `<cstdint>`. Fixed without touching upstream sources by
  reconfiguring with `-DCMAKE_CXX_FLAGS="-include cstdint"`.
  The rerun completed 1130/1130 targets with no further errors
  (~12 min for the rerun; ~14 min wall including the failed attempt).
- Binary: `llvm-build/bin/llc` (724,780,704 B, Debug + assertions).
  `./bin/llc --version` reports LLVM 12.0.0 and lists the
  registered target `straight - Straight (host endian)`
  (the build also produced `libLLVMStraightCodeGen.a`).
  Build log: `llvm-build.log` in the upstream directory.

### Toolchain end-to-end tests — all three pass 2026-12-19
Layout arranged to match `toolchain/Test/stuff/make.inc`'s
relative paths, all under `/Local/chenpeng/dagger-upstream/`:
`ninja` -> symlink to `llvm-build/` (provides `ninja/bin/llc`),
`onikiri2` -> symlink to `onikiri2-straight-dev/`, `sasm2/sasm2`
built in place with the user-local Go, `toolchain/linker/linker`
built with `make` (g++), and the prebuilt front end below.
- Prebuilt clang+llvm 12.0.1: fetched from the exact URL in
  `env`'s Dockerfile
  (github.com/llvm/llvm-project release `llvmorg-12.0.1`,
  ubuntu-16.04 tarball, 452,975,464 B). Note: the tarball extracts
  to a truncated directory name
  `clang+llvm-12.0.1-x86_64-linux-gnu-ubuntu-`, which the
  Dockerfile renames to `...-ubuntu-16.04`; the same rename was
  done here. `clang`/`opt`/`llvm-link` 12.0.1 all run on whss5.
  (Download note: GitHub CDN throttled long transfers to this
  host; a resume-loop with `curl -C -` and a speed floor
  completed it.)
- `Test/hello_musl`: `make test` -> SUCCESS banner. Chain:
  clang12 (riscv64 IR) + musl (`build-musl/linked_musl.ll`) ->
  llvm-link/opt -> `llc -march=straight` -> asm + linker ->
  sasm2 -> `hello_musl.stbin` -> STRAIGHT onikiri2. Simulator
  stdout is `Hello, musl STRAIGHT!`, matching
  `stuff/ref.stdout` exactly. First attempt failed only because
  `toolchain/linker/linker` had not been built (the test
  Makefile does not declare it as a prerequisite); after building
  it and `make clean`, the rerun passed.
- `Test/dhrystone`: `make test` -> SUCCESS banner; simulator
  result file diffs clean against `stuff/ref.stbin.result`.
- `Test/coremark`: `make test` -> SUCCESS banner; simulator
  result file diffs clean against `stuff/ref.stbin.result`.
- Test logs: `hello-musl-test2.log`, `dhrystone-test.log`,
  `coremark-test.log` in the upstream directory.

### env / Docker
- `env` is a meta-repo: its submodules are exactly the five
  straight-dev repos above, and its Dockerfile (ubuntu:focal;
  apt: cmake, g++, golang-go, make, ninja-build, perl, python3,
  wget, xz-utils) is the reference build recipe.
- Docker is installed on whss5 but `docker info` fails (no usable
  daemon), so the Docker path was not run; all bring-up above was
  done natively on the host instead.

### musl / toolchain
- No standalone build: both are exercised through the toolchain
  test flow above, which now passes end to end.
