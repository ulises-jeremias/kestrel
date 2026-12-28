# V `0.5.3` Microbenchmark & Toolchain Knowledge Base (`v-microbench.md`)

> **Host (Historical Baseline):** Linux `x86_64`, AMD Ryzen 9 5900X (12C / 24T), `V 0.5.3` (`4446856`), `gcc 16.2.1`, `clang 23.1.7`, `objdump` (GNU binutils). Intermediate upgrades: `V 0.5.3 d66e431` (`d66e431e8c`, including `#35911` `vlib/simd` `bitmask()`) on 2026-12-25, and `V 0.5.3 65b0966` (`65b09660c11fd782c1ba6e54e014bfc0c4be1c0f`) on 2026-12-26. Active toolchain upgraded via `v -prod self` to `V 0.5.3 f6e6698` (`f6e66989b943d1865bd68d0e5db27c5a57758348`) on 2026-12-28 (includes all 11/11 resolved upstream issues and PRs `#35844`, `#35860`, `#35910`, `#35911`, `#36135`, `#36290`, `#36321`, `#36324`, `#36354`, `#36372`, `#36384`, `#36405`, `#35328`, `#37714`, `#37715`, `#37716`).
> **Harness:** `bench/micro/` (`v test bench/micro/`, `v -race test bench/micro/`, `bench/micro/run_micro.sh`).

---

## 1. Compiler Backend & Flags (`EXP-002`)

Verified against `v 0.5.3` (`v help build` & `-showcc`):
- `v -prod -cc gcc` passes `-O3 -flto -fwrapv`.
- `v -prod -cc clang` passes `-O3 -flto -fwrapv`.
- Note: V `0.5.3` has **no** `-copt` flag; to pass ThinLTO on Clang, use:
  `v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin"` (or `-O3` explicitly).
- `vlib/arena` (`arena.push()`) injects a global atomic check on `g_arena_hooks_ready` into V heap allocations; Kestrel bypasses `vlib/arena` completely and indexes explicit `BumpArena` / `SlabPool` arrays directly.

---

## 2. GC Modes, Arenas & `FlatMapU32` (`EXP-001`, `EXP-005`)

**Benchmark (`bench/micro/gc_arena/main.v`):**
- `slab_pool` vs `heap_nodes`: 5 rounds × 500,000 nodes (32B `FlatNode` in `[]FlatNode` vs `&HeapNode`).
- `flat_map` vs `v_map`: 5 rounds × 300,000 inserts + 300,000 lookups (`FlatMapU32` open-addressing power-of-2 vs V `map[u32]u32`).
- `arena_bytes`: 5 rounds × 300,000 22-byte copies into `BumpArena`.
- Peak RSS measured via `/proc/self/status` `VmHWM` (KiB).

| Mode & Backend | `slab_pool` (ms) | `heap_nodes` (ms) | `flat_map` (ms) | `v_map` (ms) | `arena_bytes` (ms) | Peak RSS after slab (KiB) | Peak RSS final (KiB) |
|---|---:|---:|---:|---:|---:|---:|---:|
| `-gc none`, `gcc -prod` | **27.32** | 134.29 | 26.59 | 78.42 | 6.90 | **17,980** | **37,368** |
| `-gc none`, `clang -O3 -flto=thin` | **25.43** | 140.11 | 27.55 | 81.15 | **3.33** | 18,012 | **37,356** |
| `-gc boehm`, `gcc -prod` | 30.57 | 83.27 | 26.46 | 87.31 | 12.05 | 50,084 | 97,300 |
| `-gc boehm`, `clang -O3 -flto=thin` | 29.31 | 95.19 | 30.19 | 87.66 | 9.21 | 50,008 | 120,916 |
| `-gc boehm -d gc_parallel_mark`, `gcc -prod` | 28.86 | **75.77** | **25.90** | 88.45 | 11.24 | 50,180 | 81,092 |
| `-gc boehm -d gc_parallel_mark`, `clang -O3 -flto=thin` | 26.87 | 107.15 | 27.36 | 85.94 | 8.32 | 34,340 | 126,780 |

### LeakSanitizer Findings (`-gc none -cc clang -cflags -fsanitize=leak`)
1. `NodeSlabPool`, `FlatMapU32`, and `BumpArena` with explicit `.free()` reported **0 bytes leaked** (`leak_check_ok`).
2. **Critical V `-gc none` Pitfall Verified:** Standard V string interpolation (`'text=${val}'`) lowers to `string_plus_many` -> `string_concat_pair` -> `malloc_string_buffer` and leaks 35 bytes per call when `-gc none` is enabled (captured directly by LeakSanitizer on `println('...=${...}')`).

### Memory & Ownership Decisions
- **Use dense `u32`-indexed `BumpArena` / `SlabPool` and `FlatMapU32` everywhere in compiler data structures:** `SlabPool` is **2.8x–5.5x faster** than V heap structs with **2.1x–2.8x lower RSS**; `FlatMapU32` is **2.9x–3.4x faster** than V `map[u32]u32`.
- **Dual-compatible ownership + GC policy:** All `src/mem` containers implement deterministic `.free()` / `.reset()` with zero V-managed heap pointers inside AST/symbol/type structs. Keep `-gc boehm -d gc_parallel_mark` as the safe test/dev default so cold-path `vlib` strings cannot leak; enable `-gc none` (with `jemalloc`) for production CLI batch and LSP builds after multi-edit LeakSanitizer validation passes.

---

## 3. Atomics & Synchronization (`EXP-003`)

**Benchmark (`bench/micro/atomics/main.v`):**
2,000,000 operations (87.5% lookup, 12.5% insert) on a 131,072-slot open-addressing table across 1, 4, 12, and 24 threads, plus sharded CAS counter throughput.

| Backend & Threads | `raw_stdatomic` (`[]u64`) (ms) | `AtomicVal[u64]` (ms) | `64-shard sync.Mutex` (ms) | `cas_counter` (`stdatomic`) (ms) |
|---|---:|---:|---:|---:|
| `gcc -prod`, 1 thread | 7.13 | 7.63 | 61.94 | 5.00 |
| `gcc -prod`, 4 threads | **2.38** | 3.09 | 30.07 | **1.49** |
| `gcc -prod`, 12 threads | **1.48** | 2.50 | 32.45 | 2.29 |
| `gcc -prod`, 24 threads | 1.67 | 1.66 | 28.20 | **1.32** |
| `clang -O3 -flto=thin`, 1 thread | **6.83** | 7.40 | 64.07 | 4.98 |
| `clang -O3 -flto=thin`, 4 threads | 2.44 | 2.60 | 34.12 | 1.62 |
| `clang -O3 -flto=thin`, 12 threads | 1.60 | **1.41** | 33.02 | 3.03 |
| `clang -O3 -flto=thin`, 24 threads | 1.81 | 2.00 | 29.46 | 1.84 |
| `gcc -race`, 1 thread | 182.12 | 229.63 | 1300.73 | 249.67 |
| `gcc -race`, 4 threads | 58.74 | 75.57 | 455.85 | 60.96 |
| `gcc -race`, 12 threads | 50.07 | 57.62 | 327.63 | 206.84 |
| `gcc -race`, 24 threads | **33.69** | 38.03 | 277.81 | 324.99 |

### Concurrency Decisions
- **Use raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` (`load_u64`, `store_u64`, `compare_and_swap_u64`)** for `SharedHandleSet`, `SharedPairMap`, and `CancelToken`.
- **Scaling:** `raw_stdatomic` achieves **4.8x** parallel speedup at 12 threads (`7.13 ms -> 1.48 ms`) and outperforms `64-shard sync.Mutex` by **8.7x–21.9x** while remaining 100% clean under `v -race`.
- Avoid `AtomicVal[u64]` in large arrays (`@[heap]` struct wrapper adds indirection/overhead vs packed `[]u64`).

---

## 4. `vlib/simd` vs Pure-V `u64` SWAR & `objdump -d` (`EXP-004`)

**Benchmark (`bench/micro/simd_swar/main.v`):**
50 rounds over a 4 MiB realistic TypeScript buffer (200 MiB scanned per kernel), using distinct slice offsets per round so neither GCC nor Clang can hoist pure calls across iterations.

| Build Flags | `nl_swar` (ms) | `nl_simd` (ms) | `str_swar` (ms) | `str_simd` (ms) | `bc_swar` (ms) | `bc_simd` (ms) | `id_tbl` (ms) | `id_swar` (ms) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `gcc -prod` (baseline x86-64) | **16.69** | 92.61 | **16.81** | 320.55 | **10.41** | 27.40 | 9.92 | **9.84** |
| `gcc -prod -mavx2` | 29.63 | **11.90** | 16.72 | **15.13** | 10.37 | **6.89** | **9.46** | 9.55 |
| `clang -O3 -flto=thin` | **17.31** | 53.66 | **14.20** | 21.46 | **7.84** | 20.05 | 11.45 | **10.10** |
| `clang -O3 -flto=thin -mavx2` | 22.15 | 56.97 | **14.30** | 14.85 | **8.12** | 12.16 | **9.78** | 10.06 |

### `objdump -d` Instruction-Level Verification
1. **`C.memcpy(&w, &buf[pos], 8)` vs byte-shift loads:** Using byte shifts `(u64(buf[pos]) | ...)` caused `gcc -prod` to emit 8 separate `movzbl` + `shl` + `or` instructions (`str_swar_ms=32.23`, `bc_swar_ms=23.54`). Switching `load_u64_le` to `C.memcpy(&w, &buf[pos], 8)` inside `unsafe` caused both GCC and Clang to emit a **single unaligned 8-byte `mov -0x8(%r9,%rsi,1), %rdx`** instruction (`str_swar_ms=16.81`, `bc_swar_ms=10.41` — >2x faster!).
2. **Why `vlib/simd` collapses on baseline x86-64 (`-prod`):**
   - `vlib/simd`'s `Mask8x16` provides `.any()` and `.count()` via scalar 16-iteration loops (`for i in 0..16`) rather than `pmovmskb`.
   - In `core__find_string_end_simd` (`gcc -prod`), `vlib/simd` emitted `sub $0x268, %rsp` (**616-byte stack frame** spilling vector masks across `native_or_i8`), taking **320.55 ms** vs **16.81 ms** for `u64` SWAR (**19x slower!**).
   - Even when `-mavx2` enables `vptest` on GCC (`nl_simd=11.90 ms`, `bc_simd=6.89 ms`), `Mask8x16.count()` still emits 16 `vpextrb` instructions when a match occurs.
3. **Why `-mavx2` slowed `nl_swar` (`16.69 -> 29.63 ms`):** Under `-mavx2`, GCC replaced the conditional `if eq != 0` bit-clear loop with an unconditional `popcnt %rax, %rdx` + `cmovne` on every 8-byte chunk, triggering `popcnt` false-dependency stalls on Zen 3 even when zero newlines were present.

### Scanner & `LineMap` Decisions
- **Use pure-V `u64` SWAR with `C.memcpy(&w, &buf[pos], 8)` (`@[direct_array_access]`)** for `LineMap` newline scanning, string scanning (`"`, `'`, `` ` ``), block-comment (`*/`) scanning, and line-comment scanning.
- **For identifier scanning:** Short TypeScript identifiers (~10 bytes average) run identically fast (`9.5–10.1 ms`) with `FIRST[256]` dispatch + `[256]u8` continuation lookup; use `tbl[buf[i]]` for short runs and `u64` SWAR high-bit check for long runs / ASCII fast-path.
- **Release Compiler Backends:** Keep `v -prod -cc gcc` as the CI baseline build and use `v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin"` + PGO for optimized release builds (since Clang wins string/comment/arena kernels while GCC wins multi-thread atomics and SWAR newline scans).
