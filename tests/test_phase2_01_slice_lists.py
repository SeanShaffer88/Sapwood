"""Phase 2 task 1: compact-model slice lists and headless scan invariants."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SLICE_TESTS = ROOT / "tests" / "SliceLists.Tests.ps1"
M1_TESTS = ROOT / "tests" / "M1.Scanner.Tests.ps1"
CANCEL_TESTS = ROOT / "tests" / "CancelThroughput.Tests.ps1"


def _run_pester(ps: Path, pester_path: Path, *, exclude_slow: bool = False) -> subprocess.CompletedProcess[str]:
    exclude = " -ExcludeTag 'Slow'" if exclude_slow else ""
    command = (
        f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
        f"$r = Invoke-Pester -Path '{pester_path.as_posix()}' -PassThru{exclude}; "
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
        pytest.skip("PowerShell 7.4+ (pwsh) is required for slice list tests")
    return ps


def test_pester_slice_lists_suite(pwsh: Path):
    assert SLICE_TESTS.is_file()
    result = _run_pester(pwsh, SLICE_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr


def test_pester_m1_headless_scan_fixtures(pwsh: Path):
    assert M1_TESTS.is_file()
    result = _run_pester(pwsh, M1_TESTS, exclude_slow=True)
    assert result.returncode == 0, result.stdout + result.stderr


def test_pester_cancel_headless_fixture(pwsh: Path):
    assert CANCEL_TESTS.is_file()
    result = _run_pester(pwsh, CANCEL_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr
