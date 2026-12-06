"""Task 46: validation benchmark script (small fixture, JSON contract)."""

from __future__ import annotations

import json
import subprocess
import tempfile
from pathlib import Path

import pytest

import pwsh_host

ROOT = Path(__file__).resolve().parents[1]
BENCHMARK_SCRIPT = ROOT / "tests" / "Invoke-PerformanceBenchmark.ps1"
SMALL_FIXTURE = ROOT / "tests" / "fixtures" / "standard-tree"

REQUIRED_JSON_FIELDS = (
    "durationSeconds",
    "peakWorkingSetBytes",
    "entriesPerSecond",
    "modelSizeEstimateBytes",
    "entriesProcessed",
    "fileCount",
    "scanState",
    "queueHighWaterMark",
    "maxFileRecordsDefault",
    "powerShellVersion",
    "operatingSystem",
)


def test_performance_benchmark_script_exists():
    assert BENCHMARK_SCRIPT.is_file(), f"Missing benchmark script at {BENCHMARK_SCRIPT}"


def test_validation_report_template_exists():
    template = ROOT / "docs" / "validation-report-template.md"
    assert template.is_file(), f"Missing validation template at {template}"


def test_benchmark_small_fixture_json_contract():
    ps = pwsh_host.resolve_powershell(pwsh_host.POLICY_PRODUCT)
    if ps is None:
        pytest.skip("PowerShell 7.4+ (pwsh) is required for performance benchmark tests")

    assert SMALL_FIXTURE.is_dir()
    assert BENCHMARK_SCRIPT.is_file()

    with tempfile.NamedTemporaryFile(suffix=".json", delete=False) as tmp:
        output_path = Path(tmp.name)

    try:
        result = subprocess.run(
            [
                str(ps),
                "-NoProfile",
                "-File",
                str(BENCHMARK_SCRIPT),
                "-RootPath",
                str(SMALL_FIXTURE),
                "-OutputPath",
                str(output_path),
            ],
            cwd=ROOT,
            capture_output=True,
            text=True,
            timeout=60,
            check=False,
        )
        assert result.returncode == 0, result.stdout + result.stderr

        payload = json.loads(output_path.read_text(encoding="utf-8-sig"))
        for key in REQUIRED_JSON_FIELDS:
            assert key in payload, f"Missing JSON field: {key}"

        assert payload["entriesPerSecond"] > 0
        # Guard against a sampler/callback failure masquerading as a fast scan.
        assert payload["fileCount"] > 0
        assert payload["scanState"] in (3, 4)
        if payload.get("manifestFileCount") is not None:
            assert payload["fileCount"] == payload["manifestFileCount"]
        assert payload["durationSeconds"] >= 0
        assert payload["peakWorkingSetBytes"] > 0
        assert payload["modelSizeEstimateBytes"] > 0
        assert payload["maxFileRecordsDefault"] == 2_000_000
        assert payload["queueHighWaterMark"] == 0
    finally:
        if output_path.is_file():
            output_path.unlink()
