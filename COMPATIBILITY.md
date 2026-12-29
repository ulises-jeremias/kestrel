# Kestrel TypeScript 7.x Compatibility & Verification

> Target baseline: **TypeScript 7.x** (`tsc 7.1.2` / `typescript-go`).
> Latest verified quality and differential snapshot: `main @ a9751d7` (`2026-12-29`, `V 0.5.3 f6e6698`).

Kestrel implements TypeScript 7.x parsing, module resolution, type checking, emit, project builds, CLI behavior, and LSP/API tooling natively in V, bundling unmodified `lib/lib*.d.ts` declarations and `lib/loc/*.json.gz` localized diagnostic tables (see [NOTICE.md](NOTICE.md)).

---

## 1. CLI & Build Surface

| Feature | Status | Notes |
|---|---|---|
| Standard type checking (`--noEmit`, `-p/--project`, file args) | Supported | Matches `tsc` project discovery, `@response` files, and exit codes (`0`..`4`) |
| Project references (`--build` / `-b`, `--clean`, `--force`, `--dry`) | Supported | Topological project DAG scheduler with `.tsbuildinfo` incremental skipping |
| Watch mode (`--watch`, `-w`) | Supported | Filesystem watcher loop (`src/fs/watcher.v`) and incremental re-check |
| Diagnostic inspection (`--extendedDiagnostics`, `--diagnostics`, `--pretty`) | Supported | Exact `Files`, `Lines`, `Identifiers`, `Symbols`, `Types`, `Instantiations`, `Memory used`, and phase timing table |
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
- **Bounded memory lifetime (`main @ a9751d7`):** 60 consecutive live edits on `vscode` complete with **`0` failures**, **`0.59 ms` median edit latency**, and **`+19.02 MiB`** total RSS added (`0.3171 MiB/edit`).

---

## 4. Verified Quality, Sanitizer & Conformance Status (`main @ a9751d7`)

| Check | Result | Scope & Details |
|---|---|---|
| **Unit & acceptance suites** | **268 / 268 PASS** | Full `src/` and `tests/` test suites on `V 0.5.3 f6e6698` (`v -gc none -cc clang -W -check src/` clean) |
| **Emit parity matrix (`oracle.py --suite emit`)** | **10 / 10 exact** | Byte-for-byte parity across `.js`, `.js.map`, `.d.ts`, `.d.ts.map`, and `.tsbuildinfo` options against `tsc 7.1.2` |
| **Differential conformance (`oracle-500` vs `tsc 7.1.2`)** | **312 / 500 `same` (`62.4%`)** | `0` crashes, `0` timeouts across 500 sampled TypeScript suites; `188` cases still differ (active triage) |
| **ASan + LSan + Full UBSan (with alignment)** | **0 hits (5 / 5 repos)** | Verified with `-fsanitize=address,undefined -fno-omit-frame-pointer -O1` on `trpc-server`, `t3-shared`, `t3-mobile`, `typeorm`, `excalidraw` |
| **Multi-run determinism stress** | **0 crashes / 50-run clean** | `t3-mobile` `25/25` (`644`, `0` `TS2589`), `trpc-server` `10/10` (`17`), `t3-shared` `10/10` (`0`), `t3-server` `noeffect` `25/25` (`0` explosions; `2/25` hit `1` `TS2589`), `typeorm` `50/50 rc=2` (`1/25` `226 vs 228` variance under 10-core throttling) |
| **Upstream V toolchain alignment** | **11 / 11 issues + 2 PRs landed** | All 11 compiler/stdlib issues reported while building Kestrel have landed in `V 0.5.3 f6e6698` (`0` open) |

---

## 5. Differential Verification & Triage Workflow

Kestrel validates compatibility using rootless user-space harnesses in `tools/verify/`:

```bash
# 1. Run differential oracle against tsc 7.1.2 or another baseline
#    Writes manifest.json, results.jsonl (with per-step exit, sorted missing/extra, output SHA-256), and report.txt
python3 tools/verify/oracle.py --baseline tsc-7.1.2 --suite own,emit,scenario build/kestrel

# 2. Classify non-same oracle cases into a ranked histogram by unique cases
#    Buckets: missing_code, extra_code, resolution, span_message, ordering, output, exit
python3 tools/verify/classify_oracle_diffs.py .work/verify/oracle/<timestamp>/

# 3. Verify parallel determinism across --singleThreaded, default, and --fast
python3 tools/verify/stress.py build/kestrel

# 4. Run LSP & API protocol differential and multi-edit memory checks
python3 tools/verify/server.py --lsp build/kestrel
python3 tools/verify/server.py build/kestrel --mode editor --edits 60
```

### Active Compatibility Focus
The `188 / 500` remaining `oracle-500` differences against `tsc 7.1.2` represent the primary compatibility backlog, spanning corner-case error-code selection, `tsconfig`/module-resolution diagnostic formatting edge cases, diagnostic span/message parity, and incremental scenario `.tsbuildinfo` edge cases. Running `classify_oracle_diffs.py` on any `oracle.py` output directory produces the exact ranked breakdown of unique cases per failure class.
