#!/usr/bin/env python3
"""Parse an Xcode .xcresult bundle, write $GITHUB_STEP_SUMMARY, enforce zero unexpected skips, and warn on slow tests."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys


def collect_test_cases(node: dict, cases: list[dict]) -> None:
    node_type = node.get("nodeType")
    if node_type == "Test Case":
        duration_sec = parse_duration(node.get("durationInSeconds", node.get("duration")))
        cases.append({
            "name": node.get("nodeIdentifier") or node.get("name") or "unknown",
            "result": node.get("result") or "Unknown",
            "duration": duration_sec,
            "shortcut_stages": [
                stage
                for child in node.get("children") or []
                if isinstance(child, dict) and child.get("nodeType") == "Failure Message"
                for stage in re.findall(
                    r"\[shortcut ((?:folded|unfolded) (?:order|[1-7] (?:number|detail|back|list)))\]",
                    child.get("name") or "",
                )
            ],
        })
    for child in node.get("children") or []:
        if isinstance(child, dict):
            collect_test_cases(child, cases)


def parse_duration(value) -> float:
    if isinstance(value, (int, float)):
        return float(value)
    if isinstance(value, str):
        cleaned = value.strip().lower().rstrip("s").replace(",", "")
        try:
            return float(cleaned)
        except ValueError:
            return 0.0
    return 0.0


def extract_cases_from_payload(payload: dict) -> list[dict]:
    cases: list[dict] = []
    for root in payload.get("testNodes") or []:
        if isinstance(root, dict):
            collect_test_cases(root, cases)
    return cases


def load_xcresult(bundle: Path) -> dict:
    raw = subprocess.check_output([
        "xcrun", "xcresulttool", "get", "test-results", "tests",
        "--path", str(bundle),
    ])
    return json.loads(raw.decode("utf-8"))


def format_summary(title: str, cases: list[dict], warn_threshold: float) -> tuple[str, list[dict], list[dict], list[dict]]:
    passed = [c for c in cases if c["result"] == "Passed"]
    failed = [c for c in cases if c["result"] == "Failed"]
    skipped = [c for c in cases if c["result"] == "Skipped"]
    total_dur = sum(c["duration"] for c in cases)
    slowest = sorted(cases, key=lambda c: c["duration"], reverse=True)[:10]
    slow_warnings = [c for c in cases if c["duration"] > warn_threshold]

    lines = [
        f"### {title}",
        "",
        f"- **Executed:** {len(cases)} ({len(passed)} passed, {len(failed)} failed, {len(skipped)} skipped)",
        f"- **Sum of test durations:** {total_dur:.2f}s",
        "",
    ]
    if failed:
        lines.append("#### Failed tests")
        lines.append("")
        for case in failed:
            lines.append(f"- `{case['name']}` ({case['duration']:.3f}s)")
            for stage in case.get("shortcut_stages", []):
                lines.append(f"  - Shortcut {stage}")
        lines.append("")
    lines.extend([
        "| Duration | Result | Test |",
        "|---:|---|---|",
    ])
    for case in slowest:
        lines.append(f"| {case['duration']:.3f}s | {case['result']} | `{case['name']}` |")
    lines.append("")
    return "\n".join(lines), failed, skipped, slow_warnings


def missing_required_passed(cases: list[dict], required: list[str]) -> list[str]:
    passed_names = {c["name"] for c in cases if c["result"] == "Passed"}
    return [name for name in required if name not in passed_names]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("xcresult", type=Path)
    parser.add_argument("--title", default="Test Summary")
    parser.add_argument("--warn-seconds", type=float, default=2.0)
    parser.add_argument("--allow-skips", action="store_true")
    parser.add_argument("--min-tests", type=int, default=1)
    parser.add_argument("--require-passed", action="append", default=[])
    args = parser.parse_args(argv)

    payload = load_xcresult(args.xcresult)
    cases = extract_cases_from_payload(payload)
    summary, failed, skipped, slow_warnings = format_summary(args.title, cases, args.warn_seconds)

    print(summary)
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary_path:
        with open(summary_path, "a", encoding="utf-8") as handle:
            handle.write(summary + "\n")

    for case in slow_warnings:
        print(f"::warning::Slow test ({case['duration']:.2f}s > {args.warn_seconds:.1f}s): {case['name']}")

    exit_code = 0
    if failed:
        names = ", ".join(c["name"] for c in failed)
        print(f"::error::{args.title}: {len(failed)} failed test(s): {names}", file=sys.stderr)
        exit_code = 1

    if len(cases) < args.min_tests:
        print(f"::error::{args.title}: expected at least {args.min_tests} executed tests, saw {len(cases)}", file=sys.stderr)
        exit_code = 1

    if skipped and not args.allow_skips:
        names = ", ".join(c["name"] for c in skipped)
        print(f"::error::{args.title}: {len(skipped)} unexpected skipped test(s): {names}", file=sys.stderr)
        exit_code = 1

    missing = missing_required_passed(cases, args.require_passed)
    if missing:
        print(f"::error::{args.title}: required test(s) did not pass: {', '.join(missing)}", file=sys.stderr)
        exit_code = 1

    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
