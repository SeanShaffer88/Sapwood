"""Phase 2 task 2: enumerate-start slice indices and OnFolderEnumerateStarted hook."""

from __future__ import annotations

import re
import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "EnumerateSliceStarts.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_scan_traversal_exposes_enumerate_started_hook(script_text: str):
    assert "OnFolderEnumerateStarted" in script_text
    traversal_match = re.search(
        r"function Invoke-SapwoodScanTraversal\s*\{",
        script_text,
    )
    assert traversal_match is not None
    start = traversal_match.start()
    end = script_text.find("function Invoke-SapwoodHeadlessScan", start)
    assert end > start
    traversal_body = script_text[start:end]
    assert "FolderOwnFileStartIndices" in traversal_body
    assert "FolderChildFolderStartIndices" in traversal_body
    assert re.search(r"(?i)\bSort-Object\b", traversal_body) is None


def test_worker_core_wires_enumerate_started_hook(script_text: str):
    core_start = script_text.find("function Invoke-SapwoodScanWorkerCore")
    assert core_start >= 0
    core_end = script_text.find("function Start-SapwoodScanWorker", core_start)
    assert core_end > core_start
    core_body = script_text[core_start:core_end]
    assert "-OnFolderEnumerateStarted" in core_body
    assert "OpenFolderIndex" in core_body


@pytest.fixture(scope="module")
def pwsh() -> Path:
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for enumerate slice tests")
    return ps


def test_pester_enumerate_slice_starts_suite(pwsh: Path):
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
