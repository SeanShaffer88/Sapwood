"""Task 50: CI workflow runs every test layer (AUDIT.md finding F1).

Static checks only: the workflow is validated by GitHub Actions on push, and
this suite keeps its shape honest in the meantime. Runs without pwsh or cargo.
"""

from __future__ import annotations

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


def test_windows_job_gates_psscriptAnalyzer_and_publishes_a_report():
    job = _job(_workflow(), "windows")
    steps = {str(step.get("name", "")): step for step in job["steps"]}
    blocking = [name for name in steps if "Error severity" in name]
    report = [name for name in steps if "full report" in name]
    assert blocking and report, f"analyzer steps missing: {sorted(steps)}"
    assert "-EnableExit" in str(steps[blocking[0]].get("run", ""))
    assert "PSScriptAnalyzerSettings.psd1" in _step_text(job)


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
    text = _step_text(job)
    assert "tools/check_repo.py" in text
    assert "python -m pytest" in text


def test_both_jobs_publish_test_reports():
    document = _workflow()
    for name in ("repo-integrity", "windows"):
        steps = _job(document, name)["steps"]
        uploads = [s for s in steps if str(s.get("uses", "")).startswith("actions/upload-artifact")]
        assert uploads, f"{name} does not upload test reports"
        assert uploads[0].get("if") == "always()", "reports must upload on failure too"
