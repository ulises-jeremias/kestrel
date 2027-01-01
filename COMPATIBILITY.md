# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.13-preview.1`** (`main @ 573a1f4`, `2027-01-01`, `V 0.5.3 f6e6698`).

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
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `573a1f4`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`573a1f4`)

| Check | Result | Scope & Details |
|---|---|---|
| **500-case TypeScript compiler corpus (normalized)** | **`490 / 500` (`98.0%`)** vs TS 7.2-dev; **`488 / 500` (`97.6%`)** vs `tsc 7.1.2` | `10` diffs vs TypeScript 7.2-dev (`+0/-0` vs `v0.7.12-preview.1`), `12` diffs vs `tsc 7.1.2` (`+0/-0`), **`0` crashes**, **`0` timeouts** |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | `0` errors across `--fast`, `default`, and `--singleThreaded` (`TS2307=0`, `stderr=0 B`, matching `ts-rattle` and `Bun 1.5.0`) |
| **ASan+UBSan memory/UB checks** | **`0` hits (9 / 9 checks, default 8 MiB stack)** | `clang` `-O0 -g1 -fsanitize=address,undefined -fno-omit-frame-pointer` (no `jemalloc`, `detect_leaks=0:halt_on_error=1:symbolize=1`, `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`) on `trpc-server --fast` (`rc=0`, `1.09s`), `excalidraw --singleThreaded` (`rc=2`, `17.14s`), `excalidraw --fast` (`rc=2`, `4.26s`), `t3-web --fast` (`rc=2`, `11.34s`), `t3-server --fast` (`rc=2`, `31.99s`), `sentry --fast` (`rc=2`, `17.50s`), `vscode --fast` (`rc=2`, `31.47s`), `typeUsedAsValueError.ts --strict false` (`rc=2`, `0.28s`), and `zod --fast` (`rc=2`, `3.69s`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0179s-0.2026s` (`66.4-274.5 MiB` RSS) |
| **Separate profile training corpus** | **`14 / 14` clean exits** | `0` panics across `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` (`--fast` and `--singleThreaded`; Stage 2 `zod --fast` finished in `0.2623s` with `1,410` errors, and `zod --singleThreaded` in `1.5130s` with `1,462` errors) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Key Correctness Fixes (`94417fe -> 573a1f4`)

- Added widened-array-to-tuple contravariant promotion and fallback constraint validation, cutting `sentry` ST errors by **`-64`** (`6,457 -> 6,393`, clearing all `28` `[Length]` leaks and `useLocalStorageState` `15 -> 0`) and `vscode` by `-8` with zero regressions.
- Expanded deferred aliases across all literal kinds and eliminated triple-copies in `get_property_of_type_ex_depth` (`vscode` ST dropped another `-1` to `8,183`).
- Tightened const-alias op filtering, aligned shared `.d.ts` cache bounds, and added direct-indexed single-threaded `mtag=1` symbol dispatch (`playwright` ST `-3`, `excalidraw` ST `-1`, `typeorm` ST `-1`).

### Real-World Diagnostic Progress (`v0.7.12-preview.1 -> v0.7.13-preview.1`)

Broad false-error reductions landed with `0` panics and `stderr=0 B` across all 33 cells:

- `trpc-server`: `0 -> 0` across all 3 modes (`TS2307=0`)
- `t3-shared`: `9 -> 9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `195 -> 194` `--fast`/`default` (**`-1`**; ST `202 -> 201`)
- `t3-client-runtime`: `632 -> 632` (all 3 modes)
- `excalidraw`: `454 -> 453-454` `--fast` (`453-458` `default`, ST `470 -> 469`, **`-1`**)
- `playwright`: `357-361 -> 355-356` `--fast` (`356` `default`, ST `359 -> 356`, **`-3`**)
- `t3-mobile`: `943 -> 943` (all 3 modes)
- `t3-web`: `1,754-1,759 -> 1,754-1,759` `--fast` (`1,744-1,759` `default`, `1,760` `--singleThreaded`)
- `t3-server`: `1,413 -> 1,413` `--fast` (`1,414` `default`, `1,416` `--singleThreaded`)
- `sentry`: `6,439-6,444 -> 6,375-6,380` `--fast` (ST `6,712 -> 6,649 -> 6,457 ->` **`6,393`**, **`-64`**; `6,377-6,382` `default`)
- `vscode`: `8,200-8,201 -> 8,190-8,199` `--fast` (`8,187-8,217` `default`, ST `8,192 ->` **`8,183`**, **`-9`**)

---

## 5. Known Remaining Gaps (`573a1f4`)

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
- **Real-world diagnostic gaps:** Compared with `ts-rattle` (`0` errors on `9/11` repos, `1` error on `t3-server` and `sentry`) and `Bun 1.5.0` (`rc=0` with `0` errors on `9/11`, `rc=1` with `1` error on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`194-201`), `playwright` (`355-356`), `excalidraw` (`453-469`), `t3-client-runtime` (`632`), `t3-mobile` (`943`), `t3-server` (`1,413-1,416`), `t3-web` (`1,744-1,760`), `sentry` (`6,375-6,393`), and `vscode` (`8,183-8,217`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `excalidraw` (`453-454` `--fast`, `453-458` `default`), `playwright` (`355-356` `--fast`), `t3-web` (`1,754-1,759` `--fast`, `1,744-1,759` `default`), `sentry` (`6,375-6,380` `--fast`, `6,377-6,382` `default`), and `vscode` (`8,190-8,199` `--fast`, `8,187-8,217` `default`).
- **`TS2859` recursion-limit diagnostics:** `0` across `9/11` repos; `sentry` reports `41` across both `--fast` and `--singleThreaded`. On `t3-web`, `default` hit `TS2859=[1,0,0]` in the main matrix, and head-to-head `--fast` hit intermittent parallel `TS2859=[1,1,0]` (affecting parallel wall time: `[0.9864, 0.9708, 0.7425]`s vs `0.7353s`).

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
