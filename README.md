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
- A C compiler (`gcc` or `clang`) for native codegen
- Linux `x86_64` (current CI target in `.github/workflows/ci.yml`)

### Build from source

```bash
git clone https://github.com/ulises-jeremias/kestrel.git
cd kestrel
mkdir -p build

# Development build (matches CI)
v build -d gc_parallel_mark -o build/kestrel src/

# Production build
v -prod -cc gcc -d gc_parallel_mark -o build/kestrel src/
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
- `bench/suite/run.py` runs 24+ counterbalanced timed rounds against a baseline with paired ratios and exact sign-test confidence intervals.
- `bench/suite/others.py` compares multiple TypeScript implementations (`tsc 7.1.2`, `bun 1.5.0`, `tsrs 7.1.0`, `ts-rust`, `tsgo`).
- `bench/methodology.md` documents quiet-host rules, diagnostic equivalence checks, and A/A noise calibration (`python3 bench/suite/run.py --aa --runs 12`).
- `bench/scoreboard.md` tracks the 11-project benchmark corpus (`vscode`, `sentry`, `playwright`, `typeorm`, `excalidraw`, `trpc-server`, `t3-server`, `t3-web`, `t3-mobile`, `t3-client-runtime`, `t3-shared`).

See [bench/README.md](bench/README.md) for runner commands.

## Project status

Kestrel is in active development (`main @ 4d66774` · `2026-12-29`, `V 0.5.3 f6e6698`), targeting full TypeScript 7.x compatibility and native multi-core throughput.

Verified current state (`6.15 MB` stripped native `-gc none` + `jemalloc` binary built with Held-Out PGO + Clang ThinLTO):
- **Unit, sanitizer, and parity checks:** `262/262` unit and acceptance suites pass on `V 0.5.3 f6e6698`, ASan + LSan + full alignment UBSan reports `0` hits across 5 real repositories (`trpc-server`, `t3-shared`, `t3-mobile`, `typeorm`, `excalidraw`), `oracle-500` reaches `312/500` (`62.4%`, `0` crashes), and determinism stress checks pass `50/50` on `typeorm` (`226` errors), `25/25` spike-free on `t3-server` (`noeffect`), `25/25` on `t3-mobile` (`644` errors, `0` `TS2589`), `10/10` on `trpc-server` (`17`), and `10/10` on `t3-shared` (`0`).
- **Default CLI (`6/6` win), `--noCheck` (`7/7` win), & `--fast` vs `ts-rattle`:** `default` mode wins `6/6` (`sentry 0.61x` with `20%` lower RSS, `t3-client-runtime 0.73x`, `playwright 0.80x`, `vscode 0.85x`, `trpc-server 0.86x`, `typeorm 0.96x`); `--noCheck --fast` wins `7/7` (`0.38x–0.53x`, up to `5x` lower RSS on `vscode 0.1839s`); and `--fast` beats `ts-rattle` in both 10-core and 16-thread on `sentry` (`0.9667s` = `0.94x` 16-thread / `1.0208s` = `0.90x` 10-core, `-210 MB` RSS) and `trpc-server` (`0.0645s` = `0.99x` 10-core / `0.0650s` = `0.98x` 16-thread), while `vscode` reaches `1.01x` on 10-core (`1.6949s`) with `184 MB` lower RSS and `+11.2%` speedup at 16 threads.
- **Competitor comparisons (`11/11` vs `bun check`, `9/11` vs `tsrs --fast`):** Beats `bun check` across all `11/11` codebases (`sentry 0.967s vs 3.721s` = `3.85x`, `t3-client-runtime 0.225s vs 0.461s` = `2.04x`, and `t3-web 0.758s vs 0.837s`, with `bun` failing `rc=1` on `sentry` and `t3-server`) and beats `tsrs --fast` on `9/11` (`2.03x` faster on `t3-mobile`, `1.93x` on `t3-client-runtime`, `1.53x` on `sentry`, `1.28x` on `t3-shared`, `1.26x` on `t3-web` & `playwright`, `1.19x` on `trpc-server`, `1.14x` on `typeorm`, `1.01x` on `vscode`).
- **LSP, code size & ecosystem:** `0.64 ms/edit` median incremental LSP latency and `+19.03 MiB` over 60 live edits (`0` failures), `0` `.text` symbols over `28 KB` (`ProgramEnv.merge_all_files` cut `-70.3%`, `0` `__v_struct_eq_*` helpers), PR `#1` (`@diiviocity` SIMD scans) merged, and `11/11` upstream `vlang/v` fixes landed (`#37714`, `#37715`, `#37716`).
- Full 24-round counterbalanced quiet-host benchmark results (`bench/scoreboard.md`) are run via `bench/suite/`; live interactive benchmark comparisons, phase breakdowns, and upstream `vlang/v` tracking are published on the [Kestrel telemetry showcase](https://ulises-jeremias.github.io/kestrel/).

## Upstream provenance and license

Kestrel is licensed under the [MIT License](LICENSE).

It implements TypeScript 7 semantics informed by `microsoft/typescript-go`, `microsoft/TypeScript`, `pingdotgg/ts-rattle`, and `pingdotgg/ts-rust`, and bundles unmodified TypeScript standard library declarations (`lib/lib*.d.ts`) and localized diagnostic archives (`lib/loc/*.json.gz`). See [NOTICE.md](NOTICE.md) and `licenses/` for pinned upstream revisions and full license notices.
