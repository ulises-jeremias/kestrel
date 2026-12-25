# Upstream `vlang/v` Contributions & Compiler Findings

While engineering Kestrel initially against `V 0.5.3` (`4446856e74`) and upgrading to `V 0.5.3 d66e431` (`d66e431e8cfb3037ab2d6b23dd2712a0fb7ca130`, 2026-12-25), we identified and empirically reproduced concrete performance, verification, and stdlib gaps in upstream V. Per project policy, **Kestrel stays 100% compatible with stock V** (keeping localized workarounds in `src/`), while upstream fixes and bug reports are contributed directly to `vlang/v`.

---

## 1. Summary of Opened Pull Requests & Issues on `vlang/v`

| Type | Link | Title | Status | Relevance to Kestrel |
|---|---|---|---|---|
| **PR** | [vlang/v#35844](https://github.com/vlang/v/pull/35844) | `sync.stdatomic: add standalone u32 and i32 atomic functions` | Open (`ulises-jeremias:feat/stdatomic-u32-i32`) | Eliminates needing manual `fn C.atomic_*_u32` or `@[heap] AtomicVal[u32]` wrappers for dense `[]u32` lock-free tables/counters. |
| **PR** | [vlang/v#35860](https://github.com/vlang/v/pull/35860) | `sync.stdatomic: mark C atomic declarations @[noalloc]` | Open (`ulises-jeremias:fix/stdatomic-noalloc`) | Unblocks `@[noalloc]` verification for V functions calling `stdatomic.load_*`, `store_*`, `add_*`, `sub_*`, `fetch_*`, `atomic_thread_fence`, and `cpu_relax`. |
| **Issue** | [vlang/v#35845](https://github.com/vlang/v/issues/35845) | `cgen: allocate pointer-free heap structs (&T{...}) with memdup_noscan instead of memdup` | Open | Cuts Boehm GC scanning overhead ~2x (`57 ms -> 29 ms` in repro) and stops false pointer retention on pointer-free structs. Kestrel avoids `&T{}` in hot paths via `mem.alloc_noscan_item[T]()` / `NoscanSlab[T]`. |
| **Issue** | [vlang/v#35846](https://github.com/vlang/v/issues/35846) | `cgen: avoid unrolling large fixed-array struct defaults into huge stack compound literals` | Open | Prevents `[1024]Item` struct literals with default fields from expanding into 50–150+ KB C compound literals + `memdup`. Kestrel avoids fixed arrays inside heap-allocated slab structs (`SlabPage` uses `NoscanSlab` / `calloc`). |
| **Issue** | [vlang/v#35847](https://github.com/vlang/v/issues/35847) | `simd: accelerate Mask8x16/Mask8x32 .any()/.all()/.count() (and expose bitmask()) via movemask` | **Closed** (fixed by PR [vlang/v#35911](https://github.com/vlang/v/pull/35911) `e4c91e9c22`) | Initially documented 6.6x–19x slowdown of `vlib/simd` `Mask8x*` scalar loops vs `u64` SWAR (`4446856`). Resolved upstream on 2026-12-25 via `#35911` adding `_mm_movemask_epi8`/NEON `bitmask()` & fast `any`/`all`/`count`, unblocking Wave 14 `vlib/simd` adoption on `d66e431e8c+`. |
| **Issue** | [vlang/v#35861](https://github.com/vlang/v/issues/35861) | `types: @[noalloc] false positives on nested integer infix expressions, &arr[idx] / &s.field, and &local passed to C primitives` | Open | Documents three `@[noalloc]` checker gaps in `vlib/v/types/checker_noalloc.v` hit during Wave 8 hardening (including `stdatomic.compare_and_swap_u64` taking `&current`). Kestrel applies `@[noalloc]` on leaf getters/SWAR loops and tracks remaining sites with `-warn-about-allocs`. |
| **Issue** | [vlang/v#35862](https://github.com/vlang/v/issues/35862) | `types: @[nocopy] false positives on pointer field defaults, rvalue struct field initializers, and &T closure captures` | Open | Documents three `@[nocopy]` checker false positives in `checker.v:20769`, `checker_comptime.v:14862`, and `checker_tail_stmt.v:5365` caused by `unwrap_pointer` / missing rvalue check (explaining why `AtomTable` omits `@[nocopy]` when referenced as `&AtomTable = unsafe { nil }`). |
| **Issue** | [vlang/v#36080](https://github.com/vlang/v/issues/36080) | `types: @[noalloc] false positive on const fixed-array indexing (indexing this type cannot be proven nonallocating)` | Open | Blocks `@[noalloc]` on lookup functions reading `const well_known_atoms = [...]!` tables in `src/mem/atom.v` on `V 0.5.3` (`4446856`). Root cause in `vlib/v/types/checker_noalloc.v:217-232,323-331,722-734` (`NoAllocScan.type_name` omits `s.tc.const_types` lookup). |
| **Issue** | [vlang/v#36081](https://github.com/vlang/v/issues/36081) | `strings: Builder.str() double-allocates and leaks its buffer under -gc none (needs str_and_free() / non-copying finish API)` | Open | Under `-gc none`, `b.str()` leaves the `b.cap` backing allocation orphaned (`95,000 B` leaked across 1,000 calls under LeakSanitizer). Explains why `ArrayDataHeader` prefix (`init_array_data`) precludes raw pointer transfer to `vstring_with_len`. |
| **PR** | [vlang/v#36083](https://github.com/vlang/v/pull/36083) | `strings: add Builder.str_and_free() for -gc none one-shot callers` | Open (`ulises-jeremias:feat/strings-builder-str-and-free`) | Adds `pub fn (mut b Builder) str_and_free() string` (`vlib/strings/builder.c.v` + `test_str_and_free` in `vlib/strings/builder_test.v`) for leak-free one-shot string building under `-gc none`. |
| **Issue** | [vlang/v#36134](https://github.com/vlang/v/issues/36134) | `simd: GCC default x86-64 SSE2 scalarizes 32/64-byte U8x32 compares (10x+ slower without -mavx2), plus un-inlined splat_* and byte-loop load_*_at` | Open | Documents why Kestrel `src/mem/simd_scan.v` currently splits `2 × U8x16`, defines local `@[inline] splat_u8x16_fast`, and loads via `C.memcpy` (`d66e431e8c`). |
| **PR** | [vlang/v#36135](https://github.com/vlang/v/pull/36135) | `simd: split 256/512-bit ops without -mavx2, inline splat_*, and memcpy load_*_at` | Open (`ulises-jeremias:perf/simd-sse2-split-inline-load`) | Updates `vlib/simd/gen.vsh` (and regenerates `simd.h` & `vectors_generated.v`), cutting `U8x32.eq().bitmask()` under default GCC x86-64 SSE2 from **46.45 ms** (`50.82 ms` `-prod`) to **5.69 ms** (**8.2x speedup**). |

---

## 2. Verification Evidence Recorded

### PR #35844 (`vlib/sync/stdatomic` standalone `u32`/`i32`)
- Branch `feat/stdatomic-u32-i32` off `ulises-jeremias/v:master` (`532af8fcf3` / `beac048343`).
- Files: `vlib/sync/stdatomic/atomic.c.v` (+100 lines), `vlib/sync/stdatomic/atomic_test.v` (+54 lines).
- Checks: `v fmt -verify`, `v vet -W`, `v -gc none test` (TCC, **33.2 ms**), `v -cc gcc -gc none test` (**94.3 ms**), `v -race -cc clang test` (TSan, **201.5 ms**).

### PR #35860 (`vlib/sync/stdatomic` `@[noalloc]` C contracts)
- Branch `fix/stdatomic-noalloc` off `ulises-jeremias/v:master` (`e78b841521`).
- Files: `vlib/sync/stdatomic/1.declarations.c.v` (`@[noalloc]` on `C.atomic_*` and `C.cpu_relax`), `vlib/sync/stdatomic/atomic_noalloc_test.v`.
- Checks: `v fmt -verify`, `v vet -W`, `v -gc none test` (TCC, **1.6 ms**), `v -cc gcc -gc none test` (**1.4 ms**), `v -race -cc clang test` (TSan, **11.8 ms**).

### Issue #35845 (`cgen` `memdup` vs `memdup_noscan`)
- Verified on `vlang/v` `master` (`beac048343`): `vlib/v/transform/array.v:40` checks `!t.tc.allocation_layout(typ).has(.scanned)` for `__new_array_noscan`, while `vlib/v/gen/c/struct.v` and `stmt.v` unconditionally emit `memdup(...)` (`GC_MALLOC`) for `&T{...}` even when `T` contains zero pointers.
- Reproducer (`2,000,000` 32B `FlatNode` allocations with `500,000` live, `v -prod`, Ryzen 9 5900X):
  - `&FlatNode{...}` (`memdup`): **57 ms**
  - `memdup_noscan`: **29 ms** (**1.97x speedup**)

### Issue #35846 (`cgen` large fixed-array struct defaults)
- Reproducer (`&SlabPage[Item]{}` with `items [1024]Item` where `Item` has `b u32 = 1`):
  - Emits `(SlabPage_Item){.items = {(Item){.b = 1}, ... /* 1024x */ }}` on the stack followed by `memdup(&_t1, sizeof(...))`.

### Issue #35847 (`vlib/simd` `Mask8x*` scalar loops — **CLOSED** by PR #35911)
- Originally verified on `vlang/v` `master` (`beac048343` / `4446856`): `vlib/simd/vectors_generated.v:207-235` lowered `.all()`, `.any()`, `.count()` to scalar `for i in 0 .. 16` loops with no `_mm_movemask_epi8` / `_mm256_movemask_epi8` helper in `vlib/simd/simd.h`.
- Reproducer (`20 × 4 MiB = 80 MiB` newline scan, `v -prod`, GCC 16.2.1 on `4446856`):
  - `vlib/simd` `Mask8x16` `.any()` + `.count()`: **33 ms**
  - `u64` SWAR (`C.memcpy` 8-byte load): **5 ms** (**6.6x faster**; **19x faster** on 4-delimiter quote/escape scan in `v-microbench.md`).
- **Resolution:** Closed on `2026-12-25` by merged PR [`vlang/v#35911`](https://github.com/vlang/v/pull/35911) (`e4c91e9c22`: `simd: add bitmask() to byte masks and speed up any, all and count`), present in `d66e431e8c`.

### Issue #35861 (`types` `@[noalloc]` false positives)
- Verified on `V 0.5.3` / `vlang/v` `master`:
  - `u64(idx) * 2 + 1` fails with `operator on this type cannot be proven nonallocating` because `NoAllocScan.type_name` (`checker_noalloc.v:324`) lacks an `.infix` fallback when `expr_type` is unset, yielding `Unknown`.
  - `&arr[idx]` and `&s.a` (with `s &S`) fail with `taking a local address may move storage to the heap` (`checker_noalloc.v:654`).
  - `stdatomic.compare_and_swap_u64` fails on `&current` passed to `C.atomic_compare_exchange_strong_u64` even with `@[noalloc]` on `1.declarations.c.v`.

### Issue #35862 (`types` `@[nocopy]` false positives)
- Verified on `V 0.5.3` / `vlang/v` `master`:
  - `table &AtomTable = unsafe { nil }` fails (`checker.v:20769` lacks `field_type_raw !is Pointer` before `type_has_declaration_attribute`, which unwraps pointers).
  - `fn [c] ()` where `c &NoCopy` fails (`checker_comptime.v:14862` lacks `capture_type !is Pointer`).
  - `Holder{ inner: make_nocopy() }` fails (`checker_tail_stmt.v:5365` rejects rvalue constructors alongside lvalue copies).

### Issue #36080 (`types` `@[noalloc]` `const` fixed-array indexing)
- Verified on `V 0.5.3` (`4446856e74`): `const tbl = ['a', 'b', 'c']!` indexed inside `@[noalloc] fn lookup(i int) string { return tbl[i] }` passes `v -check` (`0`) yet fails both `v -o repro.c` and `v -gc none -o repro.c` with `@[noalloc] lookup may allocate: lookup: indexing this type cannot be proven nonallocating`.
- Root cause: `NoAllocScan.walk_function` & `type_name` (`vlib/v/types/checker_noalloc.v:217-232, 323-331, 722-734`) never consult `s.tc.const_types` (unlike `TypeChecker.type_from_simple_expr_id` in `vlib/v/types/checker_tail_stmt.v:20465-20483`), returning `Unknown`.

### Issue #36081 & PR #36083 (`vlib/strings` `Builder.str_and_free()`)
- Verified on `V 0.5.3` (`4446856e74`) with ASan + LeakSanitizer (`-gc none -cc gcc -cflags '-fsanitize=address,leak -g'`): returning `b.str()` across 1,000 `strings.new_builder(64)` helper calls leaks `95,000 B` of `strings__new_builder` backing buffers even when every returned string is freed; `init_array_data()`'s `ArrayDataHeader` prefix before `b.data` also prevents zero-copy `vstring_with_len(b.data)` transfer without invalid `free()`.
- Branch `feat/strings-builder-str-and-free` off `ulises-jeremias/v:master` adds `pub fn (mut b Builder) str_and_free() string` (`vlib/strings/builder.c.v`) and `test_str_and_free()` (`vlib/strings/builder_test.v`).
- Checks on PR #36083: `v -gc none fmt -verify` (clean), `v -gc none test vlib/strings/builder_test.v` (OK, **23.577 ms**), `v -cc gcc -gc none test vlib/strings/builder_test.v` (OK, **23.548 ms**), ASan+LSan (`95,000 B` builder-buffer leak eliminated).

### Issue #36134 & PR #36135 (`vlib/simd` SSE2 256/512-bit split, `@[inline]` `splat_*`, and `C.memcpy` `load_*_at`)
- Verified on `V 0.5.3 d66e431` (Linux x86-64, GCC 16.2.1 without `-mavx2`, Clang 23.1.7):
  - `count_u8x32_eq` (`simd.load_u8x32_at` + `v.eq(splat).bitmask()`) took **46.45 ms** (`gcc -O3`) / **50.82 ms** (`gcc -prod`) vs **4.03 ms** / **3.86 ms** for `2 × U8x16` (**11.5x–13.2x slower**) because `objdump -d` showed GCC scalarizing `v_simd_eq_u8` (`n == 32`) into 32 byte-by-byte `cmp %bl, ...; sete %dl; neg %edx; mov %dl, (%rsp)` instructions. (`clang -O3` was `4.08 ms`.)
  - `splat_*` / `from_array_*` / `load_*` / `load_*_at` lacked `@[inline]` (`gen.vsh:188, 315`), and `load_*_at` / `load_*_part` ran a byte copy loop (`5.98–6.02 ms`).
- Branch `perf/simd-sse2-split-inline-load` off `ulises-jeremias/v:master` (`0cd551bf`) updates `vlib/simd/gen.vsh` and regenerates `simd.h` and `vectors_generated.v`: splits 256-bit `v_simd_*` ops into 2×128-bit when `defined(V_SIMD_HAS_SSE2) && !defined(__AVX2__)` (and 512-bit into 4×128-bit on SSE2 or 2×256-bit on AVX2-without-AVX512F), marks `splat_*`/`from_array_*`/`load_*`/`load_*_at` `@[inline]`, and copies validated spans via `C.memcpy` on `$if @BACKEND == 'c'`.
- Checks on PR #36135: `v -gc none fmt -verify` (clean), TCC `-gc none test` (`simd_panic_test.v`, `simd_test.v`, `vectors_generated_test.v`: **3 passed, 3 total**, `5844 ms`), GCC `-gc none test` (**3 passed, 3 total**, `7574 ms`), Clang `-gc none test` (**3 passed, 3 total**, `3730 ms`), GCC `-cflags '-mavx2'` & `-cflags '-DV_SIMD_FORCE_SCALAR'` (`simd_test.v`: both passed), and `gcc -O3` repro dropped **46.45 ms -> 5.69 ms** (**8.2x speedup**).
