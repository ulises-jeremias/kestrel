# Kestrel — Project State (`PROJECT_STATE.md`)

> Persistent state for immediate resumption across autonomous worker sessions.
> **Last Updated:** 2026-12-22 (M0 Complete)

## Repository & Toolchain
- **Public GitHub Repo:** `https://github.com/ulises-jeremias/kestrel` (`main` branch, direct push workflow)
- **Local Repo Path:** `/home/ulisesjcf/.ai-workspace/repos/github.com/ulises-jeremias/kestrel`
- **V Toolchain:** `V 0.5.3 65b0966` (`65b09660c11fd782c1ba6e54e014bfc0c4be1c0f`, upgraded from `4446856` -> `d66e431` -> `65b0966` on 2026-12-26)
- **Host:** Linux `x86_64`, AMD Ryzen 9 5900X (12C/24T), `gcc 16.2.1`, `clang 23.1.7`, `objdump`

## Milestone Status

| Milestone | Status | Summary |
|---|---|---|
| **M0** | **DONE** | Repo created & pushed; `v.mod`, `LICENSE`, `NOTICE.md`, `licenses/*`, `lib/*` (132 TS7 files, SHA-256 verified), `.github/workflows/ci.yml`, `src/main.v`, R1/R2 docs, `bench/micro/` + `v-microbench.md` completed and verified. |
| **M1** | **READY** | Foundation (`src/mem`, `src/diag`, `src/fs`, `tools/diag_gen.v`). Locked choices from M0: packed `[]u64` + `sync.stdatomic` for shared tables, `NodeSlabPool`/`BumpArena` + `FlatMapU32` with explicit `.free()`, `u64` SWAR (`C.memcpy` 8B) for `LineMap`, `-gc boehm -d gc_parallel_mark` default during M1–M6. |
| **M2** | BLOCKED (M1) | Frontend syntax (`src/ast`, `src/scanner`, `src/parser`, `tools/gen_ast.v`). Locked scanner choices from M0: `FIRST[256]` + `u64` SWAR (`C.memcpy` 8B) + `[256]u8` ident table. |
| **M3** | BLOCKED (M1, M2) | Binding & module resolution (`src/binder`, `src/module`). |
| **M4** | BLOCKED (M1–M3) | Type checker & pool (`src/checker`). |
| **M5** | BLOCKED (M1–M4) | Emit & `.tsbuildinfo` (`src/emit`). |
| **M6** | BLOCKED (M1–M5) | Program, `LibSnapshot`, `--build`, `--watch`, CLI (`src/program`, `src/cli`, `src/main.v`). |
| **M7** | BLOCKED (M1–M6) | LSP & programmatic API (`src/lsp`) + multi-edit LeakSanitizer validation for `-gc none`. |
| **M8** | BLOCKED (M6, M7) | Rootless differential verification & held-out mutated generalization. |
| **M9** | BLOCKED (M6–M8) | Competitor benchmarking (11/11 mandatory projects, 24+ rounds), profiling/PGO loop & core docs. |
| **M10** | BLOCKED (M9) | Packaging, release tarballs, branding/site, editor/CI integrations. |

## Next Immediate Action
1. Dispatch **M1** (`src/mem`, `src/diag`, `src/fs`, `tools/diag_gen.v`, `tests/unit/mem_diag_fs`).
2. Dispatch **M2** (`src/ast`, `src/scanner`, `src/parser`, `tools/gen_ast.v`, `tests/unit/syntax`) once M1 core contracts land.
