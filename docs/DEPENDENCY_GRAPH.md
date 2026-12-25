# Kestrel — Milestone & Module Dependency Graph

> **Repository:** `https://github.com/ulises-jeremias/kestrel`
> **Target Language:** Pure V (`V 0.5.3 d66e431`, commit `d66e431e8cfb3037ab2d6b23dd2712a0fb7ca130`)

---

## 1. Milestone Dependency Graph

```text
M0 (Bootstrap, Repo, Provenance, CI, R1/R2 Docs, V 0.5.3 Microbenchmarks)
 │
 ▼
M1 (Foundation: src/mem, src/diag, src/fs, tools/diag_gen.v)
 │
 ├──────────────────────┐
 ▼                      ▼
M2 (Frontend Syntax:    │
    src/ast,            │
    src/scanner,        │
    src/parser,         │
    tools/gen_ast.v)    │
 │                      │
 └──────────┬───────────┘
            ▼
M3 (Binding & Module Resolution: src/binder, src/module)
            │
            ▼
M4 (Type Checker & Pool: src/checker)
            │
            ▼
M5 (Emit & Incremental: src/emit)
            │
            ▼
M6 (Program, LibSnapshot, --build DAG, --watch, CLI: src/program, src/cli, src/main.v)
            │
            ▼
M7 (LSP & Programmatic API: src/lsp)
            │
            ├───────────────────────────────────────────┐
            ▼                                           ▼
M8 (Rootless Differential Verification        M9 (Competitor Benchmarking,
    & Held-out Generalization:                    Optimization Loop & Core Docs:
    tests/diff, tools/verify)                     bench/suite, scoreboard, README)
            │                                           │
            └───────────────────┬───────────────────────┘
                                ▼
                   M10 (Packaging, Branding, CI Recipes:
                        packaging, docs/site, docs/integrations)
```

---

## 2. Module Import Graph (`src/`)

All imports inside `src/<mod>/` use short module names relative to `src/`. External tests and benchmarks under `tests/` and `bench/` use `import src.<mod>`.

```text
src/mem  (zero internal deps; imports only vlib: sync, sync.stdatomic, hash)
 ├──► src/diag (LineMap, Diagnostic, Locale, Formatter)
 ├──► src/fs   (FS interface, OsFS, OverlayFS, tspath, DirCache, FileWatcher)
 │
 ▼
src/ast  (depends on: mem, diag)
 │
 ▼
src/scanner (depends on: mem, diag, ast)
 │
 ▼
src/parser  (depends on: mem, diag, ast, scanner)
 │
 ├──────────────────────────────────────┐
 ▼                                      ▼
src/binder (mem, diag, ast)     src/module (mem, diag, fs, ast, scanner, parser)
 │                                      │
 └──────────────────┬───────────────────┘
                    ▼
               src/checker (mem, diag, fs, ast, scanner, parser, binder, module)
                    │
                    ▼
               src/emit (mem, diag, fs, ast, scanner, parser, binder, module;
                         defines EmitResolver interface + NoCheckerEmitResolver)
                    │
                    ▼
               src/program (mem, diag, fs, ast, scanner, parser, binder, module, checker, emit)
                    │
          ┌─────────┴─────────┐
          ▼                   ▼
     src/lsp              src/cli ◄── src/main.v
```

---

## 3. Critical Cross-Module Contracts

| Contract | Producer | Consumer(s) | Invariant |
|---|---|---|---|
| 32-bit Dense Handles (`NodeId`, `SymbolId`, `TypeId`, `SignatureId`, `FlowId`, `AtomId`, `FileId`) | `src/mem` | All compiler modules | `0` = nil, `1` = empty list/sentinel; zero V-managed heap pointers inside hot arena records |
| Immutable `SourceFileData` AST | `src/parser` / `src/ast` | `binder`, `checker`, `emit`, `program`, `lsp` | Frozen after parse+bind; `emit` allocates synthetic nodes in per-emit `EmitContext` |
| `EmitResolver` interface & `NoCheckerEmitResolver` | `src/emit` (iface), `src/checker` (impl) | `src/emit`, `src/program` | Syntax-only / `--transpileOnly` paths never require checker |
| `--extendedDiagnostics` table | `src/diag`, `src/cli` | `bench/suite`, `tools/verify` | Exact column formatting & counters (`Files:`, `Lines:`, `Memory used:`, etc.) |
| Exit codes (`0`, `1`, `2`, `3`, `4`) | `src/cli` | `tools/verify/oracle.py`, `--build` | Matches TS7 / `typescript-go` exit semantics |
| `--lsp --stdio` vs `--api` | `src/lsp` | `tools/verify/server.py` | `--lsp --stdio`: `Content-Length` JSON-RPC 2.0; `--api`: length-framed MessagePack RPC + `CallbackFS` (JSON-RPC with `--async`) |
