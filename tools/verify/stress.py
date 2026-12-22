#!/usr/bin/env python3
"""Rootless parallel determinism & concurrency stress runner for Kestrel.

Verifies that --singleThreaded, default (4 checkers), and --fast (across varied
checker/worker counts and repeated randomized rounds) produce byte-identical
normalized diagnostics and identical emitted files with zero crashes or hangs.
"""
from __future__ import annotations

import argparse
import os
import random
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402


def build_synthetic_workload(n_files: int = 32, seed: int = 1) -> dict[str, bytes]:
    rng = random.Random(f"stress-{seed}-{n_files}")
    files: dict[str, bytes] = {
        "tsconfig.json": b'{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext","outDir":"out","declaration":true,"pretty":false},"include":["src/**/*"]}\n'
    }
    for i in range(n_files):
        imports = [f"import {{ val{j}, type Pair{j} }} from './f{j}';" for j in range(max(0, i - 3), i) if rng.random() < 0.7]
        err_line = f"export const err{i}: string = {i};\n" if i % 7 == 0 else ""
        body = (
            "\n".join(imports)
            + f"\nexport interface Pair{i}<A, B> {{ a: A; b: B }}\n"
            + f"export type Flip{i}<T> = T extends Pair{i}<infer X, infer Y> ? Pair{i}<Y, X> : never;\n"
            + f"export const val{i}: Pair{i}<number, string> = {{ a: {i}, b: 'f{i}' }};\n"
            + err_line
        )
        files[f"src/f{i}.ts"] = body.encode()
    return files


def check_determinism(binary: Path, cwd: Path, base_args: list[str], rounds: int, sandbox: str, checkers_list: list[int]) -> list[str]:
    failures: list[str] = []
    modes: list[tuple[str, list[str]]] = [
        ("single", ["--singleThreaded"]),
        ("default", []),
        ("fast", ["--fast"]),
    ]
    for c in checkers_list:
        modes.append((f"fast-c{c}", ["--fast", "--checkers", str(c)]))

    reference: tuple[int | str, bytes, dict[str, bytes]] | None = None
    for rnd in range(rounds):
        for mname, mflags in modes:
            res = common.run_rootless(binary, [*base_args, *mflags], cwd, ".", timeout=60, sandbox=sandbox)
            norm = common.normalize_output(res.stdout + b"\n" + res.stderr, cwd)
            snap = (res.code, norm, res.files)
            if reference is None:
                reference = snap
                continue
            ref_code, ref_norm, ref_files = reference
            if res.code != ref_code:
                failures.append(f"round {rnd} {mname}: exit {res.code} != single {ref_code}")
            if norm != ref_norm:
                failures.append(f"round {rnd} {mname}: diagnostics differ from singleThreaded")
            if res.files != ref_files:
                failures.append(f"round {rnd} {mname}: emitted files differ from singleThreaded")
    return failures


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test")
    p.add_argument("--rounds", type=int, default=4, help="Repeated rounds across all concurrency modes")
    p.add_argument("--files", type=int, default=32, help="Synthetic TypeScript module count")
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--checkers", default="1,2,4,8", help="Comma-separated --checkers values for --fast stress")
    p.add_argument("--project", help="Optional benchmark repo project name (e.g. trpc-server, excalidraw)")
    p.add_argument("--emit", action="store_true", help="Also verify emit determinism (JS + .d.ts)")
    p.add_argument("--sandbox", choices=("auto", "bwrap", "tempdir"), default="auto")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    checkers_list = [int(x) for x in args.checkers.split(",") if x.strip()]
    if args.dry_run:
        print(f"dry-run: stress rounds={args.rounds}, files={args.files}, checkers={checkers_list}, emit={args.emit}")
        return 0
    if not args.program:
        p.error("program path is required unless --dry-run is specified")

    binary = common.stage_binary(common.resolve_binary(args.program), "stress-ours")
    start = time.monotonic()

    if args.project:
        mapping = {
            "trpc-server": ("trpc", "packages/server/tsconfig.json", []),
            "excalidraw": ("excalidraw", "tsconfig.bench.json", []),
            "playwright": ("playwright", "tsconfig.json", []),
            "typeorm": ("typeorm", "packages/typeorm/tsconfig.bench.json", []),
            "t3-shared": ("t3code/packages/shared", "tsconfig.noeffect.json", ["--composite", "false"]),
        }
        if args.project not in mapping:
            sys.exit(f"stress.py: unknown project {args.project}")
        folder, cfg, extra = mapping[args.project]
        repo = common.BENCH_REPOS / folder
        base_args = ["-p", cfg, "--noEmit", "--incremental", "false", "--pretty", "false", *extra]
        failures = check_determinism(binary, repo, base_args, args.rounds, args.sandbox, checkers_list)
    else:
        with tempfile.TemporaryDirectory(prefix="kestrel-stress-") as td:
            root = Path(td)
            common.write_tree(root, build_synthetic_workload(args.files, args.seed))
            base_args = ["-p", "tsconfig.json", "--pretty", "false"]
            if not args.emit:
                base_args.append("--noEmit")
            failures = check_determinism(binary, root, base_args, args.rounds, args.sandbox, checkers_list)

    elapsed = time.monotonic() - start
    print(f"stress: completed {args.rounds} rounds in {elapsed:.2f}s; {len(failures)} failures")
    for f in failures[:20]:
        print(f"  FAIL: {f}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
