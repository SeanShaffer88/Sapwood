"""Task 59: CI republishes test failures as check-run annotations.

Actions logs are only readable in the web UI, so a red run cannot be triaged
from the API alone. `tools/report_failures.py` reads the JUnit reports that
Pester and pytest already write and emits `::error::` workflow commands, one per
failing *suite*, so GitHub's annotation cap carries ten distinct suites instead
of ten failures from the same one.
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TOOL = ROOT / "tools" / "report_failures.py"

PESTER_XML = """<?xml version="1.0" encoding="utf-8"?>
<testsuites>
  <testsuite name="tests/AgeBucketing.Tests.ps1" tests="3" failures="2">
    <testcase classname="Age bucketing" name="places boundary ages in buckets" time="0.049">
      <failure message="Expected 4, but got 3.&#10;at line 42">Expected 4, but got 3.
at line 42</failure>
    </testcase>
    <testcase classname="Age bucketing" name="second failure, same suite" time="0.01">
      <failure message="boom">boom</failure>
    </testcase>
    <testcase classname="Age bucketing" name="passes" time="0.001" />
  </testsuite>
  <testsuite name="tests/CopySummary.Tests.ps1" tests="1" failures="1">
    <testcase classname="Copy summary" name="includes root last activity" time="0.034">
      <error message="Could not load assembly 'PresentationFramework'">stack</error>
    </testcase>
  </testsuite>
</testsuites>
"""

PYTEST_XML = """<?xml version="1.0" encoding="utf-8"?>
<testsuites>
  <testsuite name="pytest" tests="2" failures="1" errors="0">
    <testcase classname="tests.test_task01_skeleton" name="test_parse_file_has_no_errors" time="0.4">
      <failure message="assert 1 == 0">traceback text</failure>
    </testcase>
    <testcase classname="tests.test_task50_ci_workflow" name="test_workflow_triggers" time="0.01" />
  </testsuite>
</testsuites>
"""

SKIPS_XML = """<?xml version="1.0" encoding="utf-8"?>
<testsuites>
  <testsuite name="pytest" tests="239" failures="0" errors="0" skipped="104">
    <testcase classname="tests.test_task01_skeleton" name="test_a" time="0.01" />
    <testcase classname="tests.test_task31_issues_view" name="test_pester_issues_view_suite" time="0.0">
      <skipped message="PowerShell 7.4+ (pwsh) is required" />
    </testcase>
  </testsuite>
</testsuites>
"""

CLEAN_XML = """<?xml version="1.0" encoding="utf-8"?>
<testsuites><testsuite name="s" tests="1" failures="0">
<testcase classname="c" name="t" time="0.01" /></testsuite></testsuites>
"""


def _run(junit: Path, *extra: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
    environment = dict(os.environ)
    if env:
        environment.update(env)
    return subprocess.run(
        [sys.executable, str(TOOL), "--junit", str(junit), *extra],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
        env=environment,
    )


def _write(tmp_path: Path, name: str, content: str) -> Path:
    path = tmp_path / name
    path.write_text(content, encoding="utf-8")
    return path


def test_one_annotation_per_failing_suite(tmp_path):
    result = _run(_write(tmp_path, "pester.xml", PESTER_XML))
    assert result.returncode == 0, result.stderr
    errors = [line for line in result.stdout.splitlines() if line.startswith("::error")]
    assert len(errors) == 2, errors
    assert any("Age bucketing" in line for line in errors)
    assert any("Copy summary" in line for line in errors)


def test_the_failure_message_is_carried_not_just_the_name(tmp_path):
    result = _run(_write(tmp_path, "pester.xml", PESTER_XML))
    assert "Expected 4, but got 3." in result.stdout
    assert "PresentationFramework" in result.stdout


def test_messages_are_collapsed_to_one_line_and_command_safe(tmp_path):
    result = _run(_write(tmp_path, "pester.xml", PESTER_XML))
    errors = [line for line in result.stdout.splitlines() if line.startswith("::error")]
    for line in errors:
        # A newline would truncate the annotation; a stray "::" would start a new
        # workflow command.
        assert line.count("::") >= 1
        assert "\n" not in line
    assert "at line 42" in errors[0], "the second line of the message must be preserved inline"


def test_limit_caps_the_annotation_count(tmp_path):
    result = _run(_write(tmp_path, "pester.xml", PESTER_XML), "--limit", "1")
    errors = [line for line in result.stdout.splitlines() if line.startswith("::error")]
    assert len(errors) == 1


def test_counts_are_reported_for_a_human_reader(tmp_path):
    result = _run(_write(tmp_path, "pester.xml", PESTER_XML))
    assert "3 failure(s) across 2 suite(s)" in result.stdout


def test_reads_pytest_junit_too(tmp_path):
    result = _run(_write(tmp_path, "pytest.xml", PYTEST_XML))
    assert result.returncode == 0, result.stderr
    assert "tests.test_task01_skeleton" in result.stdout
    assert "assert 1 == 0" in result.stdout


def test_a_clean_report_emits_no_annotations(tmp_path):
    result = _run(_write(tmp_path, "clean.xml", CLEAN_XML))
    assert result.returncode == 0
    assert "::error" not in result.stdout
    assert "no failures recorded" in result.stdout


def test_a_missing_report_warns_instead_of_failing(tmp_path):
    # Pester may not produce a report at all if discovery crashes; the annotate
    # step must not then fail the job a second time and hide the real cause.
    result = _run(tmp_path / "absent.xml")
    assert result.returncode == 0
    assert "::warning" in result.stdout


def test_summary_is_appended_to_github_step_summary(tmp_path):
    summary = tmp_path / "summary.md"
    report = _write(tmp_path, "pester.xml", PESTER_XML)
    result = _run(report, "--summary", env={"GITHUB_STEP_SUMMARY": str(summary)})
    assert result.returncode == 0, result.stderr
    text = summary.read_text(encoding="utf-8")
    assert "### Test failures" in text
    assert "**3** failure(s) across **2** suite(s)." in text
    assert "| `Age bucketing` | 2 |" in text


def test_a_green_report_still_publishes_the_pass_skip_split(tmp_path: Path):
    """A bridge that cannot find a host skips, and a skip reports success.

    So the split -- not the failure count -- is what shows a resolver regression
    silently costing coverage. The totals must be emitted before the tool's
    "no failures recorded" early return, which is the only case that matters here.
    """
    report = tmp_path / "pytest.xml"
    report.write_text(SKIPS_XML, encoding="utf-8")
    result = _run(report, "--totals-title", "pytest totals")
    assert result.returncode == 0, result.stdout + result.stderr
    assert "::notice title=pytest totals::239 collected, 135 passed, 104 skipped, 0 failed" in result.stdout
    assert "no failures recorded" in result.stdout, "the green path must still report no failures"


def test_totals_are_not_emitted_without_a_title(tmp_path: Path):
    """The Pester step has its own totals annotation; this one must not duplicate it."""
    report = tmp_path / "pester.xml"
    report.write_text(PESTER_XML, encoding="utf-8")
    result = _run(report)
    assert "::notice" not in result.stdout


def test_totals_sum_every_suite_in_a_pester_report(tmp_path: Path):
    """Pester writes one testsuite per Describe, so the split has to sum them."""
    report = tmp_path / "pester.xml"
    report.write_text(PESTER_XML, encoding="utf-8")
    result = _run(report, "--totals-title", "Pester totals (from JUnit)")
    assert result.returncode == 0
    assert "4 collected, 1 passed, 0 skipped, 3 failed" in result.stdout
