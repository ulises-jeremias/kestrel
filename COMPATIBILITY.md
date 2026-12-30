# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Verified snapshot: `main @ fa825af` (`2026-12-30`, `V 0.5.3 f6e6698`).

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
| **Type Checking (`src/checker`)** | Structural subtype relations, discriminated-union & control-flow narrowing, generic instantiation/inference, mapped/conditional/template-literal types, overload resolution, JSX checking, JS/JSDoc inference |
| **Emit (`src/emit`)** | Type erasure, ES downleveling, CommonJS & ESM module transforms, JSX (`react`, `react-jsx`, `react-jsxdev`, `preserve`, `react-native`), `.d.ts`/`.d.mts`/`.d.cts` declarations (including `isolatedDeclarations`), SourceMap v3 VLQ `.map` & inline maps, `.tsbuildinfo` v7 state |

---

## 3. Language Server & Programmatic Compiler API (`src/lsp`)

- **`--lsp --stdio` / `--lsp --pipe`:** `Content-Length`-framed JSON-RPC 2.0 server supporting incremental overlay edits, semantic/syntactic diagnostics, hover, go-to-definition, references, completions, signature help, document symbols, formatting, rename, and code actions.
- **`--api --stdio` (and `--async --stdio`):** Length-framed MessagePack RPC (`--api`) or async JSON-RPC (`--api --async`) with `CallbackFS` virtual filesystem hooks for embedded tooling.
- **Bounded memory lifetime:** 60 consecutive live edits on `vscode` complete with **`0` failures**, **`0.59 ms` median edit latency**, and **`+19.02 MiB`** total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Conformance & Sanitizer Status (`main @ fa825af`)

| Check | Result | Scope & Details |
|---|---|---|
| **Differential conformance (`oracle-500` vs `tsc 7.1.2`)** | **`448 / 500` `same` (`89.6%`)** | `52` differences, **`0` crashes**, **`0` timeouts** across 500 sampled TypeScript compiler suites (up from `312 / 500`) |
| **`trpc-server` real-world check** | **`0` errors (3 / 3 modes)** | Matches `ts-rattle` (`0`) and `Bun 1.5.0` (`0`) across `--fast`, `default`, and `--singleThreaded` |
| **ASan memory-safety checks** | **`0` hits (3 / 3 checks)** | `clang` `-O0 -g -fsanitize=address -fno-omit-frame-pointer` (`detect_leaks=0:halt_on_error=1:symbolize=1`) on `trpc-server --fast` (`rc=0`), `excalidraw --singleThreaded` (`rc=2`), and `typeUsedAsValueError.ts --strict false` (`rc=2`) |
| **Parse & Bind (`--fast --noCheck`)** | **`11 / 11` clean `rc=0`** | All 11 real-world repos finish cleanly in `0.0187s–0.2042s` (`51.2–263.4 MiB` RSS) |
| **Upstream V toolchain alignment** | **`11 / 11` issues + `2` PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

---

## 5. Known Remaining Gaps (`main @ fa825af`)

- **`t3code` Effect `ServiceMap.Key` `TS2345` errors:** `t3-shared` (`102`, `TS2345: 77`), `t3-client-runtime` (`1,091`), `t3-mobile` (`1,164`), `t3-web` (`2,059`), and `t3-server` (`3,854`, `TS2345: 2,625`) report assignability errors on `typeof Service` passed to `Key<Service, Shape>`.
- **`excalidraw`, `typeorm`, and `playwright` diagnostics:** `excalidraw` reports `653–669` errors (`TS2345: 212`, `TS2339: 140`, `TS2322: 100`), `typeorm` reports `220` (`--fast`/`default`) and `227` (`--singleThreaded`), and `playwright` reports `378–383`.
- **Remaining `oracle-500` differences (`52 / 500`):** Corner-case error-code selection, diagnostic elaboration/span differences, strict iterator/optional edge cases, and module-interop/declaration-emit diagnostics.
- **Parallel error-count variance:** Repeated runs show small variance on `sentry` (`6,990–7,009`), `vscode` (`8,349–8,435`), `t3-web` (`2,040–2,059`), `t3-client-runtime` (`1,092–1,097`), `excalidraw` (`653–664`), and `playwright` (`378–382`).
- **`zod --fast` reserve limit:** During profile training on the disjoint 7-repo corpus, `zod --fast` panicked with `FlatSlab virtual reserve exhausted (67109560 > 67108864)` (`src/checker/type_store.v:581`); the other 13 of 14 training runs exited cleanly (`rc=0` or `rc=2`).

---

## 6. Differential Verification & Triage Workflow

Kestrel validates compatibility using rootless user-space harnesses in `tools/verify/`:

```bash
# 1. Run differential oracle against tsc 7.1.2 or another baseline
python3 tools/verify/oracle.py --baseline tsc-7.1.2 --suite own,emit,scenario build/kestrel

# 2. Classify non-same oracle cases into a ranked histogram by unique cases
python3 tools/verify/classify_oracle_diffs.py <oracle-output-dir>/

# 3. Verify parallel determinism across --singleThreaded, default, and --fast
python3 tools/verify/stress.py build/kestrel

# 4. Run LSP & API protocol differential and multi-edit memory checks
python3 tools/verify/server.py --lsp build/kestrel
python3 tools/verify/server.py build/kestrel --mode editor --edits 60
```
