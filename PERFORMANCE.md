# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.8-preview.1`** (`main @ 013a438`, `2026-12-30`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release binary (`main @ 013a438`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` — `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,026,528 B` profile data covering `7,293` functions and `141,010` blocks).
  - Profile-guided stripped binary (shipped in `v0.7.8-preview.1`): **`7,339,808 B`** (`7,640,104 B` unstripped; `.text = 7,122,155 B`, `.data = 212,080 B`, `.bss = 155,681 B`, `sha256: 7b03169fed0a6b0cbc49b0d51c3df2a97c6bb15ccced2e8c23ad7bf0f2353dbb`).
  - Plain ThinLTO + `jemalloc` stripped binary: **`6,291,232 B`** (`6,561,184 B` unstripped; `.text = 6,069,739 B`, `.data = 210,512 B`, `.bss = 155,649 B`; PGO `.text` delta `+17.3%`).
  - Key PGO symbol sizes (`v0.7.7-preview.1 -> v0.7.8-preview.1`): `checker__Checker__collect_unused_refs_in_node` shrank **`36,404 B -> 11,731 B`** and `checker__Checker__check_unused_in_node` shrank **`22,547 B -> 14,431 B`** (both dropped out of the top-10 `.text` symbols); `checker__Checker__resolve_sig_inferred_targs` held at **`6,140 B`** (vs `6,262 B`). Regression to watch: `checker__fast_worker_loop` grew **`6,067 B -> 135,408 B`** (vs `6,378 B` in plain ThinLTO) after PGO inlined hot callees back into the loop.
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host transparency note:** The main 33-cell run started quiet (`load 1.21`, `4.5 GiB` available) and climbed gently to `2.34`. During follow-up runs, host load spiked to `6.82` and distorted `t3-web --fast` and `vscode --fast`. Clean reruns (`load 4.57 -> 3.15`) brought `t3-web --fast` to **`0.7754s`** (`1.389x`) and `vscode --fast` median to **`2.4516s`** (`[2.8595, 2.4516, 1.9033]` vs `[2.1817, 2.6718, 2.0108]`, `1.124x`); notably, round 3 hit **`1.9033s`** vs `2.0108s`, and in the quieter PGO-vs-plain comparison minutes earlier `vscode --fast` ran in **`1.9649s`** and `sentry --fast` ran in **`1.1193s`**. Table wins strictly reflect the counterbalanced rerun medians (`2/11` in `--fast`).
  - Side-by-side rivals measured at `013a438`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build) and **`Bun 1.5.0`** (`default` mode). Historical reference figures for `tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, and `ts-rust 0.8.0` appear on the website for context and were not re-run at `013a438`.
  - **Note on rival diagnostics:** Both `ts-rattle` and `Bun 1.5.0` emit `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry` (`Bun 1.5.0` exits `rc=1` on those two).

---

## 2. Executive Summary (`main @ 013a438`)

| Mode | Wall Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`5a03ab4 -> 013a438`) | Geomean `K/R` RSS (`5a03ab4 -> 013a438`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`7 / 11`** | **`9 / 11`** | `0.944x ->` **`0.942x`** | `0.802x ->` **`0.807x`** (~19% less RAM) | Now wins **`vscode` (`3.03s` vs `3.08s`, `0.984x`)** & **`sentry` (`1.60s` vs `2.38s`, `0.673x`, `1.49x` faster)**; vs `Bun 1.5.0`: **`5 / 11` wall wins (`0.877x` geomean, `12.3%` faster)**, `0 / 11` RSS (`1.254x`) |
| **`--fast`** | **`2 / 11`** | **`6 / 11`** | `1.164x -> 1.171x` | `0.987x ->` **`0.978x`** | Wins: **`sentry` (`1.17s` vs `1.40s`, `0.830x`, `-11.5%`)**, **`trpc-server` (`0.067s` vs `0.071s`, `0.941x`)**; `vscode` rerun median `2.45s` (`r3 1.90s`, PGO-vs-plain `1.96s`) |
| **`--singleThreaded`** | **`3 / 11`** | **`6 / 11`** | `1.106x ->` **`1.079x`** | `0.989x -> 1.002x` | Wins: `sentry` (`0.839x`), `playwright` (`0.930x`), `trpc-server` (`0.933x`); `t3-mobile -22.0%`, `playwright -15.3%`, `excalidraw -11.7%`, `typeorm -9.9%` |
| **`--fast --noCheck`** | **`11 / 11`** | **`11 / 11`** | `0.456x ->` **`0.424x`** (`2.36x` faster) | `0.416x ->` **`0.427x`** (`2.34x` less RAM) | All 11 repos (`0.379x–0.456x` wall, `0.193x–0.636x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`11 / 11`** | `3 / 11` | `0.916x ->` **`0.939x`** | `1.003x -> 1.002x` | `+0.3%` to `+10.5%` faster across all 11 repos at neutral RSS |

- **Differential conformance (`oracle-500` vs `tsc 7.1.2`):** **`478 / 500` exact (`95.6%`, `+8` vs `v0.7.7-preview.1`, `+30` vs prior `448/500` baseline, `22` differences, `0` crashes, `0` timeouts)**; **`481 / 500` semantic (`96.2%`)** with identical exit codes and `(file, line, col, TSxxxx)` error sets.
- **AddressSanitizer:** **`5 / 5` clean (`0` hits)** on `trpc-server --fast`, `excalidraw --singleThreaded`, `typeUsedAsValueError.ts --strict false`, `zod --fast`, and `t3-server --fast`.
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `013a438`).

---

## 3. Full 11-Repo Benchmark Matrix (`main @ 013a438`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) |
|---|---:|---:|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0665` / `0.0707` (**`0.941x`**) | `0.0711` / `0.0721` (**`0.986x`**) | `0.1304s`, `115.4M`, `e=0` | `0.1557` / `0.1668` (**`0.933x`**) | `161.0` / `139.5` / `111.8` vs `131.1` / `130.9` / `105.0` | `0` / `0` / `0` |
| `t3-shared` | 781 | 432,149 | `0.1333` / `0.1142` (`1.167x`) | `0.1552` / `0.2006` (**`0.774x`**) | `0.2000s`, `179.6M`, `e=0` | `0.4092` / `0.3834` (`1.067x`) | `245.3` / `219.7` / `181.0` vs `221.4` / `248.8` / `184.8` | `9` / `9` / `9` |
| `typeorm` | 3,568 | 386,097 | `0.2063` / `0.1858` (`1.110x`) | `0.2577` / `0.2270` (`1.135x`) | `0.2439s`, `171.6M`, `e=0` | `0.7136` / `0.7022` (`1.016x`) | `296.6` / `272.5` / `231.9` vs `254.0` / `259.0` / `217.0` | `211` / `211` / `218` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2371` / `0.2102` (`1.128x`) | `0.3036` / `0.4302` (**`0.706x`**) | `0.4780s`, `241.4M`, `e=0` | `0.8860` / `0.7250` (`1.222x`) | `300.3` / `285.1` / `249.3` vs `311.3` / `440.9` / `262.8` | `628` / `628` / `628` |
| `excalidraw` | 1,504 | 449,971 | `0.2856` / `0.1915` (`1.491x`) | `0.4239` / `0.3128` (`1.355x`) | `0.3549s`, `236.9M`, `e=0` | `0.7640` / `0.7534` (`1.014x`) | `309.9` / `300.3` / `254.6` vs `287.5` / `319.1` / `240.9` | `560–561` / `559–561` / `575` |
| `playwright` | 1,527 | 586,655 | `0.2018` / `0.1932` (`1.044x`) | `0.2482` / `0.2916` (**`0.851x`**) | `0.3083s`, `255.3M`, `e=0` | `0.6623` / `0.7118` (**`0.930x`**) | `344.7` / `321.5` / `285.8` vs `325.6` / `358.1` / `267.0` | `358–362` / `358–362` / `360` |
| `t3-mobile` | 3,893 | 878,179 | `0.3846` / `0.3553` (`1.083x`) | `0.5599` / `0.7204` (**`0.777x`**) | `0.5549s`, `406.8M`, `e=0` | `1.3591` / `1.3553` (`1.003x`) | `483.2` / `463.6` / `421.1` vs `525.7` / `744.7` / `448.8` | `947` / `947` / `947` |
| `t3-web` | 5,396 | 1,234,716 | `0.7754` / `0.5583` (`1.389x`) | `1.2929` / `1.0480` (`1.234x`) | `0.9211s`, `588.7M`, `e=0` | `2.3715` / `2.1782` (`1.089x`) | `721.0` / `717.0` / `629.7` vs `746.5` / `984.8` / `652.8` | `1,770–1,774` / `1,770–1,774` / `1,771` |
| `t3-server` | 3,107 | 1,458,241 | `1.5769` / `0.8355` (`1.887x`) | `2.2654` / `1.9597` (`1.156x`) | `1.4683s`, `799.0M`, `e=1` | `7.1861` / `3.5711` (`2.012x`) | `1,077.4` / `1,085.3` / `1,127.1` vs `1,113.9` / `1,416.2` / `952.7` | `1,475` / `1,476` / `1,478` |
| `sentry` | 12,957 | 2,113,224 | `1.1656` / `1.4049` (**`0.830x`**) | `1.6003` / `2.3769` (**`0.673x`**) | `4.5434s`, `1,121.1M`, `e=1` | `5.0862` / `6.0637` (**`0.839x`**) | `1,179.5` / `1,183.4` / `1,204.1` vs `1,603.7` / `1,694.7` / `1,369.3` | `6,773–6,793` / `6,777–6,779` / `6,821` |
| `vscode` | 11,014 | 3,753,164 | `2.4516` / `2.1817` (`1.124x`)* | `3.0335` / `3.0842` (**`0.984x`**) | `2.7005s`, `1,294.9M`, `e=0` | `10.4954` / `9.7568` (`1.076x`) | `1,752.8` / `1,768.0` / `1,994.4` vs `2,480.3` / `2,440.4` / `2,206.8` | `8,209–8,222` / `8,221–8,223` / `8,216` |

*\*`vscode --fast` rerun rounds under settling load (`4.57 -> 3.15`): `[2.8595s, 2.4516s, 1.9033s]` vs `[2.1817s, 2.6718s, 2.0108s]`; in the quieter PGO-vs-plain run, `vscode --fast` ran in `1.9649s` (`sentry --fast` ran in `1.1193s`).*

### `v0.7.7-preview.1` (`5a03ab4`) -> `v0.7.8-preview.1` (`013a438`) Deltas

| Repo | `--fast` Wall (Δ) | `default` Wall (Δ) | `--singleThreaded` Wall (Δ) | `--fast` Errs |
|---|---|---|---|---|
| `trpc-server` | `0.0712 -> 0.0665` (`-6.6%`) | `0.0714 -> 0.0711` (`-0.4%`) | `0.1686 -> 0.1557` (`-7.7%`) | `0 -> 0` |
| `t3-shared` | `0.1375 -> 0.1333` (`-3.1%`) | `0.1620 -> 0.1552` (`-4.2%`) | `0.4438 -> 0.4092` (`-7.8%`) | `9 -> 9` |
| `typeorm` | `0.2271 -> 0.2063` (**`-9.2%`**) | `0.2670 -> 0.2577` (`-3.5%`) | `0.7918 -> 0.7136` (**`-9.9%`**) | `219 -> 211` |
| `t3-client-runtime` | `0.2512 -> 0.2371` (`-5.6%`) | `0.3123 -> 0.3036` (`-2.8%`) | `0.9588 -> 0.8860` (`-7.6%`) | `628 -> 628` |
| `excalidraw` | `0.2825 -> 0.2856` (`+1.1%`) | `0.4123 -> 0.4239` (`+2.8%`) | `0.8648 -> 0.7640` (**`-11.7%`**) | `562 -> 560–561` |
| `playwright` | `0.2164 -> 0.2018` (**`-6.7%`**) | `0.2453 -> 0.2482` (`+1.2%`) | `0.7817 -> 0.6623` (**`-15.3%`**) | `364 -> 358–362` |
| `t3-mobile` | `0.4066 -> 0.3846` (`-5.4%`) | `0.5818 -> 0.5599` (`-3.8%`) | `1.7433 -> 1.3591` (**`-22.0%`**) | `947 -> 947` |
| `t3-web` | `0.8254 -> 0.7754` (**`-6.1%`**) | `1.2533 -> 1.2929` (`+3.2%`) | `2.3383 -> 2.3715` (`+1.4%`) | `1,768–1,774 -> 1,770–1,774` |
| `t3-server` | `1.7288 -> 1.5769` (**`-8.8%`**) | `2.2111 -> 2.2654` (`+2.5%`) | `7.0103 -> 7.1861` (`+2.5%`) | `1,475 -> 1,475` |
| `sentry` | `1.3178 -> 1.1656` (**`-11.5%`**) | `1.6094 -> 1.6003` (`-0.6%`) | `5.0615 -> 5.0862` (`+0.5%`) | `6,800–6,813 -> 6,773–6,793` |
| `vscode` | `2.0361 -> 2.4516` (`+20.4%`)* | `3.0556 -> 3.0335` (`-0.7%`) | `10.7285 -> 10.4954` (`-2.2%`) | `8,244–8,249 -> 8,209–8,222` |

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS |
|---|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0175` | `0.0392` | **`0.446x`** | `66.6` | `104.7` | **`0.636x`** |
| `t3-shared` | `0.0179` | `0.0440` | **`0.407x`** | `73.1` | `123.8` | **`0.591x`** |
| `typeorm` | `0.0403` | `0.0958` | **`0.421x`** | `94.0` | `180.5` | **`0.521x`** |
| `t3-client-runtime` | `0.0219` | `0.0568` | **`0.386x`** | `75.4` | `150.2` | **`0.502x`** |
| `excalidraw` | `0.0249` | `0.0568` | **`0.438x`** | `78.5` | `164.1` | **`0.478x`** |
| `playwright` | `0.0314` | `0.0700` | **`0.449x`** | `104.2` | `190.0` | **`0.548x`** |
| `t3-mobile` | `0.0543` | `0.1195` | **`0.454x`** | `121.3` | `290.6` | **`0.417x`** |
| `t3-web` | `0.0700` | `0.1699` | **`0.412x`** | `144.8` | `420.3` | **`0.344x`** |
| `t3-server` | `0.0780` | `0.1811` | **`0.431x`** | `169.2` | `478.2` | **`0.354x`** |
| `sentry` | `0.1376` | `0.3018` | **`0.456x`** | `249.4` | `740.1` | **`0.337x`** |
| `vscode` | `0.1951` | `0.5146` | **`0.379x`** | `279.9` | `1,448.1` | **`0.193x`** |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `49.3K` / `72.9K` | `84.1K` / `246.0K` | `0.013+0.005` vs `0.025` | **`0.033`** / `0.036` | `14,355` / `900` | **`0.997x`** (`+0.3%`) |
| `t3-shared` | `189.8K` / `201.5K` | `555.6K` / `839.7K` | `0.016+0.007` vs `0.031` | `0.093` / `0.070` | `24,350` / `957` | **`0.996x`** (`+0.5%`) |
| `typeorm` | `233.1K` / `176.1K` | `358.6K` / `314.3K` | `0.024+0.015` vs `0.049` | `0.132` / `0.118` | `30,840` / `1,043` | **`0.947x`** (`+5.3%`) |
| `t3-client-runtime` | `317.2K` / `326.0K` | `702.7K` / `2.88M` | `0.020+0.009` vs `0.039` | `0.183` / `0.155` | `33,755` / `1,013` | **`0.925x`** (`+7.5%`) |
| `excalidraw` | `151.8K` / `210.8K` | `120.4K` / `539.0K` | `0.025+0.012` vs `0.044` | `0.219` / `0.133` | `28,503` / `1,026` | **`0.915x`** (`+8.5%`) |
| `playwright` | `225.0K` / `351.3K` | `271.3K` / `590.4K` | `0.029+0.015` vs `0.052` | **`0.126`** / `0.131` | `29,974` / `1,102` | **`0.952x`** (`+4.8%`) |
| `t3-mobile` | `430.4K` / `536.4K` | `1.05M` / `3.24M` | `0.053+0.027` vs `0.094` | `0.258` / `0.236` | `48,279` / `1,188` | **`0.931x`** (`+6.9%`) |
| `t3-web` | `652.6K` / `743.0K` | `1.03M` / `4.26M` | `0.077+0.038` vs `0.137` | `0.602` / `0.396` | `43,439` / `3,417` | **`0.917x`** (`+8.3%`) |
| `t3-server` | `1.80M` / `1.42M` | `3.07M` / `10.16M` | `0.087+0.051` vs `0.149` | `1.363` / `0.696` | `161,164` / `133,211` | **`0.954x`** (`+4.6%`) |
| `sentry` | `1.10M` / `1.90M` | `1.09M` / `5.84M` | `0.145+0.085` vs `0.247` | **`0.763`** / `1.099` | `170,375` / `234,434` | **`0.895x`** (`+10.5%`) |
| `vscode` | `2.04M` / `2.88M` | `1.43M` / `3.66M` | `0.451+0.283` vs `0.737` | **`1.453`** / `1.698` | `396,791` / `461,718` | **`0.904x`** (`+9.6%`) |

Kestrel creates fewer types than `ts-rattle` on **`9/11`** repos and fewer generic instantiations on **`10/11`** repos, and wins the `--fast` Check phase on **`4/11`** repos (`trpc-server`, `playwright`, `sentry`, and `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `013a438` show clear progress on unused-refs (`collect_unused_refs_in_node` and `check_unused_in_node` dropped out of top-10 on both `sentry` and `vscode`) while highlighting these remaining targets:

1. **`t3-server` `--fast` (`1.887x`) and `--singleThreaded` (`2.012x`) gap:** Top checker hotspots in `--fast` are `instantiate_type_slow` (`1.94%`), `union_cmp_struct_slow_counted` (`1.58%`), `get_union_type_uncached_heap` (`1.50%`), `build_signature_from_declaration_worker` (`1.41%`), `check_expression_worker` (`1.41%`), and `get_property_of_type_ex_depth` (`1.35%`). In `--singleThreaded`, `instantiate_type_slow` (`3.18%`), `get_property_of_type_ex_depth` (`2.50%`), and `RelationCache__get_local_slow` (`2.30%`) lead.
2. **PGO inlining watch-item in `checker__fast_worker_loop`:** Grew from `6,067 B` (`v0.7.7-preview.1`) to `135,408 B` (vs `6,378 B` in plain ThinLTO). Guarding/outlining hot callees there may improve L1i behavior on `t3-server` and `vscode`.
3. **OS syscalls & allocator internals on large repos:** `libc:syscall` and `libc:[internal]` account for `5.66%` + `4.61%` on `sentry --fast` (down from `9.30%` + `3.90%`) and `3.95%` + `3.87%` on `vscode --fast`, alongside `resolve_name_atom` (`2.83%` on `vscode`, `1.71%` on `excalidraw`) and `FastSharedPairCache__insert_or_get_slow` (`3.83%` on `excalidraw`).
4. **Remaining correctness & determinism items:** `oracle-500` normalized parity reached `478/500` (`481/500` semantic; `reactJsxReactResolvedNodeNext.tsx#check` is a trace-only wording diff, and `promiseAllKeyed.ts#check` remains from prior baseline `448/500`). Minor parallel error-count variance remains on `excalidraw` (`559–561`), `playwright` (`358–362`), `t3-web` (`1,770–1,774`), `sentry` (`6,773–6,793`), and `vscode` (`8,209–8,223`).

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
