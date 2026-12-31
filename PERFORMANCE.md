# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.11-preview.1`** (`main @ d050e67`, `2026-12-31`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release & benchmark binary (`d050e67`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,075,464 B` profile data covering `7,456` functions, `144,899` blocks, and `3.43B` total count vs `3.40B` in `ce579bf`).
  - Profile-guided stripped binary (`d050e67`): **`7,528,224 B`** (`7,835,576 B` unstripped; `.text = 7,310,091 B`, `.data = 212,512 B`, `.bss = 155,665 B`, `sha256: aabd7418670537832e073e7d53ce5c7b5a87903f9f2b4b148d9e0d130b0c7b2d`).
  - Plain ThinLTO + `jemalloc` stripped binary (`d050e67`): **`6,442,784 B`** (`6,720,392 B` unstripped; `.text = 6,221,155 B`, `.data = 210,976 B`, `.bss = 155,665 B`; PGO `.text` delta `+1,088,936 B`, `+17.5%`).
  - Key PGO symbol sizes (`ce579bf -> d050e67`): `checker__fast_worker_loop` **`4,871 B`** (vs `4,869 B`, `4,911 B` in plain ThinLTO); `checker__Checker__resolve_sig_inferred_targs` **`6,233 B`** (vs `6,220 B`, `2,662 B` plain); `checker__Checker__collect_unused_refs_in_node` **`11,747 B`** (vs `11,714 B`, `2,946 B` plain); `checker__Checker__check_unused_in_node` **`14,435 B`** (vs `14,439 B`, `8,810 B` plain); `checker__Checker__check_unused_identifiers_in_file` **`2,346 B`**. Top `.text` symbols: `checker__Checker__check_function_expression` (`30,113 B`), `checker__Checker__narrow_type_by_value_equality` (`27,495 B`), `checker__Checker__evaluate_mapped_type_worker` (`25,586 B`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, `19 GiB` swap, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host load transparency:** Main 33-cell benchmark ran at `load 1.70 -> 1.94` (`4.0 -> 4.3 GiB` available RAM). The `tsc 7.1.2 --singleThreaded` rerun on the 8 smaller repos and `vscode --fast` re-probe ran at `load 6.21 -> 6.49` (`3.3 -> 3.6 GiB` available). In `vscode --fast`, shared-host load reached `5.8-10.4` with `ts-rattle` Peak RSS at `2,462.4 MiB` near the `2,500 MiB` cgroup cap, driving `2.7827s` vs `2.8968s` (`0.961x`); uncontended round 2 was `2.1212s` vs `2.0656s`. Initial spiked rounds remain noted for transparency (`[3.6857, 3.0693, 2.0422]` vs `[2.2099, 2.8582, 2.1058]`).
  - Side-by-side rivals measured at `d050e67`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build), **`Bun 1.5.0`** (`default` mode), and **`tsc 7.1.2`** (`default` & `--singleThreaded` on the 8 smaller repos inside the `2.5 GiB` memory cap; `t3-server`, `sentry`, and `vscode` exceeded `2500M`). Historical reference figures for the 3 largest repos (`tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, `ts-rust 0.8.0`) appear on the website for context.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` with `0` errors on `9/11` repos and exits `1` with `1` error on `t3-server` and `sentry`.

---

## 2. Executive Summary (`d050e67`)

| Mode | Wall Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`ce579bf -> d050e67`) | Geomean `K/R` RSS (`ce579bf -> d050e67`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`5 / 11`** | **`9 / 11`** | `0.977x ->` **`0.935x`** | `0.811x ->` **`0.803x`** | vs `Bun 1.5.0`: **`5 / 11` wall wins (`0.859x` geomean)**, `0 / 11` RSS (`1.251x`); vs `tsc 7.1.2` (`8` smaller repos): **`8 / 8` wall (`0.324x`), `8 / 8` RSS (`0.473x`)** |
| **`--fast`** | **`2 / 11`** | **`6 / 11`** | `1.226x ->` **`1.214x`** | `0.994x ->` **`0.985x`** | Wins: **`sentry` (`1.1281s` vs `1.3405s`, `0.842x`)**, `vscode` (`2.7827s` vs `2.8968s`, `0.961x`, host-load caveat above) |
| **`--singleThreaded`** | **`3 / 11`** | **`6 / 11`** | `1.120x ->` **`1.085x`** | `1.003x ->` **`0.996x`** | Wins: **`trpc-server` (`0.982x`)**, **`playwright` (`0.924x`)**, **`sentry` (`0.823x`)**; vs `tsc 7.1.2` (`8` smaller repos): **`8 / 8` wall (`0.408x`), `8 / 8` RSS (`0.580x`)** |
| **`--fast --noCheck`** | **`11 / 11`** | **`11 / 11`** | `0.506x ->` **`0.504x`** (`1.98x` faster) | `0.430x -> 0.430x` (`2.33x` less RAM) | All 11 repos (`0.454x-0.560x` wall, `0.197x-0.652x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`11 / 11`** | — | `0.937x ->` **`0.932x`** | `1.004x -> 1.002x` | `+1.6%` to `+12.4%` faster across all 11 repos at neutral RSS |

- **Differential conformance (`oracle-500`, normalized):** **`490 / 500` (`98.0%`, `10` diffs, `0` crashes, `0` timeouts)** against TypeScript 7.2-dev; **`489 / 500` (`97.8%`, `11` diffs, `+0/-0` vs `ce579bf`)** against TypeScript 7.1.2 (`tsc`). The single extra diff against `tsc 7.1.2` is `corpus/compiler/controlFlowNullishCoalescingFalsyLeft.ts#check`, matching TypeScript 7.2 behavior.
- **ASan+UBSan (no `jemalloc`):** **`5 / 5` clean on the default `8 MiB` stack (`0` memory/UB hits, `stderr=0 B`, `detect_leaks=0`)** on `trpc-server --fast` (`rc=0`, `1.344s`), `excalidraw --singleThreaded` (`rc=2`, `22.161s`), `typeUsedAsValueError.ts --strict false` (`rc=2`, `0.379s`), `zod --fast` (`rc=2`, `5.797s`), and `t3-server --fast` (`rc=2`, `34.724s`).
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `d050e67`).

---

## 3. Full 11-Repo Benchmark Matrix (`d050e67`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `tsc 7.1.2` (`default` / `ST`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) |
|---|---:|---:|---|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0677`/`0.0623` (`1.087x`) | `0.0700`/`0.0693` (`1.010x`) | `0.1269s`, `115.9M`, `rc=0` | `0.1790s`/`187.6M` / `0.3803s`/`156.6M` | `0.1588`/`0.1618` (**`0.982x`**) | `157.6`/`142.8`/`111.1` vs `127.4`/`132.9`/`104.9` | `0` / `0` / `0` |
| `t3-shared` | 781 | 432,149 | `0.1374`/`0.0999` (`1.375x`) | `0.1533`/`0.1957` (**`0.783x`**) | `0.1987s`, `177.6M`, `rc=0` | `0.6150s`/`404.9M` / `1.0719s`/`305.0M` | `0.4207`/`0.3857` (`1.091x`) | `249.4`/`221.7`/`180.6` vs `216.8`/`248.8`/`184.3` | `9` / `9` / `9` |
| `typeorm` | 3,568 | 386,097 | `0.2068`/`0.1750` (`1.182x`) | `0.2527`/`0.2227` (`1.135x`) | `0.2374s`, `171.0M`, `rc=0` | `0.6955s`/`487.9M` / `1.7641s`/`370.1M` | `0.7156`/`0.7025` (`1.019x`) | `294.7`/`264.5`/`219.9` vs `253.3`/`261.1`/`216.6` | `195` / `195` / `202` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2376`/`0.2088` (`1.138x`) | `0.2854`/`0.4208` (**`0.678x`**) | `0.4791s`, `239.0M`, `rc=0` | `1.2683s`/`816.3M` / `2.0128s`/`434.1M` | `0.8819`/`0.7396` (`1.192x`) | `303.2`/`276.9`/`251.4` vs `309.7`/`440.6`/`260.6` | `632` / `632` / `632` |
| `excalidraw` | 1,504 | 449,971 | `0.2851`/`0.1761` (`1.619x`) | `0.4003`/`0.3004` (`1.333x`) | `0.3476s`, `233.8M`, `rc=0` | `0.9329s`/`657.3M` / `2.1965s`/`477.9M` | `0.7598`/`0.7505` (`1.012x`) | `315.1`/`302.7`/`255.5` vs `287.0`/`316.9`/`241.3` | `454-455` / `456-464` / `470` |
| `playwright` | 1,527 | 586,655 | `0.2041`/`0.1787` (`1.142x`) | `0.2468`/`0.2846` (**`0.867x`**) | `0.3198s`, `257.2M`, `rc=0` | `0.7662s`/`622.4M` / `1.7253s`/`475.9M` | `0.6477`/`0.7007` (**`0.924x`**) | `345.9`/`322.1`/`284.1` vs `321.4`/`359.3`/`266.8` | `358-361` / `359` / `359` |
| `t3-mobile` | 3,893 | 878,179 | `0.3698`/`0.3344` (`1.106x`) | `0.5523`/`0.7029` (**`0.786x`**) | `0.5382s`, `405.1M`, `rc=0` | `2.0621s`/`1,361.4M` / `3.6741s`/`804.8M` | `1.3856`/`1.3515` (`1.025x`) | `486.9`/`463.8`/`420.7` vs `523.3`/`742.9`/`449.0` | `945` / `945` / `945` |
| `t3-web` | 5,396 | 1,234,716 | `0.7222`/`0.5237` (`1.379x`) | `1.2731`/`1.0325` (`1.233x`) | `0.8848s`, `587.8M`, `rc=0` | `3.1009s`/`1,777.7M` / `6.3897s`/`1,157.0M` | `2.4277`/`2.1659` (`1.121x`) | `717.8`/`711.3`/`626.1` vs `759.4`/`985.0`/`652.5` | `1,757-1,760` / `1,757-1,759` / `1,760` |
| `t3-server` | 3,107 | 1,458,241 | `1.5959`/`0.8643` (`1.847x`) | `2.0891`/`1.9327` (`1.081x`) | `1.3216s`, `804.5M`, `rc=1` | *(>2500M cap)* | `6.8434`/`3.5244` (`1.942x`) | `1,052.3`/`1,060.6`/`1,103.7` vs `1,136.9`/`1,418.7`/`953.5` | `1,415` / `1,416` / `1,418` |
| `sentry` | 12,957 | 2,113,224 | `1.1281`/`1.3405` (**`0.842x`**) | `1.4781`/`2.3626` (**`0.626x`**) | `4.5646s`, `1,123.6M`, `rc=1` | *(>2500M cap)* | `4.8854`/`5.9385` (**`0.823x`**) | `1,215.1`/`1,195.1`/`1,216.3` vs `1,606.3`/`1,697.6`/`1,368.9` | `6,629-6,640` / `6,630-6,640` / `6,649` |
| `vscode` | 11,014 | 3,753,164 | `2.7827`/`2.8968` (**`0.961x`**)* | `3.1234`/`3.0007` (`1.041x`) | `3.0185s`, `1,290.2M`, `rc=0` | *(>2500M cap)* | `10.4413`/`9.4836` (`1.101x`) | `1,758.7`/`1,748.8`/`1,988.7` vs `2,462.4`/`2,433.9`/`2,206.3` | `8,196-8,202` / `8,195-8,207` / `8,192` |

*\*`vscode --fast` ran under shared-host load `5.8-10.4` with `ts-rattle` near the `2,500 MiB` cgroup cap; uncontended round 2 was `2.1212s` vs `2.0656s`.*

### `v0.7.10-preview.1` (`ce579bf`) -> `d050e67` Deltas

| Repo | `--fast` Wall (Δ) | `default` Wall (Δ) | `--singleThreaded` Wall (Δ) | `--fast` RSS (MiB) | `--fast` Errs |
|---|---|---|---|---|---|
| `trpc-server` | `0.0675 -> 0.0677` (`+0.3%`) | `0.0753 -> 0.0700` (`-7.0%`) | `0.1611 -> 0.1588` (`-1.4%`) | `161.0 -> 157.6` (`-3.4`) | `1 -> 0` |
| `t3-shared` | `0.1455 -> 0.1374` (`-5.6%`) | `0.1569 -> 0.1533` (`-2.3%`) | `0.4224 -> 0.4207` (`-0.4%`) | `249.9 -> 249.4` (`-0.5`) | `9 -> 9` |
| `typeorm` | `0.2088 -> 0.2068` (`-1.0%`) | `0.2540 -> 0.2527` (`-0.5%`) | `0.7332 -> 0.7156` (`-2.4%`) | `291.5 -> 294.7` (`+3.2`) | `195 -> 195` |
| `t3-client-runtime` | `0.2397 -> 0.2376` (`-0.9%`) | `0.3025 -> 0.2854` (`-5.7%`) | `0.9100 -> 0.8819` (`-3.1%`) | `306.6 -> 303.2` (`-3.4`) | `632 -> 632` |
| `excalidraw` | `0.2835 -> 0.2851` (`+0.6%`) | `0.4017 -> 0.4003` (`-0.3%`) | `0.7606 -> 0.7598` (`-0.1%`) | `318.1 -> 315.1` (`-3.0`) | `463 -> 454-455` (`-8..-9`) |
| `playwright` | `0.2082 -> 0.2041` (`-2.0%`) | `0.2533 -> 0.2468` (`-2.6%`) | `0.6659 -> 0.6477` (`-2.7%`) | `349.2 -> 345.9` (`-3.3`) | `360-361 -> 358-361` |
| `t3-mobile` | `0.3735 -> 0.3698` (`-1.0%`) | `0.5804 -> 0.5523` (`-4.8%`) | `1.3858 -> 1.3856` (`-0.0%`) | `494.3 -> 486.9` (`-7.4`) | `946 -> 945` (`-1`) |
| `t3-web` | `0.7479 -> 0.7222` (`-3.4%`) | `1.2939 -> 1.2731` (`-1.6%`) | `2.4272 -> 2.4277` (`+0.0%`) | `732.3 -> 717.8` (`-14.5`) | `1,764-1,769 -> 1,757-1,760` |
| `t3-server` | `1.5813 -> 1.5959` (`+0.9%`) | `2.3069 -> 2.0891` (**`-9.4%`**) | `7.1983 -> 6.8434` (**`-4.9%`**) | `1,100.4 -> 1,052.3` (**`-48.1`**) | `1,453 -> 1,415` (`-38`) |
| `sentry` | `1.1605 -> 1.1281` (`-2.8%`) | `1.6006 -> 1.4781` (**`-7.7%`**) | `5.1497 -> 4.8854` (**`-5.1%`**) | `1,200.9 -> 1,215.1` (`+14.2`) | `6,663-6,671 -> 6,629-6,640` |
| `vscode` | `2.0851 -> 2.7827` (`+33.5%`*) | `3.0353 -> 3.1234` (`+2.9%`) | `10.5741 -> 10.4413` (`-1.3%`) | `1,748.7 -> 1,758.7` (`+10.0`) | `8,195-8,209 -> 8,196-8,202` |

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS |
|---|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0171` | `0.0345` | **`0.496x`** | `65.7` | `100.7` | **`0.652x`** |
| `t3-shared` | `0.0189` | `0.0357` | **`0.529x`** | `73.3` | `121.6` | **`0.603x`** |
| `typeorm` | `0.0433` | `0.0916` | **`0.473x`** | `94.6` | `180.3` | **`0.525x`** |
| `t3-client-runtime` | `0.0226` | `0.0498` | **`0.454x`** | `74.3` | `146.1` | **`0.509x`** |
| `excalidraw` | `0.0275` | `0.0545` | **`0.505x`** | `84.9` | `164.2` | **`0.517x`** |
| `playwright` | `0.0326` | `0.0643` | **`0.507x`** | `104.0` | `192.0` | **`0.542x`** |
| `t3-mobile` | `0.0577` | `0.1075` | **`0.537x`** | `119.1` | `290.2` | **`0.410x`** |
| `t3-web` | `0.0760` | `0.1595` | **`0.476x`** | `143.4` | `416.6` | **`0.344x`** |
| `t3-server` | `0.0917` | `0.1637` | **`0.560x`** | `160.1` | `474.1` | **`0.338x`** |
| `sentry` | `0.1366` | `0.2670` | **`0.512x`** | `249.1` | `740.4` | **`0.336x`** |
| `vscode` | `0.2306` | `0.4561` | **`0.506x`** | `282.9` | `1,438.7` | **`0.197x`** |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `47.8K` / `73.1K` | `87.0K` / `246.3K` | `0.013+0.005` vs `0.023` | **`0.031`** / `0.036` | `14,250` / `896` | **`0.929x`** (`+7.0%`) |
| `t3-shared` | `191.6K` / `193.1K` | `551.3K` / `786.3K` | `0.016+0.007` vs `0.031` | `0.093` / `0.070` | `24,072` / `943` | **`0.933x`** (`+6.7%`) |
| `typeorm` | `228.9K` / `175.8K` | `363.6K` / `311.7K` | `0.024+0.015` vs `0.048` | `0.129` / `0.110` | `29,533` / `1,048` | **`0.984x`** (`+1.6%`) |
| `t3-client-runtime` | `312.6K` / `326.7K` | `721.4K` / `2.81M` | `0.022+0.011` vs `0.037` | `0.184` / `0.158` | `32,017` / `1,015` | **`0.928x`** (`+7.2%`) |
| `excalidraw` | `165.4K` / `210.7K` | `160.8K` / `540.1K` | `0.024+0.012` vs `0.044` | `0.216` / `0.123` | `29,264` / `992` | **`0.891x`** (`+10.9%`) |
| `playwright` | `223.8K` / `358.9K` | `286.8K` / `605.3K` | `0.030+0.015` vs `0.054` | `0.132` / `0.120` | `30,129` / `1,084` | **`0.928x`** (`+7.2%`) |
| `t3-mobile` | `429.8K` / `534.8K` | `861.0K` / `3.20M` | `0.050+0.025` vs `0.093` | `0.244` / `0.237` | `46,609` / `1,204` | **`0.938x`** (`+6.2%`) |
| `t3-web` | `656.4K` / `744.1K` | `1.06M` / `4.32M` | `0.074+0.039` vs `0.140` | `0.554` / `0.380` | `42,323` / `1,346` | **`0.955x`** (`+4.5%`) |
| `t3-server` | `1.60M` / `1.42M` | `2.95M` / `10.14M` | `0.090+0.056` vs `0.149` | `1.394` / `0.729` | `72,959` / `1,593` | **`0.876x`** (`+12.4%`) |
| `sentry` | `1.10M` / `1.90M` | `1.19M` / `5.85M` | `0.144+0.084` vs `0.245` | **`0.739`** / `1.136` | `61,770` / `115,102` | **`0.928x`** (`+7.2%`) |
| `vscode` | `2.02M` / `2.88M` | `1.52M` / `3.66M` | `0.275+0.174` vs `0.489` | **`1.250`** / `1.613` | `258,946` / `340,295` | **`0.963x`** (`+3.7%`) |

### Slab Memory Highlights (`ce579bf -> d050e67`)

- **`t3-server` (`--fast`):** `ALL_SLABS_MB` **`264.90 -> 223.62 MB` (`-41.28 MB`, `-15.6%`)**. `mappers` dropped `30.50 -> 21.00 MB` (`880,287 -> 769,807` entries), `fn_sig` dropped `7.56 -> 3.44 MB` (`-54.5%`), `types` dropped `58.00 -> 50.00 MB` (`1,863,951 -> 1,608,975`), and OS Peak RSS dropped **`1,100.4 -> 1,052.3 MiB` (`-48.1 MiB`)**.
- **`vscode` (`--fast`):** `ALL_SLABS_MB` **`275.80 -> 259.30 MB` (`-16.50 MB`)**. `mappers` dropped `13.00 -> 9.50 MB` (`-26.9%`), `fn_sig` dropped `7.88 -> 3.88 MB` (`-50.8%`), and `types` dropped `64.00 -> 62.00 MB`.

Kestrel creates fewer types than `ts-rattle` on **`9/11`** repos, fewer generic instantiations on **`10/11`** repos, and beats `ts-rattle` on the `--fast` Check phase on **`3/11`** repos (`trpc-server`, `sentry`, `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `d050e67` confirm `checker__fast_worker_loop` stays compact (`4,871 B`), `MapperData` packing (`24 B -> 16 B`) plus `fn_types_by_sig` narrowing (`u64 -> u32`) cut `t3-server` slabs by `-41.28 MB` (`264.90 -> 223.62 MB`) and Peak RSS by `-48.1 MiB`, and the zero-frame tail-call flow entry lets `excalidraw --singleThreaded` pass ASan+UBSan on the default `8 MiB` stack. Top remaining targets:

1. **`t3-server` `--fast` (`1.847x`) and `--singleThreaded` (`1.942x`) gap:** Top checker CPU samples in `--fast` are `instantiate_type_slow` (`2.00%`), `get_property_of_type_ex_depth` (`1.92%`), `check_expression_worker` (`1.34%`), `infer_types_memo_try` (`1.27%`), `get_type_at_flow_node_walk` (`1.14%`), and `union_cmp_struct_slow_counted` (`1.10%`). In `--singleThreaded`, `get_property_of_type_ex_depth` (`2.90%`), `instantiate_type_slow` (`1.78%`), and `check_expression_worker` (`1.65%`) lead.
2. **Shared pair cache & name lookup on `excalidraw`, `t3-web`, and `vscode`:** `FastSharedPairCache__insert_or_get_slow` is `2.96%` on `excalidraw --fast`, `1.88%` on `t3-web --fast`, and `1.51%` on `sentry --fast`; `resolve_name_atom` is `2.98%` on `vscode --fast`, `1.88%` on `excalidraw --fast`, and `1.50%` on `sentry --fast`.
3. **OS syscalls & allocator internals:** `libc:syscall` is `2.67%` (`t3-server --fast`), `3.26%` (`vscode --fast`), `3.80%` (`excalidraw --fast`), `5.24%` (`t3-web --fast`), and `6.12%` (`sentry --fast`); `libc:[internal]` / `jemalloc` internals account for `2.65%-5.66%` across large repos.
4. **Remaining correctness & determinism items:** `oracle-500` normalized parity reached `490/500` (`98.0%`) against TypeScript 7.2-dev and `489/500` (`97.8%`, `+0/-0` vs `ce579bf`) against `tsc 7.1.2` with `0` crashes and `0` timeouts. `trpc-server` reports `0` errors across all 3 modes. Minor parallel error-count variance remains on `excalidraw` (`454-455` / `456-464`), `playwright` (`358-361`), `t3-web` (`1,757-1,760`), `sentry` (`6,629-6,640`), and `vscode` (`8,195-8,207`).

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
