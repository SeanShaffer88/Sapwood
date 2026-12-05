"""Phase 2 task 7: consolidated slice, cancel partial, and requeue batch acceptance."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
ACCEPTANCE_TESTS = ROOT / "tests" / "SliceRequeueAcceptance.Tests.ps1"
PHASE1_SLICE_REQUEUE_PESTER = (
    ROOT / "tests" / "SliceLists.Tests.ps1",
    ROOT / "tests" / "EnumerateSliceStarts.Tests.ps1",
    ROOT / "tests" / "SliceRangeHelpers.Tests.ps1",
    ROOT / "tests" / "WorkerRequeue.Tests.ps1",
    ROOT / "tests" / "CancelThroughput.Tests.ps1",
)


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
def pwsh() -> Path:
    ps = _resolve_powershell()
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
