"""Gate: the single-file metrics table and the tool that measures it must agree.

`docs/technical/single-file-maintainability.md` publishes a table of `Sapwood.ps1`'s shape. It used
to say that `tools/check_repo.py` re-measured "several" of those rows on every CI run, which was
half true — the hygiene gate measures some of them but never compared any of them to the table, so
the table was inherited rather than measured and went stale as soon as the script changed size.

These gates close that loop:

1. every row of the table must equal what `tools/measure_script.py` measures from the real script,
   so no row can drift silently again;
2. the rows the prose claims `check_repo.py` enforces must actually be measured there;
3. no empty `catch` block in the product may be undocumented — the F9 resolution.
"""

from __future__ import annotations

import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))

import measure_script  # noqa: E402  (path set up above)

DOC = ROOT / "docs" / "technical" / "single-file-maintainability.md"
CHECK_REPO = ROOT / "tools" / "check_repo.py"
SCRIPT = ROOT / "Sapwood.ps1"


def _doc_table_rows() -> dict[str, str]:
    """Return the metric rows of the doc's 'Measured shape' table, keyed by label."""
    text = DOC.read_text(encoding="utf-8")
    section = text.split("## Measured shape", 1)[1].split("\n## ", 1)[0]
    rows: dict[str, str] = {}
    for line in section.splitlines():
        match = re.match(r"^\|\s*(.+?)\s*\|\s*(.+?)\s*\|$", line)
        if not match:
            continue
        label, value = match.group(1), match.group(2)
        if label in ("Metric", "---"):
            continue
        rows[label] = value
    return rows


def test_every_documented_metric_matches_the_measurement():
    rows = _doc_table_rows()
    measured = measure_script.measure(SCRIPT)

    assert rows, "the doc's Measured shape table produced no rows"
    assert set(rows) == set(measured), (
        "the table and tools/measure_script.py disagree about which metrics exist; "
        f"only in the doc: {sorted(set(rows) - set(measured))}, "
        f"only in the tool: {sorted(set(measured) - set(rows))}"
    )

    stale = {label: (rows[label], str(measured[label]))
             for label in rows if rows[label] != str(measured[label])}
    assert not stale, (
        "docs/technical/single-file-maintainability.md is stale; "
        "re-measure with `python3 tools/measure_script.py --markdown`. "
        f"label -> (documented, measured): {stale}"
    )


def test_the_measurements_are_concrete_and_non_trivial():
    measured = measure_script.measure(SCRIPT)
    assert int(str(measured["Lines"]).replace(",", "")) > 20000, "the script is the full product"
    assert int(str(measured["Bytes"]).replace(",", "")) > 700000
    assert measured["`function` definitions"] > 400
    assert measured["`# Section:` banners"] > 0
    assert measured["`Write-Host` calls"] == 0
    assert measured["Tabs / trailing whitespace / `TODO` markers"] == "0 / 0 / 0"


def test_no_empty_catch_block_is_undocumented():
    """An empty `catch` must say why nothing is done, or it is an invisible swallowed error."""
    documented, undocumented = measure_script._empty_catch_blocks(SCRIPT.read_text(encoding="utf-8"))
    assert undocumented == 0, (
        f"{undocumented} empty catch block(s) carry no reason; either explain them or handle the "
        "failure. Documented blocks: " + str(documented)
    )
    assert documented > 0, "the scan found no empty catch blocks at all, so it is not testing anything"


def test_the_prose_only_claims_gates_that_exist():
    """The doc names the rows `check_repo.py` enforces; each named measurement must be there."""
    doc = DOC.read_text(encoding="utf-8")
    hygiene = CHECK_REPO.read_text(encoding="utf-8")
    # (what the prose calls it, how it appears in the prose, what check_repo.py must contain)
    claimed = (
        ("line count", "line count", r"len\(lines\) > 10000"),
        ("tabs", "tabs", r'"\\t" in line'),
        ("trailing whitespace", "trailing whitespace", r"line != line\.rstrip\(\)"),
        ("TODO markers", "`TODO`/`FIXME`/`HACK`/`XXX` markers", r"TODO\|FIXME\|HACK\|XXX"),
        ("Write-Host", "`Write-Host`", r"Write-Host"),
        ("longest line", "longest line", r"longest <= MAX_LINE_LENGTH"),
        ("function count", "function count", r"len\(functions\) > 400"),
        ("duplicate names", "duplicate function names", r"len\(functions\) == len\(set\(functions\)\)"),
    )
    for name, prose, pattern in claimed:
        assert prose in doc, f"the doc no longer claims check_repo.py measures {name} ({prose!r})"
        assert re.search(pattern, hygiene), f"check_repo.py does not measure {name} ({pattern!r})"


def test_the_measuring_tool_runs_and_reports_the_documented_shape():
    """The doc points at `python3 tools/measure_script.py`; that command must work as written."""
    result = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "measure_script.py"), "--markdown"],
        capture_output=True, text=True, check=False,
    )
    assert result.returncode == 0, result.stderr
    rows = _doc_table_rows()
    parsed = 0
    for line in result.stdout.splitlines():
        match = re.match(r"^\|\s*(.+?)\s*\|\s*(.+?)\s*\|$", line)
        assert match, f"--markdown emitted a line that is not a table row: {line!r}"
        label, value = match.group(1), match.group(2)
        assert rows.get(label) == value, (
            f"--markdown output disagrees with the table for {label!r}: "
            f"tool says {value!r}, doc says {rows.get(label)!r}"
        )
        parsed += 1
    assert parsed == len(rows), f"the tool printed {parsed} rows, the table has {len(rows)}"

    # Order too: --markdown exists so its output can be pasted over the table body verbatim.
    doc = DOC.read_text(encoding="utf-8")
    table = "\n".join(
        line for line in doc.split("## Measured shape", 1)[1].split("\n## ", 1)[0].splitlines()
        if re.match(r"^\|\s*(.+?)\s*\|\s*(.+?)\s*\|$", line)
        and line.split("|")[1].strip() not in ("Metric", "---")
    )
    assert result.stdout.strip() == table, (
        "--markdown output is not paste-identical to the table body (rows or their order differ)"
    )


ANALYZER_SETTINGS = ROOT / ".config" / "PSScriptAnalyzerSettings.psd1"


def test_the_analyzer_exclusion_reason_matches_the_script():
    """The PSAvoidUsingEmptyCatchBlock exclusion hard-codes a count; it must stay true.

    That comment is what tells a future reader the empty catches are deliberate, and it claimed 21
    when the file held 23. A count in prose that nothing checks is a count that goes stale.
    """
    settings = ANALYZER_SETTINGS.read_text(encoding="utf-8")
    assert "'PSAvoidUsingEmptyCatchBlock'" in settings, "the exclusion disappeared"

    documented, undocumented = measure_script._empty_catch_blocks(SCRIPT.read_text(encoding="utf-8"))
    total = documented + undocumented

    block = settings.split("ExcludeRules = @(", 1)[1].split("'PSAvoidUsingEmptyCatchBlock'", 1)[0]
    assert f"{total} empty catch blocks" in block, (
        f"the exclusion reason says a different number of empty catch blocks than the script has "
        f"({total}); update .config/PSScriptAnalyzerSettings.psd1"
    )
    assert undocumented == 0, "the reason claims every block is explained, so none may be bare"
    assert "tests/test_script_metrics.py" in block, (
        "the exclusion should point at the gate that keeps it honest"
    )


def test_the_destructive_cmdlet_counter_is_not_vacuous():
    """A counter that always returns 0 would hide a violation of the read-only contract."""
    probe = (
        "# Remove-Item -LiteralPath $commented  (a comment is not a call)\n"
        "function Test-Thing {\n"
        "    Remove-Item -LiteralPath $path\n"
        "    Get-ChildItem | Set-Content -Path $p\n"
        "    if ($true) {\n"
        "        New-Item -ItemType Directory -Path $p | Out-Null\n"
        "    }\n"
        "}\n"
    )
    assert measure_script.DESTRUCTIVE_CMDLETS, "check_repo.py stopped exporting the contract"
    assert measure_script._destructive_cmdlet_count(probe) == 3, (
        "expected Remove-Item, Set-Content and New-Item; Out-Null is not on the contract and a "
        "commented-out line is not a call"
    )
    assert measure_script._destructive_cmdlet_count("# Set-Content -Path $x\n") == 0
    assert measure_script.measure(SCRIPT)["Destructive cmdlets (`Remove-Item`, `Set-Content`, `New-Item`, \u2026)"] == 0


def test_the_tool_rejects_a_missing_script():
    result = subprocess.run(
        [sys.executable, str(ROOT / "tools" / "measure_script.py"), "--script", "no-such-file.ps1"],
        capture_output=True, text=True, check=False,
    )
    assert result.returncode == 2
    assert "not a file" in result.stderr
