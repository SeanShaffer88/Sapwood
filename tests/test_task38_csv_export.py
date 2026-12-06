"""Task 38: CSV export save dialog, overwrite confirm, and scoped snapshots."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "CsvExportIntegration.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_csv_export_integration_contract(script_text: str):
    export_start = script_text.index("# Section: export")
    export_end = script_text.index("# Section: shutdown")
    export_body = script_text[export_start:export_end]
    assert "function Export-SapwoodCsvFromSnapshot" in export_body
    assert "function New-SapwoodCsvExportUiSnapshot" in export_body
    assert "function Invoke-SapwoodUiHandleExportCsv" in export_body
    assert "function Invoke-SapwoodCsvSaveFileDialog" in export_body
    assert "$exportCsvButton.Add_Click" in script_text


def test_pester_csv_export_integration_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for CSV export integration tests")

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
        timeout=900,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
