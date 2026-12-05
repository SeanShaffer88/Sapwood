"""Task 2: scan states, issue categories, flags, formatting constants."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "Constants.Tests.ps1"

SCAN_STATES = (
    "SapwoodScanState_Idle",
    "SapwoodScanState_Scanning",
    "SapwoodScanState_Cancelling",
    "SapwoodScanState_Completed",
    "SapwoodScanState_CompletedWithIssues",
    "SapwoodScanState_CancelledPartial",
    "SapwoodScanState_FailedPartial",
    "SapwoodScanState_FailedBeforeStart",
)

ISSUE_CATEGORIES = (
    "SapwoodIssueCategory_AccessDenied",
    "SapwoodIssueCategory_NotFoundDuringScan",
    "SapwoodIssueCategory_EnumerationFailed",
    "SapwoodIssueCategory_MetadataFailed",
    "SapwoodIssueCategory_ReparseSkipped",
    "SapwoodIssueCategory_AllocationUnavailable",
    "SapwoodIssueCategory_PathUnsupported",
    "SapwoodIssueCategory_ResourceLimit",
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
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


@pytest.mark.parametrize("name", SCAN_STATES)
def test_scan_state_constant_defined(script_text: str, name: str):
    assert f"$script:{name}" in script_text


@pytest.mark.parametrize("name", ISSUE_CATEGORIES)
def test_issue_category_constant_defined(script_text: str, name: str):
    assert f"$script:{name}" in script_text


def test_format_binary_size_function_present(script_text: str):
    assert "function Format-SapwoodBinarySize" in script_text


def test_queue_and_cap_constants(script_text: str):
    assert "$script:SapwoodQueueDrainIntervalMinMs = 150" in script_text
    assert "$script:SapwoodQueueDrainIntervalMaxMs = 250" in script_text
    assert "$script:SapwoodTopFilesCap = 1000" in script_text
    assert "$script:SapwoodCancellationCheckIntervalMax = 256" in script_text


def test_pester_constants_suite():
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
