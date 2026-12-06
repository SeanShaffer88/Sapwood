"""Phase 2 task 36: Extensions tab whole-scan and folder scopes."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "ExtensionsTab.Tests.ps1"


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


def test_extensions_tab_and_sort_handler_present(script_text: str):
    assert 'x:Name="ExtensionsGrid"' in script_text
    assert "function Get-SapwoodExtensionScopeView" in script_text
    assert "function Add-SapwoodExtensionAggregateSubtree" in script_text
    assert "Register-SapwoodDataGridSortingHandler -Window $Window -Grid $extensionsGrid" in script_text


def test_subtree_walk_uses_range_helpers_only(script_text: str):
    start = script_text.find("function Add-SapwoodExtensionAggregateSubtree")
    end = script_text.find("function New-SapwoodExtensionGridRowsFromDictionaries", start)
    assert start >= 0 and end > start
    body = script_text[start:end]
    assert "Get-SapwoodChildFolderRange" in body
    assert "Get-SapwoodOwnFileRange" not in body
    assert "Get-FilePath" not in body
    assert "FolderParentIndices" not in body


def test_extensions_scope_pester():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for Extensions tab tests")
    result = _run_pester(ps, PESTER_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr
