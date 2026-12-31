# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.11-preview.1`** (`main @ d050e67`, `2026-12-31`, `V 0.5.3 f6e6698`).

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
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `d050e67`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`d050e67`)

| Check | Result | Scope & Details |
|---|---|---|
| **Differential conformance (`oracle-500`, normalized)** | **`490 / 500` (`98.0%`)** vs TS 7.2-dev; **`489 / 500` (`97.8%`)** vs `tsc 7.1.2` | `10` diffs vs TypeScript 7.2-dev, `11` diffs vs TypeScript 7.1.2 (`tsc`, `+0/-0` vs `v0.7.10-preview.1`), **`0` crashes**, **`0` timeouts**. The single extra diff vs `tsc 7.1.2` is `controlFlowNullishCoalescingFalsyLeft.ts#check` (matching TypeScript 7.2 behavior). |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | `0` errors across `--fast`, `default`, and `--singleThreaded` (`TS2307=0`, `stderr=0 B`, matching `ts-rattle` and `Bun 1.5.0`) |
| **ASan+UBSan memory/UB checks** | **`0` hits (5 / 5 checks, default 8 MiB stack)** | `clang` `-O0 -g1 -fsanitize=address,undefined -fno-omit-frame-pointer` (no `jemalloc`, `detect_leaks=0:halt_on_error=1:symbolize=1`, `UBSAN_OPTIONS=print_stacktrace=1:halt_on_error=1`) on `trpc-server --fast` (`rc=0`, `1.344s`), `excalidraw --singleThreaded` (`rc=2`, `22.161s`, now passes on default `8 MiB` stack), `typeUsedAsValueError.ts --strict false` (`rc=2`, `0.379s`), `zod --fast` (`rc=2`, `5.797s`), and `t3-server --fast` (`rc=2`, `34.724s`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0171s-0.2306s` (`65.7-282.9 MiB` RSS) |
| **Separate profile training corpus** | **`14 / 14` clean exits** | `0` panics across `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` (`--fast` and `--singleThreaded`; Stage 2 `zod --fast` finished in `0.2771s` with `1,450` stdout errors, and `zod --singleThreaded` in `1.5937s` with `1,496` errors) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Key Correctness Fixes (`ce579bf -> d050e67`)

- Concrete scalar disjointness for deferred `Exclude`, restoring `trpc-server` from `1 -> 0` errors across all 3 modes.
- `declare global` resolution, merged declaration/signature deduplication, signature predicate formatting, and `sig_contains_free_tp_bound` preservation (`-38` `t3-server`, `-33` median `sentry`, `-8..-9` `excalidraw`, `-7..-9` `t3-web`, `-8` `vscode` ST).
- `implements` member checking preserves `base_this`, overloaded source signature erasure, bivariant parameter error ordering, `TS1224`/`TS1226` predicate frames, and `TS1096` invalid index-signature parameter count checking.

### Real-World Diagnostic Progress (`--fast`, `ce579bf -> d050e67`)

Broad false-error reductions landed with `0` panics and `stderr=0 B` across all 33 cells:

- `trpc-server`: `1 -> 0` across all 3 modes (`TS2307=0`)
- `t3-shared`: `9 -> 9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `195 -> 195` (`202` `--singleThreaded`)
- `t3-client-runtime`: `632 -> 632` (all 3 modes)
- `excalidraw`: `463 -> 454-455` (**`-8..-9`**; `456-464` `default`, `470` `--singleThreaded`, `-9`)
- `playwright`: `360-361 -> 358-361` (`359` `default` / `--singleThreaded`)
- `t3-mobile`: `946 -> 945` (`-1`, all 3 modes)
- `t3-web`: `1,764-1,769 -> 1,757-1,760` (`1,757-1,759` `default`, `1,760` `--singleThreaded`, `-10`)
- `t3-server`: `1,453 -> 1,415` (**`-38`**; `1,416` `default`, `1,418` `--singleThreaded`)
- `sentry`: `6,663-6,671 -> 6,629-6,640` (median `6,668 -> 6,635`, **`-33`**; `6,630-6,640` `default`, `6,649` `--singleThreaded`, **`-63`**)
- `vscode`: `8,195-8,209 -> 8,196-8,202` (`8,195-8,207` `default`, `8,192` `--singleThreaded`, **`-8`**)

---

## 5. Known Remaining Gaps (`d050e67`)

- **Remaining `oracle-500` differences (`10 / 500` normalized vs TypeScript 7.2-dev; `11 / 500` vs `tsc 7.1.2`):** The single difference between the two baselines is `corpus/compiler/controlFlowNullishCoalescingFalsyLeft.ts#check`, which matches TypeScript 7.2 behavior. The remaining 10 cases differing from both baselines are:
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
- **Real-world diagnostic gaps:** Compared with `ts-rattle` (`0` errors on `9/11` repos, `1` error on `t3-server` and `sentry`) and `Bun 1.5.0` (`rc=0` with `0` errors on `9/11`, `rc=1` with `1` error on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`195-202`), `playwright` (`358-361`), `excalidraw` (`454-470`), `t3-client-runtime` (`632`), `t3-mobile` (`945`), `t3-server` (`1,415-1,418`), `t3-web` (`1,757-1,760`), `sentry` (`6,629-6,649`), and `vscode` (`8,192-8,207`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `excalidraw` (`454-455` `--fast`, `456-464` `default`), `playwright` (`358-361` `--fast`), `t3-web` (`1,757-1,760` `--fast`, `1,757-1,759` `default`), `sentry` (`6,629-6,640` `--fast`, `6,630-6,640` `default`), and `vscode` (`8,196-8,202` `--fast`, `8,195-8,207` `default`).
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
