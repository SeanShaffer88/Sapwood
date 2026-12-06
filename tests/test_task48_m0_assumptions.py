"""Task 48: M0 environment assumptions approval document."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs" / "m0-assumptions.md"
PESTER_TESTS = ROOT / "tests" / "M0Assumptions.Tests.ps1"


@pytest.fixture(scope="module")
def doc_text() -> str:
    assert DOC.is_file(), f"Missing doc at {DOC}"
    return DOC.read_text(encoding="utf-8")


def test_m0_assumptions_doc_exists():
    assert DOC.is_file()


def test_m0_assumptions_references_allocation_feasibility(doc_text: str):
    assert "allocation-feasibility.md" in doc_text


def test_pester_m0_assumptions_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL)
    if ps is None:
        pytest.skip("No pwsh or powershell executable found")

    assert PESTER_TESTS.is_file()
    result = subprocess.run(
        [
            str(ps),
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
        timeout=120,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
