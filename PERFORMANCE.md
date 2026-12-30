# Kestrel Performance & Benchmarking

> Verified benchmark snapshot: **`v0.7.7-preview.1`** (`main @ 5a03ab4`, `2026-12-30`, `V 0.5.3 f6e6698`, `clang 23.1.7`).

---

## 1. Build Configuration & Measurement Methodology

- **Release binary (`main @ 5a03ab4`):** Compiled with `V 0.5.3 f6e6698` (`-prod -cc clang -no-prod-options -no-bounds-checking -gc none -d use_jemalloc`, Clang ThinLTO `-O3 -flto=thin`, `-Wl,-plugin-opt,jobs=2 -ljemalloc`, plus two-stage profile-guided optimization trained on a separate 7-repo corpus: `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` — `14/14` clean runs across `--fast` and `--singleThreaded`, `0` panics, `2,012,200 B` profile data covering `7,251` functions and `139,770` blocks).
  - Profile-guided stripped binary (shipped in `v0.7.7-preview.1`): **`7,315,232 B`** (`7,613,984 B` unstripped; `.text = 7,096,219 B`, `.data = 212,080 B`, `.bss = 155,649 B`, `sha256: e606c0bf2903f5820e493278c93632accd98175369582a8d995262b6f616c250`).
  - Plain ThinLTO + `jemalloc` stripped binary: **`6,250,272 B`** (`6,518,576 B` unstripped; `.text = 6,033,011 B`, `.data = 210,496 B`, `.bss = 155,649 B`).
  - Key compacted code sizes (vs `fa825af`): `checker__fast_worker_loop` **`6,067 B`** (from `182,726 B`), `checker__Checker__resolve_sig_inferred_targs` **`6,262 B`** (from `48,780 B`); `program__populate_job_refs` dropped out of the top-10 `.text` symbols.
- **`jemalloc` configuration (`src/cli/je_conf.h`):** `narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15` (exported via both `malloc_conf` and `je_malloc_conf`).
- **Host & measurement protocol:**
  - `AMD Ryzen 9 5900X 12-Core Processor` (24 threads), `15 GiB` RAM, Linux `x86_64`.
  - Serialized cgroup caps: `MemoryHigh=2500M`, `MemoryMax=3500M`, `MemorySwapMax=64M`, `CPUQuota=1000%`, `nice -n 15`.
  - **11 repositories × 3 checking modes** (`--fast`, `default`, `--singleThreaded`) plus **`--fast --noCheck`** across all 11 repos, measured with **1 warmup + 3 counterbalanced rounds** per cell via `os.wait4` (`wall_med`, `rss_med_mib`, `minflt_med`).
  - **Shared-host transparency note:** External Nix/V/`clang++` jobs ran concurrently on the host during initial runs (load average `4.0–9.6`, available RAM `3.1–7.0 GiB`). All reported figures reflect counterbalanced `K/R` rounds collected under the cleanest available window.
  - Side-by-side rivals measured at `5a03ab4`: **`ts-rattle`** (`Version 7.2.0-dev.20261208.1`, local Cargo release build) and **`Bun 1.5.0`** (`default` mode). Historical reference figures for `tsc 7.1.2`, `tsgo`, `tsrs 7.1.0`, and `ts-rust 0.8.0` appear on the website for context and were not re-run at `5a03ab4`.
  - **Note on rival diagnostics:** Both `ts-rattle` and `Bun 1.5.0` emit `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry` (`Bun 1.5.0` exits `rc=1` on those two).

---

## 2. Executive Summary (`main @ 5a03ab4`)

| Mode | Wall Wins vs `ts-rattle` | Peak RSS Wins vs `ts-rattle` | Geomean `K/R` Wall | Geomean `K/R` RSS | Notes |
|---|---:|---:|---:|---:|---|
| **`default`** | **`6 / 11`** | **`9 / 11`** | **`0.944x`** | **`0.802x`** (~20% less RAM) | vs `Bun 1.5.0`: **`5 / 11` wall wins (`0.886x` geomean, 11.4% faster)**, `0 / 11` RSS wins (`1.252x` geomean) |
| **`--fast`** | **`3 / 11`** | **`5 / 11`** | `1.164x` (down from `1.369x`) | **`0.987x`** | Wins: **`vscode` (`2.04s` vs `2.10s`, `0.971x`)**, **`sentry` (`1.32s` vs `1.43s`, `0.925x`)**, **`trpc-server` (`0.071s` vs `0.074s`, `0.961x`)** |
| **`--singleThreaded`** | **`3 / 11`** | **`6 / 11`** | `1.106x` | **`0.989x`** | Wins: `sentry` (`0.847x`), `playwright` (`0.949x`), `trpc-server` (`0.962x`) |
| **`--fast --noCheck`** | **`11 / 11`** | **`11 / 11`** | **`0.456x`** (2.2x faster) | **`0.416x`** (2.4x less RAM) | All 11 repos (`0.368x–0.543x` wall, `0.191x–0.663x` RSS) |
| **PGO vs Plain ThinLTO (`--fast`)** | **`11 / 11`** | `1 / 11` | **`0.916x`** | `1.003x` | `+0.7%` to `+17.7%` faster across all 11 repos at neutral RSS |

- **Differential conformance (`oracle-500` vs `tsc 7.1.2`):** **`470 / 500` (`94.0%`, `30` differences, `0` crashes, `0` timeouts)**, up from `448 / 500` (`89.6%`).
- **AddressSanitizer:** **`5 / 5` clean (`0` hits)** on `trpc-server --fast`, `excalidraw --singleThreaded`, `typeUsedAsValueError.ts --strict false`, `zod --fast`, and `t3-server --fast`.
- **Incremental LSP (`vscode`, 60 live edits, prior baseline `fa825af`):** `0.59 ms/edit` median and `+19.02 MiB` total RSS growth (`0.3171 MiB/edit`, `0` failures; not re-run at `5a03ab4`).

---

## 3. Full 11-Repo Benchmark Matrix (`main @ 5a03ab4`)

| Repo | Files | Lines | `--fast` `K` / `R` (`K/R`) | `default` `K` / `R` (`K/R`) | `Bun 1.5.0` (`default`) | `--singleThreaded` `K` / `R` (`K/R`) | Peak RSS `K` (`F`/`D`/`ST`) vs `R` (`F`/`D`/`ST`) (MiB) | `K` Errs (`F` / `D` / `ST`) |
|---|---:|---:|---|---|---|---|---|---|
| `trpc-server` | 944 | 210,271 | `0.0712` / `0.0741` (**`0.961x`**) | `0.0714` / `0.0733` (**`0.974x`**) | `0.1302s`, `116.0M`, `e=0` | `0.1686` / `0.1752` (**`0.962x`**) | `158.2` / `141.2` / `111.3` vs `129.3` / `132.8` / `104.8` | `0` / `0` / `0` |
| `t3-shared` | 781 | 432,149 | `0.1375` / `0.1182` (`1.163x`) | `0.1620` / `0.2087` (**`0.776x`**) | `0.2090s`, `178.4M`, `e=0` | `0.4438` / `0.4106` (`1.081x`) | `244.5` / `215.7` / `179.2` vs `217.1` / `250.6` / `186.5` | `9` / `9` / `9` |
| `typeorm` | 3,568 | 386,097 | `0.2271` / `0.1949` (`1.165x`) | `0.2670` / `0.2316` (`1.153x`) | `0.2515s`, `172.0M`, `e=0` | `0.7918` / `0.7609` (`1.041x`) | `296.3` / `268.5` / `224.5` vs `253.6` / `259.0` / `218.5` | `219` / `219` / `226` |
| `t3-client-runtime` | 1,398 | 480,224 | `0.2512` / `0.2260` (`1.111x`) | `0.3123` / `0.4455` (**`0.701x`**) | `0.4942s`, `240.8M`, `e=0` | `0.9588` / `0.7616` (`1.259x`) | `303.4` / `283.0` / `250.6` vs `298.0` / `440.8` / `260.4` | `628` / `628` / `628` |
| `excalidraw` | 1,504 | 449,971 | `0.2825` / `0.1889` (`1.496x`) | `0.4123` / `0.3156` (`1.306x`) | `0.3568s`, `229.6M`, `e=0` | `0.8648` / `0.8135` (`1.063x`) | `303.6` / `299.2` / `250.6` vs `278.8` / `320.6` / `240.7` | `562` / `560–566` / `577` |
| `playwright` | 1,527 | 586,655 | `0.2164` / `0.2089` (`1.036x`) | `0.2453` / `0.2944` (**`0.833x`**) | `0.3053s`, `256.6M`, `e=0` | `0.7817` / `0.8235` (**`0.949x`**) | `336.7` / `320.0` / `268.0` vs `310.6` / `359.5` / `262.2` | `364` / `364–366` / `364` |
| `t3-mobile` | 3,893 | 878,179 | `0.4066` / `0.3903` (`1.042x`) | `0.5818` / `0.7120` (**`0.817x`**) | `0.5535s`, `406.4M`, `e=0` | `1.7433` / `1.6036` (`1.087x`) | `487.0` / `463.7` / `394.4` vs `511.2` / `741.1` / `443.8` | `947` / `947` / `947` |
| `t3-web` | 5,396 | 1,234,716 | `0.8254` / `0.5909` (`1.397x`) | `1.2533` / `1.0403` (`1.205x`) | `0.9021s`, `587.4M`, `e=0` | `2.3383` / `2.1982` (`1.064x`) | `699.9` / `703.1` / `624.0` vs `741.6` / `987.1` / `654.7` | `1,768–1,774` / `1,770–1,771` / `1,771` |
| `t3-server` | 3,107 | 1,458,241 | `1.7288` / `0.9573` (`1.806x`) | `2.2111` / `1.9356` (`1.142x`) | `1.4084s`, `808.4M`, `e=1` | `7.0103` / `3.5587` (`1.970x`) | `1,058.6` / `1,087.6` / `1,127.1` vs `1,118.7` / `1,413.5` / `955.5` | `1,475` / `1,476` / `1,478` |
| `sentry` | 12,957 | 2,113,224 | `1.3178` / `1.4250` (**`0.925x`**) | `1.6094` / `2.3600` (**`0.682x`**) | `4.1536s`, `1,123.7M`, `e=1` | `5.0615` / `5.9733` (**`0.847x`**) | `1,161.4` / `1,185.8` / `1,219.7` vs `1,604.8` / `1,704.5` / `1,370.8` | `6,800–6,813` / `6,758–6,808` / `6,833` |
| `vscode` | 11,014 | 3,753,164 | `2.0361` / `2.0972` (**`0.971x`**) | `3.0556` / `2.9304` (`1.043x`) | `2.7150s`, `1,295.8M`, `e=0` | `10.7285` / `9.3652` (`1.146x`) | `1,798.0` / `1,798.3` / `2,049.5` vs `2,479.7` / `2,466.8` / `2,209.4` | `8,244–8,249` / `8,240–8,250` / `8,239` |

### `--fast --noCheck` Parse & Bind (`11 / 11` Wall & RSS Wins)

| Repo | `K` Wall (s) | `R` Wall (s) | `K/R` Wall | `K` RSS (MiB) | `R` RSS (MiB) | `K/R` RSS |
|---|---:|---:|---:|---:|---:|---:|
| `trpc-server` | `0.0190` | `0.0426` | **`0.446x`** | `68.0` | `102.6` | **`0.663x`** |
| `t3-shared` | `0.0208` | `0.0473` | **`0.440x`** | `71.4` | `123.8` | **`0.577x`** |
| `typeorm` | `0.0521` | `0.1137` | **`0.458x`** | `94.0` | `173.9` | **`0.540x`** |
| `t3-client-runtime` | `0.0248` | `0.0521` | **`0.476x`** | `71.5` | `136.0` | **`0.526x`** |
| `excalidraw` | `0.0277` | `0.0596` | **`0.465x`** | `74.3` | `149.1` | **`0.498x`** |
| `playwright` | `0.0314` | `0.0724` | **`0.434x`** | `79.8` | `175.8` | **`0.454x`** |
| `t3-mobile` | `0.0681` | `0.1253` | **`0.543x`** | `103.1` | `276.7` | **`0.373x`** |
| `t3-web` | `0.0769` | `0.1527` | **`0.504x`** | `129.4` | `404.5` | **`0.320x`** |
| `t3-server` | `0.0785` | `0.1800` | **`0.436x`** | `165.4` | `478.0` | **`0.346x`** |
| `sentry` | `0.1405` | `0.3039` | **`0.462x`** | `250.2` | `744.5` | **`0.336x`** |
| `vscode` | `0.2040` | `0.5536` | **`0.368x`** | `278.8` | `1,462.5` | **`0.191x`** |

### `--fast` Phase Timings, Work Counts & Profile-Guided Speedup

| Repo | Types (`K` / `R`) | Instantiations (`K` / `R`) | `Parse+Bind` `K` vs `Parse` `R` (s) | `Check` `K` / `R` (s) | `minflt` `K` / `R` | PGO / Plain (`--fast`) |
|---|---|---|---|---|---|---:|
| `trpc-server` | `50.2K` / `72.8K` | `82.5K` / `246.0K` | `0.014+0.006` vs `0.023` | **`0.035`** / `0.040` | `14,744` / `909` | **`0.892x`** (`+10.8%`) |
| `t3-shared` | `189.0K` / `184.7K` | `539.6K` / `749.6K` | `0.017+0.007` vs `0.031` | `0.089` / `0.073` | `24,136` / `939` | **`0.891x`** (`+10.9%`) |
| `typeorm` | `239.3K` / `175.9K` | `374.2K` / `314.5K` | `0.025+0.017` vs `0.049` | `0.143` / `0.126` | `30,451` / `1,067` | **`0.873x`** (`+12.7%`) |
| `t3-client-runtime` | `318.2K` / `325.8K` | `700.3K` / `2.87M` | `0.021+0.010` vs `0.041` | `0.193` / `0.170` | `34,271` / `11,968` | **`0.903x`** (`+9.7%`) |
| `excalidraw` | `152.6K` / `211.1K` | `121.4K` / `539.3K` | `0.026+0.013` vs `0.043` | `0.221` / `0.142` | `26,162` / `6,178` | **`0.903x`** (`+9.7%`) |
| `playwright` | `226.1K` / `351.9K` | `276.3K` / `589.9K` | `0.030+0.016` vs `0.052` | `0.139` / `0.134` | `30,908` / `14,882` | **`0.947x`** (`+5.3%`) |
| `t3-mobile` | `428.3K` / `535.4K` | `920.0K` / `3.25M` | `0.055+0.027` vs `0.115` | `0.277` / `0.264` | `46,027` / `30,472` | **`0.941x`** (`+5.9%`) |
| `t3-web` | `656.9K` / `744.8K` | `1.02M` / `4.33M` | `0.079+0.040` vs `0.144` | `0.640` / `0.410` | `78,103` / `83,510` | **`0.823x`** (`+17.7%`) |
| `t3-server` | `1.80M` / `1.40M` | `3.07M` / `10.06M` | `0.087+0.051` vs `0.148` | `1.652` / `0.736` | `207,294` / `177,327` | **`0.993x`** (`+0.7%`) |
| `sentry` | `1.10M` / `1.91M` | `1.10M` / `5.88M` | `0.159+0.094` vs `0.234` | **`0.947`** / `1.126` | `232,793` / `305,754` | **`0.966x`** (`+3.4%`) |
| `vscode` | `2.02M` / `2.88M` | `1.40M` / `3.66M` | `0.278+0.178` vs `0.457` | **`1.474`** / `1.549` | `142,749` / `205,729` | **`0.953x`** (`+4.7%`) |

Kestrel creates fewer types than `ts-rattle` on **`8/11`** repos and fewer generic instantiations on **`10/11`** repos, and wins the `--fast` Check phase on **`3/11`** repos (`trpc-server`, `sentry`, and `vscode`).

---

## 4. Microbenchmark Foundations

Kestrel's systems primitives are validated in pure-V microbenchmarks (`bench/micro/`):

- **Arenas & Flat Maps (`bench/micro/gc_arena`):** Dense 32-bit `NodeSlabPool` allocation is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; open-addressed `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Lock-Free Atomics (`bench/micro/atomics`):** Raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` scale **4.8x** at 12 threads (`7.13 ms -> 1.48 ms`) and outperform 64-shard `sync.Mutex` by **8.7x–21.9x** while remaining `-race`-clean.
- **SWAR & SIMD Lexical Scanning (`bench/micro/simd_swar`, `src/mem/swar.v`, `src/mem/simd_scan.v`):** Unaligned 8-byte `C.memcpy` SWAR loads emit single `movq` instructions (`16.81 ms` vs `320.55 ms` on pre-movemask scalar fallback) paired with upstream-landed SIMD `bitmask()` (`vlang/v#35911`, `#36135`).

---

## 5. Active Optimization Targets & Known Gaps

CPU sampling profiles at `5a03ab4` identify these concrete targets:

1. **`t3-server` `--fast` (`1.806x`) and `--singleThreaded` (`1.970x`) gap:** Top checker hotspots in `--fast` are `checker__Checker__union_cmp_struct_slow_counted` (`1.80%`), `checker__Checker__instantiate_type_slow` (`1.79%`), `checker__Checker__get_type_at_flow_node` (`1.69%`), and `checker__Checker__get_union_type_uncached_heap` (`1.62%`). In `--singleThreaded`, `instantiate_type_slow` (`3.26%`) and `RelationCache__get_local_slow` (`2.77%`) lead.
2. **OS syscalls & allocator internals on large repos:** `libc:syscall` and `libc:[internal]` account for `9.30%` + `3.90%` on `sentry --fast` and `3.96%` + `3.92%` on `vscode --fast` (primarily `program__process_single_file_job`, `ShardedDirCache__scan_and_lookup_kind`, and `jemalloc` internals).
3. **Unused-identifier and name resolution paths on `vscode --fast`:** `resolve_name_atom` (`2.91%`), `collect_unused_refs_in_node` (`2.76%`), and `check_unused_in_node` (`1.70%`).
4. **Remaining correctness & determinism items:** One new `oracle-500` regression (`corpus/compiler/promiseAllKeyed.ts#check`, 1 extra `TS2339`), plus minor parallel error-count variance on `excalidraw` (`default: 560–566`), `playwright` (`default: 364–366`), `t3-web` (`--fast: 1,768–1,774`), `sentry` (`6,758–6,813`), and `vscode` (`8,240–8,250`).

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
