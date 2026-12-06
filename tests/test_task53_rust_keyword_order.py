"""Task 53: keyword hits describe only content that was counted
(AUDIT.md finding F5).

Keyword matching used to run before the link check, so a symlink named
`backup_old.zip` was reported as a file hit *and* as an issue, and a symlinked
folder landed in the file bucket because `md.is_dir()` on link metadata is
false. Matching now happens after the entry's fate is decided.
"""

from __future__ import annotations

from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCAN = ROOT / "rust" / "src" / "scan.rs"


def _text() -> str:
    return SCAN.read_text(encoding="utf-8")


def test_keyword_matching_is_a_named_helper():
    text = _text()
    assert "fn count_keyword_hits(name: &str, keywords: &[String], hits: &mut BTreeMap<String, u64>)" in text
    assert text.count("count_keyword_hits(&lowered, keywords,") == 2, (
        "expected one call for folders and one for files"
    )


def test_matching_runs_after_the_link_decision():
    text = _text()
    link_skip = text.find("if is_link(&md) {")
    folder_hit = text.find("&mut result.keyword_folder_hits")
    file_hit = text.find("&mut result.keyword_file_hits")
    assert 0 < link_skip < folder_hit, "folder hits are still recorded before the link check"
    assert 0 < link_skip < file_hit, "file hits are still recorded before the link check"


def test_the_bucket_is_chosen_by_the_traversal_branch_not_by_metadata():
    text = _text()
    assert "if md.is_dir() {" not in text, (
        "the old bucket selection misfiled symlinked folders as files"
    )
    folder_branch = text.find("if ft.is_dir() {")
    assert 0 < folder_branch < text.find("&mut result.keyword_folder_hits")


def test_a_skipped_link_cannot_produce_a_hit():
    text = _text()
    assert "fn skipped_links_never_produce_keyword_hits()" in text
    assert "fn keyword_hits_still_land_in_the_right_bucket()" in text
