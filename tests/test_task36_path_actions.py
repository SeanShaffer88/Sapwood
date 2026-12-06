"""Task 36: Open in Explorer and Copy Path toolbar wiring."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "PathActions.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_path_actions_contract(script_text: str):
    assert "function Invoke-SapwoodUiHandleCopyPath" in script_text
    assert "function Invoke-SapwoodUiHandleOpenInExplorer" in script_text
    assert "function Update-SapwoodPathActionButtons" in script_text
    assert "function Update-SapwoodUiPathActionFromFolderDetailsSelection" in script_text
    assert "function Set-SapwoodClipboardText" in script_text
    assert "$openInExplorerButton.Add_Click" in script_text
    assert "$copyPathButton.Add_Click" in script_text


def test_pester_path_actions_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for path action tests")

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
        timeout=900,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
