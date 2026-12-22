#!/usr/bin/env python3
"""Self-tests and rootless end-to-end smoke checks for Kestrel's M8 verification & benchmark harnesses."""
from __future__ import annotations

import io
import py_compile
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
VERIFY = ROOT / "tools/verify"
BENCH_SUITE = ROOT / "bench/suite"

sys.path.insert(0, str(VERIFY))
import common  # noqa: E402
import oracle  # noqa: E402
import server  # noqa: E402
import generalization  # noqa: E402


class VerifyHarnessTests(unittest.TestCase):
    def test_py_compile_all(self):
        scripts = sorted([*VERIFY.glob("*.py"), *BENCH_SUITE.glob("*.py")])
        self.assertGreaterEqual(len(scripts), 9)
        for script in scripts:
            py_compile.compile(str(script), doraise=True)

    def test_cli_help_and_dry_runs(self):
        cmds = [
            [sys.executable, str(VERIFY / "oracle.py"), "--dry-run", "--suite", "own,emit"],
            [sys.executable, str(VERIFY / "limits.py"), "--dry-run"],
            [sys.executable, str(VERIFY / "fuzz.py"), "--dry-run"],
            [sys.executable, str(VERIFY / "garbage.py"), "--dry-run"],
            [sys.executable, str(VERIFY / "stress.py"), "--dry-run"],
            [sys.executable, str(VERIFY / "server.py"), "--dry-run"],
            [sys.executable, str(VERIFY / "generalization.py"), "--dry-run"],
            [sys.executable, str(BENCH_SUITE / "run.py"), "--dry-run"],
            [sys.executable, str(BENCH_SUITE / "others.py"), "--dry-run"],
        ]
        for cmd in cmds:
            proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True)
            self.assertEqual(proc.returncode, 0, f"{cmd} failed:\n{proc.stdout}\n{proc.stderr}")

    def test_ts_test_parser_variants(self):
        sample = (
            b"// @target: es2020, esnext\n"
            b"// @strict: true\n"
            b"// @filename: a.ts\n"
            b"export const a = 1;\n"
            b"// @filename: b.ts\n"
            b"import { a } from './a';\n"
        )
        parsed = oracle.TSTestParser(sample, "sample.ts")
        variants = list(parsed.variants())
        self.assertEqual(len(variants), 2)
        self.assertEqual(len(parsed.parts), 2)

    def test_msgpack_api_framing_roundtrip(self):
        payload = b'{"config":"tsconfig.json"}'
        frame = server.encode_api_tuple(server.MSG_REQUEST, "loadProject", payload)
        mtype, method, decoded = server.decode_api_tuple(io.BytesIO(frame))
        self.assertEqual((mtype, method, decoded), (server.MSG_REQUEST, "loadProject", payload))

    def test_scoreboard_has_7_exact_columns(self):
        sb = (ROOT / "bench/scoreboard.md").read_text()
        header = next(line for line in sb.splitlines() if line.startswith("| Project "))
        cols = [c.strip() for c in header.strip("|").split("|")]
        self.assertEqual(cols, ["Project", "Competitor", "V", "Ratio", "Confidence", "Status", "Bottleneck"])

    def test_rootless_smoke_oracle_generalization_stress(self):
        if not (common.OTHERS_BIN / "ts-rust-pr215").exists() or not (common.OTHERS_BIN / "rusty-rattle-cargo").exists():
            self.skipTest("competitor binaries not staged in .work/others/bin")

        # 1. Oracle own cases (ts-rust-pr215 vs rusty-rattle-cargo)
        p_oracle = subprocess.run(
            [
                sys.executable,
                str(VERIFY / "oracle.py"),
                str(common.OTHERS_BIN / "rusty-rattle-cargo"),
                "--baseline",
                "ts-rust-pr215",
                "--suite",
                "own",
                "--jobs",
                "4",
            ],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(p_oracle.returncode, 0, f"oracle own failed:\n{p_oracle.stdout}\n{p_oracle.stderr}")

        # 2. Held-out synthetic stress + controlled semantic mutations
        p_gen = subprocess.run(
            [
                sys.executable,
                str(VERIFY / "generalization.py"),
                str(common.OTHERS_BIN / "ts-rust-pr215"),
                "--baseline",
                "tsc-7.1.2",
                "--only",
                "synthetic-stress",
                "--mutate",
            ],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(p_gen.returncode, 0, f"generalization failed:\n{p_gen.stdout}\n{p_gen.stderr}")

        # 3. Stress determinism on synthetic multi-file TypeScript project
        p_stress = subprocess.run(
            [
                sys.executable,
                str(VERIFY / "stress.py"),
                str(common.OTHERS_BIN / "ts-rust-pr215"),
                "--rounds",
                "2",
                "--files",
                "8",
                "--checkers",
                "2,4",
            ],
            cwd=str(ROOT),
            capture_output=True,
            text=True,
        )
        self.assertEqual(p_stress.returncode, 0, f"stress failed:\n{p_stress.stdout}\n{p_stress.stderr}")

        # 4. Server LSP + API + editor smoke check (if tsgo exists)
        if (common.OTHERS_BIN / "tsgo").exists():
            p_srv = subprocess.run(
                [
                    sys.executable,
                    str(VERIFY / "server.py"),
                    str(common.OTHERS_BIN / "tsgo"),
                    "--baseline",
                    "tsgo",
                    "--mode",
                    "all",
                    "--edits",
                    "10",
                ],
                cwd=str(ROOT),
                capture_output=True,
                text=True,
            )
            self.assertEqual(p_srv.returncode, 0, f"server failed:\n{p_srv.stdout}\n{p_srv.stderr}")


if __name__ == "__main__":
    unittest.main(verbosity=2)
