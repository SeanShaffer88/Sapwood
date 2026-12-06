"""Task 24: Main window PreviewKeyDown keyboard shortcuts."""

from __future__ import annotations

import subprocess
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "Sapwood.ps1"
PESTER_TESTS = ROOT / "tests" / "KeyboardShortcuts.Tests.ps1"


@pytest.fixture(scope="module")
def script_text() -> str:
    assert SCRIPT.is_file(), f"Missing script at {SCRIPT}"
    return SCRIPT.read_text(encoding="utf-8")


def test_main_window_shortcut_handler_present(script_text: str):
    assert "function Invoke-SapwoodUiHandleMainWindowPreviewKeyDown" in script_text
    assert "function Test-SapwoodUiMainWindowKeyboardShortcutFocusAllowed" in script_text
    assert "function Invoke-SapwoodUiTryFocusFindTextBox" in script_text
    assert "$Window.Add_PreviewKeyDown($previewKeyDownHandler)" in script_text
    assert "$KeyEventArgs.KeyboardDevice" in script_text
    assert "KeyEventArgs.KeyboardModifiers" not in script_text
    assert "KeyBinding" not in script_text
    assert "ICommand" not in script_text


def test_help_about_lists_keyboard_shortcuts(script_text: str):
    resource_start = script_text.index("[string] $script:SapwoodHelpAboutTextResource = @'")
    resource_end = script_text.index("'@", resource_start + 1)
    resource = script_text[resource_start:resource_end]
    assert "F5" in resource
    assert "Ctrl+F" in resource
    assert "Ctrl+Shift+C" in resource


def test_pester_keyboard_shortcuts_suite():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for keyboard shortcut tests")

    assert PESTER_TESTS.is_file()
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
        timeout=180,
        check=False,
    )
    assert result.returncode == 0, result.stdout + result.stderr
