"""Phase 2 task 34: extension key helper and worker rollup dictionaries."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
EXTENSION_TESTS = ROOT / "tests" / "ExtensionRollup.Tests.ps1"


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
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_extension_rollup_functions_present(script_text: str):
    assert "function Get-SapwoodFileExtensionKey" in script_text
    assert "function Add-SapwoodExtensionRollupFile" in script_text
    assert "function Initialize-SapwoodWorkerExtensionRollup" in script_text


def test_traversal_updates_extension_rollup_on_worker_scan_clock(script_text: str):
    start = script_text.find("function Invoke-SapwoodScanTraversal")
    assert start >= 0
    end = script_text.find("function Invoke-SapwoodHeadlessScan", start)
    if end < 0:
        end = script_text.find("function Invoke-SapwoodScanWorkerCore", start)
    assert end > start
    body = script_text[start:end]
    assert "Add-SapwoodExtensionRollupFile" in body
    assert "ExtensionRollupBytes" in body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for extension rollup tests")
    return ps


def test_pester_extension_rollup_suite(pwsh: Path):
    assert EXTENSION_TESTS.is_file()
    result = _run_pester(pwsh, EXTENSION_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr
