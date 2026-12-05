"""Phase 2 task 43: RFC 4180 snapshot reader."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "SnapshotFile.Tests.ps1"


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


def _pester_summary(result: subprocess.CompletedProcess[str]) -> dict:
    """Reads the PESTER_JSON line the bridge command emits.

    `ConvertTo-Json` collapses a one-element array to a bare object, so `tests` is
    normalised to a list here rather than at every call site.
    """
    for line in (result.stdout + result.stderr).splitlines():
        line = line.strip()
        if line.startswith("PESTER_JSON:"):
            summary = json.loads(line[len("PESTER_JSON:") :])
            tests = summary.get("tests")
            if isinstance(tests, dict):
                tests = [tests]
            summary["tests"] = tests or []
            return summary
    raise AssertionError(f"the bridge emitted no Pester summary: {result.stdout[-500:]}")


def _run_pester(ps: Path, pester_path: Path) -> subprocess.CompletedProcess[str]:
    # Emit the result as JSON on its own line. Asserting on Pester's console text
    # instead made this bridge depend on verbosity and on the suite failing: the
    # function name only reached stdout inside failure output, so the assertion
    # started failing the moment every test passed.
    command = (
        f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
        f"$r = Invoke-Pester -Path '{pester_path.as_posix()}' -PassThru; "
        "$summary = [pscustomobject]@{ total = $r.TotalCount; passed = $r.PassedCount; "
        "failed = $r.FailedCount; skipped = $r.SkippedCount; "
        "tests = @($r.Tests | ForEach-Object { [pscustomobject]@{ "
        "block = $(if ($null -ne $_.Block) { $_.Block.Name } else { '' }); "
        "name = $_.Name; result = $_.Result } }) } | ConvertTo-Json -Compress -Depth 5; "
        "Write-Output ('PESTER_JSON:' + $summary); "
        "if ($null -eq $r -or $r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
    )
    return subprocess.run(
        [str(ps), "-NoProfile", "-STA", "-Command", command],
        cwd=ROOT,
        capture_output=True,
        text=True,
        timeout=180,
        check=False,
    )


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_snapshot_reader_contract(script_text: str):
    assert "function Read-SapwoodSnapshotFile" in script_text
    assert "Unterminated quote on line" in script_text
    assert "SapwoodSnapshot version" in script_text
    assert "expected 13" in script_text or "expected $($folderColumnNames.Count)" in script_text


def test_snapshot_reader_pester():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ is not available")
    result = _run_pester(ps, PESTER_TESTS)
    assert result.returncode == 0, result.stdout + result.stderr

    summary = _pester_summary(result)
    assert summary["failed"] == 0, summary
    assert summary["total"] > 0, "the suite discovered no tests"
    # Pester 5.9.2 reports ExpandedName as the leaf name only, so the block has to
    # be carried separately or nothing identifies which Describe ran.
    blocks = {test.get("block") for test in summary["tests"]}
    assert "Read-SapwoodSnapshotFile" in blocks, (
        f"the reader suite did not run; blocks discovered: {sorted(str(b) for b in blocks)}"
    )


def test_pester_summary_parses_the_bridge_line_without_powershell():
    """The Linux job has no pwsh, so the parser still needs coverage there."""
    payload = {
        "total": 9,
        "passed": 9,
        "failed": 0,
        "skipped": 0,
        "tests": [
            {"block": "Read-SapwoodSnapshotFile", "name": "rejects version 2", "result": "Passed"},
        ],
    }
    stdout = "\x1b[95mStarting discovery in 1 files.\x1b[0m\nPESTER_JSON:" + json.dumps(payload) + "\n"
    result = subprocess.CompletedProcess(args=[], returncode=0, stdout=stdout, stderr="")
    assert _pester_summary(result) == payload


def test_pester_summary_fails_loudly_when_the_bridge_emits_nothing_parsable():
    result = subprocess.CompletedProcess(args=[], returncode=0, stdout="Discovery found 9 tests.", stderr="")
    with pytest.raises(AssertionError, match="no Pester summary"):
        _pester_summary(result)


def test_the_bridge_command_reports_a_structured_result():
    """Asserting on Pester's console text broke the moment the suite went green.

    The function name only reached stdout inside failure output, so the bridge
    depended on verbosity and on tests failing. It now reads counts and expanded
    test names from the returned object.
    """
    source = Path(__file__).read_text(encoding="utf-8")
    assert "PESTER_JSON:" in source
    assert "$_.Block.Name" in source, "a test name alone does not say which Describe ran"
    assert "$r.FailedCount" in source


def test_pester_summary_normalises_a_single_test_to_a_list():
    """ConvertTo-Json drops the array wrapper when there is only one element."""
    payload = {"total": 1, "passed": 1, "failed": 0, "skipped": 0,
               "tests": {"block": "Read-SapwoodSnapshotFile", "name": "rejects version 2", "result": "Passed"}}
    result = subprocess.CompletedProcess(
        args=[], returncode=0, stdout="PESTER_JSON:" + json.dumps(payload) + "\n", stderr=""
    )
    summary = _pester_summary(result)
    assert summary["tests"] == [payload["tests"]]
