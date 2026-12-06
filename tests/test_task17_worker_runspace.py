"""Task 17: MTA scan worker runspace with an isolated scriptblock."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "WorkerRunspace.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_worker_runspace_contract(script_text: str):
    assert "function Start-SapwoodScanWorker" in script_text
    assert "function Invoke-SapwoodScanWorkerCore" in script_text
    assert "ApartmentState" in script_text
    assert "UseNewThread" in script_text
    assert "SapwoodScanWorkerScript" in script_text
    worker = script_text.split("$script:SapwoodScanWorkerScript = @'", 1)[1].split("'@", 1)[0]
    assert "PresentationFramework" not in worker
    assert "DispatcherTimer" not in worker
    assert "class " not in worker


def test_pester_worker_runspace_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for worker runspace tests")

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
        timeout=180,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
