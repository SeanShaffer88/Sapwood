"""Phase 2 task 26: ScanStartedUtcTicks on batches and age reference wiring."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "ScanAgeReference.Tests.ps1"


def _resolve_powershell(min_major: int = 7, min_minor: int = 4) -> Path | None:
    candidates = (
        shutil.which("pwsh"),
        os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "PowerShell", "7", "pwsh.exe"),
    )
    for candidate in candidates:
        if not candidate:
            continue
        path = Path(candidate)
        if not path.is_file():
            continue
        version_cmd = (
            f"$v = $PSVersionTable.PSVersion; "
            f"if ($v.Major -gt {min_major} -or "
            f"($v.Major -eq {min_major} -and $v.Minor -ge {min_minor})) {{ exit 0 }} "
            "else { exit 1 }"
        )
        probe = subprocess.run(
            [str(path), "-NoProfile", "-Command", version_cmd],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        if probe.returncode == 0:
            return path
    return None


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_traversal_passes_scan_start_into_own_file_aggregate(script_text: str):
    start = script_text.find("function Invoke-SapwoodScanTraversal")
    assert start >= 0
    end = script_text.find("function Invoke-SapwoodHeadlessScan", start)
    assert end > start
    body = script_text[start:end]
    assert "Add-SapwoodFolderOwnFileAggregate" in body
    assert "-ScanStartedUtcTicks $scanStartedUtcTicks" in body
    assert "-FileUtcTicks $utcTicks" in body


def test_own_file_aggregate_declares_age_reference_parameters(script_text: str):
    fn_start = script_text.find("function Add-SapwoodFolderOwnFileAggregate")
    assert fn_start >= 0
    fn_end = script_text.find("function Invoke-SapwoodCloseFolderRollup", fn_start)
    fn_body = script_text[fn_start:fn_end]
    assert "ScanStartedUtcTicks" in fn_body
    assert "FileUtcTicks" in fn_body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for scan age reference tests")
    return ps


def test_pester_scan_age_reference_suite(pwsh: Path) -> None:
    assert PESTER_TESTS.is_file()
    result = subprocess.run(
        [
            str(pwsh),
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
        timeout=900,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
