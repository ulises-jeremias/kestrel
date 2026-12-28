# Exhaustive `vlang/v` & `vlib/` Capability, Verification, and Performance Audit

> **Audited Checkouts (Historical Baseline & Toolchain Upgrades):**
> - Historical baseline toolchain: `/home/ulisesjcf/Projects/github.com/vlang/v` (`V 0.5.3`, commit `4446856e74ef128041009d756a0edbf8967a7130`, 2026-12-12)
> - Historical upstream `vlang/v` `master` snapshot at initial audit: `beac04834305ccdbdc1601a8a46b300d34fa4901` (2026-12-23, shallow clone including `#35653`)
> - Intermediate toolchain (upgraded 2026-12-25 via `v -prod self`): `V 0.5.3 d66e431` (`d66e431e8cfb3037ab2d6b23dd2712a0fb7ca130`), which includes merged PR [`vlang/v#35911`](https://github.com/vlang/v/pull/35911) (`e4c91e9c22`: `Mask8x*.bitmask()` and SSE2/NEON `any`/`all`/`count`), closing Issue `#35847`.
> - Intermediate toolchain (upgraded 2026-12-26 via `v -prod self`): `V 0.5.3 65b0966` (`65b09660c11fd782c1ba6e54e014bfc0c4be1c0f`), incorporating `93c1c9df6b+` and the initial 8/8 closed `vlang/v` issues + PRs (`#35844`, `#35860`, `#35910`, `#35911`, `#36135`, `#36290`, `#36321`, `#36324`, `#36354`, `#36372`, `#36384`, `#36405`, `#35328`).
> - **Active toolchain (upgraded 2026-12-28 via `v -prod self`):** `V 0.5.3 f6e6698` (`f6e66989b943d1865bd68d0e5db27c5a57758348`), incorporating all **11/11** landed `vlang/v` contributions including `#37714` (`#36881`), `#37715` (`#36882`), and `#37716` (`#36489`).
> - Policy: Kestrel remains 100% stock-V compatible (`vlib/` findings are adopted or cleanly worked around in `src/`, while compiler improvements are reported upstream in `docs/research/v-upstream-contributions.md`).

---

## 1. Compiler Self-Hosting & Build Speed (`v -prod self`, `vself.v`)

Inspected `cmd/tools/vself.v`, `vself_speed.md`, `Makefile`, and `GNUmakefile`:

- **How `v self` builds V:**
  - `v self` delegates to `cmd/tools/vself.v` and compiles `cmd/v` with `-gc none -prealloc -nocache` by default (dropping unused backends unless `-all-backends` is passed).
  - `v -prod self` adds `-no-memory-limit` and production C optimizations (`-O3 -flto -fwrapv`).
  - `v -cc clang -prod -pgo self` (verified in `cmd/tools/vself.v:130-145`) runs an automated Clang PGO training + `llvm-profdata` rebuild of V itself.
  - Standalone V3 self-host benchmark command (`vself_speed.md:11`):
    ```sh
    cd vlib/v && ../../v -gc none -prealloc -prod -o v3 v.v
    ```
- **Recommendation for Kestrel developer velocity:**
  - The local `/home/ulisesjcf/Projects/github.com/vlang/v/v` binary is `43 MB` (non-`-prod`). Rebuilding V itself via `v -prod self` (outside active benchmark/worker windows) cuts Kestrel's own compile-edit-test time without changing generated C semantics.

---

## 2. `vlib/` Module Capability Matrix

All 65+ top-level directories in `vlib/` were scanned and key performance/systems modules audited directly from source:

| `vlib/` Module | Key Source | Capability & Measured Behavior | Decision | Kestrel Notes |
|---|---|---|---|---|
| `sync.stdatomic` | `atomic.c.v`, `1.declarations.c.v` | `load_u64`/`store_u64`/`add_u64`/`sub_u64`/`fetch_add_u64`/`compare_and_swap_u64` (`seq_cst`), `AtomicVal[T]`, `C.atomic_*_u32` (no standalone `u32` fns until PR #35844), `C.memory_order_relaxed/acquire/release` | **ADOPT (`u64`) / CUSTOM (`u32` until PR merges)** | Use raw `[]u64` + `stdatomic.*_u64` (`7.13 -> 1.48 ms` on 12t). Avoid `@[heap] AtomicVal[T]` arrays (`v-microbench.md` §3). |
| `sync` | `pool/`, `once_lock.v`, `taskgroup.c.v`, `channels.c.v`, `waitgroup*.v` | `WaitGroup`, `Mutex`, `RwMutex`, `Semaphore`, `OnceLock[T]`, `LazyLock[T]`, `TaskGroup[T]` | **ADOPT (`WaitGroup`, `Mutex`, `RwMutex`)** | Avoid `sync.PoolProcessor` in tight checker loops (`[]voidptr` per-item allocs); prefer atomic `fetch_add` work-stealing index over `[]u32`. |
| `arena` | `arena.c.v`, `lifetime.c.v` | Scoped thread-local bump allocator hooking `v_malloc`; works with `-gc none` & Boehm | **SKIP (for hot AST/Type)** | `arena.push()` enables `g_arena_hooks_ready` check on every V allocation (`allocation.c.v`). Kestrel `NoscanSlab[T]` + `BumpArena` on unmanaged `C.calloc` is faster & lock-free. |
| `builtin` (`prealloc`) | `prealloc.c.v` | `-prealloc` 16 MiB thread-local bump chunks + `prealloc_scope_begin()` / `prealloc_scope_leave()` / `prealloc_scope_free_after()` (`-gc none` only) | **EXPERIMENT** | Used by V itself (`vself_speed.md`) for disposable per-stage scopes under `-gc none`. Viable for Kestrel CLI once temporary checker `[]T`/`map` churn is eliminated. |
| `builtin` (`gcboehm`) | `builtin_d_gcboehm.c.v` | `THREAD_LOCAL_ALLOC=1` default; `-d gc_parallel_mark` (`PARALLEL_MARK=1`, max 15 markers); `GC_FREE_SPACE_DIVISOR`, `GC_MARKERS`, `GC_MAXIMUM_HEAP_SIZE` | **ADOPT (`-d gc_parallel_mark` + `DIVISOR=1` interim)** | Cuts `excalidraw` STW peak mark `99.3 ms -> 42.2 ms` (`PERF_PROFILE.md`). Target `-gc none` for CLI batch once `PERF_PROFILE.md` #1–#5 land. |
| `math.bits` | `bits.v`, `bits.amd64.v`, `bits.c.v` | `trailing_zeros_64`, `leading_zeros_64`, `ones_count_64`, `reverse_bytes_*`, `mul_64` | **ADOPT** | Essential for `u64` SWAR bitmask extraction (`trailing_zeros_64`) and hash mixing. |
| `simd` | `gen.vsh`, `simd.h`, `vectors_generated.v` | Fixed vectors `U8x16`/`U8x32`/`U8x64` (`__attribute__((vector_size))`), but `Mask8x*` `.any()`/`.all()`/`.count()` are scalar V loops & `load_u8x16_at` emits 616B frame spills | **CUSTOM_FASTER (`u64` SWAR)** | `u64` SWAR + `C.memcpy` is **6.6x–19x faster** than `vlib/simd` on x86-64 (`repro_simd_mask.v`, Issue #35847). Re-evaluate if PR fixes `movemask`. |
| `hash` | `wyhash.v`, `crc32/`, `fnv1a/` | Bit-identical pure-V Wyhash v4 (`sum64`, `sum64_string`, `wyhash64_c`) | **ADOPT (cold/general) / CUSTOM (inlined)** | In hot `FlatMapU32`/`Atom`, inline integer mix (`fx`/`wyhash64`) avoids function-call overhead. |
| `strings` | `builder.c.v`, `text_ops.v` | `strings.Builder` (`noslices`, `write_ptr`, `write_decimal`, `write_u_decimal`, `reuse_as_plain_u8_array`) | **ADOPT** | Use `write_decimal`/`write_u_decimal` in diagnostic/emit formatting to avoid temp string interpolation allocs! |
| `strconv` | `ftoa.c.v`, `atof.c.v`, `vprintf.c.v` | JS-compatible float/int parsing & formatting | **ADOPT / VERIFY** | Verify exact JS `Number.toString()` edge cases (Schubfach/Ryu) against TS7 emit tests. |
| `arrays` | `arrays.v`, `bisect.v`, `parallel/`, `stable_sort.v` | `bisect_left`/`bisect_right` (binary search), `merge`, `arrays.parallel` | **ADOPT (`bisect_left/right`)** | Great for `LineMap` offset->line lookup (`bisect_right - 1`). |
| `datatypes` | `set.v`, `ringbuffer.v`, `lockfree/` | `datatypes.Set[T]` wraps V `map[T]u8` (GC-scanned); `lockfree.RingBuffer[T]` (DPDK-style cache-padded SPSC/MPMC) | **SKIP (`Set`) / OPTIONAL (`RingBuffer`)** | `FlatMapU32` is ~3x faster and noscan vs `map`-backed `Set[T]`. |
| `bitfield` | `bitfield.v` | Dynamic `[]u32` bitset (`BitField`) | **CUSTOM_FASTER** | Inline `[N]u64` / slab bitsets avoid `[]u32` heap header & bounds checks. |
| `maps` | `maps.v` | Functional helpers (`filter`, `merge`, `to_array`) allocating new `map[K]V` | **SKIP (hot paths)** | Allocates GC-scanned `DenseArray` maps; never use in checker/binder hot paths. |
| `intern` | `intern.v` | Single-threaded `map[string]string` wrapper | **CUSTOM_FASTER** | Kestrel `AtomTable` (`u32` `AtomId` + per-thread `NameCache`) is lock-free & cache-dense. |
| `os` & `os.notify` | `os/mmap.v`, `os/notify/backend_linux.c.v` | `os.mmap_open` (zero-copy `read_only` file mapping), `os.notify` (`epoll` on Linux) | **ADOPT (`mmap` / `epoll` for `--watch`/large libs)** | `os.Mmap` enables zero-copy reads for `LibSnapshot` `.klib` blobs. |
| `compress.gzip` / `zlib` / `zstd` | `compress/gzip/gzip.v`, `compress/zstd/` | Pure-V inflate/gzip (`lib/loc/*.json.gz`) and `zstd` | **ADOPT** | Use `compress.gzip.decompress` for TS7 localized diagnostic `.json.gz` files. |
| `json` / `x.json2` | `vlib/json/`, `vlib/x/json2/` | `json` (cJSON C wrapper) vs `x.json2` (pure V) | **CUSTOM / `x.json2`** | Kestrel's own TS-spec JSON parser (`src/parser` / `src/module`) preserves exact TS `tsconfig.json` / JSONC error positions & comments; `x.json2` useful for LSP/tools. |

---

## 3. V `0.5.3` Verification & Static Safety Features (Source-Verified)

Inspected `vlib/v/types/checker.v`, `vlib/v/types/checker_ffi_lifetime.v`, `vlib/v/help/verify.txt`, `vlib/v/help/build/build.txt`, `doc/noalloc.md`, `doc/ffi_lifetime.md`, `doc/custom_attributes.md`, `doc/vrace.md`:

### 3.1 Compile-Time Attributes & Contracts Available Today

| Feature / Attribute | Behavior in V `0.5.3` | Recommended Kestrel Usage |
|---|---|---|
| **`@[noalloc]` & `@[noalloc: strict]`** | Statically verifies at compile/`-check` time that the function and **all transitive callees** do not allocate (`[]T`, `map`, string interp/concat, interface/sumtype boxing, escaping locals, closures). `noalloc` allows `mut out << x` buffer reuse; `noalloc: strict` forbids even buffer growth. | **HIGH PRIORITY:** Annotate hot leaf helpers in `src/mem`, `src/scanner`, `src/ast`, `src/checker/flow.v`, `src/checker/relater.v` (`check_type_related_to` fast-paths) so regressions fail at compile time! |
| **`-warn-about-allocs`** | Compiler flag that warns on **every** hidden or explicit heap allocation (`&Struct{}`, implicit interface boxing, fixed-array/string slicing, escaping locals, string interpolation, array init). Suppress intentional frees via `@[freed]`. | **HIGH PRIORITY:** Run `v -warn-about-allocs -check src/` in diagnostic sweeps to audit and eliminate remaining checker allocation sites. |
| **`@[nocopy]`** | Compile error on accidental by-value copy of large structs (assignments, returns, captures, fields). | **ADOPT:** Tag `Checker`, `TypeStore`, `AstTree`, `BumpArena`, `NoscanSlab`, `FlatMapU32`, `FlatMapU64`, `Program`, `ProgramEnv`, `AtomTable`. |
| **`@[must_use]`** | Diagnostic if a function's return value is silently discarded. | **ADOPT:** Tag arena/allocator handle creators, `CancelToken` checks, and builder `ensure_cap` helpers. |
| **`@[nonnull: 'p']`, `@[len_of: 'buf=n']`, `@[noescape: 'p']`, `@[returns_owned: 'fn']`, `@[returns_borrowed]`** | Validates FFI & V pointer contracts statically at call sites (`nil`/`none`/unchecked optionals rejected for `nonnull`). | **ADOPT:** Annotate `src/mem/arena.v` (`alloc_noscan_*`, `free_noscan`, `C.memcpy`, `C.calloc`, `C.free`) for static null-safety. |
| **`@[noinit]`** | Forbids `MyStruct{}` default construction outside the owning module. | **ADOPT:** Protect `TypeStore`, `SharedHandleSet`, `SharedPairMap`, `NoscanSlab`, `AstTree`. |
| **`@[flag]`** | Type-safe bitflag enums with `.has()`, `.set()`, `.clear()`. | **ADOPT:** Already used across `SyntaxKind`/`NodeFlags`/`TypeFlags`; audit all remaining raw bitmasks. |
| **`@[params]`** | Keyword-optional config structs without boilerplate constructors. | **ADOPT:** Configuration structs (`ParseOptions`, `CheckerOptions`, `EmitOptions`). |
| **`v verify` (`requires` / `ensures`)** | SMT-backed (`z3`/`cvc5`) contract checker for pure scalar/immutable-array/fixed-array bounds & overflow proofs (`doc/formal_verification.md`). | **SELECTIVE:** Suitable for pure bit-packing / `LineMap` / SWAR mask helper functions (does not affect normal build speed; requires `z3` in CI if enabled). |
| **Strict CLI Checks** | `-W` (warnings as errors), `-N` (notices as errors), `-Wimpure-v` (`C.` only in `.c.v`), `-Wfatal-errors`, `-check`, `-strict` / `-cstrict`, `v vet -W -I -r`, `v fmt -verify`, `v missdoc --verify` (or `--diff`). | **ADOPT IN CI:** Enforce `v fmt -verify`, `v vet -W`, and `v -W -check src/` in `.github/workflows/ci.yml` (`-N` and `-Wimpure-v` after `src/mem` `.c.v` split). |
| **Dynamic & Race Sanitizers** | `-race` (ThreadSanitizer via Clang), `-d vrace` (experimental V-native race foundation), `-d prealloc_no_recycle` (unmaps freed `-prealloc` blocks immediately to catch UAF), `-gc boehm_leak`, `-cflags -fsanitize=leak/address`. | **ADOPT:** Keep `v -race -cc clang test` in CI + run `-d prealloc_no_recycle` if `-prealloc` is enabled. |

---

## 4. Performance Attributes & Compiler / Linker / GC Flags

Verified against `vlib/v/pref/pref.v`, `vlib/v/driver/driver.v`, `vlib/v/gen/c/cleanc.v`, `vlib/v/types/checker.v`:

### 4.1 Codegen & Hint Attributes

- **`@[direct_array_access]`**: Disables per-index bounds checks inside annotated functions even in non-`-no-bounds-checking` builds (can be overridden for testing via `-force-bounds-checking`). Already used in `scanner`/`mem`; extend to `ast`, `checker/type_store.v`, `checker/flow.v`, `checker/relater.v` where bounds are proven.
- **`@[inline]` / `@[noinline]`**: Use `@[inline]` on 1–5 line hot getters (`AstTree` readers, `TypeStore.get_type`, `FlatMap` probes) and `@[noinline]` on cold error/diagnostic reporting paths so hot loops stay in L1i cache and registers.
- **`_likely_(cond)` / `_unlikely_(cond)`**: Built-in branch prediction intrinsics lowering to `__builtin_expect` (verified in `vlib/v/checker/tests/likely_unlikely_if_conditions.vv`). **Note:** `@[likely]` / `@[unlikely]` are NOT valid V attributes — use `_likely_()` / `_unlikely_()` expressions!
- **`@[ignore_overflow]`**: Marks intentional unsigned/signed wraparound (e.g., Wyhash/FXHash mixing, SWAR `x - 0x0101...`).
- **`@[aligned: 64]`**: Cache-line aligns hot per-worker or shared-shard header structs to prevent false sharing across cores.
- **`@[packed]`**: Eliminates struct tail/internal padding on dense wire/snapshot records when alignment permits.
- **`@[soa]`**: Built-in Struct-of-Arrays companion lowering (`vlib/v/gen/c/struct.v:8005`); worth benchmarking for fixed-length homogenous collections vs manual `NoscanSlab`.

### 4.2 Build, Optimization, and GC Flags

| Mode | Recommended Flags | Notes from `vlib/v/driver/driver.v` & `PERF_PROFILE.md` |
|---|---|---|
| **Dev / Debug Tests** | `v -cc gcc test src/` | Fast compile; keeps bounds checks and Boehm GC. |
| **Concurrency Audit** | `v -race -cc clang test src/mem src/checker src/program` | Clang TSan catches struct value races that GCC misses (`v help build-c`). |
| **Interim Prod (Boehm)** | `v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -d gc_parallel_mark` (+ `GC_FREE_SPACE_DIVISOR=1`) | Parallel Boehm marking halves STW pauses (`99 ms -> 42 ms`); ThinLTO + `-O3` matches or beats GCC on Clang (`PERF_PROFILE.md` §2). |
| **Prod + `-no-bounds-checking`** | Add `-d no_bounds_checking` (only after differential + fuzzing pass!) | Upstream `#35653` (2026-12-23) also lowers typed array element reads directly under `-d no_bounds_checking`. |
| **Target Prod (`-gc none`)** | `v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -gc none` (or `-prealloc` with stage scopes) | Saves **~41% wall time** on `excalidraw` (`PERF_PROFILE.md` §1) once temporary `[]T`/`map` allocations in `src/checker` & `src/module` are eliminated and LeakSanitizer passes cleanly. |
| **Release PGO + LTO** | Clang two-step PGO (`-fprofile-generate` on held-out projects -> `llvm-profdata merge` -> `-fprofile-use`) + ThinLTO (`-flto=thin`) | Matches `ts-rust`/`ts-rattle` PGO methodology without violating stock-V compatibility. |

---

## 5. Prioritized Static Verification Action List (`src/` & CI)

1. **Apply `@[noalloc]` / `@[noalloc: strict]` + `-warn-about-allocs` audit (`src/checker`, `src/mem`, `src/scanner`, `src/ast`):**
   - Run `v -warn-about-allocs -check src/` to list every hidden heap allocation in `src/checker/`.
   - Annotate `flow.v` fast paths, `relater.v` identity/primitive checks, `type_store.v` `get_*` getters, and `ast` readers with `@[noalloc]` so zero-alloc invariants cannot regress.
2. **Add `@[nocopy]` & FFI lifetime contracts (`@[nonnull]`, `@[len_of]`):**
   - Tag `Checker`, `TypeStore`, `AstTree`, `NoscanSlab`, `FlatMapU32`, `FlatMapU64`, `BumpArena` with `@[nocopy]`.
   - Annotate `src/mem/arena.v` unmanaged C-heap functions with `@[nonnull]` / `@[noescape]` contracts.
3. **Adopt `_likely_()` / `_unlikely_()`, `@[noinline]`, and `@[aligned: 64]`:**
   - Guard hot fast paths (`_likely_(id < s.len)`, `_unlikely_(c.stopped)`) and mark cold diagnostic builders `@[noinline]`.
   - Align per-shard atomic roots and worker counters (`@[aligned: 64]`) to eliminate false sharing in `--fast` 12c/24c runs.
4. **Replace any remaining `vlib/simd` or `strings` allocs:**
   - Ensure all byte scanning uses `C.memcpy` + `u64` SWAR + `math.bits.trailing_zeros_64` (never `vlib/simd` `Mask8x*` until upstream Issue #35847 lands).
   - Use `strings.Builder` `write_decimal` / `write_u_decimal` in diagnostic/emit formatting instead of `'...${val}'` (also eliminates `-gc none` interpolation leaks).
5. **Upgrade `.github/workflows/ci.yml`:**
   - Add `v fmt -verify src/ tests/`, `v vet -W src/`, and `v -W -check src/` gates alongside unit & `-race` tests.
6. **Switch CLI production builds to `-gc none` (or `-gc none -prealloc`) after `PERF_PROFILE.md` #1–#5 land:**
   - Re-verify with `clang -fsanitize=leak` on multi-file CLI runs and multi-edit `--lsp`/`--watch` sessions before locking `-gc none` as the production release default.
