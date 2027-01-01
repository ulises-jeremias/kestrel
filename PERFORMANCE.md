# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.12-preview.1`** (`main @ 94417fe`, `2026-12-31`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`94417fe`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,088,440 B` profile data covering `7,496` functions, `145,982` blocks, and `3.19B` total count vs `3.43B` in `d050e67`).
  - Profile-guided stripped binary (`94417fe`): **`7,671,584 B`** (`7,978,040 B` unstripped; `.text = 6,422,915 B`, `.data = 520 B`, `.bss = 154,432 B`, `sha256: e3f1bafe3158fdd4650838b682cb4ec0948d9e090e37d2e446869d176d318411`).
  - Plain ThinLTO + `jemalloc` stripped binary (`94417fe`): **`6,479,648 B`** (`6,759,144 B` unstripped; `.text = 5,257,347 B`, `.data = 520 B`, `.bss = 154,432 B`; PGO `.text` delta `+1,165,568 B`, `+22.2%`).
  - Key PGO symbol sizes (`d050e67 -> 94417fe`): `checker__fast_worker_loop` **`4,859 B`** (vs `4,871 B`, `4,911 B` plain ThinLTO); `checker__Checker__resolve_sig_inferred_targs` **`6,226 B`** (vs `6,233 B`, `2,662 B` plain); `checker__Checker__collect_unused_refs_in_node` **`11,828 B`** (vs `11,747 B`, `3,839 B` plain); `checker__Checker__check_unused_in_node` **`0 B`** (fused into `collect_unused_refs_in_node`, vs `14,435 B`); `checker__Checker__check_unused_identifiers_in_file` **`2,002 B`** (vs `2,346 B`); `checker__append_mapper_pairs` **`819 B`** (`740 B` plain); `checker__FastSharedPairCache__insert_or_get_slow` **`368 B`** (`331 B` plain); `checker__wim_build_key` **`373 B`** (`381 B` plain). Top `.text` symbols: `checker__Checker__check_function_expression` (`30,095 B`), `checker__Checker__narrow_type_by_value_equality` (`27,512 B`), `checker__Checker__evaluate_mapped_type_worker` (`27,243 B`).
  - Stage 2 verification on `zod` (separate corpus): `zod --fast` finished in **`0.2340s`** (`1,431` errors, vs `0.2771s`/`1,450` at `d050e67`); `zod --singleThreaded` finished in **`1.5598s`** (`1,462` errors, vs `1.5937s`/`1,496`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell matrix ran at `load 1.16 -> 1.74` (`3.8 -> 3.7 GiB` available RAM), extra checks (`--noCheck`, PGO vs plain) at `load 1.74 -> 5.19` (`3.7 -> 4.2 GiB` available), and direct head-to-head vs `v0.7.11-preview.1` (`d050e67`) at `load 5.19 -> 1.86` (`4.2 -> 4.1 GiB` available). `t3-web --fast` spiked on the initial round (`[0.7381, 0.9756, 0.7016]`, spread `37.1%`, `load1=3.25`) and was automatically rerun once (`0.7440s` vs `0.5387s`, `1.381x`, `load1=[3.31, 3.31, 3.76]`). `vscode --fast` won **uncontended** at `2.0979s` vs `2.1145s` (`0.992x`, `-701.3 MiB` RSS, `load1=[3.27, 3.81, 3.81]` / `[2.68, 3.27, 3.58]`). In head-to-head vs `d050e67`, `excalidraw default` wall showed `+10.27%` (`0.4554s` vs `0.4130s`, `load1=2.90`) while CPU time decreased `-1.22%` (`1.1729s` vs `1.1874s`).
  - Side-by-side rivals measured at `94417fe`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`94417fe`)

| Mode | Wall Wins vs `ts-rattle` (`d050e67 -> 94417fe`) | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`d050e67 -> 94417fe`) | Geomean `K/R` RSS (`d050e67 -> 94417fe`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`5/11 -> 5/11`** | **`9/11`** | `0.935x ->` **`0.9467x`** | `0.803x ->` **`0.8042x`** | vs `Bun 1.5.0`: **`5/11` wall wins (`0.8590x`)**, `0/11` RSS (`1.2518x`); vs `tsc 7.1.2` (`8` smaller repos): **`8/8` wall (`0.3178x`), `8/8` RSS (`0.4830x`)** |
| **`--fast`** | **`2/11 -> 2/11`** | **`6/11`** | `1.214x ->` **`1.1781x`** | `0.985x ->` **`0.9875x`** | Wins: **`sentry` (`0.809x`)**, **`vscode` (`0.992x` uncontended, `-701.3 MiB` RSS)**; `trpc-server` tied **`1.000x`** |
| **`--singleThreaded`** | **`3/11 -> 6/11`** | **`6/11`** | `1.085x ->` **`1.0535x`** | `0.996x ->` **`0.9908x`** | Wins: **`trpc-server` (`0.968x`)**, **`typeorm` (`0.926x`)**, **`excalidraw` (`0.977x`)**, **`playwright` (`0.922x`)**, **`t3-mobile` (`0.980x`)**, **`sentry` (`0.812x`)**; vs `tsc 7.1.2` ST (`8` smaller repos): **`8/8` wall (`0.3949x`), `8/8` RSS (`0.5755x`)** |
| **`--fast --noCheck`** | **`11/11`** | **`11/11`** | `0.504x ->` **`0.5038x`** (`1.98x` faster) | `0.430x ->` **`0.4251x`** (`2.35x` less RAM) | All 11 repos (`0.475x-0.556x` wall, `0.195x-0.623x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`10/11`** | — | `0.932x ->` **`0.9442x`** | `1.002x -> 1.0052x` | `10/11` faster (`+0.96%` to `+9.45%`); `trpc-server` `+0.28%` (`0.0707s` vs `0.0705s`) |

- **Differential conformance (500-case TypeScript compiler corpus, normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** against the reference Rust port (TypeScript 7.2-dev); **`488 / 500` (`97.6%`, `12` diffs, `0` crashes, `0` timeouts)** against `tsc 7.1.2`. The new diff vs `tsc 7.1.2` (`reactJsxReactResolvedNodeNext.tsx#check`) matches TypeScript 7.2-dev and differs from `tsc 7.1.2` by a single `--traceResolution` cache-hit wording line.
- **ASan+UBSan (no `jemalloc`):** **`9 / 9` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** across `trpc-server --fast` (`1.10s`), `excalidraw --singleThreaded` (`17.52s`), `excalidraw --fast` (`4.22s`), `t3-web --fast` (`10.99s`), `t3-server --fast` (`31.12s`), `sentry --fast` (`16.70s`), `vscode --fast` (`32.12s`), `typeUsedAsValueError.ts --strict false` (`0.28s`), and `zod --fast` (`2.40s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `94417fe`).

---

## 3. Full 11-Repo Benchmark Matrix (`94417fe`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) | `load1` med (`F`/`D`/`ST`) |
|---|---:|---:|---|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0678`/`0.0678` (`1.000x`) | `0.0708`/`0.0686` (`1.032x`) | `0.1292s`, `116.7M`, `e=0` | `0.1873s`/`177.6M` / `0.3578s`/`156.8M` | `0.1568`/`0.1620` (**`0.968x`**) | `161.4`/`142.2`/`111.0` vs `127.1`/`130.8`/`104.8` | `0` / `0` / `0` | `1.16`/`1.15`/`1.15` |
| `t3-shared` | 781 | 432,149 | `0.1390`/`0.1105` (`1.258x`) | `0.1539`/`0.1952` (**`0.788x`**) | `0.2058s`, `174.6M`, `e=0` | `0.6415s`/`410.6M` / `1.0712s`/`304.5M` | `0.4161`/`0.3852` (`1.080x`) | `248.6`/`221.6`/`181.3` vs `216.9`/`250.7`/`182.8` | `9` / `9` / `9` | `1.14`/`2.09`/`2.00` |
| `typeorm` | 3,568 | 386,097 | `0.2064`/`0.1807` (`1.142x`) | `0.2484`/`0.2240` (`1.109x`) | `0.2460s`, `172.2M`, `e=0` | `0.7041s`/`474.6M` / `1.7641s`/`376.5M` | `0.6479`/`0.6999` (**`0.926x`**) | `300.0`/`269.5`/`228.2` vs `251.3`/`255.0`/`216.9` | `195` / `195` / `202` | `2.72`/`3.30`/`2.95` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2386`/`0.2096` (`1.138x`) | `0.2920`/`0.4340` (**`0.673x`**) | `0.5060s`, `241.3M`, `e=0` | `1.2800s`/`782.1M` / `1.9308s`/`468.0M` | `0.8621`/`0.7367` (`1.170x`) | `305.1`/`277.2`/`242.5` vs `308.8`/`440.9`/`260.7` | `632` / `632` / `632` | `3.21`/`3.27`/`3.52` |
| `excalidraw` | 1,504 | 449,971 | `0.2726`/`0.1792` (`1.521x`) | `0.4028`/`0.3001` (`1.342x`) | `0.3454s`, `233.9M`, `e=0` | `0.9401s`/`651.0M` / `2.0133s`/`483.6M` | `0.7386`/`0.7563` (**`0.977x`**) | `313.6`/`304.9`/`253.9` vs `286.7`/`321.1`/`241.0` | `454` / `453-460` / `470` | `3.28`/`3.18`/`2.97` |
| `playwright` | 1,527 | 586,655 | `0.2097`/`0.1862` (`1.126x`) | `0.2537`/`0.2825` (**`0.898x`**) | `0.3213s`, `257.0M`, `e=0` | `0.8007s`/`626.6M` / `1.7487s`/`474.2M` | `0.6447`/`0.6991` (**`0.922x`**) | `345.0`/`326.9`/`284.1` vs `321.7`/`362.1`/`267.0` | `357-361` / `359-361` / `359` | `2.67`/`2.53`/`3.26` |
| `t3-mobile` | 3,893 | 878,179 | `0.3708`/`0.3421` (`1.084x`) | `0.5669`/`0.7269` (**`0.780x`**) | `0.5620s`, `405.1M`, `e=0` | `2.1610s`/`1,377.9M` / `3.4420s`/`785.3M` | `1.3401`/`1.3669` (**`0.980x`**) | `486.8`/`468.0`/`420.7` vs `523.8`/`740.8`/`448.8` | `943` / `943` / `943` | `3.48`/`3.93`/`3.68` |
| `t3-web` | 5,396 | 1,234,716 | `0.7440`/`0.5387` (`1.381x`)* | `1.3015`/`1.0308` (`1.263x`) | `0.9559s`, `587.4M`, `e=0` | `3.2497s`/`1,748.3M` / `5.8849s`/`1,158.8M` | `2.3667`/`2.1609` (`1.095x`) | `719.1`/`717.1`/`625.0` vs `753.7`/`984.8`/`652.9` | `1,754-1,759` / `1,759-1,760` / `1,760` | `3.31`/`4.12`/`2.88` |
| `t3-server` | 3,107 | 1,458,241 | `1.5727`/`0.8727` (`1.802x`) | `2.1102`/`1.9340` (`1.091x`) | `1.4852s`, `803.6M`, `e=1` | *(>2500M cap)* | `6.6228`/`3.5737` (`1.853x`) | `1,019.3`/`1,013.4`/`1,067.7` vs `1,121.6`/`1,412.4`/`953.2` | `1,413` / `1,414` / `1,416` | `2.69`/`3.67`/`2.99` |
| `sentry` | 12,957 | 2,113,224 | `1.1337`/`1.4015` (**`0.809x`**) | `1.5357`/`2.3738` (**`0.647x`**) | `4.2552s`, `1,126.2M`, `e=1` | *(>2500M cap)* | `4.9016`/`6.0324` (**`0.812x`**) | `1,203.6`/`1,197.6`/`1,184.2` vs `1,603.4`/`1,702.6`/`1,368.6` | `6,439-6,444` / `6,436-6,437` / `6,457` | `2.91`/`3.84`/`3.25` |
| `vscode` | 11,014 | 3,753,164 | `2.0979`/`2.1145` (**`0.992x`**) | `3.1637`/`2.9401` (`1.076x`) | `2.6060s`, `1,291.5M`, `e=0` | *(>2500M cap)* | `10.2677`/`9.5432` (`1.076x`) | `1,758.8`/`1,751.0`/`1,987.3` vs `2,460.1`/`2,445.5`/`2,205.1` | `8,200-8,201` / `8,193-8,196` / `8,192` | `3.81`/`4.56`/`2.61` |

*\*`t3-web --fast` spiked on the initial round (`[0.7381, 0.9756, 0.7016]`, spread `37.1%`, `load1=3.25`) and was automatically rerun once.*

### Direct Head-to-Head: `v0.7.12-preview.1` (`94417fe`) vs `v0.7.11-preview.1` (`d050e67`)

**Summary (15 core cells):** **`11/15` wall wins** (`0.9925x`), **`13/15` CPU wins** (`0.9827x`). By mode: `--fast` `3/5` wall (`0.9863x`), `4/5` CPU (`0.9790x`); `default` `3/5` wall (`1.0161x`), `4/5` CPU (`0.9942x`); `--singleThreaded` **`5/5` wall (`0.9756x`), `5/5` CPU (`0.9751x`)**.

| Repo | Mode | `94417fe` Wall / `d050e67` Wall (Δ%) | `94417fe` CPU / `d050e67` CPU (Δ%) | Peak RSS (Δ MiB) | Errs (Δ) | `load1` (`944`/`d050`) |
|---|---|---:|---:|---:|---:|---|
| `t3-server` | `fast` | `1.5354` / `1.6395` (**`-6.35%`**) | `12.4958` / `13.3802` (**`-6.61%`**) | `1,011.7` / `1,040.3` (**`-28.6`**) | `1,413` / `1,415` (`-2`) | `[5.19, 5.57, 5.21]` / `[5.57, 5.57, 5.57]` |
| `t3-server` | `default` | `2.1369` / `2.1972` (**`-2.74%`**) | `8.4993` / `8.6996` (`-2.30%`) | `1,011.7` / `1,044.5` (**`-32.8`**) | `1,414` / `1,416` (`-2`) | `[5.11, 5.10, 5.01]` / `[5.11, 5.10, 5.01]` |
| `t3-server` | `single` | `6.8165` / `7.0061` (**`-2.71%`**) | `6.8394` / `7.0641` (`-3.18%`) | `1,063.6` / `1,101.9` (**`-38.3`**) | `1,416` / `1,418` (`-2`) | `[4.02, 3.78, 2.99]` / `[4.49, 3.35, 3.16]` |
| `t3-web` | `fast` | `0.7493` / `0.7344` (`+2.03%`) | `4.6071` / `4.6681` (`-1.31%`) | `720.0` / `713.5` (`+6.5`) | `1,757` / `1,760` (`-3`) | `[2.68, 2.68, 3.35]` / `[2.68, 2.68, 3.35]` |
| `t3-web` | `default` | `1.3638` / `1.3258` (`+2.87%`) | `4.3336` / `4.2509` (`+1.95%`) | `710.2` / `707.1` (`+3.1`) | `1,760` / `1,755` (`+5`) | `[3.35, 3.48, 3.52]` / `[3.48, 3.48, 3.52]` |
| `t3-web` | `single` | `2.3927` / `2.4065` (`-0.57%`) | `2.4309` / `2.4483` (`-0.71%`) | `631.3` / `625.9` (`+5.4`) | `1,760` / `1,760` (`+0`) | `[3.32, 3.14, 2.96]` / `[3.14, 3.14, 2.96]` |
| `excalidraw` | `fast` | `0.2975` / `0.2861` (`+3.98%`) | `1.5295` / `1.4616` (`+4.65%`) | `314.9` / `319.6` (`-4.7`) | `454` / `454` (`+0`) | `[2.81, 2.81, 2.81]` / `[2.81, 2.81, 2.81]` |
| `excalidraw` | `default` | `0.4554` / `0.4130` (`+10.27%`)* | `1.1729` / `1.1874` (`-1.22%`) | `303.5` / `303.3` (`+0.2`) | `458` / `456` (`+2`) | `[2.90, 2.90, 2.90]` / `[2.90, 2.90, 2.90]` |
| `excalidraw` | `single` | `0.7503` / `0.7829` (`-4.16%`) | `0.7663` / `0.7962` (`-3.76%`) | `255.0` / `253.8` (`+1.2`) | `470` / `470` (`+0`) | `[2.75, 2.75, 2.75]` / `[2.90, 2.75, 2.75]` |
| `sentry` | `fast` | `1.1842` / `1.2143` (`-2.48%`) | `8.9886` / `9.2399` (`-2.72%`) | `1,187.4` / `1,179.1` (`+8.3`) | `6,443` / `6,632` (**`-189`**) | `[3.17, 3.48, 3.48]` / `[3.17, 3.17, 3.48]` |
| `sentry` | `default` | `1.6386` / `1.6451` (`-0.40%`) | `6.8567` / `6.8738` (`-0.25%`) | `1,172.8` / `1,172.1` (`+0.7`) | `6,441` / `6,634` (**`-193`**) | `[3.52, 3.48, 3.48]` / `[3.52, 3.48, 3.44]` |
| `sentry` | `single` | `5.0715` / `5.2190` (`-2.83%`) | `5.2045` / `5.3478` (`-2.68%`) | `1,172.6` / `1,196.0` (**`-23.4`**) | `6,457` / `6,649` (**`-192`**) | `[3.14, 2.89, 2.60]` / `[2.97, 2.90, 2.75]` |
| `vscode` | `fast` | `1.9518` / `2.0266` (**`-3.69%`**) | `15.7760` / `16.4607` (**`-4.16%`**) | `1,755.9` / `1,740.9` (`+15.0`) | `8,201` / `8,201` (`+0`) | `[3.57, 3.57, 3.84]` / `[2.92, 3.57, 3.84]` |
| `vscode` | `default` | `3.0697` / `3.1141` (`-1.43%`) | `13.2864` / `13.4250` (`-1.03%`) | `1,748.7` / `1,746.1` (`+2.6`) | `8,205` / `8,196` (`+9`) | `[4.31, 4.33, 4.33]` / `[4.36, 4.36, 4.63]` |
| `vscode` | `single` | `10.3955` / `10.5962` (`-1.89%`) | `10.5605` / `10.7881` (`-2.11%`) | `1,975.0` / `1,978.9` (`-3.9`) | `8,192` / `8,192` (`+0`) | `[3.17, 2.55, 2.31]` / `[3.56, 2.83, 2.11]` |

*\*`excalidraw default` wall showed `+10.27%` under `load1=2.90` while CPU time improved `-1.22%`.*

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0170` | `0.0335` | **`0.507x`** | `62.7` | `100.7` | **`0.623x`** | `1.68` |
| `t3-shared` | `0.0197` | `0.0369` | **`0.534x`** | `73.7` | `123.7` | **`0.596x`** | `1.68` |
| `typeorm` | `0.0433` | `0.0904` | **`0.479x`** | `95.1` | `182.8` | **`0.520x`** | `1.68` |
| `t3-client-runtime` | `0.0224` | `0.0472` | **`0.475x`** | `75.1` | `148.3` | **`0.506x`** | `1.68` |
| `excalidraw` | `0.0258` | `0.0508` | **`0.508x`** | `78.3` | `164.8` | **`0.475x`** | `1.68` |
| `playwright` | `0.0339` | `0.0610` | **`0.556x`** | `104.1` | `189.8` | **`0.548x`** | `1.68` |
| `t3-mobile` | `0.0522` | `0.1060` | **`0.492x`** | `119.1` | `288.9` | **`0.412x`** | `1.68` |
| `t3-web` | `0.0726` | `0.1483` | **`0.489x`** | `140.5` | `420.1` | **`0.334x`** | `1.71` |
| `t3-server` | `0.0780` | `0.1536` | **`0.508x`** | `167.7` | `476.0` | **`0.352x`** | `1.71` |
| `sentry` | `0.1380` | `0.2632` | **`0.524x`** | `246.3` | `724.7` | **`0.340x`** | `1.65` |
| `vscode` | `0.2077` | `0.4372` | **`0.475x`** | `280.5` | `1,437.9` | **`0.195x`** | `1.65` |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`, `load1`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `46.7K` / `73.7K` | `75.8K` / `245.7K` | `0.014+0.006` vs `0.023` | **`0.033`** / `0.039` | `16,045` / `904` | `1.003x` (`-0.28%`, `l1=2.16`) |
| `t3-shared` | `190.2K` / `195.6K` | `579.2K` / `800.9K` | `0.017+0.007` vs `0.032` | `0.093` / `0.071` | `25,553` / `943` | **`0.983x`** (`+1.75%`, `l1=2.16`) |
| `typeorm` | `222.4K` / `175.7K` | `347.9K` / `312.7K` | `0.025+0.015` vs `0.054` | **`0.113`** / `0.122` | `30,011` / `1,059` | **`0.916x`** (`+8.38%`, `l1=2.16`) |
| `t3-client-runtime` | `310.5K` / `325.6K` | `721.6K` / `2.77M` | `0.021+0.010` vs `0.038` | `0.204` / `0.155` | `32,973` / `1,019` | **`0.905x`** (`+9.45%`, `l1=2.16`) |
| `excalidraw` | `165.9K` / `210.8K` | `161.5K` / `541.7K` | `0.025+0.013` vs `0.042` | `0.224` / `0.126` | `27,614` / `969` | **`0.931x`** (`+6.85%`, `l1=2.71`) |
| `playwright` | `225.0K` / `351.2K` | `286.8K` / `590.3K` | `0.029+0.015` vs `0.052` | `0.134` / `0.124` | `30,267` / `1,084` | **`0.947x`** (`+5.26%`, `l1=2.71`) |
| `t3-mobile` | `438.5K` / `534.8K` | `907.1K` / `3.24M` | `0.052+0.027` vs `0.095` | `0.252` / `0.237` | `44,983` / `1,166` | **`0.913x`** (`+8.67%`, `l1=2.81`) |
| `t3-web` | `644.4K` / `744.8K` | `1.05M` / `4.35M` | `0.074+0.038` vs `0.139` | `0.537` / `0.383` | `43,025` / `1,324` | **`0.990x`** (`+0.96%`, `l1=3.23`) |
| `t3-server` | `1.60M` / `1.41M` | `2.94M` / `10.08M` | `0.089+0.055` vs `0.147` | `1.355` / `0.723` | `77,444` / `56,320` | **`0.908x`** (`+9.16%`, `l1=3.61`) |
| `sentry` | `1.10M` / `1.91M` | `1.20M` / `5.87M` | `0.146+0.084` vs `0.246` | **`0.780`** / `1.109` | `120,779` / `192,412` | **`0.934x`** (`+6.63%`, `l1=4.66`) |
| `vscode` | `2.01M` / `2.88M` | `1.51M` / `3.66M` | `0.364+0.215` vs `0.421` | **`1.232`** / `1.464` | `338,264` / `418,875` | **`0.961x`** (`+3.87%`, `l1=4.82`) |

### Slab Memory Highlights (`KESTREL_TRACE_MEM=1`)

| Target | `os_rss` (MiB) | `rss_peak` (MiB, Δ vs `d050`) | `ALL_SLABS_MB` (Δ) | `types` (`cnt`/`MB`) | `mappers` (`cnt`/`MB`, Δ) | `rsym` (`cnt`/`cap`, LF%) | `fsmp` (`cnt`/`cap`, LF%) | `load1` |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `t3-server_fast` | `1,008.2` | **`872.1`** (`-49.50`) | `222.88` (`-0.74`) | `1,597,455`/`50.00` | `765,199`/`20.50` (`-0.50`) | `41,839`/`262,144` (`16.0%`) | `282,146`/`524,288` (`53.8%`) | `7.40` |
| `t3-server_default` | `1,007.4` | `939.0` | `220.99` | `1,574,159`/`50.00` | `753,839`/`21.00` | `59,250`/`262,144` (`22.6%`) | `274,787`/`524,288` (`52.4%`) | `7.40` |
| `t3-web_fast` | `708.0` | `670.1` (`-4.10`) | `95.88` (`+0.06`) | `647,439`/`20.00` | `263,983`/`7.00` (`+0.00`) | `38,046`/`262,144` (`14.5%`) | `117,444`/`524,288` (`22.4%`) | `6.72` |
| `excalidraw_fast` | `315.1` | `272.8` (`-6.80`) | `26.38` (`-0.75`) | `162,575`/`5.00` | `43,103`/`1.50` (`+0.00`) | `7,357`/`262,144` (`2.8%`) | `22,856`/`131,072` (`17.4%`) | `6.50` |
| `sentry_fast` | `1,182.2` | `1,124.1` (`+2.00`) | `171.88` (`+0.44`) | `1,095,951`/`34.00` | `295,935`/`9.50` (`+0.50`) | `16,022`/`524,288` (`3.1%`) | `124,235`/`262,144` (`47.4%`) | `6.50` |
| `vscode_fast` | `1,750.5` | `1,247.2` (`+2.60`) | `259.30` (`+0.00`) | `2,009,615`/`62.00` | `430,911`/`9.50` (`+0.00`) | `101,168`/`524,288` (`19.3%`) | `232,427`/`262,144` (**`88.7%`**) | `6.30` |

Kestrel creates fewer types than `ts-rattle` on **`9/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`4/11`** repos (`trpc-server`, `typeorm`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `94417fe` confirm `checker__fast_worker_loop` stays compact (`4,859 B`), `checker__Checker__check_unused_in_node` is fully fused (`0 B` standalone symbol), `t3-server` dropped `-6.35%` wall / `-6.61%` CPU / `-28.6 MiB` RSS (`--fast`), `-38.3 MiB` RSS (`--singleThreaded`), and internal `rss_peak` fell `921.6 -> 872.1 MiB` (`-49.5 MiB`), while `sentry` dropped `-23.4 MiB` ST RSS and `-192` ST errors. Top remaining targets:

1. **`t3-server` `--fast` (`1.802x`) and `--singleThreaded` (`1.853x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`1.80%`), `infer_types_memo_try` (`1.66%`), `get_property_of_type_ex_depth` (`1.58%`), and `get_type_at_flow_node_walk` (`1.56%`). In `--singleThreaded`, `get_property_of_type_ex_depth` (`2.42%`), `check_expression_worker` (`1.85%`), `resolve_symbol_with_meaning_nonshared` (`1.70%`), and `instantiate_type_slow` (`1.65%`) lead.
2. **Shared pair cache sizing & lookup overhead:** `FastSharedPairCache` `fast_simple_mapper` uses a `262,144`-slot tier when `size_hint > 1.2M` (smaller than the `524,288` tier used for `t3-web` and `t3-server`), so `vscode` reaches **`88.7%`** load factor (`232,427 / 262,144`). `FastSharedPairCache__insert_or_get_slow` accounts for `2.82%` on `excalidraw --fast`, `1.94%` on `t3-web --fast`, `1.24%` on `sentry --fast`, `0.91%` on `t3-server --fast`, and `0.71%` on `vscode --fast`; `resolve_name_atom` is `2.03%` on `vscode --fast` and `1.91%` on `excalidraw --fast`.
3. **OS syscalls & allocator internals:** `libc:syscall` is `2.17%` (`t3-server --fast`), `3.34%` (`excalidraw --fast`), `4.43%` (`sentry --fast`), `4.91%` (`t3-web --fast`), and `5.18%` (`vscode --fast`); `libc:[internal]` accounts for `2.69%-5.54%` across large repos.
4. **Remaining correctness & determinism items:** The 500-case TypeScript compiler corpus reaches `490/500` (`98.0%`) vs TypeScript 7.2-dev and `488/500` (`97.6%`) vs `tsc 7.1.2` with `0` crashes and `0` timeouts. `trpc-server` reports `0` errors across all 3 modes. Minor parallel error-count variance remains on `excalidraw` (`453-460` `default`), `playwright` (`357-361` `--fast`, `359-361` `default`), `t3-web` (`1,754-1,759` `--fast`, `1,759-1,760` `default`), `sentry` (`6,439-6,444` `--fast`, `6,436-6,437` `default`), and `vscode` (`8,200-8,201` `--fast`, `8,193-8,196` `default`).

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
