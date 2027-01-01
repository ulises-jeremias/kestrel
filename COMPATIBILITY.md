# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.15-preview.1`** (`main @ c9283bf`, `2027-01-01`, `V 0.5.3 f6e6698`).

Kestrel implements TypeScript 7.x parsing, module resolution, type checking, emit, project builds, CLI behavior, and LSP/API tooling natively in V, bundling unmodified `lib/lib*.d.ts` declarations and `lib/loc/*.json.gz` localized diagnostic tables (see [NOTICE.md](NOTICE.md)).

---

## 1. CLI & Build Surface

| Feature | Status | Notes |
|---|---|---|
| Standard type checking (`--noEmit`, `-p/--project`, file args) | Supported | Matches `tsc` project discovery, `@response` files, and exit codes (`0`..`4`) |
| Project references (`--build` / `-b`, `--clean`, `--force`, `--dry`) | Supported | Topological project DAG scheduler with `.tsbuildinfo` incremental skipping |
| Watch mode (`--watch`, `-w`) | Supported | Filesystem watcher loop (`src/fs/watcher.v`) and incremental re-check |
| Diagnostic inspection (`--extendedDiagnostics`, `--diagnostics`, `--pretty`) | Supported | Exact `Files`, `Lines`, `Identifiers`, `Symbols`, `Types`, `Instantiations`, and phase timing table |
| Scaffolding & config tools (`--init`, `--showConfig`, `--listFiles`, `--explainFiles`) | Supported | Implemented in `src/cli/` |
| Kestrel concurrency flags (`--fast`, `--checkers N`, `--singleThreaded`, `--noCheck`) | Supported | Parallel checker pool (`--fast` shared store) and syntax-only `--noCheck` path |

---

## 2. Language, Module Resolution & Emit

| Area | Implemented Capabilities |
|---|---|
| **Syntax (`src/scanner`, `src/parser`, `src/ast`)** | TypeScript 7.x syntax, JSX/TSX, JSDoc tags (`@ts-check`, `@typedef`, `@type`, `@satisfies`, `@import`), `using`/`await using`, decorators, `satisfies`, `accessor`, JSON/JSONC |
| **Module Resolution (`src/module`)** | Pure-V JSONC `tsconfig.json` (`extends`, `paths`, `rootDirs`, `references`), `package.json` `exports`/`imports`/`typesVersions`/`customConditions`, `node16`/`nodenext`/`bundler`/`classic`, `allowImportingTsExtensions`, `allowArbitraryExtensions`, `rewriteRelativeImportExtensions` |
| **Type Checking (`src/checker`)** | Structural subtype relations, discriminated-union & control-flow narrowing, generic instantiation/inference, literal inference preservation for deferred alias constraints, mapped/conditional/template-literal types, lazy deferred conditional branches, concrete scalar disjointness for deferred `Exclude`, overload resolution, JSX checking (including `JSX.LibraryManagedAttributes`), JS/JSDoc inference (`@typedef`, `@property`, `@type`, `@param`, `@returns`) |
| **Emit (`src/emit`)** | Type erasure, ES downleveling, CommonJS & ESM module transforms, JSX (`react`, `react-jsx`, `react-jsxdev`, `preserve`, `react-native`), `.d.ts`/`.d.mts`/`.d.cts` declarations (including `isolatedDeclarations`), SourceMap v3 VLQ `.map` & inline maps, `.tsbuildinfo` v7 state |

---

## 3. Language Server & Programmatic Compiler API (`src/lsp`)

- **`--lsp --stdio` / `--lsp --pipe`:** `Content-Length`-framed JSON-RPC 2.0 server supporting incremental overlay edits, semantic/syntactic diagnostics, hover, go-to-definition, references, completions, signature help, document symbols, formatting, rename, and code actions.
- **`--api --stdio` (and `--async --stdio`):** Length-framed MessagePack RPC (`--api`) or async JSON-RPC (`--api --async`) with `CallbackFS` virtual filesystem hooks for embedded tooling.
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `c9283bf`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`c9283bf`)

| Check | Result | Scope & Details |
|---|---|---|
| **Synthetic conformance (500 cases, normalized)** | **`490 / 500` (`98.0%`)** matching `ts-rust`; **`488 / 500` (`97.6%`)** matching `tsc 7.1.2` | `10` diffs vs `ts-rust` (TypeScript 7.2-dev, `+0/-0` vs `v0.7.14-preview.1`), `12` diffs vs `tsc 7.1.2` (`+0/-0`), **`0` crashes**, **`0` timeouts** |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | `0` errors across `--fast`, `default`, and `--singleThreaded` (`TS2307=0`, `stderr=0 B`, matching `ts-rattle` and `Bun 1.5.0`) |
| **`t3-web` parallel `TS2859`** | **`0 / 38` recorded parallel runs (resolved)** | `0/6` main matrix (`--fast` & `default`), `0/10` `--fast` repeat, `0/10` `default` repeat, `0/12` head-to-head vs `v0.7.14-preview.1` (`0/47` including `--singleThreaded`) |
| **`ASan+UBSan` memory/UB checks** | **`0` hits (9 / 9 checks, default 8 MiB stack)** | `gcc` `-O0 -g1 -fsanitize=address,undefined -fno-omit-frame-pointer` (no `jemalloc`, `detect_leaks=0:halt_on_error=1:symbolize=1`, `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`) on `trpc-server --fast` (`rc=0`, `1.01s`), `excalidraw --singleThreaded` (`rc=2`, `14.13s`), `excalidraw --fast` (`rc=2`, `3.61s`), `t3-web --fast` (`rc=2`, `11.80s`), `t3-server --fast` (`rc=2`, `24.76s`), `sentry --fast` (`rc=2`, `17.08s`), `vscode --fast` (`rc=2`, `52.41s`), `typeUsedAsValueError.ts --strict false` (`rc=2`, `0.30s`), and `zod --fast` (`rc=2`, `3.83s`) |
| **Parse & Bind (`--noCheck --fast`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0179s-0.2124s` (`65.6-281.6 MiB` RSS) |
| **Separate profile training corpus** | **All 14 runs clean** | `0` panics across 7 disjoint training repositories (`zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect`, `--fast` and `--singleThreaded`; Stage 2 `zod --fast` finished in `0.1795s` with `1,430` errors, `zod --singleThreaded` in `1.8117s` with `1,467` errors) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Key Correctness Fixes (`c271099 -> c9283bf`)

- Added `-gc boehm` scanning for `CallArgCache` entries (`src/checker/inference.v`), reducing spurious `TS2307` on `sentry` with single-threaded `GC_MARKERS=1` from `2,938` to `130` (`-95.6%`).
- Fixed non-OS `stat_` cache key cloning (`src/program/vfs_cache.v`) alongside direct `openat`/`read`/`close` file loading and removal of pre-check `purge_allocator_pages`.
- Updated 5 store tier/member tests and 3 stale checker tests while keeping exact `--singleThreaded` error parity across all 6 tracked reference repos (`trpc-server=0`, `t3-server=1,416`, `t3-web=1,760`, `excalidraw=469`, `sentry=6,393`, `vscode=8,183`).

### Real-World Diagnostic Status (`v0.7.15-preview.1` / `c9283bf`)

Zero panics and `stderr=0 B` across all 33 cells:

- `trpc-server`: `0` across all 3 modes (`TS2307=0`)
- `t3-shared`: `9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `194` `--fast`/`default`, `201` `--singleThreaded`
- `t3-client-runtime`: `632` (all 3 modes)
- `excalidraw`: `453-454` `--fast`, `451-454` `default`, `469` `--singleThreaded`
- `playwright`: `356-357` `--fast`, `356` `default`/`--singleThreaded`
- `t3-mobile`: `943` (all 3 modes)
- `t3-web`: `1,757-1,759` `--fast`, `1,755-1,759` `default`, `1,760` `--singleThreaded` (`0/38` parallel `TS2859`)
- `t3-server`: `1,413` `--fast`, `1,414` `default`, `1,416` `--singleThreaded`
- `sentry`: `6,374-6,385` `--fast`, `6,378-6,383` `default`, `6,393` `--singleThreaded` (`TS2859=41` parity across all 3 modes)
- `vscode`: `8,178-8,190` `--fast`, `8,187-8,232` `default`, `8,183` `--singleThreaded`

---

## 5. Known Remaining Gaps & Open Issues (`c9283bf`)

- **Remaining 500-case synthetic conformance differences (`10 / 500` normalized matching `ts-rust`; `12 / 500` matching `tsc 7.1.2`):** The two differences between the baselines are `corpus/compiler/controlFlowNullishCoalescingFalsyLeft.ts#check` and `corpus/compiler/reactJsxReactResolvedNodeNext.tsx#check` (both match `ts-rust`). The remaining 10 cases differing from both baselines are:
  - `corpus/compiler/builtinIterator.ts#check`
  - `corpus/compiler/genericIndexedAccessVarianceComparisonResultCorrect.ts#check`
  - `corpus/compiler/giant.ts#check`
  - `corpus/compiler/inferenceTypeArgumentVariance.ts#check`
  - `corpus/compiler/iterableTReturnTNext.ts(strictbuiltiniteratorreturn=true)#check`
  - `corpus/compiler/jsFileClassPropertyType3.ts#check`
  - `corpus/compiler/narrowingMutualSubtypes.ts#check`
  - `corpus/compiler/relationComplexitySharedCheckOrder.ts#check`
  - `corpus/compiler/typeReferenceRecursionIdentityCheckOrder.ts#check`
  - `corpus/conformance/declarationEmit/typesVersionsDeclarationEmit.multiFileBackReferenceToSelf.ts#check`
- **Real-world diagnostic gaps:** Compared with `ts-rattle` (`0` errors on `9/11` repos, `1` error on `t3-server` and `sentry`) and `Bun 1.5.0` (`rc=0` with `0` errors on `9/11`, `rc=1` with `1` error on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`194-201`), `playwright` (`356-357`), `excalidraw` (`451-469`), `t3-client-runtime` (`632`), `t3-mobile` (`943`), `t3-server` (`1,413-1,416`), `t3-web` (`1,755-1,760`), `sentry` (`6,374-6,393`), and `vscode` (`8,178-8,232`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `excalidraw` (`453-454` `--fast`, `451-454` `default`), `playwright` (`356-357` `--fast`), `t3-web` (`1,757-1,759` `--fast`, `1,755-1,759` `default`; repeat check `1,751-1,760` `--fast`, `1,754-1,758` `default`), `sentry` (`6,374-6,385` `--fast`, `6,378-6,383` `default`), and `vscode` (`8,178-8,190` `--fast`, `8,187-8,232` `default`).
- **`TS2859` recursion-limit diagnostics:** `0` across `10/11` repos including `t3-web` (`0/38` recorded parallel runs); `sentry` reports `41` across all 3 modes (matching `v0.7.14-preview.1` parity).
- **Open GC issue:** A `-gc boehm` parallel-mark collector issue remains open for investigation (progress: GC-scanning `CallArgCache` cut spurious `TS2307` on `sentry` with `GC_MARKERS=1` from `2,938` to `130`; release binaries build with `-gc none -d use_jemalloc`).

---

## 6. Differential Verification & Triage Workflow

Kestrel validates compatibility using rootless user-space harnesses in `tools/verify/`:

```bash
# 1. Run differential oracle against tsc 7.1.2 or another baseline (bwrap keeps HOME isolated)
python3 tools/verify/oracle.py --baseline tsc-7.1.2 --sandbox bwrap --suite corpus --max-cases 500 build/kestrel

# 2. Classify non-same oracle cases into a ranked histogram by unique cases
python3 tools/verify/classify_oracle_diffs.py <oracle-output-dir>/

# 3. Verify parallel determinism across --singleThreaded, default, and --fast
python3 tools/verify/stress.py build/kestrel

# 4. Run LSP & API protocol differential and multi-edit memory checks
python3 tools/verify/server.py --lsp build/kestrel
python3 tools/verify/server.py build/kestrel --mode editor --edits 60
```
