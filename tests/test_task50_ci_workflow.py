"""Task 50: CI workflow runs every test layer (AUDIT.md finding F1).

Static checks only: the workflow is validated by GitHub Actions on push, and
this suite keeps its shape honest in the meantime. Runs without pwsh or cargo.
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest

yaml = pytest.importorskip(
    "yaml",
    reason="PyYAML parses the workflow; install it with requirements-dev.txt",
)

ROOT = Path(__file__).resolve().parents[1]
WORKFLOW = ROOT / ".github" / "workflows" / "ci.yml"


def _workflow() -> dict:
    assert WORKFLOW.is_file(), f"Missing workflow at {WORKFLOW}"
    return yaml.safe_load(WORKFLOW.read_text(encoding="utf-8"))


def _job(document: dict, name: str) -> dict:
    jobs = document["jobs"]
    assert name in jobs, f"CI is missing the '{name}' job: {sorted(jobs)}"
    return jobs[name]


def _step_text(job: dict) -> str:
    return "\n".join(str(step.get("run", "")) for step in job["steps"])


def test_workflow_triggers_on_push_and_pull_request():
    document = _workflow()
    # PyYAML reads the bare key `on` as the boolean True (YAML 1.1).
    triggers = document.get("on", document.get(True))
    assert triggers, "workflow has no triggers"
    assert "pull_request" in triggers
    assert triggers["push"]["branches"] == ["main"]


def test_workflow_does_not_request_write_permissions():
    document = _workflow()
    assert document.get("permissions") == {"contents": "read"}


def test_three_jobs_cover_the_three_test_layers():
    document = _workflow()
    assert set(document["jobs"]) == {"repo-integrity", "windows", "rust"}


def test_windows_job_runs_pester_pytest_and_a_syntax_gate():
    text = _step_text(_job(_workflow(), "windows"))
    assert "Invoke-Pester" in text
    assert "python -m pytest" in text
    assert "Parser]::ParseFile" in text, "CI must syntax-check every .ps1 file"
    assert "windows-latest" == _job(_workflow(), "windows")["runs-on"]


def test_windows_job_fails_on_pester_failures():
    text = _step_text(_job(_workflow(), "windows"))
    assert "$result.FailedCount" in text
    assert "throw" in text, "a red Pester run must fail the job"


def test_windows_job_gates_psscriptanalyzer_and_publishes_a_report():
    job = _job(_workflow(), "windows")
    steps = {str(step.get("name", "")): step for step in job["steps"]}
    blocking = [name for name in steps if "Error severity" in name]
    report = [name for name in steps if "full report" in name]
    assert blocking and report, f"analyzer steps missing: {sorted(steps)}"

    gate = str(steps[blocking[0]].get("run", ""))
    assert "-Severity Error" in gate
    # Not -EnableExit: findings are emitted as annotations first, then the step
    # fails, so the rule name and message survive GitHub's log-only view.
    assert "::error title=PSScriptAnalyzer" in gate
    assert "exit 1" in gate
    assert steps[blocking[0]].get("id") == "analyzer", "the arbiter step needs this outcome"

    assert "PSScriptAnalyzerSettings.psd1" in _step_text(job)
    assert str(steps[report[0]].get("continue-on-error")) in ("True", "true"), (
        "the full report stays non-blocking until the baseline is clean"
    )


def test_rust_job_compiles_the_windows_cfg_branch():
    job = _job(_workflow(), "rust")
    matrix = job["strategy"]["matrix"]["os"]
    assert "windows-latest" in matrix, (
        "scan::is_link has a #[cfg(windows)] reparse-point branch that Linux "
        "never compiles"
    )
    assert "ubuntu-latest" in matrix
    assert "cargo test" in _step_text(job)


def test_linux_job_runs_the_repository_integrity_gate():
    job = _job(_workflow(), "repo-integrity")
    assert job["runs-on"] == "ubuntu-latest"
    assert "tools/check_repo.py" in _step_text(job)


def test_linux_job_does_not_run_the_pwsh_bridges():
    # ubuntu runners have pwsh but no WPF and no Windows desktop, so the 86
    # bridges would fail there instead of skipping. They run on Windows.
    job = _job(_workflow(), "repo-integrity")
    assert "python -m pytest" not in _step_text(job)
    header = WORKFLOW.read_text(encoding="utf-8")
    assert "pytest is deliberately not run on Linux" in header, (
        "the Linux job must record why pytest does not run there"
    )


def test_windows_job_publishes_failure_annotations():
    # Actions logs are only readable in the UI; annotations carry the messages.
    text = _step_text(_job(_workflow(), "windows"))
    assert "tools/report_failures.py --junit testResults/pester.xml" in text
    assert "tools/report_failures.py --junit testResults/pytest-windows.xml" in text


def test_windows_job_publishes_host_capabilities():
    # The first thing to check when suites fail on a runner but pass locally.
    text = _step_text(_job(_workflow(), "windows"))
    for needle in ("ApartmentState", "LanguageMode", "PresentationFramework", "::notice title=Host capabilities"):
        assert needle in text


def test_pester_reports_through_junit_not_the_console():
    text = _step_text(_job(_workflow(), "windows"))
    assert "$config.Output.Verbosity = 'None'" in text
    assert "testResults/pester.xml" in text
    assert "JUnitXml" in text


DASHLESS_SHOULD = re.compile(
    r"\bShould\s+(?:Be|Not|Match|Throw|BeExactly|BeTrue|BeFalse|"
    r"BeNullOrEmpty|Exist|BeGreaterThan|BeLessThan|Contain)\b"
)
DASHED_SHOULD = re.compile(r"\bShould\s+-\w+")


def _suite_paths() -> list[Path]:
    return sorted((ROOT / "tests").glob("*.Tests.ps1"))


def test_the_suites_use_legacy_dashless_should_syntax():
    """Every suite uses the dash-less `Should Be` form, which Pester 6 removed.

    This is one of four Pester-4-era conventions the suites share; see AUDIT.md
    finding F16 for the full picture and the pending decision on which Pester
    major the project targets. If a future migration rewrites all 1,653
    assertions to `Should -Be`, this test fails and the rationale must be
    revisited rather than the pin silently kept.
    """
    suites = _suite_paths()
    assert len(suites) == 86, "suite count changed; re-check the Pester pin rationale"
    dashless = sum(1 for path in suites if DASHLESS_SHOULD.search(path.read_text(encoding="utf-8")))
    dashed = sum(1 for path in suites if DASHED_SHOULD.search(path.read_text(encoding="utf-8")))
    assert dashless == len(suites), f"{dashless} of {len(suites)} suites use dash-less Should"
    assert dashed == 0, f"{dashed} suites already use dashed Should"


def test_ci_pins_an_explicit_pester_major():
    """Provisional: see AUDIT.md F16. No Pester major runs these suites green yet."""
    job = _job(_workflow(), "windows")
    text = _step_text(job)
    assert "Install-Module -Name Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99" in text
    assert "Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99" in text
    # Autoloading picks the newest available version, so the job asserts the one
    # that will actually run the suites and says so in an annotation.
    assert "$resolved.Major -ne 5" in text
    assert "::notice title=Pester version::" in text
    assert "::error title=Pester version::" in text


PESTER_PIN = "Import-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99"


def _bridge_files() -> list[Path]:
    return sorted(
        path
        for path in (ROOT / "tests").glob("test_*.py")
        if path.name != Path(__file__).name and "Invoke-Pester" in path.read_text(encoding="utf-8")
    )


def test_every_pwsh_bridge_pins_the_pester_major_it_needs():
    """A workflow-level Import-Module cannot reach the bridges' own pwsh sessions.

    Each bridge spawns `pwsh -NoProfile -Command`, and PowerShell autoloading
    picks the *highest* available version. windows-latest ships Pester 6.3.0, so
    without an explicit pin every bridge runs its suite under Pester 6 -- which
    rejects the dash-less `Should` syntax these suites are written in. The pin
    must precede Invoke-Pester inside the same command string.
    """
    bridges = _bridge_files()
    assert len(bridges) == 85, "bridge count changed; re-check the Pester pin coverage"
    for path in bridges:
        text = path.read_text(encoding="utf-8")
        assert PESTER_PIN in text, f"{path.name} does not pin Pester to 5.x"
        assert text.index(PESTER_PIN) < text.index("Invoke-Pester"), (
            f"{path.name} imports Pester after invoking it"
        )


def test_a_single_step_arbitrates_the_windows_gates():
    steps = _job(_workflow(), "windows")["steps"]
    arbiter = [s for s in steps if "Fail the job if any gate failed" in str(s.get("name", ""))]
    assert arbiter, "no arbiter step: a continue-on-error gate could pass silently"
    assert arbiter[0].get("if") == "always()"
    run = str(arbiter[0].get("run", ""))
    for gate in ("steps.pester.outcome", "steps.pytest.outcome", "steps.analyzer.outcome"):
        assert gate in run
    assert "throw" in run


def test_both_jobs_publish_test_reports():
    document = _workflow()
    for name in ("repo-integrity", "windows"):
        steps = _job(document, name)["steps"]
        uploads = [s for s in steps if str(s.get("uses", "")).startswith("actions/upload-artifact")]
        assert uploads, f"{name} does not upload test reports"
        assert uploads[0].get("if") == "always()", "reports must upload on failure too"
