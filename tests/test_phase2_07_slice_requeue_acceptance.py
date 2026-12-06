"""Phase 2 task 7: consolidated slice, cancel partial, and requeue batch acceptance."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
ACCEPTANCE_TESTS = ROOT / "tests" / "SliceRequeueAcceptance.Tests.ps1"
PHASE1_SLICE_REQUEUE_PESTER = (
    ROOT / "tests" / "SliceLists.Tests.ps1",
    ROOT / "tests" / "EnumerateSliceStarts.Tests.ps1",
    ROOT / "tests" / "SliceRangeHelpers.Tests.ps1",
    ROOT / "tests" / "WorkerRequeue.Tests.ps1",
    ROOT / "tests" / "CancelThroughput.Tests.ps1",
)


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for slice/requeue acceptance tests")
    return ps


def _run_pester(pwsh: Path, path: Path) -> None:
    assert path.is_file()
    result = subprocess.run(
        [
            str(pwsh),
            "-NoProfile",
            "-Command",
            (
                f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
                f"$r = Invoke-Pester -Path '{path.as_posix()}' -PassThru; "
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


def test_pester_slice_requeue_acceptance_suite(pwsh: Path):
    _run_pester(pwsh, ACCEPTANCE_TESTS)


@pytest.mark.parametrize("pester_path", PHASE1_SLICE_REQUEUE_PESTER, ids=lambda p: p.name)
def test_pester_phase1_slice_requeue_regression(pwsh: Path, pester_path: Path):
    _run_pester(pwsh, pester_path)
