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

Kestrel is in active development (`v0.7.12-preview.1` · `main @ 94417fe` · `2026-12-31`, `V 0.5.3 f6e6698`), targeting full TypeScript 7.x compatibility and native multi-core throughput.

Download the Linux `x86_64` pre-release binary (held-out PGO + Clang ThinLTO + `jemalloc` build from `94417fe`, `7,671,584 B` stripped, `sha256: e3f1bafe3158fdd4650838b682cb4ec0948d9e090e37d2e446869d176d318411`): [Kestrel v0.7.12-preview.1](https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.12-preview.1).

Verified snapshot (33-cell matrix on `94417fe`, `7,671,584 B` stripped native `-gc none` + `jemalloc` binary compiled with Clang ThinLTO and held-out PGO trained on a separate 7-repo corpus with `14/14` clean runs; measured with 1 warmup + 3 counterbalanced rounds on Ryzen 9 5900X, bench33 load `1.16 -> 1.74`, extra load `1.74 -> 5.19`, head-to-head load `5.19 -> 1.86`):
- **Conformance, correctness & safety:** The 500-case TypeScript compiler corpus reaches **`490/500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** against the reference Rust port (TypeScript 7.2-dev) and **`488/500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** against `tsc 7.1.2`. The new diff vs `tsc 7.1.2` (`reactJsxReactResolvedNodeNext.tsx#check`) matches TypeScript 7.2-dev and differs from `tsc 7.1.2` by a single `--traceResolution` cache-hit wording line. `trpc-server` reports **`0` errors across all 3 modes** (`TS2307=0`). `sentry` dropped to **`6,457` errors** in `--singleThreaded` (down from `6,712 -> 6,649 -> 6,457`, **`-192`** vs `v0.7.11-preview.1`, with **all `37/37` `& void` errors fixed**), `t3-server` dropped `-2` (`1,413` `--fast`, `1,414` `default`, `1,416` ST), and `t3-mobile` dropped `-2` (`943` across all 3 modes). ASan+UBSan reports **`0` hits across `9/9` checks on the default `8 MiB` stack** (no `jemalloc`, `detect_leaks=0`), including `vscode --fast`, `sentry --fast`, `t3-server --fast`, `t3-web --fast`, `excalidraw --fast`, and `excalidraw --singleThreaded`.
- **`--singleThreaded` mode (11 repos):** **Doubled wall wins from `3/11` to `6/11`** vs `ts-rattle` (`7.2.0-dev.20261208.1`): `trpc-server` (`0.968x`), `typeorm` (`0.926x`), `excalidraw` (`0.977x`), `playwright` (`0.922x`), `t3-mobile` (`0.980x`), and `sentry` (`0.812x`), with geomean wall improving **`1.085x -> 1.0535x`**. Wins **`6/11`** on Peak RSS (`0.9908x` geomean) and **`8/8`** vs `tsc 7.1.2` ST on the smaller repos (**`0.3949x` wall, `0.5755x` RSS**).
- **`default` mode (11 repos):** Beats `ts-rattle` on **`5/11` repos for wall time (`0.9467x` geomean)** and **`9/11` for Peak RSS (`0.8042x` geomean)**. Beats **`Bun 1.5.0` on `5/11` repos (`0.8590x` geomean wall, `1.2518x` RSS)**. Beats **`tsc 7.1.2` on `8/8` smaller repos inside the `2.5 GiB` cap (`0.3178x` geomean wall, `0.4830x` geomean RSS)**.
- **`--fast` mode (11 repos):** Wins **`2/11` repos on wall time** (**`sentry` `0.809x`**, **`vscode` `0.992x` uncontended with `-701.3 MiB` RSS**; `trpc-server` tied **`1.000x`**), with geomean wall improving **`1.214x -> 1.1781x`**. Wins **`6/11` on Peak RSS (`0.9875x` geomean)**. Held-out PGO beats plain ThinLTO on **`10/11`** repos (**`0.9442x` geomean**, `+0.96%` to `+9.45%`; `trpc-server` `+0.28%`).
- **`--fast --noCheck` (11 repos):** Wins **`11/11`** on wall time (**`0.5038x` geomean, `1.98x` faster**, `0.475x-0.556x`) and **`11/11`** on Peak RSS (**`0.4251x` geomean, `2.35x` less RAM**, `0.195x-0.623x`) against `ts-rattle`.
- **Head-to-head vs `v0.7.11-preview.1` (`d050e67`):** `11/15` wall wins (`0.9925x`), `13/15` CPU wins (`0.9827x`), and `5/5` in `--singleThreaded`. `t3-server` improved **`-6.35%` wall / `-6.61%` CPU / `-28.6 MiB` RSS (`--fast`)**, **`-2.74%` / `-32.8 MiB` (`default`)**, **`-2.71%` / `-38.3 MiB` (`--singleThreaded`)**, and internal `rss_peak 921.6 -> 872.1 MiB` (`-49.5 MiB`). `sentry` ST Peak RSS dropped **`-23.4 MiB`**.
- **Shared-host load transparency & remaining gaps:** `t3-web --fast` spiked on the initial round (`[0.7381, 0.9756, 0.7016]`, spread `37.1%`, `load1=3.25`) and was automatically rerun once (`0.7440s` vs `0.5387s`, `1.381x`). Head-to-head `excalidraw default` wall showed `+10.27%` (`load1=2.90`) while CPU time improved `-1.22%`. `--fast` trails `ts-rattle` on `t3-server` (`1.802x`), `excalidraw` (`1.521x`), and `t3-web` (`1.381x`); `tsc 7.1.2` exceeded the `2.5 GiB` cap on the 3 largest repos; `FastSharedPairCache` `fast_simple_mapper` reached `88.7%` load factor on `vscode`; `10/500` corpus diffs vs TypeScript 7.2-dev (`12/500` vs `tsc 7.1.2`) and minor parallel error variance remain.
- **Ecosystem:** PR `#1` (`@diiviocity` SIMD scans) merged, and `11/11` upstream `vlang/v` issues and `2` direct PRs have landed in `V 0.5.3 f6e6698` (`#37714`, `#37715`, `#37716`).

Interactive benchmark comparisons, phase breakdowns, and upstream `vlang/v` tracking are published on the [Kestrel telemetry showcase](https://ulises-jeremias.github.io/kestrel/).

## Upstream provenance and license

Kestrel is licensed under the [MIT License](LICENSE).

It implements TypeScript 7 semantics informed by `microsoft/typescript-go`, `microsoft/TypeScript`, `pingdotgg/ts-rattle`, and `pingdotgg/ts-rust`, and bundles unmodified TypeScript standard library declarations (`lib/lib*.d.ts`) and localized diagnostic archives (`lib/loc/*.json.gz`). See [NOTICE.md](NOTICE.md) and `licenses/` for pinned upstream revisions and full license notices.
