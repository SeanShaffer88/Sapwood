"""Task 52: the Rust scanner accounts for every enumeration failure
(AUDIT.md finding F4).

`ReadDir` yields `io::Result<DirEntry>`. The previous `for entry in
entries.flatten()` dropped every `Err` element silently, so a sharing violation
or an entry that vanished mid-scan reduced the totals while `issue_count` still
reported a clean run. The product promise is the opposite: an unreadable thing
is an issue, never a zero-byte success.
"""

from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCAN = ROOT / "rust" / "src" / "scan.rs"


def _text() -> str:
    assert SCAN.is_file(), f"Missing scanner at {SCAN}"
    return SCAN.read_text(encoding="utf-8")


def test_entry_errors_are_no_longer_flattened_away():
    text = _text()
    assert "entries.flatten()" not in text, "iteration errors are still being dropped"
    assert "for entry_result in entries {" in text


def test_every_error_class_is_counted_as_an_issue():
    text = _text()
    # read_dir failure, per-entry read failure, metadata failure, link skip,
    # and the link-root guard.
    assert text.count("result.issue_count += 1") >= 5, (
        "expected an issue_count increment for each failure class"
    )
    assert "let entry = match entry_result {" in text
    assert "let md = match entry.metadata() {" in text


def test_the_reason_is_documented_at_the_loop():
    text = _text()
    assert "io::Result<DirEntry>" in text
    assert "never silently understate" in text


def test_metadata_does_not_follow_links():
    # The whole link policy rests on this: DirEntry::metadata is documented not
    # to traverse symlinks, unlike fs::metadata.
    text = _text()
    assert "entry.metadata()" in text
    assert "fs::metadata(" not in text
    assert "does not traverse links" in text
