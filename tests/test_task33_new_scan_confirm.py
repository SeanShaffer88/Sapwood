"""Task 33: New-scan confirmation and in-memory result discard."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "NewScanConfirm.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_new_scan_confirm_contract(script_text: str):
    assert "function Invoke-SapwoodUiPromptDiscardScanResults" in script_text
    assert "function Clear-SapwoodUiInMemoryScanResults" in script_text
    assert "Discard the current scan results and start a new scan?" in script_text
    validation_start = script_text.index("function Invoke-SapwoodUiHandleScanRootValidation")
    validation_end = script_text.index("function Invoke-SapwoodRegisterMainWindowEventHandlers")
    validation_body = script_text[validation_start:validation_end]
    assert "DiscardConfirmPromptRequested" in validation_body
    assert "ConfirmDiscardResults" in validation_body


def test_pester_new_scan_confirm_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for new-scan confirm tests")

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
                "exit $r.FailedCount"
            ),
        ],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=900,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
