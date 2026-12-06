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


# Deliberately not a list of known assertion names. The first migration pass used
# such a list and missed `Should BeOfType`, which Pester 5 then rejected at run
# time with "Cannot retrieve the dynamic parameters". Any word after Should that
# is not a dashed parameter is legacy syntax.
LEGACY_SHOULD = re.compile(r"\bShould\s+(?!-)[A-Za-z]")
DASHED_SHOULD = re.compile(r"\bShould\s+-\w+")
IT_BLOCK = re.compile(r"^\s*It\s+['\"]", re.M)
# The floor the CI Pester step enforces, so a suite that discovers zero tests
# cannot report as a pass.
FLOOR = re.compile(r"\$result\.TotalCount -lt (\d+)")

# CI run 47575216019 on windows-latest: 392 tests discovered, 389 passed,
# 0 failed, 3 skipped. The suites declare 388 static It blocks; Compliance.Static's
# '<Label>' placeholder is not a test and its single -ForEach It expands to five
# cases, so the runtime total is 388 - 1 + 5.
STATIC_ITS = 388
PLACEHOLDER_ITS = 1
FOR_EACH_CASES = 5
OBSERVED_DISCOVERY_TOTAL = STATIC_ITS - PLACEHOLDER_ITS + FOR_EACH_CASES


def _suite_paths() -> list[Path]:
    return sorted((ROOT / "tests").glob("*.Tests.ps1"))


def test_every_suite_is_migrated_to_pester_5_conventions():
    """AUDIT.md finding F16: all 86 suites now keep their setup inside BeforeAll.

    Pester 5 runs file-level code during Discovery only, so dot-sourced functions
    are undefined and file-level locals are null during Run. Every suite opens
    with a file-level BeforeAll holding its header, except where data is needed
    at Discovery time -- see the Compliance.Static case below.
    """
    suites = _suite_paths()
    assert len(suites) == 86, "suite count changed; re-check the F16 migration"
    for path in suites:
        text = path.read_text(encoding="utf-8")
        assert "BeforeAll {" in text, f"{path.name} has no BeforeAll"
        assert not LEGACY_SHOULD.search(text), f"{path.name} still uses legacy dash-less Should"
        assert DASHED_SHOULD.search(text), f"{path.name} has no dashed Should assertions"


def test_no_suite_dot_sources_the_product_script_at_file_level():
    """The dot-source must live in BeforeAll or the functions vanish during Run."""
    for path in _suite_paths():
        for line in path.read_text(encoding="utf-8").splitlines():
            if re.match(r"^\s*\.\s*\(Join-Path \$repoRoot 'Sapwood\.ps1'\)", line):
                assert line.startswith("    "), (
                    f"{path.name} dot-sources Sapwood.ps1 at file level: "
                    "Pester 5 would define those functions during Discovery only"
                )


# Statements placed directly in a Describe run during Discovery under Pester 5,
# before any BeforeAll has executed. These are the only ones left, and each is
# deliberate: `$fixture = $null` is an initializer that BeforeEach overwrites
# before every test, and PathValidation's probe has to run at Discovery because
# it feeds a -Skip: expression.
ALLOWED_DISCOVERY_STATEMENTS = {
    ("EnumerateSliceStarts.Tests.ps1", "$fixture = $null"),
    ("SliceRequeueAcceptance.Tests.ps1", "$fixture = $null"),
    ("WorkerRequeue.Tests.ps1", "$fixture = $null"),
    ("PathValidation.Tests.ps1", "$uncReachable = Test-Path -LiteralPath '\\\\localhost\\C$\\Windows'"),
}
BLOCK_OPEN = re.compile(
    r"^(?P<ind>\s*)(?P<kw>Describe|Context|It|BeforeAll|BeforeEach|AfterEach|AfterAll|"
    r"BeforeDiscovery)\b.*\{\s*$"
)
BLOCK_CLOSE = re.compile(r"^(?P<ind>\s*)\}")
HERE_STRING_OPEN = re.compile(r"@['\"]\s*$")
HERE_STRING_CLOSE = re.compile(r"^['\"]@")


def _strip_here_strings(lines: list[str]) -> list[str]:
    """Blank out here-string bodies so their contents are not parsed as code."""
    out, inside = [], False
    for line in lines:
        if inside:
            out.append("")
            if HERE_STRING_CLOSE.match(line):
                inside = False
            continue
        if HERE_STRING_OPEN.search(line.rstrip()):
            inside = True
            out.append(line)
            continue
        out.append(line)
    return out


def test_no_legacy_should_anywhere_under_tests():
    """Helpers count too, and one was missed the first time.

    `tests/fixtures/Common-SliceInvariantHelpers.ps1` asserts with `Should` inside
    a shared helper. The migration only rewrote `*.Tests.ps1`, so three suites
    failed at run time with "Legacy Should syntax (without dashes) is not
    supported in Pester 5" -- reported against the suite, naming a helper the
    suite merely calls.
    """
    offenders = []
    for path in sorted((ROOT / "tests").rglob("*.ps1")):
        text = path.read_text(encoding="utf-8")
        if LEGACY_SHOULD.search(text):
            offenders.append(path.relative_to(ROOT).as_posix())
    assert not offenders, f"legacy dash-less Should in: {offenders}"


THROW_EXPECTATION = re.compile(r"Should -Throw\s+(['\"])([^'\"]+)\1")


def test_throw_expectations_are_wildcards_not_exact_matches():
    """`Should -Throw 'text'` matches with -like, so a bare literal means "exact".

    Six expectations named a fragment of the product's message -- `'out of
    range'` against `Folder index 3 is out of range (count 1).` -- so they could
    never match. They had never been run, which is the whole of F1.
    """
    offenders = []
    for path in sorted((ROOT / "tests").rglob("*.ps1")):
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            for quote, expected in THROW_EXPECTATION.findall(line):
                if "*" not in expected and "?" not in expected:
                    offenders.append(f"{path.name}:{number} -Throw {quote}{expected}{quote}")
    assert not offenders, (
        "exact-match throw expectations; the product's messages carry more text: "
        + "; ".join(offenders)
    )


def test_ci_gates_a_test_run_that_rewrites_tracked_fixtures():
    """AUDIT.md finding F17: the suites rewrote tracked fixtures with CRLF.

    `git ls-files --eol` reported i/lf w/lf for every fixture, so the committed
    bytes were LF and the integrity gate judged files the test run had rewritten.
    Restoring the tree healed it and a notice nobody reads is not a control, so
    drift is now a gate: tracked rewrites fail through the arbiter, untracked
    scratch is only reported, and the tree is restored either way so the checks
    that follow see committed bytes.
    """
    steps = {str(step.get("name", "")): step for step in _job(_workflow(), "windows")["steps"]}
    restore = [name for name in steps if "Restore fixtures" in name]
    assert restore, "the Windows job must check tests/fixtures before pytest"
    step = steps[restore[0]]
    run = str(step.get("run", ""))

    assert "git diff --name-only -- tests/fixtures" in run, "tracked rewrites are the defect"
    assert "git ls-files --others --exclude-standard -- tests/fixtures" in run, (
        "untracked scratch is legitimate and must not be counted as drift"
    )
    assert "::error title=A test run rewrote tracked fixtures::" in run
    assert "::notice title=Fixture scratch left by the test run::" in run
    assert "git checkout -- tests/fixtures" in run, "the tree must still be healed"
    assert "exit 1" in run, "drift must fail, not just annotate"

    assert step.get("id") == "fixtures"
    assert step.get("continue-on-error") is True, "or the job aborts before pytest runs"
    assert step.get("if") == "always()"

    names = list(steps)
    assert names.index(restore[0]) < names.index("Run pytest bridges against pwsh"), (
        "the check must happen before the gate that reads the tree"
    )


def test_no_file_level_code_after_the_first_describe():
    """The migration moved the header; code *below* it moved too.

    Five suites defined helper functions between Describe blocks. That code runs
    during Discovery only, so the functions were undefined at Run and the suites
    failed with CommandNotFoundException on names they define themselves.
    """
    for path in _suite_paths():
        lines = _strip_here_strings(path.read_text(encoding="utf-8").splitlines())
        first = next((i for i, l in enumerate(lines) if re.match(r"^(Describe|Context)\b", l)), None)
        if first is None:
            continue
        for number, line in enumerate(lines[first + 1:], start=first + 2):
            if not line or line[0].isspace() or line.startswith("#"):
                continue
            assert not re.match(r"^(function\s|\$\w|\$script:\w|\.\s*\()", line), (
                f"{path.name}:{number} has file-level code after its first Describe: "
                f"{line.strip()[:60]!r} -- move it into the BeforeAll"
            )


DECLARATION_PARAMETER = re.compile(r"\s-(?:Skip|Tag|TestCases|Name|ForEach)\b")
VERB_NOUN_CALL = re.compile(r"[(\s]((?:Get|Set|New|Remove|Test|Invoke|Assert|Add|Copy|Resolve|Format|Compare|Export|Read|Write)-[\w-]+)")


def test_discovery_phase_calls_are_satisfiable():
    """A `-Skip:` expression runs during Discovery, before any BeforeAll.

    `Signing.Tests.ps1` gated an It on `-Skip:(-not (Test-SapwoodSigning
    IntegrationHostReady))`, and that helper lived in BeforeAll, so Pester failed
    the whole container with `New-Block: The term ... is not recognized` and the
    suite reported 8 tests from its other Describe and none from this one.
    Anything a declaration line calls must exist at file level; anything it reads
    must be assigned at file level.
    """
    offenders = []
    for path in _suite_paths():
        lines = _strip_here_strings(path.read_text(encoding="utf-8").splitlines())

        in_before_all_depth = 0
        run_phase_functions: set[str] = set()
        discovery_functions: set[str] = set()
        file_level_script_vars: set[str] = set()
        for line in lines:
            if re.match(r"^BeforeAll\s*\{", line):
                in_before_all_depth += 1
            indented_function = re.match(r"^\s+function\s+([\w-]+)", line)
            file_function = re.match(r"^function\s+([\w-]+)", line)
            if indented_function and in_before_all_depth:
                run_phase_functions.add(indented_function.group(1))
            elif file_function:
                discovery_functions.add(file_function.group(1))
            if re.match(r"^\$script:(\w+)\s*=", line):
                file_level_script_vars.add(re.match(r"^\$script:(\w+)", line).group(1))
            if in_before_all_depth and line == "}":
                in_before_all_depth -= 1

        for number, line in enumerate(lines, 1):
            if not re.match(r"^\s*(Describe|Context|It)\b", line):
                continue
            if not DECLARATION_PARAMETER.search(line):
                continue
            for call in VERB_NOUN_CALL.findall(line):
                if call in run_phase_functions and call not in discovery_functions:
                    offenders.append(f"{path.name}:{number} -Skip/-Tag calls {call}, defined only in BeforeAll")
            for var in re.findall(r"\$script:(\w+)", line):
                if var not in file_level_script_vars:
                    offenders.append(f"{path.name}:{number} declaration reads $script:{var}, not assigned at file level")

    assert not offenders, "\n".join(offenders)


def test_no_unexpected_discovery_phase_statements():
    """A statement placed directly in a Describe runs before any BeforeAll.

    This is what emptied CsvExportScanMetadata.Tests.ps1: its Describe called a
    helper at Discovery, the container errored, and the suite reported zero tests
    -- a pass. Anything new here must be justified in the allowlist.
    """
    unexpected = []
    for path in _suite_paths():
        lines = _strip_here_strings(path.read_text(encoding="utf-8").splitlines())
        stack = []
        for number, line in enumerate(lines, 1):
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            opened = BLOCK_OPEN.match(line)
            if opened:
                stack.append((len(opened.group("ind")), opened.group("kw")))
                continue
            closed = BLOCK_CLOSE.match(line)
            if closed:
                indent = len(closed.group("ind"))
                while stack and stack[-1][0] >= indent:
                    stack.pop()
                continue
            if stack and stack[-1][1] in ("Describe", "Context"):
                if (path.name, stripped) not in ALLOWED_DISCOVERY_STATEMENTS:
                    unexpected.append(f"{path.name}:{number} {stripped[:60]}")
    assert not unexpected, (
        "statements run during Discovery and cannot see BeforeAll: " + "; ".join(unexpected)
    )


def test_discovery_phase_data_stays_at_file_level():
    """Only one suite needs data during Discovery, and it must not move.

    `Compliance.Static.Tests.ps1` builds five It blocks from
    `$script:SapwoodForbiddenPatternCases`. Under Pester 5 the old
    `foreach ($case in ...)` form would leave `$case` null during Run, and
    `Should -Not -Match $null` passes vacuously -- a silent false green. It now
    uses `-ForEach`, which needs the data at file level, not in BeforeAll.
    """
    path = ROOT / "tests" / "Compliance.Static.Tests.ps1"
    text = path.read_text(encoding="utf-8")
    assert re.search(r"^\$script:SapwoodForbiddenPatternCases = @\(", text, re.M), (
        "the -ForEach data moved out of file level, so the five generated tests vanish"
    )
    assert "-ForEach $script:SapwoodForbiddenPatternCases" in text
    assert "foreach ($case in" not in text, "the Discovery-phase foreach must stay replaced"


def test_ci_enforces_a_floor_on_discovered_tests():
    """A suite that discovers zero tests passes silently; the floor catches it.

    The floor is the total CI actually observed on a green run, which is the static
    It-block count adjusted for the one -ForEach suite and its placeholder. Pinning
    the observed number means a suite that quietly stops discovering tests cannot
    slip under a floor derived from the same files that regressed.
    """
    text = _step_text(_job(_workflow(), "windows"))
    match = FLOOR.search(text)
    assert match, "the Pester step no longer guards against zero-test discovery"
    floor = int(match.group(1))

    static_its = sum(len(IT_BLOCK.findall(path.read_text(encoding="utf-8"))) for path in _suite_paths())
    assert static_its == STATIC_ITS, (
        f"the suites now declare {static_its} It blocks, not {STATIC_ITS}; update "
        "OBSERVED_DISCOVERY_TOTAL here and the floor in .github/workflows/ci.yml, "
        "using the 'Pester totals' annotation from a green CI run"
    )
    assert floor == OBSERVED_DISCOVERY_TOTAL, (
        f"the workflow floor is {floor} but the expected runtime total is "
        f"{OBSERVED_DISCOVERY_TOTAL} ({STATIC_ITS} static It blocks "
        f"- {PLACEHOLDER_ITS} placeholder + {FOR_EACH_CASES} -ForEach cases)"
    )
    assert "::error title=Pester discovered too few tests::" in text


def test_ci_pins_an_explicit_pester_major():
    """AUDIT.md F16 is resolved: Pester 5.9.2 runs all 86 suites green.

    The bounds stay explicit because autoloading would pick the newest available
    major, and Pester 6 changes Discovery scoping again.
    """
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
    # A tripwire, not a fact to keep in sync: when it fires, confirm the new
    # bridge carries the pin (test_task31_issues_view.py did) and raise the count.
    assert len(bridges) == 86, "bridge count changed; re-check the Pester pin coverage"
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
    for gate in (
        "steps.pester.outcome",
        "steps.fixtures.outcome",
        "steps.pytest.outcome",
        "steps.analyzer.outcome",
    ):
        assert gate in run
    assert "throw" in run


def test_both_jobs_publish_test_reports():
    document = _workflow()
    for name in ("repo-integrity", "windows"):
        steps = _job(document, name)["steps"]
        uploads = [s for s in steps if str(s.get("uses", "")).startswith("actions/upload-artifact")]
        assert uploads, f"{name} does not upload test reports"
        assert uploads[0].get("if") == "always()", "reports must upload on failure too"


def test_ci_names_the_tests_it_skipped():
    """AUDIT.md finding F19: a skip reports green, so it needs a name in the run.

    Signing's AllSigned integration test skips deliberately on hosted runners --
    `certutil -addstore Root` raises a security dialog nobody can answer -- and
    the only trace of that lost coverage was a count in a totals line. A count
    cannot tell a deliberate skip from a Discovery-phase variable that evaluated
    to null and silently disabled a test, which is the failure mode the
    zero-discovery floor exists to catch.
    """
    text = _step_text(_job(_workflow(), "windows"))
    assert "::notice title=Pester skipped tests::" in text
    assert "$_.Result -eq 'Skipped'" in text, "the notice must come from the test results"
    assert "$_.Block.Name" in text, "name the suite as well as the test"
    assert "$_.Name" in text, "name the test, not just the suite"
    assert "Select-Object -First 12" in text, "an annotation has a length limit"


def test_ci_publishes_the_pytest_pass_skip_split():
    """AUDIT.md finding F19, at the pytest layer.

    Every bridge skips when it cannot find a PowerShell host meeting its policy,
    and a skip reports success -- so a resolver regression would cost coverage
    with every gate still green. The annotate step must publish the split even
    when nothing failed.
    """
    steps = {str(step.get("name", "")): step for step in _job(_workflow(), "windows")["steps"]}
    annotate = [name for name in steps if "Annotate pytest failures" in name]
    assert annotate, "the Windows job must annotate the pytest report"
    run = str(steps[annotate[0]].get("run", ""))
    assert "--totals-title" in run, "the split must be published on green runs too"
    assert "testResults/pytest-windows.xml" in run
    assert steps[annotate[0]].get("if") == "always()"
