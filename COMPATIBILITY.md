# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.9-preview.1`** (`main @ 927801d`, `2026-12-31`, `V 0.5.3 f6e6698`).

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
| **Type Checking (`src/checker`)** | Structural subtype relations, discriminated-union & control-flow narrowing, generic instantiation/inference, mapped/conditional/template-literal types, overload resolution, JSX checking (including `JSX.LibraryManagedAttributes`), JS/JSDoc inference |
| **Emit (`src/emit`)** | Type erasure, ES downleveling, CommonJS & ESM module transforms, JSX (`react`, `react-jsx`, `react-jsxdev`, `preserve`, `react-native`), `.d.ts`/`.d.mts`/`.d.cts` declarations (including `isolatedDeclarations`), SourceMap v3 VLQ `.map` & inline maps, `.tsbuildinfo` v7 state |

---

## 3. Language Server & Programmatic Compiler API (`src/lsp`)

- **`--lsp --stdio` / `--lsp --pipe`:** `Content-Length`-framed JSON-RPC 2.0 server supporting incremental overlay edits, semantic/syntactic diagnostics, hover, go-to-definition, references, completions, signature help, document symbols, formatting, rename, and code actions.
- **`--api --stdio` (and `--async --stdio`):** Length-framed MessagePack RPC (`--api`) or async JSON-RPC (`--api --async`) with `CallbackFS` virtual filesystem hooks for embedded tooling.
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `927801d`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`main @ 927801d`)

| Check | Result | Scope & Details |
|---|---|---|
| **Differential conformance (`oracle-500` vs `tsc 7.1.2`)** | **`484 / 500` exact (`96.8%`)** | **`488 / 500` semantic (`97.6%`)**, `16` normalized diffs, **`0` regressions**, **`0` crashes**, **`0` timeouts** across 500 sampled TypeScript compiler suites (`+6` vs `v0.7.8-preview.1`, `+36` vs prior `448 / 500` baseline) |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | Matches `ts-rattle` (`0`) across `--fast`, `default`, and `--singleThreaded` |
| **ASan memory-safety checks** | **`0` hits (5 / 5 checks)** | `clang` `-O0 -g -fsanitize=address -fno-omit-frame-pointer` (`detect_leaks=0:halt_on_error=1:symbolize=1`) on `trpc-server --fast` (`rc=0`), `excalidraw --singleThreaded` (`rc=2`), `typeUsedAsValueError.ts --strict false` (`rc=2`), `zod --fast` (`rc=2`), and `t3-server --fast` (`rc=2`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0168s–0.1994s` (`67.6–280.7 MiB` RSS) |
| **Separate profile training corpus** | **`14 / 14` clean exits** | `0` panics across `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` (`--fast` and `--singleThreaded`; `zod --fast` completes cleanly in `0.2140s` with **`1,464` errors, `-60` vs `v0.7.8-preview.1`**, and `zod --singleThreaded` in `1.6167s` with **`1,495` errors, `-45`**) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Newly Fixed `oracle-500` Cases (`v0.7.8-preview.1 -> v0.7.9-preview.1`, `6` Fixed, `0` New)

- `corpus/compiler/declarationEmitUnserializableTypes.ts#check`
- `corpus/compiler/genericMappedTypeAsClause.ts#check`
- `corpus/compiler/promiseAllKeyed.ts#check`
- `corpus/compiler/widenedTypes.ts#check`
- `corpus/conformance/controlFlow/controlFlowBindingPatternOrder.ts#check`
- `corpus/conformance/es6/destructuring/destructuringArrayBindingPatternAndAssignment2.ts#check`

### Real-World Diagnostic Progress (`--fast`, `fa825af -> 927801d`)

Broad error reductions landed again with `0` panics across all 33 cells (`v0.7.8-preview.1 -> v0.7.9-preview.1` trimmed `excalidraw`, `playwright`, `t3-mobile`, `t3-web`, `t3-server`, `sentry`, `vscode`, and `zod`):

- `trpc-server`: `0 -> 0`
- `t3-shared`: `102 -> 9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `220 -> 211` (`218` `--singleThreaded`)
- `t3-client-runtime`: `1,091 -> 632` (`+4` vs `628` at `v0.7.8-preview.1`)
- `excalidraw`: `653 -> 559` (`561–562` `default`, `575` `--singleThreaded`)
- `playwright`: `378–382 -> 357–360` (`360` `--singleThreaded`)
- `t3-mobile`: `1,164 -> 946` (all 3 modes)
- `t3-web`: `2,050–2,059 -> 1,767–1,769` (`1,770` `--singleThreaded`)
- `t3-server`: `3,854 -> 1,451–1,457` (`-18` vs `v0.7.8-preview.1`; `1,459` `--singleThreaded`, `-19`)
- `sentry`: `6,993–7,006 -> 6,723–6,727` (**`-48`** vs `v0.7.8-preview.1`; `6,769` `--singleThreaded`, **`-52`**)
- `vscode`: `8,349–8,377 -> 8,206–8,216` (`8,206` `--singleThreaded`, `-10`)
- `zod` (held-out verification repo): `1,524 -> 1,464` (**`-60`** vs `v0.7.8-preview.1`; `1,495` `--singleThreaded`, **`-45`**)

---

## 5. Known Remaining Gaps (`main @ 927801d`)

- **Remaining `oracle-500` differences (`16 / 500` normalized, `12 / 500` semantic):** The 4 semantic-only diffs (identical exit codes and `(file, line, col, TSxxxx)` error sets) are `esModuleInteropPrettyErrorRelatedInformation.ts#check`, `narrowingMutualSubtypes.ts#check`, plus trace-only `reactJsxReactResolvedNodeNext.tsx#check` and `typesVersionsDeclarationEmit.multiFileBackReferenceToSelf.ts#check`. The remaining 12 corner-case diffs cover strict checking, JS property/assignment inference, variance/recursion ordering, and `giant.ts`.
- **Real-world diagnostic gaps:** Compared with `ts-rattle` (which emits `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`; `Bun 1.5.0` exits `0` on `9/11` and `rc=1` on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`211–218`), `playwright` (`357–360`), `excalidraw` (`559–575`), `t3-client-runtime` (`632`), `t3-mobile` (`946`), `t3-server` (`1,451–1,459`), `t3-web` (`1,767–1,770`), `sentry` (`6,723–6,769`), and `vscode` (`8,206–8,222`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `playwright` (`357–360`), `t3-web` (`1,767–1,769`), `t3-server` (`1,451–1,457`), `sentry` (`6,723–6,727`), and `vscode` (`8,206–8,216`).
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
