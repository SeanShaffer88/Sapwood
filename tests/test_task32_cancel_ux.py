"""Task 32: Cancel UX and Cancelling summary state."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "CancelUx.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_cancel_ux_contract(script_text: str):
    assert "function Invoke-SapwoodUiHandleCancelScan" in script_text
    assert "Cancelling — waiting for filesystem operation" in script_text
    handle_start = script_text.index("function Invoke-SapwoodUiHandleCancelScan")
    handle_end = script_text.index("function Test-SapwoodUiScanStateRequiresDiscardConfirm")
    handle_body = script_text[handle_start:handle_end]
    assert "AsyncWaitHandle.WaitOne" not in handle_body
    assert "BeginStop" not in handle_body
    drain_start = script_text.index("function Invoke-SapwoodUiDrainQueueTick")
    drain_end = script_text.index("function Close-SapwoodUiHostedScan")
    drain_body = script_text[drain_start:drain_end]
    assert "Handle.IsCompleted" in drain_body


def test_pester_cancel_ux_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for cancel UX tests")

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
