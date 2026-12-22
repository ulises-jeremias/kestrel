#!/usr/bin/env python3
"""Rootless self-contained TypeScript fuzzer & differential oracle.

Generates deterministic random TypeScript modules, multi-file projects, and
mutated corpus cases from a seed, comparing a target compiler against a
reference baseline across default, --fast, --singleThreaded, and emit modes.
"""
from __future__ import annotations

import argparse
import concurrent.futures
import json
import os
import random
import re
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

TYPES = ["string", "number", "boolean", "bigint", "symbol", "unknown", "never", "void", "null", "undefined"]


def gen_type(rng: random.Random, depth: int = 0) -> str:
    if depth >= 3 or rng.random() < 0.45:
        return rng.choice(TYPES)
    kind = rng.randrange(6)
    if kind == 0:
        return f"({gen_type(rng, depth + 1)} | {gen_type(rng, depth + 1)})"
    if kind == 1:
        return f"({gen_type(rng, depth + 1)} & {{ tag{rng.randrange(4)}: number }})"
    if kind == 2:
        return f"[{gen_type(rng, depth + 1)}, {gen_type(rng, depth + 1)}]"
    if kind == 3:
        return f"Array<{gen_type(rng, depth + 1)}>"
    if kind == 4:
        return f"{{ readonly k{rng.randrange(5)}: {gen_type(rng, depth + 1)}; opt?: {gen_type(rng, depth + 1)} }}"
    return f"(x: {gen_type(rng, depth + 1)}) => {gen_type(rng, depth + 1)}"


def gen_expr(rng: random.Random, names: list[str], depth: int = 0) -> str:
    if depth >= 3 or rng.random() < 0.5:
        choice = rng.randrange(5)
        if choice == 0:
            return str(rng.randrange(-50, 50))
        if choice == 1:
            return f'"{rng.choice(["a", "b", "kestrel", "hello"])}"'
        if choice == 2:
            return rng.choice(["true", "false", "null", "undefined"])
        if choice == 3 and names:
            return rng.choice(names)
        return f"{{ k0: {rng.randrange(10)} }}"
    kind = rng.randrange(5)
    if kind == 0:
        return f"[{gen_expr(rng, names, depth + 1)}, {gen_expr(rng, names, depth + 1)}]"
    if kind == 1:
        return f"({gen_expr(rng, names, depth + 1)} ? {gen_expr(rng, names, depth + 1)} : {gen_expr(rng, names, depth + 1)})"
    if kind == 2:
        return f"(({gen_expr(rng, names, depth + 1)}) as {gen_type(rng, depth + 1)})"
    if kind == 3:
        return f"((v: {gen_type(rng, depth + 1)}) => v)"
    return f"({gen_expr(rng, names, depth + 1)} satisfies {gen_type(rng, depth + 1)})"


def gen_module(rng: random.Random, mod_idx: int, imports: list[str]) -> str:
    lines: list[str] = []
    for imp in imports:
        lines.append(f"import {{ val_{imp}, type Box_{imp} }} from './mod_{imp}';")
    lines.append(f"export interface Box_{mod_idx}<T> {{ readonly value: T; tag?: string; }}")
    lines.append(
        f"export type Cond_{mod_idx}<T> = T extends Array<infer U> ? Box_{mod_idx}<U> : "
        f"T extends string ? {{ s: T }} : {gen_type(rng)};"
    )
    names: list[str] = []
    for i in range(rng.randrange(3, 8)):
        t = gen_type(rng)
        e = gen_expr(rng, names)
        vname = f"v_{mod_idx}_{i}"
        lines.append(f"export const {vname}: {t} = {e};")
        names.append(vname)
    lines.append(f"export const val_{mod_idx}: Box_{mod_idx}<{gen_type(rng)}> = {{ value: {gen_expr(rng, names)} }};")
    lines.append(
        f"export function fn_{mod_idx}<T extends {gen_type(rng)}>(x: T | null): number {{\n"
        f"  if (x === null) return 0;\n"
        f"  if (typeof x === 'string') return x.length;\n"
        f"  return {rng.randrange(1, 100)};\n"
        f"}}"
    )
    return "\n".join(lines) + "\n"


def make_case(seed: int, index: int) -> tuple[str, dict[str, bytes], list[str]]:
    rng = random.Random(f"kestrel-fuzz-{seed}-{index}")
    n_mods = rng.randrange(1, 5)
    strict = rng.choice([True, False])
    target = rng.choice(["es2020", "es2022", "esnext"])
    module = rng.choice(["commonjs", "esnext", "nodenext", "preserve"])
    cfg = {
        "compilerOptions": {
            "target": target,
            "module": module,
            "moduleResolution": "nodenext" if module == "nodenext" else "bundler",
            "strict": strict,
            "noUncheckedIndexedAccess": rng.choice([True, False]),
            "exactOptionalPropertyTypes": rng.choice([True, False]),
            "pretty": False,
        }
    }
    mode = rng.choice(["default", "fast", "single", "emit"])
    files: dict[str, bytes] = {"tsconfig.json": json.dumps(cfg, indent=2).encode()}
    for m in range(n_mods):
        deps = [str(k) for k in range(m) if rng.random() < 0.6]
        files[f"src/mod_{m}.ts"] = gen_module(rng, m, deps).encode()
    if mode == "emit":
        args = ["-p", "tsconfig.json", "--outDir", "dist", "--declaration", "--sourceMap", "--pretty", "false"]
    elif mode == "fast":
        args = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false", "--fast"]
    elif mode == "single":
        args = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false", "--singleThreaded"]
    else:
        args = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false"]
    return f"fuzz/{seed}/{index}#{mode}", files, args


def run_one(case_tuple: tuple[str, dict[str, bytes], list[str]], base_bin: Path, ours_bin: Path, sandbox: str, keep_dir: Path) -> dict:
    name, files, args = case_tuple
    results = []
    for label, binary in (("baseline", base_bin), ("ours", ours_bin)):
        with tempfile.TemporaryDirectory(prefix=f"kestrel-fuzz-{label}-") as td:
            root = Path(td)
            common.write_tree(root, files)
            res = common.run_rootless(binary, args, root, ".", timeout=20, sandbox=sandbox)
            results.append((root, res))
    (rb_root, rb), (ro_root, ro) = results
    diffs = []
    if rb.code != ro.code:
        diffs.append(f"exit baseline={rb.code} ours={ro.code}")
    db = common.extract_diagnostics(rb.stdout + b"\n" + rb.stderr, rb_root)
    do = common.extract_diagnostics(ro.stdout + b"\n" + ro.stderr, ro_root)
    if db != do:
        diffs.append(f"diagnostics differ: base={db[:3]} ours={do[:3]}")
    if sorted(rb.files) != sorted(ro.files):
        diffs.append(f"emitted files differ: base={sorted(rb.files)} ours={sorted(ro.files)}")
    if diffs:
        save_dir = keep_dir / name.replace("/", "_").replace("#", "_")
        common.write_tree(save_dir, files)
        (save_dir / "args.json").write_text(json.dumps(args))
        (save_dir / "diff.txt").write_text("\n".join(diffs) + "\n")
    return {"name": name, "verdict": "same" if not diffs else "different", "diffs": diffs}


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test")
    p.add_argument("--baseline", default="ts-rust-pr215")
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--count", type=int, default=50, help="Number of cases when --seconds is 0")
    p.add_argument("--seconds", type=float, default=0.0, help="Run continuously for N seconds if > 0")
    p.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    p.add_argument("--sandbox", choices=("auto", "bwrap", "tempdir"), default="auto")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    if args.dry_run:
        sample = [make_case(args.seed, i) for i in range(min(5, args.count))]
        print(f"dry-run: fuzz seed={args.seed}, count={args.count}")
        for name, files, cargs in sample:
            print(f"  {name}: files={sorted(files)}, args={cargs}")
        return 0

    if not args.program:
        p.error("program path is required unless --dry-run is specified")

    base_bin = common.stage_binary(common.resolve_binary(args.baseline), "fuzz-base")
    ours_bin = common.stage_binary(common.resolve_binary(args.program), "fuzz-ours")
    keep_dir = common.WORK_VERIFY / "fuzz" / str(args.seed)
    keep_dir.mkdir(parents=True, exist_ok=True)

    results = []
    deadline = time.monotonic() + args.seconds if args.seconds > 0 else None
    idx = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        pending = set()
        while True:
            while len(pending) < args.jobs * 2 and ((deadline is None and idx < args.count) or (deadline is not None and time.monotonic() < deadline)):
                pending.add(pool.submit(run_one, make_case(args.seed, idx), base_bin, ours_bin, args.sandbox, keep_dir))
                idx += 1
            if not pending:
                break
            done, pending = concurrent.futures.wait(pending, return_when=concurrent.futures.FIRST_COMPLETED)
            for fut in done:
                results.append(fut.result())

    failed = [r for r in results if r["verdict"] != "same"]
    print(f"fuzz: {len(results)} cases run, {len(failed)} failed")
    for r in failed[:20]:
        print(f"  FAIL {r['name']}: {r['diffs'][:2]}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
