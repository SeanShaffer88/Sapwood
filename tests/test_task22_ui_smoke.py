"""Task 22: main window construction and UI smoke entry."""

from __future__ import annotations

import os
import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_ui_construction_wires_application_run(script_text: str):
    ui_idx = script_text.index("# Section: UI construction")
    ui_section = script_text[ui_idx : ui_idx + 1200]
    assert "New-SapwoodMainWindow" in ui_section
    assert "[System.Windows.Markup.XamlReader]::Parse" in ui_section
    assert "[System.Windows.Application]::Run" in ui_section

    entry_idx = script_text.index("function Invoke-SapwoodEntryPoint")
    entry_body = script_text[entry_idx : entry_idx + 600]
    assert "Invoke-SapwoodGuiEntryPoint" in entry_body


def test_ui_smoke_exits_zero_within_timeout():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for UI smoke")

    env = os.environ.copy()
    env["SAPWOOD_UI_SMOKE"] = "1"

    result = subprocess.run(
        [str(ps), "-NoProfile", "-STA", "-File", str(SCRIPT)],
        cwd=ROOT,
        env=env,
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
