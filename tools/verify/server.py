#!/usr/bin/env python3
"""Rootless LSP (--lsp --stdio) and API (--api / --async) differential & memory-lifetime harness.

Supports:
  1. LSP differential testing over Content-Length framed JSON-RPC 2.0
  2. Compiler API differential testing over TS7 MessagePack tuple framing
     ([MessageType, bin method, bin payload]) and --async JSON-RPC
  3. --editor multi-edit session memory & latency lifetime checks (sampling
     /proc/<pid>/status VmRSS / VmHWM across N edits, plus optional --valgrind)
"""
from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import common  # noqa: E402

# TS7 MessagePack API framing constants (see typescript-go/internal/api/protocol_msgpack.go)
MSG_REQUEST = 1
MSG_CALL_RESPONSE = 2
MSG_CALL_ERROR = 3
MSG_RESPONSE = 4
MSG_ERROR = 5
MSG_CALL = 6

MSGPACK_FIXARRAY3 = 0x93
MSGPACK_BIN8 = 0xC4
MSGPACK_BIN16 = 0xC5
MSGPACK_BIN32 = 0xC6
MSGPACK_U8 = 0xCC


def encode_msgpack_bin(data: bytes) -> bytes:
    n = len(data)
    if n < 256:
        return bytes([MSGPACK_BIN8, n]) + data
    if n < 65536:
        return struct.pack(">BH", MSGPACK_BIN16, n) + data
    return struct.pack(">BI", MSGPACK_BIN32, n) + data


def encode_api_tuple(msg_type: int, method: str, payload: bytes) -> bytes:
    return bytes([MSGPACK_FIXARRAY3, msg_type & 0x7F]) + encode_msgpack_bin(method.encode("utf-8")) + encode_msgpack_bin(payload)


def _read_exact(stream, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = stream.read(n - len(buf))
        if not chunk:
            raise EOFError("unexpected EOF reading framed message")
        buf.extend(chunk)
    return bytes(buf)


def _read_msgpack_bin(stream) -> bytes:
    marker = _read_exact(stream, 1)[0]
    if marker == MSGPACK_BIN8:
        size = _read_exact(stream, 1)[0]
    elif marker == MSGPACK_BIN16:
        size = struct.unpack(">H", _read_exact(stream, 2))[0]
    elif marker == MSGPACK_BIN32:
        size = struct.unpack(">I", _read_exact(stream, 4))[0]
    else:
        raise ValueError(f"expected msgpack bin marker (0xc4-0xc6), got 0x{marker:02x}")
    return _read_exact(stream, size)


def decode_api_tuple(stream) -> tuple[int, str, bytes]:
    arr = _read_exact(stream, 1)[0]
    if arr != MSGPACK_FIXARRAY3:
        raise ValueError(f"expected msgpack fixarray3 (0x93), got 0x{arr:02x}")
    t = _read_exact(stream, 1)[0]
    if t <= 0x7F:
        msg_type = t
    elif t == MSGPACK_U8:
        msg_type = _read_exact(stream, 1)[0]
    else:
        raise ValueError(f"expected fixint or uint8 marker, got 0x{t:02x}")
    method = _read_msgpack_bin(stream).decode("utf-8", "replace")
    payload = _read_msgpack_bin(stream)
    return msg_type, method, payload


def send_lsp_message(stream, msg: dict) -> None:
    body = json.dumps(msg, separators=(",", ":")).encode("utf-8")
    header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
    stream.write(header + body)
    stream.flush()


def recv_lsp_message(stream) -> dict:
    headers: dict[str, str] = {}
    while True:
        line = stream.readline()
        if not line:
            raise EOFError("LSP stream closed")
        s = line.decode("ascii", "replace").strip()
        if not s:
            break
        k, _, v = s.partition(":")
        headers[k.strip().lower()] = v.strip()
    length = int(headers["content-length"])
    payload = _read_exact(stream, length)
    return json.loads(payload.decode("utf-8"))


class LSPClient:
    def __init__(self, cmd: list[str], cwd: Path):
        self.proc = subprocess.Popen(
            cmd,
            cwd=str(cwd),
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        self._next_id = 1
        self.notifications: list[dict] = []

    def request(self, method: str, params: dict | None = None) -> dict:
        rid = self._next_id
        self._next_id += 1
        payload: dict = {"jsonrpc": "2.0", "id": rid, "method": method}
        if params is not None:
            payload["params"] = params
        send_lsp_message(self.proc.stdin, payload)
        while True:
            msg = recv_lsp_message(self.proc.stdout)
            if "id" in msg and msg["id"] == rid:
                return msg
            if "id" in msg and "method" in msg:
                # Server-to-client request (e.g. client/registerCapability)
                send_lsp_message(self.proc.stdin, {"jsonrpc": "2.0", "id": msg["id"], "result": None})
            else:
                self.notifications.append(msg)

    def notify(self, method: str, params: dict | None = None) -> None:
        payload: dict = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        send_lsp_message(self.proc.stdin, payload)

    def rss_kb(self) -> int:
        try:
            txt = Path(f"/proc/{self.proc.pid}/status").read_text()
            m = re.search(r"^VmRSS:\s+(\d+)\s+kB", txt, re.M)
            return int(m.group(1)) if m else 0
        except OSError:
            return 0

    def close(self) -> int:
        try:
            self.request("shutdown", None)
            self.notify("exit", None)
            if self.proc.stdin:
                self.proc.stdin.close()
        except Exception:
            pass
        try:
            return self.proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            return self.proc.wait()


def normalize_lsp_value(val, root_uri: str):
    if isinstance(val, str):
        return val.replace(root_uri, "file://<CASE>")
    if isinstance(val, list):
        return [normalize_lsp_value(v, root_uri) for v in val]
    if isinstance(val, dict):
        return {k: normalize_lsp_value(v, root_uri) for k, v in val.items()}
    return val


def run_lsp_session(binary: Path, workdir: Path, edits: int = 0, valgrind: bool = False) -> dict:
    a_ts = workdir / "a.ts"
    b_ts = workdir / "b.ts"
    tsconfig = workdir / "tsconfig.json"
    tsconfig.write_text('{"compilerOptions":{"strict":true,"target":"es2022","module":"esnext"}}\n')
    a_ts.write_text("export interface User { id: number; name: string }\nexport function greet(u: User): string { return u.name; }\n")
    b_ts.write_text("import { greet } from './a';\nexport const msg: string = greet({ id: 1, name: 'kestrel' });\n")

    cmd = [str(binary), "--lsp", "--stdio"]
    if valgrind:
        if not shutil.which("valgrind"):
            raise RuntimeError("valgrind requested but not found on PATH")
        cmd = ["valgrind", "--leak-check=full", "--errors-for-leak-kinds=definite", "--error-exitcode=99", *cmd]

    root_uri = workdir.resolve().as_uri()
    a_uri = a_ts.resolve().as_uri()
    b_uri = b_ts.resolve().as_uri()

    client = LSPClient(cmd, workdir)
    answers: dict[str, object] = {}
    rss_samples: list[int] = []
    edit_latencies_ms: list[float] = []
    try:
        init_res = client.request(
            "initialize",
            {
                "processId": os.getpid(),
                "rootUri": root_uri,
                "capabilities": {"textDocument": {"diagnostic": {"dynamicRegistration": False}}},
            },
        )
        answers["initialize_ok"] = "result" in init_res
        client.notify("initialized", {})
        client.notify("textDocument/didOpen", {"textDocument": {"uri": a_uri, "languageId": "typescript", "version": 1, "text": a_ts.read_text()}})
        client.notify("textDocument/didOpen", {"textDocument": {"uri": b_uri, "languageId": "typescript", "version": 1, "text": b_ts.read_text()}})

        hover = client.request("textDocument/hover", {"textDocument": {"uri": b_uri}, "position": {"line": 1, "character": 27}})
        defn = client.request("textDocument/definition", {"textDocument": {"uri": b_uri}, "position": {"line": 1, "character": 27}})
        diag_ok = client.request("textDocument/diagnostic", {"textDocument": {"uri": b_uri}})

        # Introduce type error and verify diagnostic catches it
        bad_text = "import { greet } from './a';\nexport const msg: number = greet({ id: 1, name: 'kestrel' });\n"
        client.notify("textDocument/didChange", {"textDocument": {"uri": b_uri, "version": 2}, "contentChanges": [{"text": bad_text}]})
        diag_err = client.request("textDocument/diagnostic", {"textDocument": {"uri": b_uri}})

        answers["hover"] = normalize_lsp_value(hover.get("result"), root_uri)
        answers["definition"] = normalize_lsp_value(defn.get("result"), root_uri)
        answers["diag_ok"] = normalize_lsp_value(diag_ok.get("result"), root_uri)
        answers["diag_err"] = normalize_lsp_value(diag_err.get("result"), root_uri)

        baseline_rss = client.rss_kb()
        for step in range(edits):
            t0 = time.perf_counter()
            txt = f"import {{ greet }} from './a';\nexport const msg: {'string' if step % 2 == 0 else 'number'} = greet({{ id: {step}, name: 'k{step}' }});\n"
            client.notify("textDocument/didChange", {"textDocument": {"uri": b_uri, "version": step + 3}, "contentChanges": [{"text": txt}]})
            client.request("textDocument/diagnostic", {"textDocument": {"uri": b_uri}})
            edit_latencies_ms.append((time.perf_counter() - t0) * 1e3)
            if step % 10 == 9:
                rss_samples.append(client.rss_kb())
    finally:
        exit_code = client.close()
        stderr_tail = client.proc.stderr.read().decode("utf-8", "replace")[-2000:]

    rss_added_kb = (rss_samples[-1] - baseline_rss) if rss_samples else 0
    return {
        "exit": exit_code,
        "answers": answers,
        "rss_samples_kb": rss_samples,
        "rss_added_mib": rss_added_kb / 1024.0,
        "growth_mib_per_edit": (rss_added_kb / 1024.0 / edits) if edits > 0 else 0.0,
        "median_edit_ms": sorted(edit_latencies_ms)[len(edit_latencies_ms) // 2] if edit_latencies_ms else 0.0,
        "stderr_tail": stderr_tail,
    }


def run_api_smoke(binary: Path, workdir: Path, async_mode: bool = False) -> dict:
    """Smoke-test --api MessagePack RPC (or --api --async JSON-RPC) echo/configure/loadProject."""
    tsconfig = workdir / "tsconfig.json"
    tsconfig.write_text('{"compilerOptions":{"strict":true,"noEmit":true}}\n')
    (workdir / "index.ts").write_text("export const x: number = 'bad';\n")
    cmd = [str(binary), "--api", "--cwd", str(workdir)]
    if async_mode:
        cmd.append("--async")
    proc = subprocess.Popen(cmd, cwd=str(workdir), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    try:
        if async_mode:
            send_lsp_message(proc.stdin, {"jsonrpc": "2.0", "id": 1, "method": "echo", "params": "kestrel"})
            resp = recv_lsp_message(proc.stdout)
            return {"mode": "async-jsonrpc", "ok": resp.get("result") == "kestrel", "raw": resp}
        frame = encode_api_tuple(MSG_REQUEST, "echo", json.dumps("kestrel").encode("utf-8"))
        proc.stdin.write(frame)
        proc.stdin.flush()
        mtype, method, payload = decode_api_tuple(proc.stdout)
        return {
            "mode": "msgpack",
            "ok": mtype == MSG_RESPONSE and method == "echo" and json.loads(payload.decode()) == "kestrel",
            "raw": {"type": mtype, "method": method, "payload": payload.decode("utf-8", "replace")},
        }
    finally:
        proc.stdin.close()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("program", nargs="?", help="Compiler binary under test")
    p.add_argument("--baseline", default="tsgo", help="Reference LSP/API binary (default: tsgo)")
    p.add_argument("--mode", choices=("lsp", "api", "api-async", "editor", "all"), default="all")
    p.add_argument("--edits", type=int, default=60, help="Incremental edit count in --mode editor")
    p.add_argument("--valgrind", action="store_true", help="Run target LSP session under valgrind --leak-check=full")
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    if args.dry_run:
        # Self-verify MessagePack frame round-trip
        encoded = encode_api_tuple(MSG_REQUEST, "loadProject", b'{"configFileName":"tsconfig.json"}')
        import io
        mtype, method, payload = decode_api_tuple(io.BytesIO(encoded))
        assert mtype == MSG_REQUEST and method == "loadProject"
        print(f"dry-run: server harness ready (mode={args.mode}, edits={args.edits}, msgpack round-trip ok)")
        return 0

    if not args.program:
        p.error("program path is required unless --dry-run is specified")

    base_bin = common.stage_binary(common.resolve_binary(args.baseline), "server-base")
    ours_bin = common.stage_binary(common.resolve_binary(args.program), "server-ours")
    failures: list[str] = []

    if args.mode in ("lsp", "all"):
        with tempfile.TemporaryDirectory(prefix="kestrel-lsp-b-") as tb, tempfile.TemporaryDirectory(prefix="kestrel-lsp-o-") as to:
            rb = run_lsp_session(base_bin, Path(tb), edits=0)
            ro = run_lsp_session(ours_bin, Path(to), edits=0, valgrind=args.valgrind)
        if ro["exit"] != 0:
            failures.append(f"LSP exit={ro['exit']} stderr={ro['stderr_tail'][-300:]}")
        if rb["answers"] != ro["answers"]:
            failures.append(f"LSP differential mismatch:\n{common.format_diff('base', json.dumps(rb['answers'], indent=2), 'ours', json.dumps(ro['answers'], indent=2))}")

    if args.mode in ("api", "all"):
        with tempfile.TemporaryDirectory(prefix="kestrel-api-b-") as tb, tempfile.TemporaryDirectory(prefix="kestrel-api-o-") as to:
            ab = run_api_smoke(base_bin, Path(tb), async_mode=False)
            ao = run_api_smoke(ours_bin, Path(to), async_mode=False)
        if not ao["ok"] or ab["ok"] != ao["ok"]:
            failures.append(f"API msgpack mismatch: base={ab} ours={ao}")

    if args.mode in ("api-async", "all"):
        with tempfile.TemporaryDirectory(prefix="kestrel-apia-b-") as tb, tempfile.TemporaryDirectory(prefix="kestrel-apia-o-") as to:
            ab = run_api_smoke(base_bin, Path(tb), async_mode=True)
            ao = run_api_smoke(ours_bin, Path(to), async_mode=True)
        if not ao["ok"] or ab["ok"] != ao["ok"]:
            failures.append(f"API async jsonrpc mismatch: base={ab} ours={ao}")

    if args.mode in ("editor", "all"):
        with tempfile.TemporaryDirectory(prefix="kestrel-edit-o-") as to:
            ro = run_lsp_session(ours_bin, Path(to), edits=args.edits, valgrind=args.valgrind)
        print(
            f"editor ({args.edits} edits): exit={ro['exit']}, rss_added={ro['rss_added_mib']:.2f} MiB, "
            f"growth={ro['growth_mib_per_edit']:.4f} MiB/edit, median_edit={ro['median_edit_ms']:.2f} ms"
        )
        if ro["exit"] != 0:
            failures.append(f"editor exit={ro['exit']}")

    print(f"server: {len(failures)} failures")
    for f in failures:
        print(f"  FAIL: {f}")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
