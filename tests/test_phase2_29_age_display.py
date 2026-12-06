"""Phase 2 task 29: age and last activity in summary and Folder Details."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
AGE_DISPLAY_TESTS = ROOT / "tests" / "AgeDisplay.Tests.ps1"


def _run_pester(ps: Path, pester_path: Path) -> subprocess.CompletedProcess[str]:
    command = (
        f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
        f"$r = Invoke-Pester -Path '{pester_path.as_posix()}' -PassThru; "
        "if ($r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
    )
    return subprocess.run(
        [str(ps), "-NoProfile", "-Command", command],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=900,
        check=False,
    )


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for age display tests")
    return ps


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_age_display_helpers_present(script_text: str):
    for name in (
        "Get-SapwoodFolderStaleSubtreeBytesFromLists",
        "Format-SapwoodSummaryOlderThanOneYearText",
        "Get-SapwoodCopySummaryOlderThanOneYearLine",
        "Get-SapwoodCopySummaryLastActivityLine",
        "Get-SapwoodHelpAboutAgePolicyText",
    ):
        assert f"function {name}" in script_text


def test_pester_age_display_suite(pwsh: Path):
    assert AGE_DISPLAY_TESTS.is_file()
    result = _run_pester(pwsh, AGE_DISPLAY_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr
