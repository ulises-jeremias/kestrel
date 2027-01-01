# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.12-preview.1`** (`main @ 94417fe`, `2026-12-31`, `V 0.5.3 f6e6698`).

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
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `94417fe`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`94417fe`)

| Check | Result | Scope & Details |
|---|---|---|
| **500-case TypeScript compiler corpus (normalized)** | **`490 / 500` (`98.0%`)** vs TS 7.2-dev; **`488 / 500` (`97.6%`)** vs `tsc 7.1.2` | `10` diffs vs TypeScript 7.2-dev (`+0/-0` vs `v0.7.11-preview.1`), `12` diffs vs `tsc 7.1.2`, **`0` crashes**, **`0` timeouts**. The new diff vs `tsc 7.1.2` (`reactJsxReactResolvedNodeNext.tsx#check`) matches TypeScript 7.2-dev and differs from `tsc 7.1.2` by a single `--traceResolution` cache-hit wording line (`Found 'package.json' at ...` vs `File '...' exists according to earlier cached lookups.`). |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | `0` errors across `--fast`, `default`, and `--singleThreaded` (`TS2307=0`, `stderr=0 B`, matching `ts-rattle` and `Bun 1.5.0`) |
| **ASan+UBSan memory/UB checks** | **`0` hits (9 / 9 checks, default 8 MiB stack)** | `clang` `-O0 -g1 -fsanitize=address,undefined -fno-omit-frame-pointer` (no `jemalloc`, `detect_leaks=0:halt_on_error=1:symbolize=1`, `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`) on `trpc-server --fast` (`rc=0`, `1.10s`), `excalidraw --singleThreaded` (`rc=2`, `17.52s`), `excalidraw --fast` (`rc=2`, `4.22s`), `t3-web --fast` (`rc=2`, `10.99s`), `t3-server --fast` (`rc=2`, `31.12s`), `sentry --fast` (`rc=2`, `16.70s`), `vscode --fast` (`rc=2`, `32.12s`), `typeUsedAsValueError.ts --strict false` (`rc=2`, `0.28s`), and `zod --fast` (`rc=2`, `2.40s`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0170s-0.2077s` (`62.7-280.5 MiB` RSS) |
| **Separate profile training corpus** | **`14 / 14` clean exits** | `0` panics across `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` (`--fast` and `--singleThreaded`; Stage 2 `zod --fast` finished in `0.2340s` with `1,431` errors, and `zod --singleThreaded` in `1.5598s` with `1,462` errors) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Key Correctness Fixes (`d050e67 -> 94417fe`)

- Preserved literal inference for deferred alias constraints, eliminating **`178`** `sentry` errors directly (**all `37/37` `& void` errors fixed**) and **`2`** `t3-server` errors with zero regressions.
- Fixed `14` false `TS6133` unused-parameter reports on `this` parameters (`sentry` ST dropped from `6,712 -> 6,649 -> 6,457`, **`-192` vs `v0.7.11-preview.1`**).
- Sharpened `union_sort_key` collision handling, checked free type parameters in predicates, and unified `mtag=1` symbol reuse in property access.

### Real-World Diagnostic Progress (`v0.7.11-preview.1 -> v0.7.12-preview.1`)

Broad false-error reductions landed with `0` panics and `stderr=0 B` across all 33 cells:

- `trpc-server`: `0 -> 0` across all 3 modes (`TS2307=0`)
- `t3-shared`: `9 -> 9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `195 -> 195` (`202` `--singleThreaded`)
- `t3-client-runtime`: `632 -> 632` (all 3 modes)
- `excalidraw`: `454 -> 454` `--fast` (`453-460` `default`, `470` `--singleThreaded`)
- `playwright`: `358-361 -> 357-361` `--fast` (`359-361` `default`, `359` `--singleThreaded`)
- `t3-mobile`: `945 -> 943` (**`-2`**, all 3 modes)
- `t3-web`: `1,757-1,760 -> 1,754-1,759` `--fast` (`1,759-1,760` `default`, `1,760` `--singleThreaded`)
- `t3-server`: `1,415 -> 1,413` `--fast` (**`-2`**; `1,414` `default`, `1,416` `--singleThreaded`)
- `sentry`: `6,629-6,640 -> 6,439-6,444` `--fast` (ST `6,712 -> 6,649 ->` **`6,457`**, **`-192`**; `6,436-6,437` `default`)
- `vscode`: `8,196-8,202 -> 8,200-8,201` `--fast` (`8,193-8,196` `default`, `8,192` `--singleThreaded`)

---

## 5. Known Remaining Gaps (`94417fe`)

- **Remaining 500-case corpus differences (`10 / 500` normalized vs TypeScript 7.2-dev; `12 / 500` vs `tsc 7.1.2`):** The two differences between the baselines are `corpus/compiler/controlFlowNullishCoalescingFalsyLeft.ts#check` and `corpus/compiler/reactJsxReactResolvedNodeNext.tsx#check` (both match TypeScript 7.2-dev). The remaining 10 cases differing from both baselines are:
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
- **Real-world diagnostic gaps:** Compared with `ts-rattle` (`0` errors on `9/11` repos, `1` error on `t3-server` and `sentry`) and `Bun 1.5.0` (`rc=0` with `0` errors on `9/11`, `rc=1` with `1` error on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`195-202`), `playwright` (`357-361`), `excalidraw` (`453-470`), `t3-client-runtime` (`632`), `t3-mobile` (`943`), `t3-server` (`1,413-1,416`), `t3-web` (`1,754-1,760`), `sentry` (`6,436-6,457`), and `vscode` (`8,192-8,201`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `excalidraw` (`453-460` `default`), `playwright` (`357-361` `--fast`, `359-361` `default`), `t3-web` (`1,754-1,759` `--fast`, `1,759-1,760` `default`), `sentry` (`6,439-6,444` `--fast`, `6,436-6,437` `default`), and `vscode` (`8,200-8,201` `--fast`, `8,193-8,196` `default`).
- **`TS2859` recursion-limit diagnostics:** `0` across `10/11` repos; `sentry` reports `41` across both `--fast` and `--singleThreaded`.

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
