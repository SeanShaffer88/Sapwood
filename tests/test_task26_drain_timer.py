"""Task 26: DispatcherTimer queue drain with a per-tick work budget."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "DrainTimer.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_drain_timer_contract(script_text: str):
    assert "function Invoke-SapwoodUiDrainQueueTick" in script_text
    assert "function Start-SapwoodUiQueueDrainTimer" in script_text
    assert "SapwoodQueueDrainMaxEntriesPerTick" in script_text
    assert "DispatcherTimer" in script_text
    worker_start = script_text.index("$script:SapwoodScanWorkerScript")
    worker_end = script_text.index("function Invoke-SapwoodScanWorkerCore")
    worker_script = script_text[worker_start:worker_end]
    assert "DispatcherTimer" not in worker_script


def test_pester_drain_timer_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for drain timer tests")

    assert PESTER_TESTS.is_file()
    result = subprocess.run(
        [
            str(ps),
            "-NoProfile",
            "-STA",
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
