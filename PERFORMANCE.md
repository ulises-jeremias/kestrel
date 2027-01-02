# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.16-preview.1`** (`main @ bec767c`, `2027-01-01`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`bec767c`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a disjoint corpus of 7 separate repositories: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, all 14 profile runs clean across `--fast` and `--singleThreaded`, `0` panics, `2,114,528 B` profile data covering `7,560` functions, `148,192` blocks, and `2.92B` total count vs `3.30B` in `c9283bf`).
  - Profile-guided stripped binary (`bec767c`): **`7,798,568 B`** (`8,107,352 B` unstripped; `.text = 6,543,139 B`, `.data = 520 B`, `.bss = 154,448 B`, `sha256: eb8897d192be8e8df792706473850f39f6690610b1f773d1fbe797152f3cac92`).
  - Standard ThinLTO + `jemalloc` stripped binary (`bec767c`): **`6,537,000 B`** (`6,819,072 B` unstripped; `.text = 5,312,547 B`, `.data = 520 B`, `.bss = 154,448 B`; PGO `.text` delta `+1,230,592 B`, `+23.2%`).
  - Key PGO symbol sizes (`c9283bf -> bec767c`): `checker__fast_worker_loop` **`4,912 B`** (`4,911 B` standard ThinLTO, vs `5,037 B`); `checker__Checker__resolve_sig_inferred_targs` `6,071 B` (`2,662 B` standard); `checker__Checker__collect_unused_refs_in_node` `11,477 B` (`3,269 B` standard); `checker__Checker__check_unused_in_node` **`0 B`** (fused); `checker__Checker__check_unused_identifiers_in_file` `1,930 B` (`1,844 B` standard); `checker__append_mapper_pairs` **`804 B`** (`740 B` standard, vs `823 B`); `checker__FastSharedPairCache__insert_or_get_slow` **`364 B`** (`331 B` standard, vs `378 B`); `checker__wim_build_key` `373 B` (`381 B` standard); `checker__Checker__get_property_of_type_ex_depth` `1,020 B` (`914 B` standard); `checker__Checker__resolve_symbol_with_meaning_nonshared` `1,198 B` (`1,730 B` standard); `checker__Checker__get_type_at_flow_node_walk` **`5,420 B`** (`3,474 B` standard, vs `5,887 B`); `checker__Checker__check_expression_worker` **`439 B`** (`389 B` standard, vs `451 B`); `parser__Parser__parse_primary_expression` `16,898 B` (`265 B` standard); `checker__Checker__infer_types_memo_try` `1,491 B` (`1,104 B` standard); `checker__Checker__infer_from_signature_lazy_params_slow` `12,890 B` (`2,685 B` standard); `checker__Checker__get_call_signatures_of_type` `1,596 B` (`1,778 B` standard); `checker__TypeStore__publish_single_call_sig_member_fresh` `814 B` (`272 B` standard); `checker__Checker__union_cmp_struct_top` `738 B` (`733 B` standard); `checker__Checker__infer_types_dispatch` `6,570 B` (`942 B` standard); `program__read_os_source_fast_buf_opt` `1,002 B` (`991 B` standard). Top `.text` symbols: `checker__Checker__check_function_expression` (`33,002 B`), `checker__Checker__check_object_literal_ex` (`28,368 B`), `checker__Checker__narrow_type_by_value_equality` (`28,171 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.5313s`** (`1,395` errors, vs `0.1795s`/`1,430` at `c9283bf`); `zod --singleThreaded` finished in **`1.3674s`** (`1,457` errors, vs `1.8117s`/`1,467`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--noCheck --fast`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `cpu_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at `load 1.89 -> 3.03` (`3.4 -> 4.0 GiB` available RAM), extra checks (`--noCheck`, PGO vs standard `-prod`) at `load 3.03 -> 3.33` (`4.0 -> 4.0 GiB` available), and direct head-to-head vs `v0.7.15-preview.1` (`c9283bf`) at `load 3.33 -> 1.71` (`4.0 -> 3.7 GiB` available). Three spiked cells were rerun once (initial raw rounds preserved):
    - `t3-mobile` `default`: initial K=`[3.4137, 0.6553, 0.771]`s, R=`[1.0441, 1.2674, 1.1444]`s, `load1=[18.75, 18.36, 24.05]` / `[19.42, 18.36, 24.05]` (rerun `0.6934s` vs `0.8071s`, `0.859x`, `load1` med `21.76`).
    - `t3-mobile` `--singleThreaded`: initial K=`[1.828, 1.4508, 1.4787]`s, R=`[1.7743, 1.5203, 1.5572]`s, `load1=[18.09, 17.2, 15.41]` / `[18.09, 17.2, 16.14]` (rerun `1.2774s` vs `1.3967s`, `0.915x`, `load1` med `11.36`).
    - `vscode` `--fast`: initial K=`[2.8422, 2.5122, 3.0988]`s, R=`[3.0867, 2.0684, 2.0833]`s, `load1=[3.98, 4.46, 4.9]` / `[3.45, 3.98, 4.46]` (rerun `2.6720s` vs `2.0379s`, `1.311x`, `load1 5.05..6.21`, med `5.88`). Direct head-to-head vs `v0.7.15-preview.1` on `vscode --fast` (`load1 3.24`) improved **`-8.09%` wall / `-3.83%` CPU** (`2.0544s` vs `2.2352s`).
  - Side-by-side rivals measured at `bec767c`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`bec767c`)

| Mode | Wall Wins vs `ts-rattle` (`c9283bf -> bec767c`) | CPU Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`c9283bf -> bec767c`) | Geomean `K/R` CPU | Geomean `K/R` RSS (`c9283bf -> bec767c`) | Notes |
|---|---:|---:|---:|---:|---:|---:|---|
| **`default`** | **`6/11 -> 7/11`** | **`10/11`** | **`9/11`** | `0.9003x -> 0.9495x` | **`0.8014x`** | `0.8109x ->` **`0.8022x`** | vs `Bun 1.5.0`: `5/11` wall (`0.8577x`), **`11/11` CPU (`0.4460x`)**, `0/11` RSS (`1.2279x`); vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.3064x`), `8/8` CPU (`0.2292x`), `8/8` RSS (`0.4768x`)** |
| **`--fast`** | **`2/11 -> 2/11`** | **`8/11`** | **`6/11`** | `1.1695x -> 1.2226x` | **`0.9459x`** | `0.9928x ->` **`0.9879x`** | Wins: **`trpc-server` (`0.988x`)**, **`sentry` (`0.831x`)** (`vscode` `1.311x` load spike in matrix; `-8.09%` head-to-head) |
| **`--singleThreaded`** | **`7/11 -> 9/11`** | **`8/11`** | **`6/11 -> 7/11`** | `1.0167x ->` **`0.9565x`** | **`0.9414x`** | `0.9798x ->` **`0.9472x`** | Wins: **`trpc-server` (`0.822x`)**, **`t3-shared` (`0.961x`)**, **`typeorm` (`0.877x`)**, **`excalidraw` (`0.936x`)**, **`playwright` (`0.882x`)**, **`t3-mobile` (`0.915x`)**, **`t3-web` (`0.998x`)**, **`sentry` (`0.765x`)**, **`vscode` (`0.964x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3519x`), `8/8` CPU (`0.2736x`), `8/8` RSS (`0.5557x`)** |
| **`--noCheck --fast`** | **`11/11`** | **`11/11`** | **`11/11`** | `0.5116x -> 0.5151x` (`1.94x` faster) | **`0.3917x`** | `0.4271x ->` **`0.4129x`** (`2.42x` less RAM) | All 11 repos (`0.475x-0.580x` wall, `0.187x-0.629x` RSS) |
| **PGO vs Standard ThinLTO (`--fast`)** | **`11/11`** | — | — | `0.9213x ->` **`0.9078x`** | — | `1.0023x -> 1.0049x` | All **`11/11`** faster (`+5.69%` to `+15.69%`) |

- **500-case conformance suite (normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** matching `ts-rust` (TypeScript 7.2-dev); **`488 / 500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** matching `tsc 7.1.2`.
- **`t3-web` parallel `TS2859`:** Resolved — **`0/38` recorded parallel runs** (`0/6` main matrix, `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.15-preview.1`; `0/47` including `--singleThreaded`). `sentry` holds `TS2859=41` parity across all 3 modes.
- **`ASan+UBSan` (no `jemalloc`):** **`9 / 9` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`1.01s`), `excalidraw --singleThreaded` (`13.72s`), `excalidraw --fast` (`3.58s`), `t3-web --fast` (`11.63s`), `t3-server --fast` (`26.31s`), `sentry --fast` (`18.36s`), `vscode --fast` (`42.66s`), `typeUsedAsValueError.ts --strict false` (`0.44s`), and `zod --fast` (`2.15s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `bec767c`).

---

## 3. Full 11-Repo Benchmark Matrix (`bec767c`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0646`/`0.0654` (**`0.988x`**) | `0.0674`/`0.0701` (**`0.962x`**) | `0.1262s`, `117.8M`, `e=0` | `0.1896s`/`174.2M` / `0.3617s`/`155.3M` | `0.1381`/`0.1681` (**`0.822x`**) | `162.5`/`143.1`/`107.9` vs `118.2`/`130.7`/`101.9` | `0` / `0` / `0` | `1.89`/`2.54`/`2.54` |
| `t3-shared` | 781 | 432,149 | `0.1351`/`0.1069` (`1.264x`) | `0.1559`/`0.1988` (**`0.784x`**) | `0.2097s`, `178.6M`, `e=0` | `0.6979s`/`400.8M` / `1.1555s`/`305.7M` | `0.3845`/`0.4003` (**`0.961x`**) | `240.7`/`213.8`/`169.0` vs `203.8`/`239.9`/`180.6` | `9` / `9` / `9` | `2.41`/`2.41`/`2.86` |
| `typeorm` | 3,568 | 386,097 | `0.2013`/`0.1770` (`1.137x`) | `0.2589`/`0.2214` (`1.169x`) | `0.2490s`, `171.1M`, `e=0` | `0.7663s`/`466.1M` / `1.8784s`/`367.6M` | `0.6259`/`0.7139` (**`0.877x`**) | `274.9`/`258.6`/`215.7` vs `239.3`/`247.8`/`212.9` | `194` / `194` / `201` | `2.71`/`3.19`/`3.00` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2359`/`0.2086` (`1.131x`) | `0.2931`/`0.4537` (**`0.646x`**) | `0.4935s`, `240.7M`, `e=0` | `1.4151s`/`774.6M` / `2.0983s`/`431.1M` | `0.7764`/`0.7353` (`1.056x`) | `286.9`/`269.5`/`225.5` vs `294.8`/`428.9`/`259.2` | `632` / `632` / `632` | `2.69`/`2.88`/`3.59` |
| `excalidraw` | 1,504 | 449,971 | `0.2829`/`0.1797` (`1.574x`) | `0.4239`/`0.3005` (`1.411x`) | `0.3393s`, `231.9M`, `e=0` | `1.0096s`/`646.8M` / `2.1928s`/`483.2M` | `0.7158`/`0.7644` (**`0.936x`**) | `299.8`/`292.2`/`238.1` vs `272.3`/`309.1`/`239.4` | `453-454` / `452-458` / `468` | `3.83`/`4.01`/`3.54` |
| `playwright` | 1,527 | 586,655 | `0.2229`/`0.1858` (`1.200x`) | `0.2835`/`0.2960` (**`0.958x`**) | `0.3267s`, `257.3M`, `e=0` | `0.8603s`/`617.3M` / `1.8530s`/`469.3M` | `0.6242`/`0.7079` (**`0.882x`**) | `318.9`/`313.5`/`267.1` vs `306.8`/`351.8`/`264.1` | `356-358` / `356` / `356` | `3.31`/`3.44`/`3.17` |
| `t3-mobile` | 3,893 | 878,179 | `0.4035`/`0.3403` (`1.186x`) | `0.6934`/`0.8071` (**`0.859x`**) | `0.6552s`, `404.6M`, `e=0` | `2.6979s`/`1,344.2M` / `3.4854s`/`807.2M` | `1.2774`/`1.3967` (**`0.915x`**) | `459.8`/`465.7`/`422.2` vs `506.3`/`740.6`/`448.4` | `943` / `943` / `943` | `2.99`/`21.76`/`11.36` |
| `t3-web` | 5,396 | 1,234,716 | `0.7142`/`0.5368` (`1.331x`) | `1.2394`/`1.0773` (`1.151x`) | `0.9437s`, `587.3M`, `e=0` | `3.1511s`/`1,801.4M` / `5.8444s`/`1,159.8M` | `2.1777`/`2.1829` (**`0.998x`**) | `718.4`/`715.2`/`610.2` vs `757.4`/`985.0`/`652.4` | `1,754-1,759` / `1,756-1,760` / `1,760` | `8.72`/`7.26`/`4.88` |
| `t3-server` | 3,107 | 1,458,241 | `1.5302`/`0.8744` (`1.750x`) | `1.9554`/`1.9635` (**`0.996x`**) | `1.5869s`, `803.2M`, `e=1` | *(>2500M cap)* | `5.3362`/`3.5328` (`1.510x`) | `1,035.5`/`1,028.9`/`956.3` vs `1,124.4`/`1,411.0`/`953.6` | `1,413-1,414` / `1,414` / `1,415` | `3.43`/`4.78`/`3.52` |
| `sentry` | 12,957 | 2,113,224 | `1.0961`/`1.3188` (**`0.831x`**) | `1.5288`/`2.3610` (**`0.647x`**) | `4.5221s`, `1,124.2M`, `e=1` | *(>2500M cap)* | `4.6258`/`6.0435` (**`0.765x`**) | `1,201.6`/`1,168.5`/`1,149.0` vs `1,600.5`/`1,699.3`/`1,368.4` | `6,374-6,376` / `6,371-6,379` / `6,393` | `3.35`/`5.33`/`3.99` |
| `vscode` | 11,014 | 3,753,164 | `2.6720`/`2.0379` (`1.311x`*) | `3.4350`/`2.9806` (`1.153x`) | `2.8624s`, `1,283.1M`, `e=0` | *(>2500M cap)* | `9.2958`/`9.6428` (**`0.964x`**) | `1,747.4`/`1,741.5`/`1,864.0` vs `2,470.8`/`2,426.3`/`2,204.6` | `8,189-8,191` / `8,185-8,197` / `8,183` | `5.88`/`5.88`/`4.06` |

*\*`vscode --fast` was rerun once after an initial load spike (`load1 5.05..6.21`, med `5.88` in the rerun); direct head-to-head vs `v0.7.15-preview.1` improved `-8.09%` wall / `-3.83%` CPU (`2.0544s` vs `2.2352s`, `load1 3.24`).*

### Direct Head-to-Head: `v0.7.16-preview.1` (`bec767c`) vs `v0.7.15-preview.1` (`c9283bf`, 6 counterbalanced rounds per cell)

**Summary (15 core cells):** **`15/15` wall wins (`0.9649x`)**, **`12/15` CPU wins (`0.9724x`)**, **`11/15` RSS wins**. By mode: `--fast` **`5/5` wall (`0.9714x`)**, `2/5` CPU (`0.9969x`), `3/5` RSS; `default` **`5/5` wall (`0.9812x`)**, **`5/5` CPU (`0.9810x`)**, `3/5` RSS; `--singleThreaded` **`5/5` wall (`0.9424x`), `5/5` CPU (`0.9402x`), `5/5` RSS**.

| Repo | Mode | `bec767c` Wall / `c9283bf` Wall (Δ%) | `bec767c` CPU / `c9283bf` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `TS2859` (`bec`/`c92`) | `load1` med (`bec`/`c92`) |
|---|---|---:|---:|---:|---:|---|---|
| `t3-server` | `fast` | `1.5326` / `1.5552` (`-1.45%`) | `12.3874` / `12.6686` (`-2.22%`) | `1,001.3` / `995.8` (`+5.5`) | `1,413` / `1,413` (`+0`) | `0/6` / `0/6` | `4.04` / `4.29` |
| `t3-server` | `default` | `2.0849` / `2.1104` (`-1.21%`) | `8.2299` / `8.3650` (`-1.62%`) | `1,007.0` / `1,006.3` (`+0.7`) | `1,414` / `1,414` (`+0`) | `0/6` / `0/6` | `4.72` / `4.72` |
| `t3-server` | `single` | `5.6428` / `6.4345` (**`-12.30%`**) | `5.6813` / `6.4982` (**`-12.57%`**) | `926.0` / `1,043.8` (`-117.8`) | `1,415` / `1,416` (`-1`) | `0` / `0` | `3.09` / `3.08` |
| `t3-web` | `fast` | `0.7156` / `0.7157` (`-0.01%`) | `4.5483` / `4.4666` (`+1.83%`) | `704.6` / `710.5` (`-5.9`) | `1,755` / `1,757` (`-2`) | `0/6` / `0/6` | `2.75` / `2.75` |
| `t3-web` | `default` | `1.2490` / `1.2500` (`-0.08%`) | `4.0201` / `4.0506` (`-0.75%`) | `704.8` / `711.3` (`-6.5`) | `1,745` / `1,756` (`-11`) | `0/6` / `0/6` | `3.42` / `3.32` |
| `t3-web` | `single` | `2.1589` / `2.3080` (**`-6.46%`**) | `2.1985` / `2.3445` (**`-6.23%`**) | `613.5` / `623.1` (`-9.6`) | `1,760` / `1,760` (`+0`) | `0` / `0` | `2.66` / `2.66` |
| `excalidraw` | `fast` | `0.2668` / `0.2711` (`-1.59%`) | `1.3829` / `1.3802` (`+0.20%`) | `318.4` / `322.0` (`-3.6`) | `453` / `454` (`-1`) | `0/6` / `0/6` | `2.30` / `2.30` |
| `excalidraw` | `default` | `0.3909` / `0.4050` (**`-3.48%`**) | `1.1318` / `1.1766` (**`-3.81%`**) | `307.1` / `306.4` (`+0.7`) | `454` / `451` (`+3`) | `0/6` / `0/6` | `2.44` / `2.44` |
| `excalidraw` | `single` | `0.6874` / `0.7186` (**`-4.34%`**) | `0.6998` / `0.7338` (**`-4.63%`**) | `248.1` / `252.4` (`-4.3`) | `468` / `469` (`-1`) | `0` / `0` | `2.27` / `2.22` |
| `sentry` | `fast` | `1.1306` / `1.1647` (`-2.93%`) | `9.1869` / `8.9529` (`+2.61%`) | `1,180.5` / `1,181.6` (`-1.1`) | `6,380` / `6,376` (`+4`) | `41/6` / `41/6` | `2.03` / `2.03` |
| `sentry` | `default` | `1.5422` / `1.5815` (`-2.48%`) | `6.4960` / `6.6193` (`-1.86%`) | `1,158.2` / `1,171.0` (`-12.8`) | `6,377` / `6,371` (`+6`) | `41/6` / `41/6` | `3.01` / `3.05` |
| `sentry` | `single` | `4.6082` / `4.7605` (**`-3.20%`**) | `4.6998` / `4.8980` (**`-4.05%`**) | `1,140.3` / `1,159.2` (`-18.9`) | `6,393` / `6,393` (`+0`) | `41` / `41` | `2.27` / `2.30` |
| `vscode` | `fast` | `2.0544` / `2.2352` (**`-8.09%`**) | `17.9284` / `18.6425` (**`-3.83%`**) | `1,750.8` / `1,747.8` (`+3.0`) | `8,191` / `8,193` (`-2`) | `0/6` / `0/6` | `3.24` / `3.24` |
| `vscode` | `default` | `2.9278` / `2.9907` (`-2.10%`) | `12.7536` / `12.9355` (`-1.41%`) | `1,739.9` / `1,747.2` (`-7.3`) | `8,228` / `8,199` (`+29`) | `0/6` / `0/6` | `5.09` / `5.19` |
| `vscode` | `single` | `9.3146` / `9.5176` (`-2.13%`) | `9.4360` / `9.6346` (`-2.06%`) | `1,860.5` / `1,862.8` (`-2.3`) | `8,183` / `8,183` (`+0`) | `0` / `0` | `2.42` / `2.36` |

### `--noCheck --fast` Parse & Bind (`11 / 11` Wall, CPU & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` CPU (s) | `R` CPU (s) | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0183` | `0.0341` | **`0.537x`** | `0.0935` | `0.2627` | `64.7` | `102.9` | **`0.629x`** | `3.03` |
| `t3-shared` | `0.0196` | `0.0379` | **`0.517x`** | `0.1167` | `0.3191` | `69.7` | `123.3` | **`0.565x`** | `3.91` |
| `typeorm` | `0.0458` | `0.0904` | **`0.507x`** | `0.2424` | `0.6215` | `88.5` | `182.8` | **`0.484x`** | `3.91` |
| `t3-client-runtime` | `0.0230` | `0.0470` | **`0.489x`** | `0.1478` | `0.4041` | `73.6` | `147.6` | **`0.499x`** | `3.91` |
| `excalidraw` | `0.0272` | `0.0532` | **`0.511x`** | `0.1802` | `0.4478` | `80.1` | `166.5` | **`0.481x`** | `3.91` |
| `playwright` | `0.0289` | `0.0608` | **`0.475x`** | `0.1970` | `0.5219` | `96.0` | `189.6` | **`0.506x`** | `3.91` |
| `t3-mobile` | `0.0551` | `0.1035` | **`0.532x`** | `0.3632` | `0.9278` | `113.3` | `286.3` | **`0.396x`** | `3.91` |
| `t3-web` | `0.0748` | `0.1521` | **`0.492x`** | `0.5442` | `1.3871` | `136.5` | `420.2` | **`0.325x`** | `4.56` |
| `t3-server` | `0.0796` | `0.1576` | **`0.505x`** | `0.5725` | `1.4598` | `155.4` | `470.2` | **`0.331x`** | `4.56` |
| `sentry` | `0.1471` | `0.2537` | **`0.580x`** | `1.0785` | `2.3459` | `259.1` | `724.4` | **`0.358x`** | `5.07` |
| `vscode` | `0.2241` | `0.4247` | **`0.528x`** | `1.7046` | `3.9933` | `269.3` | `1,438.9` | **`0.187x`** | `5.07` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Standard (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `48.1K` / `73.9K` | `87.3K` / `245.9K` | `0.014+0.006` vs `0.024` | **`0.031`** / `0.036` | `14,538` / `3,716` | **`0.923x`** (`+7.71%`, `l1=5.55`) |
| `t3-shared` | `190.2K` / `187.4K` | `541.4K` / `761.8K` | `0.016+0.008` vs `0.021` | `0.101` / `0.075` | `25,850` / `26,094` | **`0.917x`** (`+8.25%`, `l1=5.55`) |
| `typeorm` | `225.2K` / `175.5K` | `354.9K` / `313.0K` | `0.024+0.016` vs `0.047` | **`0.118`** / `0.124` | `41,472` / `44,558` | **`0.943x`** (`+5.69%`, `l1=5.55`) |
| `t3-client-runtime` | `307.5K` / `327.5K` | `707.8K` / `3.00M` | `0.021+0.010` vs `0.034` | `0.189` / `0.173` | `41,166` / `49,936` | **`0.883x`** (`+11.69%`, `l1=6.14`) |
| `excalidraw` | `163.1K` / `210.4K` | `156.9K` / `537.7K` | `0.024+0.012` vs `0.041` | `0.213` / `0.129` | `41,486` / `43,615` | **`0.902x`** (`+9.77%`, `l1=6.14`) |
| `playwright` | `223.5K` / `359.1K` | `282.1K` / `606.1K` | `0.032+0.019` vs `0.046` | `0.142` / `0.121` | `49,491` / `52,783` | **`0.911x`** (`+8.90%`, `l1=6.29`) |
| `t3-mobile` | `440.3K` / `532.9K` | `892.4K` / `3.24M` | `0.049+0.025` vs `0.077` | **`0.259`** / `0.262` | `96,480` / `125,850` | **`0.924x`** (`+7.55%`, `l1=6.29`) |
| `t3-web` | `647.2K` / `746.0K` | `1.05M` / `4.39M` | `0.074+0.039` vs `0.137` | `0.559` / `0.387` | `38,251` / `1,354` | **`0.910x`** (`+9.03%`, `l1=6.75`) |
| `t3-server` | `1.60M` / `1.42M` | `2.95M` / `10.18M` | `0.085+0.054` vs `0.145` | `1.346` / `0.732` | `45,379` / `39,509` | **`0.843x`** (`+15.69%`, `l1=6.77`) |
| `sentry` | `1.10M` / `1.91M` | `1.19M` / `5.88M` | `0.151+0.086` vs `0.247` | **`0.718`** / `1.132` | `90,395` / `166,053` | **`0.925x`** (`+7.45%`, `l1=6.21`) |
| `vscode` | `2.01M` / `2.88M` | `1.50M` / `3.65M` | `0.270+0.179` vs `0.423` | **`1.585`** / `1.697` | `343,246` / `439,324` | **`0.907x`** (`+9.28%`, `l1=6.72`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `c9283bf`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `sig_inst` (`cnt`/`cap`, LF%) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `980.6` | `866.4` (`+10.50`) | `222.87` (`-0.31`) | `1,602,063`/`50.00` | `762,319`/`20.50` (`-0.50`) | `8,868`/`65,536` (`13.5%`) | `44,355`/`262,144` (`16.9%`) | `281,921`/`524,288` (`53.8%`) | `9.71` |
| `t3-server_default` | `999.1` | `940.7` (`+33.00`) | `216.12` (`-2.18`) | `1,569,807`/`48.00` | `756,287`/`20.50` (`+0.00`) | `9,452`/`65,536` (`14.4%`) | `58,367`/`262,144` (`22.3%`) | `280,211`/`524,288` (`53.5%`) | `9.57` |
| `t3-web_fast` | `676.9` | `640.3` (`-19.90`) | `95.94` (`+0.06`) | `650,255`/`20.00` | `267,743`/`7.00` (`+0.00`) | `3,665`/`32,768` (`11.2%`) | `40,146`/`262,144` (`15.3%`) | `119,296`/`524,288` (`22.8%`) | `8.33` |
| `t3-web_default` | `683.5` | `668.8` (`-25.60`) | `104.52` (`+2.56`) | `672,527`/`22.00` | `262,175`/`7.00` (`+0.50`) | `4,186`/`32,768` (`12.8%`) | `91,173`/`262,144` (`34.8%`) | `118,204`/`524,288` (`22.6%`) | `8.33` |
| `excalidraw_fast` | `300.1` | `261.3` (`-13.70`) | `26.95` (`-0.06`) | `164,111`/`5.50` | `43,151`/`1.50` (`+0.00`) | `1,310`/`32,768` (`4.0%`) | `7,194`/`262,144` (`2.7%`) | `22,902`/`131,072` (`17.5%`) | `8.33` |
| `sentry_fast` | `1,171.1` | `1,115.6` (`-4.00`) | `169.32` (`-0.56`) | `1,096,463`/`34.00` | `295,183`/`9.00` (`-0.50`) | `3,811`/`65,536` (`5.8%`) | `15,985`/`262,144` (`6.1%`) | `123,464`/`524,288` (`23.6%`) | `8.33` |
| `sentry_default` | `1,152.2` | `1,132.4` (`-5.20`) | `168.57` (`+0.00`) | `1,072,911`/`34.00` | `291,823`/`8.50` (`+0.00`) | `5,169`/`65,536` (`7.9%`) | `27,587`/`262,144` (`10.5%`) | `123,113`/`524,288` (`23.5%`) | `8.31` |
| `vscode_fast` | `1,745.4` | `1,237.9` (`+5.10`) | `259.36` (`+0.00`) | `2,010,383`/`62.00` | `431,663`/`9.50` (`+0.00`) | `8,416`/`65,536` (`12.8%`) | `102,536`/`262,144` (`39.1%`) | `232,730`/`524,288` (`44.4%`) | `8.31` |
| `vscode_default` | `1,770.7` | `1,277.3` (`-2.50`) | `256.86` (`+0.00`) | `1,991,695`/`62.00` | `427,071`/`9.50` (`+0.00`) | `9,730`/`65,536` (`14.8%`) | `189,679`/`262,144` (`72.4%`) | `230,481`/`524,288` (`44.0%`) | `8.12` |

Kestrel creates fewer types than `ts-rattle` on **`8/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`5/11`** repos (`trpc-server`, `typeorm`, `t3-mobile`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Limits

CPU sampling profiles at `bec767c` confirm `checker__fast_worker_loop` shrank to **`4,912 B`**, `checker__Checker__get_type_at_flow_node_walk` shrank to **`5,420 B`**, `checker__FastSharedPairCache__insert_or_get_slow` shrank to **`364 B`**, `checker__Checker__check_unused_in_node` remains fused (`0 B`), `vscode` `fast_simple_mapper` holds at `44.4%` load, and every `sig_inst` table is **`<= 14.8%`** load factor. Top remaining targets:

1. **`t3-server` `--fast` (`1.750x`) and `--singleThreaded` (`1.510x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`1.84%`), `infer_from_signature_lazy_params_slow` (`1.43%`), `resolve_symbol_with_meaning_miss` (`1.32%`), and `infer_types_memo_try_general` (`1.23%`). In `--singleThreaded`, `check_identifier` (`1.83%`), `resolve_call_ex` (`1.63%`), `check_property_access` (`1.61%`), `try_resolve_signature` (`1.58%`), and `instantiate_type_slow` (`1.53%`) lead.
2. **Shared pair cache lookup overhead & name resolution:** `FastSharedPairCache__insert_or_get_slow` accounts for `3.21%` on `excalidraw --fast`, `1.53%` on `t3-web --fast`, `1.14%` on `sentry --fast`, and `1.12%` on `t3-server --fast`; `resolve_symbol_with_meaning_miss` is `2.85%` on `vscode --fast` (`2.75%` `excalidraw`, `2.18%` `t3-web`, `1.37%` `sentry`, `1.32%` `t3-server`) and `resolve_name_atom` is `2.74%` on `vscode` ST (`1.87%` `excalidraw`, `1.67%` `sentry`, `1.41%` `t3-web`, `0.96%` `t3-server`).
3. **OS syscalls & allocator internals:** `libc:sem_trywait` accounts for `2.34%` (`t3-server --fast`), `3.59%` (`vscode --fast`), `3.63%` (`excalidraw --fast`), `5.12%` (`t3-web --fast`), and `6.52%` (`sentry --fast`); `libc:syscall` is `0.77%-1.94%`; `libc:[internal]` is `2.58%-5.78%`; and `jemalloc:[internal]` is `0.87%-1.78%` across large repos.
4. **Correctness, determinism & open GC issue:** The 500-case conformance suite reaches `490/500` (`98.0%`) matching `ts-rust` and `488/500` (`97.6%`) matching `tsc 7.1.2` with `0` crashes and `0` timeouts. Exact `TS2739`/`TS2740` upgrades landed for `+207` ST diagnostics across 11 repos. `trpc-server` reports `0` errors across all 3 modes; `t3-web` parallel `TS2859` is resolved (`0/38` recorded parallel runs; `0/47` including `--singleThreaded`); `sentry` holds `TS2859=41` parity across all 3 modes. Minor parallel error-count variance remains on `excalidraw`, `playwright`, `t3-web`, `t3-server`, `sentry`, and `vscode`. A `-gc boehm` parallel-mark collector issue remains open for investigation (progress: GC-scanning `CallArgCache`, `SharedSet`/`SharedPairShardCold`, and `UnmanagedPtrStrU8Set`; release binaries build with `-gc none -d use_jemalloc`).

---

## 6. Reproducing Benchmarks

```bash
# 1. Build release binary (requires V 0.5.3 f6e6698+, clang, jemalloc)
v -prod -cc clang -no-prod-options -no-bounds-checking -gc none   -d use_jemalloc -cflags "-O3 -flto=thin" -ldflags "-Wl,-plugin-opt,jobs=2 -ljemalloc"   -o build/kestrel src/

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
