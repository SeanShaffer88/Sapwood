"""Task 58: the function reference describes its own ordering honestly
(AUDIT.md finding F13).

`docs/function-reference.md`, `docs/index.md` and `README.md` all claimed the
reference lists every function "in script order". It does not: the Event
handlers group merges two script sections (its own plus *keyword search and
discovery*, whose functions are Find/Keywords tab handlers) and orders 238 rows
by feature cluster so each cluster sits under the technical notes that specify
it. The structure is deliberate and useful; the sentence was wrong.
"""

from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
REFERENCE = ROOT / "docs" / "function-reference.md"
INDEX = ROOT / "docs" / "index.md"
README = ROOT / "README.md"
GATE = ROOT / "tools" / "check_repo.py"


def _reference_text() -> str:
    assert REFERENCE.is_file(), f"Missing reference at {REFERENCE}"
    return REFERENCE.read_text(encoding="utf-8")


def test_the_overclaiming_sentence_is_gone():
    text = _reference_text()
    assert "is listed below, in script order, grouped by the section it lives in" not in text
    assert "in script order" not in README.read_text(encoding="utf-8")
    assert "in script order" not in INDEX.read_text(encoding="utf-8")


def test_the_reference_states_what_it_actually_does():
    text = _reference_text()
    assert "exactly once" in text
    assert "keyword search and discovery" in text, "the merged script section must be named"
    assert "feature cluster" in text
    assert "script order in every group except" in text


def test_event_handlers_grouping_survives():
    # The correction must not flatten the subsections: each one carries the
    # technical notes that specify its rows.
    text = _reference_text()
    groups = re.findall(r"(?m)^###\s+(.+)$", text)
    assert len(groups) == 11, groups
    subsections = re.findall(r"(?m)^####\s+(.+)$", text)
    assert len(subsections) >= 7, subsections
    assert "Event handlers" in groups


def test_every_function_is_documented_exactly_once():
    script = (ROOT / "Sapwood.ps1").read_text(encoding="utf-8", errors="replace")
    in_script = re.findall(r"(?m)^function\s+([A-Za-z0-9_-]+)", script)
    documented = re.findall(r"(?m)^\|\s*`([A-Za-z0-9_-]+)`\s*\|", _reference_text())
    assert sorted(in_script) == sorted(documented)
    assert len(documented) == len(set(documented)), "a function is documented twice"


def test_the_gate_locks_the_grouping_rule():
    text = GATE.read_text(encoding="utf-8")
    assert "REFERENCE_GROUP_SECTIONS" in text
    assert "keyword search and discovery (names only; no file contents)" in text
    assert 'UNORDERED_REFERENCE_GROUPS = {"event handlers"}' in text
