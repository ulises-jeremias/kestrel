# Kestrel — Prioritized Experiment Queue

> Ordered by expected impact on P1–P4 (wall-clock speed, parallel scaling, peak memory, startup) while preserving P0 (semantic correctness).

| ID | Milestone | Hypothesis / Experiment | Status | Notes |
|---|---|---|---|---|
| **EXP-001** | M0 | Measure `-gc none` vs `-gc boehm` vs `-gc boehm -d gc_parallel_mark` on dense `NodeSlabPool`, `BumpArena`, `FlatMapU32`, and LeakSanitizer (`-fsanitize=leak`) | **DONE** | `-gc none` cuts RSS 2.6x–3.4x; explicit `.free()` leaks 0 B; `string` interpolation leaks under `-gc none` |
| **EXP-002** | M0 | Measure `v -prod -cc gcc` vs `v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin"` across all M0 kernels | **DONE** | Clang faster on strings/comments/arena; GCC faster on SWAR newlines, `FlatMapU32`, 12t atomics |
| **EXP-003** | M0 | Measure `sync.stdatomic` (`u64` CAS/load/store) vs `AtomicVal[u64]` vs 64-shard `sync.Mutex` across 1/4/12/24 threads (`-prod` and `-race`) | **DONE** | Locked packed `[]u64` + `sync.stdatomic` (`4.8x` at 12t; `8.7x–21.9x` faster than Mutex) |
| **EXP-004** | M0 | Measure `vlib/simd` (`U8x16`) vs pure-V `u64` SWAR byte scanning (`\n`, `"`, `/*`, ident) + `objdump -d` x86-64 disassembly | **DONE** | Locked pure-V `u64` SWAR (`C.memcpy` 8B) (`2.6x–19x` faster than `vlib/simd` on baseline x86-64) |
| **EXP-005** | M0 | Measure `FlatMapU32` vs V `map[u32]u32` and `NodeSlabPool` vs V heap `&Node` | **DONE** | `NodeSlabPool` 2.8x–5.5x faster; `FlatMapU32` 2.9x–3.4x faster |
| **EXP-006** | M2 | `FIRST[256]` single-byte token dispatch + thread-local `NameCache` (4096 short + 2048 long slots) hit rate & throughput | QUEUED | Depends on M1 `Atom` + M2 `Scanner` |
| **EXP-007** | M4 | Work-stealing `FileQueue` + `FilePart` splitting + `SharedRules` re-check overhead under `--fast` vs 4-checker default | QUEUED | Depends on M4 `CheckerPool` |
| **EXP-008** | M6 | Pre-parsed & pre-bound relocatable `LibSnapshot` (`lib.*.d.ts`) embedded via `$embed_file` vs cold parse+bind on tRPC/VS Code | QUEUED | Expected 3–10 ms cold-start win |
| **EXP-009** | M6/M9 | Linux THP detection & `prctl(PR_SET_THP_DISABLE)` guard vs default OS THP policy on VS Code / Sentry heaps | QUEUED | Pure V `C.prctl` check |
| **EXP-010** | M9 | Dual-stage PGO (`-fprofile-generate` / `-fprofile-use`) + hot/cold function splitting (`@[cold]` / branch hints `_likely_`/`_unlikely_`) | QUEUED | Expected 10–25% speedup on checker loop |
| **EXP-011** | M9 | Measure `munmap` / process exit teardown latency on VS Code-scale heaps; evaluate chunk size (64 KiB vs 2 MiB) and clean teardown | QUEUED | Compare against `ts-rattle` wall-time measurement |
