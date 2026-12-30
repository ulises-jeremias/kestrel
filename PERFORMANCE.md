# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: `main @ fa825af` (`2026-12-30`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Profile-guided release binary (`main @ fa825af`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a strictly disjoint corpus of 7 open-source TypeScript repositories: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, 14 runs across `--fast` and `--singleThreaded`, `1.9 MB` profile data).
  - Profile-guided stripped binary: **`6,983,456 B`** (`7,276,872 B` unstripped; `.text = 6,763,051 B`, `.data = 211,872 B`, `.bss = 155,681 B`).
  - Plain ThinLTO + `jemalloc` stripped binary: **`6,164,256 B`** (`6,426,304 B` unstripped; `.text = 5,941,499 B`, `.data = 210,448 B`, `.bss = 155,649 B`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:4,dirty_decay_ms:10,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM (`7.0–7.7 GiB` available during benchmark runs).
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, with **1 warmup + 3 counterbalanced timed rounds** per cell measured via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - Side-by-side rivals measured at `fa825af`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build) and **`Bun 1.5.0`** (`default` mode). Historical reference figures for `tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, and `ts-rust 0.8.0` are shown on the website for context and were not re-run at `fa825af`.
  - **Note on `Bun 1.5.0` diagnostics:** `Bun 1.5.0` emits `0` errors (`rc=0`) on `9/11` repos and `1` error (`rc=1`) on `t3-server` and `sentry`. `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`main @ fa825af`)

| Mode | Wall Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall | Geomean `K/R` RSS | Notes |
|---|---:|---:|---:|---:|---|
| **`--fast --noCheck`** | **`11 / 11`** | **`11 / 11`** | **`0.517x`** | **`0.369x`** | All 11 repos (`0.442x–0.564x` wall, `0.183x–0.508x` RSS) |
| **`default`** | **`6 / 11`** | **`11 / 11`** | **`0.978x`** | **`0.764x`** | vs `Bun 1.5.0`: **`5 / 11` wall wins (`1.006x` geomean)**, `1 / 11` RSS win (`sentry` `1,119.1` vs `1,128.7 MiB`, `1.188x` geomean) |
| **`--fast`** | `1 / 11` | **`7 / 11`** | `1.332x` | **`0.946x`** | `sentry` **`0.986x` wall win** (`1.1042s` vs `1.1194s`, RSS `0.713x`); `vscode` RSS `1,698.6` vs `2,463.1 MiB` |
| **`--singleThreaded`** | `2 / 11` | `5 / 11` | `1.133x` | `1.026x` | `sentry` **`0.852x`**, `trpc-server` **`0.912x`** |
| **PGO vs Plain ThinLTO (`--fast`)** | **`11 / 11`** | `2 / 11` | **`0.933x`** | `1.006x` | `+3.0%` to `+9.2%` faster across all 11 repos at neutral RSS |

- **Incremental LSP (`vscode`, 60 live edits):** **`0.59 ms/edit` median** and **`+19.02 MiB`** total RSS growth (`0.3171 MiB/edit`, `0` failures).
- **Differential conformance (`oracle-500` vs `tsc 7.1.2`):** **`448 / 500` (`89.6%`, `52` differences, `0` crashes, `0` timeouts)**.

---

## 3. Full 11-Repo Benchmark Matrix (`main @ fa825af`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) |
|---|---:|---:|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0666` / `0.0632` (`1.054x`) | `0.0694` / `0.0705` (**`0.984x`**) | `0.1289s`, `115.9M`, `e=0` | `0.1485` / `0.1628` (**`0.912x`**) | `144.3` / `130.7` / `108.1` vs `124.7` / `133.0` / `105.0` | `0` / `0` / `0` |
| `t3-shared` | 781 | 432,149 | `0.1398` / `0.0958` (`1.459x`) | `0.1648` / `0.1935` (**`0.852x`**) | `0.1834s`, `177.9M`, `e=0` | `0.4136` / `0.3742` (`1.105x`) | `240.3` / `212.5` / `183.1` vs `214.4` / `250.5` / `182.6` | `102` / `102` / `102` |
| `typeorm` | 3,568 | 386,097 | `0.1977` / `0.1513` (`1.307x`) | `0.2665` / `0.2236` (`1.192x`) | `0.1996s`, `171.6M`, `e=0` | `0.7504` / `0.6972` (`1.076x`) | `264.0` / `237.6` / `224.5` vs `253.1` / `259.0` / `216.8` | `220` / `220` / `227` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2456` / `0.1824` (`1.346x`) | `0.3357` / `0.4210` (**`0.797x`**) | `0.4527s`, `241.7M`, `e=0` | `0.9582` / `0.7205` (`1.330x`) | `298.0` / `277.1` / `258.3` vs `309.0` / `440.4` / `260.6` | `1091` / `1092–1097` / `1090` |
| `excalidraw` | 1,504 | 449,971 | `0.2615` / `0.1538` (`1.700x`) | `0.4126` / `0.2950` (`1.399x`) | `0.2724s`, `233.6M`, `e=0` | `0.8016` / `0.7344` (`1.092x`) | `289.3` / `285.2` / `261.7` vs `287.3` / `316.4` / `240.7` | `653–656` / `659–664` / `669` |
| `playwright` | 1,527 | 586,655 | `0.1916` / `0.1612` (`1.189x`) | `0.2448` / `0.2809` (**`0.871x`**) | `0.2756s`, `256.7M`, `e=0` | `0.6971` / `0.6759` (`1.031x`) | `317.8` / `298.7` / `296.4` vs `321.3` / `361.7` / `266.9` | `378–382` / `381` / `383` |
| `t3-mobile` | 3,893 | 878,179 | `0.3699` / `0.2949` (`1.254x`) | `0.5711` / `0.7066` (**`0.808x`**) | `0.4923s`, `405.5M`, `e=0` | `1.4044` / `1.3266` (`1.059x`) | `476.1` / `453.1` / `430.4` vs `523.2` / `739.4` / `450.7` | `1164` / `1162` / `1162` |
| `t3-web` | 5,396 | 1,234,716 | `0.7562` / `0.4494` (`1.683x`) | `1.1887` / `1.0115` (`1.175x`) | `0.8132s`, `590.7M`, `e=0` | `2.3179` / `2.1452` (`1.081x`) | `698.0` / `685.0` / `649.8` vs `745.1` / `984.2` / `652.7` | `2050–2059` / `2040–2055` / `2055` |
| `t3-server` | 3,107 | 1,458,241 | `1.3349` / `0.7331` (`1.821x`) | `2.1151` / `1.9343` (`1.093x`) | `1.2801s`, `808.2M`, `e=1` | `7.1501` / `3.5140` (`2.035x`) | `1116.9` / `1075.2` / `1181.2` vs `1122.5` / `1410.0` / `951.4` | `3854` / `3854` / `3854` |
| `sentry` | 12,957 | 2,113,224 | `1.1042` / `1.1194` (**`0.986x`**) | `1.6158` / `2.3311` (**`0.693x`**) | `3.6945s`, `1128.7M`, `e=1` | `5.0343` / `5.9078` (**`0.852x`**) | `1142.8` / `1119.1` / `1224.8` vs `1603.4` / `1701.8` / `1370.7` | `6993–7006` / `6990–7009` / `7036` |
| `vscode` | 11,014 | 3,753,164 | `2.0908` / `1.8522` (`1.129x`) | `3.1987` / `2.8597` (`1.119x`) | `2.3724s`, `1299.4M`, `e=0` | `11.3156` / `9.2655` (`1.221x`) | `1698.6` / `1662.3` / `2172.0` vs `2463.1` / `2449.6` / `2206.4` | `8349–8377` / `8407–8435` / `8461` |

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS |
|---|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0187` | `0.0365` | **`0.513x`** | `51.2` | `104.5` | **`0.490x`** |
| `t3-shared` | `0.0200` | `0.0375` | **`0.533x`** | `61.7` | `121.5` | **`0.508x`** |
| `typeorm` | `0.0443` | `0.0864` | **`0.512x`** | `83.2` | `180.4` | **`0.461x`** |
| `t3-client-runtime` | `0.0227` | `0.0472` | **`0.482x`** | `63.0` | `148.1` | **`0.426x`** |
| `excalidraw` | `0.0282` | `0.0501` | **`0.564x`** | `66.2` | `164.7` | **`0.402x`** |
| `playwright` | `0.0316` | `0.0609` | **`0.520x`** | `91.3` | `189.5` | **`0.482x`** |
| `t3-mobile` | `0.0576` | `0.1025` | **`0.562x`** | `103.7` | `288.3` | **`0.360x`** |
| `t3-web` | `0.0733` | `0.1488` | **`0.493x`** | `126.5` | `420.2` | **`0.301x`** |
| `t3-server` | `0.0788` | `0.1516` | **`0.520x`** | `139.6` | `473.7` | **`0.295x`** |
| `sentry` | `0.1443` | `0.2571` | **`0.561x`** | `230.1` | `738.4` | **`0.312x`** |
| `vscode` | `0.2042` | `0.4623` | **`0.442x`** | `263.4` | `1,439.0` | **`0.183x`** |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `58.6K` / `72.4K` | `106.6K` / `244.8K` | `0.014+0.006` vs `0.022` | `0.031` / `0.035` | `13,079` / `1,004` | `0.922x` (`+7.8%`) |
| `t3-shared` | `251.9K` / `195.3K` | `774.9K` / `797.4K` | `0.018+0.008` vs `0.030` | `0.091` / `0.062` | `24,171` / `1,065` | `0.970x` (`+3.0%`) |
| `typeorm` | `256.1K` / `176.0K` | `386.2K` / `313.0K` | `0.028+0.018` vs `0.051` | `0.112` / `0.093` | `28,122` / `1,174` | `0.918x` (`+8.2%`) |
| `t3-client-runtime` | `383.2K` / `326.9K` | `895.7K` / `2.83M` | `0.021+0.010` vs `0.039` | `0.196` / `0.143` | `33,515` / `1,135` | `0.908x` (`+9.2%`) |
| `excalidraw` | `174.4K` / `213.1K` | `136.7K` / `539.9K` | `0.027+0.013` vs `0.042` | `0.201` / `0.100` | `23,115` / `1,117` | `0.924x` (`+7.6%`) |
| `playwright` | `247.6K` / `359.0K` | `299.9K` / `605.8K` | `0.032+0.015` vs `0.049` | `0.112` / `0.097` | `26,266` / `1,198` | `0.944x` (`+5.6%`) |
| `t3-mobile` | `503.3K` / `535.5K` | `1.13M` / `3.25M` | `0.053+0.026` vs `0.093` | `0.228` / `0.212` | `44,275` / `1,319` | `0.943x` (`+5.7%`) |
| `t3-web` | `762.4K` / `745.6K` | `1.30M` / `4.40M` | `0.078+0.039` vs `0.132` | `0.597` / `0.306` | `36,887` / `13,023` | `0.909x` (`+9.1%`) |
| `t3-server` | `2.14M` / `1.42M` | `4.01M` / `10.16M` | `0.090+0.048` vs `0.140` | `1.092` / `0.581` | `148,757` / `115,355` | `0.937x` (`+6.3%`) |
| `sentry` | `1.26M` / `1.91M` | `1.34M` / `5.90M` | `0.165+0.092` vs `0.235` | `0.731` / `0.877` | `165,326` / `233,984` | `0.951x` (`+4.9%`) |
| `vscode` | `2.13M` / `2.88M` | `1.57M` / `3.66M` | `0.372+0.224` vs `0.425` | `1.272` / `1.207` | `323,998` / `377,875` | `0.935x` (`+6.5%`) |

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `fa825af` identify these concrete targets:

1. **`t3code` Effect `ServiceMap.Key` & `excalidraw` `TS2345` errors:** `t3-shared` (`102`), `t3-client-runtime` (`1,091`), `t3-mobile` (`1,164`), `t3-web` (`2,059`), and `t3-server` (`3,854`) emit `TS2345` errors on Effect `Key<...>` class-static assignability; `excalidraw` emits `653–669` errors (`TS2345: 212`, `TS2339: 140`, `TS2322: 100`).
2. **Parallel `--fast` wall gaps (`t3-server` `1.821x`, `excalidraw` `1.700x`, `t3-web` `1.683x`, `t3-shared` `1.459x`):** `FastSharedPairCache__insert_or_get_slow` + `put_hashed_slow` take `8.65%` on `t3-shared`, `5.84%` on `excalidraw`, `2.81%` on `t3-web`, and `1.53%` on `t3-server`; `Checker__get_type_at_flow_node` takes `3.89%` on `t3-web`; `Checker__instantiate_type_slow` takes `2.58%` on `t3-server`.
3. **Training reserve exhaustion & parallel error variance:** `zod --fast` hit `FlatSlab virtual reserve exhausted (67109560 > 67108864)` in `src/checker/type_store.v:581` during profile training. Parallel runs also exhibit small error-count variance on `sentry` (`6,990–7,009`), `vscode` (`8,349–8,435`), `t3-web` (`2,040–2,059`), `t3-client-runtime` (`1,092–1,097`), `excalidraw` (`653–664`), and `playwright` (`378–382`).
4. **Code-size balance under PGO:** Even though profile-guided optimization beats plain ThinLTO on `11/11` repos (`0.933x`), `fast_worker_loop` grew to `182.7 KB` and `resolve_sig_inferred_targs` to `48.8 KB` (`.text +13.8%` vs plain ThinLTO), making inlining caps worth revisiting.
5. **OS syscalls & allocator overhead:** `libc:[internal]` and `libc:syscall` account for `6.6%–11.0%` of sampled CPU across the 4 profiled repos (`process_single_file_job`, `ShardedDirCache__scan_and_lookup_kind`, and `jemalloc` internal paths).

---

## 6. Reproducing Benchmarks

```bash
# 1. Build release binary (requires V 0.5.3 f6e6698+, clang, jemalloc)
v -prod -cc clang -no-prod-options -no-bounds-checking -gc none \
  -d use_jemalloc -cflags "-O3 -flto=thin" -ldflags "-Wl,-plugin-opt,jobs=2 -ljemalloc" \
  -o build/kestrel src/

# 2. Validate staged benchmark workspaces (11 repositories)
python3 bench/suite/run.py --dry-run
python3 bench/suite/others.py --dry-run

# 3. Calibrate host noise (A/A) and run counterbalanced rounds
python3 bench/suite/run.py --aa --runs 12
python3 bench/suite/run.py kestrel=build/kestrel --runs 24 --modes default,fast,single
python3 bench/suite/others.py kestrel=build/kestrel kestrel-fast=build/kestrel,--fast --runs 24

# 4. Run pure-V microbenchmarks and LSP editor smoke test
v test bench/micro/
python3 tools/verify/server.py build/kestrel --mode editor --edits 60
```
