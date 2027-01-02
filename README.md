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

Kestrel is in active development (`v0.7.17-preview.1` · `main @ 5f3b7f3` · `2027-01-02`, `V 0.5.3 f6e6698`), targeting full TypeScript 7.x compatibility and native multi-core throughput.

Download the Linux `x86_64` pre-release binary (profile-guided + Clang ThinLTO + `jemalloc` build from `5f3b7f3`, `7,823,168 B` stripped, `sha256: ebddf71b8376f3b5a61bf173277c3da2fbb26e72ce7b6daeecf99e87394fafd8`): [Kestrel v0.7.17-preview.1](https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.17-preview.1).

Verified snapshot (33-cell matrix on `5f3b7f3`, `7,823,168 B` stripped native `-gc none` + `jemalloc` binary compiled with Clang ThinLTO and profile-guided optimization trained on a disjoint corpus of 7 separate repositories across 14 clean runs; measured with 1 warmup + 3 counterbalanced rounds on Ryzen 9 5900X, shared-host `load1` range `0.96..7.23`, med `2.43`, extra checks `2.09 -> 2.66`, head-to-head `2.66 -> 1.57`):
- **Conformance, correctness & safety:** **`490/500` synthetic conformance cases (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** match `ts-rust` (TypeScript 7.2-dev) and **`488/500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** match `tsc 7.1.2`. **`-66` false-positive real-world diagnostics resolved across 11 repos** in `--singleThreaded` (`typeorm -6`: `201 -> 195`, `playwright -5`: `356 -> 351`, `t3-server -16`: `1,415 -> 1,399`, `sentry -9`: `6,393 -> 6,384`, `vscode -30`: `8,183 -> 8,153`). `trpc-server` reports **`0` errors across all 3 modes** (`TS2307=0`). **`t3-web` parallel `TS2859` is resolved (`0/38` recorded parallel runs**: `0/6` matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.16-preview.1`; `0/47` including `--singleThreaded`). `sentry` holds `TS2859=41` parity across all 3 modes. `ASan+UBSan` reports **`0` hits across `9/9` checks on the default `8 MiB` stack** (no `jemalloc`, `detect_leaks=0`), including `vscode --fast`, `sentry --fast`, `t3-server --fast`, `t3-web --fast`, `excalidraw --fast`, and `excalidraw --singleThreaded`. CI is green on `5f3b7f3` (`415/415` unit tests, `4/4` integration, `13/13` `src/`, `1/1` microbench, `4/4` `-race` suites).
- **`default` mode (11 repos):** Beats `ts-rattle` (`7.2.0-dev.20261208.1`) on **`8/11` wall wins (`0.886x` geomean, down from `0.950x`)**, **`10/11` CPU wins (`0.753x`)**, and **`9/11` Peak RSS wins (`0.804x` geomean)**. Beats **`Bun 1.5.0` on `6/11` wall wins (`0.826x` geomean) and `11/11` CPU wins (`0.430x`; `1.249x` RSS)**. Beats **`tsc 7.1.2` on `8/8` smaller repos inside the `2.5 GiB` cap (`0.286x` wall [`3.49x` faster], `0.211x` CPU, `0.490x` RSS)**.
- **`--fast` mode (11 repos):** Doubles wall wins from `2/11` to **`4/11`** (`sentry 0.804x`, `trpc-server 0.886x`, `typeorm 0.983x`, `playwright 0.986x`; `1.130x` geomean, down from `1.223x`), **`8/11` CPU (`0.885x` geomean)**, **`5/11` Peak RSS (`0.991x` geomean)**, **`4/11` Check phase** (`typeorm`, `playwright`, `sentry`, `vscode`), **`8/11` types created**, and **`10/11` instantiations**. Profile-guided optimization beats standard ThinLTO (`6,590,272 B` stripped) on **all `11/11` repos (`0.921x` geomean, `+2.5%` to `+12.7%`)**.
- **`--singleThreaded` mode (11 repos):** Holds **`8/11` wall wins (`0.950x` geomean, down from `0.957x`)**, **`9/11` CPU wins (`0.953x`)**, and **`8/11` Peak RSS wins (`0.940x` geomean, up from `7/11`, `0.947x`)** vs `ts-rattle`: `sentry 0.742x`, `playwright 0.841x`, `trpc-server 0.854x`, `typeorm 0.866x`, `excalidraw 0.923x`, `t3-mobile 0.926x`, `vscode 0.945x`, `t3-shared 0.970x`. Beats `tsc 7.1.2` ST on **`8/8`** smaller repos (**`0.349x` wall [`2.87x` faster], `0.277x` CPU, `0.556x` RSS**).
- **`--noCheck --fast` (11 repos):** Wins **`11/11`** on wall time (**`0.522x` geomean, `1.91x` faster**, `0.413x-0.565x`), **`11/11`** on CPU (**`0.418x`**), and **`11/11`** on Peak RSS (**`0.421x` geomean, `2.38x` less RAM**, `0.189x-0.648x`) against `ts-rattle`.
- **Head-to-head vs `v0.7.16-preview.1` (`bec767c`, 6 counterbalanced rounds per cell):** **`15/15` wall wins (`0.930x`), `15/15` CPU wins (`0.931x`), `11/15` RSS wins** (`--fast` `5/5` wall **`-10.63%`** / CPU `0.896x`: `t3-web` **`-13.90%` / `-19.88%` CPU**, `t3-server` **`-11.53%` / `-15.19%` CPU**, `vscode` **`-11.20%`**, `sentry` **`-8.59%`**, `excalidraw` **`-7.81%`**; `default` `5/5` wall **`-7.08%`** / CPU `0.922x` / RSS `5/5`: `t3-server` **`-10.48%`**, `t3-web` **`-7.69%` / `-21.5 MiB`**, `sentry` **`-6.64%` / `-20.0 MiB`**, `vscode` **`-6.40%` / `-24.2 MiB`**, `excalidraw` **`-4.07%`**; `--singleThreaded` `5/5` wall **`-3.01%`** / CPU `0.976x`: `t3-server` **`-6.06%` / `-13.2 MiB`**, `sentry` **`-3.13%` / `-26.1 MiB`**, `t3-web` **`-2.07%`**, `vscode` **`-2.06%` / `-17.2 MiB`**, `excalidraw` **`-1.66%`**).
- **Shared-host load transparency & known limits:** One spiked cell was rerun once (initial `vscode --fast` spread K=9.4% R=39.0%, `K=[2.228, 2.4454, 2.3165]s`, `R=[2.9103, 2.087, 2.1091]s`, `load1=[3.8, 4.3, 4.84]/[3.26, 3.8, 4.3]`; rerun `2.4625s` vs `2.2181s`, `1.110x`, `load1` med `5.98`, while direct head-to-head improved `-11.20%` wall / `-5.61%` CPU at `load1 3.41`). `--fast` trails `ts-rattle` on `t3-server` (`1.558x`), `excalidraw` (`1.428x`), and `t3-web` (`1.227x`); `tsc 7.1.2` exceeded the `2.5 GiB` cap on the 3 largest repos; `10/500` synthetic conformance diffs vs `ts-rust` (`12/500` vs `tsc 7.1.2`), minor parallel error-count variance, `sentry TS2859=41`, and an open `-gc boehm` parallel-mark collector issue remain (progress: `g_scc_plan_registry` GC root fix alongside GC-scanning `CallArgCache`, `SharedSet`/`SharedPairShardCold`, and `UnmanagedPtrStrU8Set`; release binaries build with `-gc none -d use_jemalloc`).
- **Ecosystem:** PR `#1` (`@diiviocity` SIMD scans) merged, and `11/11` upstream `vlang/v` issues and `2` direct PRs have landed in `V 0.5.3 f6e6698` (`#37714`, `#37715`, `#37716`).

Interactive benchmark comparisons, phase breakdowns, and upstream `vlang/v` tracking are published on the [Kestrel telemetry showcase](https://ulises-jeremias.github.io/kestrel/).

## Upstream provenance and license

Kestrel is licensed under the [MIT License](LICENSE).

It implements TypeScript 7 semantics informed by `microsoft/typescript-go`, `microsoft/TypeScript`, `pingdotgg/ts-rattle`, and `pingdotgg/ts-rust`, and bundles unmodified TypeScript standard library declarations (`lib/lib*.d.ts`) and localized diagnostic archives (`lib/loc/*.json.gz`). See [NOTICE.md](NOTICE.md) and `licenses/` for pinned upstream revisions and full license notices.
