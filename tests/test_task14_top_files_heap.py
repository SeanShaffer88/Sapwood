"""Task 14: incremental top-1000 largest files min-heap."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "TopFilesHeap.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_top_files_heap_functions_present(script_text: str):
    assert "function New-SapwoodTopFilesHeap" in script_text
    assert "function Add-SapwoodTopFilesCandidate" in script_text
    assert "function Get-SapwoodTopFilesSnapshot" in script_text
    assert "PriorityQueue[int, long]" in script_text


def test_pester_top_files_heap_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL)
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
