#!/usr/bin/env python3
"""Rootless differential compiler oracle for Kestrel.

Compares a target compiler (e.g. build/kestrel) against a reference baseline
(default: ts-rust-pr215, or tsc-7.1.2 / tsgo / rusty-rattle-cargo) across:
  - own:      curated edge cases in tools/verify/oracle_cases.txt
  - corpus:   microsoft/TypeScript conformance, compiler & transpile test suites
  - scenario: microsoft/TypeScript Go tsc/tsbuild scenarios
  - emit:     deterministic emit-option & incremental history matrix
  - project:  reconstructed benchmark workspaces (check, emit, mutated errors)

Zero sudo, zero libc.mount, zero systemd-detect-virt: executes cleanly in rootless
bwrap or isolated temporary directories.
"""
from __future__ import annotations

import argparse
import collections
import concurrent.futures
import dataclasses
import hashlib
import itertools
import json
import os
import posixpath
import random
import re
import shlex
import shutil
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

MODES = ("check", "fast", "strict", "emit")
STRINGS = set(
    "locale project outfile outdir rootdir tsbuildinfofile baseurl sourceroot maproot "
    "jsxfactory jsxfragmentfactory jsximportsource reactnamespace declarationdir "
    "ignoredeprecations checkers maxnodemodulejsdepth".split()
)
LISTS = {"lib", "rootdirs", "typeroots", "types", "modulesuffixes", "customconditions"}
ENUMS = {
    "target": "es5 es6 es2015 es2016 es2017 es2018 es2019 es2020 es2021 es2022 es2023 es2024 es2025 es2026 esnext".split(),
    "module": "commonjs amd system umd es6 es2015 es2020 es2022 esnext node16 node18 node20 nodenext preserve".split(),
    "moduleresolution": "node16 nodenext bundler classic node node10".split(),
    "jsx": "preserve react-native react-jsx react-jsxdev react".split(),
    "moduledetection": "auto legacy force".split(),
    "newline": "crlf lf".split(),
}
SAME_VALUE = {"es6": "es2015", "node": "node10"}
CONFIG_ONLY = {
    "composite",
    "rootdirs",
    "disablesourceofprojectreferenceredirect",
    "disablesolutionsearching",
    "disablereferencedprojectload",
}
REMOVED = set(
    "baseurl outfile downleveliteration noimplicitusestrict preservevalueimports "
    "importsnotusedasvalues keyofstringsonly suppressimplicitanyindexerrors "
    "suppressexcesspropertyerrors nostrictgenericchecks".split()
)
RUNNER = set(
    "usecasesensitivefilenames baselinefile includebuiltfile filename libfiles "
    "noimplicitreferences currentdirectory symlink link notypesandsymbols fullemitpaths "
    "reportdiagnostics capturesuggestions typescriptversion allownontsextensions "
    "suppressoutputpathcheck checkorder checkers".split()
)
STRICT = dict.fromkeys(
    "noemit singlethreaded pretty noerrortruncation strict nounusedlocals "
    "nounusedparameters noimplicitreturns nofallthroughcasesinswitch allowjs checkjs "
    "nouncheckedindexedaccess exactoptionalpropertytypes noimplicitoverride "
    "nopropertyaccessfromindexsignature".split(),
    "true",
)
STRICT.update(allowunusedlabels="false", allowunreachablecode="false")
EMIT = dict(noemit="false", sourcemap="true", declaration="true", declarationmap="true")

OPTION_LINE = re.compile(rb"^/{2}\s*@(\w+)\s*:\s*([^\r\n]*)", re.MULTILINE)
LINK_LINE = re.compile(rb"^/{2}\s*@link\s*:\s*([^\r\n]*)\s*->\s*([^\r\n]*)")
JAVASCRIPT = (".js", ".jsx", ".mjs", ".cjs")


@dataclasses.dataclass
class Step:
    args: list[str]
    edits: dict[str, bytes | None] = dataclasses.field(default_factory=dict)
    env: dict[str, str] = dataclasses.field(default_factory=dict)


@dataclasses.dataclass
class Case:
    name: str
    files: dict[str, bytes | str | None]
    steps: list[Step]
    cwd: str = "."
    links: dict[str, str] = dataclasses.field(default_factory=dict)
    project_repo: Path | None = None


def is_removed(name: str, value: str) -> bool:
    v = value.lower()
    if name in REMOVED:
        return True
    if name in ("alwaysstrict", "esmoduleinterop", "allowsyntheticdefaultimports"):
        return v == "false"
    if name in ENUMS and v not in ENUMS[name]:
        return True
    return (name, v) in {
        ("target", "es5"),
        ("module", "amd"),
        ("module", "system"),
        ("module", "umd"),
        ("moduleresolution", "classic"),
        ("moduleresolution", "node"),
        ("moduleresolution", "node10"),
    }


def option_values(name: str, value: str) -> list[str]:
    every, wanted, refused = False, [], []
    for it in value.split(","):
        it = it.strip()
        if it == "*":
            every = True
        elif it[:1] in ("-", "!"):
            refused.append(it[1:])
        elif it:
            wanted.append(it)
    if every:
        wanted += ENUMS.get(name, ["true", "false"])
    values: dict[str, str] = {}
    for it in wanted:
        values.setdefault(SAME_VALUE.get(it.lower(), it.lower()), it)
    for it in refused:
        values.pop(SAME_VALUE.get(it.lower(), it.lower()), None)
    return list(values.values())


def rel_norm(name: str, cwd: str) -> str:
    return posixpath.normpath(posixpath.join(cwd, name.replace("\\", "/"))).lstrip("/")


class TSTestParser:
    def __init__(self, content: bytes, name: str):
        self.name = name
        source = content
        if content[:2] in (b"\xff\xfe", b"\xfe\xff"):
            source = content.decode("utf-16").encode("utf-8", "surrogateescape")
        source = source.removeprefix(b"\xef\xbb\xbf")
        self.settings = {
            common.decode_text(m[1]).lower(): common.decode_text(m[2]).strip().removesuffix(";")
            for m in OPTION_LINE.finditer(source)
        }
        self.links: dict[str, str] = {}
        self.parts: list[tuple[str, bytes]] = []
        self.cwd = "."
        end = b"\r\n" if b"\r\n" in source else b"\n"
        part: str | None = None
        lines: list[bytes] = []
        linked: list[tuple[str, str]] = []
        for line in re.split(rb"\r?\n", source):
            if m := LINK_LINE.match(line):
                self.links[common.decode_text(m[2]).strip()] = common.decode_text(m[1]).strip()
                continue
            m = OPTION_LINE.match(line)
            if not m:
                if lines or line:
                    lines.append(line)
                continue
            key = common.decode_text(m[1]).lower()
            val = common.decode_text(m[2]).strip()
            if key == "currentdirectory":
                self.cwd = val.lstrip("/") or "."
            elif key == "symlink" and part is not None:
                linked += [(it.strip(), part) for it in val.split(",") if it.strip()]
            elif key == "filename":
                if part is not None:
                    self.parts.append((part, end.join(lines)))
                part, lines = val, []
        self.parts.append((posixpath.basename(name), content) if part is None else (part, end.join(lines)))
        self.links.update(linked)

    def variants(self):
        fixed, vary = {}, []
        for name, value in self.settings.items():
            values = [value] if name in (STRINGS | LISTS | RUNNER) else option_values(name, value)
            if len(values) > 1:
                vary.append((name, values))
            elif values:
                fixed[name] = values[0]
        vary.sort()
        for values in itertools.product(*(vals for _, vals in vary)):
            chosen = {name: val for (name, _), val in zip(vary, values)}
            yield ",".join(f"{k}={v.lower()}" for k, v in chosen.items()), {**fixed, **chosen}


def as_flags(options: dict[str, str]) -> list[str]:
    flags: list[str] = []
    for name, value in options.items():
        v = ",".join(it.strip() for it in value.split(",")) if name in LISTS else value
        flags += ["--" + name, v]
    return flags


def own_cases() -> list[Case]:
    cases_path = Path(__file__).with_name("oracle_cases.txt")
    cases: list[Case] = []
    case: Case | None = None
    edits: dict[str, bytes | None] = {}
    content: list[str] | None = None
    cur_path = ""
    for line in cases_path.read_text().splitlines():
        mark, _, rest = line.partition(" ")
        if mark in ("===", "---", "$", "rm", "ln"):
            if content is not None and case is not None:
                target = edits if case.steps else case.files
                target[cur_path] = common.raw("\n".join(content).rstrip("\n") + "\n")
                content = None
        if content is not None:
            content.append(line)
        elif mark == "===":
            case = Case("own/" + rest.strip(), {}, [])
            edits = {}
            cases.append(case)
        elif case is None or not line.strip():
            continue
        elif mark == "---":
            cur_path = rest.strip().lstrip("/")
            content = []
        elif mark == "rm":
            edits[rest.strip().lstrip("/")] = None
        elif mark == "ln":
            to, p = rest.split()
            case.links[p.lstrip("/")] = to
        elif mark == "$":
            case.steps.append(Step(shlex.split(rest), edits))
            edits = {}
    if content is not None and case is not None:
        target = edits if case.steps else case.files
        target[cur_path] = common.raw("\n".join(content).rstrip("\n") + "\n")
    return cases


def corpus_names() -> list[str]:
    if not common.TS_CASES.exists():
        return []
    out: list[str] = []
    for suite, ending in (("compiler", r"\.tsx?$"), ("conformance", r"\.tsx?$"), ("transpile", r"\.[cm]?[tj]sx?$")):
        root = common.TS_CASES / suite
        if not root.exists():
            continue
        for folder, dirs, files in os.walk(root):
            dirs.sort()
            for f in sorted(files):
                if re.search(ending, f):
                    out.append(os.path.relpath(os.path.join(folder, f), common.TS_CASES))
    return out


def corpus_cases_for(name: str, full: bool = False) -> list[Case]:
    path = common.TS_CASES / name
    test = TSTestParser(path.read_bytes(), name)
    files = {rel_norm(part, test.cwd): content for part, content in test.parts}
    links = {rel_norm(link, test.cwd): rel_norm(to, test.cwd) for link, to in test.links.items()}
    config = next((part for part, _ in test.parts if posixpath.basename(part).lower() in ("tsconfig.json", "jsconfig.json")), None)
    parts = [it for it in test.parts if it[0] != config] or test.parts
    last, last_content = parts[-1]
    only_last = "noimplicitreferences" in test.settings or bool(re.search(rb"require\(|reference\spath", last_content))
    roots = [part for part, _ in parts if not part.endswith((".json", ".tsbuildinfo")) and (part == last or not only_last)]
    config_text = files.get(rel_norm(config, test.cwd), b"") if config else b""

    cases: list[Case] = []
    seen = set()
    for variant, options in test.variants():
        target = ["-p", config] if config else roots
        given = {"skipdefaultlibcheck": "true", **{k: v for k, v in options.items() if k not in RUNNER}}
        known = {k: v for k, v in given.items() if k not in CONFIG_ONLY and not is_removed(k, v)}
        emit = {**known, **EMIT}
        if known.get("inlinesourcemap", "").lower() == "true":
            emit.pop("sourcemap", None)
        with_ts = known.get("allowimportingtsextensions", "").lower() == "true" or b"allowImportingTsExtensions" in config_text
        if with_ts and known.get("emitdeclarationonly", "").lower() != "true":
            emit.setdefault("rewriterelativeimportextensions", "true")
        if any(part.endswith(JAVASCRIPT) for part, _ in parts) and "outdir" not in known and b'"outDir"' not in config_text:
            emit["outdir"] = "__out"
        if name.startswith("transpile/"):
            emit.update(isolatedmodules="true", nocheck="true")

        mode_specs = (
            ("check", {**given, "noemit": "true"}),
            ("fast", {**known, "noemit": "true", "fast": "true"}),
            ("strict", {**known, **STRICT}),
            ("emit", emit),
        )
        chosen_mode = MODES[int(common.digest(common.raw(name)), 16) % 4]
        for mode, opts in mode_specs:
            if not full and mode != chosen_mode:
                continue
            args = [*target, *as_flags(opts)]
            key = (mode, tuple(args))
            if key in seen:
                continue
            seen.add(key)
            cname = f"corpus/{name}{f'({variant})' if variant else ''}#{mode}"
            cases.append(Case(cname, files, [Step(args)], cwd=test.cwd, links=links))
    return cases


def emit_matrix_cases(seeds: range) -> list[Case]:
    """Deterministic multi-option & incremental history cases without external state."""
    out: list[Case] = []
    targets = "es2015 es2020 es2022 esnext".split()
    modules = "commonjs es2022 esnext nodenext preserve".split()
    for seed in seeds:
        rng = random.Random(f"emit-matrix-{seed}")
        for idx in range(10):
            tgt = rng.choice(targets)
            mod = rng.choice(modules)
            decl = rng.choice([True, False])
            smap = rng.choice([True, False])
            flags = ["--target", tgt, "--module", mod, "--outDir", "out", "--strict", "true", "--pretty", "false"]
            if decl:
                flags += ["--declaration", "--declarationMap"]
            if smap:
                flags += ["--sourceMap"]
            files = {
                "a.ts": "export interface Box<T> { value: T }\nexport function wrap<T>(x: T): Box<T> { return { value: x }; }\n",
                "b.ts": "import { wrap } from './a';\nexport const n: number = wrap(42).value;\n",
            }
            steps = [
                Step([*flags, "--incremental", "true", "--tsBuildInfoFile", "out/b.tsbuildinfo", "a.ts", "b.ts"]),
                Step(
                    [*flags, "--incremental", "true", "--tsBuildInfoFile", "out/b.tsbuildinfo", "a.ts", "b.ts"],
                    edits={"b.ts": b"import { wrap } from './a';\nexport const n: string = wrap(42).value;\n"},
                ),
            ]
            out.append(Case(f"emit/matrix-{seed}-{idx}", files, steps))
    return out


def scenario_cases(limit: int | None = None) -> list[Case]:
    if not common.TS_REF.exists():
        return []
    out: list[Case] = []
    for folder_name in ("tsc", "tsbuild"):
        base = common.TS_REF / folder_name
        if not base.exists():
            continue
        for p in sorted(base.rglob("*.js")):
            src = common.decode_text(p.read_bytes())
            head = re.match(r"currentDirectory::(/.*)\nuseCaseSensitiveFileNames::true\nInput::\n", src)
            if not head:
                continue
            files: dict[str, bytes | str | None] = {}
            steps: list[Step] = []
            valid = True
            for idx, part in enumerate(re.split(r"^Edit \[\d+\]:: .*\n", src[head.end() :], flags=re.MULTILINE)):
                cmd = re.search(r"^ts(?:c|go)( .*)?$", part, re.MULTILINE)
                if not cmd:
                    valid = False
                    break
                edits: dict[str, bytes | None] = {}
                changes = re.finditer(
                    r"^//// \[([^\]\n]+)\] (?:-> ([^\n]*) )?\*([\w ]+)\* ?\n(.*?)(?=^//// \[|\Z)",
                    part[: cmd.start()].removesuffix("\n"),
                    re.MULTILINE | re.DOTALL,
                )
                for cpath, to, what, content in (m.groups() for m in changes):
                    if to or not cpath.startswith("/"):
                        continue
                    rel = cpath.lstrip("/")
                    if what in ("new", "modified"):
                        edits[rel] = common.raw(content.removesuffix("\n"))
                    elif what == "deleted":
                        edits[rel] = None
                if idx == 0:
                    files = {k: v for k, v in edits.items() if v is not None}
                    edits = {}
                args = (cmd[1] or "").split()
                if any(a in ("--generateTrace", "--generateCpuProfile", "--pprofDir", "-w", "--watch") for a in args):
                    valid = False
                    break
                steps.append(Step([*args, "--pretty", "false"], edits))
            if valid and steps:
                rel_name = str(p.relative_to(common.TS_REF)).removesuffix(".js")
                out.append(Case(f"scenario/{rel_name}", files, steps, cwd=head[1].lstrip("/") or "."))
                if limit and len(out) >= limit:
                    return out
    return out


def project_cases() -> list[Case]:
    specs = [
        ("trpc-server", "trpc", "packages/server/tsconfig.json", []),
        ("typeorm", "typeorm", "packages/typeorm/tsconfig.bench.json", []),
        ("playwright", "playwright", "tsconfig.json", []),
        ("excalidraw", "excalidraw", "tsconfig.bench.json", []),
        ("t3-shared", "t3code/packages/shared", "tsconfig.noeffect.json", ["--composite", "false"]),
    ]
    out: list[Case] = []
    for name, folder, cfg, extra in specs:
        repo = common.BENCH_REPOS / folder
        if not repo.exists():
            continue
        out.append(
            Case(
                f"project/{name}#check",
                {},
                [Step(["-p", cfg, "--noEmit", "--incremental", "false", "--pretty", "false", *extra])],
                project_repo=repo,
            )
        )
    return out


def run_case(
    case: Case,
    base_bin: Path,
    ours_bin: Path,
    limit: int,
    sandbox: str,
    compare_mode: str = "normalized",
) -> dict:
    results = []
    for label, binary in (("baseline", base_bin), ("ours", ours_bin)):
        if case.project_repo is not None:
            res = common.run_rootless(binary, case.steps[0].args, case.project_repo, ".", timeout=limit * 4, sandbox=sandbox, collect_files=False)
            results.append((label, case.project_repo, [res]))
            continue
        with tempfile.TemporaryDirectory(prefix=f"kestrel-oracle-{label}-") as td:
            root = Path(td)
            common.write_tree(root, case.files, case.links)
            step_res: list[common.RunResult] = []
            for step in case.steps:
                for ep, ev in step.edits.items():
                    target = root / ep.lstrip("/")
                    if ev is None:
                        if target.exists():
                            target.unlink()
                    else:
                        target.parent.mkdir(parents=True, exist_ok=True)
                        target.write_bytes(ev)
                r = common.run_rootless(binary, step.args, root, case.cwd, timeout=limit, env_extra=step.env, sandbox=sandbox)
                step_res.append(r)
            results.append((label, root, step_res))

    (_, root_b, steps_b), (_, root_o, steps_o) = results
    diffs: list[str] = []
    evidence: list[dict] = []
    for idx, (rb, ro) in enumerate(zip(steps_b, steps_o)):
        if rb.code != ro.code:
            diffs.append(f"step {idx}: exit code baseline={rb.code} ours={ro.code}")
        ob = common.normalize_output(rb.stdout + b"\n" + rb.stderr, root_b)
        oo = common.normalize_output(ro.stdout + b"\n" + ro.stderr, root_o)
        db = common.extract_diagnostics(ob)
        do = common.extract_diagnostics(oo)
        left, right = collections.Counter(db), collections.Counter(do)
        evidence.append({
            "exit": [rb.code, ro.code],
            "missing": sorted((left - right).elements()),
            "extra": sorted((right - left).elements()),
            "baseline_output": hashlib.sha256(ob).hexdigest(),
            "candidate_output": hashlib.sha256(oo).hexdigest(),
        })
        if compare_mode == "diagnostics":
            if db != do:
                diffs.append(f"step {idx}: diagnostics differ (base={len(db)}, ours={len(do)})")
        else:
            if ob != oo:
                diffs.append(common.format_diff(f"baseline.step{idx}", common.decode_text(ob), f"ours.step{idx}", common.decode_text(oo)))
        if sorted(rb.files.keys()) != sorted(ro.files.keys()):
            diffs.append(f"step {idx}: emitted file list differs: base={sorted(rb.files)} ours={sorted(ro.files)}")
        else:
            for k in sorted(rb.files):
                if rb.files[k] != ro.files[k]:
                    diffs.append(f"step {idx}: emitted file {k} differs ({len(rb.files[k])}B vs {len(ro.files[k])}B)")

    verdict = "same" if not diffs else ("timeout" if any(isinstance(r.code, str) and r.code.startswith("timeout") for r in steps_o) else "different")
    return {"name": case.name, "verdict": verdict, "diffs": diffs[:10], "steps": evidence}


def gather_cases(args) -> list[Case]:
    suites = set(args.suite.split(",")) if args.suite else {"own", "corpus", "scenario", "emit", "project"}
    cases: list[Case] = []
    if "own" in suites:
        cases.extend(own_cases())
    if "emit" in suites:
        seeds = range(args.seed, args.seed + 1)
        cases.extend(emit_matrix_cases(seeds))
    if "scenario" in suites:
        cases.extend(scenario_cases(limit=None if args.full else 100))
    if "project" in suites:
        cases.extend(project_cases())
    if "corpus" in suites:
        names = corpus_names()
        if not args.full and not args.only:
            names = [n for n in names if int(common.digest(common.raw(n)), 16) % 20 == 0]
        for n in names:
            if args.only and not args.only.search(f"corpus/{n}"):
                continue
            cases.extend(corpus_cases_for(n, full=args.full))
    if args.only:
        cases = [c for c in cases if args.only.search(c.name)]
    if args.max_cases and len(cases) > args.max_cases:
        cases = cases[: args.max_cases]
    return cases


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test (e.g. build/kestrel)")
    p.add_argument("--baseline", default="ts-rust-pr215", help="Reference binary name or path (default: ts-rust-pr215)")
    p.add_argument("--suite", help="Comma-separated suites: own,corpus,scenario,emit,project")
    p.add_argument("--full", action="store_true", help="Run all variants and full corpus")
    p.add_argument("--only", type=re.compile, help="Regex filter on case names")
    p.add_argument("--max-cases", type=int, default=0, help="Cap number of executed cases")
    p.add_argument("--seed", type=int, default=0, help="Seed for emit-matrix generator")
    p.add_argument("--jobs", type=int, default=min(8, os.cpu_count() or 4), help="Parallel worker threads")
    p.add_argument("--limit", type=int, default=20, help="Per-step timeout in seconds")
    p.add_argument("--sandbox", choices=("auto", "bwrap", "tempdir"), default="auto")
    p.add_argument("--compare", choices=("normalized", "diagnostics"), default="normalized")
    p.add_argument("--files", nargs=2, metavar=("CASE_REGEX", "DIR"), help="Materialize matching case into DIR and exit")
    p.add_argument("--dry-run", action="store_true", help="List selected cases without running compilers")
    args = p.parse_args()

    cases = gather_cases(args)
    if args.files:
        rx = re.compile(args.files[0])
        match = next((c for c in cases if rx.search(c.name)), None)
        if not match:
            sys.exit(f"oracle.py: no case matching {args.files[0]}")
        out_dir = Path(args.files[1]).resolve()
        common.write_tree(out_dir, match.files, match.links)
        for s in match.steps:
            print(f"cd {out_dir / match.cwd} && tsc {shlex.join(s.args)}")
        return 0

    if args.dry_run:
        counts = collections.Counter(c.name.split("/")[0] for c in cases)
        print(f"dry-run: {len(cases)} cases selected: {dict(counts)}")
        for c in cases[:10]:
            print(f"  {c.name}: {c.steps[0].args if c.steps else []}")
        return 0

    if not args.program:
        p.error("program path is required unless --dry-run or --files is used")

    base_bin = common.stage_binary(common.resolve_binary(args.baseline), "oracle-base")
    ours_bin = common.stage_binary(common.resolve_binary(args.program), "oracle-ours")

    out_dir = common.WORK_VERIFY / "oracle" / time.strftime("%Y%m%d-%H%M%S")
    out_dir.mkdir(parents=True, exist_ok=True)
    manifest = {
        "cases": [c.name for c in cases],
        "compare": args.compare,
        "seed": args.seed,
        "baseline_sha256": hashlib.sha256(base_bin.read_bytes()).hexdigest(),
        "candidate_sha256": hashlib.sha256(ours_bin.read_bytes()).hexdigest(),
    }
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futs = [pool.submit(run_case, c, base_bin, ours_bin, args.limit, args.sandbox, args.compare) for c in cases]
        for fut in concurrent.futures.as_completed(futs):
            results.append(fut.result())

    results.sort(key=lambda r: r["name"])
    (out_dir / "results.jsonl").write_text("\n".join(json.dumps(r) for r in results) + "\n")
    summary = collections.Counter(r["verdict"] for r in results)
    failed = [r for r in results if r["verdict"] != "same"]
    report_lines = [f"Oracle summary ({len(results)} cases): {dict(summary)}"]
    for r in failed[:40]:
        report_lines.append(f"FAIL {r['name']}: {r['verdict']}")
        for d in r["diffs"][:3]:
            report_lines.append(f"  {d[:300]}")
    (out_dir / "report.txt").write_text("\n".join(report_lines) + "\n")
    print("\n".join(report_lines[:40]))
    print(f"Report: {out_dir / 'report.txt'}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
