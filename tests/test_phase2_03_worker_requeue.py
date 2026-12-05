"""Phase 2 task 3: worker parent/open-folder requeue and cancel partial slices."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
REQUEUE_TESTS = ROOT / "tests" / "WorkerRequeue.Tests.ps1"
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


def test_worker_batch_requeues_open_folder_before_pending_copy(script_text: str):
    batch_start = script_text.find("function Send-SapwoodWorkerBatch")
    assert batch_start >= 0
    send_end = script_text.find("function Publish-SapwoodWorkerModelLists", batch_start)
    assert send_end > batch_start
    batch_body = script_text[batch_start:send_end]
    assert "OpenFolderIndex" in batch_body
    assert "PendingFolders.Add($openFolderIndex)" in batch_body.replace(" ", "")


def test_on_folder_closed_requeues_parent(script_text: str):
    core_start = script_text.find("function Invoke-SapwoodScanWorkerCore")
    assert core_start >= 0
    core_end = script_text.find("function Start-SapwoodScanWorker", core_start)
    assert core_end > core_start
    core_body = script_text[core_start:core_end]
    close_match = re.search(r"-OnFolderClosed\s*\{[^}]+\}", core_body, re.DOTALL)
    assert close_match is not None
    close_body = close_match.group(0)
    assert "FolderParentIndices" in close_body
    assert "PendingFolders.Add($parentIndex)" in close_body.replace(" ", "")


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for worker requeue tests")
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


def test_pester_worker_requeue_suite(pwsh: Path):
    _run_pester(pwsh, REQUEUE_TESTS)


def test_pester_cancel_throughput_still_passes(pwsh: Path):
    _run_pester(pwsh, CANCEL_TESTS)
