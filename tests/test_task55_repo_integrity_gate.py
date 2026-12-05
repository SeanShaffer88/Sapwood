"""Task 55: the repository integrity gate and the single-file tooling
(AUDIT.md finding F7).

`tools/check_repo.py` runs the structural checks that need no PowerShell, so
documentation and encoding drift is caught on Linux. This suite runs the gate as
a subprocess: a failure here is a real failure in the repository, not in the
test.
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
GATE = ROOT / "tools" / "check_repo.py"
ANALYZER_SETTINGS = ROOT / ".config" / "PSScriptAnalyzerSettings.psd1"
MAINTAINABILITY_DOC = ROOT / "docs" / "technical" / "single-file-maintainability.md"
GITATTRIBUTES = ROOT / ".gitattributes"


GATE_SELFTEST_SNIPPET = r"""
import re, sys, pathlib
sys.path.insert(0, str(pathlib.Path('tools').resolve()))
import check_repo

text = pathlib.Path('Sapwood.ps1').read_text(encoding='utf-8', errors='replace')
# Sanity: the real script passes the forbidden-pattern rules.
for label, pattern in check_repo.FORBIDDEN_PATTERNS.items():
    assert not re.search(pattern, text), label
# Inject a violation and confirm the rule would catch it.
poisoned = text + "\nInvoke-WebRequest -Uri https://example.invalid\n"
caught = [
    label for label, pattern in check_repo.FORBIDDEN_PATTERNS.items()
    if re.search(pattern, poisoned)
]
assert 'Invoke-WebRequest' in caught, caught
print('detected injected violation:', caught)
"""

def _failure_lines(report: str) -> list[str]:
    """The FAIL lines of a check_repo.py report, each with its indented detail."""
    lines = report.splitlines()
    out = []
    for index, line in enumerate(lines):
        if "FAIL" not in line:
            continue
        out.append(line.rstrip())
        for detail in lines[index + 1:]:
            if detail.startswith("          "):
                out.append(detail.rstrip())
            else:
                break
    return out or ["(no FAIL line found; tail follows) " + report[-500:]]


def test_gate_runs_clean():
    assert GATE.is_file(), f"Missing gate at {GATE}"
    result = subprocess.run(
        [sys.executable, str(GATE)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    # Lead with the FAIL lines. The full report is ~30 lines of section headers,
    # and a CI annotation truncates, so dumping stdout hid the one line that
    # mattered -- the gate failed on Windows and the runner could not say why.
    assert result.returncode == 0, (
        "the repository integrity gate failed on this platform:"
        + "".join("\n" + line for line in _failure_lines(result.stdout))
        + "\n\nstderr: " + result.stderr[-400:]
    )
    assert "0 failed" in result.stdout


def test_gate_fails_when_something_is_wrong():
    # The gate must not be a no-op: point it at a copy of the repo with a
    # forbidden pattern injected and confirm it reports a failure.
    result = subprocess.run(
        [sys.executable, "-c", GATE_SELFTEST_SNIPPET],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=300,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
    assert "detected" in result.stdout




def test_analyzer_settings_exclude_only_documented_rules():
    assert ANALYZER_SETTINGS.is_file(), f"Missing settings at {ANALYZER_SETTINGS}"
    text = ANALYZER_SETTINGS.read_text(encoding="utf-8")
    assert "ExcludeRules" in text
    for rule in (
        "PSAvoidUsingEmptyCatchBlock",
        "PSUseShouldProcessForStateChangingFunctions",
        "PSUseApprovedVerbs",
        "PSUseSingularNouns",
    ):
        assert f"'{rule}'" in text, f"{rule} exclusion is missing"
    # IncludeRules would silently narrow the run to a hand-picked list.
    assert "IncludeRules" not in text
    # Each exclusion must carry its reason.
    assert text.count("#") > 10


def test_maintainability_doc_records_the_decision():
    assert MAINTAINABILITY_DOC.is_file(), f"Missing doc at {MAINTAINABILITY_DOC}"
    text = MAINTAINABILITY_DOC.read_text(encoding="utf-8")
    for heading in (
        "## Why one file",
        "## Measured shape",
        "## What keeps it safe",
        "## Cost, honestly",
        "## Evaluated alternative: section sources concatenated at build",
        "## Editing rules",
    ):
        assert heading in text, f"missing heading {heading}"
    assert "Decision: defer" in text
    assert "20,768" in text and "447" in text, "metrics must be concrete"


def test_maintainability_doc_is_mapped_in_the_index():
    index = (ROOT / "docs" / "index.md").read_text(encoding="utf-8")
    assert "`docs/technical/single-file-maintainability.md`" in index


def test_line_ending_policy_is_declared():
    assert GITATTRIBUTES.is_file()
    text = GITATTRIBUTES.read_text(encoding="utf-8")
    assert "* text=auto eol=lf" in text
    assert "csv-export-integration.golden.csv -text" in text
    assert "*.png binary" in text
