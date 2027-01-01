# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.15-preview.1`** (`main @ c9283bf`, `2027-01-01`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`c9283bf`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a disjoint corpus of 7 separate repositories: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, all 14 profile runs clean across `--fast` and `--singleThreaded`, `0` panics, `2,112,192 B` profile data covering `7,555` functions, `147,963` blocks, and `3.30B` total count vs `3.36B` in `c271099`).
  - Profile-guided stripped binary (`c9283bf`): **`7,778,088 B`** (`8,090,040 B` unstripped; `.text = 6,520,147 B`, `.data = 520 B`, `.bss = 154,432 B`, `sha256: 91961758fb50c05cb78a8982351ae793e1fdbf94164fe22b922c874b9a643529`).
  - Standard ThinLTO + `jemalloc` stripped binary (`c9283bf`): **`6,532,904 B`** (`6,814,912 B` unstripped; `.text = 5,309,027 B`, `.data = 520 B`, `.bss = 154,432 B`; PGO `.text` delta `+1,211,120 B`, `+22.8%`).
  - Key PGO symbol sizes (`c271099 -> c9283bf`): `checker__fast_worker_loop` **`5,037 B`** (`4,911 B` standard ThinLTO, vs `4,888 B`); `checker__Checker__resolve_sig_inferred_targs` **`6,066 B`** (`2,662 B` standard, vs `6,071 B`); `checker__Checker__collect_unused_refs_in_node` **`11,327 B`** (`3,269 B` standard, vs `12,229 B`); `checker__Checker__check_unused_in_node` **`0 B`** (fused); `checker__Checker__check_unused_identifiers_in_file` **`1,929 B`** (`1,844 B` standard, vs `1,934 B`); `checker__append_mapper_pairs` **`823 B`** (`740 B` standard); `checker__FastSharedPairCache__insert_or_get_slow` **`378 B`** (`331 B` standard); `checker__wim_build_key` **`373 B`** (`381 B` standard); `checker__Checker__get_property_of_type_ex_depth` **`1,004 B`** (`914 B` standard); `checker__Checker__resolve_symbol_with_meaning_nonshared` **`1,198 B`** (`1,730 B` standard); `checker__Checker__get_type_at_flow_node_walk` **`5,887 B`** (`3,458 B` standard); `checker__Checker__check_expression_worker` **`451 B`** (`389 B` standard); `parser__Parser__parse_primary_expression` **`16,916 B`** (`265 B` standard); `checker__Checker__infer_types_memo_try` **`1,505 B`** (`1,104 B` standard); `checker__Checker__infer_from_signature_lazy_params_slow` **`12,854 B`** (`2,685 B` standard, vs `13,092 B`); `checker__Checker__get_call_signatures_of_type` **`1,600 B`** (`1,778 B` standard); `checker__TypeStore__publish_single_call_sig_member_fresh` **`814 B`** (`272 B` standard); `checker__Checker__union_cmp_struct_top` **`710 B`** (`702 B` standard); `checker__Checker__infer_types_dispatch` **`6,565 B`** (`942 B` standard); `program__read_os_source_fast_buf_opt` **`881 B`** (`991 B` standard). Top `.text` symbols: `checker__Checker__apply_mapped_transform_checked` (`48,506 B`), `checker__Checker__check_function_expression` (`33,042 B`), `checker__Checker__narrow_type_by_value_equality` (`28,155 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.1795s`** (`1,430` errors, vs `0.2176s`/`1,432` at `c271099`); `zod --singleThreaded` finished in **`1.8117s`** (`1,467` errors, vs `1.7854s`/`1,467`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--noCheck --fast`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at `load 1.12 -> 1.94` (`3.4 -> 3.5 GiB` available RAM), extra checks (`--noCheck`, PGO vs standard `-prod`) at `load 1.94 -> 6.19` (`3.5 -> 2.6 GiB` available), and direct head-to-head vs `v0.7.14-preview.1` (`c271099`) at `load 6.19 -> 1.81` (`2.6 -> 3.7 GiB` available). One spiked cell was rerun once (initial raw rounds preserved): `vscode_fast` (initial K=`[2.8201, 3.1304, 2.1339]`s, R=`[3.9955, 2.0454, 2.3258]`s, `load1=[4.12, 4.59, 4.3]` / `[3.52, 4.12, 4.3]`; rerun `2.6788s` vs `2.0642s`, `1.298x`, `load1=5.20`). Direct head-to-head vs `v0.7.14-preview.1` on `vscode --fast` (`load1 4.38`/`4.27`) improved **`-2.60%` wall / `-2.92%` CPU** (`1.9897s` vs `2.0428s`).
  - Side-by-side rivals measured at `c9283bf`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`c9283bf`)

| Mode | Wall Wins vs `ts-rattle` (`c271099 -> c9283bf`) | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`c271099 -> c9283bf`) | Geomean `K/R` RSS (`c271099 -> c9283bf`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`6/11 -> 6/11`** | **`9/11`** | `0.9074x ->` **`0.9003x`** | `0.7976x -> 0.8109x` | vs `Bun 1.5.0`: **`6/11` wall wins (`0.8430x`, `0/11` RSS `1.2594x`; `t3-mobile` got faster `0.5668s -> 0.5539s` for a `1.0004x` tie vs `0.5537s`)**; vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.3094x`), `8/8` RSS (`0.4896x`)** |
| **`--fast`** | **`2/11 -> 2/11`** | **`6/11`** | `1.1793x ->` **`1.1695x`** | `0.9869x -> 0.9928x` | Wins: **`trpc-server` (`0.966x`)**, **`sentry` (`0.830x`)** (`vscode` `1.298x` load spike in matrix; `-2.60%` head-to-head) |
| **`--singleThreaded`** | **`7/11 -> 7/11`** | **`6/11`** | `1.0181x ->` **`1.0167x`** | `0.9723x -> 0.9798x` | Wins: **`trpc-server` (`0.967x`)**, **`typeorm` (`0.875x`)**, **`excalidraw` (`0.957x`)**, **`playwright` (`0.890x`)**, **`t3-mobile` (`0.982x`)**, **`sentry` (`0.776x`)**, **`vscode` (`0.973x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3819x`), `8/8` RSS (`0.5805x`)** |
| **`--noCheck --fast`** | **`11/11`** | **`11/11`** | `0.4934x -> 0.5116x` (`1.95x` faster) | `0.4303x ->` **`0.4271x`** (`2.34x` less RAM) | All 11 repos (`0.470x-0.580x` wall, `0.196x-0.614x` RSS) |
| **PGO vs Standard ThinLTO (`--fast`)** | **`11/11`** | — | `0.9204x -> 0.9213x` | `1.0078x ->` **`1.0023x`** | All **`11/11`** faster (`+2.88%` to `+16.91%`) |

- **Synthetic conformance (500 cases, normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** matching `ts-rust` (TypeScript 7.2-dev); **`488 / 500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** matching `tsc 7.1.2`.
- **`t3-web` parallel `TS2859`:** Resolved — **`0/38` recorded parallel runs** (`0/6` main matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.14-preview.1`; `0/47` including `--singleThreaded`). `sentry` holds `TS2859=41` parity across all 3 modes.
- **`ASan+UBSan` (no `jemalloc`):** **`9 / 9` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`1.01s`), `excalidraw --singleThreaded` (`14.13s`), `excalidraw --fast` (`3.61s`), `t3-web --fast` (`11.80s`), `t3-server --fast` (`24.76s`), `sentry --fast` (`17.08s`), `vscode --fast` (`52.41s`), `typeUsedAsValueError.ts --strict false` (`0.30s`), and `zod --fast` (`3.83s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `c9283bf`).

---

## 3. Full 11-Repo Benchmark Matrix (`c9283bf`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0659`/`0.0682` (**`0.966x`**) | `0.0703`/`0.0688` (`1.022x`) | `0.1294s`, `115.8M`, `e=0` | `0.1854s`/`176.1M` / `0.3564s`/`156.6M` | `0.1566`/`0.1619` (**`0.967x`**) | `163.5`/`144.4`/`112.5` vs `129.3`/`130.8`/`104.9` | `0` / `0` / `0` | `1.19`/`1.19`/`1.17` |
| `t3-shared` | 781 | 432,149 | `0.1371`/`0.1104` (`1.242x`) | `0.1539`/`0.2080` (**`0.740x`**) | `0.2086s`, `178.4M`, `e=0` | `0.6429s`/`396.8M` / `1.0857s`/`306.7M` | `0.4017`/`0.3825` (`1.050x`) | `253.2`/`224.5`/`182.3` vs `216.9`/`248.9`/`184.5` | `9` / `9` / `9` | `1.17`/`1.40`/`1.49` |
| `typeorm` | 3,568 | 386,097 | `0.1955`/`0.1806` (`1.083x`) | `0.2408`/`0.2308` (`1.043x`) | `0.2450s`, `172.5M`, `e=0` | `0.7166s`/`476.2M` / `1.7691s`/`368.6M` | `0.6130`/`0.7005` (**`0.875x`**) | `301.3`/`275.7`/`227.6` vs `253.3`/`257.0`/`216.7` | `194` / `194` / `201` | `1.45`/`1.65`/`1.77` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2303`/`0.2129` (`1.082x`) | `0.2810`/`0.4253` (**`0.661x`**) | `0.5005s`, `238.5M`, `e=0` | `1.2883s`/`789.5M` / `1.9216s`/`436.4M` | `0.8321`/`0.7238` (`1.150x`) | `303.2`/`280.1`/`241.1` vs `307.2`/`440.6`/`260.8` | `632` / `632` / `632` | `1.65`/`1.92`/`2.16` |
| `excalidraw` | 1,504 | 449,971 | `0.2686`/`0.1796` (`1.496x`) | `0.3819`/`0.3025` (`1.262x`) | `0.3014s`, `231.4M`, `e=0` | `0.9349s`/`645.4M` / `1.9983s`/`468.6M` | `0.7047`/`0.7361` (**`0.957x`**) | `321.7`/`303.3`/`248.2` vs `288.2`/`318.8`/`240.9` | `453-454` / `451-454` / `469` | `2.70`/`2.89`/`2.89` |
| `playwright` | 1,527 | 586,655 | `0.2001`/`0.1919` (`1.043x`) | `0.2471`/`0.2837` (**`0.871x`**) | `0.3148s`, `257.0M`, `e=0` | `0.7848s`/`625.6M` / `1.7179s`/`473.8M` | `0.6174`/`0.6934` (**`0.890x`**) | `347.4`/`325.9`/`282.9` vs `321.6`/`358.2`/`266.9` | `356-357` / `356` / `356` | `3.72`/`3.72`/`3.32` |
| `t3-mobile` | 3,893 | 878,179 | `0.3689`/`0.3412` (`1.081x`) | `0.5539`/`0.7255` (**`0.763x`**) | `0.5537s`, `404.0M`, `e=0` | `2.2220s`/`1,348.2M` / `3.4333s`/`804.9M` | `1.3302`/`1.3553` (**`0.982x`**) | `493.5`/`473.4`/`425.2` vs `521.5`/`739.1`/`448.9` | `943` / `943` / `943` | `3.45`/`4.16`/`3.66` |
| `t3-web` | 5,396 | 1,234,716 | `0.7018`/`0.5360` (`1.309x`) | `1.2696`/`1.0605` (`1.197x`) | `0.9019s`, `589.2M`, `e=0` | `3.2249s`/`1,782.3M` / `6.0701s`/`1,175.8M` | `2.2931`/`2.1674` (`1.058x`) | `717.9`/`718.7`/`622.9` vs `742.5`/`983.5`/`652.7` | `1,757-1,759` / `1,755-1,759` / `1,760` | `3.31`/`3.92`/`3.23` |
| `t3-server` | 3,107 | 1,458,241 | `1.4621`/`0.8723` (`1.676x`) | `1.9895`/`1.9541` (`1.018x`) | `1.4418s`, `797.8M`, `e=1` | *(>2500M cap)* | `6.2922`/`3.5856` (`1.755x`) | `1,008.8`/`1,020.0`/`1,047.1` vs `1,116.4`/`1,416.6`/`951.5` | `1,413` / `1,414` / `1,416` | `2.99`/`4.22`/`3.11` |
| `sentry` | 12,957 | 2,113,224 | `1.1547`/`1.3910` (**`0.830x`**) | `1.5689`/`2.4175` (**`0.649x`**) | `4.6345s`, `1,121.7M`, `e=1` | *(>2500M cap)* | `4.6874`/`6.0390` (**`0.776x`**) | `1,182.1`/`1,177.1`/`1,158.2` vs `1,601.2`/`1,690.6`/`1,367.9` | `6,374-6,385` / `6,378-6,383` / `6,393` | `3.09`/`5.27`/`4.35` |
| `vscode` | 11,014 | 3,753,164 | `2.6788`/`2.0642` (`1.298x`)* | `2.9916`/`3.2877` (**`0.910x`**) | `2.8338s`, `1,292.6M`, `e=0` | *(>2500M cap)* | `9.3924`/`9.6495` (**`0.973x`**) | `1,750.4`/`1,740.8`/`1,861.7` vs `2,417.8`/`2,410.0`/`2,204.2` | `8,178-8,190` / `8,187-8,232` / `8,183` | `5.20`/`6.00`/`3.26` |

*\*`vscode_fast` was rerun once after an initial load spike (`load1 5.20` in the rerun); direct head-to-head vs `v0.7.14-preview.1` improved `-2.60%` wall / `-2.92%` CPU (`1.9897s` vs `2.0428s`).*

### Direct Head-to-Head: `v0.7.15-preview.1` (`c9283bf`) vs `v0.7.14-preview.1` (`c271099`, 6 rounds per cell)

**Summary (15 core cells):** **`11/15` wall wins** (`0.9964x`), **`11/15` CPU wins** (`0.9951x`), **`2/15` RSS wins**. By mode: `--fast` **`5/5` wall (`0.9833x`)**, `4/5` CPU (`0.9836x`), `1/5` RSS; `default` `3/5` wall (`1.0119x`), `2/5` CPU (`1.0103x`), `1/5` RSS; `--singleThreaded` **`3/5` wall (`0.9943x`), `5/5` CPU (`0.9917x`)**, `0/5` RSS.

| Repo | Mode | `c9283bf` Wall / `c271099` Wall (Δ%) | `c9283bf` CPU / `c271099` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `TS2859` (`c92`/`c27`) | `load1` med (`c92`/`c27`) |
|---|---|---:|---:|---:|---:|---|---|
| `t3-server` | `fast` | `1.5330` / `1.5615` (`-1.83%`) | `11.8707` / `12.3115` (**`-3.58%`**) | `992.7` / `990.8` (`+1.9`) | `1,413` / `1,413` (`+0`) | `0/6` / `0/6` | `5.81` / `5.85` |
| `t3-server` | `default` | `2.0999` / `2.1429` (**`-2.01%`**) | `8.3294` / `8.3814` (`-0.62%`) | `1,010.5` / `1,002.6` (`+7.9`) | `1,414` / `1,414` (`+0`) | `0/6` / `0/6` | `5.70` / `5.77` |
| `t3-server` | `single` | `6.5342` / `6.6100` (`-1.15%`) | `6.5856` / `6.6621` (`-1.15%`) | `1,042.3` / `1,040.0` (`+2.3`) | `1,416` / `1,416` (`+0`) | `0/6` / `0/6` | `3.11` / `3.09` |
| `t3-web` | `fast` | `0.7100` / `0.7236` (`-1.88%`) | `4.4346` / `4.5241` (`-1.98%`) | `701.9` / `700.8` (`+1.1`) | `1,759` / `1,754` (`+5`) | `0/6` / `0/6` | `2.46` / `2.78` |
| `t3-web` | `default` | `1.3483` / `1.2954` (`+4.08%`) | `4.3243` / `4.1355` (`+4.57%`) | `708.0` / `697.9` (`+10.1`) | `1,758` / `1,753` (`+5`) | `0/6` / `0/6` | `3.00` / `3.00` |
| `t3-web` | `single` | `2.2942` / `2.3158` (`-0.93%`) | `2.3298` / `2.3527` (`-0.97%`) | `625.5` / `618.0` (`+7.5`) | `1,760` / `1,760` (`+0`) | `0/6` / `0/6` | `2.83` / `2.75` |
| `excalidraw` | `fast` | `0.2758` / `0.2759` (`-0.04%`) | `1.4327` / `1.4051` (`+1.96%`) | `321.2` / `315.4` (`+5.8`) | `453` / `454` (`-1`) | `0/6` / `0/6` | `2.51` / `2.51` |
| `excalidraw` | `default` | `0.4000` / `0.3811` (`+4.96%`) | `1.1303` / `1.1143` (`+1.44%`) | `304.9` / `301.1` (`+3.8`) | `453` / `455` (`-2`) | `0/6` / `0/6` | `3.11` / `3.11` |
| `excalidraw` | `single` | `0.7247` / `0.7369` (`-1.66%`) | `0.7401` / `0.7425` (`-0.32%`) | `250.5` / `248.1` (`+2.4`) | `469` / `469` (`+0`) | `0/6` / `0/6` | `3.08` / `3.08` |
| `sentry` | `fast` | `1.1572` / `1.1808` (**`-2.00%`**) | `8.8735` / `9.0186` (`-1.61%`) | `1,184.4` / `1,176.5` (`+7.9`) | `6,381` / `6,381` (`+0`) | `41` / `41` | `3.74` / `4.00` |
| `sentry` | `default` | `1.5713` / `1.5756` (`-0.27%`) | `6.5880` / `6.6012` (`-0.20%`) | `1,165.9` / `1,163.0` (`+2.9`) | `6,373` / `6,372` (`+1`) | `41` / `41` | `4.56` / `4.56` |
| `sentry` | `single` | `4.8035` / `4.7991` (`+0.09%`) | `4.8684` / `4.9281` (`-1.21%`) | `1,161.9` / `1,154.3` (`+7.6`) | `6,393` / `6,393` (`+0`) | `41` / `41` | `3.03` / `2.94` |
| `vscode` | `fast` | `1.9897` / `2.0428` (**`-2.60%`**) | `16.2464` / `16.7349` (**`-2.92%`**) | `1,750.2` / `1,752.7` (`-2.5`) | `8,194` / `8,187` (`+7`) | `0/6` / `0/6` | `4.38` / `4.27` |
| `vscode` | `default` | `2.9680` / `2.9864` (`-0.62%`) | `12.9243` / `12.9161` (`+0.06%`) | `1,742.9` / `1,750.4` (`-7.5`) | `8,185` / `8,199` (`-14`) | `0/6` / `0/6` | `5.23` / `5.21` |
| `vscode` | `single` | `9.4362` / `9.3615` (`+0.80%`) | `9.5219` / `9.5721` (`-0.52%`) | `1,865.4` / `1,858.4` (`+7.0`) | `8,183` / `8,183` (`+0`) | `0/6` / `0/6` | `3.14` / `3.02` |

### `--noCheck --fast` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0179` | `0.0373` | **`0.480x`** | `65.6` | `106.9` | **`0.614x`** | `1.94` |
| `t3-shared` | `0.0197` | `0.0365` | **`0.540x`** | `73.8` | `121.7` | **`0.606x`** | `1.94` |
| `typeorm` | `0.0410` | `0.0873` | **`0.470x`** | `94.3` | `181.2` | **`0.520x`** | `2.75` |
| `t3-client-runtime` | `0.0219` | `0.0456` | **`0.480x`** | `72.5` | `148.5` | **`0.488x`** | `2.75` |
| `excalidraw` | `0.0276` | `0.0515` | **`0.536x`** | `81.7` | `164.4` | **`0.497x`** | `2.75` |
| `playwright` | `0.0292` | `0.0589` | **`0.496x`** | `99.2` | `187.9` | **`0.528x`** | `2.75` |
| `t3-mobile` | `0.0561` | `0.1042` | **`0.538x`** | `115.8` | `290.5` | **`0.399x`** | `2.75` |
| `t3-web` | `0.0698` | `0.1460` | **`0.478x`** | `142.3` | `416.1` | **`0.342x`** | `3.49` |
| `t3-server` | `0.0802` | `0.1513` | **`0.530x`** | `173.9` | `461.3` | **`0.377x`** | `3.49` |
| `sentry` | `0.1365` | `0.2353` | **`0.580x`** | `250.9` | `724.8` | **`0.346x`** | `3.49` |
| `vscode` | `0.2124` | `0.4153` | **`0.511x`** | `281.6` | `1,438.6` | **`0.196x`** | `4.01` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Standard (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `47.6K` / `72.2K` | `86.4K` / `242.7K` | `0.013+0.005` vs `0.024` | **`0.035`** / `0.037` | `12,709` / `897` | **`0.945x`** (`+5.52%`, `l1=3.85`) |
| `t3-shared` | `192.4K` / `200.2K` | `576.6K` / `823.3K` | `0.018+0.007` vs `0.032` | `0.095` / `0.074` | `23,070` / `939` | **`0.924x`** (`+7.61%`, `l1=3.85`) |
| `typeorm` | `223.9K` / `175.4K` | `351.8K` / `313.3K` | `0.025+0.017` vs `0.052` | `0.121` / `0.118` | `27,172` / `1,059` | **`0.948x`** (`+5.17%`, `l1=3.85`) |
| `t3-client-runtime` | `308.8K` / `327.5K` | `713.3K` / `2.83M` | `0.021+0.009` vs `0.042` | `0.177` / `0.167` | `31,175` / `1,026` | **`0.884x`** (`+11.59%`, `l1=3.85`) |
| `excalidraw` | `164.1K` / `212.7K` | `158.0K` / `540.2K` | `0.024+0.012` vs `0.043` | `0.204` / `0.127` | `26,724` / `1,015` | **`0.902x`** (`+9.75%`, `l1=4.34`) |
| `playwright` | `223.8K` / `359.0K` | `286.2K` / `605.7K` | `0.033+0.017` vs `0.053` | **`0.130`** / `0.131` | `29,502` / `1,086` | **`0.937x`** (`+6.28%`, `l1=4.34`) |
| `t3-mobile` | `436.0K` / `537.4K` | `892.0K` / `3.25M` | `0.051+0.025` vs `0.094` | `0.254` / `0.240` | `43,545` / `1,187` | **`0.942x`** (`+5.85%`, `l1=4.07`) |
| `t3-web` | `650.8K` / `745.3K` | `1.04M` / `4.34M` | `0.075+0.039` vs `0.139` | `0.547` / `0.384` | `37,611` / `12,663` | **`0.971x`** (`+2.88%`, `l1=4.55`) |
| `t3-server` | `1.60M` / `1.42M` | `2.94M` / `10.11M` | `0.086+0.049` vs `0.150` | `1.266` / `0.717` | `112,716` / `107,062` | **`0.831x`** (`+16.91%`, `l1=5.15`) |
| `sentry` | `1.10M` / `1.90M` | `1.19M` / `5.87M` | `0.144+0.083` vs `0.238` | **`0.747`** / `1.109` | `163,131` / `233,454` | **`0.953x`** (`+4.70%`, `l1=6.14`) |
| `vscode` | `2.01M` / `2.88M` | `1.50M` / `3.66M` | `0.763+0.434` vs `0.415` | **`1.312`** / `1.787` | `403,412` / `500,320` | **`0.906x`** (`+9.43%`, `l1=6.93`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `c271099`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `sig_inst` (`cnt`/`cap`, LF%) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `979.3` | `855.9` (`-24.50`) | `223.18` (`-0.19`) | `1,595,151`/`50.00` | `766,111`/`21.00` (`+0.00`) | `8,838`/`65,536` (`13.5%`) | `38,045`/`262,144` (`14.5%`) | `276,310`/`524,288` (`52.7%`) | `9.87` |
| `t3-server_default` | `988.9` | `907.7` (`-30.90`) | `218.30` (`+0.00`) | `1,571,855`/`48.00` | `758,975`/`20.50` (`+0.00`) | `9,515`/`65,536` (`14.5%`) | `36,312`/`262,144` (`13.8%`) | `281,047`/`524,288` (`53.6%`) | `9.87` |
| `t3-web_fast` | `708.1` | `660.2` (`-16.60`) | `95.88` (`+0.06`) | `650,511`/`20.00` | `265,039`/`7.00` (`+0.00`) | `3,625`/`32,768` (`11.1%`) | `41,957`/`262,144` (`16.0%`) | `119,048`/`524,288` (`22.7%`) | `8.58` |
| `t3-web_default` | `710.6` | `694.4` (`-2.70`) | `101.96` (`-2.68`) | `666,639`/`22.00` | `261,583`/`6.50` (`-0.50`) | `4,125`/`32,768` (`12.6%`) | `87,292`/`262,144` (`33.3%`) | `118,563`/`524,288` (`22.6%`) | `8.58` |
| `excalidraw_fast` | `316.8` | `275.0` (`-2.70`) | `27.01` (`+0.63`) | `164,111`/`5.50` | `43,183`/`1.50` (`+0.00`) | `1,259`/`32,768` (`3.8%`) | `7,163`/`262,144` (`2.7%`) | `22,919`/`131,072` (`17.5%`) | `8.58` |
| `sentry_fast` | `1,176.4` | `1,119.6` (`-25.10`) | `169.88` (`-2.12`) | `1,095,951`/`34.00` | `296,655`/`9.50` (`+0.00`) | `3,835`/`65,536` (`5.8%`) | `16,285`/`262,144` (`6.2%`) | `124,071`/`524,288` (`23.7%`) | `8.58` |
| `sentry_default` | `1,160.3` | `1,137.6` (`-14.90`) | `168.57` (`-0.06`) | `1,074,703`/`34.00` | `291,839`/`8.50` (`+0.00`) | `4,518`/`65,536` (`6.9%`) | `28,470`/`262,144` (`10.9%`) | `123,115`/`524,288` (`23.5%`) | `8.69` |
| `vscode_fast` | `1,745.3` | `1,232.8` (`-6.90`) | `259.36` (`+0.00`) | `2,009,615`/`62.00` | `430,815`/`9.50` (`+0.00`) | `8,412`/`65,536` (`12.8%`) | `104,706`/`262,144` (`39.9%`) | `232,365`/`524,288` (`44.3%`) | `8.69` |
| `vscode_default` | `1,758.8` | `1,279.8` (`-6.90`) | `256.86` (`+0.00`) | `1,991,695`/`62.00` | `426,943`/`9.50` (`+0.00`) | `9,741`/`65,536` (`14.9%`) | `189,705`/`262,144` (`72.4%`) | `230,507`/`524,288` (`44.0%`) | `8.69` |

Kestrel creates fewer types than `ts-rattle` on **`9/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`4/11`** repos (`trpc-server`, `playwright`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Limits

CPU sampling profiles at `c9283bf` confirm `checker__fast_worker_loop` stays compact (`5,037 B`), `checker__Checker__collect_unused_refs_in_node` shrank (`12,229 B -> 11,327 B` PGO, `3,269 B` standard), `checker__Checker__check_unused_in_node` remains fused (`0 B`), `vscode` `fast_simple_mapper` holds at `44.3%` load, and every `sig_inst` table is **`<= 14.9%`** load factor. Top remaining targets:

1. **`t3-server` `--fast` (`1.676x`) and `--singleThreaded` (`1.755x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`1.49%`), `infer_from_signature_lazy_params_slow` (`1.33%`), `instantiate_signature_entry_slow` (`1.24%`), and `resolve_symbol_with_meaning_miss` (`1.22%`). In `--singleThreaded`, `resolve_call_ex` (`1.70%`), `instantiate_type_slow` (`1.56%`), `check_property_access_ident` (`1.37%`), `check_property_access` (`1.32%`), and `try_resolve_signature` (`1.32%`) lead.
2. **Shared pair cache lookup overhead & name resolution:** `FastSharedPairCache__insert_or_get_slow` accounts for `3.01%` on `excalidraw --fast`, `1.41%` on `t3-web --fast`, `1.07%` on `sentry --fast`, `0.98%` on `t3-server --fast`, and `0.86%` on `vscode --fast`; `resolve_symbol_with_meaning_miss` is `2.73%` on `vscode --fast` (`2.61%` `excalidraw`, `2.26%` `t3-web`, `1.83%` `sentry`) and `resolve_name_atom` is `2.57%` on `vscode` ST (`1.02%` `t3-server` ST).
3. **OS syscalls & allocator internals:** Direct `openat`/`read`/`close` reduced `libc:syscall` to `0.99%` (`excalidraw --fast`), `1.39%` (`sentry --fast`), and `1.46%` (`t3-web --fast`), while `libc:sem_trywait` accounts for `2.07%` (`t3-server --fast`), `3.26%` (`vscode --fast`), `3.27%` (`excalidraw --fast`), `4.19%` (`sentry --fast`), and `4.53%` (`t3-web --fast`). `libc:[internal]` accounts for `2.97%-5.39%` and `jemalloc:[internal]` for `0.90%-1.80%` across large repos.
4. **Correctness, determinism & open GC issue:** Synthetic conformance reaches `490/500` (`98.0%`) matching `ts-rust` and `488/500` (`97.6%`) matching `tsc 7.1.2` with `0` crashes and `0` timeouts. `trpc-server` reports `0` errors across all 3 modes; `t3-web` parallel `TS2859` is resolved (`0/38` recorded parallel runs); `sentry` holds `TS2859=41` parity across all 3 modes. Minor parallel error-count variance remains on `excalidraw` (`453-454` `--fast`, `451-454` `default`), `playwright` (`356-357` `--fast`), `t3-web` (`1,757-1,759` `--fast`, `1,755-1,759` `default`), `sentry` (`6,374-6,385` `--fast`, `6,378-6,383` `default`), and `vscode` (`8,178-8,190` `--fast`, `8,187-8,232` `default`). A `-gc boehm` parallel-mark collector issue remains open for investigation (progress: GC-scanning `CallArgCache` cut spurious `TS2307` on `sentry` with `GC_MARKERS=1` from `2,938` to `130`; release binaries build with `-gc none -d use_jemalloc`).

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
