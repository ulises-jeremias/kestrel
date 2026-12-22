#!/usr/bin/env python3
"""Multi-competitor counterbalanced benchmark comparison across all 11 TypeScript projects.

Compares Kestrel against tsc 7.1.2, bun check 1.5.0, tsrs 7.1.0 (default & --fast),
ts-rust 0.8.0 (default & --fast), ts-rust PR #215 (default & --fast),
rusty-rattle-cargo (default & --fast), and tsgo.
"""
from __future__ import annotations

import argparse
import ctypes
import json
import random
import re
import signal
import statistics
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import run as bench  # noqa: E402

ERROR_RE = re.compile(r"^(?:(.+?)\((\d+),(\d+)\): )?error (TS\d+)", re.MULTILINE)
FILES_RE = re.compile(r"^Files:\s+(\d+)$", re.MULTILINE)
LINES_RE = re.compile(r"^Lines:\s+(\d+)$", re.MULTILINE)


def default_tools() -> list[str]:
    b = bench.OTHERS_BIN
    specs = []
    candidates = [
        ("tsc-7.1.2", b / "typescript/lib/tsc", []),
        ("bun-1.5.0", b / "bun/bin/bun", []),
        ("tsrs-7.1.0", b / "tsrs/tsrs", []),
        ("tsrs-7.1.0-fast", b / "tsrs/tsrs", ["--fast"]),
        ("ts-rust-0.8.0", b / "ts-rust/lib/tsc", []),
        ("ts-rust-0.8.0-fast", b / "ts-rust/lib/tsc", ["--fast"]),
        ("ts-rust-pr215", b / "ts-rust-pr215", []),
        ("ts-rust-pr215-fast", b / "ts-rust-pr215", ["--fast"]),
        ("rusty-rattle-cargo", b / "rusty-rattle-cargo", []),
        ("rusty-rattle-cargo-fast", b / "rusty-rattle-cargo", ["--fast"]),
        ("tsgo", b / "tsgo", []),
    ]
    for name, path, opts in candidates:
        if path.exists():
            specs.append(f"{name}={path}" + ("," + ",".join(opts) if opts else ""))
    return specs


def build_command(tool: dict, project: str) -> list[str]:
    _, config, _, more = bench.PROJECTS[project]
    if tool["is_bun"]:
        return [tool["path"], "check", "-p", config, *more, "--no-pretty", "--all", "--no-script", *tool["options"]]
    return [tool["path"], "-p", config, "--noEmit", "--incremental", "false", *more, "--pretty", "false", *tool["options"]]


def extract_errors(answer: tuple) -> list[tuple[str, str, str, str]]:
    _, out, err = answer
    return sorted(set(ERROR_RE.findall((out + b"\n" + err).decode(errors="replace"))))


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("tools", nargs="*", metavar="NAME=PATH[,OPTION...]")
    p.add_argument("--runs", type=int, default=24)
    p.add_argument("--seed", type=int, default=20261222)
    p.add_argument("--projects", default=",".join(bench.PROJECTS))
    p.add_argument("--out", type=Path, default=bench.BENCH / "results/others")
    p.add_argument("--dry-run", action="store_true")
    a = p.parse_args()

    tool_specs = a.tools or default_tools()
    if not tool_specs:
        sys.exit("others.py: no tools provided and none found under .work/others/bin")

    tools = {}
    for spec in tool_specs:
        name, _, rest = spec.partition("=")
        path_s, *opts = rest.split(",")
        path = Path(path_s).resolve()
        if not path.exists():
            sys.exit(f"others.py: tool not found: {name} -> {path}")
        tools[name] = {"path": str(path), "options": opts, "is_bun": path.name == "bun"}

    projects = [x for x in a.projects.split(",") if x]
    if a.dry_run:
        print(f"dry-run: {len(tools)} tools x {len(projects)} projects, runs={a.runs}")
        for name, t in tools.items():
            print(f"  {name:24} {t['path']} {t['options']}")
        return 0

    ctypes.CDLL(None).prctl(bench.PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)
    signal.signal(signal.SIGALRM, bench.time_up)
    a.out.mkdir(parents=True, exist_ok=True)
    for name, t in tools.items():
        _, (_, ver, _) = bench.run_once([t["path"], "--version"], bench.ROOT, 10)
        t["version"] = ver.decode(errors="replace").strip().splitlines()[0] if ver else "unknown"

    rng = random.Random(a.seed)
    result = {"time": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "machine": bench.machine_info(), "runs": a.runs, "tools": tools, "projects": {}, "summary": {}}
    first = next(iter(tools))
    for project in projects:
        cwd = bench.BENCH / "repos" / bench.PROJECTS[project][0]
        found = {}
        for name, tool in tools.items():
            _, answer = bench.run_once(build_command(tool, project), cwd, 300)
            mine = found[name] = {"exit": answer[0], "errors": extract_errors(answer), "other_runs": 0, "runs": []}
            if not tool["is_bun"]:
                _, (_, out, _) = bench.run_once([*build_command(tool, project), "--extendedDiagnostics"], cwd, 300)
                txt = out.decode(errors="replace")
                mine["files"] = int(m[1]) if (m := FILES_RE.search(txt)) else None
                mine["lines"] = int(m[1]) if (m := LINES_RE.search(txt)) else None
            ref_errs = found[first]["errors"]
            mine["missing"] = [e for e in ref_errs if e not in mine["errors"]]
            mine["more"] = [e for e in mine["errors"] if e not in ref_errs]

        names = list(tools)
        for i in range(a.runs):
            order = list(names)
            rng.shuffle(order)
            for name in order:
                used, ans = bench.run_once(build_command(tools[name], project), cwd, 300)
                mine = found[name]
                mine["runs"].append(used)
                mine["other_runs"] += (ans[0], extract_errors(ans)) != (mine["exit"], mine["errors"])

        for name, mine in found.items():
            if mine["runs"]:
                mine.update({m: bench.spread([r[m] for r in mine["runs"]]) for m in bench.METRICS})
        result["projects"][project] = found
        (a.out / "result.json").write_text(json.dumps(result, indent=1))

    if a.runs:
        for name in tools:
            ratios = [by[first]["wall"]["median"] / by[name]["wall"]["median"] for by in result["projects"].values()]
            cpu_r = statistics.geometric_mean(by[name]["cpu"]["median"] / by[first]["cpu"]["median"] for by in result["projects"].values())
            rss_r = statistics.geometric_mean(by[name]["rss"]["median"] / by[first]["rss"]["median"] for by in result["projects"].values())
            result["summary"][name] = {"speed_vs_first": statistics.geometric_mean(ratios), "cpu": cpu_r, "rss": rss_r}
            print(f"{name:24} speed={statistics.geometric_mean(ratios):.2f}x, cpu={cpu_r:.2f}, rss={rss_r:.2f}")
        (a.out / "result.json").write_text(json.dumps(result, indent=1))
    return 0


if __name__ == "__main__":
    sys.exit(main())
