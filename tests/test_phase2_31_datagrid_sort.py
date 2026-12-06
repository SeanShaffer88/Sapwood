"""Phase 2 task 31: DataGrid header-click sort infrastructure."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "DataGridSort.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_datagrid_sort_contract(script_text: str):
    assert "function Invoke-SapwoodUiHandleDataGridSorting" in script_text
    assert "function Reset-SapwoodDataGridSortState" in script_text
    assert "function Get-SapwoodDataGridFirstClickDirection" in script_text
    assert "$EventArgs.Handled = $true" in script_text
    assert "Register-SapwoodDataGridSortingHandler -Window $Window -Grid $folderDetailsGrid" in script_text
    assert "Register-SapwoodDataGridSortingHandler -Window $Window -Grid $filesGrid" in script_text
    assert "Register-SapwoodDataGridSortingHandler -Window $Window -Grid $issuesGrid" in script_text
    assert "ICollectionView" not in script_text
    assert "SortDescriptions.Add" not in script_text
    assert "Reset-SapwoodDataGridSortState -Window $Window" in script_text


def test_pester_datagrid_sort_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for DataGrid sort tests")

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
    assert result.returncode == 0, result.stdout + "\n" + result.stderr
