# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.18-preview.1`** (`main @ d7b9c1b`, `2027-01-02`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`d7b9c1b`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a disjoint corpus of 7 separate repositories: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, all 14 profile runs clean across `--fast` and `--singleThreaded`, `0` panics, `2,136,952 B` profile data covering `7,636` functions, `149,946` blocks, and `3.15B` total count vs `2.93B` in `5f3b7f3`).
  - Profile-guided stripped binary (`d7b9c1b`): **`7,802,688 B`** (`8,115,976 B` unstripped; `.text = 6,540,659 B`, `.data = 520 B`, `.bss = 154,448 B`, `sha256: 811523bc2b212c4b7a54aeb28a858f0c7be38ce309b8539c616bb95835f32ad8`).
  - Standard ThinLTO + `jemalloc` stripped binary (`d7b9c1b`): **`6,614,848 B`** (`6,901,320 B` unstripped; `.text = 5,386,419 B`, `.data = 520 B`, `.bss = 154,448 B`; PGO `.text` delta `+1,154,240 B`, `+21.4%`).
  - Key PGO symbol sizes (`5f3b7f3 -> d7b9c1b`): `checker__fast_worker_loop` `4,914 B` (`4,943 B` standard ThinLTO, vs `5,166 B`); `checker__Checker__resolve_sig_inferred_targs` `6,034 B` (`2,662 B` standard, vs `6,056 B`); `checker__Checker__collect_unused_refs_in_node` `11,497 B` (`3,269 B` standard); `checker__Checker__check_unused_in_node` **`0 B`** (fused); `checker__Checker__check_unused_identifiers_in_file` `1,930 B` (`1,844 B` standard); `checker__append_mapper_pairs` **`693 B`** (`740 B` standard, vs `702 B`); `checker__FastSharedPairCache__insert_or_get_slow` `368 B` (`331 B` standard, vs `378 B`); `checker__wim_build_key` `373 B` (`381 B` standard); `checker__Checker__get_property_of_type_ex_depth` `1,010 B` (`914 B` standard, vs `1,020 B`); `checker__Checker__resolve_symbol_with_meaning_nonshared` `1,198 B` (`1,730 B` standard); `checker__Checker__get_type_at_flow_node_walk` `5,899 B` (`4,061 B` standard, vs `5,880 B`); `checker__Checker__check_expression_worker` `443 B` (`389 B` standard, vs `439 B`); `parser__Parser__parse_primary_expression` `16,901 B` (`265 B` standard, vs `16,914 B`); `checker__Checker__infer_types_memo_try` `1,281 B` (`1,081 B` standard); `checker__Checker__infer_from_signature_lazy_params_slow` **`10,269 B`** (`2,664 B` standard, vs `13,065 B`); `checker__Checker__get_call_signatures_of_type` `1,600 B` (`1,778 B` standard); `checker__TypeStore__publish_single_call_sig_member_fresh` `814 B` (`272 B` standard); `checker__Checker__union_cmp_struct_top` `777 B` (`733 B` standard, vs `738 B`); `checker__Checker__infer_types_dispatch` `6,419 B` (`939 B` standard, vs `6,479 B`); `program__read_os_source_fast_buf_opt` **`881 B`** (`991 B` standard, vs `999 B`). Top `.text` symbols: `checker__Checker__check_function_expression` (`33,508 B`), `checker__Checker__narrow_type_by_value_equality` (`28,464 B`), `checker__Checker__check_object_literal_ex` (`27,547 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.1830s`** (`1,369` errors, down from `0.2139s`/`1,385` at `5f3b7f3`); `zod --singleThreaded` finished in **`1.3128s`** (`1,389` errors, vs `1.3718s`/`1,389`).
  - `zod --fast` nondeterminism check (`10` runs): `errors=[1385, 1369, 1384, 1370, 1383, 1367, 1385, 1384, 1367, 1385]`, unique `1367..1385` (spread `18`), `0` panics, `0` non-zero stderr (ST deterministic at `1389`).
  - `async_unmap` verification (`CLONE_VM` async exit unmapper): `0` zombies across all 4 checks (`effect --fast`, `effect --singleThreaded`, and `zod --singleThreaded` match deterministically; `zod --fast` shows parallel diagnostic variance `1,367` vs `1,369`, `rc=2/2`, `stderr=0 B`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`). Queries `opt.narenas` rather than `arenas.narenas` to avoid stranding arena pinning, and respects user `MALLOC_CONF` in watch, LSP, and API decay setup.
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--noCheck --fast`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `cpu_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at **`load1` range `0.80..5.23`, med `2.19`** (`4.6 -> 4.9 GiB` available RAM), extra checks (`--noCheck`, PGO vs standard `-prod`) at `load 1.87 -> 2.69` (`4.9 -> 4.8 GiB` available), and direct head-to-head vs `v0.7.17-preview.1` (`5f3b7f3`) at `load 2.69 -> 1.42` (`4.8 -> 4.7 GiB` available). One spiked cell was rerun once (initial raw rounds preserved):
    - `trpc-server` `--fast`: spread `K=0.7% R=29.2%`; initial K=`[0.0591, 0.0595, 0.0592]`s, R=`[0.0598, 0.0661, 0.0791]`s, `load1=0.80` (rerun `0.0579s` vs `0.0666s`, `0.869x`).
  - Side-by-side rivals measured at `d7b9c1b`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`d7b9c1b`)

| Mode | Wall Wins vs `ts-rattle` (`5f3b7f3 -> d7b9c1b`) | CPU Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`5f3b7f3 -> d7b9c1b`) | Geomean `K/R` CPU | Geomean `K/R` RSS (`5f3b7f3 -> d7b9c1b`) | Notes |
|---|---:|---:|---:|---:|---:|---:|---|
| **`default`** | **`8/11 -> 11/11`** | **`11/11`** | **`9/11`** | `0.8861x ->` **`0.8333x`** | **`0.7407x`** | `0.8035x ->` **`0.7954x`** | vs `Bun 1.5.0`: **`7/11` wall (`0.7484x`)**, **`11/11` CPU (`0.4092x`)**, `0/11` RSS (`1.2431x`); vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.2793x`, `3.58x` faster), `8/8` CPU (`0.2127x`), `8/8` RSS (`0.4795x`)** |
| **`--fast`** | **`4/11 -> 3/11`** | **`9/11`** | **`6/11`** | `1.1296x ->` **`1.0425x`** | **`0.8620x`** | `0.9914x ->` **`0.9884x`** | Wins: **`sentry` (`0.768x`)**, **`trpc-server` (`0.869x`)**, **`vscode` (`0.897x`)**; near-tie: `t3-mobile` (`1.002x`) |
| **`--singleThreaded`** | **`8/11 -> 9/11`** | **`9/11`** | **`7/11`** | `0.9496x ->` **`0.9318x`** | **`0.9443x`** | `0.9397x -> 0.9531x` | Wins: **`sentry` (`0.722x`)**, **`trpc-server` (`0.835x`)**, **`playwright` (`0.838x`)**, **`excalidraw` (`0.862x`)**, **`typeorm` (`0.867x`)**, **`t3-web` (`0.913x`)**, **`t3-mobile` (`0.924x`)**, **`vscode` (`0.953x`)**, **`t3-shared` (`0.965x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3475x`, `2.88x` faster), `8/8` CPU (`0.2712x`), `8/8` RSS (`0.5634x`)** |
| **`--noCheck --fast`** | **`11/11`** | **`11/11`** | **`11/11`** | `0.5224x ->` **`0.5169x`** (`1.93x` faster) | **`0.4102x`** | `0.4205x ->` **`0.4173x`** (`2.40x` less RAM) | All 11 repos (`0.412x-0.580x` wall, `0.194x-0.600x` RSS) |
| **PGO vs Standard ThinLTO (`--fast`)** | **`11/11`** | — | — | `0.9212x -> 0.9307x` | — | `1.0049x -> 1.0028x` | All **`11/11`** faster (`+3.09%` to `+10.28%`) |

- **500-case TypeScript corpus (normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** matching `ts-rust` (TypeScript 7.2-dev); **`489 / 500` (`97.8%`, `11` diffs, `+1` fixed: `reactJsxReactResolvedNodeNext.tsx#check`, `0` crashes, `0` timeouts)** matching `tsc 7.1.2`.
- **`t3-web` parallel `TS2859`:** Resolved — **`0/38` recorded parallel runs** (`0/6` main matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.17-preview.1`; `0/48` including `--singleThreaded`). `sentry` holds `TS2859=41` parity across all 3 modes.
- **`ASan+UBSan` (no `jemalloc`):** **`12 / 12` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`0.82s`), `typeorm --fast` (`2.46s`), `playwright --fast` (`2.81s`), `excalidraw --fast` (`3.00s`), `excalidraw --singleThreaded` (`11.79s`), `t3-mobile --fast` (`5.33s`), `t3-web --fast` (`9.42s`), `t3-server --fast` (`21.78s`), `sentry --fast` (`14.94s`), `vscode --fast` (`30.07s`), `typeUsedAsValueError.ts --strict false` (`0.20s`), and `zod --fast` (`2.96s`).
- **CI (`d7b9c1b`):** All green — `425/425` unit tests, `4/4` integration, `13/13` `src/`, `1/1` microbench, and `4/4` `-race` suites.
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `d7b9c1b`).

---

## 3. Full 11-Repo Benchmark Matrix (`d7b9c1b`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0579`/`0.0666` (**`0.869x`**\*) | `0.0624`/`0.0687` (**`0.908x`**) | `0.1258s`, `116.5M`, `e=0` | `0.1718s`/`184.1M` / `0.3529s`/`156.7M` | `0.1321`/`0.1583` (**`0.835x`**) | `163.6`/`141.7`/`112.5` vs `125.4`/`135.0`/`105.0` | `0` / `0` / `0` | `0.80`/`1.06`/`1.06` |
| `t3-shared` | 781 | 432,149 | `0.1178`/`0.1062` (`1.109x`) | `0.1399`/`0.1936` (**`0.723x`**) | `0.2024s`, `177.8M`, `e=0` | `0.6099s`/`406.6M` / `1.0553s`/`304.6M` | `0.3577`/`0.3707` (**`0.965x`**) | `253.7`/`226.0`/`171.6` vs `217.3`/`253.1`/`182.7` | `9` / `9` / `9` | `1.86`/`1.86`/`1.88` |
| `typeorm` | 3,568 | 386,097 | `0.1741`/`0.1666` (`1.045x`) | `0.2169`/`0.2227` (**`0.974x`**) | `0.2377s`, `171.0M`, `e=0` | `0.6888s`/`486.6M` / `1.7440s`/`374.8M` | `0.6045`/`0.6975` (**`0.867x`**) | `306.7`/`276.7`/`217.1` vs `253.7`/`257.3`/`217.1` | `188` / `188` / `195` | `1.81`/`1.91`/`2.14` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2179`/`0.2005` (`1.087x`) | `0.2621`/`0.4108` (**`0.638x`**) | `0.4871s`, `239.0M`, `e=0` | `1.2523s`/`779.5M` / `1.9139s`/`445.2M` | `0.7427`/`0.7155` (`1.038x`) | `300.9`/`274.7`/`229.9` vs `311.1`/`441.1`/`260.8` | `632` / `632` / `632` | `1.96`/`2.12`/`2.16` |
| `excalidraw` | 1,504 | 449,971 | `0.2148`/`0.1796` (`1.196x`) | `0.2777`/`0.2961` (**`0.938x`**) | `0.3514s`, `234.9M`, `e=0` | `0.9245s`/`655.3M` / `1.9966s`/`478.6M` | `0.6312`/`0.7324` (**`0.862x`**) | `319.7`/`300.0`/`251.5` vs `287.5`/`319.3`/`241.0` | `461-462` / `452` / `469` | `1.99`/`2.15`/`2.10` |
| `playwright` | 1,527 | 586,655 | `0.1858`/`0.1794` (`1.036x`) | `0.2276`/`0.2754` (**`0.826x`**) | `0.3222s`, `256.1M`, `e=0` | `0.7733s`/`627.6M` / `1.6820s`/`478.5M` | `0.5682`/`0.6782` (**`0.838x`**) | `350.0`/`330.3`/`286.2` vs `321.4`/`361.9`/`268.8` | `348-351` / `351-353` / `351` | `1.93`/`1.93`/`2.45` |
| `t3-mobile` | 3,893 | 878,179 | `0.3355`/`0.3349` (`1.002x`) | `0.5487`/`0.6999` (**`0.784x`**) | `0.5464s`, `406.2M`, `e=0` | `2.1471s`/`1,355.3M` / `3.4397s`/`843.0M` | `1.2303`/`1.3309` (**`0.924x`**) | `491.0`/`470.9`/`423.8` vs `525.7`/`744.8`/`448.9` | `943` / `943-945` / `943` | `2.23`/`2.36`/`2.36` |
| `t3-web` | 5,396 | 1,234,716 | `0.6053`/`0.5289` (`1.145x`) | `0.9585`/`1.0231` (**`0.937x`**) | `0.9026s`, `591.6M`, `e=0` | `3.2099s`/`1,766.2M` / `6.0102s`/`1,161.1M` | `1.9614`/`2.1487` (**`0.913x`**) | `703.0`/`687.8`/`616.8` vs `739.6`/`980.9`/`652.7` | `1,756-1,759` / `1,756-1,759` / `1,760` | `2.86`/`3.48`/`2.96` |
| `t3-server` | 3,107 | 1,458,241 | `1.2881`/`0.8730` (`1.476x`) | `1.8677`/`1.9362` (**`0.965x`**) | `1.4713s`, `799.1M`, `e=1` | *(>2500M cap)* | `5.3562`/`3.5371` (`1.514x`) | `999.5`/`992.1`/`929.8` vs `1,115.0`/`1,415.6`/`951.4` | `1,393-1,397` / `1,398` / `1,399` | `2.81`/`3.80`/`3.57` |
| `sentry` | 12,957 | 2,113,224 | `1.0323`/`1.3442` (**`0.768x`**) | `1.4228`/`2.3209` (**`0.613x`**) | `4.6017s`, `1,123.3M`, `e=1` | *(>2500M cap)* | `4.4317`/`6.1405` (**`0.722x`**) | `1,172.4`/`1,155.8`/`1,116.1` vs `1,598.1`/`1,695.4`/`1,369.7` | `6,378-6,382` / `6,375-6,378` / `6,375` | `3.89`/`4.80`/`3.12` |
| `vscode` | 11,014 | 3,753,164 | `1.8447`/`2.0573` (**`0.897x`**) | `2.7699`/`2.8275` (**`0.980x`**) | `2.6396s`, `1,291.7M`, `e=0` | *(>2500M cap)* | `9.0098`/`9.4503` (**`0.953x`**) | `1,727.6`/`1,735.6`/`1,856.2` vs `2,472.3`/`2,453.3`/`2,205.9` | `8,161-8,168` / `8,160-8,172` / `8,153` | `3.64`/`4.67`/`2.85` |

*\*`trpc-server --fast` was rerun once after an initial variance spike on `ts-rattle` (`K=0.7% R=29.2%`; initial `K=[0.0591, 0.0595, 0.0592]s`, `R=[0.0598, 0.0661, 0.0791]s`, `load1=0.80`; rerun `0.0579s` vs `0.0666s`, `0.869x`).*

### Direct Head-to-Head: `v0.7.18-preview.1` (`d7b9c1b`) vs `v0.7.17-preview.1` (`5f3b7f3`, 6 counterbalanced rounds per cell)

**Summary (15 core cells):** **`12/15` wall wins (`0.9514x`)**, **`9/15` CPU wins (`0.9857x`)**, **`7/15` RSS wins**. By mode: `default` **`5/5` wall (`0.9076x`, `-9.24%`)**, **`5/5` CPU (`0.9676x`)**, `4/5` RSS; `--singleThreaded` **`4/5` wall (`0.9769x`, `-2.31%`)**, `2/5` CPU (`0.9833x`), `1/5` RSS; `--fast` `3/5` wall (`0.9714x`, `-2.86%`), `2/5` CPU (`1.0068x`), `2/5` RSS.

| Repo | Mode | `d7b9c1b` Wall / `5f3b7f3` Wall (Δ%) | `d7b9c1b` CPU / `5f3b7f3` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `TS2859` (`d7b`/`5f3`) | `load1` med (`d7b`/`5f3`) |
|---|---|---:|---:|---:|---:|---|---|
| `excalidraw` | `fast` | `0.2119` / `0.2464` (**`-14.00%`**) | `1.2545` / `1.2617` (`-0.57%`) | `311.2` / `309.4` (`+1.8`) | `460` / `454` (`+6`) | `0/6` / `0/6` | `2.69` / `2.69` |
| `excalidraw` | `default` | `0.2758` / `0.3518` (**`-21.60%`**) | `0.9547` / `1.0078` (**`-5.27%`**) | `299.3` / `299.6` (`-0.3`) | `453` / `455` (`-2`) | `0/6` / `0/6` | `2.96` / `2.96` |
| `excalidraw` | `single` | `0.6297` / `0.6623` (**`-4.92%`**) | `0.6518` / `0.6805` (**`-4.22%`**) | `249.6` / `247.9` (`+1.7`) | `469` / `468` (`+1`) | `0/6` / `0/6` | `2.80` / `2.80` |
| `t3-web` | `fast` | `0.6249` / `0.6379` (`-2.04%`) | `3.5917` / `3.6674` (`-2.06%`) | `660.2` / `665.8` (`-5.6`) | `1,750` / `1,757` (`-7`) | `0/6` / `0/6` | `2.75` / `2.78` |
| `t3-web` | `default` | `1.0354` / `1.2748` (**`-18.78%`**) | `3.2319` / `3.5364` (**`-8.61%`**) | `656.0` / `667.5` (`-11.5`) | `1,759` / `1,759` (`+0`) | `0/6` / `0/6` | `3.15` / `3.15` |
| `t3-web` | `single` | `2.1418` / `2.2702` (**`-5.66%`**) | `2.2096` / `2.3144` (**`-4.53%`**) | `577.8` / `580.6` (`-2.8`) | `1,760` / `1,760` (`+0`) | `0/6` / `0/6` | `2.48` / `2.42` |
| `t3-server` | `fast` | `1.3660` / `1.3314` (`+2.60%`) | `10.4652` / `10.0830` (`+3.79%`) | `982.9` / `985.7` (`-2.8`) | `1,392` / `1,397` (`-5`) | `0/6` / `0/6` | `2.42` / `2.66` |
| `t3-server` | `default` | `1.9235` / `1.9346` (`-0.57%`) | `7.4734` / `7.4917` (`-0.24%`) | `979.2` / `981.0` (`-1.8`) | `1,398` / `1,398` (`+0`) | `0/6` / `0/6` | `3.38` / `3.38` |
| `t3-server` | `single` | `5.5343` / `5.5165` (`+0.32%`) | `5.6049` / `5.5824` (`+0.40%`) | `902.6` / `900.4` (`+2.2`) | `1,399` / `1,399` (`+0`) | `0/6` / `0/6` | `2.24` / `2.23` |
| `sentry` | `fast` | `1.0280` / `1.0434` (`-1.48%`) | `8.7400` / `8.7206` (`+0.22%`) | `1,171.0` / `1,168.8` (`+2.2`) | `6,381` / `6,371` (`+10`) | `41/6` / `41/6` | `1.92` / `1.89` |
| `sentry` | `default` | `1.4176` / `1.4396` (`-1.53%`) | `6.2103` / `6.2645` (`-0.87%`) | `1,152.2` / `1,152.1` (`+0.1`) | `6,378` / `6,368` (`+10`) | `41/6` / `41/6` | `2.83` / `2.78` |
| `sentry` | `single` | `4.5601` / `4.5997` (`-0.86%`) | `4.7200` / `4.7199` (`+0.00%`) | `1,109.4` / `1,106.1` (`+3.3`) | `6,375` / `6,384` (`-9`) | `41/6` / `41/6` | `2.06` / `2.05` |
| `vscode` | `fast` | `1.7987` / `1.7710` (`+1.56%`) | `16.6171` / `16.2719` (`+2.12%`) | `1,739.6` / `1,725.7` (`+13.9`) | `8,165` / `8,165` (`+0`) | `0/6` / `0/6` | `3.77` / `3.51` |
| `vscode` | `default` | `2.7166` / `2.7499` (`-1.21%`) | `12.2872` / `12.4042` (`-0.94%`) | `1,720.8` / `1,729.0` (`-8.2`) | `8,173` / `8,169` (`+4`) | `0/6` / `0/6` | `4.77` / `4.80` |
| `vscode` | `single` | `9.0146` / `9.0368` (`-0.25%`) | `9.2347` / `9.2242` (`+0.11%`) | `1,846.3` / `1,844.4` (`+1.9`) | `8,153` / `8,153` (`+0`) | `0/6` / `0/6` | `2.20` / `2.16` |

### `--noCheck --fast` Parse & Bind (`11 / 11` Wall, CPU & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` CPU (s) | `R` CPU (s) | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0179` | `0.0350` | **`0.511x`** | `0.0924` | `0.2756` | `62.9` | `104.8` | **`0.600x`** | `1.87` |
| `t3-shared` | `0.0188` | `0.0368` | **`0.511x`** | `0.1079` | `0.3155` | `71.4` | `124.0` | **`0.576x`** | `1.87` |
| `typeorm` | `0.0355` | `0.0862` | **`0.412x`** | `0.2284` | `0.6071` | `90.1` | `178.7` | **`0.504x`** | `1.87` |
| `t3-client-runtime` | `0.0239` | `0.0482` | **`0.496x`** | `0.1479` | `0.4021` | `72.4` | `152.3` | **`0.475x`** | `2.60` |
| `excalidraw` | `0.0266` | `0.0507` | **`0.525x`** | `0.1694` | `0.4231` | `79.5` | `164.3` | **`0.484x`** | `2.60` |
| `playwright` | `0.0312` | `0.0563` | **`0.554x`** | `0.2121` | `0.4918` | `100.8` | `188.1` | **`0.536x`** | `2.60` |
| `t3-mobile` | `0.0538` | `0.0995` | **`0.541x`** | `0.3780` | `0.9052` | `115.6` | `288.4` | **`0.401x`** | `2.60` |
| `t3-web` | `0.0690` | `0.1348` | **`0.512x`** | `0.5344` | `1.2329` | `137.0` | `404.4` | **`0.339x`** | `2.60` |
| `t3-server` | `0.0782` | `0.1348` | **`0.580x`** | `0.6053` | `1.2210` | `159.1` | `458.1` | **`0.347x`** | `2.60` |
| `sentry` | `0.1339` | `0.2361` | **`0.567x`** | `1.0582` | `2.1684` | `246.3` | `724.4` | **`0.340x`** | `3.35` |
| `vscode` | `0.1980` | `0.3978` | **`0.498x`** | `1.7207` | `3.7323` | `278.7` | `1,438.2` | **`0.194x`** | `3.35` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Standard (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `46.1K` / `73.1K` | `74.2K` / `244.6K` | `0.013+0.005` vs `0.023` | **`0.029`** / `0.032` | `15,175` / `890` | **`0.948x`** (`+5.19%`, `l1=3.89`) |
| `t3-shared` | `193.5K` / `198.4K` | `579.6K` / `811.4K` | `0.016+0.007` vs `0.031` | `0.088` / `0.070` | `22,426` / `937` | **`0.939x`** (`+6.13%`, `l1=3.89`) |
| `typeorm` | `228.1K` / `175.8K` | `362.4K` / `314.0K` | `0.026+0.016` vs `0.050` | **`0.109`** / `0.116` | `27,870` / `1,055` | **`0.927x`** (`+7.28%`, `l1=3.89`) |
| `t3-client-runtime` | `307.0K` / `326.9K` | `685.5K` / `2.85M` | `0.020+0.009` vs `0.039` | `0.158` / `0.157` | `32,081` / `1,033` | **`0.926x`** (`+7.40%`, `l1=4.38`) |
| `excalidraw` | `156.2K` / `213.6K` | `140.7K` / `543.4K` | `0.025+0.012` vs `0.042` | `0.162` / `0.131` | `27,069` / `1,010` | **`0.925x`** (`+7.46%`, `l1=4.38`) |
| `playwright` | `223.0K` / `352.1K` | `281.8K` / `591.5K` | `0.031+0.016` vs `0.053` | **`0.122`** / `0.130` | `27,898` / `1,088` | **`0.943x`** (`+5.73%`, `l1=4.38`) |
| `t3-mobile` | `424.5K` / `535.7K` | `836.2K` / `3.23M` | `0.049+0.025` vs `0.090` | **`0.225`** / `0.231` | `41,542` / `1,180` | **`0.969x`** (`+3.09%`, `l1=4.11`) |
| `t3-web` | `612.4K` / `745.5K` | `971.2K` / `4.47M` | `0.076+0.039` vs `0.138` | `0.436` / `0.378` | `36,546` / `39,536` | **`0.926x`** (`+7.39%`, `l1=4.18`) |
| `t3-server` | `1.58M` / `1.41M` | `2.84M` / `9.96M` | `0.086+0.046` vs `0.145` | `1.191` / `0.726` | `150,110` / `148,620` | **`0.928x`** (`+7.15%`, `l1=3.92`) |
| `sentry` | `1.11M` / `1.90M` | `1.20M` / `5.87M` | `0.139+0.082` vs `0.229` | **`0.691`** / `1.079` | `220,345` / `304,969` | **`0.911x`** (`+8.89%`, `l1=4.30`) |
| `vscode` | `2.01M` / `2.88M` | `1.50M` / `3.66M` | `0.258+0.167` vs `0.382` | **`1.249`** / `1.474` | `457,635` / `550,484` | **`0.897x`** (`+10.28%`, `l1=5.17`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `5f3b7f3`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `sig_inst` (`cnt`/`cap`, LF%) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `980.1` | `838.3` (`-26.00`) | `224.99` (`+0.19`) | `1,582,607`/`50.00` | `762,559`/`23.00` (`+0.00`) | `8,908`/`65,536` (`13.6%`) | `34,696`/`262,144` (`13.2%`) | `275,585`/`524,288` (`52.6%`) | `7.66` |
| `t3-server_default` | `970.4` | `860.2` (`-14.40`) | `218.55` (`-2.19`) | `1,563,663`/`48.00` | `756,687`/`23.00` (`+0.00`) | `9,411`/`65,536` (`14.4%`) | `35,755`/`262,144` (`13.6%`) | `280,579`/`524,288` (`53.5%`) | `7.66` |
| `t3-web_fast` | `642.6` | `604.5` (`-15.60`) | `93.00` (`-0.13`) | `614,159`/`20.00` | `261,199`/`7.00` (`+0.00`) | `3,535`/`32,768` (`10.8%`) | `28,355`/`262,144` (`10.8%`) | `116,646`/`524,288` (`22.2%`) | `7.39` |
| `t3-web_default` | `642.9` | `619.9` (`-12.80`) | `93.19` (`-2.25`) | `621,583`/`20.00` | `258,975`/`7.00` (`+0.00`) | `3,999`/`32,768` (`12.2%`) | `77,374`/`262,144` (`29.5%`) | `116,388`/`524,288` (`22.2%`) | `7.39` |
| `excalidraw_fast` | `282.2` | `248.8` (`-18.80`) | `25.76` (`-0.62`) | `156,687`/`5.00` | `39,007`/`1.50` (`+0.00`) | `1,068`/`32,768` (`3.3%`) | `3,732`/`262,144` (`1.4%`) | `21,526`/`131,072` (`16.4%`) | `7.39` |
| `excalidraw_default` | `273.4` | `256.4` (`-22.20`) | `25.20` (`-1.12`) | `150,287`/`5.00` | `36,447`/`1.50` (`+0.00`) | `1,034`/`32,768` (`3.2%`) | `7,392`/`262,144` (`2.8%`) | `20,598`/`131,072` (`15.7%`) | `7.52` |
| `sentry_fast` | `1,169.3` | `1,105.0` (`+5.80`) | `169.88` (`-2.25`) | `1,097,999`/`34.00` | `294,111`/`9.50` (`+0.00`) | `3,866`/`65,536` (`5.9%`) | `15,817`/`262,144` (`6.0%`) | `123,018`/`524,288` (`23.5%`) | `7.52` |
| `sentry_default` | `1,135.4` | `1,107.4` (`-1.20`) | `169.44` (`-0.06`) | `1,073,167`/`34.00` | `290,847`/`9.50` (`+0.00`) | `4,476`/`65,536` (`6.8%`) | `29,126`/`262,144` (`11.1%`) | `122,860`/`524,288` (`23.4%`) | `7.52` |
| `vscode_fast` | `1,724.2` | `1,218.9` (`+0.00`) | `260.30` (`-0.06`) | `2,010,639`/`62.00` | `429,039`/`10.50` (`+0.00`) | `8,321`/`65,536` (`12.7%`) | `103,089`/`262,144` (`39.3%`) | `231,607`/`524,288` (`44.2%`) | `7.52` |
| `vscode_default` | `1,710.1` | `1,234.1` (`-6.20`) | `257.86` (`+0.00`) | `1,991,695`/`62.00` | `426,095`/`10.50` (`+0.00`) | `10,148`/`65,536` (`15.5%`) | `189,151`/`262,144` (`72.2%`) | `230,316`/`524,288` (`43.9%`) | `7.72` |

Kestrel creates fewer types than `ts-rattle` on **`9/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`6/11`** repos (`trpc-server`, `typeorm`, `playwright`, `t3-mobile`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Limits

CPU sampling profiles at `d7b9c1b` confirm `checker__Checker__infer_from_signature_lazy_params_slow` shrank to **`10,269 B`** (`13,065 B` at `5f3b7f3`), `checker__append_mapper_pairs` shrank to **`693 B`** (`702 B`), `checker__fast_worker_loop` shrank to **`4,914 B`** (`5,166 B`), `program__read_os_source_fast_buf_opt` shrank to **`881 B`** (`999 B`), `checker__Checker__check_unused_in_node` remains fused (`0 B`), `vscode` `fast_simple_mapper` holds at `44.2%` load, and every `sig_inst` table is **`<= 15.5%`** load factor. Top remaining targets:

1. **`t3-server` `--fast` (`1.476x`) and `--singleThreaded` (`1.514x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`2.19%`), `infer_from_signature_lazy_params_slow` (`1.35%`), `FastSharedPairCache__insert_or_get_slow` (`1.29%`), `infer_types_dispatch` (`1.09%`), and `try_resolve_signature` (`1.05%`). In `--singleThreaded`, `resolve_call_ex` (`1.86%`), `instantiate_type_slow` (`1.81%`), `check_property_access` (`1.64%`), `try_resolve_signature` (`1.59%`), and `check_property_access_ident` (`1.48%`) lead.
2. **Shared pair cache lookup overhead & name resolution:** `FastSharedPairCache__insert_or_get_slow` accounts for `3.65%` on `excalidraw --fast`, `2.39%` on `t3-web --fast`, `1.29%` on `t3-server --fast`, and `1.20%` on `sentry --fast`; `resolve_symbol_with_meaning_miss` is `2.02%` on `excalidraw --fast`, `1.63%` on `t3-web --fast`, `1.03%` on `vscode --fast`, and `0.73%` on `sentry --fast`; `resolve_name_atom` leads single-threaded lookups on `vscode` (`2.49%`), `excalidraw` (`1.85%`), `t3-web` (`1.63%`), and `sentry` (`1.55%`).
3. **OS syscalls & allocator internals:** `libc:sem_trywait` accounts for `2.15%` (`t3-server --fast`), `3.18%` (`vscode --fast`), `3.84%` (`excalidraw --fast`), `4.13%` (`sentry --fast`), and `4.58%` (`t3-web --fast`); `libc:syscall` is `0.96%-1.78%`; `libc:[internal]` is `3.09%-6.51%`; and `jemalloc:[internal]` is `0.75%-1.96%` across large repos.
4. **Correctness, determinism & open GC issue:** The 500-case TypeScript corpus reaches `490/500` (`98.0%`) matching `ts-rust` and `489/500` (`97.8%`, `+1` fixed) matching `tsc 7.1.2` with `0` crashes and `0` timeouts. `sentry` ST improved `6,384 -> 6,375` (`-7 TS2345`, `-2 TS2339`, `TS2859=41` parity) and `excalidraw` ST moved `468 -> 469` (`+1 TS2345`, e.g. `delta.ts:554`). `trpc-server` reports `0` errors across all 3 modes; `t3-web` parallel `TS2859` stays resolved (`0/38` recorded parallel runs; `0/48` including `--singleThreaded`). Minor parallel error-count variance remains on `excalidraw`, `playwright`, `t3-mobile`, `t3-web`, `t3-server`, `sentry`, and `vscode`, plus `zod --fast` (`1367..1385`, spread `18`, `0` panics; ST deterministic at `1389`). A `-gc boehm` parallel-mark collector issue remains open for investigation (release binaries build with `-gc none -d use_jemalloc`).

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
