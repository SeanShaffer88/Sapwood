"""Phase 2 task 52: Keywords tab, keyword search over names, hotspots, CSV export, and -KeywordFile headless block."""

from __future__ import annotations

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "KeywordsTab.Tests.ps1"
FIXTURE_ROOT = ROOT / "tests" / "fixtures" / "standard-tree"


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
        [str(ps), "-NoProfile", "-Command", command],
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


def test_keywords_tab_controls_and_contract(script_text: str):
    for name in (
        "KeywordsTabItem",
        "KeywordsTextBox",
        "KeywordsRunButton",
        "KeywordsLoadButton",
        "KeywordsShowAllButton",
        "KeywordsSummaryGrid",
        "KeywordsFoldersGrid",
        "KeywordsFilesGrid",
        "KeywordsBannerText",
    ):
        assert f'x:Name="{name}"' in script_text, name

    assert "SapwoodKeywordsMaxRows = 1000" in script_text
    assert "SapwoodKeywordMinLength = 2" in script_text
    assert "[string] $KeywordFile" in script_text
    for function_name in (
        "Get-SapwoodKeywordListFromText",
        "Read-SapwoodKeywordFile",
        "Invoke-SapwoodKeywordSearch",
        "Get-SapwoodKeywordHitCounts",
        "Get-SapwoodKeywordFolderRows",
        "Get-SapwoodKeywordFileRows",
        "Get-SapwoodKeywordReport",
        "Invoke-SapwoodUiRunKeywords",
        "Get-SapwoodCsvExportKeywordsRowsFromSnapshot",
        "Get-SapwoodHeadlessKeywordReport",
    ):
        assert f"function {function_name}" in script_text, function_name

    assert "'Keywords' { return 'CurrentView:Keywords' }" in script_text
    # Names only: the keyword search must not open files.
    search_start = script_text.index("function Invoke-SapwoodKeywordSearch")
    search_end = script_text.index("function Test-SapwoodKeywordHitMatchesFilter")
    search_body = script_text[search_start:search_end]
    assert "ReadAllText" not in search_body
    assert "Get-Content" not in search_body
    assert "OpenRead" not in search_body


def test_keywords_headless_json_block():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ is not available")

    with tempfile.TemporaryDirectory(prefix="SapwoodKeywords_") as temp_dir:
        keyword_file = Path(temp_dir) / "keywords.txt"
        keyword_file.write_text("# header\n.txt\nSUB\nzz-no-match\n", encoding="utf-8")
        result = subprocess.run(
            [
                str(ps),
                "-NoProfile",
                "-File",
                str(SCRIPT),
                "-Headless",
                "-RootPath",
                str(FIXTURE_ROOT),
                "-KeywordFile",
                str(keyword_file),
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
        assert result.returncode == 0, result.stdout + "\n" + result.stderr
        payload = json.loads(result.stdout.strip().splitlines()[-1])

    block = payload["keywords"]
    assert block["keywords"] == [".txt", "SUB", "zz-no-match"]
    assert block["capped"] is False
    per_keyword = {entry["keyword"]: entry for entry in block["perKeyword"]}
    assert per_keyword[".txt"]["fileHits"] >= 3
    assert per_keyword["SUB"]["folderHits"] == 1
    assert per_keyword["zz-no-match"]["fileHits"] == 0
    assert per_keyword["zz-no-match"]["folderHits"] == 0
    kinds = {row["kind"] for row in block["folders"]}
    assert "Name match" in kinds
    assert "Hotspot" in kinds
    assert all(row["path"].lower().endswith(".txt") for row in block["files"])


def test_keywords_missing_file_reports_error():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ is not available")

    with tempfile.TemporaryDirectory(prefix="SapwoodKeywords_") as temp_dir:
        missing = Path(temp_dir) / "missing.txt"
        result = subprocess.run(
            [
                str(ps),
                "-NoProfile",
                "-File",
                str(SCRIPT),
                "-Headless",
                "-RootPath",
                str(FIXTURE_ROOT),
                "-KeywordFile",
                str(missing),
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=180,
            check=False,
        )
    assert result.returncode == 0, result.stdout + "\n" + result.stderr
    payload = json.loads(result.stdout.strip().splitlines()[-1])
    assert "keywordsError" in payload
    assert "keywords" not in payload


def test_keywords_pester():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ is not available")
    result = _run_pester(ps, PESTER_TESTS)
    assert result.returncode == 0, result.stdout + "\n" + result.stderr
