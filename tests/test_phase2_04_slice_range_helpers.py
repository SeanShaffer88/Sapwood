"""Phase 2 task 4: own-file and child-folder slice range helpers (reader rule)."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
RANGE_TESTS = ROOT / "tests" / "SliceRangeHelpers.Tests.ps1"
M1_TESTS = ROOT / "tests" / "M1.Scanner.Tests.ps1"
CANCEL_TESTS = ROOT / "tests" / "CancelThroughput.Tests.ps1"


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


def test_slice_range_helpers_defined(script_text: str):
    assert re.search(r"function\s+Get-SapwoodOwnFileRange\b", script_text)
    assert re.search(r"function\s+Get-SapwoodChildFolderRange\b", script_text)
    own_body = script_text.split("function Get-SapwoodOwnFileRange", 1)[1].split(
        "function Get-SapwoodChildFolderRange", 1
    )[0]
    assert "FolderOwnFileCounts" not in own_body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for slice range helper tests")
    return ps


def _run_pester(pwsh: Path, path: Path, *, exclude_slow: bool = False) -> None:
    assert path.is_file()
    exclude = " -ExcludeTag 'Slow'" if exclude_slow else ""
    result = subprocess.run(
        [
            str(pwsh),
            "-NoProfile",
            "-Command",
            (
                f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
                f"$r = Invoke-Pester -Path '{path.as_posix()}' -PassThru{exclude}; "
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


def test_pester_slice_range_helpers_suite(pwsh: Path):
    _run_pester(pwsh, RANGE_TESTS)


def test_pester_m1_headless_scan_fixtures(pwsh: Path):
    _run_pester(pwsh, M1_TESTS, exclude_slow=True)


def test_pester_cancel_headless_fixture(pwsh: Path):
    _run_pester(pwsh, CANCEL_TESTS)
