"""Task 19: test fixtures layout and expected-logical manifests."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests" / "fixtures"
PESTER_TESTS = ROOT / "tests" / "FixtureManifest.Tests.ps1"


def test_fixture_directories_exist():
    for name in ("standard-tree", "hidden-system", "reparse-cases"):
        assert (FIXTURES / name).is_dir(), f"Missing fixture package: {name}"
    assert (FIXTURES / "Generate-LargeTree.ps1").is_file()
    assert (FIXTURES / "large-tree" / "expected-logical.json").is_file()


def test_pester_fixture_manifest_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for fixture manifest tests")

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
        timeout=900,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
