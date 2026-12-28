# Upstream Architectural Classification (`upstream-classification.md`)

> Grounded audit of pinned upstream repositories and design choices for **Kestrel** (Pure V `0.5.3`).
> Every decision follows Kestrel's pure-V engineering rules: genuine V implementation, zero runtime delegation, zero handwritten C/C++/Rust/asm performance cores.

## Pinned Upstream Revisions

| Repository | Branch / Tag | Exact Commit SHA | Inspected Scope |
|---|---|---|---|
| `pingdotgg/ts-rattle` | `main` | `7816fdbcce30d89ebb68157f62fccedd50874434` | `crates/goport_cell`, `crates/goport_core`, `native/`, `docs/`, `bench/` |
| `pingdotgg/ts-rattle` | `origin/rusty-rattle` | `8b3c3541572c84c2cc52c5ad210a009c75c7e3d9` | Rust-dialect port baseline |
| `pingdotgg/ts-rust` | `main` (PR #215, `v0.9.0`) | `d1892731fa08bec8d5d3c3dbee8dd8a047e5b5ec` | `crates/ts_goport` |
| `microsoft/typescript-go` | `main` | `89d5d5b2849a0db0957065889ca58536fa6d2e4a` | `internal/` (AST, scanner, parser, binder, checker, compiler, ls, lsp) |
| `microsoft/TypeScript` | `7.2.0-dev.20261208.1` | `37bcb0e907ba5311a7f012e9d105a3fbe6da7922` | `lib/lib*.d.ts`, `lib/loc/*.json.gz` (via `ts-rattle/lib`) |
| `oxc-project/tsrs` | `main` | `514f4ae347549e8a59c9e21fc9120dae6ee866bd` | `crates/tsrs_*` (arena/SoA AST, adaptive checker pool, `--fast`) |
| `oven-sh/bun` | `1.5.0` (target competitor) | Published CLI (`bun check`) | All-core checking behavior & CLI compatibility |
| `vlang/v` | `master` (`0.5.3`+) | `f6e66989b943d1865bd68d0e5db27c5a57758348` | `vlib/sync/stdatomic` (`#35844`, `#35860`), `vlib/simd` (`#35911`, `#36135`), `vlib/strings` (`#36324`), `@[noalloc]`/`@[nocopy]` (`#36290`, `#36354`, `#36372`), `vlib/arena`, transform/cgen (`#35910`, `#36321`, `#36384`, `#37714`, `#37715`, `#37716`) |

---

## Classification Table

| Subsystem / Choice | Upstream Source(s) | Decision | Rationale & Kestrel Pure-V Implementation |
|---|---|---|---|
| **32-bit dense handles (`u32`)** (`NodeId`, `SymbolId`, `TypeId`, `SignatureId`, `FlowId`, `AtomId`, `FileId`) | `ts-rattle` (`goport_cell/src/ids.rt`, `heap.rt`), `tsrs` (`tsrs_ast/src/ids.rs`) | **KEEP** | Halves link size vs 64-bit pointers, eliminates GC pointer scanning inside hot tables, enables `0 = nil` / `1 = empty` sentinels, and keeps AST/symbol/type graphs relocatable. Implemented in V as `pub type NodeId = u32` etc. indexing dense slab arrays. |
| **Class/slot compact AST layout** (24B header + `u32` slots + `NodeBits`) | `ts-rattle` (`goport_core/src/ast/node.rt`, `ast_generated.rt`), `typescript-go` (`internal/ast`) | **KEEP** | Beats fat tagged enums / V sum types in cache density and avoids heap indirection per node. Generated offline in V via `tools/gen_ast.v` into `src/ast/ast_tables.v`. |
| **AST immutability + `EmitContext` factory** | `typescript-go` (`internal/printer`, `internal/transformers`), `ts-rattle` (`goport_emit`) | **KEEP** | Parsed+bound `SourceFileData` arenas remain strictly immutable across `--build`, `--watch`, and `--lsp` snapshots; `src/emit` allocates synthetic/transformed nodes in a transient per-emit `BumpArena`. |
| **`FIRST[256]` dispatch + per-thread `NameCache`** (4096 short + 2048 long slots) | `ts-rattle` (`goport_core/src/frontend/scanner/`, `goport_cell/src/atom.rt`) | **KEEP** | Avoids global atom table synchronization for 95%+ of identifier/keyword scans while keeping deterministic `AtomId` interning. |
| **Fast byte scanning (`bytesearch` SIMD vs SWAR)** | `ts-rattle` (`crates/support/bytesearch`), `vlib/simd` (`#35911`) | **ADAPT** | Initial microbenchmarks adopted `u64` SWAR while `#35847` was open; after `vlang/v#35911` (`e4c91e9c22`) landed `Mask8x*.bitmask()` + SSE2/NEON `any`/`all`/`count`, Kestrel adopts hybrid `u64` SWAR + `vlib/simd` (`U8x16`/`U8x32` + `bitmask()`), gated on `bench/micro/` & `objdump` without handwritten C intrinsics. |
| **64-shard lock-free `HandleSet` / `PairMap`** | `ts-rattle` (`goport_cell/src/shared.rt`) | **ADAPT** | Validated in `bench/micro/atomics` comparing `sync.stdatomic` `u64` CAS (`seq_cst` packed 64-bit `(hash<<32 | id)` slots) vs `AtomicVal[u64]` vs 64-shard `sync.Mutex`. |
| **Specialized open-addressing `FlatMapU32`** | `ts-rattle` (`goport_cell/src/map.rt`, `hashbrown` replacement), `tsrs` | **KEEP** | Avoids V `map[K]V` overhead in hot symbol/type tables; linear-probing power-of-2 flat array validated in `bench/micro/gc_arena`. |
| **`--fast` shared-store work stealing + `SharedRules` + `FilePart` splitting** | `ts-rattle` (`program/fast_check.rt`, `checker/shared_rules.rt`), `tsrs` (`--fast`) | **KEEP** | Enables near-linear scaling across all cores while detecting order-sensitive diagnostics and re-checking affected files cleanly for exact parity with 4-checker default mode. |
| **Pre-parsed & pre-bound `lib.*.d.ts` snapshot** | `ts-rattle` (`library.rt`, `docs/library-files.md`) | **ADAPT** | Relocatable handle-based binary snapshot (`$embed_file` or `.klib` verified by content hash) mapped into `src/mem` arenas; falls back cleanly to parse+bind when hashes or options differ. |
| **THP guard (`prctl` / heap layout)** | `ts-rattle` (`goport_cell/src/thp.rt`) | **ADAPT** | Pure V `C.prctl` / chunk-size tuning evaluated on large VS Code / Sentry heaps. |
| **Fixed-address 32 GiB `mmap` + `NIL_BYTES` `SIGSEGV` handler** | `ts-rattle` (`goport_cell/src/heap.rt`) | **REPLACE** | Unportable, incompatible with `-race` / TSan, and relies on signal hacks. Replace with pure-V chunked `BumpArena` / `SlabPool` indexed by `u32` handles with explicit bounds/nil checks on handle `0`. |
| **`native/kernel.c` `setjmp`/`longjmp` panic unwinding** | `ts-rattle` (`native/kernel.c`, `goport_cell/src/unwind.rt`) | **ELIMINATE** | Violates pure-V integrity and risks leaked locks/counters. Replace with cooperative `CancelToken` (`stdatomic` `u32`), V `!T` error returns (`BailoutError`), and explicit recursion depth limits. |
| **`native/sys.c` custom `posix_spawn` / `futex` / `fanotify`** | `ts-rattle` (`native/sys.c`) | **REPLACE** | Replace with pure-V `os.Process`, `sync.Mutex`/`Cond`/`Semaphore`, and V `os` / Linux `inotify` watcher bindings. |
| **Rattle `#![dialect]` & `tools/layout` binary rewriter** | `ts-rattle` (`docs/rattle-and-rust.md`, `tools/layout`) | **REPLACE** | Use stock V `0.5.3` (`-prod`, GCC/Clang, ThinLTO, PGO, `@[inline]`, `@[direct_array_access]`, `_likely_`/`_unlikely_`, hot/cold function separation). |
| **V `vlib/arena` (`arena.push()`)** | `vlang/v` (`vlib/arena`) | **ELIMINATE** | `vlib/arena` injects a global `g_arena_hooks_ready` check into all V heap allocations. Hot paths must index Kestrel's explicit `BumpArena`/`SlabPool` directly. |
| **V GC mode (`-gc none` vs `-gc boehm` vs `-d gc_parallel_mark`)** | `vlang/v` (`thirdparty/libgc`) | **EXPERIMENT** | Validated in `bench/micro/gc_arena` and multi-edit LSP/watch leak checks with LeakSanitizer/address-tracking. |
| **`exit.rt` `clone(CLONE_VM)` deferred `munmap`** | `ts-rattle` (`goport_cell/src/exit.rt`) | **EXPERIMENT** | Measure V process teardown wall time on VS Code-scale heaps; prefer fewer large arena buffers so kernel teardown is already sub-millisecond. |
| **Exact TS7 CLI, `--build` DAG, `.tsbuildinfo`, `--lsp`, `--api`** | `typescript-go` (`cmd/tsc`, `internal/execute`, `internal/ls`, `internal/api`), `TypeScript` | **KEEP** | Required for P0 differential equivalence across oracle, conformance, server, and held-out suites. |
