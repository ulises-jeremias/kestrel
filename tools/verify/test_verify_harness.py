#!/usr/bin/env python3
"""Unit tests for tools/verify/oracle.py, classify_oracle_diffs.py, and bench/suite/run.py."""
from __future__ import annotations

import hashlib
import importlib.util
import io
import json
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest import mock

VERIFY_DIR = Path(__file__).resolve().parent
ROOT_DIR = VERIFY_DIR.parents[1]
sys.path.insert(0, str(VERIFY_DIR))

import classify_oracle_diffs  # noqa: E402
import common  # noqa: E402
import oracle  # noqa: E402


def _load_bench_run():
    spec = importlib.util.spec_from_file_location("bench_suite_run", ROOT_DIR / "bench/suite/run.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class VerifyHarnessTests(unittest.TestCase):
    def test_oracle_run_case_records_step_evidence(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            base = tmp / "base.sh"
            ours = tmp / "ours.sh"
            base.write_text(
                "#!/bin/sh\n"
                "echo 'a.ts(1,5): error TS2322: Type string is not assignable to number.'\n"
                "echo 'a.ts(2,1): error TS2304: Cannot find name foo.'\n"
                "echo 'console.log(1);' > out.js\n"
                "exit 2\n"
            )
            ours.write_text(
                "#!/bin/sh\n"
                "echo 'a.ts(1,9): error TS2322: Type string is not assignable to number.'\n"
                "echo 'a.ts(3,1): error TS2307: Cannot find module bar.'\n"
                "echo 'console.log(2);' > out.js\n"
                "exit 1\n"
            )
            base.chmod(0o755)
            ours.chmod(0o755)

            case = oracle.Case(
                name="own/mock",
                files={"a.ts": "let x: number = 'a';"},
                steps=[oracle.Step(args=["a.ts"])],
            )
            res = oracle.run_case(case, base, ours, limit=10, sandbox="tempdir", compare_mode="normalized")
            self.assertEqual(res["verdict"], "different")
            self.assertEqual(len(res["steps"]), 1)
            step = res["steps"][0]
            self.assertEqual(step["exit"], [2, 1])
            self.assertEqual(len(step["baseline_output"]), 64)
            self.assertEqual(len(step["candidate_output"]), 64)
            self.assertNotEqual(step["baseline_output"], step["candidate_output"])

            missing_codes = [d[4] for d in step["missing"]]
            extra_codes = [d[4] for d in step["extra"]]
            self.assertIn("TS2322", missing_codes)
            self.assertIn("TS2304", missing_codes)
            self.assertIn("TS2322", extra_codes)
            self.assertIn("TS2307", extra_codes)

    def test_oracle_main_writes_manifest_and_classifier_reads_dir(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            base = tmp / "base_bin"
            ours = tmp / "ours_bin"
            for p, msg, code in (
                (base, "a.ts(1,1): error TS2322: bad\n", 2),
                (ours, "a.ts(1,1): error TS7006: extra\n", 2),
            ):
                p.write_text(f"#!/bin/sh\nprintf %s '{msg}'\nexit {code}\n")
                p.chmod(0o755)
            # Ensure stage_binary treats tmp as having lib.d.ts so it does not copy .work/others
            (tmp / "lib.d.ts").write_text("// stub\n")

            mock_case = oracle.Case(
                name="own/mock-manifest",
                files={"a.ts": "let x = 1;"},
                steps=[oracle.Step(args=["a.ts"])],
            )
            verify_root = tmp / "verify_out"
            with (
                mock.patch.object(common, "WORK_VERIFY", verify_root),
                mock.patch.object(oracle, "gather_cases", return_value=[mock_case]),
                mock.patch.object(sys, "argv", ["oracle.py", "--baseline", str(base), "--sandbox", "tempdir", "--seed", "7", str(ours)]),
                redirect_stdout(io.StringIO()),
            ):
                rc = oracle.main()
            self.assertEqual(rc, 1)

            dirs = list((verify_root / "oracle").iterdir())
            self.assertEqual(len(dirs), 1)
            ev_dir = dirs[0]
            manifest = json.loads((ev_dir / "manifest.json").read_text())
            self.assertEqual(manifest["cases"], ["own/mock-manifest"])
            self.assertEqual(manifest["compare"], "normalized")
            self.assertEqual(manifest["seed"], 7)
            self.assertEqual(manifest["baseline_sha256"], hashlib.sha256(base.read_bytes()).hexdigest())
            self.assertEqual(manifest["candidate_sha256"], hashlib.sha256(ours.read_bytes()).hexdigest())

            buf = io.StringIO()
            with redirect_stdout(buf):
                crc = classify_oracle_diffs.main([str(ev_dir), "--json"])
            self.assertEqual(crc, 0)
            classified = json.loads(buf.getvalue())
            cats = {r["category"]: r["unique_cases"] for r in classified["category_histogram"]}
            self.assertEqual(cats, {"extra_code": 1, "missing_code": 1})

    def test_classify_oracle_diffs_all_seven_categories_ranked_by_unique_cases(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            ev_dir = Path(td)
            h_base = hashlib.sha256(b"base").hexdigest()
            h_cand = hashlib.sha256(b"cand").hexdigest()
            records = [
                {"name": "ok/1", "verdict": "same", "diffs": [], "steps": [{"exit": [0, 0], "missing": [], "extra": [], "baseline_output": h_base, "candidate_output": h_base}]},
                {
                    "name": "case/missing-and-exit",
                    "verdict": "different",
                    "diffs": ["step 0: exit code baseline=2 ours=0"],
                    "steps": [{"exit": [2, 0], "missing": [["a.ts", 1, 1, "error", "TS2322", "bad"]], "extra": [], "baseline_output": h_base, "candidate_output": h_cand}],
                },
                {
                    "name": "case/missing-2",
                    "verdict": "different",
                    "diffs": [],
                    "steps": [{"exit": [2, 2], "missing": [["a.ts", 1, 1, "error", "TS2322", "bad"], ["b.ts", 2, 1, "error", "TS2322", "bad2"]], "extra": [], "baseline_output": h_base, "candidate_output": h_cand}],
                },
                {
                    "name": "case/extra",
                    "verdict": "different",
                    "diffs": [],
                    "steps": [{"exit": [2, 2], "missing": [], "extra": [["a.ts", 1, 1, "error", "TS7006", "implicit any"]], "baseline_output": h_base, "candidate_output": h_cand}],
                },
                {
                    "name": "case/resolution",
                    "verdict": "different",
                    "diffs": [],
                    "steps": [{"exit": [2, 2], "missing": [["a.ts", 1, 1, "error", "TS2307", "Cannot find module x"]], "extra": [], "baseline_output": h_base, "candidate_output": h_cand}],
                },
                {
                    "name": "case/span-msg",
                    "verdict": "different",
                    "diffs": [],
                    "steps": [{"exit": [2, 2], "missing": [["a.ts", 1, 5, "error", "TS2345", "msg A"]], "extra": [["a.ts", 1, 9, "error", "TS2345", "msg B"]], "baseline_output": h_base, "candidate_output": h_cand}],
                },
                {
                    "name": "case/ordering",
                    "verdict": "different",
                    "diffs": ["--- baseline.step0\n+++ ours.step0\n@@ -1,2 +1,2 @@\n-a.ts(1,1): error TS1005: a\n+b.ts(2,1): error TS1005: b\n-b.ts(2,1): error TS1005: b\n+a.ts(1,1): error TS1005: a"],
                    "steps": [{"exit": [2, 2], "missing": [], "extra": [], "baseline_output": h_base, "candidate_output": h_cand}],
                },
                {
                    "name": "case/output-emit",
                    "verdict": "different",
                    "diffs": ["step 0: emitted file out.js differs (10B vs 12B)"],
                    "steps": [{"exit": [0, 0], "missing": [], "extra": [], "baseline_output": h_base, "candidate_output": h_base}],
                },
            ]
            (ev_dir / "results.jsonl").write_text("\n".join(json.dumps(r) for r in records) + "\n")
            (ev_dir / "manifest.json").write_text(json.dumps({"cases": [r["name"] for r in records], "compare": "normalized", "seed": 0, "baseline_sha256": h_base, "candidate_sha256": h_cand}))

            summary = classify_oracle_diffs.classify_evidence(ev_dir)
            self.assertEqual(summary["total_cases"], 8)
            self.assertEqual(summary["non_same_cases"], 7)

            counts = {row["category"]: row["unique_cases"] for row in summary["category_histogram"]}
            self.assertEqual(counts["missing_code"], 2)
            self.assertEqual(counts["extra_code"], 1)
            self.assertEqual(counts["resolution"], 1)
            self.assertEqual(counts["span_message"], 1)
            self.assertEqual(counts["ordering"], 1)
            self.assertEqual(counts["output"], 1)
            self.assertEqual(counts["exit"], 1)
            self.assertEqual(summary["category_histogram"][0]["category"], "missing_code")

    def test_bench_suite_measure_logs_exit_errors_and_sha256(self) -> None:
        bench_run = _load_bench_run()
        import argparse
        import random

        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            out_msg = b"a.ts(1,1): error TS2322: bad\nb.ts(2,3): error TS7006: any\n"
            err_msg = b"diag stderr\n"
            args = argparse.Namespace(runs=1, warmup=1, limit=10)
            binaries = {"baseline": {"path": "/bin/true"}}

            def fake_run_once(cmd, cwd, limit):
                if "--extendedDiagnostics" in cmd:
                    return {"wall": 0.01, "cpu": 0.01, "rss": 100}, (2, b"Files: 1\n", b"")
                return {"wall": 0.02, "cpu": 0.02, "rss": 120}, (2, out_msg, err_msg)

            with mock.patch.object(bench_run, "run_once", side_effect=fake_run_once):
                _, entry = bench_run.measure(args, binaries, "trpc-server", "default", None, tmp, random.Random(1))

            runs = entry["binaries"]["baseline"]["runs"]
            self.assertEqual(len(runs), 1)
            self.assertEqual(runs[0]["exit"], 2)
            self.assertEqual(runs[0]["errors"], 2)
            self.assertEqual(runs[0]["stdout_sha256"], hashlib.sha256(out_msg).hexdigest())
            self.assertEqual(runs[0]["stderr_sha256"], hashlib.sha256(err_msg).hexdigest())

    def test_cli_help_and_dry_run(self) -> None:
        for script, extra_args in (
            (VERIFY_DIR / "oracle.py", ["--help"]),
            (VERIFY_DIR / "classify_oracle_diffs.py", ["--help"]),
            (ROOT_DIR / "bench/suite/run.py", ["--help"]),
        ):
            proc = subprocess.run([sys.executable, str(script), *extra_args], capture_output=True, text=True, check=False)
            self.assertEqual(proc.returncode, 0, f"{script} failed: {proc.stderr}")


if __name__ == "__main__":
    unittest.main()
