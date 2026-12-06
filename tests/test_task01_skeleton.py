"""Task 1: Sapwood.ps1 skeleton — sections, parameters, parse."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"

REQUIRED_SECTIONS = (
    "requirements/preflight",
    "constants and data contracts",
    "scan-worker scriptblock",
    "aggregation",
    "queues/cancellation",
    "WPF XAML",
    "UI construction",
    "event handlers",
    "export",
    "shutdown",
    "entry point",
)


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_script_at_repo_root():
    assert SCRIPT.is_file()


@pytest.mark.parametrize("section", REQUIRED_SECTIONS)
def test_section_header_present(script_text: str, section: str):
    needle = f"# Section: {section}"
    assert needle in script_text, f"Missing section header: {needle}"


def test_launch_line_documented(script_text: str):
    assert "pwsh.exe -NoProfile -STA -File .\\Sapwood.ps1" in script_text


def test_param_defaults(script_text: str):
    assert "$MaxFileRecords = 2000000" in script_text
    assert "$MaxWorkingSetMiB = 1536" in script_text


def test_powershell_parse_zero_errors():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL)
    if ps is None:
        pytest.skip("No pwsh or powershell executable found")

    parse_cmd = (
        f"$errs = $null; "
        f"$null = [System.Management.Automation.Language.Parser]::ParseFile("
        f"'{SCRIPT.as_posix()}', [ref]$null, [ref]$errs); "
        f"if ($errs) {{ $errs | ForEach-Object {{ $_.ToString() }}; exit 1 }} "
        f"else {{ exit 0 }}"
    )
    result = subprocess.run(
        [str(ps), "-NoProfile", "-Command", parse_cmd],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
