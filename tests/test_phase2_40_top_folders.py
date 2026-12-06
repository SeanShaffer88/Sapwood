"""Phase 2 task 40: Top Folders tab, scopes, and 1000-row cap."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "TopFolders.Tests.ps1"


def _run_pester(ps: Path, pester_path: Path) -> subprocess.CompletedProcess[str]:
    command = (
        f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
        f"$r = Invoke-Pester -Path '{pester_path.as_posix()}' -PassThru; "
        "if ($r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
    )
    return subprocess.run(
        [str(ps), "-NoProfile", "-Command", command],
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


def test_top_folders_tab_and_cap_constant(script_text: str):
    assert 'x:Name="TopFoldersTabItem"' in script_text
    assert 'x:Name="TopFoldersGrid"' in script_text
    assert 'x:Name="TopFoldersRefreshButton"' in script_text
    assert "SapwoodTopFoldersMaxRows = 1000" in script_text
    assert "function Get-SapwoodTopFoldersView" in script_text
    assert "function Invoke-SapwoodUiHandleTopFoldersGridActivate" in script_text
    assert "Register-SapwoodDataGridSortingHandler -Window $Window -Grid $topFoldersGrid" in script_text
    assert "[System.Array]::Sort($indices, $pathComparison)" in script_text
    assert "[System.Array]::Sort($indices, $rankComparison)" in script_text


def test_top_folders_pester():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ is not available")
    result = _run_pester(ps, PESTER_TESTS)
    assert result.returncode == 0, result.stdout + "\n" + result.stderr
