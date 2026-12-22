#!/usr/bin/env python3
"""Rootless malformed/garbage input fuzzer for Kestrel.

Mutates TypeScript sources, tsconfig.json, package.json, @args response files,
and .tsbuildinfo caches at the byte level and compares crash/error behavior
against the reference baseline.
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

PIECES = [
    *b"\0 \xff \xc3 \xed\xa0\x80 \xef\xbb\xbf \xff\xfe \" ' ` `${ } { ( ) [ ] < > </ /> /* */ // \\ \\u \\u{110000} ?. ??= => **".split(b" "),
    *b"0 1 -1 0x 1e999 1_ 1n 99999999999999999999 NaN Infinity true false null undefined any never unknown".split(),
    *b"async await abstract declare export default import satisfies infer keyof typeof readonly enum namespace".split(),
    b"\r\n",
    b"\x00\x00",
    b"/// <reference path='",
    b"<<<<<<< a\n=======\n>>>>>>> b\n",
]

OPTION_NAMES = [
    ("strict", "BOOLEAN"),
    ("noEmit", "BOOLEAN"),
    ("target", "STRING"),
    ("module", "STRING"),
    ("moduleResolution", "STRING"),
    ("jsx", "STRING"),
    ("declaration", "BOOLEAN"),
    ("sourceMap", "BOOLEAN"),
    ("outDir", "STRING"),
    ("rootDir", "STRING"),
    ("allowJs", "BOOLEAN"),
    ("checkJs", "BOOLEAN"),
    ("isolatedModules", "BOOLEAN"),
    ("verbatimModuleSyntax", "BOOLEAN"),
    ("erasableSyntaxOnly", "BOOLEAN"),
    ("noUncheckedIndexedAccess", "BOOLEAN"),
    ("exactOptionalPropertyTypes", "BOOLEAN"),
    ("incremental", "BOOLEAN"),
    ("composite", "BOOLEAN"),
    ("fast", "BOOLEAN"),
    ("singleThreaded", "BOOLEAN"),
]

SEED_SOURCES = [
    b"export const a: number = 1;\n",
    b"export function f<T>(x: T): T[] { return [x]; }\n",
    b"export const c = <div id='x'>hi</div>;\n",
    b"import { x } from './missing';\nexport const y: string = x;\n",
]


def mutate_bytes(rng: random.Random, data: bytes) -> bytes:
    for _ in range(rng.choice([1, 1, 2, 3, 5])):
        n = len(data)
        i = rng.randrange(n + 1)
        j = min(n, i + rng.choice([1, 2, 4, 16]))
        op = rng.randrange(6)
        if op <= 1:
            data = data[:i] + rng.choice(PIECES) + data[i:]
        elif op == 2:
            data = data[:i] + rng.choice(PIECES) + data[j:]
        elif op == 3:
            data = data[:i] + data[j:]
        elif op == 4 and i < n:
            data = data[:i] + bytes([data[i] ^ (1 << rng.randrange(8))]) + data[i + 1 :]
        else:
            data = data[:i] + data[i:j] * rng.choice([2, 4, 16]) + data[j:]
    return data[:32_000]


def make_garbage_case(seed: int, index: int) -> tuple[str, dict[str, bytes], list[str]]:
    rng = random.Random(f"kestrel-garbage-{seed}-{index}")
    kind = rng.choice(["source", "config", "package", "response", "buildinfo"])
    if kind == "source":
        ext = rng.choice([".ts", ".tsx", ".js", ".d.ts"])
        base = rng.choice(SEED_SOURCES)
        files = {f"a{ext}": mutate_bytes(rng, base)}
        args = [f"a{ext}", "--ignoreConfig", "--noEmit", "--pretty", "false"]
    elif kind == "config":
        cfg = {
            "compilerOptions": {
                k: rng.choice([True, False, None, 0, -1, "esnext", "bogus", [], {}])
                for k, _ in rng.sample(OPTION_NAMES, rng.randrange(1, 5))
            },
            "include": rng.choice([["**/*"], ["a.ts", "missing/**"], 123, None]),
            "extends": rng.choice(["./base.json", "./tsconfig.json", "./missing.json", ["a", "b"], None]),
        }
        raw_cfg = json.dumps(cfg).encode()
        if rng.random() < 0.4:
            raw_cfg = mutate_bytes(rng, raw_cfg)
        files = {
            "tsconfig.json": raw_cfg,
            "base.json": b'{"compilerOptions":{"strict":true}}',
            "a.ts": rng.choice(SEED_SOURCES),
        }
        args = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false"]
    elif kind == "package":
        pkg = {
            "name": rng.choice(["p", "", None, 42]),
            "exports": rng.choice([".", {".": {"types": "./index.d.ts"}}, {".": None}, []]),
            "types": rng.choice(["./index.d.ts", "", 5]),
        }
        files = {
            "tsconfig.json": b'{"compilerOptions":{"module":"nodenext","moduleResolution":"nodenext","noEmit":true}}',
            "a.ts": b"import { x } from 'p';\nexport const y: string = x;\n",
            "node_modules/p/package.json": mutate_bytes(rng, json.dumps(pkg).encode()) if rng.random() < 0.4 else json.dumps(pkg).encode(),
            "node_modules/p/index.d.ts": b"export declare const x: number;\n",
        }
        args = ["-p", "tsconfig.json", "--pretty", "false"]
    elif kind == "response":
        resp = mutate_bytes(rng, b"--noEmit --strict --pretty false a.ts")
        files = {"args": resp, "a.ts": rng.choice(SEED_SOURCES)}
        args = ["@args"]
    else:
        binfo = mutate_bytes(rng, b'{"version":"7.2.0","program":{"fileNames":["./a.ts"],"options":{"strict":true}}}')
        files = {
            "tsconfig.json": b'{"compilerOptions":{"incremental":true,"outDir":"out","noEmit":true}}',
            "out/tsconfig.tsbuildinfo": binfo,
            "a.ts": rng.choice(SEED_SOURCES),
        }
        args = ["-p", "tsconfig.json", "--pretty", "false"]
    return f"garbage/{kind}/{seed}-{index}", files, args


def run_one(case: tuple[str, dict[str, bytes], list[str]], base_bin: Path, ours_bin: Path, sandbox: str, save_root: Path) -> dict:
    name, files, args = case
    results = []
    for label, binary in (("baseline", base_bin), ("ours", ours_bin)):
        with tempfile.TemporaryDirectory(prefix=f"kestrel-garbage-{label}-") as td:
            root = Path(td)
            common.write_tree(root, files)
            res = common.run_rootless(binary, args, root, ".", timeout=15, sandbox=sandbox, collect_files=False)
            results.append((root, res))
    (rb_root, rb), (ro_root, ro) = results
    diffs = []
    if isinstance(ro.code, int) and ro.code < 0 and not (isinstance(rb.code, int) and rb.code < 0):
        diffs.append(f"ours crashed with signal {-ro.code} (baseline exit={rb.code})")
    elif rb.code != ro.code:
        diffs.append(f"exit baseline={rb.code} ours={ro.code}")
    ob = common.normalize_output(rb.stdout + b"\n" + rb.stderr, rb_root)
    oo = common.normalize_output(ro.stdout + b"\n" + ro.stderr, ro_root)
    if ob != oo:
        diffs.append(common.format_diff("baseline", common.decode_text(ob), "ours", common.decode_text(oo), max_lines=30))
    if diffs:
        d = save_root / name.replace("/", "_")
        common.write_tree(d, files)
        (d / "args.json").write_text(json.dumps(args))
        (d / "why.txt").write_text("\n".join(diffs) + "\n")
    return {"name": name, "verdict": "same" if not diffs else "different", "diffs": diffs}


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test")
    p.add_argument("--baseline", default="ts-rust-pr215")
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--count", type=int, default=50)
    p.add_argument("--seconds", type=float, default=0.0)
    p.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    p.add_argument("--sandbox", choices=("auto", "bwrap", "tempdir"), default="auto")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    if args.dry_run:
        sample = [make_garbage_case(args.seed, i) for i in range(min(5, args.count))]
        print(f"dry-run: garbage seed={args.seed}, count={args.count}")
        for name, files, cargs in sample:
            print(f"  {name}: files={sorted(files)}, args={cargs}")
        return 0

    if not args.program:
        p.error("program path is required unless --dry-run is specified")

    base_bin = common.stage_binary(common.resolve_binary(args.baseline), "garbage-base")
    ours_bin = common.stage_binary(common.resolve_binary(args.program), "garbage-ours")
    save_root = common.WORK_VERIFY / "garbage"
    save_root.mkdir(parents=True, exist_ok=True)

    results = []
    deadline = time.monotonic() + args.seconds if args.seconds > 0 else None
    idx = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        pending = set()
        while True:
            while len(pending) < args.jobs * 2 and ((deadline is None and idx < args.count) or (deadline is not None and time.monotonic() < deadline)):
                pending.add(pool.submit(run_one, make_garbage_case(args.seed, idx), base_bin, ours_bin, args.sandbox, save_root))
                idx += 1
            if not pending:
                break
            done, pending = concurrent.futures.wait(pending, return_when=concurrent.futures.FIRST_COMPLETED)
            for fut in done:
                results.append(fut.result())

    failed = [r for r in results if r["verdict"] != "same"]
    print(f"garbage: {len(results)} cases run, {len(failed)} differed")
    for r in failed[:20]:
        print(f"  FAIL {r['name']}: {r['diffs'][:2]}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
