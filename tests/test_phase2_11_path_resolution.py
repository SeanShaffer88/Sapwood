"""Phase 2 task 11: Resolve-SapwoodPathToFolderIndex via slice walks."""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PATH_RESOLUTION_TESTS = ROOT / "tests" / "PathResolution.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_resolve_path_to_folder_index_defined(script_text: str):
    assert re.search(r"function\s+Resolve-SapwoodPathToFolderIndex\b", script_text)


def test_resolve_path_uses_slice_ranges_not_full_path_maps(script_text: str):
    body = script_text.split("function Resolve-SapwoodPathToFolderIndex", 1)[1].split(
        "function Get-AllocationCapability", 1
    )[0]
    assert "Get-SapwoodChildFolderRange" in body
    assert "Get-SapwoodOwnFileRange" in body
    assert "Get-FolderPath" not in body
    assert "Get-FilePath" not in body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for path resolution tests")
    return ps


def _run_pester(pwsh: Path, path: Path) -> None:
    assert path.is_file()
    result = subprocess.run(
        [
            str(pwsh),
            "-NoProfile",
            "-Command",
            (
                f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
                f"$r = Invoke-Pester -Path '{path.as_posix()}' -PassThru; "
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


def test_pester_path_resolution_suite(pwsh: Path):
    _run_pester(pwsh, PATH_RESOLUTION_TESTS)
