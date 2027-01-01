# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.14-preview.1`** (`main @ c271099`, `2027-01-01`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`c271099`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a disjoint corpus of 7 separate repositories: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, all 14 profile runs clean across `--fast` and `--singleThreaded`, `0` panics, `2,103,336 B` profile data covering `7,547` functions, `147,039` blocks, and `3.36B` total count vs `3.15B` in `573a1f4`).
  - Profile-guided stripped binary (`c271099`): **`7,708,448 B`** (`8,019,608 B` unstripped; `.text = 6,455,235 B`, `.data = 520 B`, `.bss = 154,432 B`, `sha256: 299f47374d2c8630e695f524000f2a1c610ac14d051926a759b1ef0bd2931d67`).
  - Standard ThinLTO + `jemalloc` stripped binary (`c271099`): **`6,508,320 B`** (`6,789,496 B` unstripped; `.text = 5,283,811 B`, `.data = 520 B`, `.bss = 154,432 B`; PGO `.text` delta `+1,171,424 B`, `+22.2%`).
  - Key PGO symbol sizes (`573a1f4 -> c271099`): `checker__fast_worker_loop` **`4,888 B`** (`4,911 B` standard ThinLTO, vs `4,867 B`); `checker__Checker__resolve_sig_inferred_targs` **`6,071 B`** (`2,662 B` standard, vs `6,226 B`); `checker__Checker__collect_unused_refs_in_node` **`12,229 B`** (`3,823 B` standard, vs `11,844 B`); `checker__Checker__check_unused_in_node` **`0 B`** (fused); `checker__Checker__check_unused_identifiers_in_file` **`1,934 B`** (`1,844 B` standard, vs `2,002 B`); `checker__append_mapper_pairs` **`814 B`** (`740 B` standard); `checker__FastSharedPairCache__insert_or_get_slow` **`368 B`** (`331 B` standard); `checker__wim_build_key` **`373 B`** (`381 B` standard); `checker__Checker__get_property_of_type_ex_depth` **`1,004 B`** (`914 B` standard); `checker__Checker__resolve_symbol_with_meaning_nonshared` **`1,198 B`** (`1,730 B` standard); `checker__Checker__get_type_at_flow_node_walk` **`5,785 B`** (`3,510 B` standard); `checker__Checker__check_expression_worker` **`443 B`** (`389 B` standard); `parser__Parser__parse_primary_expression` **`16,894 B`** (`265 B` standard); `checker__Checker__infer_types_memo_try` **`1,505 B`** (`1,104 B` standard); `checker__Checker__infer_from_signature_lazy_params_slow` **`13,092 B`** (`2,685 B` standard); `checker__Checker__get_call_signatures_of_type` **`1,594 B`** (`1,778 B` standard). Top `.text` symbols: `checker__Checker__apply_mapped_transform_checked` (`41,368 B`), `checker__Checker__check_function_expression` (`32,783 B`), `checker__Checker__narrow_type_by_value_equality` (`28,155 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.2176s`** (`1,432` errors, vs `0.2623s`/`1,410` at `573a1f4`); `zod --singleThreaded` finished in **`1.7854s`** (`1,467` errors, vs `1.5130s`/`1,462`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--noCheck --fast`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at `load 1.04 -> 2.00` (`4.0 -> 4.9 GiB` available RAM), extra checks (`--noCheck`, PGO vs standard `-prod`) at `load 2.00 -> 5.29` (`4.9 -> 5.0 GiB` available), and direct head-to-head vs `v0.7.13-preview.1` (`573a1f4`) at `load 5.29 -> 1.59` (`5.0 -> 3.5 GiB` available). One spiked cell was rerun once (initial raw rounds preserved): `vscode_fast` (initial K=`[3.1042, 3.2319, 1.9276]`s, R=`[3.0483, 2.0516, 2.2640]`s, `load1=[3.23, 3.61, 3.96]` / `[3.23, 3.61, 4.45]`; rerun `2.5835s` vs `2.0693s`, `1.248x`, `load1=5.67` / `6.10`). Direct head-to-head vs `v0.7.13-preview.1` on `vscode --fast` (lower load `3.58`/`3.52`) improved **`-4.75%` wall / `-5.86%` CPU** (`1.9338s` vs `2.0303s`).
  - Side-by-side rivals measured at `c271099`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`c271099`)

| Mode | Wall Wins vs `ts-rattle` (`573a1f4 -> c271099`) | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`573a1f4 -> c271099`) | Geomean `K/R` RSS (`573a1f4 -> c271099`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`6/11 -> 6/11`** | **`9/11`** | `0.9399x ->` **`0.9074x`** | `0.8006x ->` **`0.7976x`** | vs `Bun 1.5.0`: **`8/11` wall wins (`0.8270x`, up from `7/11` / `0.8657x`)**, `0/11` RSS (`1.2401x`); vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.3154x`), `8/8` RSS (`0.4700x`)** |
| **`--fast`** | **`2/11 -> 2/11`** | **`6/11`** | `1.1758x -> 1.1793x` | `0.9836x -> 0.9869x` | Wins: **`trpc-server` (`0.991x`)**, **`sentry` (`0.836x`)** (`vscode` `1.248x` load spike in matrix; `-4.75%` head-to-head) |
| **`--singleThreaded`** | **`7/11 -> 7/11`** | **`6/11`** | `1.0360x ->` **`1.0181x`** | `0.9749x ->` **`0.9723x`** | Wins: **`trpc-server` (`0.985x`)**, **`typeorm` (`0.890x`)**, **`excalidraw` (`0.958x`)**, **`playwright` (`0.909x`)**, **`t3-mobile` (`0.963x`)**, **`sentry` (`0.768x`)**, **`vscode` (`0.963x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3864x`), `8/8` RSS (`0.5746x`)** |
| **`--noCheck --fast`** | **`11/11`** | **`11/11`** | `0.5189x ->` **`0.4934x`** (under half, `2.03x` faster) | `0.4338x ->` **`0.4303x`** (`2.32x` less RAM) | All 11 repos (`0.444x-0.538x` wall, `0.192x-0.624x` RSS) |
| **PGO vs Standard ThinLTO (`--fast`)** | **`11/11`** | — | `0.9379x ->` **`0.9204x`** | `1.0078x -> 1.0078x` | All **`11/11`** faster (`+0.85%` to `+11.26%`) |

- **Synthetic conformance (500 cases, normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** matching `ts-rust` (TypeScript 7.2-dev); **`488 / 500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** matching `tsc 7.1.2`.
- **`t3-web` parallel `TS2859`:** Resolved — **`0/38` recorded parallel runs** (`0/6` main matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.13-preview.1`; `0/47` including `--singleThreaded`). `sentry` holds `TS2859=41` parity across all 3 modes.
- **`ASan+UBSan` (no `jemalloc`):** **`9 / 9` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`0.97s`), `excalidraw --singleThreaded` (`13.52s`), `excalidraw --fast` (`3.44s`), `t3-web --fast` (`10.88s`), `t3-server --fast` (`23.91s`), `sentry --fast` (`15.63s`), `vscode --fast` (`26.13s`), `typeUsedAsValueError.ts --strict false` (`0.25s`), and `zod --fast` (`5.36s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `c271099`).

---

## 3. Full 11-Repo Benchmark Matrix (`c271099`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0679`/`0.0685` (**`0.991x`**) | `0.0718`/`0.0693` (`1.036x`) | `0.1268s`, `115.5M`, `e=0` | `0.1872s`/`179.8M` / `0.3573s`/`149.3M` | `0.1579`/`0.1603` (**`0.985x`**) | `162.9`/`138.9`/`111.2` vs `125.6`/`130.9`/`106.9` | `0` / `0` / `0` | `1.04`/`1.04`/`1.20` |
| `t3-shared` | 781 | 432,149 | `0.1367`/`0.1124` (`1.216x`) | `0.1537`/`0.2042` (**`0.753x`**) | `0.2099s`, `177.8M`, `e=0` | `0.6332s`/`410.6M` / `1.0639s`/`315.2M` | `0.4069`/`0.3824` (`1.064x`) | `247.0`/`219.6`/`180.5` vs `215.3`/`248.7`/`182.8` | `9` / `9` / `9` | `1.90`/`1.90`/`1.76` |
| `typeorm` | 3,568 | 386,097 | `0.1993`/`0.1801` (`1.107x`) | `0.2410`/`0.2296` (`1.050x`) | `0.2486s`, `171.4M`, `e=0` | `0.7143s`/`478.4M` / `1.7554s`/`369.0M` | `0.6240`/`0.7007` (**`0.890x`**) | `296.9`/`268.1`/`222.8` vs `251.5`/`261.2`/`217.0` | `194` / `194` / `201` | `1.70`/`1.89`/`2.37` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2255`/`0.2063` (`1.093x`) | `0.2825`/`0.4368` (**`0.647x`**) | `0.4992s`, `240.1M`, `e=0` | `1.2979s`/`785.7M` / `1.9478s`/`434.6M` | `0.8420`/`0.7390` (`1.139x`) | `301.4`/`273.6`/`240.7` vs `309.6`/`442.9`/`260.9` | `632` / `632` / `632` | `2.26`/`3.47`/`4.10` |
| `excalidraw` | 1,504 | 449,971 | `0.2700`/`0.1829` (`1.476x`) | `0.3939`/`0.3189` (`1.235x`) | `0.3442s`, `231.6M`, `e=0` | `0.9549s`/`696.3M` / `2.0219s`/`484.8M` | `0.7144`/`0.7455` (**`0.958x`**) | `315.7`/`303.4`/`250.1` vs `287.4`/`315.3`/`241.0` | `453` / `452-456` / `469` | `3.41`/`3.46`/`3.12` |
| `playwright` | 1,527 | 586,655 | `0.2062`/`0.1793` (`1.150x`) | `0.2559`/`0.2928` (**`0.874x`**) | `0.3234s`, `255.9M`, `e=0` | `0.7889s`/`629.7M` / `1.7282s`/`473.6M` | `0.6321`/`0.6952` (**`0.909x`**) | `343.3`/`326.2`/`279.2` vs `319.2`/`359.4`/`268.8` | `355-356` / `354-356` / `356` | `2.79`/`2.65`/`2.35` |
| `t3-mobile` | 3,893 | 878,179 | `0.3685`/`0.3469` (`1.062x`) | `0.5668`/`0.7426` (**`0.763x`**) | `0.5715s`, `405.0M`, `e=0` | `2.0991s`/`1,403.7M` / `3.4394s`/`834.0M` | `1.3161`/`1.3665` (**`0.963x`**) | `491.3`/`462.7`/`423.6` vs `525.3`/`743.0`/`449.0` | `943` / `943` / `943` | `2.32`/`3.18`/`3.03` |
| `t3-web` | 5,396 | 1,234,716 | `0.7183`/`0.5328` (`1.348x`) | `1.2587`/`1.0405` (`1.210x`) | `0.9301s`, `590.5M`, `e=0` | `3.1768s`/`1,783.9M` / `5.8939s`/`1,147.5M` | `2.2805`/`2.1875` (`1.042x`) | `712.5`/`709.0`/`618.5` vs `755.3`/`984.9`/`652.7` | `1,757-1,760` / `1,755-1,759` / `1,760` | `3.17`/`3.47`/`2.92` |
| `t3-server` | 3,107 | 1,458,241 | `1.4515`/`0.8759` (`1.657x`) | `1.9964`/`1.9678` (`1.014x`) | `1.4396s`, `804.9M`, `e=1` | *(>2500M cap)* | `6.3304`/`3.5787` (`1.769x`) | `1,016.1`/`1,014.3`/`1,044.8` vs `1,119.2`/`1,410.1`/`953.1` | `1,413` / `1,414` / `1,416` | `2.99`/`3.94`/`3.11` |
| `sentry` | 12,957 | 2,113,224 | `1.2080`/`1.4444` (**`0.836x`**) | `1.5594`/`2.3881` (**`0.653x`**) | `4.4132s`, `1,124.8M`, `e=1` | *(>2500M cap)* | `4.7023`/`6.1204` (**`0.768x`**) | `1,191.2`/`1,164.1`/`1,157.1` vs `1,601.1`/`1,691.0`/`1,368.6` | `6,373-6,374` / `6,371-6,379` / `6,393` | `3.20`/`4.58`/`3.95` |
| `vscode` | 11,014 | 3,753,164 | `2.5835`/`2.0693` (`1.248x`)* | `2.9628`/`3.0151` (**`0.983x`**) | `3.2430s`, `1,303.4M`, `e=0` | *(>2500M cap)* | `9.1918`/`9.5450` (**`0.963x`**) | `1,762.4`/`1,758.5`/`1,862.0` vs `2,453.2`/`2,435.2`/`2,204.8` | `8,178-8,196` / `8,190-8,199` / `8,183` | `5.67`/`6.58`/`3.73` |

*\*`vscode_fast` was rerun once after an initial load spike (`load1 5.67/6.10` in the rerun); direct head-to-head vs `v0.7.13-preview.1` improved `-4.75%` wall / `-5.86%` CPU (`1.9338s` vs `2.0303s`).*

### Direct Head-to-Head: `v0.7.14-preview.1` (`c271099`) vs `v0.7.13-preview.1` (`573a1f4`, 6 rounds per cell)

**Summary (15 core cells):** **`11/15` wall wins** (`0.9911x`), **`10/15` CPU wins** (`0.9894x`), **`11/15` RSS wins**. By mode: `--fast` `3/5` wall (`0.9917x`), `3/5` CPU (`0.9852x`), `4/5` RSS; `default` `4/5` wall (`0.9951x`), `3/5` CPU (`0.9958x`), `3/5` RSS; `--singleThreaded` **`4/5` wall (`0.9865x`), `4/5` CPU (`0.9872x`), `4/5` RSS**.

| Repo | Mode | `c271099` Wall / `573a1f4` Wall (Δ%) | `c271099` CPU / `573a1f4` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `TS2859` (`c27`/`573`) | `load1` med (`c27`/`573`) |
|---|---|---:|---:|---:|---:|---|---|
| `t3-server` | `fast` | `1.5182` / `1.4983` (`+1.33%`) | `12.1355` / `12.1175` (`+0.15%`) | `1,013.6` / `1,017.6` (`-4.0`) | `1,408` / `1,413` (`-5`) | `0/6` / `0/6` | `5.83` / `5.83` |
| `t3-server` | `default` | `2.0194` / `2.0402` (`-1.02%`) | `8.0452` / `8.1627` (`-1.44%`) | `1,012.1` / `1,015.3` (`-3.2`) | `1,414` / `1,415` (`-1`) | `0/6` / `0/6` | `6.11` / `6.05` |
| `t3-server` | `single` | `6.3342` / `6.3956` (`-0.96%`) | `6.3781` / `6.4560` (`-1.21%`) | `1,044.8` / `1,046.2` (`-1.4`) | `1,416` / `1,416` (`+0`) | `0/6` / `0/6` | `3.27` / `3.25` |
| `t3-web` | `fast` | `0.7255` / `0.7333` (`-1.06%`) | `4.4837` / `4.6034` (`-2.60%`) | `713.8` / `719.1` (`-5.3`) | `1,757` / `1,758` (`-1`) | **`0/6`** / `1/6` | `2.79` / `2.69` |
| `t3-web` | `default` | `1.2839` / `1.3076` (**`-1.81%`**) | `4.1416` / `4.1066` (`+0.85%`) | `711.0` / `711.7` (`-0.7`) | `1,757` / `1,760` (`-3`) | **`0/6`** / `1/6` | `3.09` / `3.05` |
| `t3-web` | `single` | `2.3130` / `2.3233` (`-0.44%`) | `2.3455` / `2.3534` (`-0.34%`) | `623.1` / `622.5` (`+0.6`) | `1,760` / `1,760` (`+0`) | `0/6` / `0/6` | `3.08` / `3.08` |
| `excalidraw` | `fast` | `0.2775` / `0.2741` (`+1.24%`) | `1.4207` / `1.3853` (`+2.56%`) | `317.7` / `314.9` (`+2.8`) | `453` / `453` (`+0`) | `0/6` / `0/6` | `3.12` / `3.12` |
| `excalidraw` | `default` | `0.4010` / `0.3822` (`+4.92%`) | `1.1565` / `1.1263` (`+2.68%`) | `303.2` / `301.4` (`+1.8`) | `460` / `458` (`+2`) | `0/6` / `0/6` | `2.95` / `2.95` |
| `excalidraw` | `single` | `0.7271` / `0.7250` (`+0.29%`) | `0.7419` / `0.7393` (`+0.35%`) | `248.9` / `249.1` (`-0.2`) | `469` / `469` (`+0`) | `0/6` / `0/6` | `2.65` / `2.65` |
| `sentry` | `fast` | `1.1284` / `1.1376` (`-0.81%`) | `8.8765` / `9.0062` (`-1.44%`) | `1,193.9` / `1,200.8` (`-6.9`) | `6,370` / `6,371` (`-1`) | `41` / `41` | `3.08` / `3.07` |
| `sentry` | `default` | `1.4907` / `1.5225` (`-2.09%`) | `6.4230` / `6.5562` (`-2.03%`) | `1,191.1` / `1,184.2` (`+6.9`) | `6,377` / `6,380` (`-3`) | `41` / `41` | `3.55` / `3.53` |
| `sentry` | `single` | `4.5880` / `4.7144` (**`-2.68%`**) | `4.7172` / `4.8426` (`-2.59%`) | `1,164.5` / `1,166.0` (`-1.5`) | `6,393` / `6,393` (`+0`) | `41` / `41` | `2.52` / `2.52` |
| `vscode` | `fast` | `1.9338` / `2.0303` (**`-4.75%`**) | `15.7589` / `16.7405` (**`-5.86%`**) | `1,759.0` / `1,765.0` (`-6.0`) | `8,189` / `8,182` (`+7`) | `0/6` / `0/6` | `3.58` / `3.52` |
| `vscode` | `default` | `2.9363` / `3.0044` (`-2.27%`) | `12.7956` / `13.0690` (`-2.09%`) | `1,746.6` / `1,755.2` (`-8.6`) | `8,197` / `8,186` (`+11`) | `0/6` / `0/6` | `4.39` / `4.38` |
| `vscode` | `single` | `9.1921` / `9.4695` (**`-2.93%`**) | `9.3990` / `9.6465` (`-2.57%`) | `1,863.2` / `1,878.4` (**`-15.2`**) | `8,183` / `8,183` (`+0`) | `0/6` / `0/6` | `2.25` / `2.21` |

### `--noCheck --fast` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0170` | `0.0343` | **`0.496x`** | `65.2` | `104.5` | **`0.624x`** | `2.00` |
| `t3-shared` | `0.0193` | `0.0372` | **`0.519x`** | `73.9` | `119.7` | **`0.617x`** | `2.00` |
| `typeorm` | `0.0403` | `0.0907` | **`0.444x`** | `95.8` | `179.2` | **`0.535x`** | `2.00` |
| `t3-client-runtime` | `0.0219` | `0.0459` | **`0.477x`** | `72.5` | `147.9` | **`0.490x`** | `2.00` |
| `excalidraw` | `0.0258` | `0.0517` | **`0.499x`** | `82.4` | `164.6` | **`0.501x`** | `2.00` |
| `playwright` | `0.0323` | `0.0611` | **`0.529x`** | `106.1` | `192.0` | **`0.553x`** | `2.00` |
| `t3-mobile` | `0.0546` | `0.1015` | **`0.538x`** | `119.4` | `288.5` | **`0.414x`** | `1.92` |
| `t3-web` | `0.0688` | `0.1482` | **`0.464x`** | `145.3` | `418.7` | **`0.347x`** | `1.92` |
| `t3-server` | `0.0783` | `0.1551` | **`0.505x`** | `172.8` | `475.8` | **`0.363x`** | `1.92` |
| `sentry` | `0.1305` | `0.2665` | **`0.490x`** | `247.2` | `738.9` | **`0.335x`** | `1.93` |
| `vscode` | `0.2108` | `0.4431` | **`0.476x`** | `276.6` | `1,439.5` | **`0.192x`** | `1.93` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Standard (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `47.6K` / `73.5K` | `86.5K` / `245.5K` | `0.013+0.005` vs `0.025` | **`0.033`** / `0.035` | `14,518` / `890` | **`0.992x`** (`+0.85%`, `l1=2.81`) |
| `t3-shared` | `192.8K` / `196.0K` | `575.7K` / `802.4K` | `0.017+0.007` vs `0.032` | `0.096` / `0.073` | `23,449` / `949` | **`0.889x`** (`+11.14%`, `l1=2.81`) |
| `typeorm` | `224.6K` / `176.1K` | `354.7K` / `312.9K` | `0.026+0.016` vs `0.052` | **`0.105`** / `0.127` | `28,374` / `1,048` | **`0.899x`** (`+10.06%`, `l1=2.81`) |
| `t3-client-runtime` | `307.2K` / `326.1K` | `705.7K` / `2.83M` | `0.021+0.010` vs `0.041` | `0.179` / `0.162` | `33,233` / `1,031` | **`0.891x`** (`+10.92%`, `l1=2.91`) |
| `excalidraw` | `162.8K` / `210.6K` | `157.4K` / `538.3K` | `0.026+0.014` vs `0.042` | `0.206` / `0.126` | `29,519` / `1,011` | **`0.905x`** (`+9.50%`, `l1=2.91`) |
| `playwright` | `226.1K` / `352.2K` | `290.2K` / `591.8K` | `0.030+0.015` vs `0.049` | **`0.128`** / `0.137` | `31,929` / `1,101` | **`0.943x`** (`+5.68%`, `l1=2.91`) |
| `t3-mobile` | `439.3K` / `535.6K` | `905.0K` / `3.24M` | `0.051+0.027` vs `0.091` | `0.248` / `0.245` | `45,052` / `1,192` | **`0.887x`** (`+11.26%`, `l1=2.84`) |
| `t3-web` | `644.4K` / `745.1K` | `1.05M` / `4.38M` | `0.076+0.040` vs `0.132` | `0.522` / `0.390` | `43,602` / `1,337` | **`0.966x`** (`+3.43%`, `l1=2.93`) |
| `t3-server` | `1.60M` / `1.41M` | `2.95M` / `10.13M` | `0.090+0.055` vs `0.146` | `1.334` / `0.780` | `74,651` / `38,150` | **`0.905x`** (`+9.46%`, `l1=3.34`) |
| `sentry` | `1.10M` / `1.91M` | `1.20M` / `5.86M` | `0.146+0.085` vs `0.246` | **`0.716`** / `1.211` | `141,038` / `219,101` | **`0.929x`** (`+7.10%`, `l1=4.09`) |
| `vscode` | `2.02M` / `2.88M` | `1.51M` / `3.66M` | `0.773+0.444` vs `0.422` | **`1.473`** / `1.693` | `364,536` / `448,363` | **`0.924x`** (`+7.56%`, `l1=4.41`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `573a1f4`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `sig_inst` (`cnt`/`cap`, LF%) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `1,013.1` | `880.4` (`+18.10`) | `223.37` (`+0.00`) | `1,604,111`/`50.00` | `769,247`/`21.00` (`+0.00`) | `8,866`/`65,536` (`13.5%`) | `40,319`/`262,144` (`15.4%`) | `275,997`/`524,288` (`52.6%`) | `7.22` |
| `t3-server_default` | `1,015.7` | `938.6` (`+22.50`) | `218.30` (`-2.13`) | `1,571,599`/`48.00` | `758,527`/`20.50` (`+0.00`) | `9,656`/`65,536` (`14.7%`) | `39,762`/`262,144` (`15.2%`) | `279,778`/`524,288` (`53.4%`) | `7.44` |
| `t3-web_fast` | `721.7` | `676.8` (`+28.00`) | `95.82` (`-0.06`) | `643,855`/`20.00` | `264,831`/`7.00` (`+0.00`) | `3,583`/`32,768` (`10.9%`) | `38,753`/`262,144` (`14.8%`) | `118,878`/`524,288` (`22.7%`) | `6.92` |
| `t3-web_default` | `711.1` | `697.1` (`+24.20`) | `104.64` (`+0.06`) | `674,831`/`22.00` | `262,335`/`7.00` (`+0.00`) | `4,335`/`32,768` (`13.2%`) | `94,095`/`262,144` (`35.9%`) | `119,083`/`524,288` (`22.7%`) | `6.92` |
| `excalidraw_fast` | `319.6` | `277.7` (`+3.00`) | `26.38` (`-0.69`) | `163,087`/`5.00` | `43,135`/`1.50` (`+0.00`) | `1,259`/`32,768` (`3.8%`) | `6,924`/`262,144` (`2.6%`) | `22,837`/`131,072` (`17.4%`) | `6.61` |
| `sentry_fast` | `1,195.0` | `1,144.7` (`+26.60`) | `172.00` (`+0.50`) | `1,098,255`/`34.00` | `298,079`/`9.50` (`+0.50`) | `3,855`/`65,536` (`5.9%`) | `15,803`/`262,144` (`6.0%`) | `124,392`/`524,288` (`23.7%`) | `6.61` |
| `sentry_default` | `1,176.3` | `1,152.5` (`+16.60`) | `168.63` (`+0.13`) | `1,073,679`/`34.00` | `291,199`/`8.50` (`+0.00`) | `4,459`/`65,536` (`6.8%`) | `27,695`/`262,144` (`10.6%`) | `123,050`/`524,288` (`23.5%`) | `6.61` |
| `vscode_fast` | `1,763.1` | `1,239.7` (`-4.00`) | `259.36` (`+0.06`) | `2,011,663`/`62.00` | `431,199`/`9.50` (`+0.00`) | `8,414`/`65,536` (`12.8%`) | `106,493`/`262,144` (`40.6%`) | `232,526`/`524,288` (`44.4%`) | `6.61` |
| `vscode_default` | `1,745.6` | `1,286.7` (`-0.40`) | `256.86` (`+0.00`) | `1,991,695`/`62.00` | `426,767`/`9.50` (`+0.00`) | `9,794`/`65,536` (`14.9%`) | `189,218`/`262,144` (`72.2%`) | `230,337`/`524,288` (`43.9%`) | `6.72` |

Kestrel creates fewer types than `ts-rattle` on **`9/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`5/11`** repos (`trpc-server`, `typeorm`, `playwright`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Limits

CPU sampling profiles at `c271099` confirm `checker__fast_worker_loop` stays compact (`4,888 B`), `checker__Checker__check_unused_in_node` remains fused (`0 B`), `vscode` `fast_simple_mapper` holds at `44.4%` load, and every `sig_inst` table is **`<= 14.9%`** load factor. Top remaining targets:

1. **`t3-server` `--fast` (`1.657x`) and `--singleThreaded` (`1.769x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`1.87%`), `build_signature_from_declaration_worker` (`1.34%`), `union_cmp_struct_top` (`1.21%`), `infer_types_dispatch` (`1.20%`), and `infer_from_signature_lazy_params_slow` (`1.15%`). In `--singleThreaded`, `instantiate_type_slow` (`1.76%`), `try_resolve_signature` (`1.48%`), `check_property_access` (`1.42%`), and `resolve_call_ex` (`1.41%`) lead.
2. **Shared pair cache lookup overhead & name resolution:** `FastSharedPairCache__insert_or_get_slow` accounts for `2.97%` on `excalidraw --fast`, `1.44%` on `t3-web --fast`, `1.12%` on `sentry --fast`, `0.87%` on `t3-server --fast`, and `0.79%` on `vscode --fast`; `resolve_name_atom` is `1.96%` on `vscode --fast` (`2.83%` ST) and `1.61%` on `excalidraw --fast`.
3. **OS syscalls & allocator internals:** `libc:syscall` is `2.16%` (`t3-server --fast`), `3.16%` (`vscode --fast`), `3.79%` (`excalidraw --fast`), `5.11%` (`sentry --fast`), and `6.00%` (`t3-web --fast`); `libc:[internal]` accounts for `2.80%-5.27%` and `jemalloc:[internal]` for `1.21%-2.04%` across large repos.
4. **Correctness, determinism & open GC issue:** Synthetic conformance reaches `490/500` (`98.0%`) matching `ts-rust` and `488/500` (`97.6%`) matching `tsc 7.1.2` with `0` crashes and `0` timeouts. `trpc-server` reports `0` errors across all 3 modes; `t3-web` parallel `TS2859` is resolved (`0/38` recorded parallel runs); `sentry` holds `TS2859=41` parity across all 3 modes. Minor parallel error-count variance remains on `excalidraw` (`452-456` `default`), `playwright` (`355-356` `--fast`, `354-356` `default`), `t3-web` (`1,757-1,760` `--fast`, `1,755-1,759` `default`), `sentry` (`6,373-6,374` `--fast`, `6,371-6,379` `default`), and `vscode` (`8,178-8,196` `--fast`, `8,190-8,199` `default`). A `-gc boehm` parallel-mark collector issue remains open for investigation (release binaries build with `-gc none -d use_jemalloc`).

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
