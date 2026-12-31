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

Kestrel is in active development (`v0.7.10-preview.1` · matrix `ce579bf` / release `237608d` · `2026-12-31`, `V 0.5.3 f6e6698`), targeting full TypeScript 7.x compatibility and native multi-core throughput.

Download the Linux `x86_64` pre-release binary (held-out PGO + Clang ThinLTO + `jemalloc` build from `237608d`, `7,499,552 B` stripped, `sha256: 3b5d3db95ecb5c85dda2affce0887169256078751ad33e611d081821b58a7982`): [Kestrel v0.7.10-preview.1](https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.10-preview.1).

Verified snapshot (33-cell matrix on `ce579bf`, `7,507,744 B` stripped native `-gc none` + `jemalloc` binary compiled with Clang ThinLTO and held-out PGO trained on a separate 7-repo corpus with `14/14` clean runs; release binary `237608d` adds the concrete scalar disjointness fix for deferred `Exclude` restoring `trpc-server` from `1 -> 0` errors across all 3 modes; measured with 1 warmup + 3 counterbalanced rounds on Ryzen 9 5900X, shared-host load `1.42` start, `2.45 -> 1.68` remaining 8 cells, `4.93 -> 6.12` `vscode` reruns):
- **Conformance, correctness & safety:** `oracle-500` differential suite against `tsc 7.1.2` hits **`489/500` exact (`97.8%`, `+5` vs `v0.7.9-preview.1`, `+41` vs prior `448/500` baseline, `0` regressions, `0` crashes, `0` timeouts)** and **`492/500` semantic (`98.4%`)**. On the shipped `237608d` release binary, `trpc-server` reports **`0` errors** across all 3 modes (fixing `ce579bf`'s `1`-error deferred `Exclude` regression). False errors dropped sharply across `excalidraw` (`559 -> 463`, **`-96`**; ST `575 -> 479`), `sentry` (`6,723–6,727 -> 6,663–6,671`, **`-57..-62`**), `typeorm` (`211 -> 195`, `-16`), `vscode` (`8,206–8,216 -> 8,195–8,209`, `-10`), and `zod` (`1,464 -> 1,422`, `-42` at `ce579bf`). ASan+UBSan reports **`0` hits across `5/5` checks** (no `jemalloc`, `detect_leaks=0`; `excalidraw --singleThreaded` passed under `ulimit -s 32768` after `-O0` frame-bloat stack overflow on 8 MiB stack).
- **`default` mode (11 repos):** Beats `ts-rattle` (`7.2.0-dev.20261208.1`) on **`5/11` repos for wall time (`0.977x` geomean, improved from `0.991x`)** and **`9/11` for Peak RSS (`0.811x` geomean)**. Beats **`Bun 1.5.0` on `5/11` repos (`0.911x` geomean wall, `1.268x` RSS)**. Beats **`tsc 7.1.2` on `8/8` smaller repos inside the `2.5 GiB` cap (`0.330x` geomean wall, `0.486x` geomean RSS)**.
- **`--fast` mode (11 repos):** Wins **`1/11` repos on wall time** (`sentry` **`1.161s` vs `1.333s`, `0.871x`**; `vscode` `2.085s` vs `1.969s`, `1.059x`, `0.707x` RSS) and **`6/11` on Peak RSS (`0.994x` geomean)** (`1.226x` geomean wall). Notable gains vs `v0.7.9-preview.1`: **`t3-server` `1.581s` (`-5.8%`; `default` `2.307s`, `-9.0%`)**, **`excalidraw` `0.284s` (`-6.2%`)**, and **`t3-client-runtime` `0.240s` (`-9.4%`)**. Held-out PGO beats plain ThinLTO on **`11/11`** repos (**`0.937x` geomean**, `+2.2%` to `+10.0%`).
- **`--singleThreaded` mode (11 repos):** Wins **`3/11`** on wall time (**`trpc-server` `0.998x`**, **`playwright` `0.972x`**, **`sentry` `0.867x`**), **`5/11`** on Peak RSS (`1.003x` geomean, `1.120x` geomean wall), and **`8/8`** vs `tsc 7.1.2` on the smaller repos (`0.412x` wall, `0.582x` RSS).
- **`--fast --noCheck` (11 repos):** Wins **`11/11`** on wall time (**`0.506x` geomean, `1.98x` faster**, `0.475x–0.533x`) and **`11/11`** on Peak RSS (**`0.430x` geomean, `2.32x` less RAM**, `0.197x–0.645x`) against `ts-rattle`.
- **New features & architecture highlights:** Live lazy deferred conditional branches (`-96` `excalidraw` / `-48` `sentry` false errors), concrete scalar disjointness for deferred `Exclude` (`237608d`, restoring `trpc-server` `1 -> 0`), JS JSDoc `@typedef`/`@property`/`@type`/`@param`/`@returns` checking (`oracle-500` `489/500`), TS7 pretty error summaries, `JsxManagedMemo` slimmed `578 -> 404 KiB` with lazy `35.5 KiB` `JsxGenericInferMemo`, and `FlatSlab.alloc_slice_raw` `memcpy` + lazy `shared_array_mapper` collision dedup.
- **Known remaining gaps:** `--fast` trails `ts-rattle` on `t3-server` (`1.839x`), `excalidraw` (`1.557x`), and `t3-web` (`1.409x`); `tsc 7.1.2` exceeded the `2.5 GiB` cap on the 3 largest repos (`t3-server`, `sentry`, `vscode`); `11/500` `oracle-500` normalized diffs (`8/500` semantic) and minor parallel error-count variance on `playwright`, `t3-web`, `t3-server`, `sentry`, and `vscode` remain.
- **Ecosystem:** PR `#1` (`@diiviocity` SIMD scans) merged, and `11/11` upstream `vlang/v` issues and `2` direct PRs have landed in `V 0.5.3 f6e6698` (`#37714`, `#37715`, `#37716`).

Interactive benchmark comparisons, phase breakdowns, and upstream `vlang/v` tracking are published on the [Kestrel telemetry showcase](https://ulises-jeremias.github.io/kestrel/).

## Upstream provenance and license

Kestrel is licensed under the [MIT License](LICENSE).

It implements TypeScript 7 semantics informed by `microsoft/typescript-go`, `microsoft/TypeScript`, `pingdotgg/ts-rattle`, and `pingdotgg/ts-rust`, and bundles unmodified TypeScript standard library declarations (`lib/lib*.d.ts`) and localized diagnostic archives (`lib/loc/*.json.gz`). See [NOTICE.md](NOTICE.md) and `licenses/` for pinned upstream revisions and full license notices.
