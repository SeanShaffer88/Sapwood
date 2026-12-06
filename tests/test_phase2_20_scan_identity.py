"""Phase 2 task 20: capture and propagate scan identity (WindowsIdentity.Name)."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "ScanIdentity.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_start_hosted_scan_captures_identity_on_ui_thread(script_text: str) -> None:
    start = script_text.find("function Start-SapwoodUiHostedScan")
    assert start >= 0
    end = script_text.find("function Stop-SapwoodUiQueueDrainTimer", start)
    assert end > start
    body = script_text[start:end]
    assert "Invoke-SapwoodUiCaptureScanIdentityForScanStart" in body
    assert "WindowsIdentity" in script_text


def test_window_context_initializes_scan_identity(script_text: str) -> None:
    init = script_text.find("function Initialize-SapwoodWindowUiScanContext")
    assert init >= 0
    block_end = script_text.find("function Get-SapwoodWindowUiScanContext", init)
    block = script_text[init:block_end]
    assert "ScanIdentity" in block


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for scan identity tests")
    return ps


def test_pester_scan_identity_suite(pwsh: Path) -> None:
    assert PESTER_TESTS.is_file()
    result = subprocess.run(
        [
            str(pwsh),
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
