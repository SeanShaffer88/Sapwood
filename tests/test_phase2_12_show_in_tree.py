"""Phase 2 task 12: Show in tree navigation and status button."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "ShowInTree.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_show_in_tree_contract(script_text: str):
    assert "function Select-SapwoodFolderInTree" in script_text
    assert "function Invoke-SapwoodUiHandleShowInTree" in script_text
    assert 'x:Name="ShowInTreeButton"' in script_text
    assert 'Content="Show in tree"' in script_text
    assert "$showInTreeButton.Add_Click" in script_text
    assert "Get-SapwoodTreeItemFolderIndex" in script_text
    assert "Expand-SapwoodFolderTreeItem" in script_text


def test_pester_show_in_tree_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for Show in tree tests")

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
    if result.returncode != 0:
        raise AssertionError(
            "Show in tree Pester suite failed\n"
            f"stdout:\n{result.stdout}\n"
            f"stderr:\n{result.stderr}"
        )
