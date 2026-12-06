# Single-file maintainability (`Sapwood.ps1`)

`docs/technical/single-script-structure.md` describes *what* the single-file layout is: the launch line, the parameter block, and the twelve `# Section:` banners. This note records *what it costs*, what keeps it safe, and the one alternative that was evaluated — so the decision can be revisited on evidence instead of taste.

## Why one file

The constraint is a deployment requirement, not a stylistic preference:

- Hosts that enforce **WDAC**, **AppLocker**, or an **`AllSigned`** execution policy need one signed artifact. `docs/signing.md` signs the exact bytes of `Sapwood.ps1`; a module tree multiplies that into N files that must all stay signed and in sync.
- Operators copy one file to a jump box. No module path, no `PSModulePath` edit, no install step, no companion executable.
- `tests/Compliance.Static.Tests.ps1` enforces the boundary mechanically: no `Add-Type -TypeDefinition`, no `Import-Module`, no `NativeLibrary`, no network cmdlets, and the only assembly literals in the file are the four preflight WPF assemblies.

So "split it into modules" is not available without giving up the deployment story. The realistic question is whether the *authoring* layout can differ from the *shipped* layout.

## Measured shape

Numbers measured from the script on `HEAD` — re-measured, not carried forward, and checked against the file by `tests/test_script_metrics.py` on every run. The table was first taken at the audited revision `4973d0c`, where the script was 20,768 lines / 727,334 bytes; the only rows that have moved since are the two size rows and the empty-`catch` row.

`tools/check_repo.py` re-measures a subset of this table on every CI run — line count (as a floor, so a truncated script fails), tabs, trailing whitespace, `TODO`/`FIXME`/`HACK`/`XXX` markers, `Write-Host`, longest line, function count and duplicate function names — so that subset cannot drift silently. The remaining rows (bytes, banners, `$script:` variables, attribute counts, here-strings, empty `catch` blocks) are snapshots: `python3 tools/measure_script.py` re-measures all of them, and the test named above fails if this table disagrees with its output.

| Metric | Value |
| --- | --- |
| Lines | 20,789 |
| Bytes | 729,402 |
| `function` definitions | 447 |
| `# Section:` banners | 12 |
| Distinct `$script:` state variables | 121 |
| Functions with `[CmdletBinding()]` | 366 |
| `[Parameter(Mandatory)]` declarations | 425 |
| Here-strings | 7 (2 holding XAML) |
| Longest line | 270 characters |
| Tabs / trailing whitespace / `TODO` markers | 0 / 0 / 0 |
| `Write-Host` calls | 0 |
| Destructive cmdlets (`Remove-Item`, `Set-Content`, `New-Item`, …) | 0 |
| Empty `catch {}` blocks | 23 (23 carrying a reason, 0 undocumented) |

Every empty `catch` in the product is best-effort teardown, a path whose failure is already
reported elsewhere, or a cosmetic UI step — and each one now says which in a comment, because an
unexplained empty handler is an invisible swallowed error. `tests/test_script_metrics.py` fails if
a new one appears without a reason. See AUDIT.md finding F9 for the triage.

## What keeps it safe

A 20k-line script with no compiler needs substitute gates. These are the ones that exist, and where each runs:

| Gate | Catches | Runs on |
| --- | --- | --- |
| `Parser::ParseFile` over every `.ps1` | Any syntax error in the product script, the Pester suites, or the fixture generators | CI, Windows job |
| `tests/Compliance.Static.Tests.ps1` | Forbidden compilation, module, network and native-interop patterns; assembly allowlist | CI, Windows job |
| `tools/check_repo.py` | Hygiene, the read-only/offline pattern contract, encoding policy, fixture byte totals, doc links and coverage, function-reference completeness | CI, Linux job (no PowerShell needed) |
| `.config/PSScriptAnalyzerSettings.psd1` + CI analyzer steps | Error-severity findings block; the full report is published as an artifact | CI, Windows job |
| `docs/function-reference.md` invariant | A function added, removed, renamed or moved between sections without updating the reference | CI, Linux job |
| `.gitattributes` | A CRLF or BOM flip that would produce a whole-file diff and invalidate an Authenticode signature | Every checkout |
| 85 Pester suites + 241 pytest tests | Behaviour | CI, Windows job |

The last row is the one that matters most, and it is the reason the Windows job exists: structure can be checked anywhere, behaviour cannot.

## Cost, honestly

- **No compile step.** A typo in a function name is a runtime failure discovered by a test, not by a build. The `ParseFile` gate catches syntax but not references.
- **Whole-file context.** Any change requires reasoning about a 727 KB file. Reviewers cannot diff a subsystem in isolation, and `$script:` state (121 variables) is shared across all twelve sections.
- **Merge conflicts.** Two features touching the same section conflict on a file that cannot be split at review time.
- **No per-section ownership.** `CODEOWNERS` can only point at the whole file.

These are real, and they are the reason the alternative below was evaluated rather than dismissed.

## Evaluated alternative: section sources concatenated at build

**Mechanics.** Keep twelve checked-in source files (`src/sections/01-preflight.ps1` … `12-entrypoint.ps1`), each holding one `# Section:` block. A build script concatenates them into the shipped `Sapwood.ps1`. A test asserts the committed artifact is byte-identical to the concatenation, so the artifact can never drift from its sources.

**What it buys.** Scoped diffs and review, per-section ownership, smaller context per change, and section-level test mapping — without changing what operators deploy or sign.

**What it costs.**

- Two representations of the same code. Every tool that reads `Sapwood.ps1` (all 86 Pester suites, `Compliance.Static.Tests.ps1`, `tools/check_repo.py`, `docs/function-reference.md` generation, the signing procedure) must be taught which one is authoritative.
- The byte-identity test becomes a new failure mode: edit the artifact and the build overwrites you; edit a source and forget to rebuild, and CI fails.
- Signing still covers the artifact, so the build becomes part of the release path — a step that does not exist today.
- Section boundaries are not clean seams. The scan-worker scriptblock (section 3) is a self-contained argument-only scriptblock, but the UI sections share `$script:` state and helper ordering; a naive split can produce sources that only work in one concatenation order.

**Decision: defer.** The benefit is concentrated in multi-contributor editing, and the repository currently has one commit and one contributor. The cost is paid immediately and permanently. Revisit when any of these triggers is met:

1. Two or more people are editing `Sapwood.ps1` in the same week, and a conflict has actually been lost to it.
2. A section grows past roughly 6,000 lines (today the largest is *event handlers*, ~5,500).
3. Per-section review ownership becomes a compliance requirement.
4. The Rust edition's GUI lands and the two editions need to share a section-level test mapping.

Until then, the cheaper mitigations are the gates above plus the editing rules below.

## Editing rules

1. Put new code under the `# Section:` banner that owns it (`docs/technical/single-script-structure.md` has the map). Do not add a thirteenth section without updating that note and `docs/index.md`.
2. Add the matching row to `docs/function-reference.md` in the group for that section. `tools/check_repo.py` fails the build if a function is undocumented, documented twice, or listed under the wrong section.
3. Keep the file LF, UTF-8, without a BOM. `.gitattributes` enforces this; a CRLF flip invalidates any signature already applied to the shipped bytes.
4. Do not introduce `Import-Module`, `Add-Type -TypeDefinition`, `NativeLibrary`, network cmdlets, or destructive filesystem cmdlets. `Compliance.Static.Tests.ps1` and `tools/check_repo.py` both reject them.
5. An empty `catch {}` is acceptable only for best-effort cleanup where masking the original error would be worse. Comment why.
6. Run `python tools/check_repo.py` before committing — it needs no PowerShell and takes about a second.

## Verification

- `tools/check_repo.py` — hygiene metrics, forbidden patterns, assembly allowlist, encoding policy, function-reference completeness. Runs on Linux; no PowerShell required.
- `tests/Compliance.Static.Tests.ps1` — the runtime contract, as a Pester text scan.
- `tests/test_task01_skeleton.py` — section headers, launch comment, parameter defaults, and a `ParseFile` syntax check.
- CI: `.github/workflows/ci.yml` runs all three, plus PSScriptAnalyzer, on every push and pull request.
