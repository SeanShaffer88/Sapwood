"""Task 56: Generate-LargeTree.ps1 cannot silently rewrite the committed golden
manifest (AUDIT.md finding F8).

`tests/fixtures/large-tree/expected-logical.json` is tracked in git and is the
golden total for M1.Scanner.Tests.ps1, RepeatScan.Memory.Tests.ps1,
FixtureManifest.Tests.ps1 and Invoke-PerformanceBenchmark.ps1. The generator
accepted `-FileCount` up to 2,000,000 and wrote that manifest unconditionally.
"""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ROOT / "tests" / "fixtures"
GENERATOR = FIXTURES / "Generate-LargeTree.ps1"
GOLDEN_MANIFEST = FIXTURES / "large-tree" / "expected-logical.json"
PESTER_TESTS = ROOT / "tests" / "LargeTreeGuard.Tests.ps1"


def _resolve_powershell() -> Path | None:
    for candidate in (
        shutil.which("pwsh"),
        os.path.join(os.environ.get("ProgramFiles", r"C:\Program Files"), "PowerShell", "7", "pwsh.exe"),
        shutil.which("powershell"),
        shutil.which("powershell.exe"),
    ):
        if not candidate:
            continue
        path = Path(candidate)
        if path.is_file():
            return path
    return None


def _generator_text() -> str:
    assert GENERATOR.is_file(), f"Missing generator at {GENERATOR}"
    return GENERATOR.read_text(encoding="utf-8")


def test_guard_exists_and_explains_itself():
    text = _generator_text()
    assert "[switch] $Force" in text
    assert "Refusing to overwrite the committed golden manifest" in text
    assert "-OutputDirectory to build a scratch tree" in text


def test_guard_defaults_match_the_committed_manifest():
    manifest = json.loads(GOLDEN_MANIFEST.read_text(encoding="utf-8"))
    text = _generator_text()
    assert f"$committedFileCount = {manifest['fileCount']}" in text
    assert f"$committedFilesPerDirectory = {manifest['filesPerDirectory']}" in text


def test_guard_runs_before_any_file_is_touched():
    text = _generator_text()
    guard = text.find("Refusing to overwrite the committed golden manifest")
    destructive = text.find("Remove-Item -LiteralPath $treeRoot")
    created = text.find("New-Item -ItemType Directory -Path $treeRoot")
    # The manifest write goes through the LF fixture helper: Set-Content emits
    # CRLF on Windows and dirtied the committed manifest. AUDIT.md finding F17.
    written = text.find("Write-SapwoodFixtureText -LiteralPath $manifestPath")
    assert 0 < guard < destructive < created < written, (
        f"guard at {guard}, delete at {destructive}, create at {created}, write at {written}"
    )


def test_guard_compares_resolved_paths_case_insensitively():
    text = _generator_text()
    assert "[System.IO.Path]::GetFullPath(" in text
    assert "[System.StringComparison]::OrdinalIgnoreCase" in text


def test_guard_ignores_an_ending_directory_separator():
    """GetFullPath keeps a trailing separator, so 'large-tree/' bypassed the guard.

    CI caught this: the generator ran with a trailing slash, the comparison said
    "not the canonical directory", and the committed golden manifest was
    rewritten with FileCount 40 -- which then failed FixtureManifest.Tests.ps1
    later in the same run. Both sides must be trimmed, and a root path must keep
    its only separator.
    """
    text = _generator_text()
    assert text.count(".TrimEnd(") == 2, "both resolved paths must be trimmed"
    assert "[System.IO.Path]::DirectorySeparatorChar" in text
    assert "[System.IO.Path]::AltDirectorySeparatorChar" in text
    assert text.count("[System.IO.Path]::GetPathRoot(") == 2, (
        "the root-path guard is what stops 'C:\\' being trimmed to 'C:'"
    )
    # Trimming must happen before the comparison, not after.
    assert text.index(".TrimEnd(") < text.index("[System.StringComparison]::OrdinalIgnoreCase")

    suite = PESTER_TESTS.read_text(encoding="utf-8")
    assert "'large-tree/'" in suite, "the trailing-slash case must stay covered"


def test_the_golden_manifest_values_are_pinned():
    """An accidental -Force run would rewrite these; fail loudly instead.

    Four suites and a benchmark read this file as the golden 100k total.
    """
    manifest = json.loads(GOLDEN_MANIFEST.read_text(encoding="utf-8"))
    assert manifest == {
        "logicalTotal": 12599823,
        "fileCount": 100000,
        "filesPerDirectory": 500,
        "generator": "Generate-LargeTree.ps1",
    }, "the committed golden manifest changed; was the generator run with -Force?"


def test_pester_suite_covers_the_guard():
    assert PESTER_TESTS.is_file(), f"Missing Pester suite at {PESTER_TESTS}"
    text = PESTER_TESTS.read_text(encoding="utf-8")
    assert "committed golden manifest" in text
    assert "Get-FileHash" in text, "the suite must prove the manifest bytes are untouched"
    assert "large-tree-guard-scratch" in text


def test_scratch_directories_are_ignored():
    ignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
    assert "tests/fixtures/large-tree-*scratch*/" in ignore
    # The committed manifest must never match an ignore pattern.
    assert "tests/fixtures/large-tree/expected-logical.json" not in ignore


def test_pester_large_tree_guard_suite():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for the generator guard suite")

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
        timeout=300,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
