#!/usr/bin/env python3
"""Turn a JUnit XML test report into GitHub Actions annotations.

CI logs are only readable in the Actions UI, but check-run annotations are
available through the API. This script republishes test failures as annotations
so a red run can be triaged from the report file alone — and so the first ten
annotations (GitHub's per-check-run display cap) carry ten *different* suites
rather than ten failures from the same one.

Reads Pester's JUnitXml output and pytest's ``--junitxml`` output.

Usage::

    python tools/report_failures.py --junit testResults/pester.xml
    python tools/report_failures.py --junit testResults/pytest.xml --limit 10
    python tools/report_failures.py --junit a.xml --summary   # also write the job summary
    python tools/report_failures.py --junit a.xml --totals-title 'pytest totals'

A green report is worth annotating too. ``--totals-title`` publishes the
collected/passed/skipped/failed split, because a test that *skips* reports
success: the pytest bridges skip whenever they cannot find a PowerShell host
that meets their policy, so the split is the only instrument that shows a
bridge quietly stopped running (AUDIT.md finding F19 at the pytest layer).
"""

from __future__ import annotations

import argparse
import os
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ANNOTATION_LIMIT_DEFAULT = 10
MESSAGE_LIMIT = 400
SUMMARY_MESSAGE_LIMIT = 400


def sanitize(text: str) -> str:
    """Make a string safe to embed in a ``::error title=…::message`` command.

    GitHub reads the rest of the line as the message, so newlines would truncate
    it, and a stray ``::`` would start a new workflow command.
    """
    collapsed = " ".join((text or "").split())
    return collapsed.replace("::", ":").replace("%", "%25").strip()


def truncate(text: str, limit: int) -> str:
    text = sanitize(text)
    if len(text) <= limit:
        return text
    return text[: limit - 1].rstrip() + "..."


def collect_failures(junit_path: Path) -> list[dict[str, str]]:
    """Every failed or errored testcase, in document order."""
    root = ET.parse(junit_path).getroot()

    suites = list(root.iter("testsuite"))
    if suites:
        pairs = [(suite.get("name", ""), case) for suite in suites for case in suite.iter("testcase")]
    else:
        pairs = [("", case) for case in root.iter("testcase")]

    failures = []
    for suite_name, case in pairs:
        problem = case.find("failure")
        if problem is None:
            problem = case.find("error")
        if problem is None:
            continue
        message = problem.get("message") or ""
        if not message.strip():
            message = "".join(problem.itertext())
        suite = case.get("classname") or case.get("file") or suite_name
        failures.append(
            {
                "suite": suite or "(unknown suite)",
                "name": case.get("name", "(unnamed test)"),
                "message": message or "(no message reported)",
            }
        )
    return failures


def collect_totals(junit_path: Path) -> dict[str, int]:
    """Counts from the report's ``testsuite`` attributes.

    pytest writes one ``testsuite``; Pester's JUnitXml writes one per Describe.
    Summing the ``testsuite`` elements is correct for both, and reading the
    ``testsuites`` root as well would double-count.
    """
    root = ET.parse(junit_path).getroot()
    totals = {"tests": 0, "failures": 0, "errors": 0, "skipped": 0}
    for suite in root.iter("testsuite"):
        for key in totals:
            raw = suite.get(key)
            if raw is not None and raw.strip().lstrip("-").isdigit():
                totals[key] += int(raw)
    return totals


def emit_totals(junit_path: Path, title: str) -> str:
    """Prints a ``::notice`` carrying the pass/skip split, and returns it."""
    totals = collect_totals(junit_path)
    failed = totals["failures"] + totals["errors"]
    passed = totals["tests"] - failed - totals["skipped"]
    line = (
        f"::notice title={sanitize(title)}::{totals['tests']} collected, {passed} passed, "
        f"{totals['skipped']} skipped, {failed} failed"
    )
    print(line)
    return line


def one_per_suite(failures: list[dict[str, str]]) -> list[dict[str, str]]:
    """First failure for each distinct suite, preserving first-seen order."""
    seen: set[str] = set()
    distinct = []
    for failure in failures:
        if failure["suite"] in seen:
            continue
        seen.add(failure["suite"])
        distinct.append(failure)
    return distinct


def emit_annotations(failures: list[dict[str, str]], limit: int) -> int:
    for failure in failures[:limit]:
        title = truncate(f"{failure['suite']} :: {failure['name']}", 200)
        message = truncate(failure["message"], MESSAGE_LIMIT)
        print(f"::error title={title}::{message}")
    return min(len(failures), limit)


def render_summary(failures: list[dict[str, str]]) -> str:
    counts: dict[str, int] = {}
    for failure in failures:
        counts[failure["suite"]] = counts.get(failure["suite"], 0) + 1
    lines = [
        "### Test failures",
        "",
        f"**{len(failures)}** failure(s) across **{len(counts)}** suite(s).",
        "",
        "| Suite | Failures | First message |",
        "| --- | --- | --- |",
    ]
    for suite, count in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0])):
        first = next(f for f in failures if f["suite"] == suite)
        cell = truncate(first["message"], SUMMARY_MESSAGE_LIMIT).replace("|", "\\|")
        lines.append(f"| `{suite}` | {count} | {cell} |")
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--junit", required=True, type=Path, help="JUnit XML report to read")
    parser.add_argument(
        "--limit",
        type=int,
        default=ANNOTATION_LIMIT_DEFAULT,
        help="maximum annotations to emit (default: 10, GitHub's display cap)",
    )
    parser.add_argument(
        "--totals-title",
        default="",
        help="also emit a ::notice with the collected/passed/skipped/failed split under this title",
    )
    parser.add_argument(
        "--summary",
        action="store_true",
        help="also append a digest to $GITHUB_STEP_SUMMARY when it is set",
    )
    args = parser.parse_args()

    if not args.junit.is_file():
        print(f"::warning title=Missing test report::{args.junit} was not produced")
        return 0

    if args.totals_title:
        emit_totals(args.junit, args.totals_title)

    failures = collect_failures(args.junit)
    if not failures:
        print(f"{args.junit.name}: no failures recorded")
        return 0

    emitted = emit_annotations(one_per_suite(failures), args.limit)
    suite_count = len({f["suite"] for f in failures})
    print(
        f"{args.junit.name}: {len(failures)} failure(s) across {suite_count} suite(s); "
        f"{emitted} annotation(s) emitted"
    )

    if args.summary:
        digest = render_summary(failures)
        target = os.environ.get("GITHUB_STEP_SUMMARY")
        if target:
            with Path(target).open("a", encoding="utf-8") as handle:
                handle.write(digest + "\n")
        else:
            print(digest)
    return 0


if __name__ == "__main__":
    sys.exit(main())
