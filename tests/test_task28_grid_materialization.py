"""Task 28: folder and file grid row materialization with in-code sort."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "GridMaterialization.Tests.ps1"
GRID_DOC = ROOT / "docs" / "technical" / "grid-materialization.md"

ANSI = re.compile(r"\x1b\[[0-9;]*m")


def _readable(output: str) -> str:
    """Pester colourises its console output; the codes bury the reason in CI.

    The failure this bridge reported in run 47576978742 began with two escape
    sequences and reached the actual assertion only after the discovery banner.
    """
    return ANSI.sub("", output)


def _resolve_powershell(min_major: int = 7, min_minor: int = 4) -> Path | None:
    candidates = (
        shutil.which("pwsh"),
        os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "PowerShell", "7", "pwsh.exe"),
    )
    for candidate in candidates:
        if not candidate:
            continue
        path = Path(candidate)
        if not path.is_file():
            continue
        version_cmd = (
            f"$v = $PSVersionTable.PSVersion; "
            f"if ($v.Major -gt {min_major} -or "
            f"($v.Major -eq {min_major} -and $v.Minor -ge {min_minor})) {{ exit 0 }} "
            "else { exit 1 }"
        )
        probe = subprocess.run(
            [str(path), "-NoProfile", "-Command", version_cmd],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=30,
            check=False,
        )
        if probe.returncode == 0:
            return path
    return None


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_grid_materialization_contract(script_text: str):
    assert "function Get-SapwoodFolderDetailsGridRows" in script_text
    assert "function Get-SapwoodFolderDetailsGridSignature" in script_text
    assert "Get-SapwoodFolderDetailsGridRows" in script_text
    assert "ICollectionView" not in script_text
    assert "function Update-SapwoodFolderDetailsGrid" in script_text
    drain_start = script_text.index("function Invoke-SapwoodUiDrainQueueTick")
    drain_end = script_text.index("function Close-SapwoodUiHostedScan")
    drain_body = script_text[drain_start:drain_end]
    assert "Update-SapwoodFolderDetailsGrid" in drain_body
    grid_update_start = script_text.index("function Update-SapwoodFolderDetailsGrid")
    grid_update_end = script_text.index("function Update-SapwoodLargestFilesGrid")
    grid_update_body = script_text[grid_update_start:grid_update_end]
    assert "Get-SapwoodFolderDetailsGridRows" in grid_update_body


def test_pester_grid_materialization_suite():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for grid materialization tests")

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
    assert result.returncode == 0, _readable(result.stdout + result.stderr)


def test_the_wall_clock_budget_takes_the_best_of_several_attempts():
    """AUDIT.md finding F20: one measurement on a shared runner is the runner's number.

    CI passed this suite in the Pester step and then measured 4.36s against the 2s
    budget in the pytest bridge -- same machine, minutes apart.
    """
    text = PESTER_TESTS.read_text(encoding="utf-8")
    loop = text.index("for ($attempt = 0; $attempt -lt 3; $attempt++)")
    copy = text.index("Copy-SapwoodCompactModelLists -Source $model", loop)
    start = text.index("[System.Diagnostics.Stopwatch]::StartNew()", loop)
    stop = text.index("$sw.Stop()", loop)
    assert loop < copy < start < stop, (
        "each attempt must time a fresh copy of the model lists, or the second and "
        "third attempts measure a warm cache instead of the product"
    )
    assert "$bestSeconds = [double]::MaxValue" in text
    assert "if ($sw.Elapsed.TotalSeconds -lt $bestSeconds)" in text

    # Asserting on the number keeps the seconds in the failure message; asserting
    # on a boolean reported only "Expected $true, but got $false".
    assert "$bestSeconds | Should -BeLessThan 2" in text
    assert "Should -Be $true" not in text.split("sorts ten thousand rows", 1)[1][:1200]


def test_the_documented_grid_budget_matches_the_suite():
    """The 2s budget is published, so the suite and the doc move together."""
    doc = GRID_DOC.read_text(encoding="utf-8")
    assert "10k file rows under root in under 2 seconds" in doc
    assert "Should -BeLessThan 2" in PESTER_TESTS.read_text(encoding="utf-8")
