"""Task 57: the golden CSV export fixture matches the writer's byte contract
(AUDIT.md finding F11).

`tests/CsvExportIntegration.Tests.ps1` compares `[System.IO.File]::ReadAllBytes`
of the export against the committed golden fixture, byte for byte, including the
byte count. `Write-CsvFile` emits UTF-8 **with BOM** and CRLF — asserted by
`tests/CsvFormat.Tests.ps1` — but the golden fixture was committed without a BOM
and with LF endings, so that comparison could never succeed. These checks keep
the fixture and the writer's contract pinned together, and keep git from
normalising the fixture again.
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
GOLDEN = ROOT / "tests" / "fixtures" / "csv-export-integration.golden.csv"
ATTRIBUTES = ROOT / ".gitattributes"
FIXTURES = ROOT / "tests" / "fixtures"
PESTER_TESTS = ROOT / "tests" / "CsvExportIntegration.Tests.ps1"

UTF8_BOM = b"\xef\xbb\xbf"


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


def _write_csv_file_body() -> str:
    text = SCRIPT.read_text(encoding="utf-8", errors="replace")
    match = re.search(r"(?ms)^function Write-CsvFile.*?^\}", text)
    assert match, "Write-CsvFile is missing from Sapwood.ps1"
    return match.group(0)


PLATFORM_WRITERS = ("Set-Content", "Out-File", "Add-Content")
WRITER_SCRIPTS = (
    FIXTURES / "enumeration" / "Setup-EnumerationFixtures.ps1",
    FIXTURES / "hidden-system" / "Setup-HiddenSystemFixture.ps1",
    FIXTURES / "path-validation" / "Setup-PathValidationFixtures.ps1",
    FIXTURES / "reparse-cases" / "Setup-ReparseCasesFixture.ps1",
    FIXTURES / "standard-tree" / "Setup-StandardTreeFixture.ps1",
    FIXTURES / "Generate-FlatDir.ps1",
    FIXTURES / "Generate-LargeTree.ps1",
)


def _code_lines(path: Path) -> list[tuple[int, str]]:
    """Numbered lines of a PowerShell file with `#` comments removed."""
    out = []
    for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        out.append((number, line))
    return out


def test_fixture_writers_emit_lf_so_a_test_run_leaves_the_tree_clean():
    """AUDIT.md finding F17: Set-Content writes CRLF on Windows.

    Six tracked fixtures were left modified with platform line endings after the
    Pester run, and the repository integrity gate judged those rewritten bytes
    instead of the committed ones. `git ls-files --eol` reports `i/lf w/lf` for
    all six, so the repository was never wrong -- the test run was.
    """
    offenders = []
    for path in sorted(FIXTURES.rglob("*.ps1")):
        for number, line in _code_lines(path):
            for writer in PLATFORM_WRITERS:
                if re.search(rf"(?<![\w-]){writer}\b", line):
                    offenders.append(f"{path.relative_to(ROOT).as_posix()}:{number} {writer}")
    assert not offenders, (
        "fixture scripts must write through Write-SapwoodFixtureText so every "
        "platform produces byte-identical fixtures: " + "; ".join(offenders)
    )


def test_the_lf_fixture_helper_pins_both_line_endings_and_the_bom():
    """The helper is the only thing standing between the tree and the platform."""
    for path in WRITER_SCRIPTS:
        text = path.read_text(encoding="utf-8")
        helper = "function Write-SapwoodFixtureText"
        assert helper in text, f"{path.name} does not define the LF helper"
        body = text.split(helper, 1)[1]
        assert "-replace \"`r`n\", \"`n\"" in body, f"{path.name} does not normalise CRLF"
        assert "EndsWith(\"`n\")" in body, f"{path.name} does not guarantee a trailing newline"
        assert "[System.Text.UTF8Encoding]::new($false)" in body, (
            f"{path.name} must write UTF-8 without a BOM, matching -Encoding utf8 in PowerShell 7"
        )
        assert "[System.IO.File]::WriteAllText" in body, f"{path.name} does not write through .NET"


def test_golden_fixture_carries_the_bom():
    raw = GOLDEN.read_bytes()
    assert raw.startswith(UTF8_BOM), (
        f"golden CSV must start with EF BB BF; first bytes were {raw[:3]!r}"
    )


def test_golden_fixture_uses_crlf_only():
    raw = GOLDEN.read_bytes()
    line_feeds = raw.count(b"\n")
    carriage_returns = raw.count(b"\r\n")
    assert line_feeds == carriage_returns, (
        f"{line_feeds - carriage_returns} bare LF line ending(s) in the golden CSV"
    )
    assert raw.endswith(b"\r\n"), "the final row must be CRLF-terminated"


def test_writer_contract_still_matches_the_fixture():
    body = _write_csv_file_body()
    assert "[System.Text.UTF8Encoding]::new($true)" in body, "writer no longer emits a BOM"
    assert "`r`n" in body, "writer no longer emits CRLF"


def test_integration_suite_compares_raw_bytes():
    text = PESTER_TESTS.read_text(encoding="utf-8")
    assert "ReadAllBytes" in text
    # Dashed form: the suites were migrated to Pester 5 conventions (AUDIT.md F16).
    assert "$actual.Count | Should -Be $expected.Count" in text


def test_git_will_not_normalise_the_golden_fixture():
    text = ATTRIBUTES.read_text(encoding="utf-8")
    assert "tests/fixtures/csv-export-integration.golden.csv -text" in text


def _git_tracked() -> set[str]:
    out = subprocess.run(
        ["git", "ls-files", "-z"], cwd=ROOT, capture_output=True, check=True
    ).stdout
    return {name.decode("utf-8") for name in out.split(b"\0") if name}


def test_size_sensitive_fixture_trees_are_lf():
    # expected-logical.json manifests assert exact byte totals, so a CRLF
    # checkout of these files would fail the manifest tests on Windows.
    #
    # Only files git tracks are judged. Part of these trees cannot be committed at
    # all -- git cannot store a junction -- so the setup scripts build it during
    # the test run, and on Windows those generated files legitimately carry CRLF.
    # Walking the directory instead of the index made this test fail on the CI
    # runner over tests/fixtures/reparse-cases/tree/link-junction/marker.txt,
    # which does not exist in the repository.
    tracked = _git_tracked()
    offenders = []
    for package in ("standard-tree", "hidden-system", "reparse-cases"):
        tree = FIXTURES / package / "tree"
        if not tree.is_dir():
            continue
        for path in sorted(tree.rglob("*")):
            if not path.is_file():
                continue
            relative = path.relative_to(ROOT).as_posix()
            if relative not in tracked:
                continue
            if b"\r\n" in path.read_bytes():
                offenders.append(relative)
    assert not offenders, f"CRLF in committed byte-size fixtures: {offenders}"


def test_pester_csv_export_integration_suite():
    ps = _resolve_powershell()
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for the CSV export integration suite")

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
        timeout=600,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
