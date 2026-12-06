"""Task 45: Authenticode signing procedure and verification checklist."""

from __future__ import annotations

import os
import re
import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
DOC = ROOT / "docs" / "signing.md"
PESTER_TESTS = ROOT / "tests" / "Signing.Tests.ps1"

_SECTION_HEADING = re.compile(r"^##\s+(\S+)\s*$", re.MULTILINE)


@pytest.fixture(scope="module")
def doc_text() -> str:
    assert DOC.is_file(), f"Missing doc at {DOC}"
    return DOC.read_text(encoding="utf-8")


def test_signing_doc_exists():
    assert DOC.is_file()


def test_signing_doc_required_sections(doc_text: str):
    headings = set(_SECTION_HEADING.findall(doc_text))
    for name in ("Sign", "Verify", "AllSigned"):
        assert name in headings, f"Missing ## {name} section; found: {sorted(headings)}"


def _kill_process_tree(pid: int) -> None:
    if os.name == "nt":
        subprocess.run(
            ["taskkill", "/PID", str(pid), "/T", "/F"],
            capture_output=True,
            check=False,
        )
        return
    os.kill(pid, 9)


def test_pester_signing_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL)
    if ps is None:
        pytest.skip("No pwsh or powershell executable found")

    assert PESTER_TESTS.is_file()
    command = [
        str(ps),
        "-NoProfile",
        "-Command",
        (
            f"Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -ErrorAction Stop; "
            f"$r = Invoke-Pester -Path '{PESTER_TESTS.as_posix()}' -PassThru; "
            "if ($r.FailedCount -gt 0) { exit 1 } else { exit 0 }"
        ),
    ]
    process = subprocess.Popen(
        command,
        cwd=ROOT,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        stdout, stderr = process.communicate(timeout=120)
    except subprocess.TimeoutExpired:
        # subprocess timeout does not kill the child. A root-store dialog, or
        # the AllSigned pwsh it launches, would otherwise keep running.
        _kill_process_tree(process.pid)
        try:
            stdout, stderr = process.communicate(timeout=30)
        except subprocess.TimeoutExpired:
            process.kill()
            stdout, stderr = process.communicate()
        raise subprocess.TimeoutExpired(process.args, 120, output=stdout, stderr=stderr)
    assert process.returncode == 0, (stdout or "") + (stderr or "")
