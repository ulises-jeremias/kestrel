# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.10-preview.1`** (audited 33-cell matrix at `ce579bf`; shipped release binary at **`237608d`**, `2026-12-31`, `V 0.5.3 f6e6698`).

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
| **Type Checking (`src/checker`)** | Structural subtype relations, discriminated-union & control-flow narrowing, generic instantiation/inference, mapped/conditional/template-literal types, lazy deferred conditional branches, concrete scalar disjointness for deferred `Exclude`, overload resolution, JSX checking (including `JSX.LibraryManagedAttributes`), JS/JSDoc inference (`@typedef`, `@property`, `@type`, `@param`, `@returns`) |
| **Emit (`src/emit`)** | Type erasure, ES downleveling, CommonJS & ESM module transforms, JSX (`react`, `react-jsx`, `react-jsxdev`, `preserve`, `react-native`), `.d.ts`/`.d.mts`/`.d.cts` declarations (including `isolatedDeclarations`), SourceMap v3 VLQ `.map` & inline maps, `.tsbuildinfo` v7 state |

---

## 3. Language Server & Programmatic Compiler API (`src/lsp`)

- **`--lsp --stdio` / `--lsp --pipe`:** `Content-Length`-framed JSON-RPC 2.0 server supporting incremental overlay edits, semantic/syntactic diagnostics, hover, go-to-definition, references, completions, signature help, document symbols, formatting, rename, and code actions.
- **`--api --stdio` (and `--async --stdio`):** Length-framed MessagePack RPC (`--api`) or async JSON-RPC (`--api --async`) with `CallbackFS` virtual filesystem hooks for embedded tooling.
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `ce579bf`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`ce579bf` matrix / `237608d` release binary)

| Check | Result | Scope & Details |
|---|---|---|
| **Differential conformance (`oracle-500` vs `tsc 7.1.2`)** | **`489 / 500` exact (`97.8%`)** | **`492 / 500` semantic (`98.4%`)**, `11` normalized diffs, **`0` regressions**, **`0` crashes**, **`0` timeouts** across 500 sampled TypeScript compiler suites (`+5` vs `v0.7.9-preview.1`, `+41` vs prior `448 / 500` baseline) |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes, `237608d`)** | `ce579bf` hit a `1`-error deferred `Exclude` regression (`TS2345`); `237608d` concrete scalar disjointness restores `0` errors across `--fast`, `default`, and `--singleThreaded` (matching `ts-rattle` and `Bun 1.5.0`) |
| **ASan+UBSan memory/UB checks** | **`0` hits (5 / 5 checks)** | `clang` `-O0 -g1 -fsanitize=address,undefined -fno-omit-frame-pointer` (no `jemalloc`, `detect_leaks=0:halt_on_error=1:symbolize=1`, `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`) on `trpc-server --fast` (`rc=2`), `typeUsedAsValueError.ts --strict false` (`rc=2`), `zod --fast` (`rc=2`), `t3-server --fast` (`rc=2`), and `excalidraw --singleThreaded` (`rc=2`, `ulimit -s 32768`; default 8 MiB stack hit `-O0` ASan+UBSan frame-bloat stack-overflow in `narrow_type_by_assignment <-> get_type_at_flow_node_worker`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0178s–0.2161s` (`67.7–283.2 MiB` RSS) |
| **Separate profile training corpus** | **`14 / 14` clean exits** | `0` panics across `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` (`--fast` and `--singleThreaded`; at `ce579bf`, `zod --fast` completed in `0.2522s` with **`1,422` errors, `-42` vs `v0.7.9-preview.1`**, and `zod --singleThreaded` in `1.5676s` with `1,496` errors) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Newly Fixed `oracle-500` Cases (`v0.7.9-preview.1 -> v0.7.10-preview.1`, `5` Fixed, `0` New)

- `corpus/compiler/esModuleInteropPrettyErrorRelatedInformation.ts#check`
- `corpus/compiler/jsdocNonIdentifierPropertiesAndParams.ts#check`
- `corpus/compiler/reactJsxReactResolvedNodeNext.tsx#check`
- `corpus/compiler/strictOptionalProperties3.ts#check`
- `corpus/compiler/thisPropertyAssignmentUsedBeforeAssignedJs1.ts#check`

### Real-World Diagnostic Progress (`--fast`, `927801d -> ce579bf`, plus `trpc-server` fix at `237608d`)

Broad false-error reductions landed with `0` panics and `stderr=0 B` across all 33 cells:

- `trpc-server`: `0 -> 1` at `ce579bf`, restored to **`0` across all 3 modes on `237608d`**
- `t3-shared`: `9 -> 9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `211 -> 195` (`-16`; `202` `--singleThreaded`)
- `t3-client-runtime`: `632 -> 632` (all 3 modes)
- `excalidraw`: `559 -> 463` (**`-96`**; `463–465` `default`, `479` `--singleThreaded`, **`-96`**)
- `playwright`: `357–360 -> 360–361` (`360` `default` / `--singleThreaded`)
- `t3-mobile`: `946 -> 946` (all 3 modes)
- `t3-web`: `1,767–1,769 -> 1,764–1,769` (`1,770` `--singleThreaded`)
- `t3-server`: `1,451–1,457 -> 1,453` (`1,453–1,454` `default`, `1,456` `--singleThreaded`)
- `sentry`: `6,723–6,727 -> 6,663–6,671` (**`-57..-62`** vs `6,725`; `6,668` `default`, `6,712` `--singleThreaded`, **`-57`**)
- `vscode`: `8,206–8,216 -> 8,195–8,209` (`-10`; `8,205–8,245` `default`, `8,200` `--singleThreaded`, `-6`)
- `zod` (held-out verification repo): `1,464 -> 1,422` (**`-42`** at `ce579bf`; `1,496` `--singleThreaded`)

---

## 5. Known Remaining Gaps (`ce579bf` matrix / `237608d` release binary)

- **Remaining `oracle-500` differences (`11 / 500` normalized, `8 / 500` semantic):** The 3 semantic-only diffs (identical exit codes and `(file, line, col, TSxxxx)` error sets) are `jsFileClassPropertyType3.ts#check`, `narrowingMutualSubtypes.ts#check`, and trace-only `typesVersionsDeclarationEmit.multiFileBackReferenceToSelf.ts#check`. All 11 non-exact cases are:
  - `corpus/compiler/builtinIterator.ts#check`
  - `corpus/compiler/controlFlowNullishCoalescingFalsyLeft.ts#check`
  - `corpus/compiler/genericIndexedAccessVarianceComparisonResultCorrect.ts#check`
  - `corpus/compiler/giant.ts#check`
  - `corpus/compiler/inferenceTypeArgumentVariance.ts#check`
  - `corpus/compiler/iterableTReturnTNext.ts(strictbuiltiniteratorreturn=true)#check`
  - `corpus/compiler/jsFileClassPropertyType3.ts#check`
  - `corpus/compiler/narrowingMutualSubtypes.ts#check`
  - `corpus/compiler/relationComplexitySharedCheckOrder.ts#check`
  - `corpus/compiler/typeReferenceRecursionIdentityCheckOrder.ts#check`
  - `corpus/conformance/declarationEmit/typesVersionsDeclarationEmit.multiFileBackReferenceToSelf.ts#check`
- **Real-world diagnostic gaps:** Compared with `ts-rattle` (`0` errors on `9/11` repos, `1` error on `t3-server` and `sentry`) and `Bun 1.5.0` (`rc=0` on `9/11`, `rc=1` on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`195–202`), `playwright` (`360–361`), `excalidraw` (`463–479`), `t3-client-runtime` (`632`), `t3-mobile` (`946`), `t3-server` (`1,453–1,456`), `t3-web` (`1,764–1,770`), `sentry` (`6,663–6,712`), and `vscode` (`8,195–8,245`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `playwright` (`360–361`), `t3-web` (`1,764–1,769`), `t3-server` (`1,453–1,454` `default`), `sentry` (`6,663–6,671`), and `vscode` (`8,195–8,209` `--fast`, `8,205–8,245` `default`).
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
