"""Task 20: M1 headless scanner logical totals and enumeration policy."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
PESTER_TESTS = ROOT / "tests" / "M1.Scanner.Tests.ps1"


def test_m1_scanner_pester_suite_exists():
    assert PESTER_TESTS.is_file(), f"Missing Pester suite at {PESTER_TESTS}"


def test_pester_m1_scanner_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for M1 scanner tests")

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
        timeout=900,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
