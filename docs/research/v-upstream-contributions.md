# Upstream `vlang/v` Contributions & Compiler Findings

While engineering Kestrel against `V 0.5.3` (`4446856e74`, `d66e431e8c`, `1ffbd87f36`, `93c1c9df6b`, `65b09660c1`, and active pinned toolchain `f6e66989b9` / `V 0.5.3 f6e6698` as of 2026-12-28), we identified and empirically reproduced **11 upstream gaps** across V's C codegen, escape/borrow transform, `@[noalloc]`/`@[nocopy]` verification, `vlib/sync/stdatomic`, `vlib/simd`, and `vlib/strings`. Per project policy, **Kestrel stays 100% compatible with stock V**, while every fix or finding is contributed upstream to `vlang/v:master` (**11/11 issues & PRs resolved and landed** in `f6e66989b9`, alongside `#36384`, `#36405`, `#35328`, `#36429`, and `#36645`).

---

## 1. Summary of Pull Requests & Issues on `vlang/v` (11 Total: 11 Landed, 0 Open)

| Type | Link | Title | Status | Relevance to Kestrel |
|---|---|---|---|---|
| **PR** | [vlang/v#35844](https://github.com/vlang/v/pull/35844) | `sync.stdatomic: add standalone u32 and i32 atomic functions` | **Merged** (`ef5a4fbb94`, 2026-12-25) | Eliminates manual `fn C.atomic_*_u32` or `@[heap] AtomicVal[u32]` wrappers for dense `[]u32` lock-free tables/counters. |
| **PR** | [vlang/v#35860](https://github.com/vlang/v/pull/35860) | `sync.stdatomic: mark C atomic declarations @[noalloc]` | **Merged** (`0477361923`, 2026-12-25) | Unblocks `@[noalloc]` verification for V functions calling `stdatomic.load_*`, `store_*`, `add_*`, `sub_*`, `fetch_*`, `atomic_thread_fence`, and `cpu_relax`. |
| **Issue** | [vlang/v#35845](https://github.com/vlang/v/issues/35845) | `cgen: allocate pointer-free heap structs (&T{...}) with memdup_noscan instead of memdup` | **Closed** (fixed by PR [vlang/v#35910](https://github.com/vlang/v/pull/35910) `22f544a57d`, 2026-12-25) | Cuts Boehm GC scanning overhead ~2x (`57 ms -> 29 ms` in repro) and stops false pointer retention on pointer-free structs. |
| **Issue** | [vlang/v#35846](https://github.com/vlang/v/issues/35846) | `cgen: avoid unrolling large fixed-array struct defaults into huge stack compound literals` | **Closed** (fixed by PR [vlang/v#36321](https://github.com/vlang/v/pull/36321) `833e8f4740`, 2026-12-26) | Emits a C `for` loop when initializing fixed-array fields > 16 elements (`fixed_array_default_loop_threshold = 16`), avoiding huge stack compound literals for `SlabPage` / `[1024]T` structs. |
| **Issue** | [vlang/v#35847](https://github.com/vlang/v/issues/35847) | `simd: accelerate Mask8x16/Mask8x32 .any()/.all()/.count() (and expose bitmask()) via movemask` | **Closed** (fixed by PR [vlang/v#35911](https://github.com/vlang/v/pull/35911) `e4c91e9c22`, 2026-12-25) | Added `_mm_movemask_epi8`/NEON `bitmask()` & fast `any`/`all`/`count`, unblocking `vlib/simd` adoption. |
| **Issue** | [vlang/v#35861](https://github.com/vlang/v/issues/35861) | `types: @[noalloc] false positives on nested integer infix expressions, &arr[idx] / &s.field, and &local passed to C primitives` | **Closed** (fixed by PRs [vlang/v#36354](https://github.com/vlang/v/pull/36354) `b0cc4f74b2` & [vlang/v#36372](https://github.com/vlang/v/pull/36372) `381f353f75`, 2026-12-26) | Fixes nested integer infix typing fallback, borrowed `&ptr.field`/`&arr[idx]` checks, and `&expected` borrows in `C.atomic_compare_exchange_*`. |
| **Issue** | [vlang/v#35862](https://github.com/vlang/v/issues/35862) | `types: @[nocopy] false positives on pointer field defaults, rvalue struct field initializers, and &T closure captures` | **Closed** (fixed by PR [vlang/v#36354](https://github.com/vlang/v/pull/36354) `b0cc4f74b2`, 2026-12-26) | Unblocks `@[nocopy]` on `AtomTable` (`&AtomTable = unsafe { nil }`), `TypeStore`, `ProgramEnv`, `Program`, rvalue struct field inits, and `&T` closure captures. |
| **Issue** | [vlang/v#36080](https://github.com/vlang/v/issues/36080) | `types: @[noalloc] false positive on const fixed-array indexing (indexing this type cannot be proven nonallocating)` | **Closed** (fixed by PR [vlang/v#36290](https://github.com/vlang/v/pull/36290) `945a67a3f7`, 2026-12-26) | Resolves module/selector `const_types` in `NoAllocScan.noalloc_const_type`, unblocking `@[noalloc]` on `atom.v`, `scanner/tables.v`, and `diag/catalog.v` lookup tables. |
| **Issue** | [vlang/v#36081](https://github.com/vlang/v/issues/36081) (PR [vlang/v#36083](https://github.com/vlang/v/pull/36083) closed) | `strings: Builder.str() double-allocates and leaks its buffer under -gc none (needs str_and_free() / non-copying finish API)` | **Closed** (fixed by PR [vlang/v#36324](https://github.com/vlang/v/pull/36324) `6eefd2ba08`, 2026-12-26) | Adds `@[manualfree; unsafe] pub fn (mut b Builder) str_and_free() string` to copy + free one-shot builders under `-gc none`, eliminating `Builder` leaks in `cli/`, `emit/`, `diag/`, and `lsp/`. |
| **PR / Issue** | [vlang/v#36135](https://github.com/vlang/v/pull/36135) (closes [vlang/v#36134](https://github.com/vlang/v/issues/36134)) | `simd: split 256/512-bit ops without -mavx2, inline splat_*, and memcpy load_*_at` | **Merged** / **Closed** (`3b31983200`, 2026-12-26) | Splits 256/512-bit `v_simd_*` ops on SSE2 without `-mavx2` (**8.2x speedup** on GCC), `@[inline]`s `splat_*`/`load_*`, and switches `load_*_at` to `C.memcpy`. |
| **Issue** | [vlang/v#36489](https://github.com/vlang/v/issues/36489) | `transform (-gc none): &fixed_arr[0] passed to borrowing/copying helper heap-promotes entire fixed array via memdup(&__esc_N) and leaks, unlike &u8(fixed_arr)` | **Closed** (fixed by PR [vlang/v#37716](https://github.com/vlang/v/pull/37716) `996a9a7fad`, 2026-12-27) | Keeps fixed arrays on the stack for borrowed element addresses (`&arr[0]` / `&arr[i]`), eliminating `memdup(&__esc_N)` `-gc none` heap leaks (`-350 MiB` `vscode` `large` heap impact) and `ptr_view` / `&u8(arr)` scratch workarounds. |
| **Issue** | [vlang/v#36881](https://github.com/vlang/v/issues/36881) | `transform, cgen: x in arr never emits break on match and hardcodes array_get(arr, i) instead of in-range indexing (27x-83x slower)` | **Closed** (fixed by PR [vlang/v#37714](https://github.com/vlang/v/pull/37714) `47ea004efa`, 2026-12-27; cf. PR [vlang/v#36948](https://github.com/vlang/v/pull/36948)) | Adds `break` on first match and emits `node_flag_in_range_index` direct indexing in `lower_array_search`, ending **27x–83x** penalties and removing the need for manual `arr_contains_*` loops. |
| **Issue** | [vlang/v#36882](https://github.com/vlang/v/issues/36882) | `cgen: defer body is duplicated inline at every early return, inflating code size and instruction-cache footprint` | **Closed** (fixed by PR [vlang/v#37715](https://github.com/vlang/v/pull/37715) `fc606d0123`, 2026-12-27) | Shares function-level `defer` cleanup via `__v_defer_return` + return temporary across early `return`s, shrinking multi-return checker/program/LSP `.text` size and L1i footprint. |

Additional upstream improvements present through active pinned `V 0.5.3 f6e6698` (`f6e66989b943d1865bd68d0e5db27c5a57758348`):
- In `65b09660c1`: `#36384` (`12de441097`: keep fixed arrays on the stack for scalar reads through locals), `#36405` (`a3128020fe`: `v vet -u` / `-u -fix` unnecessary-`unsafe` diagnostics), `#35328` (`176a829734`: parser/checker recursion depth & cycle guards).
- Between `65b09660c1` and `f6e66989b9`: `#36645` (`603429f858`: index parent lookups once per interface boxing scan), `#36429` (`e440afbdc6`: distinguish live preallocation blocks from ordinary heap allocations), `#32935` (`e7d6f85728`: qualify Intel extension move memory widths), `#33006` (`c91adb0353`: declare fixed-array map callbacks for defaulted fields), autofree ownership improvements (`#37650`, `#37718`, `#37734`), and array-length static verification fixes (`#38170`–`#38221`).

---

## 2. Verification Evidence Recorded

### PR #35844 (`vlib/sync/stdatomic` standalone `u32`/`i32` — **MERGED**)
- Branch `feat/stdatomic-u32-i32` off `ulises-jeremias/v:master` (`532af8fcf3` / `beac048343`).
- Files: `vlib/sync/stdatomic/atomic.c.v` (+100 lines), `vlib/sync/stdatomic/atomic_test.v` (+54 lines).
- Checks: `v fmt -verify`, `v vet -W`, `v -gc none test` (TCC, **33.2 ms**), `v -cc gcc -gc none test` (**94.3 ms**), `v -race -cc clang test` (TSan, **201.5 ms**).
- **Resolution:** Merged on `2026-12-25` (`ef5a4fbb94`), present in `65b09660c1`.

### PR #35860 (`vlib/sync/stdatomic` `@[noalloc]` C contracts — **MERGED**)
- Branch `fix/stdatomic-noalloc` off `ulises-jeremias/v:master` (`e78b841521`).
- Files: `vlib/sync/stdatomic/1.declarations.c.v` (`@[noalloc]` on `C.atomic_*` and `C.cpu_relax`), `vlib/sync/stdatomic/atomic_noalloc_test.v`.
- Checks: `v fmt -verify`, `v vet -W`, `v -gc none test` (TCC, **1.6 ms**), `v -cc gcc -gc none test` (**1.4 ms**), `v -race -cc clang test` (TSan, **11.8 ms**).
- **Resolution:** Merged on `2026-12-25` (`0477361923`), present in `65b09660c1`.

### Issue #35845 (`cgen` `memdup` vs `memdup_noscan` — **CLOSED** by PR #35910)
- Verified on `vlang/v` `master` (`beac048343`): `vlib/v/transform/array.v:40` checks `!t.tc.allocation_layout(typ).has(.scanned)` for `__new_array_noscan`, while `vlib/v/gen/c/struct.v` and `stmt.v` unconditionally emit `memdup(...)` (`GC_MALLOC`) for `&T{...}` even when `T` contains zero pointers.
- Reproducer (`2,000,000` 32B `FlatNode` allocations with `500,000` live, `v -prod`, Ryzen 9 5900X):
  - `&FlatNode{...}` (`memdup`): **57 ms**
  - `memdup_noscan`: **29 ms** (**1.97x speedup**)
- **Resolution:** Closed on `2026-12-25` by merged PR [`vlang/v#35910`](https://github.com/vlang/v/pull/35910) (`22f544a57d`), present in `65b09660c1`.

### Issue #35846 (`cgen` large fixed-array struct defaults — **CLOSED** by PR #36321)
- Reproducer (`&SlabPage[Item]{}` with `items [1024]Item` where `Item` has `b u32 = 1`):
  - Emits `(SlabPage_Item){.items = {(Item){.b = 1}, ... /* 1024x */ }}` on the stack followed by `memdup(&_t1, sizeof(...))`.
- **Resolution:** Closed on `2026-12-26` by merged PR [`vlang/v#36321`](https://github.com/vlang/v/pull/36321) (`833e8f4740`, `fixed_array_default_loop_threshold = 16`), present in `65b09660c1`.

### Issue #35847 (`vlib/simd` `Mask8x*` scalar loops — **CLOSED** by PR #35911)
- Originally verified on `vlang/v` `master` (`beac048343` / `4446856`): `vlib/simd/vectors_generated.v:207-235` lowered `.all()`, `.any()`, `.count()` to scalar `for i in 0 .. 16` loops with no `_mm_movemask_epi8` / `_mm256_movemask_epi8` helper in `vlib/simd/simd.h`.
- Reproducer (`20 × 4 MiB = 80 MiB` newline scan, `v -prod`, GCC 16.2.1 on `4446856`):
  - `vlib/simd` `Mask8x16` `.any()` + `.count()`: **33 ms**
  - `u64` SWAR (`C.memcpy` 8-byte load): **5 ms** (**6.6x faster**; **19x faster** on 4-delimiter quote/escape scan in `v-microbench.md`).
- **Resolution:** Closed on `2026-12-25` by merged PR [`vlang/v#35911`](https://github.com/vlang/v/pull/35911) (`e4c91e9c22`: `simd: add bitmask() to byte masks and speed up any, all and count`), present in `d66e431e8c` and `65b09660c1`.

### Issue #35861 (`types` `@[noalloc]` false positives — **CLOSED** by PRs #36354 & #36372)
- Originally verified on `V 0.5.3` / `vlang/v` `master`:
  - `u64(idx) * 2 + 1` failed with `operator on this type cannot be proven nonallocating` because `NoAllocScan.type_name` (`checker_noalloc.v:324`) lacked an `.infix` fallback when `expr_type` was unset, yielding `Unknown`.
  - `&arr[idx]` and `&s.a` (with `s &S`) failed with `taking a local address may move storage to the heap` (`checker_noalloc.v:654`).
  - `stdatomic.compare_and_swap_u64` failed on `&current` passed to `C.atomic_compare_exchange_strong_u64` even with `@[noalloc]` on `1.declarations.c.v`.
- **Resolution:** Closed on `2026-12-26` by merged PRs [`vlang/v#36354`](https://github.com/vlang/v/pull/36354) (`b0cc4f74b2`) and [`vlang/v#36372`](https://github.com/vlang/v/pull/36372) (`381f353f75`, `atomic_borrows_expected`), present in `65b09660c1`.

### Issue #35862 (`types` `@[nocopy]` false positives — **CLOSED** by PR #36354)
- Originally verified on `V 0.5.3` / `vlang/v` `master`:
  - `table &AtomTable = unsafe { nil }` failed (`checker.v:20769` lacked `field_type_raw !is Pointer` before `type_has_declaration_attribute`, which unwraps pointers).
  - `fn [c] ()` where `c &NoCopy` failed (`checker_comptime.v:14862` lacked `capture_type !is Pointer`).
  - `Holder{ inner: make_nocopy() }` failed (`checker_tail_stmt.v:5365` rejected rvalue constructors alongside lvalue copies).
- **Resolution:** Closed on `2026-12-26` by merged PR [`vlang/v#36354`](https://github.com/vlang/v/pull/36354) (`b0cc4f74b2`), present in `65b09660c1`.

### Issue #36080 (`types` `@[noalloc]` `const` fixed-array indexing — **CLOSED** by PR #36290)
- Originally verified on `V 0.5.3` (`4446856e74`): `const tbl = ['a', 'b', 'c']!` indexed inside `@[noalloc] fn lookup(i int) string { return tbl[i] }` passed `v -check` (`0`) yet failed both `v -o repro.c` and `v -gc none -o repro.c` with `@[noalloc] lookup may allocate: lookup: indexing this type cannot be proven nonallocating`.
- Root cause: `NoAllocScan.walk_function` & `type_name` (`vlib/v/types/checker_noalloc.v:217-232, 323-331, 722-734`) never consulted `s.tc.const_types` (unlike `TypeChecker.type_from_simple_expr_id` in `vlib/v/types/checker_tail_stmt.v:20465-20483`), returning `Unknown`.
- **Resolution:** Closed on `2026-12-26` by merged PR [`vlang/v#36290`](https://github.com/vlang/v/pull/36290) (`945a67a3f7`, `noalloc_const_type`), present in `65b09660c1`.

### Issue #36081 & PR #36324 (superseding #36083) (`vlib/strings` `Builder.str_and_free()` — **CLOSED / MERGED**)
- Verified on `V 0.5.3` (`4446856e74`) with ASan + LeakSanitizer (`-gc none -cc gcc -cflags '-fsanitize=address,leak -g'`): returning `b.str()` across 1,000 `strings.new_builder(64)` helper calls leaks `95,000 B` of `strings__new_builder` backing buffers even when every returned string is freed; `init_array_data()`'s `ArrayDataHeader` prefix before `b.data` also prevents zero-copy `vstring_with_len(b.data)` transfer without invalid `free()`.
- **Resolution:** Closed on `2026-12-26` by merged PR [`vlang/v#36324`](https://github.com/vlang/v/pull/36324) (`6eefd2ba08`: `strings: copy and release a one-shot builder with str_and_free`, superseding PR `#36083`), present in `65b09660c1`.

### Issue #36134 & PR #36135 (`vlib/simd` SSE2 256/512-bit split, `@[inline]` `splat_*`, and `C.memcpy` `load_*_at` — **CLOSED / MERGED**)
- Historical repro baseline on `V 0.5.3 d66e431` (Linux x86-64, GCC 16.2.1 without `-mavx2`, Clang 23.1.7):
  - `count_u8x32_eq` (`simd.load_u8x32_at` + `v.eq(splat).bitmask()`) took **46.45 ms** (`gcc -O3`) / **50.82 ms** (`gcc -prod`) vs **4.03 ms** / **3.86 ms** for `2 × U8x16` (**11.5x–13.2x slower**) because `objdump -d` showed GCC scalarizing `v_simd_eq_u8` (`n == 32`) into 32 byte-by-byte `cmp %bl, ...; sete %dl; neg %edx; mov %dl, (%rsp)` instructions. (`clang -O3` was `4.08 ms`.)
  - `splat_*` / `from_array_*` / `load_*` / `load_*_at` lacked `@[inline]` (`gen.vsh:188, 315`), and `load_*_at` / `load_*_part` ran a byte copy loop (`5.98–6.02 ms`).
- Branch `perf/simd-sse2-split-inline-load` off `ulises-jeremias/v:master` (`0cd551bf`) updates `vlib/simd/gen.vsh` and regenerates `simd.h` and `vectors_generated.v`: splits 256-bit `v_simd_*` ops into 2×128-bit when `defined(V_SIMD_HAS_SSE2) && !defined(__AVX2__)` (and 512-bit into 4×128-bit on SSE2 or 2×256-bit on AVX2-without-AVX512F), marks `splat_*`/`from_array_*`/`load_*`/`load_*_at` `@[inline]`, and copies validated spans via `C.memcpy` on `$if @BACKEND == 'c'`.
- Checks on PR #36135: `v -gc none fmt -verify` (clean), TCC `-gc none test` (`simd_panic_test.v`, `simd_test.v`, `vectors_generated_test.v`: **3 passed, 3 total**, `5844 ms`), GCC `-gc none test` (**3 passed, 3 total**, `7574 ms`), Clang `-gc none test` (**3 passed, 3 total**, `3730 ms`), GCC `-cflags '-mavx2'` & `-cflags '-DV_SIMD_FORCE_SCALAR'` (`simd_test.v`: both passed), and `gcc -O3` repro dropped **46.45 ms -> 5.69 ms** (**8.2x speedup**).
- **Resolution:** Merged / closed on `2026-12-26` (`3b31983200`), present in `65b09660c1`.

### Issue #36489 (`transform` `-gc none` `&fixed_arr[0]` heap promotion & leak — **CLOSED** by PR #37716)
- Originally verified on `V 0.5.3 65b0966` (`65b09660c11fd782c1ba6e54e014bfc0c4be1c0f`, Linux x86-64).
- **Root causes in `vlib/v/transform/`:**
  1. `escape_storage_borrow_ident` (`vlib/v/transform/return_storage_borrow.v:69-71`) gated `storage_borrow.borrows(i)` unwrapping (`transform.v:12595-12608`, `call_provenance_borrow.v:818-837`) on `node.kind == .ident`, rejecting `&sbuf[0]` (`.index`) and promoting the entire `32 KB` stack buffer to `memdup(&__esc_0, ...)`.
  2. `call_provenance_non_retaining_c_fns` (`vlib/v/transform/call_provenance_borrow.v:104`) only listed `['memset', 'memcmp', 'strlen', 'strcmp', 'strncmp']`, omitting `vmemcpy`, `C.memcpy`, `C.memmove`, and `tos_clone` so copy-decoding helpers (e.g., `decode_vmemcpy(p &u8, n int) string`) could not prove `p` was non-retaining.
  3. `takes_storage_address` (`vlib/v/transform/transform.v:9600-9606`) matched `.prefix(.amp)` (`&sbuf[0]`) and `.pointer_array` casts (`&[]T(...)`), while `p := unsafe { &u8(sbuf) }` stayed on the stack (`u8 sbuf[32768];`, zero `memdup` calls).
- **Empirical evidence & Kestrel impact:**
  - LeakSanitizer (`v -gc none -cc gcc -cflags '-fsanitize=address,leak -g'`, 100 calls each): `bad_borrow` and `bad_decode` (`&sbuf[0]`) each leaked `3,276,800` bytes (`3.27 MB`, `Direct leak of 3276800 byte(s) in 100 object(s)` in `memdup`), whereas `good_decode` (`&u8(sbuf)`) leaked **0 bytes**.
  - Microbenchmark (`v -prod -gc none`, 10,000 iterations): `good_decode` **2.39 ms** vs `bad_decode` **122.95 ms** (**51.4x slower**) and `bad_borrow` **117.41 ms** (**49.1x slower**).
  - Kestrel `vscode` `large` heap impact: eliminating `&fixed_arr[0]` heap promotion in hot scratch-buffer paths saved ~**350 MiB** RSS under `-gc none`.
- **Resolution:** Closed on `2026-12-27` (`2026-12-27T21:20:23Z`) by merged PR [`vlang/v#37716`](https://github.com/vlang/v/pull/37716) (`996a9a7fad3c3c8bb8e066a2035df7e5dceae816`: `transform: keep fixed arrays on the stack for borrowed element addresses`), present in `f6e66989b9`.

### Issue #36881 (`transform, cgen` `x in arr` `array_get` & missing `break` — **CLOSED** by PR #37714)
- Originally verified on `V 0.5.3 65b0966` (`65b09660c1`): `lower_array_search` (`vlib/v/transform/expr.v:2816-2910`) lowered `x in arr` (and `.contains()`, `.index()`, `.last_index()`) on dynamic `[]T` using `t.array_get_value(...)` (emitting `*(T*)(array_get(arr, __Ci_1))` and passing the `Array` header by value even with `-no-bounds-checking -prod` + `@[direct_array_access]`) and omitted `break` inside `then_block`.
- Reproducer (`1,000,000` calls, `1,024`-element `[]u32`, matching indices `0..7`, Linux x86-64):
  - Clang `-no-bounds-checking -gc none -prod`: `in_expr = 233.94 ms` vs `manual = 2.81 ms` (**83.3x slower**)
  - GCC `-gc none -prod`: `in_expr = 60.97 ms` vs `manual = 2.24 ms` (**27.2x slower**)
- **Resolution:** Closed on `2026-12-27` (`2026-12-27T21:19:32Z`) by merged PR [`vlang/v#37714`](https://github.com/vlang/v/pull/37714) (`47ea004efa8aa3c025d909dc398563e02d3dd94a`: `transform: stop array searches at the first match and index in range`; cf. PR [`vlang/v#36948`](https://github.com/vlang/v/pull/36948)), present in `f6e66989b9`.

### Issue #36882 (`cgen` duplicated `defer` cleanup across early `return`s — **CLOSED** by PR #37715)
- Originally verified on `V 0.5.3 65b0966` (`65b09660c1`): `gen_defers_range` (`vlib/v/gen/c/stmt.v`) duplicated the full `defer { ... }` body inline before every `return` statement in multi-branch functions (e.g., Kestrel's `try_resolve_signature` in `src/checker/inference.v` expanded to **28,586 bytes / 6,138 x86-64 instructions** with **68 compiled `array__free` call sites**).
- **Resolution:** Closed on `2026-12-27` (`2026-12-27T21:20:02Z`) by merged PR [`vlang/v#37715`](https://github.com/vlang/v/pull/37715) (`fc606d0123e80a01663a8b41921413a67edc92e8`: `cgen: share function-level defer cleanup across early returns`), present in `f6e66989b9`.
