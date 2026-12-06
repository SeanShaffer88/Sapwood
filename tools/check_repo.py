#!/usr/bin/env python3
"""Repository integrity gate for Sapwood.

Runs the structural checks that need neither Windows nor PowerShell:

  * ``Sapwood.ps1`` hygiene (tabs, trailing whitespace, TODO markers, line length)
  * the security-relevant pattern rules (no network, no compilation, no
    destructive cmdlets, WPF assembly allowlist)
  * the text encoding and line-ending policy declared in ``.gitattributes``
  * the golden CSV export encoding (UTF-8 BOM + CRLF, byte-compared by Pester)
  * byte-size integrity of the committed fixture manifests
  * documentation link integrity, ``docs/index.md`` coverage, and
    ``docs/function-reference.md`` completeness against the script

Behavioural PowerShell, WPF and Rust checks are not here: they live in the
Windows and Rust jobs of ``.github/workflows/ci.yml``, and this gate runs in the
Linux ``repo-integrity`` job so that documentation and encoding drift is caught
even when no Windows runner is available.

Usage::

    python tools/check_repo.py            # summary; exit 1 on any failure
    python tools/check_repo.py --verbose  # print every passing check too
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
GOLDEN_CSV = ROOT / "tests" / "fixtures" / "csv-export-integration.golden.csv"
GITATTRIBUTES = ROOT / ".gitattributes"
DOCS_INDEX = ROOT / "docs" / "index.md"
FUNCTION_REFERENCE = ROOT / "docs" / "function-reference.md"
CI_WORKFLOW = ROOT / ".github" / "workflows" / "ci.yml"

UTF8_BOM = b"\xef\xbb\xbf"
BINARY_SUFFIXES = {".png", ".jpg", ".jpeg", ".gif", ".ico", ".snk", ".pfx", ".pem"}

# Files that are intentionally not LF/no-BOM. The golden CSV is compared
# byte-for-byte against Write-CsvFile output, which emits a BOM and CRLF.
ENCODING_EXEMPTIONS = {GOLDEN_CSV}

ALLOWED_ASSEMBLIES = {
    "presentationframework",
    "presentationcore",
    "windowsbase",
    "system.xaml",
}

# Patterns that must never appear in the production script. This mirrors
# tests/Compliance.Static.Tests.ps1 so the same contract is checkable without
# PowerShell, and adds the network and encoding patterns the audit verified by
# hand.
FORBIDDEN_PATTERNS: dict[str, str] = {
    "Invoke-Expression": r"(?i)\bInvoke-Expression\b",
    "Invoke-WebRequest": r"(?i)\bInvoke-WebRequest\b",
    "Invoke-RestMethod": r"(?i)\bInvoke-RestMethod\b",
    "Start-Process": r"(?i)\bStart-Process\b",
    "Import-Module": r"(?i)\bImport-Module\b",
    "NativeLibrary": r"(?i)\bNativeLibrary\b",
    "Add-Type -TypeDefinition": r"(?i)Add-Type\s+-TypeDefinition\b",
    "DownloadString": r"(?i)\bDownloadString\b",
    "FromBase64String": r"(?i)FromBase64String\b",
    "System.Net": r"\[?System\.Net\.",
}

# Sapwood is read-only by contract: it must not contain cmdlets that create,
# modify, move or delete filesystem content.
DESTRUCTIVE_CMDLETS = (
    "Remove-Item",
    "Rename-Item",
    "Move-Item",
    "Copy-Item",
    "New-Item",
    "Set-Content",
    "Add-Content",
    "Clear-Content",
    "Out-File",
    "Stop-Process",
)

MAX_LINE_LENGTH = 400

# Fixture packages whose expected-logical.json describes bytes that are
# committed to git. Packages with generated trees (large-tree, flat-dir) are
# skipped when their tree is absent.
FIXTURE_PACKAGES = ("standard-tree", "hidden-system", "reparse-cases")

# docs/function-reference.md groups rows by the area that specifies them. Group
# names follow the script's `# Section:` banners, with one documented merge: the
# script's "keyword search and discovery" functions are Find/Keywords tab
# handlers, so they live in the doc's Event handlers group.
REFERENCE_GROUP_SECTIONS: dict[str, set[str]] = {
    "requirements and preflight": {"requirements/preflight"},
    "constants and data contracts": {"constants and data contracts"},
    "scan worker": {"scan-worker scriptblock"},
    "aggregation": {"aggregation"},
    "queues and cancellation": {"queues/cancellation"},
    "wpf xaml": {"wpf xaml"},
    "ui construction": {"ui construction"},
    "event handlers": {
        "event handlers",
        "keyword search and discovery (names only; no file contents)",
    },
    "export": {"export"},
    "shutdown": {"shutdown"},
    "entry point": {"entry point"},
}

# Groups whose rows are ordered by feature cluster rather than by script
# position, so that each cluster sits under the technical notes that specify it.
UNORDERED_REFERENCE_GROUPS = {"event handlers"}


class Gate:
    """Collects pass/fail results for every assertion in this gate."""

    def __init__(self, verbose: bool = False) -> None:
        self.verbose = verbose
        self.passed = 0
        self.failures: list[tuple[str, str]] = []

    def section(self, title: str) -> None:
        print(f"\n== {title} ==")

    def expect(self, condition: bool, label: str, detail: str = "") -> None:
        if condition:
            self.passed += 1
            if self.verbose:
                print(f"  ok    {label}")
            return
        self.failures.append((label, detail))
        print(f"  FAIL  {label}" + (f"\n          {detail}" if detail else ""))


def tracked_files() -> list[Path]:
    """Every file git tracks, plus untracked new files that are not ignored."""
    try:
        out = subprocess.run(
            ["git", "ls-files", "-z"],
            cwd=ROOT,
            capture_output=True,
            check=True,
        ).stdout
        paths = [ROOT / name.decode("utf-8") for name in out.split(b"\0") if name]
    except (OSError, subprocess.CalledProcessError):
        paths = [p for p in ROOT.rglob("*") if p.is_file() and ".git" not in p.parts]
    return [p for p in paths if p.is_file()]


def is_probably_binary(path: Path) -> bool:
    if path.suffix.lower() in BINARY_SUFFIXES:
        return True
    with path.open("rb") as handle:
        return b"\0" in handle.read(8000)


def read_text(path: Path) -> str:
    return path.read_bytes().decode("utf-8", errors="replace")


def check_script_hygiene(gate: Gate) -> None:
    gate.section("Sapwood.ps1 hygiene")
    if not gate_expect_file(gate, SCRIPT):
        return

    text = read_text(SCRIPT)
    lines = text.split("\n")
    lines = [line[:-1] if line.endswith("\r") else line for line in lines]

    gate.expect(SCRIPT.name.endswith(".ps1") and len(lines) > 10000, "script is the full single-file product",
                f"{len(lines)} lines")
    gate.expect(not any("\t" in line for line in lines), "no tab characters")
    trailing = [i + 1 for i, line in enumerate(lines) if line != line.rstrip()]
    gate.expect(not trailing, "no trailing whitespace", f"lines {trailing[:10]}")
    markers = re.findall(r"(?i)\b(TODO|FIXME|HACK|XXX)\b", text)
    gate.expect(not markers, "no TODO/FIXME/HACK/XXX markers", f"found {markers[:5]}")
    gate.expect(text.count("Write-Host") == 0, "no Write-Host (host output goes through $Host.UI)")
    longest = max((len(line) for line in lines), default=0)
    gate.expect(longest <= MAX_LINE_LENGTH, f"no line longer than {MAX_LINE_LENGTH} characters",
                f"longest is {longest}")

    functions = re.findall(r"(?m)^function\s+([A-Za-z0-9_-]+)", text)
    gate.expect(len(functions) > 400, "function definitions are intact", f"{len(functions)} found")
    gate.expect(len(functions) == len(set(functions)), "no duplicate function names")


def gate_expect_file(gate: Gate, path: Path) -> bool:
    exists = path.is_file()
    gate.expect(exists, f"{path.relative_to(ROOT)} exists")
    return exists


def check_script_security(gate: Gate) -> None:
    gate.section("Sapwood.ps1 read-only and offline contract")
    if not SCRIPT.is_file():
        gate.expect(False, "Sapwood.ps1 present")
        return

    text = read_text(SCRIPT)
    for label, pattern in FORBIDDEN_PATTERNS.items():
        matches = re.findall(pattern, text)
        gate.expect(not matches, f"no {label}", f"{len(matches)} occurrence(s)")

    for cmdlet in DESTRUCTIVE_CMDLETS:
        matches = re.findall(rf"(?m)^\s*{cmdlet}\b|\s{cmdlet}\s+-", text)
        gate.expect(not matches, f"no {cmdlet} (read-only product)", f"{len(matches)} occurrence(s)")

    add_types = re.findall(r"(?im)Add-Type\s+(?P<args>[^\r\n#]+)", text)
    gate.expect(len(add_types) > 0, "assemblies are loaded through Add-Type")
    gate.expect(
        all("-AssemblyName" in args for args in add_types),
        "every Add-Type uses -AssemblyName (no source or path loads)",
    )

    literals = {
        name.lower()
        for name in re.findall(
            r"(?i)Add-Type\s+-AssemblyName\s+['\"](?P<n>[^'\"]+)['\"]", text
        )
    } | {
        name.lower()
        for name in re.findall(
            r"\[System\.Reflection\.Assembly\]::Load\(\s*['\"](?P<n>[^'\"]+)['\"]", text
        )
    }
    unexpected = sorted(literals - ALLOWED_ASSEMBLIES)
    gate.expect(not unexpected, "assembly literals stay inside the WPF allowlist",
                f"unexpected: {unexpected}")

    # The process launch path must stay injection-safe: ArgumentList, never a
    # shell, and never an interpolated command line.
    gate.expect("UseShellExecute = $false" in text, "Explorer launch disables shell execute")
    gate.expect("ArgumentList.Add" in text, "Explorer launch uses ArgumentList, not a command string")


def check_encoding_policy(gate: Gate) -> None:
    gate.section("Text encoding and line endings")
    if not gate_expect_file(gate, GITATTRIBUTES):
        return
    attributes = read_text(GITATTRIBUTES)
    gate.expect("text=auto" in attributes and "eol=lf" in attributes,
                ".gitattributes normalises text to LF")
    gate.expect(
        "csv-export-integration.golden.csv -text" in attributes,
        "the byte-compared golden CSV is exempt from normalisation",
    )

    offenders_crlf: list[str] = []
    offenders_bom: list[str] = []
    for path in tracked_files():
        if path in ENCODING_EXEMPTIONS or is_probably_binary(path):
            continue
        raw = path.read_bytes()
        relative = path.relative_to(ROOT).as_posix()
        if b"\r\n" in raw:
            offenders_crlf.append(relative)
        if raw.startswith(UTF8_BOM):
            offenders_bom.append(relative)

    gate.expect(not offenders_crlf, "every tracked text file uses LF", f"CRLF in {offenders_crlf[:8]}")
    gate.expect(not offenders_bom, "no tracked text file carries a UTF-8 BOM",
                f"BOM in {offenders_bom[:8]}")


def check_golden_csv(gate: Gate) -> None:
    gate.section("Golden CSV export fixture")
    if not gate_expect_file(gate, GOLDEN_CSV):
        return

    raw = GOLDEN_CSV.read_bytes()
    gate.expect(raw.startswith(UTF8_BOM), "golden CSV starts with the UTF-8 BOM (EF BB BF)",
                f"first bytes: {raw[:3]!r}")
    line_breaks = raw.count(b"\n")
    crlf_breaks = raw.count(b"\r\n")
    gate.expect(crlf_breaks == line_breaks, "every golden CSV line break is CRLF",
                f"{line_breaks - crlf_breaks} bare LF")
    gate.expect(raw.endswith(b"\r\n"), "golden CSV ends with a CRLF-terminated row")

    # The fixture is only meaningful while Write-CsvFile keeps its contract.
    text = read_text(SCRIPT)
    writer = re.search(r"(?ms)^function Write-CsvFile.*?^\}", text)
    gate.expect(writer is not None, "Write-CsvFile is present in Sapwood.ps1")
    if writer:
        body = writer.group(0)
        gate.expect("[System.Text.UTF8Encoding]::new($true)" in body,
                    "Write-CsvFile still emits a BOM")
        gate.expect('`r`n' in body, "Write-CsvFile still emits CRLF")


def check_fixture_manifests(gate: Gate) -> None:
    gate.section("Committed fixture manifests")
    fixtures = ROOT / "tests" / "fixtures"
    for package in FIXTURE_PACKAGES:
        manifest_path = fixtures / package / "expected-logical.json"
        if not manifest_path.is_file():
            gate.expect(False, f"{package}/expected-logical.json exists")
            continue

        manifest = json.loads(manifest_path.read_text())
        tree = fixtures / package / "tree"
        verification_root = manifest.get("logicalVerificationRoot")
        if verification_root:
            tree = tree / verification_root
        if not tree.is_dir():
            gate.expect(True, f"{package}: generated tree absent, skipped")
            continue

        files = [p for p in sorted(tree.rglob("*")) if p.is_file()]
        total = sum(len(p.read_bytes()) for p in files)
        gate.expect(total == int(manifest["logicalTotal"]),
                    f"{package}: on-disk bytes match logicalTotal",
                    f"disk {total} vs manifest {manifest['logicalTotal']}")
        gate.expect(len(files) == int(manifest["fileCount"]),
                    f"{package}: on-disk file count matches fileCount",
                    f"disk {len(files)} vs manifest {manifest['fileCount']}")


def check_generator_guard(gate: Gate) -> None:
    gate.section("Generate-LargeTree.ps1 golden-manifest guard")
    generator = ROOT / "tests" / "fixtures" / "Generate-LargeTree.ps1"
    if not gate_expect_file(gate, generator):
        return

    text = read_text(generator)
    manifest = ROOT / "tests" / "fixtures" / "large-tree" / "expected-logical.json"
    committed = json.loads(manifest.read_text()) if manifest.is_file() else {}

    gate.expect("[switch] $Force" in text, "guard exposes -Force as the deliberate override")
    gate.expect("committed golden manifest" in text, "guard explains what it protects")
    gate.expect("$committedFileCount = " + str(committed.get("fileCount")) in text,
                "guard defaults match the committed manifest fileCount")
    gate.expect("$committedFilesPerDirectory = " + str(committed.get("filesPerDirectory")) in text,
                "guard defaults match the committed manifest filesPerDirectory")

    guard_at = text.find("Refusing to overwrite")
    destructive_at = text.find("Remove-Item -LiteralPath $treeRoot")
    gate.expect(0 < guard_at < destructive_at,
                "guard runs before any file is created or deleted",
                f"guard at {guard_at}, destructive work at {destructive_at}")


def iter_markdown_documents() -> list[Path]:
    documents = [p for p in tracked_files() if p.suffix.lower() == ".md"]
    for extra in (ROOT / "AUDIT.md",):
        if extra.is_file() and extra not in documents:
            documents.append(extra)
    return sorted(documents)


def check_docs_links(gate: Gate) -> None:
    gate.section("Documentation links")
    link_pattern = re.compile(r"\[[^\]]*\]\((?P<target>[^)\s]+)\)")
    broken: list[str] = []
    for document in iter_markdown_documents():
        text = read_text(document)
        for match in link_pattern.finditer(text):
            target = match.group("target")
            if target.startswith(("http://", "https://", "mailto:", "#", "file://")):
                continue
            relative = target.split("#", 1)[0]
            if not relative:
                continue
            resolved = (document.parent / relative).resolve()
            if not resolved.exists():
                broken.append(f"{document.relative_to(ROOT).as_posix()} -> {target}")
    gate.expect(not broken, "every relative Markdown link resolves", "; ".join(broken[:8]))


def check_docs_test_references(gate: Gate) -> None:
    """Every test file a document names must exist.

    `docs/technical/issues-view.md` pointed at `tests/test_task31_issues_view.py`
    with the hedge "when present in the repo", and it was not present: the Issues
    tab was the only detail view with a Pester suite and no pytest contract layer
    (AUDIT.md finding F10). A relative Markdown *link* to a missing file is caught
    above; a bare path in prose is not, which is how that reference survived.
    AUDIT.md is exempt because it records findings, including files that do not
    exist yet.
    """
    gate.section("Documentation test references")
    pattern = re.compile(r"tests[/\\][\w./\\-]+\.(?:py|ps1)")
    missing: list[str] = []
    referenced = 0
    for document in iter_markdown_documents():
        if document.name == "AUDIT.md":
            continue
        for match in pattern.findall(read_text(document)):
            referenced += 1
            relative = match.replace("\\", "/")
            if not (ROOT / relative).is_file():
                missing.append(f"{document.relative_to(ROOT).as_posix()} -> {relative}")
    gate.expect(referenced > 0, "the documents name test files")
    gate.expect(
        not missing,
        "every test file named in the docs exists",
        "; ".join(sorted(set(missing))[:8]),
    )


def script_section_ranges() -> list[tuple[str, int, int]]:
    """``(section name, first line, last line)`` from the ``# Section:`` banners."""
    lines = read_text(SCRIPT).splitlines()
    starts: list[tuple[str, int]] = []
    for index, line in enumerate(lines):
        match = re.match(r"# Section:\s*(?P<name>.+?)\s*$", line)
        if match:
            starts.append((match.group("name").lower(), index))
    ranges = []
    for position, (name, index) in enumerate(starts):
        end = starts[position + 1][1] if position + 1 < len(starts) else len(lines)
        ranges.append((name, index, end))
    return ranges


def check_function_reference(gate: Gate) -> None:
    gate.section("docs/function-reference.md")
    if not (SCRIPT.is_file() and FUNCTION_REFERENCE.is_file()):
        gate.expect(False, "Sapwood.ps1 and docs/function-reference.md exist")
        return

    function_line: dict[str, int] = {}
    script_order: list[str] = []
    for index, line in enumerate(read_text(SCRIPT).splitlines()):
        match = re.match(r"function\s+(?P<name>[A-Za-z0-9_-]+)", line)
        if match:
            function_line[match.group("name")] = index
            script_order.append(match.group("name"))
    script_index = {name: position for position, name in enumerate(script_order)}

    ranges = script_section_ranges()

    def section_of(line_number: int) -> str | None:
        for name, start, end in ranges:
            if start <= line_number < end:
                return name
        return None

    group: str | None = None
    documented: list[str] = []
    wrong_group: list[str] = []
    out_of_order: list[str] = []
    group_starts: list[int] = []
    previous_index: int | None = None

    for line in read_text(FUNCTION_REFERENCE).splitlines():
        heading = re.match(r"###\s+(?P<name>.+?)\s*$", line)
        if heading:
            group = heading.group("name").lower()
            previous_index = None
            continue
        row = re.match(r"\|\s*`(?P<name>[A-Za-z0-9_-]+)`\s*\|", line)
        if not row:
            continue
        name = row.group("name")
        documented.append(name)
        if name not in function_line:
            continue
        position = script_index[name]
        if previous_index is None:
            group_starts.append(position)
        actual_section = section_of(function_line[name])
        allowed = REFERENCE_GROUP_SECTIONS.get(group or "", set())
        if actual_section not in allowed:
            wrong_group.append(f"{name} (group '{group}', script section '{actual_section}')")
        if group not in UNORDERED_REFERENCE_GROUPS and previous_index is not None:
            if position < previous_index:
                out_of_order.append(f"{name} follows script position {previous_index}")
        previous_index = position

    missing = sorted(set(script_order) - set(documented))
    extra = sorted(set(documented) - set(script_order))
    duplicates = sorted({n for n in documented if documented.count(n) > 1})

    gate.expect(not missing and not extra and not duplicates,
                "every script function is documented exactly once",
                f"{len(script_order)} in script, {len(documented)} documented; "
                f"missing {missing[:5]}; extra {extra[:5]}; duplicates {duplicates[:5]}")
    gate.expect(not wrong_group,
                "every row sits under the group for its script section",
                "; ".join(wrong_group[:6]))
    gate.expect(not out_of_order,
                "rows are in script order inside every ordered group",
                "; ".join(out_of_order[:6]))
    gate.expect(group_starts == sorted(group_starts),
                "groups themselves appear in script order",
                f"group start positions: {group_starts}")


def check_docs_index_coverage(gate: Gate) -> None:
    gate.section("docs/index.md coverage")
    if not DOCS_INDEX.is_file():
        gate.expect(False, "docs/index.md exists")
        return

    index_text = read_text(DOCS_INDEX)
    # docs/index.md maps product documentation: everything under docs/, plus the
    # two edition READMEs. tests/README.md and audit notes are out of scope.
    listed = set(re.findall(r"`(?P<path>(?:docs/|rust/)[^`]+\.md)`", index_text))
    if "`README.md`" in index_text:
        listed.add("README.md")

    in_scope = {
        p.relative_to(ROOT).as_posix()
        for p in tracked_files()
        if p.suffix.lower() == ".md"
        and (str(p.relative_to(ROOT)).startswith("docs/")
             or p.relative_to(ROOT).as_posix() in {"README.md", "rust/README.md"})
    }
    in_scope.discard("docs/index.md")

    unlisted = sorted(in_scope - listed)
    stale = sorted(path for path in listed if not (ROOT / path).exists())

    gate.expect(not unlisted, "every product document is mapped in docs/index.md",
                f"unlisted: {unlisted[:8]}")
    gate.expect(not stale, "docs/index.md lists only documents that exist", f"stale: {stale[:8]}")


def check_ci_present(gate: Gate) -> None:
    gate.section("Continuous integration")
    if not gate_expect_file(gate, CI_WORKFLOW):
        return

    text = read_text(CI_WORKFLOW)
    for needle, label in (
        ("windows-latest", "a Windows runner executes the Pester suites"),
        ("Invoke-Pester", "CI invokes Pester"),
        ("pytest", "CI invokes pytest"),
        ("cargo test", "CI tests the Rust edition"),
        ("check_repo.py", "CI runs the repository integrity gate"),
        ("ParseFile", "CI parses every PowerShell file for syntax errors"),
    ):
        gate.expect(needle in text, label)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--verbose", action="store_true", help="print passing checks too")
    args = parser.parse_args()

    gate = Gate(verbose=args.verbose)
    print(f"Sapwood repository integrity gate\nroot: {ROOT}")

    check_script_hygiene(gate)
    check_script_security(gate)
    check_encoding_policy(gate)
    check_golden_csv(gate)
    check_fixture_manifests(gate)
    check_generator_guard(gate)
    check_docs_links(gate)
    check_docs_test_references(gate)
    check_function_reference(gate)
    check_docs_index_coverage(gate)
    check_ci_present(gate)

    print(f"\n{gate.passed} check(s) passed, {len(gate.failures)} failed")
    if gate.failures:
        print("\nFailures:")
        for label, detail in gate.failures:
            print(f"  - {label}" + (f": {detail}" if detail else ""))
        return 1
    print("All repository integrity checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
