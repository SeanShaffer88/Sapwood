"""The shared PowerShell host resolver, tested where every bridge can see it.

89 bridges each carried a copy of this resolver and none of them tested it: the
copies were exercised only on a machine that happened to have the shell they
were looking for. These tests run on the Linux job too, where no bridge executes
anything, because the resolver's *policy* is what decides whether a bridge runs
or silently skips — and a skip reports success (AUDIT.md finding F19).
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import pwsh_host  # noqa: E402

PROGRAM_FILES = r"C:\Program Files"
PWSH_7 = os.path.join(PROGRAM_FILES, "PowerShell", "7", "pwsh.exe")
PWSH_7_PREVIEW = os.path.join(PROGRAM_FILES, "PowerShell", "7-preview", "pwsh.exe")
SYSTEM32 = r"C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe"


def exe(candidate: str) -> str:
    """The string a candidate is executed as, on this platform.

    The resolver runs `str(Path(candidate))`, which on Windows turns
    `/usr/bin/pwsh` into a backslash path. Keying the stub on the literal made
    every probe look like a failure there, so a test asserting "the probe passed
    and this host was returned" failed while "nothing was returned" passed for
    the wrong reason.
    """
    return str(Path(candidate))


class _RecordingSubprocess:
    """Stands in for `subprocess` so the probe can be counted, not just run."""

    SubprocessError = subprocess.SubprocessError

    def __init__(self, results: dict[str, int] | None = None, raises: bool = False):
        self.results = {exe(key): code for key, code in (results or {}).items()}
        self.raises = raises
        self.calls: list[list[str]] = []

    def run(self, command, **kwargs):  # noqa: ANN001, ANN201 - matches subprocess.run
        self.calls.append(list(command))
        if self.raises:
            raise OSError("cannot execute")
        return subprocess.CompletedProcess(
            args=command, returncode=self.results.get(exe(command[0]), 1), stdout="", stderr=""
        )


@pytest.fixture
def hosts(monkeypatch: pytest.MonkeyPatch):
    """Pins PATH lookups, ProgramFiles, and which candidate paths exist."""

    def install(on_path: dict[str, str | None], existing: set[str]):
        monkeypatch.setenv("ProgramFiles", PROGRAM_FILES)
        monkeypatch.setattr(pwsh_host.shutil, "which", lambda name: on_path.get(name))
        # Compared through Path, not as raw strings: str(Path("/usr/bin/pwsh")) is
        # "\\usr\\bin\\pwsh" on Windows, so matching the literal made every fake host
        # "missing" there. Four tests failed on windows-latest for that reason and
        # two more passed only because nothing existed at all -- a false green in
        # the tests that exist to prevent false greens.
        normalised = {str(Path(candidate)) for candidate in existing}
        monkeypatch.setattr(Path, "is_file", lambda self: str(self) in normalised)

    return install


def test_each_policy_keeps_the_candidate_order_its_files_had(hosts):
    """The order decides what a machine with several shells actually runs."""
    hosts(
        {"pwsh": "/usr/bin/pwsh", "powershell": "/usr/bin/powershell", "powershell.exe": None},
        set(),
    )

    assert pwsh_host.host_candidates(pwsh_host.POLICY_PRODUCT) == ("/usr/bin/pwsh", PWSH_7)
    assert pwsh_host.host_candidates(pwsh_host.POLICY_PRODUCT_ALLOW_PREVIEW) == (
        "/usr/bin/pwsh",
        PWSH_7,
        PWSH_7_PREVIEW,
    )
    assert pwsh_host.host_candidates(pwsh_host.POLICY_ANY_SHELL) == (
        "/usr/bin/pwsh",
        PWSH_7,
        "/usr/bin/powershell",
        SYSTEM32,
    )
    assert pwsh_host.host_candidates(pwsh_host.POLICY_ANY_SHELL_NO_SYSTEM32) == (
        "/usr/bin/pwsh",
        PWSH_7,
        "/usr/bin/powershell",
    )


def test_candidates_that_do_not_resolve_are_dropped_not_passed_on(hosts):
    hosts({"pwsh": None, "powershell": None, "powershell.exe": None}, set())
    assert pwsh_host.host_candidates(pwsh_host.POLICY_ANY_SHELL) == (PWSH_7, SYSTEM32)
    assert pwsh_host.host_candidates(pwsh_host.POLICY_PRODUCT) == (PWSH_7,)


def test_an_unknown_policy_is_an_error_not_a_quiet_default():
    """A typo must not become `POLICY_PRODUCT` and quietly narrow a bridge."""
    with pytest.raises(ValueError, match="unknown PowerShell host policy"):
        pwsh_host.host_candidates("any")


def test_product_policies_probe_the_version(hosts, monkeypatch: pytest.MonkeyPatch):
    hosts({"pwsh": "/usr/bin/pwsh"}, {"/usr/bin/pwsh"})
    stub = _RecordingSubprocess({"/usr/bin/pwsh": 0})
    monkeypatch.setattr(pwsh_host.subprocess, "run", stub.run)

    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT) == Path("/usr/bin/pwsh")
    assert len(stub.calls) == 1
    assert "-NoProfile" in stub.calls[0]
    assert "$PSVersionTable.PSVersion" in " ".join(stub.calls[0])


def test_any_shell_policies_accept_a_host_without_asking_its_version(hosts, monkeypatch):
    """The structural bridges run on Windows PowerShell 5.1 by design."""
    hosts({"pwsh": None, "powershell": "/usr/bin/powershell"}, {"/usr/bin/powershell", SYSTEM32})
    stub = _RecordingSubprocess({})
    monkeypatch.setattr(pwsh_host.subprocess, "run", stub.run)

    resolved = pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL)
    assert resolved == Path("/usr/bin/powershell"), "the first candidate that exists wins"
    assert stub.calls == [], "an unprobed policy must not spawn a process"


def test_the_system32_fallback_is_only_in_the_policy_that_had_it(hosts):
    """Nothing on PATH, no PowerShell 7 install: 14 bridges still ran, 2 did not."""
    hosts({"pwsh": None, "powershell": None, "powershell.exe": None}, {SYSTEM32})
    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL) == Path(SYSTEM32)
    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL_NO_SYSTEM32) is None
    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT) is None


def test_a_host_that_fails_the_probe_is_passed_over(hosts, monkeypatch: pytest.MonkeyPatch):
    """`pwsh` on PATH can be 7.3; the product refuses to start on it."""
    hosts({"pwsh": "/usr/bin/pwsh-old"}, {"/usr/bin/pwsh-old", PWSH_7})
    stub = _RecordingSubprocess({"/usr/bin/pwsh-old": 1, PWSH_7: 0})
    monkeypatch.setattr(pwsh_host.subprocess, "run", stub.run)

    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT) == Path(PWSH_7)
    assert [call[0] for call in stub.calls] == [exe("/usr/bin/pwsh-old"), exe(PWSH_7)]


def test_the_probe_minimum_is_passed_to_the_host(hosts, monkeypatch: pytest.MonkeyPatch):
    hosts({"pwsh": "/usr/bin/pwsh"}, {"/usr/bin/pwsh"})
    stub = _RecordingSubprocess({"/usr/bin/pwsh": 0})
    monkeypatch.setattr(pwsh_host.subprocess, "run", stub.run)

    pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT, min_major=8, min_minor=1)
    assert "$v.Major -gt 8" in " ".join(stub.calls[0])
    assert "$v.Minor -ge 1" in " ".join(stub.calls[0])


def test_a_candidate_that_cannot_be_executed_is_not_fatal(hosts, monkeypatch: pytest.MonkeyPatch):
    hosts({"pwsh": "/usr/bin/pwsh"}, {"/usr/bin/pwsh", PWSH_7})
    stub = _RecordingSubprocess(raises=True)
    monkeypatch.setattr(pwsh_host.subprocess, "run", stub.run)

    # The first candidate raises; the resolver must fall through rather than
    # propagate, or one broken shim would error every bridge on the machine.
    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT) is None


def test_no_host_returns_none_which_is_the_bridges_skip_signal(hosts):
    hosts({"pwsh": None, "powershell": None, "powershell.exe": None}, set())
    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT) is None
    assert pwsh_host.resolve_powershell(pwsh_host.POLICY_ANY_SHELL) is None


def test_readable_strips_the_ansi_pester_writes():
    raw = "\x1b[95mDiscovery found 9 tests.\x1b[0m\n\x1b[91m[-] a test failed\x1b[0m"
    assert pwsh_host.readable(raw) == "Discovery found 9 tests.\n[-] a test failed"
    assert pwsh_host.readable("") == ""


def test_no_bridge_carries_its_own_resolver_any_more():
    """The consolidation is only worth anything if it stays consolidated.

    A new copy is not a style problem: it is a fifth policy that nothing tests
    and nothing compares against the pass/skip split.
    """
    offenders = []
    for path in sorted((Path(__file__).resolve().parent).glob("test_*.py")):
        if path.name == Path(__file__).name:
            continue
        text = path.read_text(encoding="utf-8")
        if "def _resolve_powershell" in text or "def resolve_powershell" in text:
            offenders.append(path.name)
    assert not offenders, f"define a policy in tests/pwsh_host.py instead: {offenders}"


def test_every_bridge_that_resolves_a_host_imports_the_shared_policy():
    tests = Path(__file__).resolve().parent
    missing = []
    for path in sorted(tests.glob("test_*.py")):
        if path.name == Path(__file__).name:
            continue
        text = path.read_text(encoding="utf-8")
        if "resolve_powershell(" not in text:
            continue
        if "import pwsh_host" not in text and "from pwsh_host import" not in text:
            missing.append(path.name)
    assert not missing, f"these resolve a host without the shared module: {missing}"


def test_the_fake_host_filesystem_matches_on_this_platform(hosts):
    """Guards the guard: a fixture that matches nothing makes assertions vacuous.

    `test_a_candidate_that_cannot_be_executed_is_not_fatal` and
    `test_no_host_returns_none_which_is_the_bridges_skip_signal` both assert a
    `None` result, so they pass whether the resolver rejected a host or never saw
    one. This pins that the patched filesystem is actually consulted.
    """
    hosts({"pwsh": "/usr/bin/pwsh", "powershell": "/usr/bin/powershell"}, {"/usr/bin/pwsh", SYSTEM32})
    assert Path("/usr/bin/pwsh").is_file(), "the fake filesystem does not match on this platform"
    assert Path(SYSTEM32).is_file()
    assert not Path("/usr/bin/powershell").is_file()
    assert pwsh_host.host_candidates(pwsh_host.POLICY_PRODUCT)[0] == "/usr/bin/pwsh"

    # A probe keyed the way the resolver actually invokes it, so the two cannot
    # drift apart again without a test named for the drift failing.
    stub = _RecordingSubprocess({"/usr/bin/pwsh": 0})
    assert stub.results[exe("/usr/bin/pwsh")] == 0
    assert stub.run([exe("/usr/bin/pwsh")]).returncode == 0
    assert stub.run(["/usr/bin/pwsh"]).returncode == 0, "the stub must normalise what it is given"
