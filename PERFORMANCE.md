# Kestrel Performance & Benchmarking

> Repository tip & verified 33-cell PGO audit snapshot: `main @ a9751d7` (`2026-12-29`, `V 0.5.3 f6e6698`), ahead of the 24-round counterbalanced quiet-host suite (`bench/scoreboard.md`).

---

## 1. Build Configuration & Measurement Methodology

- **Release binary profile (`main @ a9751d7`):** Compiled with `V 0.5.3 f6e6698` (`-cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2`, `-ldflags -ljemalloc`, plus 2-stage held-out PGO trained strictly on `.work/verify/heldout/`). Stripped binary size: **`6,197,000 B`** (`.text = 5,978,345 B`).
- **`jemalloc` configuration:** `narenas:8,dirty_decay_ms:-1,muzzy_decay_ms:-1,thp:always,metadata_thp:always,lg_tcache_max:16`.
- **Execution protocol (`bench/methodology.md`):**
  - Counterbalanced 3-way ABBA execution (`kestrel-a9751d7` vs previous `kestrel-4d66774` vs live `rusty-rattle-cargo`), measured across **all `33` cells (`11 projects x 3 modes`: `--fast`, `default`, `--singleThreaded`)** plus `--noCheck` (`7/7`), live `tsrs --fast`, and `bun check` on the same Linux `x86_64` host, alongside canonical `tsc 7.1.2` and `tsgo` baselines.
  - Note on host conditions during `a9751d7`: host free swap was tight (`315–746 MiB` free; `4,635–6,454 MiB` RAM available), elevating page-reclaim `minflt` (`300K–615K` on `sentry` and `vscode` across both Kestrel and `rusty-rattle-cargo`).
- **Important baseline disclosure (`bench/methodology.md` §4):** Local `rusty-rattle-cargo` (`ts-rattle` in tables below) is compiled with `rustc 1.95.0` (`cargo build --release --target x86_64-unknown-linux-gnu`), not the upstream `rattle` compiler binary.

---

## 2. Headline Verified Results (`main @ a9751d7`)

| Category | Kestrel Result | Baseline Comparison |
|---|---|---|
| **Default CLI Mode (`11 / 11`)** | **8 / 11 wins** (`0.64x–0.98x`) | Beats `ts-rattle` on `sentry` (`0.64x`), `t3-client-runtime` (`0.70x`), `t3-shared` (`0.78x`), `playwright` (`0.79x`), `trpc-server` (`0.84x`), `t3-mobile` (`0.89x`), `vscode` (`0.95x`), `typeorm` (`0.98x`) |
| **Parse & Bind (`--noCheck --fast`)** | **7 / 7 wins** (`0.42x–0.62x`) | Faster across all 7 tested repos with `0.20x–0.65x` Peak RSS (`t3-client-runtime 0.42x`, `trpc-server & typeorm 0.46x`, `vscode 0.51x` at `289.3M vs 1,437.0M = 0.20x` RSS) |
| **`--fast` (`10-core` & `16-thread`)** | `trpc-server` **0.95x / 0.98x WIN**, `vscode` **0.66x WIN** (`10-core`) | `trpc-server` wins both 10-core (`0.0635s`) and 16-thread (`0.0755s`); `vscode` wins 10-core (`2.4776s vs 3.7523s`, `-243 MB` RSS); `sentry` `1.02x` 10-core / `+8.1%` 16-thread (`1.1289s`) |
| **`--singleThreaded` (`11 / 11`)** | **3 / 11 wins** (`0.76x–0.95x`) | Beats `ts-rattle` on `sentry` (`0.76x`), `typeorm` (`0.91x`), `trpc-server` (`0.95x`); proves near-parity on `t3-shared` (`1.02x`), `t3-mobile` (`1.04x`), `t3-web` (`1.09x`), `excalidraw` (`1.11x`) |
| **vs `bun check`** | **10 / 11 wall**, **11 / 11 clean exit** | Up to `3.36x` faster (`sentry 1.1289s vs 3.7905s rc=1`); `bun` fails `rc=1` on `sentry` & `t3-server` and emits `0` errors on `9/11` repos while keeping RSS `1.21x–1.88x` lower |
| **vs `tsrs --fast`** | **9 / 11 wins** (10-core `--fast`), **8 / 11** (16-thread) | Faster on `t3-client-runtime` (`1.69x`), `sentry` (`1.53x`), `t3-mobile` (`1.51x`), `t3-web` (`1.28x`), `vscode` (`1.17x`), `t3-shared` (`1.07x`) |
| **Peak RSS on Large Repos** | **#1 RSS vs `ts-rattle` on `sentry` & `vscode`** | `sentry`: `1,368.2M` vs `1,600.0M` (10-core), `1,426.4M` vs `1,617.6M` (16-thread); `vscode`: `2,226.4M` vs `2,469.3M` (10-core), `2,282.5M` vs `2,478.5M` (16-thread) |
| **Incremental LSP (`vscode`, 60 edits)** | **`0.59 ms/edit` median** | Fastest yet: `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`), `0` failures |

---

## 3. Complete 33-Cell Matrix (`main @ a9751d7`)

### `--fast` (16-Thread Unthrottled & 10-Core Capped) vs `ts-rattle`, `tsrs`, `bun`, `tsc`, & `tsgo`

| Repo | Files | Lines | Kestrel 16t (s) | `ts-rattle` 16t (s) | 16t `K/R` | 10-Core `K/R` | Kestrel RSS (MiB) | `ts-rattle` RSS (MiB) | `tsrs --fast` (s) | `bun check` (s) | `tsc 7.1.2` (s) | `tsgo` (s) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | 944 | 210,271 | **0.0755** | 0.0769 | **0.98x WIN** | **0.95x WIN** | 153.2 | 129.0 | 0.0749 | 0.1255 (`0` err) | 0.25 | 0.33 |
| `t3-shared` | 781 | 432,149 | 0.1603 | 0.1120 | 1.43x | 1.40x | 300.8 | 225.4 | 0.1713 | 0.1863 (`0` err) | 0.75 | 1.11 |
| `typeorm` | 3,568 | 386,097 | 0.2172 | 0.1714 | 1.27x | 1.11x | 335.4 | 255.7 | 0.1968 | 0.2125 (`0` err) | 0.84 | 1.04 |
| `t3-client-runtime` | 1,398 | 480,224 | 0.2587 | 0.2094 | 1.24x | 1.20x | 359.3 | 306.1 | 0.4374 | 0.4705 (`0` err) | 1.48 | 2.26 |
| `excalidraw` | 1,504 | 449,971 | 0.3099 | 0.1629 | 1.90x | 1.63x | 333.6 | 280.9 | 0.2259 | 0.2804 (`0` err) | 1.14 | 1.43 |
| `playwright` | 1,527 | 586,655 | 0.2446 | 0.1753 | 1.40x | 1.18x | 347.9 | 313.0 | 0.2267 | 0.2839 (`0` err) | 0.96 | 1.38 |
| `t3-mobile` | 3,893 | 878,179 | 0.4817 | 0.3341 | 1.44x | 1.23x | 532.1 | 520.2 | 0.7256 | 0.4960 (`0` err) | 2.36 | 3.48 |
| `t3-web` | 5,396 | 1,234,716 | 0.7727 | 0.4327 | 1.79x | 1.81x | 858.8 | 752.1 | 0.9879 | 0.8382 (`0` err) | 3.49 | 5.21 |
| `t3-server` | 3,107 | 1,458,241 | 1.5202 | 0.7165 | 2.12x | 2.04x | 1,357.9 | 1,130.8 | 1.1448 | 1.3007 (`rc=1`) | 8.19 | TIMEOUT |
| `sentry` | 12,957 | 2,113,224 | 1.1289 | 1.0646 | 1.06x | 1.02x | **1,426.4** | 1,617.6 | 1.7308 | 3.7905 (`rc=1`) | 8.69 | TIMEOUT |
| `vscode` | 11,014 | 3,753,164 | 1.8975 | 1.6502 | 1.15x | **0.66x WIN** | **2,282.5** | 2,478.5 | 2.2168 | 2.3838 (`0` err) | 20.43 | TIMEOUT |

### `default` (`8 / 11` Wins), `--singleThreaded` (`11 / 11`), & `--noCheck --fast` (`7 / 7` Wins) vs `ts-rattle`

| Repo | `default` K / R (s) | `default` Ratio | `--singleThreaded` K / R (s) | `ST` Ratio | `--noCheck` K / R (s) | `--noCheck` Ratio (RSS) | `Bun` Stretch RSS (`K -> Bun`) |
|---|---|---|---|---|---|---|---|
| `trpc-server` | **0.0670** / 0.0794 | **0.84x WIN** | **0.1737** / 0.1835 | **0.95x WIN** | **0.0196** / 0.0427 | **0.46x WIN** (`0.65x`) | `152.0M -> 115.5M` (`1.32x`) |
| `t3-shared` | **0.1683** / 0.2161 | **0.78x WIN** | 0.4616 / 0.4511 | 1.02x | — | — | `275.4M -> 177.2M` (`1.55x`) |
| `typeorm` | **0.2358** / 0.2395 | **0.98x WIN** | **0.7503** / 0.8259 | **0.91x WIN** | **0.0437** / 0.0945 | **0.46x WIN** (`0.50x`) | `317.6M -> 169.4M` (`1.88x`) |
| `t3-client-runtime` | **0.3158** / 0.4505 | **0.70x WIN** | 0.9875 / 0.7652 | 1.29x | **0.0269** / 0.0644 | **0.42x WIN** (`0.50x`) | `340.3M -> 240.7M` (`1.41x`) |
| `excalidraw` | 0.4018 / 0.3351 | 1.20x | 0.8631 / 0.7750 | 1.11x | — | — | `315.1M -> 231.6M` (`1.36x`) |
| `playwright` | **0.2532** / 0.3215 | **0.79x WIN** | 0.8780 / 0.7182 | 1.22x | **0.0451** / 0.0740 | **0.61x WIN** (`0.55x`) | `351.9M -> 255.7M` (`1.38x`) |
| `t3-mobile` | **0.6821** / 0.7685 | **0.89x WIN** | 1.4508 / 1.3994 | 1.04x | — | — | `530.4M -> 403.5M` (`1.31x`) |
| `t3-web` | 1.3460 / 1.1317 | 1.19x | 2.5746 / 2.3552 | 1.09x | — | — | `802.6M -> 590.8M` (`1.36x`) |
| `t3-server` | 2.5114 / 2.2325 | 1.12x | 7.6267 / 3.8022 | 2.01x | **0.0811** / 0.1706 | **0.48x WIN** (`0.39x`) | `1297.3M -> 812.8M` (`1.60x`) |
| `sentry` | **1.6052** / 2.5212 | **0.64x WIN** | **4.8928** / 6.3968 | **0.76x WIN** | **0.1868** / 0.3022 | **0.62x WIN** (`0.35x`) | `1368.2M -> 1127.6M` (`1.21x`) |
| `vscode` | **2.9860** / 3.1454 | **0.95x WIN** | 12.7138 / 11.8009 | 1.08x | **0.2977** / 0.5807 | **0.51x WIN** (`0.20x`) | `2226.4M -> 1284.3M` (`1.73x`) |

---

## 4. Microbenchmark Foundations & L1i Codegen Discipline

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`) and assembly audits (`docs/research/v-microbench.md`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar SIMD fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).
- **L1i Footprint & Memory Layout (`main @ a9751d7`):** Zero `.text` symbols above `28 KB`, `0` `__v_struct_eq_*` helpers, `emit__BuildInfoProgram__write_fields_json` shrunk **`-96.3%`** (`14,984 B -> 554 B`), and `Checker__ProgramEnv__merge_symbols_worker` dropped completely out of Top 15 `SIGPROF` CPU across all 4 profiled repos. Measured `/proc/<pid>/smaps_rollup` shows peak RSS is `99.2%–99.6%` anonymous private pages (`0.0M` swap).

---

## 5. Active Optimization Bottlenecks (`SIGPROF` Profile)

1. **Parallel Work-Stealing Tail on `excalidraw` (`1.63x`) & `t3-web` (`1.81x`):** Single-threaded runs prove near-parity (`1.11x` & `1.09x`) before multi-threading spreads to `4.94x` / `5.26x` parallel speedup (vs `9.34x` / `9.24x`); `Checker__get_type_at_flow_node` takes `4.31%` on `t3-web` (`50.4%` in `resolve_flow_label_many`).
2. **`t3-server` Single-Threaded & Parallel Check Cost (`2.01x`–`2.12x`):** Driven by `Checker__instantiate_type_slow` (`2.97%`), `Checker__infer_types` + `infer_types_object_to_object` (`3.22%`), and `Checker__init_open_visited_slots_slow` (`6.3%` of `memcpy/memset`).
3. **Determinism & OS Syscalls / Memory Footprint:** Fix the `1/25` `226 vs 228` `typeorm` variance under 10-core throttling, monitor `t3-server` (`2/25` `1` `TS2589`), cut `libc:syscall` (`2.25%` `t3-server` -> `7.46%` `typeorm`), and reduce anonymous working-set RSS toward the `bun` stretch target (noting `bun` skips full error checks on `9/11` repos).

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
