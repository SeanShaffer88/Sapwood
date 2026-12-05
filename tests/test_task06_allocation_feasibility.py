"""Task 6: allocation feasibility doc (M0 gate) and script constant."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs" / "allocation-feasibility.md"
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "AllocationFeasibility.Tests.ps1"

REQUIRED_HEADINGS = ("Approved APIs", "Rejected approaches", "Ship decision")
DECISION_LINE = re.compile(
    r"(?im)^\s*(?:\*\*)?(?:Ship decision|Decision)(?:\*\*)?\s*:.*\b(Unavailable|Supported)\b"
)


def _resolve_powershell() -> Path | None:
    for candidate in (
        shutil.which("pwsh"),
        os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "PowerShell", "7", "pwsh.exe"),
        shutil.which("powershell"),
        shutil.which("powershell.exe"),
        r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe",
    ):
        if not candidate:
            continue
        path = Path(candidate)
        if path.is_file():
            return path
    return None


@pytest.fixture(scope="module")
def doc_text() -> str:
    assert DOC.is_file(), f"Missing doc at {DOC}"
    return DOC.read_text(encoding="utf-8")


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file()
    return SCRIPT.read_text(encoding="utf-8")


def test_allocation_feasibility_doc_exists():
    assert DOC.is_file()


@pytest.mark.parametrize("heading", REQUIRED_HEADINGS)
def test_allocation_feasibility_headings(doc_text: str, heading: str):
    assert heading in doc_text


def test_allocation_feasibility_references_prd_section_4(doc_text: str):
    assert "PRD" in doc_text and "§4" in doc_text or "section 4" in doc_text.lower()


def test_allocation_feasibility_ship_decision_line(doc_text: str):
    assert DECISION_LINE.search(doc_text), "Expected a ship decision line with Unavailable or Supported"


def test_allocation_capability_constant_matches_doc(doc_text: str, script_text: str):
    assert "$script:SapwoodAllocationCapability = $false" in script_text
    assert "**Unavailable**" in doc_text or "Unavailable" in doc_text


def test_pester_allocation_feasibility_suite():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("No pwsh or powershell executable found")

    assert PESTER_TESTS.is_file()
    result = subprocess.run(
        [
            str(ps),
            "-NoProfile",
            "-Command",
            (
                f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
                f"$r = Invoke-Pester -Path '{PESTER_TESTS.as_posix()}' -PassThru; "
                "if ($r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
            ),
        ],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
