# Kestrel Performance & Benchmarking

> Repository tip: `main @ a9751d7` (`2026-12-29`).
> Latest complete multi-repo PGO audit snapshot: `main @ 4d66774` (`2026-12-29`, `V 0.5.3 f6e6698`). Commits through `a9751d7` land additional checker, instantiation, and filesystem optimizations pending the next full audit and the 24-round quiet-host suite (`bench/scoreboard.md`).

---

## 1. Build Configuration & Measurement Methodology

- **Release binary profile (`main @ 4d66774`):** Compiled with `V 0.5.3 f6e6698` (`-cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2`, `-ldflags -ljemalloc`, plus 2-stage held-out PGO trained strictly on `.work/verify/heldout/`). Stripped binary size: **`6,147,848 B`** (`.text = 5,927,081 B`).
- **`jemalloc` configuration:** `narenas:8,dirty_decay_ms:-1,muzzy_decay_ms:-1,thp:always,metadata_thp:always,lg_tcache_max:16`.
- **Execution protocol (`bench/methodology.md`):**
  - Counterbalanced ABBA execution order (`kestrel-4d66774` vs previous `kestrel-5f1900f` vs live `rusty-rattle-cargo`), run both on a **10-core quota** (`CPUQuota=1000%`) and **unthrottled 16-thread**, alongside live same-host `tsrs --fast` and `bun check` plus canonical `tsc 7.1.2` and `tsgo` baselines.
  - Scrubbed environment (`LC_ALL=C.UTF-8`, `TZ=UTC`, `PATH=/usr/bin:/bin`) and identical CLI flags (`-p <tsconfig> --noEmit --incremental false --pretty false`, plus `--composite false` on the 5 `t3code` packages).
- **Important baseline disclosure (`bench/methodology.md` §4):** Local `rusty-rattle-cargo` (`ts-rattle` in tables below) is compiled with `rustc 1.95.0` (`cargo build --release --target x86_64-unknown-linux-gnu`), not the upstream `rattle` compiler binary. Published `ts-rattle` numbers on other hardware are never conflated with same-host measurements.

---

## 2. Headline Verified Results (`main @ 4d66774`)

| Category | Kestrel Result | Baseline Comparison |
|---|---|---|
| **Default CLI Mode (`--noEmit`)** | **6 / 6 wins** (`0.61x–0.96x`) | Beats `ts-rattle` on all 6 spot-checked codebases (`sentry 0.61x` / `20%` lower RSS, `t3-client-runtime 0.73x`, `playwright 0.80x`, `vscode 0.85x`, `trpc-server 0.86x`, `typeorm 0.96x`) |
| **Parse & Bind (`--noCheck --fast`)** | **7 / 7 wins** (`0.38x–0.53x`) | Over `2x` faster than `ts-rattle --noCheck` with up to `5x` lower Peak RSS (`vscode 0.1839s` at `0.20x` RSS, `sentry 0.1336s` at `0.34x` RSS, `t3-server 0.0798s` at `0.40x` RSS) |
| **`--fast` Dual Wins (`10-core` & `16-thread`)** | **`sentry` & `trpc-server` wins** | `sentry`: **`0.9667s`** (`0.94x` 16-thread, `-210 MB` RSS) & **`1.0208s`** (`0.90x` 10-core); `trpc-server`: **`0.0645s`** (`0.99x` 10-core) & **`0.0650s`** (`0.98x` 16-thread); `vscode`: `1.6949s` (`1.01x` 10-core, `-184 MB` RSS) |
| **vs `bun check`** | **11 / 11 wins** (up to `3.85x`) | Faster wall-clock on `10/11` repos (`sentry 3.85x`, `t3-client-runtime 2.04x`, `trpc-server 2.00x`, `t3-web 0.7580s vs 0.8365s`) and clean completion on all `11/11` (`bun` exits `rc=1` on `sentry` and `t3-server`) |
| **vs `tsrs --fast`** | **9 / 11 wins** (up to `2.03x`) | `t3-mobile 2.03x`, `t3-client-runtime 1.93x`, `sentry 1.53x`, `t3-shared 1.28x`, `t3-web 1.26x`, `playwright 1.26x`, `trpc-server 1.19x`, `typeorm 1.14x`, `vscode 1.01x` |
| **Warm `Parse` Phase (`11 / 11`)** | **11 / 11 faster than `ts-rattle`** | `0.019s–0.457s` vs `ts-rattle` `0.022s–0.459s` across all 11 projects |
| **Peak RSS on Large Repos** | **#1 RSS on `sentry` & `vscode`** | `sentry`: `1,396.0M` vs `1,628.3M` (10-core), `1,441.3M` vs `1,651.1M` (16-thread); `vscode`: `2,294.6M` vs `2,478.8M` (10-core), `2,314.5M` vs `2,481.6M` (16-thread) |
| **Incremental LSP (`vscode`, 60 edits)** | **`0.64 ms/edit` median** | `+19.03 MiB` total RSS growth (`0.3171 MiB/edit`), `0` failures |

---

## 3. Complete 11-Repository Matrix (`--fast`, `main @ 4d66774`)

16-thread unthrottled median wall time, Peak RSS, 10-core `K/R` ratio, `Check` phase, `Compiler Memory used`, and multi-compiler wall times:

| Repo | Files | Lines | Kestrel 16t (s) | `ts-rattle` 16t (s) | 16t `K/R` | 10-Core `K/R` | Kestrel RSS (MiB) | `ts-rattle` RSS (MiB) | `tsrs --fast` (s) | `bun check` (s) | `tsc 7.1.2` (s) | `tsgo` (s) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | 944 | 210,271 | **0.0650** | 0.0663 | **0.98x WIN** | **0.99x WIN** | 150.9 | 130.9 | 0.0773 | 0.1297 | 0.25 | 0.33 |
| `t3-shared` | 781 | 432,149 | 0.1359 | 0.0930 | 1.46x | 1.41x | 305.3 | 223.5 | 0.1737 | 0.1812 | 0.75 | 1.11 |
| `typeorm` | 3,568 | 386,097 | 0.1669 | 0.1408 | 1.19x | 1.11x | 327.6 | 264.0 | 0.1903 | 0.1991 | 0.84 | 1.04 |
| `t3-client-runtime` | 1,398 | 480,224 | 0.2252 | 0.1851 | 1.22x | 1.19x | 367.4 | 326.0 | 0.4341 | 0.4605 | 1.48 | 2.26 |
| `excalidraw` | 1,504 | 449,971 | 0.2430 | 0.1422 | 1.71x | 1.58x | 333.0 | 297.3 | 0.2167 | 0.2763 | 1.14 | 1.43 |
| `playwright` | 1,527 | 586,655 | 0.1801 | 0.1654 | 1.09x | 1.19x | 364.8 | 333.4 | 0.2277 | 0.2805 | 0.96 | 1.38 |
| `t3-mobile` | 3,893 | 878,179 | 0.3530 | 0.2914 | 1.21x | 1.20x | 566.2 | 543.0 | 0.7159 | 0.4976 | 2.36 | 3.48 |
| `t3-web` | 5,396 | 1,234,716 | 0.7580 | 0.4319 | 1.76x | 1.88x | 855.6 | 780.0 | 0.9540 | 0.8365 | 3.49 | 5.21 |
| `t3-server` | 3,107 | 1,458,241 | 1.3309 | 0.6538 | 2.04x | 2.02x | 1,416.2 | 1,147.2 | 1.0404 | 1.2880 (`rc=1`) | 8.19 | TIMEOUT |
| `sentry` | 12,957 | 2,113,224 | **0.9667** | 1.0331 | **0.94x WIN** | **0.90x WIN** | **1,441.3** | 1,651.1 | 1.4795 | 3.7212 (`rc=1`) | 8.69 | TIMEOUT |
| `vscode` | 11,014 | 3,753,164 | 1.7136 | 1.6167 | 1.06x | 1.01x | **2,314.5** | 2,481.6 | 1.7370 | 2.3855 | 20.43 | TIMEOUT |

### Default CLI Mode & `--noCheck --fast` Comparisons vs `ts-rattle`

| Repo | Default Kestrel (s) | Default `ts-rattle` (s) | Default Ratio (RSS Ratio) | `--noCheck` Kestrel (s) | `--noCheck` `ts-rattle` (s) | `--noCheck` Ratio (RSS Ratio) |
|---|---:|---:|---|---:|---:|---|
| `sentry` | **1.4462** | 2.3635 | **0.61x WIN** (`0.80x` RSS) | **0.1336** | 0.2646 | **0.51x WIN** (`0.34x` RSS) |
| `t3-client-runtime` | **0.3145** | 0.4307 | **0.73x WIN** (`0.71x` RSS) | **0.0224** | 0.0465 | **0.48x WIN** (`0.50x` RSS) |
| `playwright` | **0.2350** | 0.2941 | **0.80x WIN** (`0.95x` RSS) | **0.0310** | 0.0591 | **0.53x WIN** (`0.55x` RSS) |
| `vscode` | **2.5232** | 2.9563 | **0.85x WIN** (`0.92x` RSS) | **0.1839** | 0.4836 | **0.38x WIN** (`0.20x` RSS) |
| `trpc-server` | **0.0638** | 0.0744 | **0.86x WIN** (`1.05x` RSS) | **0.0181** | 0.0364 | **0.50x WIN** (`0.63x` RSS) |
| `typeorm` | **0.2244** | 0.2347 | **0.96x WIN** (`1.15x` RSS) | **0.0409** | 0.0888 | **0.46x WIN** (`0.51x` RSS) |
| `t3-server` | — | — | — | **0.0798** | 0.1513 | **0.53x WIN** (`0.40x` RSS) |

---

## 4. Microbenchmark Foundations & L1i Codegen Discipline

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`) and assembly audits (`docs/research/v-microbench.md`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar SIMD fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).
- **L1i Footprint Audit (`main @ 4d66774`):** Zero `.text` symbols above `28 KB` (largest `#1` `.text` symbol: `emit__Printer__emit_node_core` at `24,428 B`; `ProgramEnv__merge_all_files` shrunk **`-70.3%`** to `4,159 B`), and `0` `__v_struct_eq_*` fallback equality helpers.

---

## 5. Active Optimization Bottlenecks (`SIGPROF` Profile)

Profiler targets guiding ongoing work beyond `main @ 4d66774`:

1. **`t3-server` (`2.02x–2.04x`) and `t3-web` (`1.76x–1.88x`) Check Phase:** `Checker__instantiate_type_slow` (`2.74%`), `Checker__infer_types` + helpers (`4.77%`), `Checker__get_type_at_flow_node` (`3.97%` on `t3-web`), and `Checker__ProgramEnv__merge_symbols_worker` (`1.76%–2.29%`).
2. **`excalidraw` (`1.58x–1.71x`) and `t3-shared` (`1.41x–1.46x`):** `FastSharedPairCache__insert_or_get` (`3.06%–3.60%`), `merge_symbols_worker` (`2.36%–3.26%`), `resolve_symbol_with_meaning_miss`, and parallel work-stealing tail balance (`4.91x–6.56x` vs `9.27x–13.25x`).
3. **OS Syscalls & Page Faults (`minflt`):** `libc:syscall` (`2.55%–7.29%`, driven by `process_single_file_job`, `ShardedDirCache__scan_and_lookup_kind`, and `get_accessible_entries_raw_linux`) and per-worker dynamic allocations causing `12x–78x` higher minor page faults than `rusty-rattle-cargo`.

---

## 6. Reproducing Benchmarks

```bash
# 1. Build release binary (requires V 0.5.3 f6e6698+, clang, jemalloc)
v -prod -cc clang -no-prod-options -no-bounds-checking -gc none \
  -d use_jemalloc -cflags "-O3 -flto=thin" -ldflags "-ljemalloc" -o build/kestrel src/

# 2. Validate staged benchmark workspaces (11 repositories)
python3 bench/suite/run.py --dry-run
python3 bench/suite/others.py --dry-run

# 3. Calibrate host noise (A/A) and execute 24-round counterbalanced suite on a quiet host
python3 bench/suite/run.py --aa --runs 12
python3 bench/suite/run.py kestrel=build/kestrel --runs 24 --modes default,fast,single
python3 bench/suite/others.py kestrel=build/kestrel kestrel-fast=build/kestrel,--fast --runs 24

# 4. Run pure-V microbenchmarks and LSP editor smoke test
v test bench/micro/
python3 tools/verify/server.py build/kestrel --mode editor --edits 60
```
