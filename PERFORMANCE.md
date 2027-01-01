# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.13-preview.1`** (`main @ 573a1f4`, `2027-01-01`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`573a1f4`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,090,984 B` profile data covering `7,505` functions, `146,163` blocks, and `3.15B` total count vs `3.19B` in `94417fe`).
  - Profile-guided stripped binary (`573a1f4`): **`7,716,640 B`** (`8,023,760 B` unstripped; `.text = 6,466,995 B`, `.data = 520 B`, `.bss = 154,432 B`, `sha256: 5b1e235c9a7166e39dba952af497d71eff2ef2d6eecaac3843045ded891c897f`).
  - Plain ThinLTO + `jemalloc` stripped binary (`573a1f4`): **`6,479,648 B`** (`6,759,552 B` unstripped; `.text = 5,260,579 B`, `.data = 520 B`, `.bss = 154,432 B`; PGO `.text` delta `+1,206,416 B`, `+22.9%`).
  - Key PGO symbol sizes (`94417fe -> 573a1f4`): `checker__fast_worker_loop` **`4,867 B`** (vs `4,859 B`, `4,911 B` plain ThinLTO); `checker__Checker__resolve_sig_inferred_targs` **`6,226 B`** (`2,662 B` plain); `checker__Checker__collect_unused_refs_in_node` **`11,844 B`** (vs `11,828 B`, `3,839 B` plain); `checker__Checker__check_unused_in_node` **`0 B`** (fused); `checker__Checker__check_unused_identifiers_in_file` **`2,002 B`** (`2,177 B` plain); `checker__append_mapper_pairs` **`800 B`** (vs `819 B`, `740 B` plain); `checker__FastSharedPairCache__insert_or_get_slow` **`364 B`** (vs `368 B`, `331 B` plain); `checker__wim_build_key` **`374 B`** (vs `373 B`, `381 B` plain); `checker__Checker__get_property_of_type_ex_depth` **`1,004 B`** (`914 B` plain); `checker__Checker__resolve_symbol_with_meaning_nonshared` **`1,198 B`** (`1,730 B` plain); `checker__Checker__get_type_at_flow_node_walk` **`5,789 B`** (`3,510 B` plain). Top `.text` symbols: `checker__Checker__check_function_expression` (`30,551 B`), `checker__Checker__narrow_type_by_value_equality` (`28,006 B`), `checker__Checker__evaluate_mapped_type_worker` (`27,547 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.2623s`** (`1,410` errors, vs `0.2340s`/`1,431` at `94417fe`); `zod --singleThreaded` finished in **`1.5130s`** (`1,462` errors, vs `1.5598s`/`1,462`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at `load 0.97 -> 1.85` (`3.7 -> 4.6 GiB` available RAM), extra checks (`--noCheck`, PGO vs plain) at `load 1.85 -> 5.48` (`4.6 -> 4.3 GiB` available), and direct head-to-head vs `v0.7.12-preview.1` (`94417fe`) at `load 5.48 -> 2.03` (`4.3 -> 4.1 GiB` available). Two spiked cells were rerun once (initial raw rounds preserved): `vscode_fast` (initial K=`[2.7242, 3.0842, 1.962]`s, R=`[3.0481, 2.0807, 2.1002]`s, `load1=[2.94, 3.59, 3.59]` / `[2.24, 2.94, 3.38]`; rerun **`2.4646s` vs `2.4910s`, `0.989x`**, `load1=4.56` / `4.28`) and `vscode_default` (initial K=`[3.0993, 3.1016, 3.5371]`s, R=`[3.0236, 2.857, 4.6855]`s, `load1=[5.65, 5.28, 5.6]` / `[5.28, 5.18, 6.0]`; rerun `3.2234s` vs `3.0896s`, `1.043x`, `load1=5.29` / `5.18`). On `t3-web`, `default` hit `TS2859=[1,0,0]` in the main matrix, and head-to-head `--fast` hit intermittent parallel `TS2859=[1,1,0]` (rounds `[0.9864, 0.9708, 0.7425]`s vs `0.7353s`, `+32.03%`, `errs=[1750, 1753, 1757]` vs `0` `TS2859` in `94417fe`).
  - Side-by-side rivals measured at `573a1f4`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`573a1f4`)

| Mode | Wall Wins vs `ts-rattle` (`94417fe -> 573a1f4`) | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`94417fe -> 573a1f4`) | Geomean `K/R` RSS (`94417fe -> 573a1f4`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`5/11 -> 6/11`** | **`9/11`** | `0.9467x ->` **`0.9399x`** | `0.8042x ->` **`0.8006x`** | vs `Bun 1.5.0`: **`7/11` wall wins (`0.8657x`, up from `5/11`)**, `0/11` RSS (`1.2377x`); vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.3068x`), `8/8` RSS (`0.4788x`)** |
| **`--fast`** | **`2/11 -> 2/11`** | **`6/11`** | `1.1781x ->` **`1.1758x`** | `0.9875x ->` **`0.9836x`** | Wins: **`sentry` (`0.888x`)**, **`vscode` (`0.989x`, `-673.5 MiB` RSS)** |
| **`--singleThreaded`** | **`6/11 -> 7/11`** | **`6/11`** | `1.0535x ->` **`1.0360x`** | `0.9908x ->` **`0.9749x`** | Wins: **`trpc-server` (`0.988x`)**, **`typeorm` (`0.902x`)**, **`excalidraw` (`0.968x`)**, **`playwright` (`0.909x`)**, **`t3-mobile` (`0.974x`)**, **`sentry` (`0.797x`)**, **`vscode` (`0.995x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3817x`), `8/8` RSS (`0.5727x`)** |
| **`--fast --noCheck`** | **`11/11`** | **`11/11`** | `0.5038x ->` **`0.5189x`** (`1.93x` faster) | `0.4251x ->` **`0.4338x`** (`2.31x` less RAM) | All 11 repos (`0.464x-0.592x` wall, `0.191x-0.630x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`10/11 -> 11/11`** | — | `0.9442x ->` **`0.9379x`** | `1.0052x -> 1.0078x` | All **`11/11`** faster (`+1.96%` to `+9.60%`) |

- **Differential conformance (500-case TypeScript compiler corpus, normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** against the reference Rust port (TypeScript 7.2-dev); **`488 / 500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** against `tsc 7.1.2`.
- **ASan+UBSan (no `jemalloc`):** **`9 / 9` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`1.09s`), `excalidraw --singleThreaded` (`17.14s`), `excalidraw --fast` (`4.26s`), `t3-web --fast` (`11.34s`), `t3-server --fast` (`31.99s`), `sentry --fast` (`17.50s`), `vscode --fast` (`31.47s`), `typeUsedAsValueError.ts --strict false` (`0.28s`), and `zod --fast` (`3.69s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `573a1f4`).

---

## 3. Full 11-Repo Benchmark Matrix (`573a1f4`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0666`/`0.0655` (`1.017x`) | `0.0710`/`0.0719` (**`0.988x`**) | `0.1302s`, `116.7M`, `e=0` | `0.1895s`/`177.5M` / `0.3616s`/`154.9M` | `0.1591`/`0.1611` (**`0.988x`**) | `161.4`/`140.0`/`111.2` vs `127.0`/`129.2`/`104.7` | `0` / `0` / `0` | `0.97`/`0.97`/`0.97` |
| `t3-shared` | 781 | 432,149 | `0.1352`/`0.1070` (`1.264x`) | `0.1532`/`0.2003` (**`0.765x`**) | `0.2062s`, `177.9M`, `e=0` | `0.6374s`/`408.9M` / `1.0634s`/`315.2M` | `0.4097`/`0.3771` (`1.086x`) | `247.5`/`219.9`/`178.5` vs `216.6`/`248.1`/`182.8` | `9` / `9` / `9` | `0.97`/`1.69`/`1.74` |
| `typeorm` | 3,568 | 386,097 | `0.2068`/`0.1770` (`1.168x`) | `0.2468`/`0.2292` (`1.077x`) | `0.2487s`, `170.8M`, `e=0` | `0.7102s`/`466.1M` / `1.7608s`/`368.6M` | `0.6320`/`0.7010` (**`0.902x`**) | `297.5`/`272.0`/`222.0` vs `251.6`/`257.2`/`216.9` | `194` / `194` / `201` | `1.76`/`2.02`/`1.86` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2371`/`0.2132` (`1.112x`) | `0.2888`/`0.4258` (**`0.678x`**) | `0.4905s`, `240.1M`, `e=0` | `1.3307s`/`779.4M` / `1.9547s`/`446.2M` | `0.8342`/`0.7233` (`1.153x`) | `302.3`/`276.0`/`242.1` vs `309.0`/`441.3`/`260.7` | `632` / `632` / `632` | `1.73`/`2.16`/`2.64` |
| `excalidraw` | 1,504 | 449,971 | `0.2743`/`0.1810` (`1.516x`) | `0.3802`/`0.2950` (`1.289x`) | `0.3458s`, `232.3M`, `e=0` | `0.9688s`/`648.0M` / `2.0619s`/`486.0M` | `0.7240`/`0.7476` (**`0.968x`**) | `315.6`/`299.9`/`250.6` vs `289.2`/`316.5`/`240.9` | `453-454` / `453-458` / `469` | `2.39`/`3.00`/`3.14` |
| `playwright` | 1,527 | 586,655 | `0.2040`/`0.1854` (`1.100x`) | `0.2553`/`0.2798` (**`0.912x`**) | `0.3192s`, `257.1M`, `e=0` | `0.8316s`/`624.2M` / `1.7113s`/`474.1M` | `0.6250`/`0.6877` (**`0.909x`**) | `343.9`/`327.3`/`283.7` vs `319.5`/`361.6`/`267.0` | `355-356` / `356` / `356` | `2.97`/`3.70`/`3.86` |
| `t3-mobile` | 3,893 | 878,179 | `0.3762`/`0.3505` (`1.073x`) | `0.5525`/`0.7279` (**`0.759x`**) | `0.5666s`, `404.3M`, `e=0` | `2.2974s`/`1,411.3M` / `3.6744s`/`809.2M` | `1.3261`/`1.3618` (**`0.974x`**) | `488.6`/`463.0`/`426.0` vs `510.8`/`738.9`/`448.1` | `943` / `943` / `943` | `4.06`/`4.60`/`3.59` |
| `t3-web` | 5,396 | 1,234,716 | `0.7263`/`0.5475` (`1.327x`) | `1.3550`/`1.0527` (`1.287x`)† | `0.8936s`, `592.7M`, `e=0` | `3.4010s`/`1,760.0M` / `6.3040s`/`1,149.8M` | `2.3621`/`2.2102` (`1.069x`) | `690.9`/`696.4`/`616.9` vs `738.8`/`975.9`/`651.9` | `1,754-1,759` / `1,744-1,759` / `1,760` | `2.85`/`3.17`/`2.95` |
| `t3-server` | 3,107 | 1,458,241 | `1.5411`/`0.9039` (`1.705x`) | `2.1822`/`1.9887` (`1.097x`) | `1.4402s`, `798.7M`, `e=1` | *(>2500M cap)* | `6.6048`/`3.6276` (`1.821x`) | `991.8`/`998.9`/`1,030.9` vs `1,118.9`/`1,405.6`/`948.8` | `1,413` / `1,414` / `1,416` | `2.72`/`4.56`/`3.52` |
| `sentry` | 12,957 | 2,113,224 | `1.1823`/`1.3309` (**`0.888x`**) | `1.6301`/`2.3377` (**`0.697x`**) | `4.5627s`, `1,122.6M`, `e=1` | *(>2500M cap)* | `4.9098`/`6.1596` (**`0.797x`**) | `1,181.1`/`1,174.1`/`1,153.6` vs `1,598.8`/`1,691.8`/`1,367.7` | `6,375-6,380` / `6,377-6,382` / `6,393` | `3.60`/`4.67`/`3.05` |
| `vscode` | 11,014 | 3,753,164 | `2.4646`/`2.4910` (**`0.989x`**)* | `3.2234`/`3.0896` (`1.043x`)* | `2.6249s`, `1,302.1M`, `e=0` | *(>2500M cap)* | `9.5662`/`9.6155` (**`0.995x`**) | `1,746.6`/`1,730.6`/`1,856.7` vs `2,420.1`/`2,402.3`/`2,205.8` | `8,190-8,199` / `8,187-8,217` / `8,183` | `4.56`/`5.29`/`2.81` |

*\*`vscode_fast` and `vscode_default` were rerun once after initial load spikes (see Section 1).* †*`t3-web default` hit `TS2859=[1,0,0]` in the main matrix.*

### Direct Head-to-Head: `v0.7.13-preview.1` (`573a1f4`) vs `v0.7.12-preview.1` (`94417fe`)

**Summary (15 core cells):** **`11/15` wall wins** (`0.9935x`), **`10/15` CPU wins** (`0.9812x`). By mode: `--fast` `2/5` wall (`1.0445x`), `2/5` CPU (`0.9971x`); `default` `4/5` wall (`0.9777x`), `3/5` CPU (`0.9871x`); `--singleThreaded` **`5/5` wall (`0.9604x`), `5/5` CPU (`0.9598x`), `5/5` RSS**.

| Repo | Mode | `573a1f4` Wall / `94417fe` Wall (Δ%) | `573a1f4` CPU / `94417fe` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `load1` (`573`/`944`) |
|---|---|---:|---:|---:|---:|---|
| `t3-server` | `fast` | `1.4369` / `1.5719` (**`-8.59%`**) | `11.6769` / `12.8314` (**`-9.00%`**) | `1,002.4` / `999.9` (`+2.5`) | `1,413` / `1,413` (`+0`) | `[5.48, 5.84, 6.18]` / `[5.84, 5.84, 6.18]` |
| `t3-server` | `default` | `2.1141` / `2.2206` (**`-4.80%`**) | `8.3971` / `8.7851` (**`-4.42%`**) | `1,007.4` / `1,001.1` (`+6.3`) | `1,414` / `1,414` (`+0`) | `[6.0, 5.68, 5.63]` / `[5.68, 5.68, 5.63]` |
| `t3-server` | `single` | `6.5945` / `6.8060` (**`-3.11%`**) | `6.6438` / `6.8620` (**`-3.18%`**) | `1,041.9` / `1,064.7` (**`-22.8`**) | `1,416` / `1,416` (`+0`) | `[4.22, 3.96, 3.28]` / `[4.8, 3.72, 3.3]` |
| `t3-web` | `fast` | `0.9708` / `0.7353` (`+32.03%`)* | `5.1167` / `4.5776` (`+11.78%`) | `709.5` / `705.8` (`+3.7`) | `1,750` / `1,759` (`-9`) | `[3.25, 3.25, 3.31]` / `[3.25, 3.25, 3.25]` |
| `t3-web` | `default` | `1.2980` / `1.3202` (`-1.68%`) | `4.1193` / `4.2069` (`-2.08%`) | `703.2` / `705.8` (`-2.6`) | `1,759` / `1,758` (`+1`) | `[3.31, 3.29, 3.18]` / `[3.29, 3.29, 3.29]` |
| `t3-web` | `single` | `2.3259` / `2.3955` (`-2.91%`) | `2.3623` / `2.4338` (`-2.94%`) | `619.4` / `627.2` (`-7.8`) | `1,760` / `1,760` (`+0`) | `[3.01, 2.93, 2.77]` / `[3.01, 2.93, 2.77]` |
| `excalidraw` | `fast` | `0.2817` / `0.2828` (`-0.39%`) | `1.3311` / `1.4435` (**`-7.79%`**) | `315.0` / `319.0` (`-4.0`) | `453` / `454` (`-1`) | `[2.63, 2.63, 2.63]` / `[2.63, 2.63, 2.63]` |
| `excalidraw` | `default` | `0.3891` / `0.4081` (`-4.66%`) | `1.1509` / `1.1536` (`-0.23%`) | `301.6` / `303.1` (`-1.5`) | `459` / `460` (`-1`) | `[2.63, 2.82, 2.82]` / `[2.63, 2.82, 2.82]` |
| `excalidraw` | `single` | `0.7309` / `0.7509` (`-2.66%`) | `0.7471` / `0.7649` (`-2.33%`) | `250.0` / `255.5` (`-5.5`) | `469` / `470` (`-1`) | `[2.82, 2.67, 2.67]` / `[2.82, 2.82, 2.67]` |
| `sentry` | `fast` | `1.1894` / `1.1788` (`+0.90%`) | `9.2487` / `9.0985` (`+1.65%`) | `1,187.0` / `1,190.3` (`-3.3`) | `6,380` / `6,436` (**`-56`**) | `[3.26, 3.26, 3.8]` / `[3.26, 3.26, 3.8]` |
| `sentry` | `default` | `1.6529` / `1.6468` (`+0.37%`) | `6.9525` / `6.9463` (`+0.09%`) | `1,171.1` / `1,164.9` (`+6.2`) | `6,381` / `6,438` (**`-57`**) | `[3.98, 3.98, 4.14]` / `[3.98, 4.14, 4.14]` |
| `sentry` | `single` | `5.0163` / `5.3054` (**`-5.45%`**) | `5.0525` / `5.2389` (`-3.56%`) | `1,157.6` / `1,172.2` (**`-14.6`**) | `6,393` / `6,457` (**`-64`**) | `[3.87, 3.51, 3.03]` / `[3.64, 3.31, 3.12]` |
| `vscode` | `fast` | `2.0289` / `1.9799` (`+2.47%`) | `16.5845` / `16.0466` (`+3.35%`) | `1,750.5` / `1,750.8` (`-0.3`) | `8,186` / `8,203` (`-17`) | `[3.28, 3.82, 3.59]` / `[3.28, 3.82, 3.82]` |
| `vscode` | `default` | `3.0736` / `3.0811` (`-0.24%`) | `13.3155` / `13.2808` (`+0.26%`) | `1,750.0` / `1,761.8` (`-11.8`) | `8,189` / `8,201` (`-12`) | `[3.73, 3.83, 4.24]` / `[3.73, 3.83, 4.22]` |
| `vscode` | `single` | `9.9126` / `10.5036` (**`-5.63%`**) | `9.6470` / `10.4856` (**`-8.00%`**) | `1,864.6` / `1,976.4` (**`-111.8`**) | `8,183` / `8,192` (`-9`) | `[3.15, 2.7, 2.44]` / `[3.46, 2.9, 2.22]` |

*\*`t3-web --fast` hit intermittent parallel `TS2859=[1,1,0]`, `errs=[1750, 1753, 1757]`, `wall=[0.9864, 0.9708, 0.7425]`s vs `TS2859=[0,0,0]` in `94417fe`.*

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0179` | `0.0361` | **`0.496x`** | `66.4` | `105.4` | **`0.630x`** | `1.85` |
| `t3-shared` | `0.0190` | `0.0364` | **`0.522x`** | `74.8` | `121.5` | **`0.616x`** | `1.79` |
| `typeorm` | `0.0410` | `0.0883` | **`0.464x`** | `95.0` | `180.8` | **`0.525x`** | `1.79` |
| `t3-client-runtime` | `0.0217` | `0.0467` | **`0.465x`** | `76.1` | `150.4` | **`0.506x`** | `1.79` |
| `excalidraw` | `0.0264` | `0.0507` | **`0.521x`** | `81.3` | `164.3` | **`0.495x`** | `1.79` |
| `playwright` | `0.0322` | `0.0600` | **`0.537x`** | `105.4` | `191.9` | **`0.549x`** | `1.79` |
| `t3-mobile` | `0.0551` | `0.1037` | **`0.531x`** | `121.0` | `288.9` | **`0.419x`** | `1.79` |
| `t3-web` | `0.0700` | `0.1257` | **`0.557x`** | `144.7` | `404.8` | **`0.357x`** | `1.79` |
| `t3-server` | `0.0837` | `0.1505` | **`0.556x`** | `172.6` | `459.8` | **`0.375x`** | `2.12` |
| `sentry` | `0.1435` | `0.2426` | **`0.592x`** | `247.4` | `725.5` | **`0.341x`** | `2.12` |
| `vscode` | `0.2026` | `0.4189` | **`0.484x`** | `274.5` | `1,438.9` | **`0.191x`** | `2.12` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `46.8K` / `72.4K` | `84.5K` / `244.8K` | `0.013+0.005` vs `0.025` | **`0.033`** / `0.034` | `16,288` / `864` | **`0.980x`** (`+1.96%`, `l1=2.03`) |
| `t3-shared` | `191.7K` / `187.1K` | `556.7K` / `761.8K` | `0.016+0.007` vs `0.031` | `0.097` / `0.072` | `25,042` / `936` | **`0.904x`** (`+9.60%`, `l1=2.03`) |
| `typeorm` | `225.9K` / `176.1K` | `357.1K` / `313.2K` | `0.025+0.016` vs `0.049` | `0.125` / `0.119` | `28,426` / `1,046` | **`0.938x`** (`+6.17%`, `l1=2.03`) |
| `t3-client-runtime` | `309.8K` / `326.5K` | `708.3K` / `2.83M` | `0.022+0.011` vs `0.038` | `0.176` / `0.167` | `31,665` / `1,021` | **`0.906x`** (`+9.41%`, `l1=2.67`) |
| `excalidraw` | `163.6K` / `213.5K` | `158.7K` / `540.3K` | `0.024+0.012` vs `0.044` | `0.209` / `0.135` | `28,143` / `987` | **`0.905x`** (`+9.48%`, `l1=2.67`) |
| `playwright` | `226.1K` / `358.9K` | `289.3K` / `605.3K` | `0.034+0.018` vs `0.053` | `0.135` / `0.121` | `27,993` / `1,100` | **`0.947x`** (`+5.27%`, `l1=2.54`) |
| `t3-mobile` | `430.9K` / `535.3K` | `879.8K` / `3.26M` | `0.052+0.028` vs `0.094` | `0.259` / `0.239` | `47,636` / `38,824` | **`0.950x`** (`+5.00%`, `l1=2.54`) |
| `t3-web` | `653.3K` / `746.0K` | `1.05M` / `4.35M` | `0.077+0.041` vs `0.133` | `0.569` / `0.387` | `92,292` / `100,797` | **`0.934x`** (`+6.62%`, `l1=2.73`) |
| `t3-server` | `1.60M` / `1.42M` | `2.94M` / `10.13M` | `0.090+0.052` vs `0.139` | `1.311` / `0.714` | `198,609` / `197,679` | **`0.947x`** (`+5.30%`, `l1=3.25`) |
| `sentry` | `1.10M` / `1.90M` | `1.19M` / `5.86M` | `0.144+0.085` vs `0.220` | **`0.785`** / `1.121` | `248,072` / `322,633` | **`0.943x`** (`+5.72%`, `l1=4.21`) |
| `vscode` | `2.01M` / `2.87M` | `1.51M` / `3.65M` | `0.274+0.170` vs `0.384` | **`1.361`** / `1.752` | `474,635` / `551,647` | **`0.965x`** (`+3.48%`, `l1=4.83`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `94417fe`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `sig_inst` (`cnt`/`cap`, LF%) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `984.6` | **`862.3`** (`-9.80`) | `223.37` (`+0.49`) | `1,604,879`/`50.00` | `767,359`/`21.00` (`+0.50`) | `8,923`/`65,536` (`13.6%`) | `41,576`/`262,144` (`15.9%`) | `282,619`/`524,288` (`53.9%`) | `6.10` |
| `t3-server_default` | `985.3` | **`916.1`** (`-22.90`) | `220.43` (`-0.56`) | `1,573,391`/`50.00` | `759,455`/`20.50` (`-0.50`) | `9,568`/`65,536` (`14.6%`) | `60,877`/`262,144` (`23.2%`) | `280,582`/`524,288` (`53.5%`) | `6.10` |
| `t3-web_fast` | `684.0` | **`648.8`** (`-21.30`) | `95.88` (`+0.00`) | `650,255`/`20.00` | `264,783`/`7.00` (`+0.00`) | `3,595`/`32,768` (`11.0%`) | `39,519`/`262,144` (`15.1%`) | `118,919`/`524,288` (`22.7%`) | `5.31` |
| `t3-web_default` | `685.8` | **`672.9`** (`-20.90`) | `104.58` (`+0.50`) | `674,575`/`22.00` | `263,567`/`7.00` (`+0.50`) | `4,178`/`32,768` (`12.8%`) | `94,474`/`262,144` (`36.0%`) | `119,113`/`524,288` (`22.7%`) | `4.97` |
| `excalidraw_fast` | `318.9` | `274.7` (`+1.90`) | `27.07` (`+0.69`) | `164,367`/`5.50` | `42,959`/`1.50` (`+0.00`) | `1,259`/`32,768` (`3.8%`) | `7,590`/`262,144` (`2.9%`) | `22,918`/`131,072` (`17.5%`) | `4.97` |
| `sentry_fast` | `1,178.1` | `1,118.1` (`-6.00`) | `171.50` (`-0.38`) | `1,099,535`/`34.00` | `296,431`/`9.00` (`-0.50`) | `3,864`/`65,536` (`5.9%`) | `15,398`/`524,288` (`2.9%`) | `124,257`/`524,288` (`23.7%`) | `4.97` |
| `sentry_default` | `1,154.8` | **`1,135.9`** (`-18.60`) | `168.50` (`-0.07`) | `1,072,911`/`34.00` | `290,943`/`8.50` (`+0.00`) | `4,477`/`65,536` (`6.8%`) | `28,523`/`524,288` (`5.4%`) | `123,019`/`524,288` (`23.5%`) | `4.97` |
| `vscode_fast` | `1,738.1` | `1,243.7` (`-3.50`) | `259.30` (`+0.00`) | `2,008,847`/`62.00` | `430,975`/`9.50` (`+0.00`) | `8,403`/`65,536` (`12.8%`) | `102,978`/`524,288` (`19.6%`) | `232,438`/`524,288` (**`44.3%`**) | `4.89` |
| `vscode_default` | `1,742.0` | `1,287.1` (`-1.10`) | `256.86` (`+0.00`) | `1,996,559`/`62.00` | `428,895`/`9.50` (`+0.00`) | `9,831`/`65,536` (`15.0%`) | `188,729`/`524,288` (`36.0%`) | `230,364`/`524,288` (`43.9%`) | `4.89` |

Kestrel creates fewer types than `ts-rattle` on **`8/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`3/11`** repos (`trpc-server`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `573a1f4` confirm `checker__fast_worker_loop` stays compact (`4,867 B`), `checker__Checker__check_unused_in_node` remains fused (`0 B`), `vscode` `fast_simple_mapper` load dropped **`88.7% -> 44.3%`**, and every `sig_inst` table is **`<= 15.0%`** load factor. Top remaining targets:

1. **`t3-server` `--fast` (`1.705x`) and `--singleThreaded` (`1.821x`) gap:** Top checker CPU samples in `--fast` are `infer_types_memo_try` (`1.61%`), `instantiate_type_slow` (`1.60%`), `check_expression_worker` (`1.50%`), and `infer_instantiate_lazy_sig_type_slow` (`1.16%`). In `--singleThreaded`, `check_expression_worker` (`2.13%`), `check_property_access` (`1.52%`), `try_resolve_signature` (`1.47%`), `create_array_mapper_local` (`1.45%`), and `instantiate_type_slow` (`1.43%`) lead.
2. **Shared pair cache lookup overhead & name resolution:** With `fast_simple_mapper` now uniformly `524,288` slots for `size_hint > 600K` (`vscode` `44.3%` load, `t3-server` `53.9%`, `sentry` `23.7%`, `t3-web` `22.7%`), `FastSharedPairCache__insert_or_get_slow` accounts for `2.71%` on `excalidraw --fast`, `2.41%` on `t3-web --fast`, `1.45%` on `sentry --fast`, and `1.01%` on `t3-server --fast`; `resolve_name_atom` is `1.85%` on `vscode --fast` (`2.75%` ST) and `1.79%` on `excalidraw --fast`.
3. **OS syscalls & allocator internals:** `libc:syscall` is `3.02%` (`t3-server --fast`), `4.73%` (`excalidraw --fast`), `5.57%` (`vscode --fast`), `6.58%` (`sentry --fast`), and `7.33%` (`t3-web --fast`); `libc:[internal]` accounts for `2.35%-5.37%` across large repos.
4. **Remaining correctness & determinism items:** The 500-case TypeScript compiler corpus reaches `490/500` (`98.0%`) vs TypeScript 7.2-dev and `488/500` (`97.6%`) vs `tsc 7.1.2` with `0` crashes and `0` timeouts. `trpc-server` reports `0` errors across all 3 modes. On `t3-web`, `default` hit `TS2859=[1,0,0]` in the main matrix and head-to-head `--fast` hit intermittent parallel `TS2859=[1,1,0]` (`0.9708s` med vs `0.7353s`). Minor parallel error-count variance remains on `excalidraw` (`453-454` `--fast`, `453-458` `default`), `playwright` (`355-356` `--fast`), `t3-web` (`1,754-1,759` `--fast`, `1,744-1,759` `default`), `sentry` (`6,375-6,380` `--fast`, `6,377-6,382` `default`), and `vscode` (`8,190-8,199` `--fast`, `8,187-8,217` `default`).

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
