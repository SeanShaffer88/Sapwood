"""Task 34: Help/About tab with accounting policy and capability status."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "HelpAbout.Tests.ps1"

REQUIRED_PHRASES = ("logical", "allocated", "Reparse", "does not delete")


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
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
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
