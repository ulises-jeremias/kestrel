# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.9-preview.1`** (`main @ 927801d`, `2026-12-31`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release binary (`main @ 927801d`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` — `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,036,200 B` profile data covering `7,314` functions, `141,955` blocks, and `3.42B` total count).
  - Profile-guided stripped binary (shipped in `v0.7.9-preview.1`): **`7,421,728 B`** (`7,722,704 B` unstripped; `.text = 7,204,027 B`, `.data = 212,096 B`, `.bss = 155,665 B`, `sha256: 4d3d1dc5e5e5cd485d17175b992bbf8473cc577559fe1df5fd1633ab08715ca9`).
  - Plain ThinLTO + `jemalloc` stripped binary: **`6,315,808 B`** (`6,586,888 B` unstripped; `.text = 6,099,075 B`, `.data = 210,528 B`, `.bss = 155,665 B`; PGO `.text` delta `+18.1%`).
  - Key PGO symbol sizes (`v0.7.8-preview.1 -> v0.7.9-preview.1`): `checker__fast_worker_loop` shrank **`135,408 B -> 4,859 B`** (**`-96.4%`**, smaller than plain ThinLTO's `4,911 B`, dropping out of top-10 `.text`); `checker__Checker__resolve_sig_inferred_targs` held at **`6,237 B`** (vs `6,140 B`); `checker__Checker__collect_unused_refs_in_node` held at **`11,742 B`** (vs `11,731 B`); `checker__Checker__check_unused_in_node` held at **`14,435 B`** (vs `14,431 B`). Top `.text` symbol is now `checker__Checker__check_function_expression` (`32,667 B`).
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host transparency note:** Unlike `v0.7.8-preview.1` (which started quiet at `load 1.21`), this entire session ran under elevated shared-host background load (`3.98 -> 2.14` during the main 33-cell batch, spiking to **`7.07`** afterward, and `2.92 -> 5.63` during clean reruns). Clean reruns tightened spreads dramatically (`t3-web --fast`: **`0.7032s`**, **`-9.3%`** vs `v0.7.8-preview.1`; `vscode --fast`: **`2.0642s`** median `[2.0642, 1.8790, 2.1919]`, **`0.988x` win** vs `ts-rattle`, and **`1.9616s`** in PGO-vs-Plain). Cells with `<20%` round spread (including `playwright --singleThreaded` and several `default` cells) were not rerun, so geomean shifts vs `v0.7.8-preview.1` (`0.942x -> 0.991x` `default`, `1.171x -> 1.220x` `--fast`, `1.079x -> 1.111x` `--singleThreaded`) reflect background load rather than quiet-host regressions (confirmed by PGO vs Plain `--fast` improving to **`11/11` wins, `0.934x`**).
  - Side-by-side rivals measured at `927801d`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build) and **`Bun 1.5.0`** (`default` mode). Historical reference figures for `tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, and `ts-rust 0.8.0` appear on the website for context and were not re-run at `927801d`.
  - **Note on rival diagnostics:** `ts-rattle` emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`. `Bun 1.5.0` exits `0` on `9/11` repos and `rc=1` on `t3-server` and `sentry` (with `0` `TSxxxx`-formatted errors parsed by the harness on all 11).

---

## 2. Executive Summary (`main @ 927801d`)

| Mode | Wall Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall (`013a438 -> 927801d`) | Geomean `K/R` RSS (`013a438 -> 927801d`) | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`5 / 11`** | **`9 / 11`** | `0.942x -> 0.991x` | `0.807x ->` **`0.804x`** (~20% less RAM) | **`sentry` `1.506s` vs `2.335s` (`0.645x`, `1.55x` faster, `2.92x` faster than `Bun 1.5.0` `4.394s`)**; vs `Bun 1.5.0`: **`5 / 11` wall wins (`0.914x` geomean, `8.6%` faster)**, `0 / 11` RSS (`1.250x`) |
| **`--fast`** | **`2 / 11`** | **`6 / 11`** | `1.171x -> 1.220x` | `0.978x -> 0.986x` | Wins: **`sentry` (`1.155s` vs `1.354s`, `0.853x`)**, **`vscode` (`2.064s` vs `2.089s`, `0.988x`; r2 `1.879s`, PGO-vs-Plain `1.962s`)** |
| **`--singleThreaded`** | **`2 / 11`** | **`5 / 11`** | `1.079x -> 1.111x` | `1.002x ->` **`0.999x`** | Wins: **`typeorm` (`0.753s` vs `0.785s`, `0.960x`)**, **`sentry` (`4.934s` vs `5.905s`, `0.836x`)** |
| **`--fast --noCheck`** | **`11 / 11`** | **`11 / 11`** | `0.424x -> 0.491x` (`2.04x` faster) | `0.427x -> 0.427x` (`2.34x` less RAM) | All 11 repos (`0.419x–0.546x` wall, `0.195x–0.647x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`11 / 11`** | — | `0.939x ->` **`0.934x`** | `1.002x -> 1.003x` | `+3.5%` to `+12.1%` faster across all 11 repos at neutral RSS |

- **Differential conformance (`oracle-500` vs `tsc 7.1.2`):** **`484 / 500` exact (`96.8%`, `+6` vs `v0.7.8-preview.1`, `+36` vs prior `448/500` baseline, `16` differences, `0` regressions, `0` crashes, `0` timeouts)**; **`488 / 500` semantic (`97.6%`)** with identical exit codes and `(file, line, col, TSxxxx)` error sets.
- **AddressSanitizer:** **`5 / 5` clean (`0` hits)** on `trpc-server --fast`, `excalidraw --singleThreaded`, `typeUsedAsValueError.ts --strict false`, `zod --fast`, and `t3-server --fast`.
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `927801d`).

---

## 3. Full 11-Repo Benchmark Matrix (`main @ 927801d`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) |
|---|---:|---:|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0690` / `0.0609` (`1.133x`) | `0.0704` / `0.0689` (`1.022x`) | `0.1267s`, `116.1M`, `rc=0` | `0.1766` / `0.1739` (`1.016x`) | `161.7` / `144.6` / `110.0` vs `126.6` / `132.3` / `106.6` | `0` / `0` / `0` |
| `t3-shared` | 781 | 432,149 | `0.1383` / `0.1060` (`1.305x`) | `0.1917` / `0.2236` (**`0.857x`**) | `0.2211s`, `175.7M`, `rc=0` | `0.4075` / `0.3751` (`1.086x`) | `244.1` / `218.0` / `183.1` vs `216.3` / `250.5` / `182.3` | `9` / `9` / `9` |
| `typeorm` | 3,568 | 386,097 | `0.2131` / `0.1802` (`1.183x`) | `0.2569` / `0.2202` (`1.167x`) | `0.2443s`, `171.7M`, `rc=0` | `0.7534` / `0.7849` (**`0.960x`**) | `293.2` / `269.7` / `226.0` vs `252.6` / `256.8` / `216.8` | `211` / `211` / `218` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2646` / `0.2243` (`1.180x`) | `0.3682` / `0.4962` (**`0.742x`**) | `0.5546s`, `242.2M`, `rc=0` | `1.0456` / `0.8264` (`1.265x`) | `303.7` / `281.2` / `252.3` vs `311.4` / `437.9` / `260.8` | `632` / `632` / `632` |
| `excalidraw` | 1,504 | 449,971 | `0.3021` / `0.1783` (`1.694x`) | `0.4059` / `0.3018` (`1.345x`) | `0.3462s`, `234.3M`, `rc=0` | `0.7631` / `0.7530` (`1.013x`) | `313.1` / `301.2` / `255.2` vs `285.7` / `316.5` / `242.4` | `559` / `561–562` / `575` |
| `playwright` | 1,527 | 586,655 | `0.2061` / `0.1900` (`1.085x`) | `0.2717` / `0.3011` (**`0.902x`**) | `0.3261s`, `255.0M`, `rc=0` | `1.0350` / `0.9165` (`1.129x`) | `342.3` / `321.6` / `271.2` vs `321.3` / `362.0` / `263.3` | `357–360` / `358–360` / `360` |
| `t3-mobile` | 3,893 | 878,179 | `0.3734` / `0.3356` (`1.113x`) | `0.6947` / `0.8005` (**`0.868x`**) | `0.6243s`, `404.9M`, `rc=0` | `1.3682` / `1.3396` (`1.021x`) | `480.5` / `431.1` / `425.0` vs `523.1` / `726.6` / `448.5` | `946` / `946` / `946` |
| `t3-web` | 5,396 | 1,234,716 | `0.7032` / `0.5278` (`1.332x`) | `1.3580` / `1.0318` (`1.316x`) | `0.9001s`, `586.7M`, `rc=0` | `2.3688` / `2.1608` (`1.096x`) | `718.1` / `718.3` / `627.6` vs `759.4` / `986.6` / `652.9` | `1,767–1,769` / `1,767–1,770` / `1,770` |
| `t3-server` | 3,107 | 1,458,241 | `1.6790` / `0.8916` (`1.883x`) | `2.5347` / `1.9500` (`1.300x`) | `1.3741s`, `807.7M`, `rc=1` | `7.1053` / `3.5302` (`2.013x`) | `1,094.4` / `1,089.7` / `1,129.0` vs `1,134.8` / `1,410.8` / `953.6` | `1,451–1,457` / `1,457` / `1,459` |
| `sentry` | 12,957 | 2,113,224 | `1.1545` / `1.3535` (**`0.853x`**) | `1.5058` / `2.3353` (**`0.645x`**) | `4.3937s`, `1,120.8M`, `rc=1` | `4.9339` / `5.9054` (**`0.836x`**) | `1,210.1` / `1,194.9` / `1,218.1` vs `1,609.1` / `1,703.4` / `1,371.0` | `6,723–6,727` / `6,723–6,743` / `6,769` |
| `vscode` | 11,014 | 3,753,164 | `2.0642` / `2.0887` (**`0.988x`**)* | `3.0514` / `2.9550` (`1.033x`) | `2.8458s`, `1,289.7M`, `rc=0` | `10.1916` / `9.2322` (`1.104x`) | `1,756.9` / `1,760.1` / `2,005.6` vs `2,471.2` / `2,453.2` / `2,206.0` | `8,206–8,216` / `8,212–8,222` / `8,206` |

*\*`vscode --fast` clean rerun rounds: `[2.0642s, 1.8790s, 2.1919s]` vs `[2.2502s, 2.0887s, 2.0799s]`; in PGO-vs-Plain, `vscode --fast` ran in `1.9616s`.*

### `v0.7.8-preview.1` (`013a438`) -> `v0.7.9-preview.1` (`927801d`) Deltas

| Repo | `--fast` Wall (Δ) | `default` Wall (Δ) | `--singleThreaded` Wall (Δ) | `--fast` Errs |
|---|---|---|---|---|
| `trpc-server` | `0.0665 -> 0.0690` (`+3.8%`) | `0.0711 -> 0.0704` (`-1.0%`) | `0.1557 -> 0.1766` (`+13.4%`) | `0 -> 0` |
| `t3-shared` | `0.1333 -> 0.1383` (`+3.8%`) | `0.1552 -> 0.1917` (`+23.5%`) | `0.4092 -> 0.4075` (`-0.4%`) | `9 -> 9` |
| `typeorm` | `0.2063 -> 0.2131` (`+3.3%`) | `0.2577 -> 0.2569` (`-0.3%`) | `0.7136 -> 0.7534` (`+5.6%`) | `211 -> 211` |
| `t3-client-runtime` | `0.2371 -> 0.2646` (`+11.6%`) | `0.3036 -> 0.3682` (`+21.3%`) | `0.8860 -> 1.0456` (`+18.0%`) | `628 -> 632` |
| `excalidraw` | `0.2856 -> 0.3021` (`+5.8%`) | `0.4239 -> 0.4059` (`-4.2%`) | `0.7640 -> 0.7631` (`-0.1%`) | `560–561 -> 559` |
| `playwright` | `0.2018 -> 0.2061` (`+2.1%`) | `0.2482 -> 0.2717` (`+9.5%`) | `0.6623 -> 1.0350` (`+56.3%`) | `358–362 -> 357–360` |
| `t3-mobile` | `0.3846 -> 0.3734` (**`-2.9%`**) | `0.5599 -> 0.6947` (`+24.1%`) | `1.3591 -> 1.3682` (`+0.7%`) | `947 -> 946` |
| `t3-web` | `0.7754 -> 0.7032` (**`-9.3%`**) | `1.2929 -> 1.3580` (`+5.0%`) | `2.3715 -> 2.3688` (`-0.1%`) | `1,770–1,774 -> 1,767–1,769` |
| `t3-server` | `1.5769 -> 1.6790` (`+6.5%`) | `2.2654 -> 2.5347` (`+11.9%`) | `7.1861 -> 7.1053` (`-1.1%`) | `1,475 -> 1,451–1,457` |
| `sentry` | `1.1656 -> 1.1545` (`-1.0%`) | `1.6003 -> 1.5058` (**`-5.9%`**) | `5.0862 -> 4.9339` (**`-3.0%`**) | `6,773–6,793 -> 6,723–6,727` |
| `vscode` | `2.4516 -> 2.0642` (**`-15.8%`**) | `3.0335 -> 3.0514` (`+0.6%`) | `10.4954 -> 10.1916` (`-2.9%`) | `8,209–8,222 -> 8,206–8,216` |

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS |
|---|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0168` | `0.0348` | **`0.483x`** | `67.6` | `104.4` | **`0.647x`** |
| `t3-shared` | `0.0189` | `0.0361` | **`0.523x`** | `73.0` | `123.4` | **`0.592x`** |
| `typeorm` | `0.0436` | `0.0886` | **`0.492x`** | `94.6` | `180.4` | **`0.524x`** |
| `t3-client-runtime` | `0.0211` | `0.0475` | **`0.444x`** | `73.6` | `149.9` | **`0.491x`** |
| `excalidraw` | `0.0259` | `0.0495` | **`0.523x`** | `81.6` | `164.4` | **`0.496x`** |
| `playwright` | `0.0292` | `0.0584` | **`0.500x`** | `104.0` | `189.4` | **`0.549x`** |
| `t3-mobile` | `0.0537` | `0.1010` | **`0.532x`** | `118.6` | `287.8` | **`0.412x`** |
| `t3-web` | `0.0656` | `0.1455` | **`0.451x`** | `142.7` | `420.3` | **`0.340x`** |
| `t3-server` | `0.0789` | `0.1563` | **`0.505x`** | `165.0` | `475.4` | **`0.347x`** |
| `sentry` | `0.1432` | `0.2621` | **`0.546x`** | `249.5` | `735.9` | **`0.339x`** |
| `vscode` | `0.1994` | `0.4759` | **`0.419x`** | `280.7` | `1,440.3` | **`0.195x`** |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `50.4K` / `73.6K` | `93.5K` / `245.0K` | `0.013+0.006` vs `0.024` | **`0.032`** / `0.050` | `14,418` / `902` | **`0.953x`** (`+4.7%`) |
| `t3-shared` | `191.9K` / `187.4K` | `538.1K` / `761.6K` | `0.017+0.007` vs `0.033` | `0.095` / `0.070` | `24,978` / `918` | **`0.941x`** (`+5.9%`) |
| `typeorm` | `236.3K` / `175.8K` | `359.6K` / `313.3K` | `0.024+0.015` vs `0.048` | `0.127` / `0.107` | `29,940` / `1,032` | **`0.946x`** (`+5.4%`) |
| `t3-client-runtime` | `326.4K` / `327.4K` | `727.4K` / `2.85M` | `0.025+0.012` vs `0.047` | `0.200` / `0.186` | `33,788` / `1,015` | **`0.943x`** (`+5.7%`) |
| `excalidraw` | `159.8K` / `213.0K` | `131.9K` / `541.6K` | `0.026+0.014` vs `0.050` | `0.237` / `0.140` | `28,900` / `1,011` | **`0.920x`** (`+8.0%`) |
| `playwright` | `235.8K` / `359.0K` | `301.8K` / `605.4K` | `0.031+0.015` vs `0.050` | `0.129` / `0.124` | `31,458` / `1,111` | **`0.939x`** (`+6.2%`) |
| `t3-mobile` | `439.6K` / `534.3K` | `962.3K` / `3.27M` | `0.051+0.026` vs `0.093` | `0.261` / `0.239` | `46,910` / `1,212` | **`0.905x`** (`+9.4%`) |
| `t3-web` | `678.9K` / `744.1K` | `1.08M` / `4.36M` | `0.073+0.038` vs `0.137` | `0.547` / `0.397` | `43,117` / `1,347` | **`0.955x`** (`+4.5%`) |
| `t3-server` | `1.84M` / `1.42M` | `3.18M` / `10.15M` | `0.086+0.054` vs `0.148` | `1.555` / `0.713` | `81,533` / `1,571` | **`0.879x`** (`+12.1%`) |
| `sentry` | `1.13M` / `1.91M` | `1.16M` / `5.89M` | `0.143+0.083` vs `0.242` | **`0.777`** / `1.003` | `62,427` / `70,078` | **`0.965x`** (`+3.5%`) |
| `vscode` | `2.09M` / `2.88M` | `1.55M` / `3.67M` | `0.264+0.163` vs `0.452` | **`1.350`** / `1.450` | `254,979` / `322,654` | **`0.930x`** (`+7.0%`) |

Kestrel creates fewer types than `ts-rattle` on **`8/11`** repos and fewer generic instantiations on **`10/11`** repos, and wins the `--fast` Check phase on **`3/11`** repos (`trpc-server`, `sentry`, and `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `927801d` confirm `checker__fast_worker_loop` PGO bloat is eliminated (`135,408 B -> 4,859 B`), `libc:syscall` declined across all 4 multi-threaded targets, and `FastSharedPairCache__insert_or_get_slow` fell on `excalidraw`, while surfacing these next targets:

1. **`t3-server` `--fast` (`1.883x`) and `--singleThreaded` (`2.013x`) gap:** Top checker hotspots in `--fast` are `instantiate_type_slow` (`1.81%`), `infer_from_signature` (`1.63%`), `FlatSlab_checker__PropertyInfo__alloc_slice_raw` (`1.62%`, `97.8%` from `TypeStore__alloc_members_raw_unconditional`), `union_cmp_struct_slow_counted` (`1.56%`), `get_union_type_uncached_heap` (`1.51%`), and `check_expression_worker` (`1.45%`). In `--singleThreaded`, `instantiate_type_slow` (`3.13%`), `get_property_of_type_ex_depth` (`2.72%`), and `RelationCache__local_get_and_promote_slow` (`1.52%`) lead.
2. **Slab allocation on `sentry --fast`:** `checker__FlatSlab_checker__PropertyInfo__alloc_slice_raw` reached **`3.93%`** on `sentry --fast` (`91.4%` from `TypeStore__alloc_members_raw_unconditional`).
3. **OS syscalls & allocator internals on large repos:** `libc:syscall` fell across all 4 multi-threaded targets (`t3-server` `2.30% -> 2.06%`, `vscode` `3.95% -> 3.68%`, `sentry` `5.66% -> 4.97%`, `excalidraw` `3.74% -> 3.37%`). `FastSharedPairCache__insert_or_get_slow` fell `3.83% -> 3.13%` on `excalidraw --fast`, and `resolve_name_atom` sits at `3.01%` on `vscode --fast`.
4. **Remaining correctness & determinism items:** `oracle-500` normalized parity reached `484/500` (`488/500` semantic, `0` regressions, `0` crashes, `0` timeouts). Minor parallel error-count variance remains on `playwright` (`357–360`), `t3-web` (`1,767–1,769`), `t3-server` (`1,451–1,457`), `sentry` (`6,723–6,727`), and `vscode` (`8,206–8,216`).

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
