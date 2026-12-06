"""Phase 2 task 35: publish extension rollup on heap throttle and final batch."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "ExtensionRollupPublish.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_send_worker_batch_publishes_extension_rollup_with_heap_throttle(script_text: str):
    start = script_text.find("function Send-SapwoodWorkerBatch")
    assert start >= 0
    end = script_text.find("function Publish-SapwoodWorkerModelLists", start)
    assert end > start
    body = script_text[start:end]
    assert "Add-SapwoodExtensionRollupToBatchCounts" in body
    assert "IncludeExtensionRollup $includeHeap" in body


def test_headless_summary_includes_extension_rollup_fields(script_text: str):
    start = script_text.find("function New-SapwoodHeadlessScanResultSummary")
    assert start >= 0
    end = script_text.find("function Invoke-SapwoodHeadlessEntryPoint", start)
    assert end > start
    body = script_text[start:end]
    assert "extensionRollupIncluded" in body
    assert "extensionRollupBytes" in body
    assert "extensionRollupCounts" in body


def test_ui_extension_rollup_swap_helper_present(script_text: str):
    assert "function Update-SapwoodUiExtensionRollupFromCounts" in script_text
    drain_start = script_text.find("function Invoke-SapwoodUiDrainQueueTick")
    assert drain_start >= 0
    drain_end = script_text.find("function Invoke-SapwoodUiTransitionScanState", drain_start)
    drain_body = script_text[drain_start:drain_end]
    assert "Update-SapwoodUiExtensionRollupFromCounts" in drain_body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for extension rollup publish tests")
    return ps


def test_pester_extension_rollup_publish_suite(pwsh: Path) -> None:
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
