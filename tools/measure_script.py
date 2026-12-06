#!/usr/bin/env python3
"""Re-measure the `Sapwood.ps1` metrics table in docs/technical/single-file-maintainability.md.

`tools/check_repo.py` enforces the rows that must never drift (line-count floor, tabs, trailing
whitespace, TODO markers, Write-Host, longest line, function count). The remaining rows are
snapshots of the file's shape, and this tool prints them so the table can be refreshed instead of
inherited. Every measurement here is deliberately independent of the CI gates: it counts the real
file the way the doc describes it, including the structural cases a naive regex gets wrong.

Run it from anywhere; paths resolve against the repository root.

    python3 tools/measure_script.py             # print the table rows
    python3 tools/measure_script.py --markdown  # print rows as the doc's Markdown table body
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"

# check_repo.py owns the read-only contract, so its cmdlet list is imported rather than copied:
# if the contract widens, this table widens with it instead of quietly disagreeing.
sys.path.insert(0, str(ROOT / "tools"))
try:
    from check_repo import DESTRUCTIVE_CMDLETS
except ImportError:  # pragma: no cover - only if tools/ is moved
    DESTRUCTIVE_CMDLETS = ()


def _empty_catch_blocks(text: str) -> tuple[int, int]:
    """Count `catch` blocks that hold nothing but comments, and how many of those say why.

    A `catch` with no statements is not a swallowed error if it carries a reason, so the two counts
    are reported separately. The scan matches braces rather than using a regex over the body,
    because `catch { }` also appears with a comment inside it and with a trailing `catch` chain —
    a plain `catch\\s*\\{\\s*\\}` pattern under-counts (it found 21 where there are 23).
    """
    undocumented = documented = 0
    for match in re.finditer(r"\bcatch\b(?:\s*\[[^\]]*\])?\s*\{", text):
        index = match.end() - 1
        depth = 0
        while index < len(text):
            character = text[index]
            if character == "{":
                depth += 1
            elif character == "}":
                depth -= 1
                if depth == 0:
                    break
            index += 1
        body = text[match.end():index]
        # Strip comments first: a block holding only an explanation is still empty.
        if re.sub(r"#[^\n]*", "", body).strip():
            continue
        if "#" in body:
            documented += 1
        else:
            undocumented += 1
    return documented, undocumented


def _destructive_cmdlet_count(text: str) -> int:
    """Count calls to the cmdlets the product's read-only contract forbids.

    Only call sites count: a commented-out line is not a call. The doc's row is about what the
    script can do to a filesystem, so the measure has to match that meaning.
    """
    total = 0
    for cmdlet in DESTRUCTIVE_CMDLETS:
        escaped = re.escape(cmdlet)
        for match in re.finditer(rf"(?m)^\s*{escaped}\b|[;&|(]\s*{escaped}\b", text):
            line_start = text.rfind("\n", 0, match.start()) + 1
            line_end = text.find("\n", match.end())
            if text[line_start:line_end if line_end != -1 else None].lstrip().startswith("#"):
                continue
            total += 1
    return total


def measure(path: Path = SCRIPT) -> dict[str, object]:
    """Return every metric the doc's table lists, keyed by its row label."""
    raw = path.read_bytes()
    text = raw.decode("utf-8")
    lines = text.splitlines()
    documented, undocumented = _empty_catch_blocks(text)
    markers = re.findall(r"(?i)\b(TODO|FIXME|HACK|XXX)\b", text)
    here_strings = re.findall(r"@[\"']", text)
    xaml = sum(1 for opener in re.finditer(r"(?m)^.*@[\"']", text) if "Xaml" in opener.group(0))
    tabs = sum(1 for line in lines if "\t" in line)
    trailing = sum(1 for line in lines if line != line.rstrip())

    return {
        "Lines": f"{len(lines):,}",
        "Bytes": f"{len(raw):,}",
        "`function` definitions": len(re.findall(r"(?m)^function\s+[A-Za-z0-9_-]+", text)),
        "`# Section:` banners": len(re.findall(r"(?m)^# Section:", text)),
        "Distinct `$script:` state variables": len(set(re.findall(r"\$script:([A-Za-z0-9_]+)", text))),
        "Functions with `[CmdletBinding()]`": len(re.findall(r"\[CmdletBinding\(\)\]", text)),
        "`[Parameter(Mandatory)]` declarations": len(re.findall(r"\[Parameter\(Mandatory", text)),
        "Here-strings": f"{len(here_strings)} ({xaml} holding XAML)",
        "Longest line": f"{max((len(line) for line in lines), default=0)} characters",
        "Tabs / trailing whitespace / `TODO` markers": " / ".join(
            str(value) for value in (tabs, trailing, len(markers))
        ),
        "`Write-Host` calls": len(re.findall(r"Write-Host", text)),
        "Destructive cmdlets (`Remove-Item`, `Set-Content`, `New-Item`, …)": _destructive_cmdlet_count(text),
        "Empty `catch {}` blocks": (
            f"{documented + undocumented} "
            f"({documented} carrying a reason, {undocumented} undocumented)"
        ),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--markdown", action="store_true", help="print rows as Markdown table body")
    parser.add_argument("--script", type=Path, default=SCRIPT, help="script to measure")
    options = parser.parse_args(argv)

    if not options.script.is_file():
        print(f"not a file: {options.script}", file=sys.stderr)
        return 2

    metrics = measure(options.script)
    if options.markdown:
        for label, value in metrics.items():
            print(f"| {label} | {value} |")
    else:
        width = max(len(label) for label in metrics)
        for label, value in metrics.items():
            print(f"{label:<{width}}  {value}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
