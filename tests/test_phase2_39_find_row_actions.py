"""Phase 2 task 39: Find row actions, navigation, and CurrentView:Find CSV export."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "FindTab.Tests.ps1"


def _run_pester(ps: Path, pester_path: Path) -> subprocess.CompletedProcess[str]:
    command = (
        f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
        f"$r = Invoke-Pester -Path '{pester_path.as_posix()}' "
        "-FullNameFilter '*Find row actions*' -PassThru; "
        "if ($r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
    )
    return subprocess.run(
        [str(ps), "-NoProfile", "-STA", "-Command", command],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=180,
        check=False,
    )


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_find_row_actions_and_export_contract(script_text: str):
    assert "function Update-SapwoodUiPathActionFromFindSelection" in script_text
    assert "function Invoke-SapwoodUiHandleFindGridActivate" in script_text
    assert "function Get-SapwoodCsvExportFindRowsFromSnapshot" in script_text
    assert "'Find' { return 'CurrentView:Find' }" in script_text
    assert "FindTerm" in script_text
    assert "FindResultsCapped" in script_text
    assert "$findGrid.Add_SelectionChanged" in script_text
    assert "$findGrid.Add_MouseDoubleClick" in script_text
    assert "$findGrid.Add_PreviewKeyDown" in script_text
    assert "'FindGrid' { return 'Find' }" in script_text


def test_find_row_actions_pester():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ is not available")
    result = _run_pester(ps, PESTER_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr
