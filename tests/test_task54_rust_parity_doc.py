"""Task 54: rust/README.md states where the two editions differ
(AUDIT.md finding F6).

The README documented the missing GUI, cancellation and allocated-size scope but
not the accounting differences, which invited readers to diff a Rust JSON
summary against a PowerShell .fsnap and treat the deltas as real changes.
"""

from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
README = ROOT / "rust" / "README.md"


def _text() -> str:
    assert README.is_file(), f"Missing README at {README}"
    return README.read_text(encoding="utf-8")


def test_differences_section_exists():
    assert "## Differences from the PowerShell edition" in _text()


def test_differences_section_warns_against_cross_edition_diffing():
    text = _text()
    assert "not** output-compatible" in text or "not output-compatible" in text


def test_every_known_divergence_is_listed():
    text = _text()
    for needle in (
        "bytesOlderThanOneYear",          # one figure vs five age buckets
        "NonLinkReparse",                 # reparse-point policy
        "Get-SapwoodFileExtensionKey",    # extension key normalisation
        "AllocationUnavailable",          # issue categories
        "MaxFileRecords",                 # guardrails
        ".fsnap",                         # snapshot format
        "UNC",                            # root normalisation
        "hard-linked paths counted once per path",
    ):
        assert needle in text, f"rust/README.md no longer documents {needle}"


def test_link_handling_is_specified():
    text = _text()
    assert "### Link handling" in text
    assert "junction" in text and "mount point" in text
    assert "issueCount" in text


def test_output_table_covers_every_emitted_field():
    text = _text()
    for field in (
        "root", "state", "logicalBytes", "fileCount", "folderCount",
        "issueCount", "bytesOlderThanOneYear", "elapsedMs", "filesPerSecond",
        "extensions", "keywordFolderHits", "keywordFileHits", "snapshotPath",
        "failureReason",
    ):
        assert f"`{field}`" in text, f"{field} is emitted but not documented"


def test_test_section_says_which_tests_are_unix_only():
    text = _text()
    assert "#[cfg(unix)]" in text, "the README must say why link tests are unix-only"
