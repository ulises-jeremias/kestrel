<div align="center">
  <img src="assets/kestrel-logo.svg" alt="Kestrel logo" width="180" />
  <h1>Kestrel</h1>
  <p>Native TypeScript 7.x compiler, type checker, and language server written in pure V.</p>
  <p>
    <a href="https://github.com/ulises-jeremias/kestrel/actions/workflows/ci.yml"><img src="https://github.com/ulises-jeremias/kestrel/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
    <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue.svg" alt="License: MIT" /></a>
    <a href="https://vlang.io"><img src="https://img.shields.io/badge/V-0.5.3%20f6e6698+-5d87bf.svg" alt="V 0.5.3 f6e6698+" /></a>
    <a href="NOTICE.md"><img src="https://img.shields.io/badge/TypeScript-7.x%20compat-3178c6.svg" alt="TypeScript 7.x compatibility target" /></a>
  </p>
</div>

Kestrel compiles to a single native binary in V (`V 0.5.3 f6e6698+`) with no Node.js runtime, no Go runtime, and no delegation to `tsc` or external compiler cores.

See [ARCHITECTURE.md](ARCHITECTURE.md) for internal design and module invariants, [PERFORMANCE.md](PERFORMANCE.md) for 11-project benchmark and profiling telemetry, and [COMPATIBILITY.md](COMPATIBILITY.md) for TypeScript 7.x feature coverage and differential verification status.

## Architecture and pipeline

Kestrel implements the full compilation pipeline inside `src/` using 32-bit handle indexing, unmanaged C-heap slab and bump allocators (`NodeSlabPool`, `BumpArena`), open-addressed flat maps (`FlatMapU32`, `UnmanagedMapU32`), sharded atomic tables (`SharedMap64`), and 64-bit SWAR scanning for whitespace, strings, and line maps.

```mermaid
flowchart TB
    CLI["CLI & Program\nsrc/cli, src/program\n--noEmit, --build, --watch"]

    subgraph Front["Syntax & Resolution"]
        direction LR
        SCAN["Scanner\nsrc/scanner"] --> PARSE["Parser & AST\nsrc/parser, src/ast"] --> BIND["Binder\nsrc/binder"]
        MOD["Module Resolver\nsrc/module (JSONC, tsconfig, package.json)"]
    end

    subgraph Back["Checking, Emit & Tooling"]
        direction LR
        CHECK["Type Checker\nsrc/checker\nRelater, CFA, --fast"] --> EMIT["Emit & Incremental\nsrc/emit\n.js, .d.ts, .map, .tsbuildinfo"]
        CHECK --> LSP["LSP & Compiler API\nsrc/lsp\n--lsp --stdio, --api"]
    end

    subgraph Base["Shared Foundation"]
        direction LR
        MEM["src/mem\nBumpArena, NodeSlabPool, FlatMapU32, SharedMap64, SWAR"]
        DIAG["src/diag\nLineMap, Diagnostics, Locales"]
        FS["src/fs\nOsFS, OverlayFS, DirCache, Watcher"]
    end

    CLI --> SCAN
    CLI --> MOD
    BIND --> CHECK
    MOD --> CHECK
    SCAN -.-> MEM
    MOD -.-> FS
    CHECK -.-> DIAG
```

| Package | Role |
|---|---|
| `src/mem` | `BumpArena`, `NodeSlabPool`, `FlatMapU32`, `UnmanagedMapU32`, `SharedMap64`, SWAR helpers |
| `src/diag` | `LineMap`, diagnostic catalog, localization loading (`lib/loc/*.json.gz`), text formatting |
| `src/fs` | `FS` interface, `OsFS`, `OverlayFS`, TypeScript path rules, `DirCache`, `FileWatcher` |
| `src/ast` | Compact 32-bit handle AST definitions and generated node layouts |
| `src/scanner` | Lexical scanner with byte dispatch and SWAR token/comment/line scanning |
| `src/parser` | Recursive-descent TypeScript, JSX, JSDoc, and JSON parser |
| `src/binder` | Scope and symbol binding, control-flow graph construction |
| `src/module` | Pure-V JSONC parser, `tsconfig.json` loader, `package.json` cache, module resolver, specifiers |
| `src/checker` | Type instantiation, structural subtype checking, parallel checker workers, `--fast` shared store |
| `src/emit` | JavaScript, `.d.ts` declaration, source map, and `.tsbuildinfo` incremental emit |
| `src/program` | Program orchestration, bundled `lib/` snapshot, `--build` project DAG, watch mode |
| `src/cli` | `tsc`-compatible CLI option parser, response files, `--help`, `--version` |
| `src/lsp` | Language Server Protocol (`--lsp --stdio` / `--pipe`) and programmatic MessagePack/JSON-RPC API (`--api`) |

## Quickstart

### Prerequisites

- [V `0.5.3` (`f6e6698`+)](https://vlang.io)
- A C compiler (`clang` or `gcc`) and `jemalloc` for native release builds
- Linux `x86_64` (current CI target in `.github/workflows/ci.yml`)

### Build from source

```bash
git clone https://github.com/ulises-jeremias/kestrel.git
cd kestrel
mkdir -p build

# Development build (matches CI)
v build -d gc_parallel_mark -o build/kestrel src/

# Production build (Clang ThinLTO + jemalloc)
v -prod -cc clang -no-prod-options -no-bounds-checking -gc none \
  -d use_jemalloc -cflags "-O3 -flto=thin" -ldflags "-Wl,-plugin-opt,jobs=2 -ljemalloc" \
  -o build/kestrel src/
```

### CLI usage

Kestrel mirrors `tsc` flags and adds concurrency and tooling modes:

```bash
# Type-check the tsconfig.json in the current directory without emitting
./build/kestrel --noEmit

# Type-check a specific project with timing/count diagnostics
./build/kestrel -p path/to/tsconfig.json --noEmit --extendedDiagnostics

# Build composite project references
./build/kestrel --build path/to/tsconfig.json

# Watch mode
./build/kestrel -p tsconfig.json --watch --noEmit

# Concurrency modes
./build/kestrel --noEmit --singleThreaded
./build/kestrel --noEmit --checkers 8
./build/kestrel --noEmit --fast

# Language server and programmatic compiler API
./build/kestrel --lsp --stdio
./build/kestrel --api --stdio
./build/kestrel --api --async --stdio
```

Run `./build/kestrel --help --all` for the full option list and `./build/kestrel --version` for the reported compiler version.

## Testing and verification

### V unit, acceptance, and race-detector suites

```bash
v test bench/micro/
v test tests/unit/
v test tests/integration/
v test src/

# Race-detector runs on concurrent subsystems
v -race test bench/micro/
v -race test src/mem
v -race test src/module
v -race test src/checker
v -race test src/program
```

### Rootless differential, LSP, and concurrency harnesses

The `tools/verify/` scripts compare Kestrel behavior directly against reference TypeScript toolchains (`tsc`, `tsgo`, `ts-rust`) in isolated temporary directories:

```bash
# Curated differential edge cases
python3 tools/verify/oracle.py --suite own build/kestrel

# Parallel determinism across --singleThreaded, default, and --fast
python3 tools/verify/stress.py build/kestrel

# LSP (--lsp --stdio) and API (--api) differential and editor-lifetime checks
python3 tools/verify/server.py --lsp build/kestrel
```

## Benchmarks

Benchmark harnesses and statistical rules live under `bench/`:

- `bench/micro/` holds pure-V microbenchmarks (`atomics`, `simd_swar`, `gc_arena`).
- `bench/suite/run.py` runs counterbalanced timed rounds against a baseline with paired ratios and exact sign-test confidence intervals.
- `bench/suite/others.py` compares multiple TypeScript implementations (`tsc 7.1.2`, `bun 1.5.0`, `tsrs 7.1.0`, `ts-rust`, `tsgo`).
- `bench/methodology.md` documents quiet-host rules, diagnostic equivalence checks, and A/A noise calibration (`python3 bench/suite/run.py --aa --runs 12`).
- `bench/scoreboard.md` tracks the 11-project benchmark corpus (`vscode`, `sentry`, `playwright`, `typeorm`, `excalidraw`, `trpc-server`, `t3-server`, `t3-web`, `t3-mobile`, `t3-client-runtime`, `t3-shared`).

See [bench/README.md](bench/README.md) for runner commands.

## Project status

Kestrel is in active development (`v0.7.18-preview.1` · `main @ d7b9c1b` · `2027-01-02`, `V 0.5.3 f6e6698`), targeting full TypeScript 7.x compatibility and native multi-core throughput.

Download the Linux `x86_64` pre-release binary (profile-guided + Clang ThinLTO + `jemalloc` build from `d7b9c1b`, `7,802,688 B` stripped, `sha256: 811523bc2b212c4b7a54aeb28a858f0c7be38ce309b8539c616bb95835f32ad8`): [Kestrel v0.7.18-preview.1](https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.18-preview.1).

Verified snapshot (33-cell matrix on `d7b9c1b`, `7,802,688 B` stripped native `-gc none` + `jemalloc` binary compiled with Clang ThinLTO and profile-guided optimization trained on a disjoint corpus of 7 separate repositories across 14 clean runs; measured with 1 warmup + 3 counterbalanced rounds on Ryzen 9 5900X, shared-host `load1` range `0.80..5.23`, med `2.19`, extra checks `1.87 -> 2.69`, head-to-head `2.69 -> 1.42`):
- **Conformance, correctness & safety:** **`490/500` TypeScript corpus cases (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** match `ts-rust` (TypeScript 7.2-dev) and **`489/500` (`97.8%`, `11` diffs, `+1` fixed: `reactJsxReactResolvedNodeNext.tsx#check`, `0` crashes, `0` timeouts)** match `tsc 7.1.2`. **`sentry` `--singleThreaded` dropped `6,384 -> 6,375` (`-7 TS2345`, `-2 TS2339`, `TS2859=41` parity)** and `excalidraw` ST moved `468 -> 469` (`+1 TS2345`, e.g. `delta.ts:554`). `trpc-server` reports **`0` errors across all 3 modes** (`TS2307=0`). **`t3-web` parallel `TS2859` stays resolved (`0/38` recorded parallel runs**: `0/6` matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.17-preview.1`; `0/48` including `--singleThreaded`). `ASan+UBSan` reports **`0` hits across `12/12` checks on the default `8 MiB` stack** (no `jemalloc`, `detect_leaks=0`), including `vscode --fast`, `sentry --fast`, `t3-server --fast`, `t3-web --fast`, `t3-mobile --fast`, `excalidraw --fast`, `excalidraw --singleThreaded`, and `zod --fast`. CI is green on `d7b9c1b` (`425/425` unit tests, `4/4` integration, `13/13` `src/`, `1/1` microbench, `4/4` `-race` suites).
- **`default` mode (11 repos):** Wins **all `11/11` wall wins** vs `ts-rattle` (`7.2.0-dev.20261208.1`, **`0.833x` geomean**, up from `8/11`, `0.886x`), **`11/11` CPU wins (`0.741x`)**, and **`9/11` Peak RSS wins (`0.795x` geomean)**. Beats **`Bun 1.5.0` on `7/11` wall wins (`0.748x` geomean, up from `6/11`) and `11/11` CPU wins (`0.409x`; `1.243x` RSS)**. Beats **`tsc 7.1.2` on `8/8` smaller repos inside the `2.5 GiB` cap (`0.279x` wall [`3.58x` faster], `0.213x` CPU, `0.480x` RSS)**.
- **`--fast` mode (11 repos):** Cuts geomean wall vs `ts-rattle` from **`1.223x -> 1.130x -> 1.043x`** (`3/11` wall wins: `sentry 0.768x`, `trpc-server 0.869x`, `vscode 0.897x`; `t3-mobile 1.002x` near-tie), **`9/11` CPU (`0.862x` geomean)**, **`6/11` Peak RSS (`0.988x` geomean)**, **`6/11` Check phase** (`trpc-server`, `typeorm`, `playwright`, `t3-mobile`, `sentry`, `vscode`), **`9/11` types created**, and **`10/11` instantiations**. Profile-guided optimization beats standard ThinLTO (`6,614,848 B` stripped) on **all `11/11` repos (`0.931x` geomean, `+3.09%` to `+10.28%`, `1.003x` RSS)**.
- **`--singleThreaded` mode (11 repos):** Climbs to **`9/11` wall wins (`0.932x` geomean, up from `8/11`, `0.950x`)**, **`9/11` CPU wins (`0.944x`)**, and **`7/11` Peak RSS wins (`0.953x` geomean)** vs `ts-rattle`: `sentry 0.722x`, `trpc-server 0.835x`, `playwright 0.838x`, `excalidraw 0.862x`, `typeorm 0.867x`, `t3-web 0.913x`, `t3-mobile 0.924x`, `vscode 0.953x`, `t3-shared 0.965x`. Beats `tsc 7.1.2` ST on **`8/8`** smaller repos (**`0.348x` wall [`2.88x` faster], `0.271x` CPU, `0.563x` RSS**).
- **`--noCheck --fast` (11 repos):** Wins **`11/11`** on wall time (**`0.517x` geomean, `1.93x` faster**, `0.412x-0.580x`), **`11/11`** on CPU (**`0.410x`**), and **`11/11`** on Peak RSS (**`0.417x` geomean, `2.40x` less RAM**, `0.194x-0.600x`) against `ts-rattle`.
- **Head-to-head vs `v0.7.17-preview.1` (`5f3b7f3`, 6 counterbalanced rounds per cell):** **`12/15` wall wins (`0.951x`), `9/15` CPU (`0.986x`), `7/15` RSS** (`default` `5/5` wall **`-9.24%`** / CPU `5/5` `0.968x` / RSS `4/5`: `excalidraw` **`-21.60%`**, `t3-web` **`-18.78%` / `-11.5 MiB`**, `sentry` `-1.53%`, `vscode` `-1.21%`, `t3-server` `-0.57%`; `--singleThreaded` `4/5` wall **`-2.31%`**: `t3-web` **`-5.66%`**, `excalidraw` **`-4.92%`**, `sentry` `-0.86%`, `vscode` `-0.25%`, `t3-server` `+0.32%`; `--fast` `3/5` wall **`-2.86%`**: `excalidraw` **`-14.00%`**, `t3-web` `-2.04%`, `sentry` `-1.48%`, with modest deltas on `t3-server` `+2.60%` and `vscode` `+1.56%`).
- **Shared-host load transparency & known limits:** One spiked cell was rerun once (initial `trpc-server --fast` spread `K=0.7% R=29.2%`, `K=[0.0591, 0.0595, 0.0592]s`, `R=[0.0598, 0.0661, 0.0791]s`, `load1=0.80`; rerun `0.0579s` vs `0.0666s`, `0.869x`). 10-run `zod --fast` check showed `0` panics, `0` non-zero stderr, and error variance `1367..1385` (spread `18`; ST deterministic at `1389`); `async_unmap` recorded `0` zombies across all 4 checks. `--fast` still trails `ts-rattle` on `t3-server` (`1.476x`), `excalidraw` (`1.196x`), `t3-web` (`1.145x`), and `t3-shared` (`1.109x`); `tsc 7.1.2` exceeded the `2.5 GiB` cap on the 3 largest repos; `10/500` TypeScript corpus diffs vs `ts-rust` (`11/500` vs `tsc 7.1.2`), minor parallel error-count variance, `sentry TS2859=41`, and an open `-gc boehm` parallel-mark collector issue remain (release binaries build with `-gc none -d use_jemalloc`).
- **Ecosystem:** PR `#1` (`@diiviocity` SIMD scans) merged, and `11/11` upstream `vlang/v` issues and `2` direct PRs have landed in `V 0.5.3 f6e6698` (`#37714`, `#37715`, `#37716`).

Interactive benchmark comparisons, phase breakdowns, and upstream `vlang/v` tracking are published on the [Kestrel telemetry showcase](https://ulises-jeremias.github.io/kestrel/).

## Upstream provenance and license

Kestrel is licensed under the [MIT License](LICENSE).

It implements TypeScript 7 semantics informed by `microsoft/typescript-go`, `microsoft/TypeScript`, `pingdotgg/ts-rattle`, and `pingdotgg/ts-rust`, and bundles unmodified TypeScript standard library declarations (`lib/lib*.d.ts`) and localized diagnostic archives (`lib/loc/*.json.gz`). See [NOTICE.md](NOTICE.md) and `licenses/` for pinned upstream revisions and full license notices.
