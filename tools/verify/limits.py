#!/usr/bin/env python3
"""Rootless limits, deep-nesting, permissions, symlink, and broken-encoding verification harness."""
from __future__ import annotations

import argparse
import concurrent.futures
import dataclasses
import os
import re
import resource
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402


def around(before: str, middle: str, after: str):
    return lambda n: before * n + middle + after * n


def chain(first: str, link: str, last: str = ""):
    return lambda n: first + link * n + last


def value(make):
    return lambda n: "declare const a: any, f: any;\nexport const x = " + make(n) + ";\n"


def of_type(make):
    return lambda n: "type G<T> = { g: T };\nexport type X = " + make(n) + ";\n"


JSX = "declare namespace JSX { interface IntrinsicElements { a: any } interface Element {} }\ndeclare const React: any;\n"

DEEP = {
    "parens": value(around("(", "1", ")")),
    "arrays": value(around("[", "", "]")),
    "objects": value(around("{a:", "1", "}")),
    "calls": value(around("f(", "1", ")")),
    "arrows": value(around("() => ", "1", "")),
    "sum": value(chain("1", " + 1")),
    "properties": value(chain("a", ".b")),
    "optional": value(chain("a", "?.b")),
    "jsx": lambda n: JSX + "export const x = " + "<a>" * n + "</a>" * n + ";\n",
    "blocks": around("{", "", "}"),
    "ifs": lambda n: "declare const a: any;\n" + "if (a) " * n + ";\n",
    "type-parens": of_type(around("(", "1", ")")),
    "type-arguments": of_type(around("G<", "1", ">")),
    "conditional-types": of_type(around("1 extends 2 ? 1 : ", "2", "")),
    "infer": lambda n: "export type X<T> = " + "".join(f"T extends [infer A{i}, ...infer B{i}] ? " for i in range(n)) + "1" + " : 2" * n + ";\n",
    "indexed-types": lambda n: "interface I { a: I }\nexport type X = I" + "['a']" * n + ";\n",
    "recursive-tuple": lambda n: f"type T<N, A extends 1[] = []> = A['length'] extends N ? A : T<N, [1, ...A]>;\nexport const x: T<{n}> = 1;\n",
    "wide-union": of_type(lambda n: " | ".join(map(str, range(n)))),
    "overloads": lambda n: "".join(f"export function f(a: {i}): {i};\n" for i in range(n)) + "export function f(a: any): any { return a; }\nf('a');\n",
    "open-parens": lambda n: "(" * n,
    "open-braces": lambda n: "{" * n,
    "open-types": lambda n: "type A = " + "A<" * n,
}
TSX = {"jsx"}

DEPTH_DEFAULT = {
    "infer": 14,
    "recursive-tuple": 120,
    "objects": 800,
    "arrows": 800,
    "jsx": 800,
    "wide-union": 1000,
    "overloads": 500,
}

GOOD = "export const a: number = 1;\n"
BAD = "export const a: number = 'a';\n"
CONFIG = '{ "compilerOptions": { "strict": true, "pretty": false }, "include": ["**/*"] }\n'
PROJECT = {"tsconfig.json": CONFIG, "a.ts": GOOD, "b.ts": BAD, "c/d.ts": "import { a } from '../a';\nexport const d = a;\n"}


@dataclasses.dataclass
class LimitCase:
    name: str
    files: dict[str, bytes | str | tuple[str, str] | None]
    args: list[str]
    chmod: dict[str, int] = dataclasses.field(default_factory=dict)
    rlimits: dict[int, tuple[int, int]] = dataclasses.field(default_factory=dict)
    timeout: int = 20


def build_cases(large: bool = False) -> list[LimitCase]:
    cases: list[LimitCase] = []
    strict = ["--noEmit", "--strict", "--pretty", "false"]
    for name, fn in DEEP.items():
        n = DEPTH_DEFAULT.get(name, 2000 if not large else 10000)
        fname = "a.tsx" if name in TSX else "a.ts"
        extra = ["--jsx", "react"] if name in TSX else []
        cases.append(LimitCase(f"deep/{name}", {fname: fn(n)}, [fname, *extra, *strict]))
        cases.append(LimitCase(f"deep/{name}/fast", {fname: fn(n)}, [fname, *extra, *strict, "--fast"]))

    # Rootless rlimits
    cases.append(LimitCase("limit/stack-256k", PROJECT, ["-p", ".", "--noEmit"], rlimits={resource.RLIMIT_STACK: (256 * 1024, 256 * 1024)}))
    cases.append(LimitCase("limit/fsize-0-emit", PROJECT, ["-p", ".", "--outDir", "out"], rlimits={resource.RLIMIT_FSIZE: (0, 0)}))
    cases.append(LimitCase("limit/nofile-16", PROJECT, ["-p", ".", "--noEmit"], rlimits={resource.RLIMIT_NOFILE: (16, 16)}))

    # Rootless permissions (inside isolated temp dirs; cleaned up cleanly before removal)
    cases.append(LimitCase("rights/unreadable-source", PROJECT, ["-p", ".", "--noEmit"], chmod={"a.ts": 0o000}))
    cases.append(LimitCase("rights/unreadable-config", PROJECT, ["-p", ".", "--noEmit"], chmod={"tsconfig.json": 0o000}))
    cases.append(LimitCase("rights/readonly-out", PROJECT, ["-p", ".", "--outDir", "out"], chmod={"out": 0o500}))

    # Symlink & filesystem oddities
    cases.append(LimitCase("links/to-itself", {**PROJECT, "c.ts": ("link", "c.ts")}, ["-p", ".", "--noEmit"]))
    cases.append(LimitCase("links/to-each-other", {**PROJECT, "c.ts": ("link", "d.ts"), "d.ts": ("link", "c.ts")}, ["-p", ".", "--noEmit"]))
    cases.append(LimitCase("links/to-nothing", {**PROJECT, "c.ts": ("link", "missing.ts")}, ["-p", ".", "--noEmit"]))
    cases.append(LimitCase("kinds/folder-as-source", {"a.ts": None}, ["a.ts", "--noEmit"]))
    cases.append(LimitCase("kinds/folder-as-config", {"tsconfig.json": None, "a.ts": GOOD}, ["-p", ".", "--noEmit"]))

    # Encoding & BOM edge cases
    txt = "export const a: number = 'é';\n"
    cases.append(LimitCase("content/empty", {"a.ts": b""}, ["a.ts", "--noEmit", "--pretty", "false"]))
    cases.append(LimitCase("content/utf8-bom", {"a.ts": b"\xef\xbb\xbf" + txt.encode()}, ["a.ts", "--noEmit", "--pretty", "false"]))
    cases.append(LimitCase("content/utf16-le", {"a.ts": b"\xff\xfe" + txt.encode("utf-16-le")}, ["a.ts", "--noEmit", "--pretty", "false"]))
    cases.append(LimitCase("content/nul-bytes", {"a.ts": b"export const a = 1;\x00export const b: number = 'x';\n"}, ["a.ts", "--noEmit", "--pretty", "false"]))
    return cases


def run_limit_case(c: LimitCase, base_bin: Path, ours_bin: Path, sandbox: str) -> dict:
    def make_preexec():
        if not c.rlimits:
            return None
        rlim = dict(c.rlimits)

        def apply():
            for res_id, bounds in rlim.items():
                resource.setrlimit(res_id, bounds)

        return apply

    results = []
    for label, binary in (("baseline", base_bin), ("ours", ours_bin)):
        with tempfile.TemporaryDirectory(prefix=f"kestrel-limit-{label}-") as td:
            root = Path(td)
            common.write_tree(root, c.files)
            for rel, mode in c.chmod.items():
                target = root / rel
                target.mkdir(parents=True, exist_ok=True) if mode & 0o100 or not target.exists() else None
                target.chmod(mode)
            try:
                r = common.run_rootless(
                    binary,
                    c.args,
                    root,
                    ".",
                    timeout=c.timeout,
                    sandbox="tempdir" if c.rlimits or c.chmod else sandbox,
                    preexec_fn=make_preexec(),
                )
            finally:
                for rel in c.chmod:
                    p = root / rel
                    if p.exists():
                        p.chmod(0o755 if p.is_dir() else 0o644)
            results.append((root, r))

    (rb_root, rb), (ro_root, ro) = results
    diffs = []
    if rb.code != ro.code:
        diffs.append(f"exit baseline={rb.code} ours={ro.code}")
    ob = common.normalize_output(rb.stdout + b"\n" + rb.stderr, rb_root)
    oo = common.normalize_output(ro.stdout + b"\n" + ro.stderr, ro_root)
    if ob != oo:
        diffs.append(common.format_diff("baseline", common.decode_text(ob), "ours", common.decode_text(oo), max_lines=40))
    return {"name": c.name, "verdict": "same" if not diffs else "different", "diffs": diffs}


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test")
    p.add_argument("--baseline", default="ts-rust-pr215", help="Reference compiler (default: ts-rust-pr215)")
    p.add_argument("--only", type=re.compile, help="Regex filter on case names")
    p.add_argument("--large", action="store_true", help="Increase nesting depths")
    p.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4))
    p.add_argument("--sandbox", choices=("auto", "bwrap", "tempdir"), default="auto")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    cases = build_cases(large=args.large)
    if args.only:
        cases = [c for c in cases if args.only.search(c.name)]
    if args.dry_run:
        print(f"dry-run: {len(cases)} limit cases")
        for c in cases[:10]:
            print(f"  {c.name}: {c.args}")
        return 0
    if not args.program:
        p.error("program path is required unless --dry-run is specified")

    base_bin = common.stage_binary(common.resolve_binary(args.baseline), "limits-base")
    ours_bin = common.stage_binary(common.resolve_binary(args.program), "limits-ours")
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futs = [pool.submit(run_limit_case, c, base_bin, ours_bin, args.sandbox) for c in cases]
        for fut in concurrent.futures.as_completed(futs):
            results.append(fut.result())
    results.sort(key=lambda r: r["name"])
    failed = [r for r in results if r["verdict"] != "same"]
    print(f"limits: {len(results)} cases, {len(failed)} failed")
    for r in failed[:20]:
        print(f"  FAIL {r['name']}: {r['diffs'][:2]}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
