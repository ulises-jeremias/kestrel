#!/usr/bin/env python3
"""Counterbalanced benchmark runner comparing Kestrel (or any compiler) against a baseline on 11 TypeScript projects.

Usage:
  python3 bench/suite/run.py kestrel=build/kestrel --runs 24
  python3 bench/suite/run.py kestrel=build/kestrel --runs 0 --projects trpc-server --modes single
  python3 bench/suite/run.py --aa --runs 12                  # A/A baseline-vs-baseline noise calibration
  python3 bench/suite/run.py --dry-run                      # Validate corpus paths and print commands

Each round executes every binary in a counterbalanced randomized order. Output
(exit code, stdout, stderr) and --extendedDiagnostics work counts must match
the baseline before any speed ratio is reported.
"""
from __future__ import annotations

import argparse
import contextlib
import ctypes
import hashlib
import json
import math
import os
import random
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
from pathlib import Path

def main_checkout(start: Path) -> Path:
    proc = subprocess.run(["git", "-C", str(start), "rev-parse", "--path-format=absolute", "--git-common-dir"], capture_output=True, text=True)
    common = proc.stdout.strip()
    if proc.returncode == 0 and common.endswith("/.git"):
        return Path(common).parent
    return start


TREE = Path(__file__).resolve().parents[2]
ROOT = main_checkout(TREE)
BENCH = ROOT / ".work/bench"
OTHERS_BIN = ROOT / ".work/others/bin"
DEFAULT_BASELINE = OTHERS_BIN / "ts-rust-pr215"
BASELINE_NAME = "baseline"

T3 = ["--composite", "false"]
PROJECTS = {
    "vscode": ("vscode", "src/tsconfig.json", 0, []),
    "sentry": ("sentry", "tsconfig.json", 1, []),
    "playwright": ("playwright", "tsconfig.json", 0, []),
    "typeorm": ("typeorm", "packages/typeorm/tsconfig.bench.json", 0, []),
    "excalidraw": ("excalidraw", "tsconfig.bench.json", 0, []),
    "trpc-server": ("trpc", "packages/server/tsconfig.json", 0, []),
    "t3-server": ("t3code/apps/server", "tsconfig.noeffect.json", 1, T3),
    "t3-web": ("t3code/apps/web", "tsconfig.noeffect.json", 0, T3),
    "t3-mobile": ("t3code/apps/mobile", "tsconfig.noeffect.json", 0, T3),
    "t3-client-runtime": ("t3code/packages/client-runtime", "tsconfig.noeffect.json", 0, T3),
    "t3-shared": ("t3code/packages/shared", "tsconfig.noeffect.json", 0, T3),
}
MODES = {"default": [], "fast": ["--fast"], "single": ["--singleThreaded"]}
METRICS = ("wall", "cpu", "rss")

COUNT_RE = re.compile(rb"^(Files|Lines|Identifiers|Symbols|Types|Instantiations):\s+(\d+)$", re.MULTILINE)
VARIES = {"Symbols": 0.8, "Types": 0.8, "Instantiations": 0}
ERROR_RE = re.compile(rb"^(?:.+\(\d+,\d+\): )?error TS\d+:", re.MULTILINE)
ENV = {"PATH": "/usr/bin:/bin", "HOME": str(Path.home()), "LC_ALL": "C.UTF-8", "TZ": "UTC"}
PR_SET_CHILD_SUBREAPER = 36
WAIT_ALL = 0x40000000


class TimeUp(Exception):
    pass


def time_up(*_):
    raise TimeUp


def adopted():
    while True:
        try:
            yield os.wait4(-1, WAIT_ALL)[2]
        except ChildProcessError:
            return


def run_once(command: list[str], cwd: Path, limit: int):
    with os.fdopen(os.memfd_create("stdout"), "w+b") as out, os.fdopen(os.memfd_create("stderr"), "w+b") as err:
        start = time.perf_counter()
        child = subprocess.Popen(
            command,
            cwd=cwd,
            env=ENV,
            stdin=subprocess.DEVNULL,
            stdout=out,
            stderr=err,
            start_new_session=True,
        )
        used = {}
        try:
            signal.alarm(limit)
            _, status, main_ru = os.wait4(child.pid, 0)
            wall = time.perf_counter() - start
            code = child.returncode = os.waitstatus_to_exitcode(status)
            late = [ru.ru_utime + ru.ru_stime for ru in adopted()]
            used = {
                "wall": wall,
                "cpu": main_ru.ru_utime + main_ru.ru_stime + sum(late),
                "rss": main_ru.ru_maxrss * 1024,
                "user": main_ru.ru_utime,
                "sys": main_ru.ru_stime,
                "late_cpu": sum(late),
                "minor_faults": main_ru.ru_minflt,
                "major_faults": main_ru.ru_majflt,
            }
        except BaseException as exc:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(child.pid, signal.SIGKILL)
            list(adopted())
            child.returncode = -signal.SIGKILL
            if not isinstance(exc, TimeUp):
                raise
            code = f"stopped after {limit} s"
        finally:
            signal.alarm(0)
        out.seek(0)
        err.seek(0)
        return used, (code, out.read(), err.read())


def read_text(path: str | Path) -> str | None:
    try:
        return Path(path).read_text().strip()
    except OSError:
        return None


def cpu_quota() -> float | None:
    group = Path("/sys/fs/cgroup" + (read_text("/proc/self/cgroup") or "").split("::")[-1])
    limits = [limit.split() for folder in (group, *group.parents) if (limit := read_text(folder / "cpu.max"))]
    return min((int(q) / int(p) for q, p in limits if q != "max"), default=None)


def machine_info() -> dict:
    cpuinfo = read_text("/proc/cpuinfo") or ""
    meminfo = read_text("/proc/meminfo") or ""
    cpu = re.search(r"model name\s*: (.*)", cpuinfo)
    mem = dict(re.findall(r"^(\w+):\s+(\d+)", meminfo, re.MULTILINE))
    return {
        "host": os.uname().nodename,
        "kernel": os.uname().release,
        "cpu": cpu[1] if cpu else "unknown",
        "cpus": len(os.sched_getaffinity(0)),
        "cpu_quota": cpu_quota(),
        "memory_gib": round(int(mem.get("MemTotal", 0)) / 2**20, 1),
        "available_gib": round(int(mem.get("MemAvailable", 0)) / 2**20, 1),
        "load": os.getloadavg(),
        "governor": read_text("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"),
        "huge_pages": read_text("/sys/kernel/mm/transparent_hugepage/enabled"),
        "huge_pages_defrag": read_text("/sys/kernel/mm/transparent_hugepage/defrag"),
    }


def cpu_clock():
    stat_txt = read_text("/proc/stat") or ""
    user, nice, system, _, _, irq, softirq, steal = map(int, stat_txt.split()[1:9])
    tick = os.sysconf("SC_CLK_TCK")
    return (user + nice + system + irq + softirq) / tick, sum(os.times()[:4]), steal / tick


def stage_binary(name: str, raw_path: str | Path) -> dict:
    path = Path(raw_path).resolve()
    if not os.access(path, os.X_OK) or path.is_dir():
        sys.exit(f"{name}: no executable at {path}")
    if not (path.parent / "lib.d.ts").exists():
        lib_src = OTHERS_BIN if (OTHERS_BIN / "lib.d.ts").exists() else (ROOT / "lib")
        place = BENCH / "bin" / name
        shutil.rmtree(place, ignore_errors=True)
        place.mkdir(parents=True, exist_ok=True)
        if (lib_src / "loc").exists():
            shutil.copytree(lib_src / "loc", place / "loc")
        for f in (*lib_src.glob("lib*.d.ts"), path):
            shutil.copy2(f, place)
        path = place / path.name
    _, (code, version, _) = run_once([str(path), "--version"], ROOT, 10)
    data = path.read_bytes()
    return {
        "path": str(path),
        "bytes": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
        "version": (version.decode(errors="replace").splitlines() or [f"no version (exit {code})"])[0],
    }


def spread(values: list[float]) -> dict:
    vals = sorted(values)
    low, _, high = statistics.quantiles(vals, n=4, method="inclusive") if len(vals) > 1 else vals * 3
    return {"median": statistics.median(vals), "min": vals[0], "max": vals[-1], "p25": low, "p75": high}


def paired_ratio(base: list[float], mine: list[float]) -> dict:
    ratios = sorted(m / b for b, m in zip(base, mine))
    n, cut = len(ratios), 0
    while 2 * sum(math.comb(n, i) for i in range(cut + 1)) <= 0.05 * 2**n:
        cut += 1
    ends = {"low": ratios[cut - 1], "high": ratios[-cut]} if cut else {}
    return {"ratio": statistics.median(ratios), **ends}


def format_interval(r: dict) -> str:
    return f"{r['ratio']:.3f}" + (f" ({r['low']:.3f} to {r['high']:.3f})" if "low" in r else "")


def other_counts(mode: str, base: dict[str, int], mine: dict[str, int]) -> list[str]:
    def same(c: str) -> bool:
        if mode == "fast" and c in VARIES:
            return mine.get(c, 0) >= VARIES[c] * base[c]
        return mine.get(c, 0) == base[c]

    return [f"{c} {mine.get(c, 0):,} instead of {base[c]:,}" for c in base if not same(c)]


def parse_args():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("binaries", nargs="*", metavar="NAME=PATH", help="Competitor or candidate binary")
    p.add_argument("--baseline", default=str(DEFAULT_BASELINE), metavar="PATH", help="Reference baseline binary")
    p.add_argument("--aa", action="store_true", help="Run baseline against itself to measure A/A host noise")
    p.add_argument("--runs", type=int, default=24, help="Timed counterbalanced rounds (default 24)")
    p.add_argument("--warmup", type=int, default=1, help="Warmup rounds before timing (default 1)")
    p.add_argument("--seed", type=int, default=20261222, help="PRNG seed for counterbalanced round order")
    p.add_argument("--modes", default="default,fast", help=f"Comma-separated subset of {','.join(MODES)}")
    p.add_argument("--projects", default=",".join(PROJECTS), help="Comma-separated subset of 11 projects")
    p.add_argument("--limit", type=int, default=120, metavar="SECONDS")
    p.add_argument("--out", type=Path, help="Output folder (default: .work/bench/results/<time>)")
    p.add_argument("--dry-run", action="store_true", help="Validate project folders and configs without running")
    a = p.parse_args()
    a.modes = [m for m in a.modes.split(",") if m]
    a.projects = [pr for pr in a.projects.split(",") if pr]
    for given, known in ((a.modes, MODES), (a.projects, PROJECTS)):
        if unknown := set(given) - set(known):
            p.error(f"unknown: {', '.join(unknown)}; known: {', '.join(known)}")
    if a.aa and not a.binaries:
        a.binaries = [f"aa_copy={a.baseline}"]
    pairs = [b.partition("=") for b in a.binaries]
    names = [BASELINE_NAME, *(name for name, _, _ in pairs)]
    if not all(path for _, _, path in pairs) or len(set(names)) < len(names):
        p.error(f"each binary needs unique NAME=PATH, and {BASELINE_NAME} is reserved")
    if a.runs < 0 or a.warmup < 1:
        p.error("--runs >= 0 and --warmup >= 1 required")
    a.binaries = {BASELINE_NAME: a.baseline, **{name: path for name, _, path in pairs}}
    return a


def measure(a, binaries: dict, project: str, mode: str, expected, folder: Path, rng: random.Random):
    place, config, _, more = PROJECTS[project]
    arguments = ["-p", config, "--noEmit", "--incremental", "false", *more, "--pretty", "false", *MODES[mode]]
    names = list(binaries)
    found = {name: {"different": 0, "stopped": False, "counts": {}, "other_counts": [], "runs": []} for name in names}
    orders = []
    before = time.perf_counter(), *cpu_clock()
    for i in range(-a.warmup, a.runs):
        order = list(names)
        if i >= 0:
            # Counterbalanced: rotate by round parity + deterministic shuffle for >2 binaries
            if len(order) == 2:
                if i % 2 == 1:
                    order.reverse()
            else:
                rng.shuffle(order)
            orders.append(order)
        for name in order:
            mine = found[name]
            if mine["stopped"]:
                continue
            used, answer = run_once([binaries[name]["path"], *arguments], BENCH / "repos" / place, a.limit)
            expected = expected or answer
            mine["different"] += answer != expected
            mine["stopped"] = answer[0] not in (0, 1, 2)
            if mine["stopped"] or (answer != expected and mine["different"] == 1):
                (folder / f"{project}-expected.txt").write_bytes(f"exit {expected[0]}\n".encode() + expected[1] + expected[2])
                (folder / f"{project}-{mode}-{name}.txt").write_bytes(f"exit {answer[0]}\n".encode() + answer[1] + answer[2])
            if i >= 0 and not mine["stopped"]:
                code, out, err = answer
                used.update(
                    exit=code,
                    errors=len(ERROR_RE.findall(out + b"\n" + err)),
                    stdout_sha256=hashlib.sha256(out).hexdigest(),
                    stderr_sha256=hashlib.sha256(err).hexdigest(),
                )
                mine["runs"].append(used)
    elapsed, busy, own, stolen = (now - then for now, then in zip((time.perf_counter(), *cpu_clock()), before))
    for name, mine in found.items():
        if not mine["stopped"]:
            _, (_, out, _) = run_once([binaries[name]["path"], *arguments, "--extendedDiagnostics"], BENCH / "repos" / place, a.limit)
            mine["counts"] = {c.decode(): int(n) for c, n in COUNT_RE.findall(out)}
            mine["other_counts"] = other_counts(mode, found[BASELINE_NAME]["counts"], mine["counts"])
    return expected, {
        "arguments": arguments,
        "round_orders": orders,
        "exit": expected[0],
        "errors": len(ERROR_RE.findall(expected[1])),
        "other_programs_cpus": max(0.0, busy - own) / max(elapsed, 1e-6),
        "stolen_cpus": stolen / max(elapsed, 1e-6),
        "binaries": found,
    }


def evaluate(entry: dict) -> None:
    base, *rest = entry["binaries"].values()
    for mine in (base, *rest):
        if mine["runs"]:
            mine.update({m: spread([r[m] for r in mine["runs"]]) for m in METRICS})
    for mine in rest:
        if base["runs"] and mine["runs"] and not base["different"] and not mine["different"] and not mine["other_counts"]:
            mine["ratio"] = {m: paired_ratio([r[m] for r in base["runs"]], [r[m] for r in mine["runs"]]) for m in METRICS}


def main() -> int:
    a = parse_args()
    missing = [p for p in a.projects if not (BENCH / "repos" / PROJECTS[p][0] / PROJECTS[p][1]).exists()]
    if missing:
        sys.exit(f"bench/suite/run.py: missing reconstructed repos/configs for: {', '.join(missing)}")

    if a.dry_run:
        print(f"dry-run: {len(a.projects)} projects, modes={a.modes}, runs={a.runs}, binaries={a.binaries}")
        for p in a.projects:
            place, cfg, errs, more = PROJECTS[p]
            print(f"  {p:18} cwd={BENCH / 'repos' / place} cfg={cfg} expected_errors={errs} extra={more}")
        return 0

    ctypes.CDLL(None).prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0)
    signal.signal(signal.SIGALRM, time_up)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda n, _: sys.exit(128 + n))

    binaries = {name: stage_binary(name, path) for name, path in a.binaries.items()}
    folder = (a.out or BENCH / "results" / time.strftime("%Y%m%d-%H%M%S")).resolve()
    folder.mkdir(parents=True, exist_ok=True)
    others = [name for name in binaries if name != BASELINE_NAME]
    rng = random.Random(a.seed)
    result = {
        "time": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "machine": machine_info(),
        "runs": a.runs,
        "warmup": a.warmup,
        "seed": a.seed,
        "binaries": binaries,
        "projects": {},
        "summary": {},
        "problems": [],
    }
    problems = result["problems"]
    for project in a.projects:
        expected, known_errs = None, PROJECTS[project][2]
        for mode in a.modes:
            expected, entry = measure(a, binaries, project, mode, expected, folder, rng)
            evaluate(entry)
            if entry["errors"] != known_errs:
                problems.append(f"{project} {mode}: baseline errors {entry['errors']} != {known_errs}")
            for name, mine in entry["binaries"].items():
                if mine["different"] or mine["stopped"] or mine["other_counts"]:
                    problems.append(f"{project} {mode} {name}: diff={mine['different']} stopped={mine['stopped']} counts={mine['other_counts']}")
            result["projects"].setdefault(project, {})[mode] = entry
            (folder / "result.json").write_text(json.dumps(result, indent=1))

    for mode in a.modes:
        for name in others:
            ratios = [r for proj in result["projects"].values() if (r := proj[mode]["binaries"][name].get("ratio"))]
            if ratios:
                mean = {m: statistics.geometric_mean(r[m]["ratio"] for r in ratios) for m in METRICS}
                faster = sum(r["wall"].get("high", 1) < 1 for r in ratios)
                result["summary"].setdefault(mode, {})[name] = {**mean, "projects": len(ratios), "faster": faster}
                print(f"{mode}: {name}/{BASELINE_NAME} geomean wall={mean['wall']:.3f}, cpu={mean['cpu']:.3f}, rss={mean['rss']:.3f}, faster={faster}/{len(ratios)}")
    (folder / "result.json").write_text(json.dumps(result, indent=1))
    print(f"Results written to {folder}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
