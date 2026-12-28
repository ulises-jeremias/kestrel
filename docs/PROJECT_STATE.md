# Kestrel — Project Architecture & Subsystem Status (`PROJECT_STATE.md`)

> Current engineering snapshot for `main @ c2ef637` (`2026-12-26`).

## Repository & Toolchain
- **Public GitHub Repo:** `https://github.com/ulises-jeremias/kestrel` (`main` branch)
- **V Toolchain:** `V 0.5.3 f6e6698` (`f6e66989b943d1865bd68d0e5db27c5a57758348`, upgraded from `4446856` -> `d66e431` -> `65b0966` -> `f6e6698` on 2026-12-28)
- **Host:** Linux `x86_64`, AMD Ryzen 9 5900X (12C/24T), `gcc 16.2.1`, `clang 23.1.7`, `objdump`

## Subsystem Status

| Subsystem | Package(s) | Status | Notes |
|---|---|---|---|
| **Foundation** | `src/mem`, `src/diag`, `src/fs`, `tools/diag_gen.v` | **Implemented** | Unmanaged `NodeSlabPool`/`BumpArena`, `FlatMapU32`, `SharedMap64`, `LineMap` SWAR, 132 TS7 lib/loc bundles. |
| **Frontend Syntax** | `src/ast`, `src/scanner`, `src/parser`, `tools/gen_ast.v` | **Implemented** | Compact 32-bit handle AST, `FIRST[256]` + SWAR/SIMD scanner, recursive-descent TS/JSX/JSDoc/JSON parser. |
| **Binding & Modules** | `src/binder`, `src/module` | **Implemented** | Control-flow graph construction, JSONC/`tsconfig.json` loader, `package.json` & resolver caches. |
| **Type Checker** | `src/checker` | **Implemented** | Per-worker type store, structural relation cache, work-stealing `--fast` checking, shared `.d.ts` caches. |
| **Emit & Incremental** | `src/emit` | **Implemented** | JS/JSX, `.d.ts`, VLQ source maps, and `.tsbuildinfo` incremental emit (`10/10` parity). |
| **CLI & Build Graph** | `src/program`, `src/cli`, `src/main.v` | **Implemented** | `LibSnapshot`, `--build` composite DAG, `--watch`, `tsc`-compatible CLI & `--extendedDiagnostics`. |
| **LSP & Compiler API** | `src/lsp` | **Implemented** | JSON-RPC `--lsp --stdio`/`--pipe`, MessagePack `--api`, incremental snapshot reclamation (`+1.75 MiB` / 100 edits). |
| **Differential & Bench** | `tools/verify`, `bench/` | **Active** | `92/92` unit/acceptance suites, `26/26` `-race` suites, `310/500` `oracle-500` parity, preliminary 11-repo PGO telemetry ahead of 24-round quiet-host suite. |
| **Branding & Website** | `assets/`, `site/` | **Implemented** | Redesigned falcon mascot SVG/PNG and interactive benchmark showcase (`site/`). |
