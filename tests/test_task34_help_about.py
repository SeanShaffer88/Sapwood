"""Task 34: Help/About tab with accounting policy and capability status."""

from __future__ import annotations

import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "HelpAbout.Tests.ps1"

REQUIRED_PHRASES = ("logical", "allocated", "Reparse", "does not delete")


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


def test_help_about_contract(script_text: str):
    assert "$script:SapwoodHelpAboutTextResource" in script_text
    assert "function Get-SapwoodHelpAboutTextResource" in script_text
    assert "function Get-SapwoodHelpAboutText" in script_text
    assert "function Update-SapwoodHelpAboutPresentation" in script_text
    assert 'x:Name="HelpAboutTextBlock"' in script_text
    assert "$script:SapwoodTestedPowerShellVersion" in script_text
    assert "$script:SapwoodTestedOperatingSystem" in script_text


def test_help_text_resource_required_phrases(script_text: str):
    marker = "$script:SapwoodHelpAboutTextResource = @'"
    start = script_text.index(marker)
    end = script_text.index("'@", start + len(marker))
    resource = script_text[start:end]
    for phrase in REQUIRED_PHRASES:
        assert phrase in resource, f"Missing required phrase {phrase!r} in help resource"


def test_pester_help_about_suite():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for Help/About tests")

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
    assert result.returncode == 0, result.stdout + result.stderr
