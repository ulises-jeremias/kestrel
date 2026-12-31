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

Kestrel is in active development (`v0.7.8-preview.1` · `main @ 013a438` · `2026-12-30`, `V 0.5.3 f6e6698`), targeting full TypeScript 7.x compatibility and native multi-core throughput.

Download the Linux `x86_64` pre-release binary (exact audited PGO + Clang ThinLTO + `jemalloc` build, `7,339,808 B` stripped, `sha256: 7b03169fed0a6b0cbc49b0d51c3df2a97c6bb15ccced2e8c23ad7bf0f2353dbb`): [Kestrel v0.7.8-preview.1](https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.8-preview.1).

Verified snapshot (`7,339,808 B` stripped native `-gc none` + `jemalloc` binary, `narenas:8,dirty_decay_ms:250`, compiled with Clang ThinLTO and profile-guided optimization trained on a separate 7-repo corpus with `14/14` clean runs; plain ThinLTO stripped binary is `6,291,232 B`; measured with 1 warmup + 3 counterbalanced rounds on Ryzen 9 5900X):
- **`default` mode (11 repos):** Beats `ts-rattle` (`7.2.0-dev.20261208.1`) on **`7/11` repos for wall time (`0.942x` geomean)** — now winning **`vscode` (`3.03s` vs `3.08s`, `0.984x`)** and **`sentry` (`1.60s` vs `2.38s`, `0.673x`, `1.49x` faster)** — and **`9/11` for Peak RSS (`0.807x` geomean, ~19% less RAM)**, plus beats **`Bun 1.5.0` by `12.3%` (`0.877x` geomean wall, `5/11` wins; `1.254x` RSS)**.
- **`--fast` mode (11 repos):** Beats `ts-rattle` on **`2/11` repos for wall time** — **`sentry` (`1.17s` vs `1.40s`, `0.830x`, `-11.5%` vs `v0.7.7-preview.1`)** and **`trpc-server` (`0.067s` vs `0.071s`, `0.941x`, `-6.6%`)** — and **`6/11` for Peak RSS (`0.978x` geomean)** (`1.171x` geomean wall). Also faster vs `v0.7.7-preview.1` on `t3-server` (`1.58s`, `-8.8%`), `typeorm` (`-9.2%`), `t3-web` (`0.78s`, `-6.1%`), and `playwright` (`-6.7%`). Under transient host contention (load spiking to `6.82`), the clean `vscode --fast` rerun median was `2.45s` vs `2.18s` (hitting `1.90s` on round 3 and `1.96s` in the quieter PGO-vs-plain run). Profile-guided optimization beats plain ThinLTO on **`11/11`** repos (`0.939x` geomean, `+0.3%` to `+10.5%`).
- **`--fast --noCheck` (11 repos):** Wins **`11/11`** on wall time (**`0.424x` geomean, `2.36x` faster**, `0.379x–0.456x`) and **`11/11`** on Peak RSS (**`0.427x` geomean, `2.34x` less RAM**, `0.193x–0.636x`) against `ts-rattle`.
- **`--singleThreaded` mode (11 repos):** Improves to **`1.079x` geomean wall** (from `1.106x`), winning **`3/11`** on wall time (`sentry 0.839x`, `playwright 0.930x`, `trpc-server 0.933x`) and **`6/11`** on Peak RSS (`1.002x` geomean). Notable drops vs `v0.7.7-preview.1`: `t3-mobile` (`-22.0%` -> `1.003x`), `playwright` (`-15.3%` -> `0.930x`), `excalidraw` (`-11.7%` -> `1.014x`), and `typeorm` (`-9.9%` -> `1.016x`).
- **Conformance, correctness & safety:** `oracle-500` differential suite against `tsc 7.1.2` reaches **`478/500` exact (`95.6%`, `+8` vs `v0.7.7-preview.1`, `+30` vs prior baseline `448/500`, `0` crashes, `0` timeouts)** and **`481/500` semantic (`96.2%`)**. `trpc-server` reports **`0` errors** across all 3 modes (matching `ts-rattle` and `Bun 1.5.0`), error counts dropped further on `typeorm` (`219 -> 211`), `sentry` (`6,800–6,813 -> 6,773–6,793`), and `vscode` (`8,244–8,249 -> 8,209–8,222`), and ASan reports **`0` hits across `5/5` checks** (including `t3-server` and `zod`). On the prior `fa825af` baseline, the 60-edit `vscode` incremental LSP smoke test measured `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0` failures; not re-run at `013a438`).
- **Known remaining gaps:** `--fast` trails `ts-rattle` on `t3-server` (`1.887x`), `excalidraw` (`1.491x`), and `t3-web` (`1.389x`); `checker__fast_worker_loop` grew under PGO inlining (`6,067 B -> 135,408 B` vs `6,378 B` plain ThinLTO); the single new `oracle-500` normalized diff vs `v0.7.7-preview.1` (`reactJsxReactResolvedNodeNext.tsx#check`) is trace-cache wording only; and minor parallel error-count variance remains on `excalidraw`, `playwright`, `t3-web`, `sentry`, and `vscode`.
- **Ecosystem:** PR `#1` (`@diiviocity` SIMD scans) merged, and `11/11` upstream `vlang/v` issues and `2` direct PRs have landed in `V 0.5.3 f6e6698` (`#37714`, `#37715`, `#37716`).

Interactive benchmark comparisons, phase breakdowns, and upstream `vlang/v` tracking are published on the [Kestrel telemetry showcase](https://ulises-jeremias.github.io/kestrel/).

## Upstream provenance and license

Kestrel is licensed under the [MIT License](LICENSE).

It implements TypeScript 7 semantics informed by `microsoft/typescript-go`, `microsoft/TypeScript`, `pingdotgg/ts-rattle`, and `pingdotgg/ts-rust`, and bundles unmodified TypeScript standard library declarations (`lib/lib*.d.ts`) and localized diagnostic archives (`lib/loc/*.json.gz`). See [NOTICE.md](NOTICE.md) and `licenses/` for pinned upstream revisions and full license notices.
