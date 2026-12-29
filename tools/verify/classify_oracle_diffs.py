#!/usr/bin/env python3
"""Classify oracle.py differential evidence into a ranked histogram by unique cases.

Reads an oracle output directory (containing results.jsonl and optional manifest.json)
or a direct results.jsonl path and classifies every non-same case across:
  - missing_code: diagnostics emitted by baseline but absent in candidate
  - extra_code:   diagnostics emitted by candidate but absent in baseline
  - resolution:   module/type-ref/tsconfig/extension resolution diagnostics
  - span_message: same diagnostic code emitted by both, differing in span or message
  - ordering:     identical diagnostic multiset emitted in a different order
  - output:       emitted file list/content diffs or non-diagnostic output diffs
  - exit:         process exit code or timeout mismatches
"""
from __future__ import annotations

import argparse
import collections
import json
import re
import sys
from pathlib import Path

CATEGORIES = (
    "missing_code",
    "extra_code",
    "resolution",
    "span_message",
    "ordering",
    "output",
    "exit",
)

RESOLUTION_CODES = frozenset({
    "TS1259",
    "TS1261",
    "TS1295",
    "TS1328",
    "TS1343",
    "TS1452",
    "TS1479",
    "TS2307",
    "TS2688",
    "TS2792",
    "TS2834",
    "TS2835",
    "TS2882",
    "TS5055",
    "TS5096",
    "TS5097",
    "TS6053",
    "TS6142",
    "TS6200",
    "TS6231",
    "TS6504",
    "TS7016",
})

DIAG_CODE_RE = re.compile(r"\b(TS\d{4,5})\b")
DIFF_DIAG_LINE_RE = re.compile(r"^(?:.+?\(\d+,\d+\): )?(?:error|warning|message) TS\d+: ")
EXIT_DIFF_RE = re.compile(r"exit code baseline=([^\s]+)\s+ours=([^\s]+)")


def _extract_unified_hunk_lines(diffs: list[str]) -> tuple[list[str], list[str]]:
    minus_lines: list[str] = []
    plus_lines: list[str] = []
    for entry in diffs:
        if not ("\n-" in entry or entry.startswith("--- ")):
            continue
        for line in entry.splitlines():
            if line.startswith(("--- ", "+++ ", "@@ ")):
                continue
            if line.startswith("-"):
                minus_lines.append(line[1:])
            elif line.startswith("+"):
                plus_lines.append(line[1:])
    return minus_lines, plus_lines


def _is_ordering_only(diffs: list[str]) -> bool:
    minus_lines, plus_lines = _extract_unified_hunk_lines(diffs)
    if not minus_lines or not plus_lines:
        return False
    return collections.Counter(minus_lines) == collections.Counter(plus_lines)


def classify_case(record: dict) -> tuple[set[str], set[tuple[str, str]]]:
    """Return (categories, detailed_buckets) triggered by a single oracle record."""
    if record.get("verdict") == "same":
        return set(), set()

    cats: set[str] = set()
    details: set[tuple[str, str]] = set()
    diffs: list[str] = list(record.get("diffs") or [])
    steps: list[dict] = list(record.get("steps") or [])

    emitted_diff = any("emitted file" in d for d in diffs)
    if emitted_diff:
        cats.add("output")
        for d in diffs:
            if "emitted file list differs" in d:
                details.add(("output", "emitted_file_list"))
            elif "emitted file " in d:
                m = re.search(r"emitted file ([^\s]+) differs", d)
                suffix = Path(m.group(1)).suffix or "file" if m else "file"
                details.add(("output", f"emitted:{suffix}"))

    if steps:
        for step in steps:
            ex = step.get("exit") or [None, None]
            if len(ex) == 2 and ex[0] != ex[1]:
                cats.add("exit")
                details.add(("exit", f"{ex[0]}->{ex[1]}"))

            missing = step.get("missing") or []
            extra = step.get("extra") or []
            by_code_missing: dict[str, list] = collections.defaultdict(list)
            by_code_extra: dict[str, list] = collections.defaultdict(list)
            for item in missing:
                if len(item) >= 5:
                    by_code_missing[str(item[4])].append(item)
            for item in extra:
                if len(item) >= 5:
                    by_code_extra[str(item[4])].append(item)

            for code in sorted(set(by_code_missing) | set(by_code_extra)):
                m_cnt = len(by_code_missing[code])
                e_cnt = len(by_code_extra[code])
                paired = min(m_cnt, e_cnt)
                if paired > 0:
                    cats.add("span_message")
                    details.add(("span_message", code))
                if m_cnt > paired:
                    cat = "resolution" if code in RESOLUTION_CODES else "missing_code"
                    cats.add(cat)
                    details.add((cat, code))
                if e_cnt > paired:
                    cat = "resolution" if code in RESOLUTION_CODES else "extra_code"
                    cats.add(cat)
                    details.add((cat, code))

            b_out = step.get("baseline_output")
            c_out = step.get("candidate_output")
            if b_out and c_out and b_out != c_out and not missing and not extra and not emitted_diff:
                if _is_ordering_only(diffs):
                    cats.add("ordering")
                    details.add(("ordering", "line_order"))
                else:
                    cats.add("output")
                    details.add(("output", "stdout_stderr"))
    else:
        for d in diffs:
            if m := EXIT_DIFF_RE.search(d):
                cats.add("exit")
                details.add(("exit", f"{m.group(1)}->{m.group(2)}"))

        minus_lines, plus_lines = _extract_unified_hunk_lines(diffs)
        if minus_lines or plus_lines:
            if minus_lines and plus_lines and collections.Counter(minus_lines) == collections.Counter(plus_lines):
                cats.add("ordering")
                details.add(("ordering", "line_order"))
            else:
                m_codes = collections.Counter(m.group(1) for line in minus_lines for m in [DIAG_CODE_RE.search(line)] if m)
                p_codes = collections.Counter(m.group(1) for line in plus_lines for m in [DIAG_CODE_RE.search(line)] if m)
                if m_codes or p_codes:
                    for code in sorted(set(m_codes) | set(p_codes)):
                        paired = min(m_codes[code], p_codes[code])
                        if paired > 0:
                            cats.add("span_message")
                            details.add(("span_message", code))
                        if m_codes[code] > paired:
                            cat = "resolution" if code in RESOLUTION_CODES else "missing_code"
                            cats.add(cat)
                            details.add((cat, code))
                        if p_codes[code] > paired:
                            cat = "resolution" if code in RESOLUTION_CODES else "extra_code"
                            cats.add(cat)
                            details.add((cat, code))
                elif not emitted_diff:
                    cats.add("output")
                    details.add(("output", "stdout_stderr"))

        if not cats:
            if any("diagnostics differ" in d for d in diffs):
                cats.add("span_message")
                details.add(("span_message", "diagnostics_differ"))
            else:
                cats.add("output")
                details.add(("output", "other"))

    if not cats:
        cats.add("output")
        details.add(("output", "other"))

    return cats, details


def resolve_results_path(target: Path) -> tuple[Path, Path | None]:
    if target.is_dir():
        results_path = target / "results.jsonl"
        manifest_path = target / "manifest.json"
        if not results_path.is_file():
            raise FileNotFoundError(f"results.jsonl not found in evidence directory: {target}")
        return results_path, manifest_path if manifest_path.is_file() else None
    if target.is_file():
        manifest_path = target.parent / "manifest.json"
        return target, manifest_path if manifest_path.is_file() else None
    raise FileNotFoundError(f"Evidence path does not exist: {target}")


def classify_evidence(target: Path, *, max_examples: int = 5) -> dict:
    results_path, manifest_path = resolve_results_path(target)
    manifest = json.loads(manifest_path.read_text()) if manifest_path else None

    total = 0
    verdict_counts: collections.Counter[str] = collections.Counter()
    cat_cases: dict[str, set[str]] = {c: set() for c in CATEGORIES}
    detail_cases: dict[tuple[str, str], set[str]] = collections.defaultdict(set)

    for raw_line in results_path.read_text().splitlines():
        line = raw_line.strip()
        if not line:
            continue
        rec = json.loads(line)
        name = str(rec.get("name", f"case-{total}"))
        verdict = str(rec.get("verdict", "different"))
        total += 1
        verdict_counts[verdict] += 1
        if verdict == "same":
            continue
        cats, details = classify_case(rec)
        for c in cats:
            cat_cases[c].add(name)
        for key in details:
            detail_cases[key].add(name)

    category_histogram = sorted(
        (
            {
                "category": cat,
                "unique_cases": len(names),
                "examples": sorted(names)[:max_examples],
            }
            for cat, names in cat_cases.items()
            if names
        ),
        key=lambda row: (-row["unique_cases"], row["category"]),
    )

    detail_histogram = sorted(
        (
            {
                "category": cat,
                "detail": detail,
                "unique_cases": len(names),
                "examples": sorted(names)[:max_examples],
            }
            for (cat, detail), names in detail_cases.items()
        ),
        key=lambda row: (-row["unique_cases"], row["category"], row["detail"]),
    )

    return {
        "evidence_path": str(results_path),
        "manifest": manifest,
        "total_cases": total,
        "verdicts": dict(sorted(verdict_counts.items())),
        "non_same_cases": total - verdict_counts.get("same", 0),
        "category_histogram": category_histogram,
        "detail_histogram": detail_histogram,
    }


def format_report(summary: dict, *, top: int = 25) -> str:
    lines = [
        f"Oracle Evidence Summary: {summary['evidence_path']}",
        f"Total cases: {summary['total_cases']} | Verdicts: {summary['verdicts']} | Non-same: {summary['non_same_cases']}",
    ]
    if summary.get("manifest"):
        m = summary["manifest"]
        lines.append(
            f"Manifest: compare={m.get('compare')} seed={m.get('seed')} "
            f"cases={len(m.get('cases', []))} "
            f"base={str(m.get('baseline_sha256', ''))[:12]} "
            f"cand={str(m.get('candidate_sha256', ''))[:12]}"
        )
    lines.append("")
    lines.append("Ranked Diff Categories (by unique cases):")
    if not summary["category_histogram"]:
        lines.append("  (no diffs)")
    for row in summary["category_histogram"]:
        ex = ", ".join(row["examples"])
        lines.append(f"  {row['category']:<14} {row['unique_cases']:>5} cases  e.g. {ex}")

    lines.append("")
    lines.append(f"Top {min(top, len(summary['detail_histogram']))} Diff Signatures (by unique cases):")
    for row in summary["detail_histogram"][:top]:
        ex = ", ".join(row["examples"])
        lines.append(f"  {row['category']:<14} {row['detail']:<22} {row['unique_cases']:>5} cases  e.g. {ex}")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("evidence", type=Path, help="Oracle output directory or results.jsonl file")
    parser.add_argument("--top", type=int, default=25, help="Max detailed signatures to display (default: 25)")
    parser.add_argument("--examples", type=int, default=5, help="Sample case names per bucket (default: 5)")
    parser.add_argument("--json", action="store_true", help="Emit machine-readable JSON histogram")
    args = parser.parse_args(argv)

    try:
        summary = classify_evidence(args.evidence, max_examples=args.examples)
    except FileNotFoundError as exc:
        sys.exit(f"classify_oracle_diffs.py: {exc}")

    if args.json:
        print(json.dumps(summary, indent=2))
    else:
        print(format_report(summary, top=args.top))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
