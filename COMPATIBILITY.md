# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: **`v0.7.8-preview.1`** (`main @ 013a438`, `2026-12-30`, `V 0.5.3 f6e6698`).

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
- **Bounded memory lifetime (prior baseline `fa825af`, not re-run at `013a438`):** 60 consecutive live edits on `vscode` completed with `0` failures, `0.59 ms` median edit latency, and `+19.02 MiB` total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`main @ 013a438`)

| Check | Result | Scope & Details |
|---|---|---|
| **Differential conformance (`oracle-500` vs `tsc 7.1.2`)** | **`478 / 500` exact (`95.6%`)** | **`481 / 500` semantic (`96.2%`)**, `22` normalized diffs, **`0` crashes**, **`0` timeouts** across 500 sampled TypeScript compiler suites (`+8` vs `v0.7.7-preview.1`, `+30` vs prior `448 / 500` baseline) |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | Matches `ts-rattle` (`0`) and `Bun 1.5.0` (`0`) across `--fast`, `default`, and `--singleThreaded` |
| **ASan memory-safety checks** | **`0` hits (5 / 5 checks)** | `clang` `-O0 -g -fsanitize=address -fno-omit-frame-pointer` (`detect_leaks=0:halt_on_error=1:symbolize=1`) on `trpc-server --fast` (`rc=0`), `excalidraw --singleThreaded` (`rc=2`), `typeUsedAsValueError.ts --strict false` (`rc=2`), `zod --fast` (`rc=2`), and `t3-server --fast` (`rc=2`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0175s–0.1951s` (`66.6–279.9 MiB` RSS) |
| **Separate profile training corpus** | **`14 / 14` clean exits** | `0` panics across `zod`, `hono`, `drizzle-orm`, `tanstack-query`, `nestjs`, `synthetic-stress`, and `effect` (`--fast` and `--singleThreaded`; `zod --fast` completes cleanly in `0.2213s` on the PGO binary, `-40.2%` vs `v0.7.7-preview.1`, and `zod --singleThreaded` in `1.4870s`) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

### Real-World Diagnostic Progress (`--fast`, `fa825af -> 013a438`)

Every single repository in the 11-repo corpus improved or held on error count with `0` panics (`v0.7.7-preview.1` -> `v0.7.8-preview.1` also trimmed `typeorm`, `excalidraw`, `playwright`, `sentry`, and `vscode`):

- `trpc-server`: `0 -> 0`
- `t3-shared`: `102 -> 9` (`TS18047: 6`, `TS2345: 1`, `TS2322: 1`, `TS2532: 1`)
- `typeorm`: `220 -> 211` (`218` `--singleThreaded`, `-8` vs `v0.7.7-preview.1`)
- `t3-client-runtime`: `1,091 -> 628`
- `excalidraw`: `653 -> 560–561` (`575` `--singleThreaded`)
- `playwright`: `378–382 -> 358–362` (`360` `--singleThreaded`)
- `t3-mobile`: `1,164 -> 947` (all 3 modes)
- `t3-web`: `2,050–2,059 -> 1,770–1,774` (`1,771` `--singleThreaded`)
- `t3-server`: `3,854 -> 1,475` (`-2,379` errors; `1,478` `--singleThreaded`)
- `sentry`: `6,993–7,006 -> 6,773–6,793` (`6,821` `--singleThreaded`, down from `6,800–6,813`)
- `vscode`: `8,349–8,377 -> 8,209–8,222` (`8,216` `--singleThreaded`, down from `8,244–8,249`)

---

## 5. Known Remaining Gaps (`main @ 013a438`)

- **Remaining `oracle-500` differences (`22 / 500` normalized, `19 / 500` semantic):** The 3 semantic-only diffs (identical exit codes and `(file, line, col, TSxxxx)` sets) are `reactJsxReactResolvedNodeNext.tsx#check` (only new diff vs `v0.7.7-preview.1`; trace-cache wording), `typesVersionsDeclarationEmit.multiFileBackReferenceToSelf.ts#check` (`'7.1.2'` vs `'7.2.0'` trace version string), and `controlFlowBindingPatternOrder.ts#check` (missing elaboration sub-lines). Remaining from prior baseline `448/500`: `corpus/compiler/promiseAllKeyed.ts#check` (1 extra `TS2339`), plus 18 corner-case differences in strict checking, error-code selection, and declaration/module-interop emit.
- **Real-world diagnostic gaps:** Compared with `ts-rattle` and `Bun 1.5.0` (which emit `0` errors on `9/11` repos and `1` error on `t3-server` and `sentry`), Kestrel still reports diagnostics on `t3-shared` (`9`), `typeorm` (`211–218`), `playwright` (`358–362`), `excalidraw` (`559–575`), `t3-client-runtime` (`628`), `t3-mobile` (`947`), `t3-server` (`1,475–1,478`), `t3-web` (`1,770–1,774`), `sentry` (`6,773–6,821`), and `vscode` (`8,209–8,223`).
- **Parallel error-count variance:** Repeated parallel runs show small variance on `excalidraw` (`559–561`), `playwright` (`358–362`), `t3-web` (`1,770–1,774`), `sentry` (`6,773–6,793`), and `vscode` (`8,209–8,223`).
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
