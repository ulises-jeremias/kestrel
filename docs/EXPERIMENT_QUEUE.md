# Kestrel — Prioritized Experiment Queue

> Ordered by expected impact on wall-clock speed, parallel scaling, peak memory, and cold startup while preserving exact semantic parity.

| ID | Area | Hypothesis / Experiment | Status | Notes |
|---|---|---|---|---|
| **EXP-001** | Memory & Arenas | Measure `-gc none` vs `-gc boehm` vs `-gc boehm -d gc_parallel_mark` on dense `NodeSlabPool`, `BumpArena`, `FlatMapU32`, and LeakSanitizer (`-fsanitize=leak`) | **DONE** | `-gc none` cuts RSS 2.6x–3.4x; explicit `.free()` leaks 0 B; `string` interpolation leaks under `-gc none` |
| **EXP-002** | Compiler Backend | Measure `v -prod -cc gcc` vs `v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin"` across all microbenchmark kernels | **DONE** | Clang faster on strings/comments/arena; GCC faster on SWAR newlines, `FlatMapU32`, 12t atomics |
| **EXP-003** | Concurrency | Measure `sync.stdatomic` (`u64` CAS/load/store) vs `AtomicVal[u64]` vs 64-shard `sync.Mutex` across 1/4/12/24 threads (`-prod` and `-race`) | **DONE** | Locked packed `[]u64` + `sync.stdatomic` (`4.8x` at 12t; `8.7x–21.9x` faster than Mutex) |
| **EXP-004** | Scanner & LineMap | Measure `vlib/simd` (`U8x16`) vs pure-V `u64` SWAR byte scanning (`\n`, `"`, `/*`, ident) + `objdump -d` x86-64 disassembly | **DONE** | Locked pure-V `u64` SWAR (`C.memcpy` 8B) (`2.6x–19x` faster than pre-`#35911` `vlib/simd` on baseline x86-64) |
| **EXP-005** | Memory & Tables | Measure `FlatMapU32` vs V `map[u32]u32` and `NodeSlabPool` vs V heap `&Node` | **DONE** | `NodeSlabPool` 2.8x–5.5x faster; `FlatMapU32` 2.9x–3.4x faster |
| **EXP-006** | Scanner & Atoms | `FIRST[256]` single-byte token dispatch + thread-local `NameCache` (4096 short + 2048 long slots) hit rate & throughput | **DONE** | Integrated in `src/mem` `AtomTable` + `src/scanner` |
| **EXP-007** | Type Checker | Work-stealing `FileQueue` + `FilePart` splitting + `SharedRules` re-check overhead under `--fast` vs 4-checker `default` | **DONE** | Integrated in `src/checker` parallel `--fast` mode |
| **EXP-008** | Program & Snapshot | Pre-parsed & pre-bound relocatable `LibSnapshot` (`lib.*.d.ts`) embedded via `$embed_file` vs cold parse+bind on tRPC/VS Code | **DONE** | Embedded relocatable `LibSnapshot` cuts cold startup |
| **EXP-009** | Runtime Memory | Linux THP detection & `prctl(PR_SET_THP_DISABLE)` guard vs default OS THP policy + `jemalloc` on VS Code / Sentry heaps | **DONE** | Active in CLI `-gc none -ljemalloc` release builds |
| **EXP-010** | Release PGO | Dual-stage Clang PGO (`-fprofile-generate` / `-fprofile-use`) + ThinLTO + hot/cold splitting (`@[cold]` / `_likely_`/`_unlikely_`) | **DONE** | Cuts large-repo runtime cleanly on held-out targets |
| **EXP-011** | Process Teardown | Measure `munmap` / process exit teardown latency on VS Code-scale heaps and chunk sizing (64 KiB vs 2 MiB) | **QUEUED** | Tracked against 24-round quiet-host runs |
