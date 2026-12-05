"""Task 31: Issues tab bounded sample, truncation banner, and path detail.

`docs/technical/issues-view.md` named this file as the pytest bridge "when present
in the repo" -- it was not, which left the Issues tab as the only detail view with
a Pester suite and no contract layer (AUDIT.md finding F10). Every assertion below
was read out of `Sapwood.ps1` before it was written; the wiring claims name the
enclosing function so a call that moves fails with the move visible.
"""

from __future__ import annotations

import os
import re
import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "IssuesView.Tests.ps1"

ANSI = re.compile(r"\x1b\[[0-9;]*m")

# The API table in docs/technical/issues-view.md, plus the helpers that table's
# prose names. A missing definition here means the doc and the script disagree.
DOCUMENTED_FUNCTIONS = (
    "Get-SapwoodIssuesUiModel",
    "Get-SapwoodIssuesGridRowsFromStore",
    "Get-SapwoodIssuesGridRowsFromSamples",
    "Get-SapwoodIssuesGridSignature",
    "Update-SapwoodIssuesGrid",
    "Get-SapwoodIssueStoreCountsForBatch",
    "Test-SapwoodUiIssuesTabIsSelected",
    "Get-SapwoodIssueCategoryCountsSummaryText",
    "Get-SapwoodIssuesTruncationBannerText",
    "Update-SapwoodIssuesTruncationBanner",
    "Update-SapwoodUiIssueSummaryFromCounts",
    "Update-SapwoodIssuesPathDetail",
    "Invoke-SapwoodUiSelectIssuesTab",
)

GRID_ROW_FIELDS = ("Timestamp", "Category", "Operation", "Path", "Message")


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


def _readable(output: str) -> str:
    """Pester colourises its console output; the codes bury the reason in CI."""
    return ANSI.sub("", output)


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def _function_body(script_text: str, name: str) -> str:
    """The source of one function, from its `function` line to the next one.

    `Sapwood.ps1` is a single file of 447 functions with no nesting at the top
    level, so the next column-0 `function` is the end of this one.
    """
    start = script_text.index(f"function {name} ")
    rest = script_text[start:]
    match = re.search(r"^function ", rest[1:], re.M)
    return rest[: match.start() + 1] if match else rest


def test_every_documented_issues_function_is_defined(script_text: str):
    missing = [name for name in DOCUMENTED_FUNCTIONS if f"function {name} " not in script_text]
    assert not missing, f"docs/technical/issues-view.md names functions the script lacks: {missing}"


def test_grid_rows_are_materialized_objects_not_a_collection_view(script_text: str):
    """The grid binds a materialized row list, like every other grid in the UI."""
    rows = _function_body(script_text, "Get-SapwoodIssuesGridRowsFromStore")
    assert "pscustomobject" in rows
    for field in GRID_ROW_FIELDS:
        assert field in rows, f"the Issues grid row shape lost its {field} column"

    update = _function_body(script_text, "Update-SapwoodIssuesGrid")
    assert "Get-SapwoodIssuesGridSignature" in update, "refresh must be signature-gated"
    assert "LastIssuesSignature" in update
    assert "Set-SapwoodGridItemsSourceIfChanged" in update, "rows must be assigned, not re-bound per tick"


def test_the_test_friendly_model_and_the_grid_share_one_row_shape(script_text: str):
    """`Get-SapwoodIssuesUiModel` is what the Pester suite asserts against.

    If it built its own rows, the suite would prove the shape of a snapshot the
    UI never displays.
    """
    model = _function_body(script_text, "Get-SapwoodIssuesUiModel")
    assert "Get-SapwoodIssuesGridRowsFromStore" in model
    assert "Get-SapwoodIssueCategoryCountsSummaryText" in model
    assert "Get-SapwoodIssuesTruncationBannerText" in model


def test_the_drain_tick_refreshes_the_grid_and_the_summary(script_text: str):
    tick = _function_body(script_text, "Invoke-SapwoodUiDrainQueueTick")
    assert "Update-SapwoodIssuesGrid" in tick
    assert "UiIssueSamples" in tick, "the tick must append batch samples before refreshing"

    summary = _function_body(script_text, "Update-SapwoodUiDrainSummary")
    assert "Update-SapwoodUiIssueSummaryFromCounts" in summary, (
        "the drain summary applies Counts through this helper, not by writing "
        "SummaryIssuesText itself"
    )
    counts = _function_body(script_text, "Update-SapwoodUiIssueSummaryFromCounts")
    assert "SummaryIssuesText" in counts
    assert "Get-SapwoodIssueCategoryCountsSummaryText" in counts


def test_the_truncation_banner_is_set_from_the_capped_sample_state(script_text: str):
    banner = _function_body(script_text, "Update-SapwoodIssuesTruncationBanner")
    assert "Get-SapwoodIssuesTruncationBannerText" in banner
    assert "UiIssuesIsTruncated" in banner or "IsTruncated" in banner

    # The banner has to be refreshed everywhere the sample state changes, or a
    # capped scan can finish with the banner still hidden.
    for caller in ("Update-SapwoodIssuesGrid", "Start-SapwoodUiHostedScan", "Clear-SapwoodUiInMemoryScanResults"):
        assert "Update-SapwoodIssuesTruncationBanner" in _function_body(script_text, caller), (
            f"{caller} changes issue state without refreshing the truncation banner"
        )


def test_selecting_the_issues_tab_materializes_its_rows(script_text: str):
    """The tab handler is the only path that refreshes Issues without a batch."""
    select = _function_body(script_text, "Invoke-SapwoodUiSelectIssuesTab")
    assert "DetailViewsTabControl" in select
    assert "IssuesTabItem" in select
    assert "Update-SapwoodIssuesGrid" in select


def test_selecting_a_row_updates_the_path_detail(script_text: str):
    handlers = _function_body(script_text, "Invoke-SapwoodRegisterMainWindowEventHandlers")
    assert "Update-SapwoodIssuesPathDetail" in handlers, "no SelectionChanged wiring for the path detail"
    assert "Update-SapwoodIssuesPathDetail" in _function_body(script_text, "Update-SapwoodIssuesGrid")


def test_a_new_scan_resets_the_issue_ui_state(script_text: str):
    reset = _function_body(script_text, "Start-SapwoodUiHostedScan")
    for field in ("UiIssueSamples", "LastIssuesSignature", "SummaryIssuesText", "Update-SapwoodIssuesTruncationBanner"):
        assert field in reset, f"starting a scan leaves {field} from the previous run"


def test_pester_issues_view_suite():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for issues view tests")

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
        timeout=180,
        check=False,
    )
    assert result.returncode == 0, _readable(result.stdout + result.stderr)
