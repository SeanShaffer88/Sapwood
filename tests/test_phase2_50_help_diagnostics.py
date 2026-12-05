"""Phase 2 task 50: Help/About phase 2 copy and diagnostics scan snapshot fields."""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
DIAGNOSTICS_PESTER = ROOT / "tests" / "DiagnosticsDump.Tests.ps1"
HELP_PESTER = ROOT / "tests" / "HelpAbout.Tests.ps1"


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


def _run_pester(ps: Path, pester_path: Path) -> subprocess.CompletedProcess[str]:
    command = (
        f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
        f"$r = Invoke-Pester -Path '{pester_path.as_posix()}' -PassThru; "
        "if ($r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
    )
    return subprocess.run(
        [str(ps), "-NoProfile", "-STA", "-Command", command],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=900,
        check=False,
    )


def _extract_function_body(script_text: str, function_name: str) -> str:
    marker = f"function {function_name}"
    start = script_text.index(marker)
    brace = script_text.index("{", start)
    depth = 0
    for index in range(brace, len(script_text)):
        char = script_text[index]
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return script_text[brace : index + 1]
    raise AssertionError(f"Unclosed function body for {function_name}")


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for Help/diagnostics tests")
    return ps


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_help_and_diagnostics_helpers_present(script_text: str):
    for name in (
        "Get-SapwoodHelpAboutPhase2UiText",
        "Get-SapwoodDiagnosticsScanResultsLines",
        "Get-SapwoodTreeChildCapHitFolderCount",
    ):
        assert f"function {name}" in script_text


def test_diagnostics_dump_does_not_emit_scanned_paths(script_text: str):
    dump_body = _extract_function_body(script_text, "New-SapwoodDiagnosticsDumpText")
    scan_body = _extract_function_body(script_text, "Get-SapwoodDiagnosticsScanResultsLines")
    combined = dump_body + scan_body
    assert "Get-FolderPath" not in combined
    assert "Get-FilePath" not in combined
    assert not re.search(r"Path\s*:", combined)


def test_pester_diagnostics_dump_suite(pwsh: Path):
    assert DIAGNOSTICS_PESTER.is_file()
    result = _run_pester(pwsh, DIAGNOSTICS_PESTER)
    assert result.returncode == 0, result.stdout + result.stderr


def test_pester_help_about_suite(pwsh: Path):
    assert HELP_PESTER.is_file()
    result = _run_pester(pwsh, HELP_PESTER)
    assert result.returncode == 0, result.stdout + result.stderr
