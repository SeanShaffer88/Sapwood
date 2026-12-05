# Sapwood tests

Three layers, all run by `.github/workflows/ci.yml` on every push and pull request: the Pester suites plus a PowerShell parser check and PSScriptAnalyzer on Windows, `cargo test` for `rust/` on Linux and Windows, and the repository integrity gate (`tools/check_repo.py`) on Linux. `python -m pytest` runs on the Windows job, because the bridges shell out to a WPF-capable `pwsh`; on Linux they execute and fail rather than skip.

**All 86 suites run green on Pester 5.9.2**: CI run `47575216019` on `windows-latest` discovered 392 tests, passed 389, failed none and skipped three. The suites follow three conventions, each enforced by `test_task50_ci_workflow.py`:

- the header — dot-sourcing `Sapwood.ps1`, helper functions, fixture setup — lives in a file-level `BeforeAll`, because Pester 5 runs file-level code during Discovery only, so during Run those functions are undefined and those variables are null;
- assertions use the dashed form (`Should -Be`); Pester 5 rejects `Should Be` with `Cannot retrieve the dynamic parameters for the cmdlet`;
- anything a `-Skip:`, `-Tag:` or `-ForEach:` reads stays at file level, since Pester evaluates those during Discovery as well. A function call there fails the whole container; a variable read evaluates to null and skips the test silently.

Helper scripts under `fixtures/` are held to the same rules because suites dot-source them. One that was missed — `fixtures/Common-SliceInvariantHelpers.ps1` — failed two suites with a message that named neither the helper nor the real cause. Fixture setup scripts write through `Write-SapwoodFixtureText`, which emits LF and no BOM, so a test run leaves tracked fixtures byte-identical on every platform instead of dirtying them with Windows line endings. `AUDIT.md` sections 15 to 19 record the migration and what each run proved. Which suites are slow or environment-sensitive: [../docs/manual-testing.md](../docs/manual-testing.md).

## Static compliance

`Compliance.Static.Tests.ps1` scans production script text in `Sapwood.ps1` for patterns forbidden by the runtime contract (no `Add-Type` source compilation, external modules, ad-hoc network calls, or `NativeLibrary` interop). It also asserts that only the preflight WPF assembly names are declared and used as literals.

Run:

```powershell
Invoke-Pester -Path .\tests\Compliance.Static.Tests.ps1
```

## Repository integrity gate (no PowerShell needed)

`tools/check_repo.py` runs the structural checks that do not need Windows: script hygiene, the same forbidden-pattern contract as `Compliance.Static.Tests.ps1` plus destructive-cmdlet and network checks, the LF/no-BOM encoding policy from `.gitattributes`, the golden CSV export encoding, committed fixture byte totals, documentation link and index coverage, and `docs/function-reference.md` completeness.

Run from the repository root:

```bash
python -m pip install -r requirements-dev.txt
python tools/check_repo.py --verbose
```

Exit code is non-zero if any check fails. CI runs it in the Linux `repo-integrity` job.

## Fixture golden manifests

`fixtures/large-tree/expected-logical.json` is committed and is the golden total for `M1.Scanner.Tests.ps1`, `RepeatScan.Memory.Tests.ps1`, `FixtureManifest.Tests.ps1` and `Invoke-PerformanceBenchmark.ps1`. `Generate-LargeTree.ps1` therefore refuses non-default parameters against the canonical `fixtures/large-tree/` directory and throws before it creates or deletes anything; `LargeTreeGuard.Tests.ps1` covers the guard. Pass `-OutputDirectory` for a scratch tree, or `-Force` to overwrite the golden manifest deliberately.

Other committed fixtures are byte-size sensitive: their `expected-logical.json` totals assert exact byte counts, so `.gitattributes` keeps every tracked text file LF and exempts the byte-compared `fixtures/csv-export-integration.golden.csv` (UTF-8 BOM + CRLF, matching `Write-CsvFile`).

## Optional runtime compliance (manual, not automated in CI)

A separate runtime check can confirm the script does not load external modules when module paths are empty. Host update-check and telemetry traffic are out of scope for that check (see PRD §12).

Example host setup before launching Sapwood under test:

```powershell
$env:PSModulePath = ''
$env:POWERSHELL_UPDATECHECK = 'Off'
$env:POWERSHELL_TELEMETRY_OPTOUT = '1'
pwsh.exe -NoProfile -STA -File .\Sapwood.ps1
```

Clearing `PSModulePath` ensures `Import-Module` cannot resolve modules from the user or system module directories during manual runtime verification.
