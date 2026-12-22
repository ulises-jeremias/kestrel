#!/usr/bin/env python3
"""Held-out TypeScript generalization & controlled semantic mutation harness.

Tests Kestrel against open-source TypeScript workloads NOT in the 11-project
benchmark suite (zod, hono, drizzle-orm, effect, tanstack-query, nestjs) plus
a synthetic type-system stress suite (recursive tuples, distributive conditional
types, mapped key remapping, template literal inference, overload resolution,
CFA narrowing, isolatedDeclarations).

Also runs a controlled semantic mutation verification (--mutate) that injects
genuine type errors into clean TypeScript files and verifies that the compiler
rejects them with the expected TS error codes rather than silently passing.
"""
from __future__ import annotations

import argparse
import dataclasses
import json
import re
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

HELDOUT_DIR = common.WORK_VERIFY / "heldout"
SYNTHETIC_DIR = HELDOUT_DIR / "synthetic-stress"


SYNTHETIC_FILES = {
    "tsconfig.json": json.dumps(
        {
            "compilerOptions": {
                "target": "es2022",
                "module": "nodenext",
                "moduleResolution": "nodenext",
                "strict": True,
                "noUncheckedIndexedAccess": True,
                "exactOptionalPropertyTypes": True,
                "isolatedDeclarations": True,
                "declaration": True,
                "noEmit": True,
                "pretty": False,
            },
            "include": ["src/**/*.ts"],
        },
        indent=2,
    ),
    "src/recursive_tuples.ts": """\
export type BuildTuple<N extends number, Acc extends unknown[] = []> =
  Acc['length'] extends N ? Acc : BuildTuple<N, [...Acc, unknown]>;

export type Add<A extends number, B extends number> =
  [...BuildTuple<A>, ...BuildTuple<B>]['length'];

export const seven: Add<3, 4> = 7;
""",
    "src/conditional_mapped.ts": """\
export type DeepReadonly<T> =
  T extends (...args: never[]) => unknown ? T :
  T extends readonly (infer U)[] ? readonly DeepReadonly<U>[] :
  T extends object ? { readonly [K in keyof T]: DeepReadonly<T[K]> } : T;

export type EventName<S extends string> = `on${Capitalize<S>}`;
export type EventMap<T extends Record<string, unknown>> = {
  [K in keyof T & string as EventName<K>]: (payload: T[K]) => void;
};

export const handlers: EventMap<{ click: number; focus: string }> = {
  onClick: (n: number): void => { void n; },
  onFocus: (s: string): void => { void s; },
};
""",
    "src/overloads_cfa.ts": """\
export function parseValue(x: string): number;
export function parseValue(x: number): string;
export function parseValue(x: string | number): string | number {
  if (typeof x === 'string') return x.length;
  return String(x);
}

export type Shape =
  | { readonly kind: 'circle'; readonly radius: number }
  | { readonly kind: 'rect'; readonly width: number; readonly height: number };

export function area(s: Shape): number {
  switch (s.kind) {
    case 'circle':
      return Math.PI * s.radius * s.radius;
    case 'rect':
      return s.width * s.height;
  }
}

export const a1: number = parseValue('abc');
export const a2: string = parseValue(123);
export const a3: number = area({ kind: 'circle', radius: 2 });
""",
    "src/variance_generics.ts": """\
export interface Producer<out T> { get(): T }
export interface Consumer<in T> { accept(v: T): void }

export interface Animal { readonly name: string }
export interface Dog extends Animal { readonly bark: () => void }

export function useProducer(p: Producer<Animal>): string {
  return p.get().name;
}
export function useConsumer(c: Consumer<Dog>, d: Dog): void {
  c.accept(d);
}

declare const dogProducer: Producer<Dog>;
declare const animalConsumer: Consumer<Animal>;
export const n: string = useProducer(dogProducer);
export const okConsumer: void = useConsumer(animalConsumer, { name: 'Rex', bark: () => {} });
""",
}


@dataclasses.dataclass
class SemanticMutation:
    name: str
    rel_path: str
    target: str
    replacement: str
    expected_code_prefix: str


MUTATIONS = [
    SemanticMutation(
        name="wrong-return-literal",
        rel_path="src/recursive_tuples.ts",
        target="export const seven: Add<3, 4> = 7;",
        replacement="export const seven: Add<3, 4> = 8;",
        expected_code_prefix="TS2322",
    ),
    SemanticMutation(
        name="wrong-template-key",
        rel_path="src/conditional_mapped.ts",
        target="onClick: (n: number): void => { void n; },",
        replacement="onClick: (n: boolean): void => { void n; },",
        expected_code_prefix="TS2322",
    ),
    SemanticMutation(
        name="missing-exhaustive-branch",
        rel_path="src/overloads_cfa.ts",
        target="    case 'rect':\n      return s.width * s.height;",
        replacement="    // removed rect branch",
        expected_code_prefix="TS2366",
    ),
    SemanticMutation(
        name="broken-overload-assign",
        rel_path="src/overloads_cfa.ts",
        target="export const a1: number = parseValue('abc');",
        replacement="export const a1: boolean = parseValue('abc');",
        expected_code_prefix="TS2322",
    ),
]


def setup_heldout() -> None:
    SYNTHETIC_DIR.mkdir(parents=True, exist_ok=True)
    common.write_tree(SYNTHETIC_DIR, SYNTHETIC_FILES)


@dataclasses.dataclass
class Workload:
    name: str
    cwd: Path
    config: str
    extra: list[str]
    expected_errors: int = 0


def discover_workloads() -> list[Workload]:
    setup_heldout()
    items = [
        Workload("synthetic-stress", SYNTHETIC_DIR, "tsconfig.json", []),
    ]
    candidates = [
        ("zod-mini", HELDOUT_DIR / "zod", "packages/mini/tsconfig.json", []),
        ("zod-root", HELDOUT_DIR / "zod", "tsconfig.json", []),
        ("hono-routers", HELDOUT_DIR / "hono", "benchmarks/routers/tsconfig.json", []),
        ("drizzle-orm", HELDOUT_DIR / "drizzle-orm", "drizzle-orm/tsconfig.json", []),
        ("effect-pkg", HELDOUT_DIR / "effect", "packages/effect/tsconfig.json", []),
        ("tanstack-query-root", HELDOUT_DIR / "tanstack-query", "tsconfig.json", []),
        ("nestjs-hello", HELDOUT_DIR / "nestjs", "integration/hello-world/tsconfig.json", []),
    ]
    for name, repo, cfg, extra in candidates:
        if (repo / cfg).exists():
            items.append(Workload(name, repo, cfg, extra))
    return items


def run_mutations(base_bin: Path, ours_bin: Path, sandbox: str) -> list[str]:
    setup_heldout()
    failures: list[str] = []
    # Positive control: unmutated synthetic-stress must have 0 errors on both
    args = ["-p", "tsconfig.json", "--noEmit", "--pretty", "false"]
    rb0 = common.run_rootless(base_bin, args, SYNTHETIC_DIR, ".", timeout=30, sandbox=sandbox, collect_files=False)
    ro0 = common.run_rootless(ours_bin, args, SYNTHETIC_DIR, ".", timeout=30, sandbox=sandbox, collect_files=False)
    if rb0.code != 0 or ro0.code != 0:
        failures.append(f"positive control failed: base={rb0.code} ours={ro0.code}")

    for m in MUTATIONS:
        with tempfile.TemporaryDirectory(prefix=f"kestrel-mut-{m.name}-") as td:
            root = Path(td)
            common.write_tree(root, SYNTHETIC_FILES)
            fp = root / m.rel_path
            orig = fp.read_text()
            if m.target not in orig:
                failures.append(f"mutation {m.name}: target snippet not found in {m.rel_path}")
                continue
            fp.write_text(orig.replace(m.target, m.replacement, 1))
            rb = common.run_rootless(base_bin, args, root, ".", timeout=30, sandbox=sandbox, collect_files=False)
            ro = common.run_rootless(ours_bin, args, root, ".", timeout=30, sandbox=sandbox, collect_files=False)
            db = common.extract_diagnostics(rb.stdout + b"\n" + rb.stderr, root)
            do = common.extract_diagnostics(ro.stdout + b"\n" + ro.stderr, root)
            if ro.code == 0 or not any(d[4] == m.expected_code_prefix for d in do):
                failures.append(f"mutation {m.name}: ours failed to report {m.expected_code_prefix} (exit={ro.code}, diags={do})")
            if db != do:
                failures.append(f"mutation {m.name}: ours diagnostics {do} != baseline {db}")
    return failures


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test")
    p.add_argument("--baseline", default="tsc-7.1.2", help="Reference compiler (default: tsc-7.1.2)")
    p.add_argument("--setup", action="store_true", help="Populate .work/verify/heldout/synthetic-stress and verify list")
    p.add_argument("--list", action="store_true", help="List available held-out workloads")
    p.add_argument("--only", type=re.compile, help="Filter workloads by regex")
    p.add_argument("--mutate", action="store_true", help="Run controlled semantic mutation checks")
    p.add_argument("--sandbox", choices=("auto", "bwrap", "tempdir"), default="auto")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    workloads = discover_workloads()
    if args.only:
        workloads = [w for w in workloads if args.only.search(w.name)]

    if args.setup or args.list or args.dry_run:
        print(f"heldout workloads ({len(workloads)}):")
        for w in workloads:
            print(f"  {w.name:22} {w.cwd / w.config}")
        print(f"semantic mutations ({len(MUTATIONS)}): {[m.name for m in MUTATIONS]}")
        return 0

    if not args.program:
        p.error("program path is required unless --setup, --list, or --dry-run is specified")

    base_bin = common.stage_binary(common.resolve_binary(args.baseline), "heldout-base")
    ours_bin = common.stage_binary(common.resolve_binary(args.program), "heldout-ours")

    failures: list[str] = []
    if args.mutate:
        failures.extend(run_mutations(base_bin, ours_bin, args.sandbox))

    for w in workloads:
        if w.name != "synthetic-stress" and not (w.cwd / "node_modules").exists():
            print(f"SKIP {w.name} (node_modules not installed; synthetic-stress runs standalone)")
            continue
        cmd_args = ["-p", w.config, "--noEmit", "--incremental", "false", "--pretty", "false", *w.extra]
        rb = common.run_rootless(base_bin, cmd_args, w.cwd, ".", timeout=90, sandbox=args.sandbox, collect_files=False)
        ro = common.run_rootless(ours_bin, cmd_args, w.cwd, ".", timeout=90, sandbox=args.sandbox, collect_files=False)
        db = common.extract_diagnostics(rb.stdout + b"\n" + rb.stderr, w.cwd)
        do = common.extract_diagnostics(ro.stdout + b"\n" + ro.stderr, w.cwd)
        if rb.code != ro.code or db != do:
            failures.append(f"workload {w.name}: exit base={rb.code} ours={ro.code}; diags base={len(db)} ours={len(do)}")
        else:
            print(f"PASS {w.name}: exit={ro.code}, diags={len(do)}")

    print(f"generalization: {len(failures)} failures")
    for f in failures:
        print(f"  FAIL: {f}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
