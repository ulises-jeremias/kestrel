# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.10-preview.1`** (audited 33-cell matrix at `ce579bf`; shipped release binary at **`237608d`**, `2026-12-31`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Audited benchmark binary (`ce579bf`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` — `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,067,232 B` profile data covering `7,428` functions, `144,216` blocks, and `3.40B` total count).
  - Profile-guided stripped binary (`ce579bf` audited matrix): **`7,507,744 B`** (`7,813,896 B` unstripped; `.text = 7,288,795 B`, `.data = 212,256 B`, `.bss = 155,665 B`, `sha256: 11dcef4c5b93957ca4d63a51602815c708481586c6994bfca680f270f819b720`). Shipped `v0.7.10-preview.1` release binary (`237608d`, adding concrete scalar disjointness for deferred `Exclude` restoring `trpc-server` `1 -> 0` across all 3 modes): **`7,499,552 B`** stripped (`7,806,248 B` unstripped, `sha256: 3b5d3db95ecb5c85dda2affce0887169256078751ad33e611d081821b58a7982`; held-out PGO `2,068,640 B`, `7,432` functions, `144,348` blocks, `3.45B` total count; plain ThinLTO `6,418,208 B` stripped).
  - Plain ThinLTO + `jemalloc` stripped binary (`ce579bf`): **`6,410,016 B`** (`6,686,376 B` unstripped; `.text = 6,191,947 B`, `.data = 210,704 B`, `.bss = 155,665 B`; PGO `.text` delta `+17.7%`).
  - Key PGO symbol sizes (`927801d -> ce579bf`): `checker__fast_worker_loop` **`4,869 B`** (vs `4,859 B`, `4,911 B` in plain ThinLTO); `checker__Checker__resolve_sig_inferred_targs` **`6,220 B`** (vs `6,237 B`); `checker__Checker__collect_unused_refs_in_node` **`11,714 B`** (vs `11,742 B`); `checker__Checker__check_unused_in_node` **`14,439 B`** (vs `14,435 B`). Top `.text` symbols: `checker__Checker__narrow_type_by_value_equality` (`27,695 B`), `checker__Checker__check_function_expression` (`26,565 B`), `checker__Checker__evaluate_mapped_type_worker` (`25,939 B`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** `bench33` started quiet (`load 1.42, 2.39, 2.24`, `4.1 GiB` available RAM) for the first 25 cells (with `tsc 7.1.2` on the 8 smaller repos; `t3-server default` hit the `MemoryHigh=2500M` cap under `tsc 7.1.2`, so the remaining 8 cells ran without `tsc 7.1.2` at `load 2.45 -> 1.68`, `4.4 -> 5.2 GiB` available). `t3-web --fast` (initial 31.6% spread) and `vscode --fast`/`default` (>33% spread) were cleanly rerun (`vscode` reruns at `load 4.93 -> 6.12`, `4.7 GiB` available); audit ended at `load 2.84, 2.27, 2.29`.
  - Side-by-side rivals measured at `ce579bf`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` on `9/11` repos and `rc=1` on `t3-server` and `sentry` (with `0` `TSxxxx`-formatted errors parsed by the harness on all 11).

---

## 2. Executive Summary (`ce579bf` matrix / `237608d` release binary)

| Mode | Wall Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`927801d -> ce579bf`) | Geomean `K/R` RSS (`927801d -> ce579bf`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`5 / 11`** | **`9 / 11`** | `0.991x ->` **`0.977x`** | `0.804x -> 0.811x` | vs `Bun 1.5.0`: **`5 / 11` wall wins (`0.911x` geomean, `8.9%` faster)**, `0 / 11` RSS (`1.268x`); vs `tsc 7.1.2` (`8` smaller repos): **`8 / 8` wall (`0.330x`), `8 / 8` RSS (`0.486x`)** |
| **`--fast`** | **`1 / 11`** | **`6 / 11`** | `1.220x -> 1.226x` | `0.986x -> 0.994x` | Wins: **`sentry` (`1.1605s` vs `1.3326s`, `0.871x`)**; `vscode` `2.0851s` vs `1.9688s` (`1.059x`, `0.707x` RSS) |
| **`--singleThreaded`** | **`3 / 11`** | **`5 / 11`** | `1.111x -> 1.120x` | `0.999x -> 1.003x` | Wins: **`trpc-server` (`0.998x`)**, **`playwright` (`0.972x`)**, **`sentry` (`0.867x`)**; vs `tsc 7.1.2` (`8` smaller repos): **`8 / 8` wall (`0.412x`), `8 / 8` RSS (`0.582x`)** |
| **`--fast --noCheck`** | **`11 / 11`** | **`11 / 11`** | `0.491x -> 0.506x` (`1.98x` faster) | `0.427x -> 0.430x` (`2.32x` less RAM) | All 11 repos (`0.475x–0.533x` wall, `0.197x–0.645x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`11 / 11`** | — | `0.934x -> 0.937x` | `1.003x -> 1.004x` | `+2.2%` to `+10.0%` faster across all 11 repos at neutral RSS |

- **Differential conformance (`oracle-500` vs `tsc 7.1.2`):** **`489 / 500` exact (`97.8%`, `+5` vs `v0.7.9-preview.1`, `+41` vs prior `448/500` baseline, `11` differences, `0` regressions, `0` crashes, `0` timeouts)**; **`492 / 500` semantic (`98.4%`)** with identical exit codes and `(file, line, col, TSxxxx)` error sets.
- **ASan+UBSan (no `jemalloc`):** **`5 / 5` clean (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** on `trpc-server --fast` (`0.97s`), `typeUsedAsValueError.ts --strict false` (`0.21s`), `zod --fast` (`3.42s`), `t3-server --fast` (`32.44s`), and `excalidraw --singleThreaded` (`ulimit -s 32768`; default 8 MiB stack hit `-O0` ASan+UBSan frame-bloat stack-overflow in `narrow_type_by_assignment <-> get_type_at_flow_node_worker`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `ce579bf`).

---

## 3. Full 11-Repo Benchmark Matrix (`ce579bf` audited matrix)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) |
|---|---:|---:|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0675`/`0.0621` (`1.087x`) | `0.0753`/`0.0692` (`1.088x`) | `0.1266s`, `115.1M`, `rc=0` | `0.1850s`/`177.9M` / `0.3599s`/`154.8M` | `0.1611`/`0.1615` (**`0.998x`**) | `161.0`/`141.6`/`111.8` vs `129.2`/`132.3`/`106.8` | `1` / `1` / `1` (`0` on `237608d`) |
| `t3-shared` | 781 | 432,149 | `0.1455`/`0.1076` (`1.352x`) | `0.1569`/`0.1921` (**`0.817x`**) | `0.2032s`, `177.2M`, `rc=0` | `0.6305s`/`394.8M` / `1.0766s`/`309.0M` | `0.4224`/`0.3746` (`1.128x`) | `249.9`/`222.6`/`183.1` vs `217.1`/`248.3`/`182.7` | `9` / `9` / `9` |
| `typeorm` | 3,568 | 386,097 | `0.2088`/`0.1803` (`1.158x`) | `0.2540`/`0.2253` (`1.127x`) | `0.2148s`, `170.4M`, `rc=0` | `0.7017s`/`476.0M` / `1.7585s`/`369.1M` | `0.7332`/`0.6971` (`1.052x`) | `291.5`/`269.4`/`225.5` vs `251.5`/`256.8`/`216.8` | `195` / `195` / `202` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2397`/`0.2077` (`1.154x`) | `0.3025`/`0.4242` (**`0.713x`**) | `0.4768s`, `239.6M`, `rc=0` | `1.2683s`/`820.4M` / `1.9423s`/`446.3M` | `0.9100`/`0.7172` (`1.269x`) | `306.6`/`284.1`/`254.2` vs `311.2`/`440.4`/`262.6` | `632` / `632` / `632` |
| `excalidraw` | 1,504 | 449,971 | `0.2835`/`0.1821` (`1.557x`) | `0.4017`/`0.2979` (`1.348x`) | `0.3297s`, `233.2M`, `rc=0` | `0.9509s`/`647.3M` / `2.0158s`/`466.6M` | `0.7606`/`0.7421` (`1.025x`) | `318.1`/`305.4`/`256.1` vs `285.5`/`320.8`/`242.9` | `463` / `463–465` / `479` |
| `playwright` | 1,527 | 586,655 | `0.2082`/`0.1760` (`1.183x`) | `0.2533`/`0.2872` (**`0.882x`**) | `0.3066s`, `255.8M`, `rc=0` | `0.7694s`/`628.1M` / `1.7194s`/`474.1M` | `0.6659`/`0.6854` (**`0.972x`**) | `349.2`/`324.6`/`288.0` vs `321.4`/`359.4`/`267.3` | `360–361` / `360` / `360` |
| `t3-mobile` | 3,893 | 878,179 | `0.3735`/`0.3422` (`1.091x`) | `0.5804`/`0.7106` (**`0.817x`**) | `0.5495s`, `403.9M`, `rc=0` | `2.0801s`/`1,350.3M` / `3.4766s`/`854.2M` | `1.3858`/`1.3492` (`1.027x`) | `494.3`/`478.1`/`420.0` vs `526.1`/`744.9`/`450.6` | `946` / `946` / `946` |
| `t3-web` | 5,396 | 1,234,716 | `0.7479`/`0.5309` (`1.409x`) | `1.2939`/`1.0279` (`1.259x`) | `0.8828s`, `589.0M`, `rc=0` | `3.1293s`/`1,774.2M` / `5.8816s`/`1,168.6M` | `2.4272`/`2.1600` (`1.124x`) | `732.3`/`724.3`/`628.9` vs `757.6`/`985.6`/`652.7` | `1,764–1,769` / `1,766–1,768` / `1,770` |
| `t3-server` | 3,107 | 1,458,241 | `1.5813`/`0.8599` (`1.839x`) | `2.3069`/`1.9297` (`1.196x`) | `1.4041s`, `797.0M`, `rc=1` | *(>2500M cap)* | `7.1983`/`3.5405` (`2.033x`) | `1,100.4`/`1,091.8`/`1,139.7` vs `1,126.3`/`1,417.7`/`953.2` | `1,453` / `1,453–1,454` / `1,456` |
| `sentry` | 12,957 | 2,113,224 | `1.1605`/`1.3326` (**`0.871x`**) | `1.6006`/`2.3066` (**`0.694x`**) | `4.5527s`, `1,123.2M`, `rc=1` | *(>2500M cap)* | `5.1497`/`5.9417` (**`0.867x`**) | `1,200.9`/`1,183.4`/`1,213.7` vs `1,602.6`/`1,699.6`/`1,369.0` | `6,663–6,671` / `6,668` / `6,712` |
| `vscode` | 11,014 | 3,753,164 | `2.0851`/`1.9688` (`1.059x`) | `3.0353`/`2.8560` (`1.063x`) | `2.6246s`, `1,287.8M`, `rc=0` | *(>2500M cap)* | `10.5741`/`9.2798` (`1.139x`) | `1,748.7`/`1,733.5`/`1,996.3` vs `2,472.0`/`2,450.3`/`2,205.8` | `8,195–8,209` / `8,205–8,245` / `8,200` |

### `v0.7.9-preview.1` (`927801d`) -> `ce579bf` Deltas

| Repo | `--fast` Wall (Δ) | `default` Wall (Δ) | `--singleThreaded` Wall (Δ) | `--fast` RSS (MiB) | `--fast` Errs |
|---|---|---|---|---|---|
| `trpc-server` | `0.0690 -> 0.0675` (`-2.2%`) | `0.0704 -> 0.0753` (`+7.0%`) | `0.1766 -> 0.1611` (**`-8.8%`**) | `161.7 -> 161.0` (`-0.7`) | `0 -> 1` (`0` on `237608d`) |
| `t3-shared` | `0.1383 -> 0.1455` (`+5.2%`) | `0.1917 -> 0.1569` (**`-18.1%`**) | `0.4075 -> 0.4224` (`+3.7%`) | `244.1 -> 249.9` (`+5.8`) | `9 -> 9` |
| `typeorm` | `0.2131 -> 0.2088` (`-2.0%`) | `0.2569 -> 0.2540` (`-1.1%`) | `0.7534 -> 0.7332` (`-2.7%`) | `293.2 -> 291.5` (`-1.7`) | `211 -> 195` (`-16`) |
| `t3-client-runtime` | `0.2646 -> 0.2397` (**`-9.4%`**) | `0.3682 -> 0.3025` (**`-17.8%`**) | `1.0456 -> 0.9100` (**`-13.0%`**) | `303.7 -> 306.6` (`+2.9`) | `632 -> 632` |
| `excalidraw` | `0.3021 -> 0.2835` (**`-6.2%`**) | `0.4059 -> 0.4017` (`-1.0%`) | `0.7631 -> 0.7606` (`-0.3%`) | `313.1 -> 318.1` (`+5.0`) | `559 -> 463` (**`-96`**) |
| `playwright` | `0.2061 -> 0.2082` (`+1.0%`) | `0.2717 -> 0.2533` (**`-6.8%`**) | `1.0350 -> 0.6659` (**`-35.7%`**) | `342.3 -> 349.2` (`+6.9`) | `357–360 -> 360–361` |
| `t3-mobile` | `0.3734 -> 0.3735` (`+0.0%`) | `0.6947 -> 0.5804` (**`-16.4%`**) | `1.3682 -> 1.3858` (`+1.3%`) | `480.5 -> 494.3` (`+13.8`) | `946 -> 946` |
| `t3-web` | `0.7032 -> 0.7479` (`+6.4%`) | `1.3580 -> 1.2939` (`-4.7%`) | `2.3688 -> 2.4272` (`+2.5%`) | `718.1 -> 732.3` (`+14.2`) | `1,767–1,769 -> 1,764–1,769` |
| `t3-server` | `1.6790 -> 1.5813` (**`-5.8%`**) | `2.5347 -> 2.3069` (**`-9.0%`**) | `7.1053 -> 7.1983` (`+1.3%`) | `1,094.4 -> 1,100.4` (`+6.0`) | `1,451–1,457 -> 1,453` |
| `sentry` | `1.1545 -> 1.1605` (`+0.5%`) | `1.5058 -> 1.6006` (`+6.3%`) | `4.9339 -> 5.1497` (`+4.4%`) | `1,210.1 -> 1,200.9` (`-9.2`) | `6,723–6,727 -> 6,663–6,671` (**`-57..-62`**) |
| `vscode` | `2.0642 -> 2.0851` (`+1.0%`) | `3.0514 -> 3.0353` (`-0.5%`) | `10.1916 -> 10.5741` (`+3.8%`) | `1,756.9 -> 1,748.7` (`-8.2`) | `8,206–8,216 -> 8,195–8,209` (`-10`) |

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS |
|---|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0178` | `0.0337` | **`0.528x`** | `67.7` | `104.9` | **`0.645x`** |
| `t3-shared` | `0.0190` | `0.0362` | **`0.525x`** | `72.9` | `121.3` | **`0.601x`** |
| `typeorm` | `0.0433` | `0.0866` | **`0.500x`** | `95.3` | `181.0` | **`0.526x`** |
| `t3-client-runtime` | `0.0222` | `0.0465` | **`0.477x`** | `75.2` | `150.4` | **`0.500x`** |
| `excalidraw` | `0.0263` | `0.0493` | **`0.533x`** | `82.8` | `164.6` | **`0.503x`** |
| `playwright` | `0.0301` | `0.0599` | **`0.502x`** | `104.7` | `190.1` | **`0.551x`** |
| `t3-mobile` | `0.0529` | `0.1012` | **`0.523x`** | `116.7` | `288.8` | **`0.404x`** |
| `t3-web` | `0.0697` | `0.1467` | **`0.475x`** | `143.6` | `418.5` | **`0.343x`** |
| `t3-server` | `0.0778` | `0.1581` | **`0.492x`** | `168.9` | `474.2` | **`0.356x`** |
| `sentry` | `0.1381` | `0.2590` | **`0.533x`** | `250.6` | `738.4` | **`0.339x`** |
| `vscode` | `0.2161` | `0.4458` | **`0.485x`** | `283.2` | `1,439.2` | **`0.197x`** |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `48.3K` / `72.7K` | `87.0K` / `245.8K` | `0.013+0.005` vs `0.024` | `0.033` / `0.033` | `14,589` / `896` | **`0.978x`** (`+2.2%`) |
| `t3-shared` | `201.6K` / `193.1K` | `585.6K` / `788.3K` | `0.019+0.008` vs `0.034` | `0.098` / `0.067` | `25,683` / `946` | **`0.932x`** (`+6.8%`) |
| `typeorm` | `233.7K` / `175.5K` | `371.5K` / `313.1K` | `0.025+0.016` vs `0.050` | `0.124` / `0.116` | `31,201` / `1,039` | **`0.959x`** (`+4.1%`) |
| `t3-client-runtime` | `326.9K` / `326.0K` | `723.5K` / `2.80M` | `0.021+0.011` vs `0.040` | `0.194` / `0.157` | `34,001` / `1,034` | **`0.909x`** (`+9.1%`) |
| `excalidraw` | `165.9K` / `211.0K` | `154.0K` / `538.9K` | `0.024+0.012` vs `0.047` | `0.208` / `0.130` | `27,560` / `1,012` | **`0.904x`** (`+9.6%`) |
| `playwright` | `233.5K` / `351.7K` | `295.6K` / `590.8K` | `0.029+0.014` vs `0.051` | `0.132` / `0.131` | `31,074` / `1,079` | **`0.947x`** (`+5.3%`) |
| `t3-mobile` | `458.0K` / `538.1K` | `908.4K` / `3.26M` | `0.051+0.026` vs `0.093` | `0.260` / `0.240` | `48,524` / `1,201` | **`0.943x`** (`+5.7%`) |
| `t3-web` | `675.3K` / `744.6K` | `1.09M` / `4.42M` | `0.074+0.039` vs `0.139` | `0.809`* / `0.384` | `44,968` / `1,329` | **`0.937x`** (`+6.3%`) |
| `t3-server` | `1.87M` / `1.42M` | `3.50M` / `10.21M` | `0.085+0.053` vs `0.145` | `1.486` / `0.726` | `91,212` / `56,911` | **`0.958x`** (`+4.2%`) |
| `sentry` | `1.14M` / `1.90M` | `1.20M` / `5.87M` | `0.146+0.085` vs `0.250` | **`0.812`** / `1.107` | `162,743` / `233,193` | **`0.945x`** (`+5.5%`) |
| `vscode` | `2.08M` / `2.88M` | `1.55M` / `3.66M` | `0.275+0.175` vs `0.419` | **`1.456`** / `1.597` | `358,258` / `429,021` | **`0.900x`** (`+10.0%`) |

*\*Separate `--extendedDiagnostics` capture on `t3-web` recorded `Check time: 0.809s / Total time: 0.961s` vs timed `wall_med: 0.7479s`.*

Kestrel creates fewer types than `ts-rattle` on **`7/11`** repos and fewer generic instantiations on **`10/11`** repos, beats `ts-rattle` on the `--fast` Check phase on **`2/11`** repos (`sentry`, `vscode`), and ties `trpc-server` (`0.033s`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `ce579bf` confirm `checker__fast_worker_loop` stays compact (`4,869 B`) and lazy deferred conditional branches cut `t3-server` wall and RSS while eliminating `-96` false errors on `excalidraw` and `-48` on `sentry`. Top remaining targets:

1. **`t3-server` `--fast` (`1.839x`) and `--singleThreaded` (`2.033x`) gap:** Top checker CPU samples in `--fast` are `infer_from_signature` (`1.84%`), `build_signature_from_declaration_worker` (`1.62%`), `instantiate_type_slow` (`1.47%`), `get_property_of_type_ex_depth` (`1.42%`), `get_type_at_flow_node` (`1.27%`), `instantiate_signature_entry_slow` (`1.24%`), and `check_expression_worker` (`1.23%`). In `--singleThreaded`, `get_property_of_type_ex_depth` (`2.46%`), `check_expression_worker` (`1.90%`), and `resolve_call_multi_sig_ex` (`1.72%`) lead.
2. **Shared pair cache & name lookup on `excalidraw`, `t3-web`, and `vscode`:** `FastSharedPairCache__insert_or_get_slow` is `3.11%` on `excalidraw --fast` and `2.18%` on `t3-web --fast`; `resolve_name_atom` is `2.68%` on `vscode --fast` and `1.52%` on `sentry --fast`.
3. **OS syscalls & allocator internals:** `libc:syscall` is `2.45%` (`t3-server --fast`), `3.87%` (`vscode --fast`), `5.41%` (`sentry --fast`), and `5.57%` (`t3-web --fast`); `libc:[internal]` / `jemalloc` internals account for `2.56%–5.47%` across large repos.
4. **Remaining correctness & determinism items:** `oracle-500` normalized parity reached `489/500` (`492/500` semantic, `0` regressions, `0` crashes, `0` timeouts). Release commit `237608d` restores `trpc-server` `1 -> 0` across all 3 modes. Minor parallel error-count variance remains on `playwright` (`360–361`), `t3-web` (`1,764–1,769`), `t3-server` (`1,453–1,454` `default`), `sentry` (`6,663–6,671`), and `vscode` (`8,195–8,209` `--fast`, `8,205–8,245` `default`).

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
