"""Phase 2 task 21: in-process Recent scan root paths dropdown."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "RecentPaths.Tests.ps1"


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


def test_main_window_xaml_includes_recent_paths_combo(script_text: str) -> None:
    assert 'x:Name="RecentPathsComboBox"' in script_text


def test_scan_started_transition_records_recent_path(script_text: str) -> None:
    transition = script_text.find("function Invoke-SapwoodUiTransitionScanState")
    assert transition >= 0
    block_end = script_text.find("function Invoke-SapwoodUiPromptDiscardScanResults", transition)
    block = script_text[transition:block_end]
    assert "SapwoodScanStateEvent_ScanStarted" in block
    assert "Add-SapwoodRecentScanRootPath" in block


def test_window_context_initializes_recent_scan_root_paths(script_text: str) -> None:
    init = script_text.find("function Initialize-SapwoodWindowUiScanContext")
    assert init >= 0
    block_end = script_text.find("function Get-SapwoodWindowUiScanContext", init)
    block = script_text[init:block_end]
    assert "RecentScanRootPaths" in block


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for Recent paths tests")
    return ps


def test_pester_recent_paths_suite(pwsh: Path) -> None:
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
        env={**os.environ, "PYTEST_XDIST_AUTO_NUM_WORKERS": "2"},
    )
    assert result.returncode == 0, result.stdout + result.stderr
