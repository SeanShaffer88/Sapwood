"""Task 51: the Rust edition rejects a link scan root instead of following it
(AUDIT.md finding F3).

`Path::is_dir()` follows links, so the previous `if !root.is_dir()` gate happily
scanned a symlink's target and contradicted rust/README.md ("never follows
symbolic links or junctions"). Static assertions plus a cargo bridge.
"""

from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]
RUST = ROOT / "rust"
MAIN = RUST / "src" / "main.rs"
SCAN = RUST / "src" / "scan.rs"
README = RUST / "README.md"


def _resolve_cargo() -> str | None:
    return shutil.which("cargo")


def test_main_classifies_the_root_without_following_links():
    text = MAIN.read_text(encoding="utf-8")
    assert "fn classify_root(" in text
    assert "fs::symlink_metadata(root)" in text, "root must be inspected without following links"
    assert "if !root.is_dir()" not in text, "the link-following gate is still present"


def test_main_reports_the_reason_and_still_exits_nonzero():
    text = MAIN.read_text(encoding="utf-8")
    assert '"FailedBeforeStart"' in text
    assert "failure_reason" in text
    assert '\\"failureReason\\":{}' in text, "summary JSON must carry failureReason"
    assert "exit(1)" in text


def test_scan_refuses_a_link_root_too():
    # Defence in depth: a GUI layered on this core calls scan() directly.
    text = SCAN.read_text(encoding="utf-8")
    assert "fs::symlink_metadata(root).is_ok_and(|md| is_link(&md))" in text
    link_guard = text.find("is_ok_and(|md| is_link(&md))")
    traversal = text.find("let mut stack: Vec<PathBuf>")
    assert 0 < link_guard < traversal, "the link root must be refused before traversal starts"


def test_is_link_covers_windows_junctions_without_swallowing_dedup_files():
    text = SCAN.read_text(encoding="utf-8")
    assert "pub fn is_link(" in text
    assert "#[cfg(windows)]" in text
    assert "FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400" in text
    assert "FILE_ATTRIBUTE_DIRECTORY: u32 = 0x10" in text
    # File reparse points are Data Deduplication / Cloud Files placeholders whose
    # len() is the real logical size; the PowerShell edition counts those.
    assert "reparse && attrs & FILE_ATTRIBUTE_DIRECTORY != 0" in text


def test_entry_loop_uses_is_link():
    text = SCAN.read_text(encoding="utf-8")
    assert "if is_link(&md) {" in text
    assert "if ft.is_symlink() {" not in text, "entries must use the junction-aware check"


def test_readme_documents_the_rejection_and_the_new_field():
    text = README.read_text(encoding="utf-8")
    assert "failureReason" in text
    assert "### Link handling" in text
    assert "rejected" in text


def test_rust_suite_covers_the_link_root():
    text = MAIN.read_text(encoding="utf-8") + SCAN.read_text(encoding="utf-8")
    assert "fn link_root_is_rejected_instead_of_followed()" in text
    assert "fn link_root_is_not_traversed()" in text


def test_cargo_test_passes():
    cargo = _resolve_cargo()
    if cargo is None:
        pytest.skip("cargo is not installed; the CI rust job runs this")

    result = subprocess.run(
        [cargo, "test", "--locked"],
        cwd=RUST,
        capture_output=True,
        text=True,
        timeout=600,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
