#!/usr/bin/env python3
"""Shared rootless execution, binary resolution, and diagnostic comparison helpers for tools/verify."""
from __future__ import annotations

import contextlib
import dataclasses
import hashlib
import os
import posixpath
import re
import resource
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def main_checkout(start: Path | None = None) -> Path:
    """Resolve the main repository checkout even when invoked inside a git worktree."""
    here = start or Path(__file__).resolve()
    cmd = ["git", "-C", str(here.parent if here.is_file() else here), "rev-parse", "--path-format=absolute", "--git-common-dir"]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    common = proc.stdout.strip()
    if proc.returncode == 0 and common.endswith("/.git"):
        return Path(common).parent
    return Path(__file__).resolve().parents[2]


TREE = Path(__file__).resolve().parents[2]
MAIN = main_checkout(TREE)
WORK_VERIFY = MAIN / ".work/verify"
BENCH_REPOS = MAIN / ".work/bench/repos"
OTHERS_BIN = MAIN / ".work/others/bin"
KESTREL_LIBS = MAIN / "lib"

TS_REPO_DEFAULT = Path("/home/ulisesjcf/teamwork_projects/refs/TypeScript")
TS_REPO = Path(os.environ.get("KESTREL_TS_REPO", str(TS_REPO_DEFAULT)))
TS_CASES = TS_REPO / "tsc/testdata/tests/cases"
TS_REF = TS_REPO / "tsc/testdata/baselines/reference"

KNOWN_BINARIES = {
    "tsc": OTHERS_BIN / "typescript/lib/tsc",
    "tsc-7.1.2": OTHERS_BIN / "typescript/lib/tsc",
    "tsgo": OTHERS_BIN / "tsgo",
    "ts-rust-pr215": OTHERS_BIN / "ts-rust-pr215",
    "ts-rust-0.8.0": OTHERS_BIN / "ts-rust/lib/tsc",
    "rusty-rattle-cargo": OTHERS_BIN / "rusty-rattle-cargo",
    "tsrs": OTHERS_BIN / "tsrs/tsrs",
    "bun": OTHERS_BIN / "bun/bin/bun",
}

DIAG_RE = re.compile(r"^(?:(.+?)\((\d+),(\d+)\): )?(error|warning|message) (TS\d+): (.*)$", re.MULTILINE)
EXT_COUNT_RE = re.compile(r"^(Files|Lines|Identifiers|Symbols|Types|Instantiations):\s+(\d+)$", re.MULTILINE)


def digest(data: bytes) -> str:
    return hashlib.blake2b(data, digest_size=12).hexdigest()


def raw(text: str) -> bytes:
    return text.encode("utf-8", "surrogateescape")


def decode_text(data: bytes) -> str:
    return data.decode("utf-8", "surrogateescape")


def bwrap_available() -> bool:
    if shutil.which("bwrap") is None:
        return False
    proc = subprocess.run(["bwrap", "--ro-bind", "/", "/", "--tmpfs", "/tmp", "--", "true"], capture_output=True)
    return proc.returncode == 0


def resolve_binary(spec: str) -> Path:
    """Resolve a competitor name (e.g. 'ts-rust-pr215', 'tsc-7.1.2') or executable path."""
    if spec in KNOWN_BINARIES:
        p = KNOWN_BINARIES[spec]
    else:
        p = Path(spec)
    p = p.resolve()
    if not p.exists() or p.is_dir() or not os.access(p, os.X_OK):
        raise FileNotFoundError(f"Executable not found or not executable: {spec} -> {p}")
    return p


def stage_binary(path: Path, name: str, staging_root: Path | None = None) -> Path:
    """Ensure the binary has lib*.d.ts and loc/ beside it if needed, returning the staged executable path."""
    path = path.resolve()
    if (path.parent / "lib.d.ts").exists():
        return path
    root = (staging_root or (WORK_VERIFY / "staged_bins")) / name
    root.mkdir(parents=True, exist_ok=True)
    lib_src = OTHERS_BIN if (OTHERS_BIN / "lib.d.ts").exists() else KESTREL_LIBS
    for lib_file in lib_src.glob("lib*.d.ts"):
        dst = root / lib_file.name
        if not dst.exists():
            shutil.copy2(lib_file, dst)
    loc_src = lib_src / "loc"
    loc_dst = root / "loc"
    if loc_src.exists() and not loc_dst.exists():
        shutil.copytree(loc_src, loc_dst)
    bin_dst = root / path.name
    src_stat = path.stat()
    dst_stat = bin_dst.stat() if bin_dst.exists() else None
    if dst_stat is None or dst_stat.st_size != src_stat.st_size or dst_stat.st_mtime_ns != src_stat.st_mtime_ns:
        shutil.copy2(path, bin_dst)
        bin_dst.chmod(0o755)
    return bin_dst


@dataclasses.dataclass
class RunResult:
    code: int | str
    stdout: bytes
    stderr: bytes
    files: dict[str, bytes]
    wall_s: float
    peak_rss_kb: int = 0


def snapshot_tree(root: Path) -> dict[str, bytes]:
    out: dict[str, bytes] = {}
    if not root.exists():
        return out
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in (".git", "node_modules"))
        for fname in sorted(filenames):
            fp = Path(dirpath) / fname
            if fp.is_symlink():
                out[str(fp.relative_to(root))] = f"symlink:{os.readlink(fp)}".encode("utf-8", "surrogateescape")
            elif fp.is_file():
                with contextlib.suppress(OSError):
                    out[str(fp.relative_to(root))] = fp.read_bytes()
    return out


def write_tree(root: Path, files: dict[str, bytes | str | tuple[str, str] | None], links: dict[str, str] | None = None) -> None:
    root.mkdir(parents=True, exist_ok=True)
    for rel, content in files.items():
        rel_clean = rel.lstrip("/")
        dst = root / rel_clean
        dst.parent.mkdir(parents=True, exist_ok=True)
        if content is None:
            dst.mkdir(parents=True, exist_ok=True)
        elif isinstance(content, tuple) and content[0] == "link":
            if dst.exists() or dst.is_symlink():
                dst.unlink()
            dst.symlink_to(content[1])
        elif isinstance(content, bytes):
            dst.write_bytes(content)
        else:
            dst.write_bytes(raw(content))
    for rel_link, target in (links or {}).items():
        dst = root / rel_link.lstrip("/")
        dst.parent.mkdir(parents=True, exist_ok=True)
        if dst.exists() or dst.is_symlink():
            dst.unlink()
        dst.symlink_to(target.lstrip("/") if target.startswith("/") else target)


def run_rootless(
    binary: Path,
    args: list[str],
    workdir: Path,
    cwd_rel: str = ".",
    timeout: int = 30,
    env_extra: dict[str, str] | None = None,
    sandbox: str = "auto",
    collect_files: bool = True,
    preexec_fn=None,
) -> RunResult:
    """Execute a compiler binary cleanly in rootless user-space (bwrap or isolated tempdir)."""
    use_bwrap = sandbox == "bwrap" or (sandbox == "auto" and bwrap_available())
    cwd_path = (workdir / cwd_rel.lstrip("/")).resolve()
    cwd_path.mkdir(parents=True, exist_ok=True)

    env = {"PATH": "/usr/bin:/bin", "HOME": str(workdir), "LC_ALL": "C.UTF-8", "TZ": "UTC"}
    if env_extra:
        env.update(env_extra)

    before = snapshot_tree(workdir) if collect_files else {}

    if use_bwrap:
        virtual_work = "/tmp/_case"
        virtual_cwd = posixpath.normpath(posixpath.join(virtual_work, cwd_rel.lstrip("/")))
        cmd = [
            "bwrap",
            "--ro-bind", "/", "/",
            "--dev", "/dev",
            "--proc", "/proc",
            "--tmpfs", "/tmp",
            "--bind", str(workdir), virtual_work,
            "--bind", str(binary.parent), "/tmp/_bin",
            "--unshare-pid",
            "--die-with-parent",
            "--chdir", virtual_cwd,
            "--clearenv",
            "--setenv", "PATH", "/tmp/_bin:/usr/bin:/bin",
            "--setenv", "HOME", "/tmp",
            "--setenv", "LC_ALL", "C.UTF-8",
            "--setenv", "TZ", "UTC",
        ]
        for k, v in (env_extra or {}).items():
            cmd += ["--setenv", k, v]
        cmd += ["--", f"/tmp/_bin/{binary.name}", *args]
        run_cwd = None
        run_env = None
    else:
        cmd = [str(binary), *args]
        run_cwd = str(cwd_path)
        run_env = env

    start = time.perf_counter()
    try:
        proc = subprocess.Popen(
            cmd,
            cwd=run_cwd,
            env=run_env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
            preexec_fn=preexec_fn,
        )
        try:
            out, err = proc.communicate(timeout=timeout)
            code: int | str = proc.returncode
        except subprocess.TimeoutExpired:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            out, err = proc.communicate()
            code = f"timeout:{timeout}s"
    except OSError as exc:
        return RunResult(code=f"oserror:{exc}", stdout=b"", stderr=raw(str(exc)), files={}, wall_s=time.perf_counter() - start)

    wall = time.perf_counter() - start
    emitted: dict[str, bytes] = {}
    if collect_files:
        after = snapshot_tree(workdir)
        for k, v in after.items():
            if k not in before or before[k] != v:
                emitted[k] = v
    return RunResult(code=code, stdout=out, stderr=err, files=emitted, wall_s=wall)


def normalize_output(data: bytes, workdir: Path, virtual_root: str = "/tmp/_case") -> bytes:
    """Normalize tempdir/sandbox paths and timing lines so diagnostics/emit compare cleanly."""
    s = decode_text(data)
    w = str(workdir.resolve())
    s = s.replace(w, "<CASE>").replace(virtual_root, "<CASE>").replace("/case", "<CASE>")
    # Strip extendedDiagnostics wall timings and allocator stats when comparing semantic outputs
    s = re.sub(
        r"^(?:Config|BuildInfo read|Parse|Bind|Check|Emit|Changes compute|Total) time:\s+.*$|^(?:Memory used|Memory allocs):\s+.*$",
        "",
        s,
        flags=re.MULTILINE,
    )
    return raw(s)


def extract_diagnostics(data: bytes, workdir: Path | None = None) -> list[tuple[str, int, int, str, str, str]]:
    s = decode_text(normalize_output(data, workdir) if workdir else data)
    diags = []
    for m in DIAG_RE.finditer(s):
        fpath, line, col, cat, code, msg = m.groups()
        diags.append((fpath or "", int(line or 0), int(col or 0), cat, code, msg.strip()))
    return sorted(diags)


def extract_counts(data: bytes) -> dict[str, int]:
    return {m.group(1).decode(): int(m.group(2)) for m in EXT_COUNT_RE.finditer(data)}


def format_diff(label_a: str, text_a: str, label_b: str, text_b: str, max_lines: int = 80) -> str:
    import difflib
    lines = list(difflib.unified_diff(text_a.splitlines(), text_b.splitlines(), fromfile=label_a, tofile=label_b, lineterm=""))
    return "\n".join(lines[:max_lines])
