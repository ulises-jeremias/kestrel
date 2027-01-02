# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.17-preview.1`** (`main @ 5f3b7f3`, `2027-01-02`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`5f3b7f3`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a disjoint corpus of 7 separate repositories: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, all 14 profile runs clean across `--fast` and `--singleThreaded`, `0` panics, `2,125,368 B` profile data covering `7,596` functions, `149,061` blocks, and `2.93B` total count vs `2.92B` in `bec767c`).
  - Profile-guided stripped binary (`5f3b7f3`): **`7,823,168 B`** (`8,134,680 B` unstripped; `.text = 6,562,659 B`, `.data = 520 B`, `.bss = 154,448 B`, `sha256: ebddf71b8376f3b5a61bf173277c3da2fbb26e72ce7b6daeecf99e87394fafd8`).
  - Standard ThinLTO + `jemalloc` stripped binary (`5f3b7f3`): **`6,590,272 B`** (`6,875,024 B` unstripped; `.text = 5,359,715 B`, `.data = 520 B`, `.bss = 154,448 B`; PGO `.text` delta `+1,202,944 B`, `+22.4%`).
  - Key PGO symbol sizes (`bec767c -> 5f3b7f3`): `checker__fast_worker_loop` `5,166 B` (`4,911 B` standard ThinLTO, vs `4,912 B`); `checker__Checker__resolve_sig_inferred_targs` `6,056 B` (`2,662 B` standard); `checker__Checker__collect_unused_refs_in_node` `11,497 B` (`3,269 B` standard); `checker__Checker__check_unused_in_node` **`0 B`** (fused); `checker__Checker__check_unused_identifiers_in_file` `1,930 B` (`1,844 B` standard); `checker__append_mapper_pairs` **`702 B`** (`740 B` standard, vs `804 B`); `checker__FastSharedPairCache__insert_or_get_slow` `378 B` (`331 B` standard, vs `364 B`); `checker__wim_build_key` `373 B` (`381 B` standard); `checker__Checker__get_property_of_type_ex_depth` `1,020 B` (`914 B` standard); `checker__Checker__resolve_symbol_with_meaning_nonshared` `1,198 B` (`1,730 B` standard); `checker__Checker__get_type_at_flow_node_walk` `5,880 B` (`4,061 B` standard, vs `5,420 B`); `checker__Checker__check_expression_worker` `439 B` (`389 B` standard); `parser__Parser__parse_primary_expression` `16,914 B` (`265 B` standard); `checker__Checker__infer_types_memo_try` **`1,281 B`** (`1,081 B` standard, vs `1,491 B`); `checker__Checker__infer_from_signature_lazy_params_slow` `13,065 B` (`2,664 B` standard); `checker__Checker__get_call_signatures_of_type` `1,600 B` (`1,778 B` standard); `checker__TypeStore__publish_single_call_sig_member_fresh` `814 B` (`272 B` standard); `checker__Checker__union_cmp_struct_top` `738 B` (`733 B` standard); `checker__Checker__infer_types_dispatch` `6,479 B` (`939 B` standard, vs `6,570 B`); `program__read_os_source_fast_buf_opt` `999 B` (`991 B` standard). Top `.text` symbols: `checker__Checker__check_function_expression` (`33,471 B`), `checker__Checker__check_object_literal_ex` (`28,407 B`), `checker__Checker__narrow_type_by_value_equality` (`28,158 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.2139s`** (`1,385` errors, down from `0.5313s`/`1,395` at `bec767c`); `zod --singleThreaded` finished in **`1.3718s`** (`1,389` errors, vs `1.3674s`/`1,457`).
  - `async_unmap` verification (`CLONE_VM` async exit unmapper): `0` zombies across all 4 checks (`effect --fast`, `effect --singleThreaded`, and `zod --singleThreaded` match deterministically; `zod --fast` shows pre-existing parallel diagnostic nondeterminism `1,383` vs `1,384`, `rc=2/2`, `stderr=0 B`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`). Queries `opt.narenas` rather than `arenas.narenas` to avoid stranding arena pinning.
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--noCheck --fast`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `cpu_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at **`load1` range `0.96..7.23`, med `2.43`** (`4.2 -> 5.0 GiB` available RAM), extra checks (`--noCheck`, PGO vs standard `-prod`) at `load 2.09 -> 2.66` (`5.0 -> 5.1 GiB` available), and direct head-to-head vs `v0.7.16-preview.1` (`bec767c`) at `load 2.66 -> 1.57` (`5.1 -> 5.0 GiB` available). One spiked cell was rerun once (initial raw rounds preserved):
    - `vscode` `--fast`: spread `K=9.4% R=39.0%`; initial K=`[2.228, 2.4454, 2.3165]`s, R=`[2.9103, 2.087, 2.1091]`s, `load1=[3.8, 4.3, 4.84]` / `[3.26, 3.8, 4.3]` (rerun `2.4625s` vs `2.2181s`, `1.110x`, `load1` med `5.98`). Direct head-to-head vs `v0.7.16-preview.1` on `vscode --fast` (`load1 3.41`) improved **`-11.20%` wall / `-5.61%` CPU** (`1.7531s` vs `1.9742s`).
  - Side-by-side rivals measured at `5f3b7f3`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`5f3b7f3`)

| Mode | Wall Wins vs `ts-rattle` (`bec767c -> 5f3b7f3`) | CPU Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`bec767c -> 5f3b7f3`) | Geomean `K/R` CPU | Geomean `K/R` RSS (`bec767c -> 5f3b7f3`) | Notes |
|---|---:|---:|---:|---:|---:|---:|---|
| **`default`** | **`7/11 -> 8/11`** | **`10/11`** | **`9/11`** | `0.9495x ->` **`0.8861x`** | **`0.7531x`** | `0.8022x -> 0.8035x` | vs `Bun 1.5.0`: `6/11` wall (`0.8261x`), **`11/11` CPU (`0.4303x`)**, `0/11` RSS (`1.2493x`); vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.2862x`, `3.49x` faster), `8/8` CPU (`0.2105x`), `8/8` RSS (`0.4897x`)** |
| **`--fast`** | **`2/11 -> 4/11`** | **`8/11`** | **`5/11`** | `1.2226x ->` **`1.1296x`** | **`0.8854x`** | `0.9879x -> 0.9914x` | Wins: **`trpc-server` (`0.886x`)**, **`typeorm` (`0.983x`)**, **`playwright` (`0.986x`)**, **`sentry` (`0.804x`)** |
| **`--singleThreaded`** | **`9/11 -> 8/11`** | **`8/11 -> 9/11`** | **`7/11 -> 8/11`** | `0.9565x ->` **`0.9496x`** | **`0.9527x`** | `0.9472x ->` **`0.9397x`** | Wins: **`sentry` (`0.742x`)**, **`playwright` (`0.841x`)**, **`trpc-server` (`0.854x`)**, **`typeorm` (`0.866x`)**, **`excalidraw` (`0.923x`)**, **`t3-mobile` (`0.926x`)**, **`vscode` (`0.945x`)**, **`t3-shared` (`0.970x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3486x`, `2.87x` faster), `8/8` CPU (`0.2765x`), `8/8` RSS (`0.5564x`)** |
| **`--noCheck --fast`** | **`11/11`** | **`11/11`** | **`11/11`** | `0.5151x -> 0.5224x` (`1.91x` faster) | **`0.4176x`** | `0.4129x -> 0.4205x` (`2.38x` less RAM) | All 11 repos (`0.413x-0.565x` wall, `0.189x-0.648x` RSS) |
| **PGO vs Standard ThinLTO (`--fast`)** | **`11/11`** | — | — | `0.9078x -> 0.9212x` | — | `1.0049x -> 1.0049x` | All **`11/11`** faster (`+2.50%` to `+12.67%`) |

- **500-case conformance suite (normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** matching `ts-rust` (TypeScript 7.2-dev); **`488 / 500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** matching `tsc 7.1.2`.
- **`t3-web` parallel `TS2859`:** Resolved — **`0/38` recorded parallel runs** (`0/6` main matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.16-preview.1`; `0/47` including `--singleThreaded`). `sentry` holds `TS2859=41` parity across all 3 modes.
- **`ASan+UBSan` (no `jemalloc`):** **`9 / 9` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`0.79s`), `excalidraw --singleThreaded` (`12.12s`), `excalidraw --fast` (`3.33s`), `t3-web --fast` (`9.64s`), `t3-server --fast` (`26.48s`), `sentry --fast` (`14.10s`), `vscode --fast` (`26.57s`), `typeUsedAsValueError.ts --strict false` (`0.20s`), and `zod --fast` (`4.83s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `5f3b7f3`).

---

## 3. Full 11-Repo Benchmark Matrix (`5f3b7f3`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0597`/`0.0674` (**`0.886x`**) | `0.0637`/`0.0679` (**`0.938x`**) | `0.1263s`, `115.3M`, `e=0` | `0.1817s`/`178.6M` / `0.3633s`/`156.9M` | `0.1357`/`0.1589` (**`0.854x`**) | `169.9`/`148.8`/`108.6` vs `129.2`/`133.0`/`105.3` | `0` / `0` / `0` | `0.96`/`0.96`/`1.04` |
| `t3-shared` | 781 | 432,149 | `0.1255`/`0.1030` (`1.218x`) | `0.1434`/`0.1926` (**`0.745x`**) | `0.2069s`, `176.6M`, `e=0` | `0.6316s`/`396.6M` / `1.0724s`/`304.9M` | `0.3690`/`0.3805` (**`0.970x`**) | `251.6`/`228.4`/`170.2` vs `215.0`/`250.7`/`182.8` | `9` / `9` / `9` | `1.04`/`1.04`/`1.10` |
| `typeorm` | 3,568 | 386,097 | `0.1736`/`0.1767` (**`0.983x`**) | `0.2202`/`0.2217` (**`0.993x`**) | `0.2437s`, `170.6M`, `e=0` | `0.6968s`/`459.4M` / `1.7428s`/`368.9M` | `0.5990`/`0.6915` (**`0.866x`**) | `306.6`/`276.3`/`214.8` vs `251.7`/`257.3`/`217.0` | `188` / `188` / `195` | `1.10`/`1.09`/`1.74` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2273`/`0.1941` (`1.171x`) | `0.2680`/`0.4190` (**`0.640x`**) | `0.4897s`, `239.4M`, `e=0` | `1.3706s`/`776.5M` / `1.9524s`/`467.7M` | `0.7482`/`0.7116` (`1.051x`) | `303.3`/`278.9`/`227.2` vs `299.6`/`437.4`/`260.8` | `632` / `632` / `632` | `1.62`/`1.81`/`1.97` |
| `excalidraw` | 1,504 | 449,971 | `0.2494`/`0.1746` (`1.428x`) | `0.3589`/`0.2993` (`1.199x`) | `0.3105s`, `231.8M`, `e=0` | `0.9808s`/`649.4M` / `2.0578s`/`479.9M` | `0.6792`/`0.7361` (**`0.923x`**) | `319.8`/`301.0`/`248.3` vs `289.5`/`318.5`/`241.1` | `453-455` / `452-457` / `468` | `1.89`/`2.38`/`2.69` |
| `playwright` | 1,527 | 586,655 | `0.1839`/`0.1866` (**`0.986x`**) | `0.2334`/`0.2770` (**`0.843x`**) | `0.3118s`, `256.8M`, `e=0` | `0.8475s`/`619.7M` / `1.7614s`/`471.7M` | `0.5775`/`0.6864` (**`0.841x`**) | `349.1`/`328.1`/`282.4` vs `321.4`/`356.9`/`267.0` | `349-351` / `349-353` / `351` | `2.43`/`2.39`/`2.84` |
| `t3-mobile` | 3,893 | 878,179 | `0.4388`/`0.3427` (`1.280x`) | `0.5736`/`0.7234` (**`0.793x`**) | `0.5288s`, `407.1M`, `e=0` | `2.2510s`/`1,399.1M` / `3.6602s`/`806.9M` | `1.2393`/`1.3384` (**`0.926x`**) | `490.5`/`472.5`/`421.5` vs `510.6`/`740.6`/`448.0` | `943` / `943` / `943` | `3.28`/`3.17`/`2.73` |
| `t3-web` | 5,396 | 1,234,716 | `0.6490`/`0.5289` (`1.227x`) | `1.2433`/`1.0446` (`1.190x`) | `0.8671s`, `589.3M`, `e=0` | `3.4911s`/`1,755.7M` / `6.2619s`/`1,159.4M` | `2.2000`/`2.1920` (`1.004x`) | `670.7`/`675.6`/`602.3` vs `739.1`/`978.6`/`651.9` | `1,756-1,758` / `1,756-1,757` / `1,760` | `2.23`/`2.85`/`2.59` |
| `t3-server` | 3,107 | 1,458,241 | `1.3422`/`0.8614` (`1.558x`) | `1.9278`/`1.9588` (**`0.984x`**) | `1.3849s`, `800.1M`, `e=1` | *(>2500M cap)* | `5.3812`/`3.6250` (`1.484x`) | `992.1`/`983.7`/`905.0` vs `1,112.5`/`1,407.8`/`950.8` | `1,392-1,397` / `1,398` / `1,399` | `2.28`/`3.88`/`2.97` |
| `sentry` | 12,957 | 2,113,224 | `1.0391`/`1.2922` (**`0.804x`**) | `1.4461`/`2.3529` (**`0.615x`**) | `4.2193s`, `1,123.8M`, `e=1` | *(>2500M cap)* | `4.5430`/`6.1229` (**`0.742x`**) | `1,171.8`/`1,150.8`/`1,111.4` vs `1,600.3`/`1,695.1`/`1,369.7` | `6,367-6,370` / `6,366-6,370` / `6,384` | `2.92`/`4.55`/`3.57` |
| `vscode` | 11,014 | 3,753,164 | `2.4625`/`2.2181` (`1.110x`*) | `3.1870`/`3.0836` (`1.034x`) | `2.8915s`, `1,298.1M`, `e=0` | *(>2500M cap)* | `8.9952`/`9.5242` (**`0.945x`**) | `1,733.0`/`1,716.1`/`1,838.2` vs `2,469.9`/`2,413.7`/`2,206.4` | `8,166-8,167` / `8,164-8,175` / `8,153` | `5.98`/`6.95`/`3.97` |

*\*`vscode --fast` was rerun once after an initial variance spike (`K=9.4% R=39.0%`; initial `2.3165s` vs `2.1091s`, `1.098x`; rerun `2.4625s` vs `2.2181s`, `1.110x`, `load1` med `5.98`). Direct head-to-head vs `v0.7.16-preview.1` improved `-11.20%` wall / `-5.61%` CPU (`1.7531s` vs `1.9742s`, `load1 3.41`).*

### Direct Head-to-Head: `v0.7.17-preview.1` (`5f3b7f3`) vs `v0.7.16-preview.1` (`bec767c`, 6 counterbalanced rounds per cell)

**Summary (15 core cells):** **`15/15` wall wins (`0.9304x`)**, **`15/15` CPU wins (`0.9306x`)**, **`11/15` RSS wins**. By mode: `--fast` **`5/5` wall (`0.8937x`, `-10.63%`)**, **`5/5` CPU (`0.8958x`)**, `3/5` RSS; `default` **`5/5` wall (`0.9292x`, `-7.08%`)**, **`5/5` CPU (`0.9220x`)**, **`5/5` RSS**; `--singleThreaded` **`5/5` wall (`0.9699x`, `-3.01%`)**, **`5/5` CPU (`0.9759x`)**, `3/5` RSS.

| Repo | Mode | `5f3b7f3` Wall / `bec767c` Wall (Δ%) | `5f3b7f3` CPU / `bec767c` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `TS2859` (`5f3`/`bec`) | `load1` med (`5f3`/`bec`) |
|---|---|---:|---:|---:|---:|---|---|
| `t3-server` | `fast` | `1.3545` / `1.5311` (**`-11.53%`**) | `10.1256` / `11.9390` (**`-15.19%`**) | `988.8` / `986.0` (`+2.8`) | `1,397` / `1,413` (`-16`) | `0/6` / `0/6` | `3.69` / `3.42` |
| `t3-server` | `default` | `1.9333` / `2.1597` (**`-10.48%`**) | `7.4938` / `8.3860` (**`-10.64%`**) | `983.1` / `993.5` (`-10.4`) | `1,398` / `1,414` (`-16`) | `0/6` / `0/6` | `4.09` / `4.22` |
| `t3-server` | `single` | `5.4209` / `5.7709` (**`-6.06%`**) | `5.4841` / `5.8125` (**`-5.65%`**) | `904.0` / `917.2` (`-13.2`) | `1,399` / `1,415` (`-16`) | `0/6` / `0/6` | `2.56` / `2.56` |
| `t3-web` | `fast` | `0.6466` / `0.7510` (**`-13.90%`**) | `3.7218` / `4.6454` (**`-19.88%`**) | `668.3` / `678.8` (`-10.5`) | `1,759` / `1,759` (`+0`) | `0/6` / `0/6` | `2.24` / `2.24` |
| `t3-web` | `default` | `1.2385` / `1.3417` (**`-7.69%`**) | `3.4849` / `4.2422` (**`-17.85%`**) | `666.6` / `688.1` (`-21.5`) | `1,759` / `1,759` (`+0`) | `0/6` / `0/6` | `3.03` / `2.94` |
| `t3-web` | `single` | `2.2427` / `2.2902` (`-2.07%`) | `2.2962` / `2.3248` (`-1.23%`) | `583.9` / `582.5` (`+1.4`) | `1,760` / `1,760` (`+0`) | `0/6` / `0/6` | `2.34` / `2.33` |
| `excalidraw` | `fast` | `0.2468` / `0.2677` (**`-7.81%`**) | `1.2864` / `1.3741` (**`-6.38%`**) | `318.8` / `317.2` (`+1.6`) | `453` / `453` (`+0`) | `0/6` / `0/6` | `2.12` / `2.12` |
| `excalidraw` | `default` | `0.3534` / `0.3684` (`-4.07%`) | `1.0039` / `1.0508` (`-4.46%`) | `302.9` / `305.4` (`-2.5`) | `456` / `461` (`-5`) | `0/6` / `0/6` | `2.75` / `2.75` |
| `excalidraw` | `single` | `0.6700` / `0.6813` (`-1.66%`) | `0.6895` / `0.6976` (`-1.16%`) | `248.2` / `247.2` (`+1.0`) | `468` / `468` (`+0`) | `0/6` / `0/6` | `2.54` / `2.48` |
| `sentry` | `fast` | `1.0482` / `1.1467` (**`-8.59%`**) | `8.8246` / `9.1886` (`-3.96%`) | `1,166.8` / `1,169.7` (`-2.9`) | `6,369` / `6,371` (`-2`) | `41/6` / `41/6` | `2.54` / `2.36` |
| `sentry` | `default` | `1.4464` / `1.5492` (**`-6.64%`**) | `6.2629` / `6.4308` (`-2.61%`) | `1,146.8` / `1,166.8` (`-20.0`) | `6,369` / `6,377` (`-8`) | `41/6` / `41/6` | `2.81` / `2.77` |
| `sentry` | `single` | `4.5805` / `4.7284` (`-3.13%`) | `4.7047` / `4.8244` (`-2.48%`) | `1,106.4` / `1,132.5` (`-26.1`) | `6,384` / `6,393` (`-9`) | `41/6` / `41/6` | `2.05` / `2.04` |
| `vscode` | `fast` | `1.7531` / `1.9742` (**`-11.20%`**) | `16.0670` / `17.0213` (**`-5.61%`**) | `1,729.3` / `1,742.5` (`-13.2`) | `8,165` / `8,195` (`-30`) | `0/6` / `0/6` | `3.41` / `3.52` |
| `vscode` | `default` | `2.7603` / `2.9491` (**`-6.40%`**) | `12.4418` / `12.7547` (`-2.45%`) | `1,714.3` / `1,738.5` (`-24.2`) | `8,161` / `8,198` (`-37`) | `0/6` / `0/6` | `4.71` / `4.65` |
| `vscode` | `single` | `9.0776` / `9.2681` (`-2.06%`) | `9.2718` / `9.4107` (`-1.48%`) | `1,837.6` / `1,854.8` (`-17.2`) | `8,153` / `8,183` (`-30`) | `0/6` / `0/6` | `2.40` / `2.58` |

### `--noCheck --fast` Parse & Bind (`11 / 11` Wall, CPU & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` CPU (s) | `R` CPU (s) | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0180` | `0.0331` | **`0.544x`** | `0.0954` | `0.2546` | `66.5` | `102.6` | **`0.648x`** | `2.09` |
| `t3-shared` | `0.0198` | `0.0356` | **`0.556x`** | `0.1201` | `0.3067` | `73.7` | `122.0` | **`0.604x`** | `2.09` |
| `typeorm` | `0.0365` | `0.0883` | **`0.413x`** | `0.2326` | `0.5997` | `89.2` | `180.9` | **`0.493x`** | `2.09` |
| `t3-client-runtime` | `0.0234` | `0.0451` | **`0.519x`** | `0.1443` | `0.3777` | `69.2` | `150.3` | **`0.460x`** | `2.09` |
| `excalidraw` | `0.0260` | `0.0493` | **`0.527x`** | `0.1701` | `0.4226` | `80.0` | `164.0` | **`0.488x`** | `2.09` |
| `playwright` | `0.0315` | `0.0582` | **`0.541x`** | `0.2201` | `0.4910` | `97.8` | `190.2` | **`0.514x`** | `2.09` |
| `t3-mobile` | `0.0554` | `0.1016` | **`0.545x`** | `0.3722` | `0.9121` | `118.6` | `275.9` | **`0.430x`** | `2.09` |
| `t3-web` | `0.0715` | `0.1340` | **`0.534x`** | `0.5528` | `1.2172` | `140.2` | `404.7` | **`0.346x`** | `2.09` |
| `t3-server` | `0.0748` | `0.1432` | **`0.522x`** | `0.5691` | `1.3039` | `157.0` | `459.3` | **`0.342x`** | `2.81` |
| `sentry` | `0.1324` | `0.2343` | **`0.565x`** | `1.0532` | `2.1999` | `245.8` | `724.7` | **`0.339x`** | `2.81` |
| `vscode` | `0.2032` | `0.4089` | **`0.497x`** | `1.7453` | `3.9414` | `271.7` | `1,439.3` | **`0.189x`** | `3.38` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Standard (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `48.1K` / `73.0K` | `87.8K` / `245.6K` | `0.013+0.005` vs `0.024` | `0.033` / `0.032` | `14,131` / `906` | **`0.975x`** (`+2.50%`, `l1=3.38`) |
| `t3-shared` | `193.0K` / `191.0K` | `571.8K` / `779.7K` | `0.018+0.008` vs `0.029` | `0.093` / `0.063` | `22,616` / `932` | **`0.918x`** (`+8.16%`, `l1=3.38`) |
| `typeorm` | `225.1K` / `175.8K` | `355.4K` / `313.8K` | `0.025+0.016` vs `0.050` | **`0.100`** / `0.116` | `29,962` / `1,045` | **`0.937x`** (`+6.30%`, `l1=3.38`) |
| `t3-client-runtime` | `309.3K` / `326.4K` | `711.2K` / `2.88M` | `0.020+0.010` vs `0.039` | `0.164` / `0.153` | `32,326` / `2,895` | **`0.920x`** (`+7.98%`, `l1=3.91`) |
| `excalidraw` | `162.8K` / `210.9K` | `156.5K` / `539.2K` | `0.025+0.012` vs `0.044` | `0.191` / `0.132` | `25,549` / `1,001` | **`0.914x`** (`+8.61%`, `l1=3.91`) |
| `playwright` | `223.8K` / `351.4K` | `289.6K` / `589.4K` | `0.031+0.016` vs `0.053` | **`0.123`** / `0.130` | `26,042` / `1,102` | **`0.936x`** (`+6.43%`, `l1=4.40`) |
| `t3-mobile` | `433.7K` / `538.7K` | `875.9K` / `3.30M` | `0.051+0.025` vs `0.094` | `0.329` / `0.238` | `44,254` / `56,200` | **`0.900x`** (`+9.97%`, `l1=4.40`) |
| `t3-web` | `618.8K` / `742.8K` | `1.02M` / `4.33M` | `0.075+0.040` vs `0.130` | `0.482` / `0.420` | `99,327` / `115,399` | **`0.902x`** (`+9.80%`, `l1=4.53`) |
| `t3-server` | `1.59M` / `1.41M` | `2.90M` / `10.12M` | `0.086+0.049` vs `0.139` | `1.259` / `0.777` | `196,793` / `197,641` | **`0.944x`** (`+5.60%`, `l1=4.73`) |
| `sentry` | `1.10M` / `1.91M` | `1.19M` / `5.85M` | `0.139+0.083` vs `0.210` | **`0.724`** / `1.086` | `244,615` / `336,707` | **`0.917x`** (`+8.27%`, `l1=5.28`) |
| `vscode` | `2.01M` / `2.88M` | `1.50M` / `3.66M` | `0.261+0.170` vs `0.389` | **`1.245`** / `1.735` | `442,375` / `561,412` | **`0.873x`** (`+12.67%`, `l1=6.01`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `bec767c`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `sig_inst` (`cnt`/`cap`, LF%) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `988.7` | `864.3` (`-2.10`) | `224.80` (`+1.93`) | `1,586,703`/`50.00` | `762,639`/`23.00` (`+2.50`) | `8,883`/`65,536` (`13.6%`) | `42,798`/`262,144` (`16.3%`) | `282,311`/`524,288` (`53.9%`) | `7.60` |
| `t3-server_default` | `958.6` | `874.6` (`-66.10`) | `220.74` (`+4.62`) | `1,569,295`/`48.00` | `757,407`/`23.00` (`+2.50`) | `9,812`/`65,536` (`15.0%`) | `56,577`/`262,144` (`21.6%`) | `274,531`/`524,288` (`52.4%`) | `7.79` |
| `t3-web_fast` | `657.4` | `620.1` (`-20.20`) | `93.13` (`-2.81`) | `618,255`/`20.00` | `261,583`/`7.00` (`+0.00`) | `3,538`/`32,768` (`10.8%`) | `34,485`/`262,144` (`13.2%`) | `118,101`/`524,288` (`22.5%`) | `7.24` |
| `t3-web_default` | `656.0` | `632.7` (`-36.10`) | `95.44` (`-9.08`) | `634,639`/`20.00` | `260,543`/`7.00` (`+0.00`) | `4,210`/`32,768` (`12.8%`) | `85,920`/`262,144` (`32.8%`) | `116,765`/`524,288` (`22.3%`) | `7.24` |
| `excalidraw_fast` | `311.1` | `267.6` (`+6.30`) | `26.38` (`-0.57`) | `161,807`/`5.00` | `42,639`/`1.50` (`+0.00`) | `1,348`/`32,768` (`4.1%`) | `5,142`/`262,144` (`2.0%`) | `22,802`/`131,072` (`17.4%`) | `6.90` |
| `excalidraw_default` | `300.0` | `278.6` (`-6.00`) | `26.32` (`+0.56`) | `160,015`/`5.00` | `42,287`/`1.50` (`+0.00`) | `1,400`/`32,768` (`4.3%`) | `11,880`/`262,144` (`4.5%`) | `22,538`/`131,072` (`17.2%`) | `6.90` |
| `sentry_fast` | `1,168.1` | `1,099.2` (`-16.40`) | `172.13` (`+2.81`) | `1,103,631`/`34.00` | `293,855`/`9.50` (`+0.50`) | `3,834`/`65,536` (`5.8%`) | `15,975`/`262,144` (`6.1%`) | `121,694`/`524,288` (`23.2%`) | `6.90` |
| `sentry_default` | `1,143.2` | `1,108.6` (`-23.80`) | `169.50` (`+0.93`) | `1,074,703`/`34.00` | `291,119`/`9.50` (`+1.00`) | `4,492`/`65,536` (`6.8%`) | `28,001`/`262,144` (`10.7%`) | `122,980`/`524,288` (`23.5%`) | `6.90` |
| `vscode_fast` | `1,721.9` | `1,218.9` (`-19.00`) | `260.36` (`+1.00`) | `2,009,103`/`62.00` | `430,015`/`10.50` (`+1.00`) | `8,401`/`65,536` (`12.8%`) | `102,599`/`262,144` (`39.1%`) | `232,159`/`524,288` (`44.3%`) | `6.90` |
| `vscode_default` | `1,720.1` | `1,240.3` (`-37.00`) | `257.86` (`+1.00`) | `1,991,951`/`62.00` | `426,575`/`10.50` (`+1.00`) | `9,714`/`65,536` (`14.8%`) | `191,010`/`262,144` (`72.9%`) | `230,388`/`524,288` (`43.9%`) | `7.15` |

Kestrel creates fewer types than `ts-rattle` on **`8/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`4/11`** repos (`typeorm`, `playwright`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Limits

CPU sampling profiles at `5f3b7f3` confirm `checker__append_mapper_pairs` shrank to **`702 B`** (`804 B` at `bec767c`), `checker__Checker__infer_types_memo_try` shrank to **`1,281 B`** (`1,491 B`), `checker__Checker__check_unused_in_node` remains fused (`0 B`), `vscode` `fast_simple_mapper` holds at `44.3%` load, and every `sig_inst` table is **`<= 15.0%`** load factor. Top remaining targets:

1. **`t3-server` `--fast` (`1.558x`) and `--singleThreaded` (`1.484x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`1.91%`), `FastSharedPairCache__insert_or_get_slow` (`1.30%`), `infer_types_dispatch` (`1.30%`), `check_property_access` (`1.29%`), and `infer_from_signature_lazy_params_slow` (`1.19%`). In `--singleThreaded`, `check_property_access` (`1.91%`), `instantiate_type_slow` (`1.89%`), `resolve_call_ex` (`1.67%`), `check_property_access_ident` (`1.62%`), and `try_resolve_signature` (`1.55%`) lead.
2. **Shared pair cache lookup overhead & name resolution:** `FastSharedPairCache__insert_or_get_slow` accounts for `3.38%` on `excalidraw --fast`, `2.23%` on `t3-web --fast`, `1.30%` on `t3-server --fast`, `1.20%` on `sentry --fast`, and `0.80%` on `vscode --fast`; `resolve_symbol_with_meaning_miss` is `1.68%` on `t3-web --fast`, `1.46%` on `excalidraw --fast`, `1.18%` on `vscode --fast`, and `0.65%` on `sentry --fast`; `resolve_name_atom` leads single-threaded lookups on `vscode` (`2.70%`), `excalidraw` (`1.87%`), `t3-web` (`1.74%`), and `sentry` (`1.55%`).
3. **OS syscalls & allocator internals:** `libc:sem_trywait` accounts for `1.94%` (`t3-server --fast`), `2.94%` (`vscode --fast`), `3.30%` (`excalidraw --fast`), `4.52%` (`t3-web --fast`), and `4.53%` (`sentry --fast`); `libc:syscall` is `1.01%-1.73%`; `libc:[internal]` is `2.90%-5.84%`; and `jemalloc:[internal]` is `0.80%-1.71%` across large repos.
4. **Correctness, determinism & open GC issue:** The 500-case conformance suite reaches `490/500` (`98.0%`) matching `ts-rust` and `488/500` (`97.6%`) matching `tsc 7.1.2` with `0` crashes and `0` timeouts. `-66` false-positive real-world diagnostics were resolved across 11 repos (`typeorm -6`, `playwright -5`, `t3-server -16`, `sentry -9`, `vscode -30`). `trpc-server` reports `0` errors across all 3 modes; `t3-web` parallel `TS2859` is resolved (`0/38` recorded parallel runs; `0/47` including `--singleThreaded`); `sentry` holds `TS2859=41` parity across all 3 modes. Minor parallel error-count variance remains on `excalidraw`, `playwright`, `t3-web`, `t3-server`, `sentry`, and `vscode` (and `zod --fast` in `async_unmap` checks). A `-gc boehm` parallel-mark collector issue remains open for investigation (progress: `g_scc_plan_registry` GC root fix alongside GC-scanning `CallArgCache`, `SharedSet`/`SharedPairShardCold`, and `UnmanagedPtrStrU8Set`; release binaries build with `-gc none -d use_jemalloc`).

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
python3 bench/suite/run.py kestrel=build/kestrel --runs 12 --modes default,fast,single
python3 bench/suite/others.py kestrel=build/kestrel kestrel-fast=build/kestrel,--fast --runs 12

# 4. Run pure-V microbenchmarks and LSP editor smoke test
v test bench/micro/
python3 tools/verify/server.py build/kestrel --mode editor --edits 60
```
