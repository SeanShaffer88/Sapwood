"""Phase 2 task 18: worker scan-start and scan-finish UTC ticks."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "ScanUtcTicks.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_traversal_captures_scan_clock_before_enumerate_loop(script_text: str):
    start = script_text.find("function Invoke-SapwoodScanTraversal")
    assert start >= 0
    end = script_text.find("function Invoke-SapwoodHeadlessScan", start)
    assert end > start
    body = script_text[start:end]
    assert "ScanStartedUtcTicks" in body
    assert "ScanFinishedUtcTicks" in body
    loop = body.find("while ($frameStack.Count -gt 0)")
    tick = body.find("$scanStartedUtcTicks = [DateTime]::UtcNow.Ticks")
    assert tick >= 0 and loop >= 0
    assert tick < loop


def test_batch_counts_include_scan_started_ticks(script_text: str):
    assert "ScanStartedUtcTicks" in script_text
    batch_start = script_text.find("function Get-SapwoodIssueStoreCountsForBatch")
    assert batch_start >= 0
    batch_end = script_text.find("function New-SapwoodHeapSnapshotThrottle", batch_start)
    batch_body = script_text[batch_start:batch_end]
    assert "ScanStartedUtcTicks" in batch_body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for scan UTC tick tests")
    return ps


def test_pester_scan_utc_ticks_suite(pwsh: Path) -> None:
    assert PESTER_TESTS.is_file()
    result = subprocess.run(
        [
            str(pwsh),
            "-NoProfile",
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
