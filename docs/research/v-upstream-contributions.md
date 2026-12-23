# Upstream `vlang/v` Contributions & Compiler Findings

While engineering Kestrel against `V 0.5.3` (`4446856e74`, verified on latest `vlang/v` `master` `beac048343`), we identified and empirically reproduced concrete performance and stdlib gaps in upstream V. Per project policy, **Kestrel stays 100% compatible with stock V `0.5.3`** (keeping localized workarounds in `src/`), while upstream fixes and bug reports are contributed directly to `vlang/v`.

---

## 1. Summary of Opened Pull Requests & Issues on `vlang/v`

| Type | Link | Title | Status | Relevance to Kestrel |
|---|---|---|---|---|
| **PR** | [vlang/v#35844](https://github.com/vlang/v/pull/35844) | `sync.stdatomic: add standalone u32 and i32 atomic functions` | Open (`ulises-jeremias:feat/stdatomic-u32-i32`) | Eliminates needing manual `fn C.atomic_*_u32` or `@[heap] AtomicVal[u32]` wrappers for dense `[]u32` lock-free tables/counters. |
| **Issue** | [vlang/v#35845](https://github.com/vlang/v/issues/35845) | `cgen: allocate pointer-free heap structs (&T{...}) with memdup_noscan instead of memdup` | Open | Cuts Boehm GC scanning overhead ~2x (`57 ms -> 29 ms` in repro) and stops false pointer retention on pointer-free structs. Kestrel avoids `&T{}` in hot paths via `mem.alloc_noscan_item[T]()` / `NoscanSlab[T]`. |
| **Issue** | [vlang/v#35846](https://github.com/vlang/v/issues/35846) | `cgen: avoid unrolling large fixed-array struct defaults into huge stack compound literals` | Open | Prevents `[1024]Item` struct literals with default fields from expanding into 50–150+ KB C compound literals + `memdup`. Kestrel avoids fixed arrays inside heap-allocated slab structs (`SlabPage` uses `NoscanSlab` / `calloc`). |
| **Issue** | [vlang/v#35847](https://github.com/vlang/v/issues/35847) | `simd: accelerate Mask8x16/Mask8x32 .any()/.all()/.count() (and expose bitmask()) via movemask` | Open | Documents 6.6x–19x slowdown of `vlib/simd` `Mask8x*` scalar loops vs `u64` SWAR (`33 ms vs 5 ms` newline scan; `320.55 ms vs 16.81 ms` quote/escape scan). Kestrel uses `u64` SWAR + `C.memcpy` + `math.bits.trailing_zeros_64`. |

---

## 2. Verification Evidence Recorded

### PR #35844 (`vlib/sync/stdatomic`)
- Branch `feat/stdatomic-u32-i32` off synced `ulises-jeremias/v:master` (`beac048343`).
- Files touched: `vlib/sync/stdatomic/atomic.c.v` (+100 lines), `vlib/sync/stdatomic/atomic_test.v` (+54 lines).
- Verified checks:
  - `v fmt -verify` and `v vet -W`: passed.
  - `v -gc none test vlib/sync/stdatomic/atomic_test.v` (TCC): **OK (33.2 ms)**.
  - `v -cc gcc -gc none test vlib/sync/stdatomic/atomic_test.v` (GCC 16.2.1): **OK (94.3 ms)**.
  - `v -race -cc clang test vlib/sync/stdatomic/atomic_test.v` (Clang 23.1.7 TSan): **OK (201.5 ms)**.

### Issue #35845 (`cgen` `memdup` vs `memdup_noscan`)
- Verified on `vlang/v` `master` (`beac048343`): `vlib/v/transform/array.v:40` checks `!t.tc.allocation_layout(typ).has(.scanned)` for `__new_array_noscan`, while `vlib/v/gen/c/struct.v` and `stmt.v` unconditionally emit `memdup(...)` (`GC_MALLOC`) for `&T{...}` even when `T` contains zero pointers.
- Reproducer (`2,000,000` 32B `FlatNode` allocations with `500,000` live, `v -prod`, Ryzen 9 5900X):
  - `&FlatNode{...}` (`memdup`): **57 ms**
  - `memdup_noscan`: **29 ms** (**1.97x speedup**)

### Issue #35846 (`cgen` large fixed-array struct defaults)
- Reproducer (`&SlabPage[Item]{}` with `items [1024]Item` where `Item` has `b u32 = 1`):
  - Emits `(SlabPage_Item){.items = {(Item){.b = 1}, ... /* 1024x */ }}` on the stack followed by `memdup(&_t1, sizeof(...))`.

### Issue #35847 (`vlib/simd` `Mask8x*` scalar loops)
- Verified on `vlang/v` `master` (`beac048343`): `vlib/simd/vectors_generated.v:207-235` lowers `.all()`, `.any()`, `.count()` to scalar `for i in 0 .. 16` loops with no `_mm_movemask_epi8` / `_mm256_movemask_epi8` helper in `vlib/simd/simd.h`.
- Reproducer (`20 × 4 MiB = 80 MiB` newline scan, `v -prod`, GCC 16.2.1):
  - `vlib/simd` `Mask8x16` `.any()` + `.count()`: **33 ms**
  - `u64` SWAR (`C.memcpy` 8-byte load): **5 ms** (**6.6x faster**; **19x faster** on 4-delimiter quote/escape scan in `v-microbench.md`).
