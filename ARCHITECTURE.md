# Kestrel Architecture

> Applies to **`v0.7.13-preview.1`** (`main @ 573a1f4`, `2027-01-01`, built on `V 0.5.3 f6e6698+`).

Kestrel is a native TypeScript 7.x compiler, incremental build system, and language server written in V. It compiles to a single executable with no Node.js or Go runtime and no delegation to `tsc`.

---

## 1. Design Principles

1. **Dense 32-bit Handles over Fat Heap Pointers:** AST nodes, symbols, types, signatures, flow nodes, interned atoms, and source files are referenced by `u32` handle indices (`0` = nil, `1` = empty/sentinel). Hot arena records contain zero V-managed heap pointers, shrinking working-set memory and avoiding GC pointer scans.
2. **Explicit Unmanaged Memory Ownership:** Performance-critical buffers and tables live in `BumpArena`, `NodeSlabPool`, `FlatMapU32`, `UnmanagedMapU32`, and sharded atomic tables (`SharedMap64`) with deterministic `.free()` / `.reset()` lifecycles. The same codebase builds cleanly under `-gc boehm -d gc_parallel_mark` (development/CI) and `-gc none -d use_jemalloc` (release).
3. **Frozen Post-Parse Inputs:** Parsed syntax trees (`ast.SourceFileData`) and standard library snapshots (`LibSnapshot`) are frozen immediately after construction. Downstream passes (`binder`, `checker`, `emit`, `lsp`) read shared immutable slabs concurrently without locking, while `emit` allocates synthetic/lowered nodes in a per-emit `EmitContext`.
4. **Lock-Free Coordination on Shared Hot Paths:** Cross-worker interning and caches (`AtomTable`, `SharedMap64`, `FastSharedPairCache`, `CancelToken`) use raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` primitives rather than coarse mutexes.
5. **Instruction-Cache (L1i) Discipline:** Large multi-branch cold paths are outlined into focused helpers to keep hot loops compact and avoid V compiler `__v_struct_eq_*` fallback helpers. At `573a1f4` under PGO + ThinLTO, `checker__fast_worker_loop` holds at **`4,867 B`** (vs `4,859 B` at `94417fe`, `4,911 B` in plain ThinLTO), `checker__Checker__resolve_sig_inferred_targs` at `6,226 B`, `checker__Checker__collect_unused_refs_in_node` at `11,844 B` (with `checker__Checker__check_unused_in_node` fused to **`0 B`**), `checker__Checker__check_unused_identifiers_in_file` at `2,002 B`, `checker__append_mapper_pairs` at `800 B`, `checker__FastSharedPairCache__insert_or_get_slow` at `364 B`, `checker__wim_build_key` at `374 B`, `checker__Checker__get_property_of_type_ex_depth` at **`1,004 B`** (`914 B` plain), `checker__Checker__resolve_symbol_with_meaning_nonshared` at `1,198 B`, and `checker__Checker__get_type_at_flow_node_walk` at `5,789 B`. Top `.text` symbols are `checker__Checker__check_function_expression` (`30,551 B`), `checker__Checker__narrow_type_by_value_equality` (`28,006 B`), and `checker__Checker__evaluate_mapped_type_worker` (`27,547 B`).

---

## 2. Compilation Pipeline & Package Layout

```mermaid
flowchart TB
    CLI["CLI & Program Orchestration\nsrc/cli, src/program, src/main.v\n--noEmit, --build, --watch, LibSnapshot"]

    subgraph Frontend["Lexing, Parsing, Binding & Module Graph"]
        direction LR
        SCAN["Scanner (src/scanner)\nFIRST[256] + SWAR/SIMD"] --> PARSE["Parser & AST (src/parser, src/ast)\n32-bit handle tables"] --> BIND["Binder (src/binder)\nSymbols + Control Flow Graph"]
        MOD["Module Resolver (src/module)\nJSONC, tsconfig, package.json"]
    end

    subgraph Backend["Type Checking, Emit & Editor Tooling"]
        direction LR
        CHECK["Type Checker (src/checker)\nWorker TypeStores, Relater, --fast"] --> EMIT["Emit & Incremental (src/emit)\nJS/JSX, .d.ts, VLQ .map, .tsbuildinfo"]
        CHECK --> LSP["LSP & Compiler API (src/lsp)\nJSON-RPC --lsp, MessagePack --api"]
    end

    subgraph Foundation["Shared Foundation"]
        direction LR
        MEM["src/mem\nBumpArena, NodeSlabPool, FlatMapU32, SharedMap64, SWAR/SIMD"]
        DIAG["src/diag\nLineMap, Diagnostic catalog, lib/loc/*.json.gz"]
        FS["src/fs\nFS interface, OsFS, OverlayFS, tspath, DirCache, Watcher"]
    end

    CLI --> SCAN
    CLI --> MOD
    BIND --> CHECK
    MOD --> CHECK
    SCAN -.-> MEM
    MOD -.-> FS
    CHECK -.-> DIAG
```

### Module Responsibilities and Dependency Layering

| Package | Key Files | Responsibilities | Internal Dependencies |
|---|---|---|---|
| `src/mem` | `arena.v`, `atom.v`, `flat_map.v`, `handles.v`, `jemalloc_conf.v`, `shared.v`, `simd_scan.v`, `swar.v` | Dense handles, C-heap slabs/arenas, flat open-addressed maps, sharded atomic tables, lock-free `AtomTable`, SWAR/SIMD scanners, `jemalloc` config | None (`vlib` stdlib only) |
| `src/diag` | `linemap.v`, `catalog.v`, `formatter.v`, `locale.v`, `types.v` | SWAR line/column mapping, 132 generated diagnostic descriptors, `lib/loc/*.json.gz` localization, terminal diagnostic rendering | `mem` |
| `src/fs` | `vfs.v`, `os_fs.v`, `overlay_fs.v`, `tspath.v`, `watcher.v` | Virtual filesystem abstraction (`FS`), OS/overlay filesystems, TypeScript path canonicalization, directory cache, file watcher | `mem`, `diag` |
| `src/ast` | `node.v`, `syntax_kind.v`, `ast_tables.v`, `factory.v`, `source_file.v`, `visitor.v` | Generated compact AST node layouts (`tools/gen_ast.v`), node arena (`AstTree`), freeze invariant, AST walker/factory | `mem`, `diag` |
| `src/scanner` | `scanner.v`, `tables.v`, `unicode.v` | Byte-dispatch + SWAR/SIMD lexical scanning for JS/TS/JSX tokens, comments, strings, templates, JSDoc | `mem`, `diag`, `ast` |
| `src/parser` | `parser.v`, `parser_expr.v`, `parser_stmt.v`, `parser_types.v`, `parser_jsdoc.v` | Recursive-descent TS, JSX, JSDoc, and JSON parser emitting directly into `AstTree` | `mem`, `diag`, `ast`, `scanner` |
| `src/binder` | `binder.v`, `bound_file.v`, `symbol.v`, `flow.v`, `nameresolver.v`, `ast_helpers.v`, `unmanaged_map.v` | Lexical/module symbol tables, merge flags, control-flow graph (`FlowNode`), bounded `pread64` diagnostic-window ring (`ErrorWindowRing`), unmanaged hash maps | `mem`, `diag`, `ast` |
| `src/module` | `jsonc.v`, `tsconfig.v`, `package_json.v`, `resolver.v`, `specifiers.v`, `options.v` | Pure-V JSONC parser, `tsconfig.json` inheritance, `package.json` `exports`/`imports` cache, TS7 module resolution | `mem`, `diag`, `fs`, `ast`, `scanner`, `parser` |
| `src/checker` | `checker.v`, `type_store.v`, `relater.v`, `inference.v`, `flow.v`, `jsx.v`, `pool.v`, `fast_check.v`, `binder_merge.v`, `emit_resolver.v` | Type construction/instantiation, structural subtype relation, generic type inference, CFA narrowing, parallel checker pool, `EmitResolver` impl | `mem`, `diag`, `fs`, `ast`, `scanner`, `parser`, `binder`, `module` |
| `src/emit` | `emitter.v`, `transformers.v`, `transform_*.v`, `printer.v`, `sourcemap.v`, `buildinfo.v`, `resolver.v`, `context.v` | Frozen-AST-safe `EmitContext`, TS/ES/JSX/module/`.d.ts` transformers, pure-V text printer, VLQ source maps, `.tsbuildinfo` | `mem`, `diag`, `fs`, `ast`, `scanner`, `parser`, `binder`, `module` |
| `src/program` | `program.v`, `lib_snapshot.v`, `build.v`, `watch.v`, `vfs_cache.v`, `jemalloc_purge.v` | Program loader, shared `LibSnapshot` (`lib/*.d.ts`), `--build` composite DAG, `--watch` loop, worker BFS parsing, shared pnpm `package.json` cache | `mem`..`emit` |
| `src/cli` | `cli.v`, `help.v`, `init.v`, `show_config.v`, `stats.v` | `tsc`-compatible argument parser, `@response` files, `--extendedDiagnostics`, `--init`, `--showConfig` | `mem`..`program` |
| `src/lsp` | `lsp_server.v`, `api_server.v`, `inproc_api.v`, `snapshot.v`, `features.v`, `handlers.v`, `callback_fs.v`, `jsonrpc.v`, `msgpack.v` | `--lsp --stdio`/`--pipe` JSON-RPC 2.0, `--api` MessagePack RPC, incremental document snapshots with bounded RSS reclamation | `mem`..`program` |

---

## 3. Core Memory & Concurrency Architecture

### Handle Model and Arena Storage (`src/mem`, `src/ast`, `src/checker`)
- **32-bit Handles (`src/mem/handles.v`):** Compiler records index into contiguous slabs rather than storing raw 64-bit GC pointers. This halves node reference width, improves cache-line density, and lets `AstTree`, `SymbolTablePool`, and `TypeStore` transfer or reclaim memory in bulk.
- **Compact 32-Byte `TypeData` & Out-of-Line 16-Byte `TypeExtra` (`src/checker/types.v`):** `TypeData` is packed into **32 bytes** with zero V-managed pointers — **2 types per 64-byte cache line with zero cache-line splits** (shrunk from 48 bytes). Infrequent `.conditional` and `.mapped` overflow fields move out-of-line into a separate **16-byte `TypeExtra`** slab indexed when `type_extra_flag` (`extra_u8` bit 3) is set.
- **Unmanaged Containers (`src/mem/arena.v`, `src/mem/flat_map.v`):** `BumpArena` and `NodeSlabPool` allocate aligned chunks from C memory, while `FlatMapU32` and `UnmanagedMapU32` implement power-of-two open-addressed hash tables with zero V-managed heap scans.
- **Lock-Free Shared Atom & Pair Caches (`src/mem/atom.v`, `src/mem/shared.v`, `src/checker/type_store.v`, `src/checker/checker_types.v`):**
  - `AtomTable` interns identifiers across worker threads using sharded lock-free probes.
  - `FastSharedPairCache` (`sync.stdatomic`) stores packed `(key, value)` slots for cross-worker indexed-access, mapped-type, union-pair, and array-mapper lookups.
  - **Deferred lazy-shell signature instantiation caching (`src/checker/checker_types.v`):** Cheap lazy signature shells skip eager `shared_sig_inst_cache` writes and promote on reuse via `promoted_sig_bits`, cutting shared cache entries by **`-98.6%`** on `excalidraw --fast` and eliminating unnecessary cold RFO traffic and overflow spills.
  - **F-bounded type-parameter publication fix (`src/checker/checker_types.v`):** Self-reentries are tracked in `resolving_declared_symbols` so F-bounded type parameters (such as `@types/node/events.d.ts`) entered at nested resolution depth are not falsely marked `cycle_tainted`, and fallback paths adopt any published winner instead of splitting representations across workers.
- **Compact `MapperData` (`16 B`), `fn_types_by_sig` (`u32`) & Cache Sizing (`src/checker/type_store.v`, `src/checker/checker.v`):** `MapperData` is packed at **16 bytes** and `fn_types_by_sig` uses **`u32`** (`FlatSlab[u32]`), paired with `seen_mask` + `view_ptr` in `append_mapper_pairs`, `.merged` prune short-circuiting, direct `bound_tps` walking, and mask-disjoint array+simple composition. `FastSharedPairCache` adds slot handoff (preserving `prefetchw`) and a 2-way LRU `16 KiB` `array_mapper_l1`; `fast_simple_mapper` allocates `524,288` slots uniformly for `size_hint > 600K`, cutting `vscode` load factor **`88.7% -> 44.3%`** (`232,438 / 524,288`), and `sig_inst` is right-sized to `32,768` / `65,536` slots (`<= 15.0%` load across all measured repos).
- **Direct Single-Threaded Symbol Cache, Zero-Copy Property Lookup & Flow Walk (`src/checker/`):** Single-threaded checking adds a direct-indexed current-file `mtag=1` symbol table and direct `rsym` dispatch (`vscode` ST `-5.63%` wall / `-8.00%` CPU / `-111.8 MiB` RSS head-to-head; `sentry` ST `-5.45%` / `-14.6 MiB`; `t3-server` ST `-3.11%` / `-22.8 MiB`). `get_property_of_type_ex_depth` eliminates `Option_PropertyInfo` triple-copies (`914 B` plain ThinLTO / `1,004 B` PGO) with its slow path outlined. Flow walking uses a single-load loop with opaque assign/call flags and tightened const-alias op filtering, shared `.d.ts` cache bounds align with hit re-insert skipping and slot reuse, and `union_cmp` raises its sorting threshold to `steps > 1`.
- **Fused Unused-Identifier Checks, `yield*` Memoization & Symbol Reuse (`src/checker/`):** `check_unused_in_node` is fused directly into `collect_unused_refs_in_node` (`0 B` standalone symbol) with memoized unused-ref lookups, bumped `res_sym` L1/L2 caches, and fixed `this`-parameter `TS6133` diagnostics. Property access unifies `mtag=1` symbol reuse and skips non-module chain probes. Sync/async `yield*` fusion and memoization free leaked iterator slices, reducing internal `rss_peak` further (`t3-server` `default` `-22.9 MiB`, `t3-web` `--fast` `-21.3 MiB`, `sentry` `default` `-18.6 MiB`).
- **Union Sorting, Widened-Array Promotion & Deferred Alias Constraints (`src/checker/`):** `union_sort_key` collision fixes, an overlaid `UnionCallMultiSlot` ring, cached atom-ified `export*` / `NonNullable`, eliminated `wim_build_key` double builds (`374 B` PGO symbol), widened-array-to-tuple contravariant promotion with fallback constraint checks (`sentry` ST `-64` errors to `6,393`, clearing all `28` `[Length]` leaks and `useLocalStorageState` `15 -> 0`; `vscode` ST `-9` to `8,183`), and all-literal deferred alias expansion maintain `trpc-server` at `0` errors across all 3 modes.
- **Zero-Frame Tail-Call Flow Entry & Property-Lookup Fast Paths (`src/checker/flow.v`, `src/checker/checker.v`):** A `132 B` zero-frame tail-call flow entry and flattened linear worker dispatch let all **`9/9`** ASan+UBSan checks (including `excalidraw --fast`/`--singleThreaded`, `t3-web`, `t3-server`, `sentry`, and `vscode`) pass on the default `8 MiB` stack. A `256`-bit `Object`/`Function` global-augment Bloom filter and inline small-record-member property scan trim hot-path stack frames and branch overhead.
- **Bounded Diagnostic-Window Ring (`src/binder/ast_helpers.v`):** Replaces the previous global 256 MiB error-file cache with a thread-local `4 × 8 KiB` `pread64` ring (`ErrorWindowRing`) for formatting diagnostics against released source text without unbounded memory growth (keeping `vscode` Peak RSS at `1,746.6 MiB` `--fast` and `1,730.6 MiB` `default`).
- **Lazy Deferred Conditional Branches & Concrete Scalar Disjointness (`src/checker/checker_types.v`):** Rooted deferred conditional types materialize true/false branches lazily via atomic `u32` helpers, cutting `t3-server --fast` wall/RSS and eliminating `-96` false errors on `excalidraw` and `-48` on `sentry`. Concrete scalar disjointness for definitely-false object conditionals inside `Exclude` keeps `trpc-server` at `0` errors across all 3 modes.
- **Slimmed JSX Metadata & Zero-Candidate Inference (`src/checker/jsx.v`):** `JsxManagedMemo` shrank from `578 KiB -> 404 KiB` with a lazy `35.5 KiB` `JsxGenericInferMemo`, packed `64 B` template slots, L1 `JsxInferPlan` zero-candidate fast path, and direct per-prop inference.
- **Batched Slab Copies & Shared Array-Mapper Dedup (`src/checker/type_store.v`):** `FlatSlab.alloc_slice_raw` uses `memcpy` for batched copies, paired with lazy `shared_array_mapper` collision deduplication and JS JSDoc `@typedef`/`@property`/`@type`/`@param`/`@returns` checking.

### Checking Modes & Parallel Execution (`src/checker/pool.v`, `src/checker/fast_check.v`, `src/checker/jsx.v`)
- **`--singleThreaded`:** Single-worker sequential checking for minimal concurrency variance.
- **Default CLI Mode:** Parallel parsing/binding plus multi-worker symbol merging and checking with exact `tsc`-compatible diagnostic ordering and work accounting.
- **`--fast`:** Parallel checker worker pool (`src/checker/pool.v`, `src/checker/fast_check.v`) using straggler-first queue weighting (`FileQueue.by_weight`) to dispatch heaviest files earlier. Each worker owns a dedicated `TypeStore` and local caches (`union`, `type_reference`, `conditional` L1 memos) backed by shared lock-free pair caches and an immutable `ProgramEnv` (`src/checker/binder_merge.v`) merged from bound files.
- **JSX Library-Managed Attributes (`src/checker/jsx.v`):** Resolves and applies `JSX.LibraryManagedAttributes` via `apply_jsx_library_managed_attributes(...)` across JSX attribute checking paths for accurate React/library prop transformation and default-prop inference.
- **`--noCheck`:** Executes config resolution, module resolution, file loading, parsing, and binding without running semantic type checking.

### Frozen-AST Emit Boundary (`src/emit/context.v`, `src/emit/resolver.v`)
- `SourceFileData` is frozen via `AstTree.freeze()` prior to checking/emit.
- Transformers (`transform_ts.v`, `transform_jsx.v`, `transform_module.v`, `transform_es.v`, `transform_dts.v`) allocate rewritten or synthesized nodes inside a per-emit `EmitContext` (`EmitNodeFactory`), attaching comments, source-map spans, and emit flags in an emit-side metadata table.
- `src/emit/resolver.v` defines the `EmitResolver` interface implemented by `src/checker/emit_resolver.v` for value-alias elision, `const enum` inlining, and inferred `.d.ts` type serialization, alongside `NoCheckerEmitResolver` for syntax-only emit paths.

---

## 4. Program Loading, Caching & Editor Serving

- **`LibSnapshot` (`src/program/lib_snapshot.v`):** Bundles and caches parsed/bound `lib/lib*.d.ts` state so repeated projects and incremental LSP rebuilds instantiate standard library declarations without re-lexing or re-parsing from scratch.
- **Sharded Filesystem & `package.json` Sharing (`src/program/vfs_cache.v`, `src/module/package_json.v`):** Combines `ShardedDirCache` directory snapshots with canonical `package.json` sharing across pnpm symlink aliases to avoid redundant syscalls and JSON parsing on monorepos.
- **Incremental LSP Snapshots (`src/lsp/snapshot.v`):** Edits update only modified `OverlayFS` buffers, invalidate affected dependents, construct a fresh immutable snapshot, and reclaim superseded type/AST state (on prior baseline `fa825af`, `0.59 ms/edit` median latency across 60 live `vscode` edits with `+19.02 MiB` total RSS growth, `0.3171 MiB/edit`, `0` failures; not re-run at `573a1f4`).
- **`jemalloc` Tuning (`src/mem/jemalloc_conf.v`, `src/cli/je_conf.h`, `src/program/jemalloc_purge.v`):** Production `-gc none` binaries link `jemalloc` with explicit `malloc_conf` and `je_malloc_conf` (`narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15`) plus compact-arena pinning (`0..7` when `narenas > 8`) to cut per-arena slab fragmentation without mid-check `MADV_DONTNEED` / `#PF` refault churn, and controlled arena purging in long-lived server processes.

---

## 5. Cross-Module Invariants

| Contract | Owner | Consumers | Enforced Invariant |
|---|---|---|---|
| Frozen AST | `src/ast`, `src/parser` | `binder`, `checker`, `emit`, `lsp` | `SourceFileData` is immutable post-parse; `emit` never mutates source `AstTree` |
| Pointer-Free Arena Records | `src/mem`, `src/ast`, `src/binder`, `src/checker` | All compiler workers | Hot slab entries hold 32-bit handles/scalars only; zero Boehm false pointers |
| Checker-Decoupled Emit | `src/emit/resolver.v` | `src/emit`, `src/checker`, `src/program` | `NoCheckerEmitResolver` supports syntax-only emit without instantiating `Checker` |
| Diagnostics & Exit Codes | `src/diag`, `src/cli` | CLI users, `tools/verify`, `bench/suite` | Exact `--extendedDiagnostics` layout and TypeScript exit codes (`0`..`4`) |
| Rootless Protocol Separation | `src/lsp` | Editors, `tools/verify/server.py` | `--lsp --stdio`/`--pipe` uses `Content-Length` JSON-RPC 2.0; `--api` uses MessagePack RPC (`--async` uses JSON-RPC) |
