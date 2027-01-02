# Kestrel Architecture

> Applies to **`v0.7.18-preview.1`** (`main @ d7b9c1b`, `2027-01-02`, built on `V 0.5.3 f6e6698+`).

Kestrel is a native TypeScript 7.x compiler, incremental build system, and language server written in V. It compiles to a single executable with no Node.js or Go runtime and no delegation to `tsc`.

---

## 1. Design Principles

1. **Dense 32-bit Handles over Fat Heap Pointers:** AST nodes, symbols, types, signatures, flow nodes, interned atoms, and source files are referenced by `u32` handle indices (`0` = nil, `1` = empty/sentinel). Hot arena records contain zero V-managed heap pointers, shrinking working-set memory and avoiding GC pointer scans.
2. **Explicit Unmanaged Memory Ownership:** Performance-critical buffers and tables live in `BumpArena`, `NodeSlabPool`, `FlatMapU32`, `UnmanagedMapU32`, `LineMapU64U32` (64-byte cache-line-aligned 4-way SIMD), and sharded atomic tables (`SharedMap64`) with deterministic `.free()` / `.reset()` lifecycles. Production releases build with `-gc none -d use_jemalloc`; `-gc boehm` development builds scan `WildcardStemTable`, `g_scc_plan_registry`, `CallArgCache` entries, `SharedSet`/`SharedPairShardCold`, and `UnmanagedPtrStrU8Set`, and guard resolver `GC_FREE` calls (`src/module/resolver.v`, `src/module/tsconfig.v`, `src/checker/inference.v`), though a `-gc boehm` parallel-mark collector issue remains open for investigation.
3. **Frozen Post-Parse Inputs:** Parsed syntax trees (`ast.SourceFileData`) and standard library snapshots (`LibSnapshot`) are frozen immediately after construction. Downstream passes (`binder`, `checker`, `emit`, `lsp`) read shared immutable slabs concurrently without locking, while `emit` allocates synthetic/lowered nodes in a per-emit `EmitContext`.
4. **Lock-Free Coordination on Shared Hot Paths:** Cross-worker interning and caches (`AtomTable`, `SharedMap64`, `FastSharedPairCache`, `CancelToken`) use raw `[]u64` packed slots (`hash<<32 | id`) with `sync.stdatomic` primitives rather than coarse mutexes.
5. **Instruction-Cache (L1i) Discipline:** Large multi-branch cold paths are outlined into focused helpers to keep hot loops compact and avoid V compiler `__v_struct_eq_*` fallback helpers. At `d7b9c1b` under profile-guided optimization + ThinLTO, `checker__fast_worker_loop` holds at **`4,914 B`** (`4,943 B` standard ThinLTO, down from `5,166 B`), `checker__Checker__resolve_sig_inferred_targs` at `6,034 B` (`2,662 B` standard), `checker__Checker__collect_unused_refs_in_node` at `11,497 B` (`3,269 B` standard; `checker__Checker__check_unused_in_node` fused to **`0 B`**), `checker__Checker__check_unused_identifiers_in_file` at `1,930 B`, `checker__append_mapper_pairs` at **`693 B`** (down from `702 B`), `checker__FastSharedPairCache__insert_or_get_slow` at **`368 B`** (`331 B` standard, down from `378 B`), `checker__wim_build_key` at `373 B`, `checker__Checker__get_property_of_type_ex_depth` at `1,010 B` (`914 B` standard), `checker__Checker__resolve_symbol_with_meaning_nonshared` at `1,198 B`, `checker__Checker__get_type_at_flow_node_walk` at `5,899 B` (`4,061 B` standard), `checker__Checker__check_expression_worker` at `443 B` (`389 B` standard), `checker__Checker__infer_types_memo_try` at `1,281 B` (`1,081 B` standard), `checker__Checker__infer_from_signature_lazy_params_slow` at **`10,269 B`** (`2,664 B` standard, down from `13,065 B`), `checker__Checker__infer_types_dispatch` at **`6,419 B`** (`939 B` standard, down from `6,479 B`), `checker__Checker__get_call_signatures_of_type` at `1,600 B` (`1,778 B` standard), `checker__TypeStore__publish_single_call_sig_member_fresh` at `814 B` (`272 B` standard), and `program__read_os_source_fast_buf_opt` at **`881 B`** (down from `999 B`). Top `.text` symbols are `checker__Checker__check_function_expression` (`33,508 B`), `checker__Checker__narrow_type_by_value_equality` (`28,464 B`), and `checker__Checker__check_object_literal_ex` (`27,547 B`).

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
| `src/diag` | `linemap.v`, `catalog.v`, `formatter.v`, `locale.v`, `types.v` | SWAR line/column mapping, generated diagnostic descriptors, `lib/loc/*.json.gz` localization, terminal diagnostic rendering | `mem` |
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
  - `FastSharedPairCache` (`sync.stdatomic`) stores packed `(key, value)` slots for cross-worker indexed-access, mapped-type, union-pair, and array-mapper lookups, with guarded `MADV_HUGEPAGE` backing on `shared_caches_base` interior `2 MiB` pages.
  - **Deferred lazy-shell signature instantiation caching (`src/checker/checker_types.v`):** Cheap lazy signature shells skip eager `shared_sig_inst_cache` writes and promote on reuse via `promoted_sig_bits`.
  - **Tarjan outer-cycle publication & immutable type-parameter bounds (`src/checker/checker_types.v`):** Tracks outer-cycle-only symbol and type-alias publication via Tarjan lowlink alongside immutable type-parameter bounds, preventing inner-cycle churn and avoiding false `cycle_tainted` splits across workers.
- **Compact `MapperData` (`16 B`), `fn_types_by_sig` (`u32`) & Cache Sizing (`src/checker/type_store.v`, `src/checker/checker.v`):** `MapperData` is packed at **16 bytes** and `fn_types_by_sig` uses **`u32`** (`FlatSlab[u32]`), paired with flattened `.merged` mapper chains, `seen_mask` + `view_ptr` in `append_mapper_pairs`, `.merged` prune short-circuiting, direct `bound_tps` walking, and mask-disjoint array+simple composition. Non-shared `--singleThreaded` `TypeStore` instances size directly from `env.symbols.len` with THP-eligible slabs, enable `res_sym_l1`, and deduplicate anonymous object types via `anon_obj_map`. Dense `TypeStore` slabs (`>600K`/`>900K`) remain THP-eligible with sparse-only `MADV_NOHUGEPAGE`. `fast_simple_mapper` allocates `524,288` slots uniformly for `size_hint > 600K` (`vscode` `44.2%` load), and `sig_inst` is right-sized to `32,768` / `65,536` slots (`<= 15.5%` load across all measured repos). A wired lazy shared-only `IntersectionPropStore` reuses `st.props` with lock-free CAS reservation alongside 2-member intersection unrolling and outlined multi-property diff merging; the dead 1 MiB `rels[1..4]` shared map has been removed, and `UnionLongCache` covers long intersection/union keys.
- **Rank-Indexed `locals` Bitmap, Packed AoS Metadata, `FlowMemo` & Inference Caches (`src/binder/`, `src/parser/`, `src/checker/`):**
  - `BoundFile` (`src/binder/bound_file.v`, `src/binder/nameresolver.v`) stores a rank-indexed `locals` bitmap inside `u_locals` (`+0 B/file`), paired with a pure-locals name-resolution fast arm and frozen `bf_has_mod_decls` cache bits wired through `Checker` (`has_mod_decls_cached`).
  - Five flow-skip arrays pack into a cache-line-aligned 24-byte `FlowSkipEntry` AoS (`-192 B` `Checker`, `-32 B` flow-walk frame); an L1D-tagged 32-byte 2,048-slot `FlowMemo` caches flow assignment and call narrowing results with zero extra allocations; 16,384 `long_cmp` slots pack into `u64` (`-16 KiB`/worker, 1 `mov`/way, threshold raised to `64` steps) with redundant `memset` removed and a unified `resolve_symbol_with_meaning_miss` tail.
  - `FlatMapU32` indexes `in_progress_props` and `Pick`/`Omit` lookups, paired with interface `keyof` memoization, an exact 128 KiB `priv_exact` privacy table replacing the high-false-positive conditional work Bloom filter, and `u32 memo_walk_seq` with overflow context memoization enabled.
  - Zero-clone template-literal swaps, deferred return-type checking that skips full body/JSX traversal, and `end_transient` cleanup reclaim transient facts without churn.
  - Signature type-parameter mask checks probe the local ring before shared state, and `reclaim_retired` uses acquire loads (`TSan` clean, `0` warnings).
  - Unused-identifier checking (`src/checker/checker.v`) seeds reusable unmanaged scratch buffers (`unused_seen_scratch`, `unused_st_scratch`) that shrink only when oversized, paired with deduplicated `collect_unused_refs_in_node`.
  - `AtomTable`-backed `str_lit_l1` caches string-literal atoms, SWAR atom hashing with a 4,096-entry cache accelerates `intern`/`find_atom`, and `this_atom` is pre-interned.
  - `checker_types.v` caches the immutable merged alias bit in `extra_u8`, probes `union_cmp` long-compare cache before slab access with a widened sort key, inlines `resolve_name_atom_checked`, and drops premature `dts` `PREFETCHW` hints.
  - Exact `TS2739`/`TS2740` reporting replaces generic `TS2741` when multiple required properties are missing; at `v0.7.18-preview.1`, `sentry` `--singleThreaded` dropped `6,384 -> 6,375` (`-7 TS2345`, `-2 TS2339`, `TS2859=41` parity) and `excalidraw` ST moved `468 -> 469` (`+1 TS2345`, e.g. `delta.ts:554`).
  - Relation checking (`src/checker/relater.v`, `src/checker/shared_rules.v`) eliminates a relation-budget double-decrement, wires `note_rel_cycle()` + `rel_cycle_seq` guards, allocates `var_cache_wide` lazily for `n=8..15`, adds a per-file `limit_cache`, and enables error-mode `fail_slots`, keeping intermittent parallel `TS2859` on `t3-web` resolved (`0/38` recorded parallel runs; `0/48` incl. ST).
  - Hot expression, parser, and inference entries shrink stack frames: `check_expression_worker` (`443 B` PGO / `389 B` standard), `parse_primary_expression` (`265 B` standard, `16,901 B` inlined under PGO), `infer_types_memo_try` restricted to `depth == 0` with false duplicate `memo_ext_hit` removed (`1,281 B` PGO / `1,081 B` standard), and deferred `ScratchChunk` arena checking with SSE2 8-wide candidate scan plus an 8-slot in-signature lazy parameter cache (`src/checker/inference.v`).
- **Bounded Diagnostic-Window Ring (`src/binder/ast_helpers.v`):** Replaces the previous global 256 MiB error-file cache with a thread-local `4 × 8 KiB` `pread64` ring (`ErrorWindowRing`) for formatting diagnostics against released source text without unbounded memory growth (keeping `vscode` Peak RSS at `1,727.6 MiB` `--fast` and `1,735.6 MiB` `default`).
- **Lazy Deferred Conditional Branches & Concrete Scalar Disjointness (`src/checker/checker_types.v`):** Rooted deferred conditional types materialize true/false branches lazily via atomic `u32` helpers. Concrete scalar disjointness for definitely-false object conditionals inside `Exclude` keeps `trpc-server` at `0` errors across all 3 modes.
- **Slimmed JSX Metadata & Zero-Candidate Inference (`src/checker/jsx.v`):** `JsxManagedMemo` holds a lazy `35.5 KiB` `JsxGenericInferMemo`, packed `64 B` template slots, L1 `JsxInferPlan` zero-candidate fast path, and direct per-prop inference.
- **Batched Slab Copies & Shared Array-Mapper Dedup (`src/checker/type_store.v`):** `FlatSlab.alloc_slice_raw` uses `memcpy` for batched copies, paired with lazy `shared_array_mapper` collision deduplication and JS JSDoc `@typedef`/`@property`/`@type`/`@param`/`@returns` checking.

### Checking Modes & Parallel Execution (`src/checker/pool.v`, `src/checker/fast_check.v`, `src/checker/jsx.v`)
- **`--singleThreaded`:** Single-worker sequential checking with `anon_obj_map` deduplication and `env.symbols.len` `TypeStore` sizing (`9/11` wall wins, `0.932x` geomean, `7/11` RSS `0.953x` vs `ts-rattle`).
- **Default CLI Mode:** Parallel parsing/binding plus multi-worker symbol merging (capped at `6` workers to stay within one CCD), overlapped auxiliary import/augmentation merge setup, bare-specifier fast path, skipped dead post-merge frees when exit teardown is skipped, skipped type-alias/signature `FactsInWork` waits, direct 1-hop `resolved_import_pairs`, and exact `tsc`-compatible diagnostic ordering (`11/11` wall wins, `0.833x` geomean, `11/11` CPU `0.741x`, `9/11` RSS `0.795x`).
- **`--fast`:** Parallel checker worker pool (`src/checker/pool.v`, `src/checker/fast_check.v`) with lock-free cached `effective_fast_cpus`, flat `fid_to_idx` mapping, top-down tail pull scheduling, profiler sleep telemetry, generation-stamped `st_cur_sym`, tuned `park_or_exit`, and straggler-first queue weighting (`FileQueue.by_weight`). Each worker owns a dedicated `TypeStore` and local caches backed by shared lock-free pair caches and an immutable `ProgramEnv` (`src/checker/binder_merge.v`).
- **JSX Library-Managed Attributes (`src/checker/jsx.v`):** Resolves and applies `JSX.LibraryManagedAttributes` via `apply_jsx_library_managed_attributes(...)` across JSX attribute checking paths for accurate React/library prop transformation and default-prop inference.
- **`--noCheck`:** Executes config resolution, work-stealing parallel glob and unsorted directory discovery with a 16-byte `WildcardStemTable`, module resolution, quota-aware parse+bind workers (skipping `>=80 MiB` symbol populate cliffs and scanning live `sf.imports` with bare augmentation `tcap=128` pre-filtering) without running semantic type checking.

### Frozen-AST Emit Boundary (`src/emit/context.v`, `src/emit/resolver.v`)
- `SourceFileData` is frozen via `AstTree.freeze()` prior to checking/emit.
- Transformers (`transform_ts.v`, `transform_jsx.v`, `transform_module.v`, `transform_es.v`, `transform_dts.v`) allocate rewritten or synthesized nodes inside a per-emit `EmitContext` (`EmitNodeFactory`), attaching comments, source-map spans, and emit flags in an emit-side metadata table.
- `src/emit/resolver.v` defines the `EmitResolver` interface implemented by `src/checker/emit_resolver.v` for value-alias elision, `const enum` inlining, and inferred `.d.ts` type serialization, alongside `NoCheckerEmitResolver` for syntax-only emit paths.

---

## 4. Program Loading, Caching & Editor Serving

- **`LibSnapshot` (`src/program/lib_snapshot.v`):** Bundles and caches parsed/bound `lib/lib*.d.ts` state so repeated projects and incremental LSP rebuilds instantiate standard library declarations without re-lexing or re-parsing from scratch.
- **Sharded Filesystem, Direct File I/O & `package.json` Sharing (`src/program/program.v`, `src/program/vfs_cache.v`, `src/module/package_json.v`):** Combines `ShardedDirCache` directory snapshots, work-stealing parallel glob with an unsorted directory hook and 16-byte `WildcardStemTable`, `map.reserve` finalization, direct `openat`/`read`/`close` source loading (with cloned non-OS `stat_` cache keys), live `sf.imports` augmentation scanning with bare `tcap=128` texts pre-filtering, quota-aware parse+bind workers, and canonical `package.json` sharing across pnpm symlink aliases. A `CLONE_VM` async exit unmapper offloads `munmap` teardown on process exit (`0` zombies; disabled during Stage 1 PGO training via `-d pgo_train`).
- **Incremental LSP Snapshots (`src/lsp/snapshot.v`):** Edits update only modified `OverlayFS` buffers, invalidate affected dependents, construct a fresh immutable snapshot, and reclaim superseded type/AST state (on prior baseline `fa825af`, `0.59 ms/edit` median latency across 60 live `vscode` edits with `+19.02 MiB` total RSS growth, `0.3171 MiB/edit`, `0` failures; not re-run at `d7b9c1b`).
- **`jemalloc` Tuning (`src/mem/jemalloc_conf.v`, `src/cli/je_conf.h`, `src/program/jemalloc_purge.v`):** Production `-gc none` binaries link `jemalloc` with explicit `malloc_conf` and `je_malloc_conf` (`narenas:8,dirty_decay_ms:250,muzzy_decay_ms:0,thp:always,metadata_thp:always,lg_tcache_max:15`) plus `opt.narenas` querying (fixing stranded arena pinning), `MALLOC_CONF` preservation across watch/LSP/API decay setup, and compact-arena pinning (`0..7` when `narenas > 8`) to cut per-arena slab fragmentation without pre-check or mid-check `MADV_DONTNEED` / `#PF` refault churn.

---

## 5. Cross-Module Invariants

| Contract | Owner | Consumers | Enforced Invariant |
|---|---|---|---|
| Frozen AST | `src/ast`, `src/parser` | `binder`, `checker`, `emit`, `lsp` | `SourceFileData` is immutable post-parse; `emit` never mutates source `AstTree` |
| Pointer-Free Arena Records | `src/mem`, `src/ast`, `src/binder`, `src/checker` | All compiler workers | Hot slab entries hold 32-bit handles/scalars only; zero Boehm false pointers |
| Checker-Decoupled Emit | `src/emit/resolver.v` | `src/emit`, `src/checker`, `src/program` | `NoCheckerEmitResolver` supports syntax-only emit without instantiating `Checker` |
| Diagnostics & Exit Codes | `src/diag`, `src/cli` | CLI users, `tools/verify`, `bench/suite` | Exact `--extendedDiagnostics` layout and TypeScript exit codes (`0`..`4`) |
| Rootless Protocol Separation | `src/lsp` | Editors, `tools/verify/server.py` | `--lsp --stdio`/`--pipe` uses `Content-Length` JSON-RPC 2.0; `--api` uses MessagePack RPC (`--async` uses JSON-RPC) |
