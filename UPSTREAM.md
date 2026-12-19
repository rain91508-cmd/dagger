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
| LLVM (STRAIGHT backend) | https://github.com/straight-dev/llvm | `llvm/` | `e82883b36f6fc6a9d437da74a18b4e2b8079df51` (2022-02-24) | cloned + **configure-probed OK**; full build not started |
| Toolchain (asm/linker/tests) | https://github.com/straight-dev/toolchain | `toolchain/` | `90fc8fc77e48c517a421850893aa2f7a59ff6725` (2022-02-24) | cloned; tests blocked on llc (below) |
| musl (STRAIGHT port) | https://github.com/straight-dev/musl | `musl/` | `9ae76e8781f0bd34777f436ba4cbffc29bafae14` (2021-08-01) | cloned; built only as part of the toolchain flow |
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
- `go test`: TestFromStringToInstTypeMAC and
  TestFromStringToInstTypeNoReg PASS;
  TestFromStringToInstTypeOneReg and TestFromStringToInstTypeSB
  FAIL at HEAD (pre-existing in the dormant upstream; not
  investigated).

### LLVM (`straight-dev/llvm`) — the known long step, not started
- Per `straight-dev/env`'s Dockerfile, the intended flow is:
  base `ubuntu:focal` + a prebuilt clang+llvm 12.0.1 tarball for
  the front end, then build only `llc` from this fork
  (`-march=straight`), build onikiri2, and run
  `toolchain/Test/{dhrystone,coremark,hello_musl}` via `make test`.
- Configure probe on whss5 (host toolchain, no Docker):
  `cmake -G Ninja -DCMAKE_CXX_STANDARD=17 ../llvm` in
  `llvm-build/` → exit 0, build files generated.
- The full build was NOT started (LLVM-scale). Exact command that
  would start it, from the Dockerfile, run in
  `/Local/chenpeng/dagger-upstream/llvm-build/`:
  `ninja llc`
- Toolchain end-to-end tests (compile C → llc -march=straight →
  sasm2 → STRAIGHT onikiri2 → diff vs reference stdout) are
  blocked on that `llc` build. They also need the prebuilt
  clang 12.0.1 binaries (`clang12`/`llvm-link12`/`opt12` in
  `toolchain/Test/stuff/make.inc`), which the Dockerfile downloads
  from the LLVM 12.0.1 release page; not yet fetched.

### env / Docker
- `env` is a meta-repo: its submodules are exactly the five
  straight-dev repos above, and its Dockerfile (ubuntu:focal;
  apt: cmake, g++, golang-go, make, ninja-build, perl, python3,
  wget, xz-utils) is the reference build recipe.
- Docker is installed on whss5 but `docker info` fails (no usable
  daemon), so the Docker path was not run; all bring-up above was
  done natively on the host instead.

### musl / toolchain
- No standalone build attempted: both are exercised only through
  the toolchain test flow, which is blocked on `llc` (above).
