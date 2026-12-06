# Sapwood — repository audit

**Date:** 2026-12-05
**Branch audited:** `arena/ed0fca90-sapwood` (base `4973d0c`, merge of PR #2)
**Scope:** full static audit — architecture, security, correctness/parity, tests, docs, repo hygiene.
**Status:** findings F1–F8 have been implemented on this branch, and three further defects surfaced while implementing them (F11–F13, all fixed). See **§9 Remediation log**. Sections 1–8 below are preserved as the original audit record; corrections are marked inline.

---

## 1. Method and what this audit could *not* verify

| Capability | Available in the audit sandbox | Consequence |
| --- | --- | --- |
| `pwsh` / `powershell` | **No** | The 85 Pester suites (`tests/*.Tests.ps1`) could not be executed. All runtime-behaviour conclusions for the PowerShell edition come from code reading. |
| `cargo` / `rustc` | **No** | `cargo test`, `clippy`, `fmt` not run for `rust/`. |
| `pytest` | Yes (installed during audit) | **241 tests collected → 141 passed, 100 skipped.** Every skip is `pwsh` absence. |
| Windows / WPF / STA | **No** | UI, worker-runspace, cancellation-throughput and memory-guard behaviour unverified at runtime. |

Important nuance about the 141 passing tests: they are the **structural** layer — file existence, required doc sections, string/contract assertions against `Sapwood.ps1` text (e.g. the assembly allowlist, the preflight guard). They do not execute scan logic. So a green pytest run on Linux is *not* evidence that the product works; the behavioural evidence lives entirely in the Pester suites that only run on Windows.

Everything else in this report is derived from reading source, grepping for patterns, and cross-checking docs against code.

---

## 2. Scorecard

| Area | Grade | Notes |
| --- | --- | --- |
| Security posture | **A** | Read-only by construction, no network, no code compilation, no destructive cmdlets — and the constraints are *enforced by test*, not just documented. |
| Documentation | **A** | 81 technical design docs + PRDs; `docs/function-reference.md` matches all 447 functions exactly; 0 broken internal Markdown links; limitations stated honestly. |
| Code hygiene | **A−** | No tabs, no trailing whitespace, no `TODO`/`FIXME`, no `Write-Host`, 12 clearly delimited sections, ~365/447 functions with `[CmdletBinding()]`, 426 `[Parameter(Mandatory)]`. |
| Test design | **B** | Excellent coverage intent and a real dual harness — but the behavioural half is unverifiable outside Windows and nothing runs it automatically. |
| CI / release process | **D** | No `.github/`, no workflow, no PSScriptAnalyzer config, no release automation. Signing is a manual doc. |
| Maintainability | **C+** | One 20,768-line / 727 KB file with 447 functions and 121 `$script:` state variables. Deliberate, but it is the dominant risk. |
| Rust edition | **B−** | Clean, dependency-free, no `unsafe` — but it contradicts its own README on the root path and silently drops one error class. |

**Overall:** a well-engineered, unusually well-documented project whose main weaknesses are *process* (no CI, unverifiable test claims) and *scale of a single file*, not correctness of the design.

---

## 3. Findings

Severity: **High** = fix before wider distribution · **Medium** = fix soon · **Low** = quality · **Info** = observation.

### F1 — High · No continuous integration of any kind

308 tracked files, 85 Pester suites, 241 pytest tests and a Rust crate with unit tests — and zero automation. There is no `.github/` directory, no workflow file, no PSScriptAnalyzer settings, no `cargo` gating.

Consequences:
- Nothing in the repository proves the Pester suites currently pass. The README's "Phase 1 and Phase 2 are complete and tagged `ps-v1.0.0`" rests on manual local runs.
- `tests/Compliance.Static.Tests.ps1` is a genuinely valuable security gate (see §4) that only fires if a human remembers to run it.
- Regressions in the 20k-line script are only catchable by hand.

Fix (smallest useful version): one workflow with three jobs —
1. `windows-latest`: `Invoke-Pester` over `tests/*.Tests.ps1`, plus `pytest` (which will find `pwsh` and stop skipping 100 tests), plus PSScriptAnalyzer.
2. `ubuntu-latest`: `cargo test`, `cargo clippy -- -D warnings`, `cargo fmt --check` in `rust/`.
3. `ubuntu-latest`: doc/link integrity (the checks this audit ran by hand — broken-link scan, function-reference completeness) so the A-grade docs stay that way.

### F2 — Medium · The runnable test layer is structural, not behavioural

Covered in §1. Worth stating as a finding because it shapes how much trust any green run deserves. The remediation is F1: on a Windows runner the 100 skips become real executions.

### F3 — Medium · `rust/` contradicts its own README on the scan root

`rust/README.md`: *"the scan is read-only: it never deletes or modifies scanned content, **never follows symbolic links or junctions**"*.

`rust/src/main.rs` gates entry with:

```rust
if !root.is_dir() { /* emit FailedBeforeStart, exit(1) */ }
```

`Path::is_dir()` **follows** symlinks. So `--root /some/symlink-to-dir` is accepted and the *target* is scanned — the opposite of the documented guarantee. The PowerShell edition handles this correctly: `Sapwood.ps1` (~line 714) inspects the root's `ReparsePoint` attribute, resolves `LinkTarget`/`Target`, and reports a specific failure rather than silently traversing.

Fix: use `fs::symlink_metadata(&root)` and reject/flag when `file_type().is_symlink()`, or emit a distinct `state`. If the current behaviour is intended, correct the README — but matching the PS edition is the better choice, since the two editions will be compared.

### F4 — Medium · Rust silently drops per-entry iteration errors

`rust/src/scan.rs`:

```rust
let entries = match fs::read_dir(path) { Ok(e) => e, Err(_) => { result.issue_count += 1; continue; } };
for entry in entries.flatten() { ... }
```

`ReadDir` yields `io::Result<DirEntry>`. `.flatten()` discards every `Err` element with no accounting. `read_dir` failures *are* counted and per-entry `metadata()` failures *are* counted, so two of the three error classes are reported and the third is not. On a large live tree, transient sharing violations and mid-enumeration ACL failures therefore reduce `logicalBytes`/`fileCount` while `issueCount` still says the scan was clean.

This matters because the whole product promise is *"an inaccessible directory is an AccessDenied issue, and its files are not counted as zero-byte successes"* (`docs/manual-testing.md`). The Rust edition breaks that promise for this one class.

Fix: `for entry in entries { let entry = match entry { Ok(e) => e, Err(_) => { result.issue_count += 1; continue; } }; ... }`.

### F5 — Low · Rust records keyword hits before it decides the entry is a link

In `rust/src/scan.rs` the keyword block runs first, then `let ft = md.file_type();` dispatches on symlink/dir/file. So a symlink named `backup_old.zip` with keyword `backup`:

- increments `keywordFileHits["backup"]`, and
- increments `issue_count`, and
- is excluded from `fileCount`/`logicalBytes`.

The same entry is simultaneously a "hit" and an "issue", and the hit is attributed to *files* even for a symlinked folder (because `md.is_dir()` on symlink metadata is false). Fix: move the keyword block after the `file_type()` dispatch so only counted entries produce hits.

### F6 — Low · Rust/PS accounting divergences beyond the documented ones

The `rust/` README documents the missing UI/cancellation/allocation scope. These additional divergences are **not** documented, and users comparing summaries across editions will hit them:

| Aspect | PowerShell edition | Rust edition |
| --- | --- | --- |
| Age buckets | `<30d` / `30d–1y` / `1y–3y` / `>3y` / `Unknown` (30/365/1095-day ticks), with future-timestamp tolerance | Single `bytesOlderThanOneYear` at a hard-coded 365-day year; no `Unknown` bucket |
| Reparse points | `ReparseSkipped` when a link target exists; `NonLinkReparse` (Data Dedup volumes, Cloud Files placeholders) counted with `Length` and flagged | Every symlink → `issue_count`; no non-link-reparse concept |
| Extension keys | `Get-SapwoodFileExtensionKey`: dotless and `.gitignore`-style names → `none`; over-length or control-character extensions → `other`; full rollup retained | `Path::extension()` on the lowercased name: a name ending in `.` yields an empty-string key `""` instead of `none`; no length/control-char normalisation; output truncated to top 20 by bytes |
| Issue categories | 8 named categories (AccessDenied, NotFoundDuringScan, EnumerationFailed, MetadataFailed, ReparseSkipped, AllocationUnavailable, PathUnsupported, ResourceLimit) | One undifferentiated `issueCount` |
| Guardrails | `MaxFileRecords=2000000`, `MaxWorkingSetMiB=1536`, cancellation token, UNC validation, long-path policy hint | None |

Fix: add a "Differences from the PowerShell edition" table to `rust/README.md`. These are all acceptable for a v0.1.0 headless core — the problem is that the doc currently invites a parity assumption.

### F7 — Low · Single-file scale is the dominant maintainability risk

`Sapwood.ps1`: 20,768 lines, 727,334 bytes, 447 `function` definitions, 121 distinct `$script:` state variables, longest line 270 chars. No `class` definitions, no companion module, no config file.

This is a **deliberate** constraint — `tests/Compliance.Static.Tests.ps1` forbids `Import-Module` and `Add-Type -TypeDefinition`, which is what makes the script WDAC/AppLocker-friendly and single-file deployable (`docs/signing.md`). The section banners (requirements/preflight → constants → scan-worker scriptblock → aggregation → queues/cancellation → WPF XAML → UI construction → …) are disciplined and the function reference is complete.

Still, the practical costs are real: no compile-time checking, any change requires whole-file context, parallel work streams will conflict constantly, and reviewers cannot diff a subsystem in isolation.

Mitigations that preserve the single-file contract:
- Add PSScriptAnalyzer to CI (F1) as the closest thing to a linter/compile step.
- Consider a *build* arrangement: keep section sources as separate checked-in files, concatenate into the shipped `Sapwood.ps1`, and have a test assert the artifact equals the concatenation. Deployment stays one file; authoring and diffing get scoped.

### F8 — Low · A tracked golden fixture is rewritten by its own generator

`tests/fixtures/large-tree/expected-logical.json` is **tracked** (committed values: `logicalTotal 12599823`, `fileCount 100000`, `filesPerDirectory 500`), while `tests/fixtures/large-tree/tree/` is gitignored. `Generate-LargeTree.ps1` line 73 does `Set-Content -LiteralPath $manifestPath` — it overwrites the tracked manifest on every run.

Run the generator with non-default parameters (`-FileCount 200000`, which its own `ValidateRange` permits up to 2,000,000) and you have silently mutated a committed golden value: the working tree goes dirty, and `M1.Scanner.Tests.ps1`, `RepeatScan.Memory.Tests.ps1`, `FixtureManifest.Tests.ps1` and `Invoke-PerformanceBenchmark.ps1` now compare against a manifest that no longer describes the documented default fixture.

Fix: write the manifest inside the ignored `tree/` directory, or have the generator refuse to overwrite a tracked manifest unless the parameters match the committed defaults.

### F9 — Info · 21 empty `catch {}` blocks

All are confined to best-effort cleanup — `$Timer.Stop()`, `$Window.Close()`, `$session.PowerShell.Dispose()`, `FullName` access on a vanishing entry — plus one diagnostics-collection path (~line 5735). For shutdown code this is idiomatic and correct: a failure to dispose must not mask the original error.

The one worth a second look is the diagnostics path: if a section fails to build, the dump simply omits it and the operator cannot tell "no data" from "data collection failed". Consider emitting a `section unavailable` marker there.

**Resolved in §23 — and this finding is wrong twice.** The count is 23, not 21 (a `catch\s*\{\s*\}` regex misses blocks holding only a comment, and two already had one). And the diagnostics concern is misplaced: every diagnostics function in the script — `New-SapwoodDiagnosticsDumpText`, `Write-SapwoodDiagnosticsDumpToPath`, `Get-SapwoodUiRuntimeDiagnosticsSnapshot`, `Get-SapwoodMemoryDiagnosticsLines`, `Get-SapwoodScanResultQueueDiagnosticsLines` — contains **zero** empty catches. The site near line 5735 that this finding read as a diagnostics path is `Get-SapwoodHelpAboutText`, building the Help → About dialog, where the "Runtime (this session)" section is optional by construction.

### F10 — Info · One missing pytest bridge and a task-number collision

`docs/technical/issues-view.md` references `tests/test_task31_issues_view.py` (hedged with "when present in the repo"); the file does not exist, though its Pester sibling `tests/IssuesView.Tests.ps1` does. Meanwhile `tests/test_phase2_31_datagrid_sort.py` occupies "31" in the other numbering scheme. Not a broken link by the repo's own rules (0 broken Markdown links repo-wide), but the bridge is either unwritten or was renamed without updating the doc.

---

## 4. Security review

This is the strongest part of the repository. The posture is not merely documented — it is **machine-enforced** by `tests/Compliance.Static.Tests.ps1`, which scans the production script text for forbidden patterns (`Add-Type -TypeDefinition`, `Invoke-WebRequest`, `Start-Process`, `Import-Module`, `NativeLibrary`), asserts every `Add-Type` invocation uses `-AssemblyName`, and asserts that the only assembly literals in the file are the four preflight WPF assemblies (`PresentationFramework`, `PresentationCore`, `WindowsBase`, `System.Xaml`).

Independent verification during this audit:

| Check | Result |
| --- | --- |
| `Invoke-Expression`, `Invoke-RestMethod`, `DownloadString`, `FromBase64String` | **absent** |
| Destructive filesystem cmdlets (`Remove-Item`, `Set-Content`, `Clear-Content`, `New-Item`, `Move-Item`, `Copy-Item`) in `Sapwood.ps1` | **0 occurrences** — remarkable for a disk-space tool that operators will want to act on |
| `Stop-Process` / process kill | **absent** |
| Network egress of any kind | **absent** |
| Credentials, secrets, tokens, private keys | **none** (the only "token" hits are `CancellationToken`; "password" appears only in docs saying the product does *not* ask for one) |
| Registry access | 2 sites, both read-only `HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem` reads for the long-path policy hint |
| `Add-Type` usage | one site, `-AssemblyName` only (line ~134) |
| Preflight | Requires PowerShell ≥ 7.4 and FullLanguage mode; exits 1 otherwise |
| `.gitignore` | Covers `.env`, `.env.*`, `*.pfx`, `*.pem` |

**Process launch is injection-safe.** The only external process is Explorer, for "show in folder". `New-SapwoodExplorerProcessStartInfo` sets `FileName = 'explorer.exe'`, `UseShellExecute = $false`, and populates `ArgumentList` — no shell, no string interpolation of the path into a command line, so a hostile file name cannot inject arguments. There is also a considered `>MAX_PATH` fallback to the parent folder with an explicit user notice, and a trailing-whitespace normalisation path.

**Rust crate:** `Cargo.lock` contains exactly one package (zero dependencies), no `unsafe`, no `unwrap()`/`expect()` outside `#[cfg(test)]` (the single production-site call is `unwrap_or_default()` on a duration). The hand-rolled `json::escape` correctly covers `"`, `\`, `\n`, `\r`, `\t` and all control characters `< 0x20`, which is sufficient for the fields emitted.

Residual risk is the usual one for this category of tool and is properly disclosed: the scan runs with the operator's own privileges, UNC paths use existing Windows authentication, and hard-linked content is counted once per path (`README.md:148`, `docs/prd.md:103` — explicitly *not* unique physical consumption).

---

## 5. Correctness observations (PowerShell edition)

No defects found in the areas reviewed statically. Several designs are worth calling out as *correct and deliberate*:

- **Per-entry error isolation.** The scan loop wraps `Name`/`Attributes`/`Length`/`LastWriteTimeUtc` access in `try/catch`, maps failures through `Get-SapwoodEnumerationFailureCategory`, upgrades `EnumerationFailed` → `MetadataFailed` where appropriate, and — importantly — re-reads `$entry.FullName` inside a nested `try` because it can itself throw for entries that vanish mid-read. The `continue` keeps one bad entry from poisoning a multi-hour scan.
- **Canonical reparse policy.** Link/non-link behaviour is funnelled through `Process-ReparseMetadata` so the semantics are defined in exactly one place rather than scattered across call sites.
- **Bounded resources.** A blocking collection with entry *and* byte budgets, `SpaceAvailable` signalling on both produce and consume sides, and cancellation-token rechecks while waiting — the right shape for a UI thread fed by one MTA worker.
- **Honest accounting.** Logical size only; allocated size is `Unavailable` with a written feasibility rationale (`docs/allocation-feasibility.md`); compressed/sparse exposed as flags and counts, explicitly *not* as an allocation estimate.
- **Extension key edge cases handled.** Dotless names, leading-dot names (`.gitignore` → `none`), trailing dots, over-length keys and control characters all resolve deterministically.

The folder-count convention also matches across editions: PowerShell subtracts the root from the raw folder-name count (`$folderCount = $rawFolderCount - 1`), and Rust only counts discovered descendants.

---

## 6. Documentation

- 81 files in `docs/technical/`, plus PRDs (v1 and Phase 2), usage guide, manual-testing guide, signing guide, allocation-feasibility study, validation-report template.
- `docs/function-reference.md` covers **all 447** functions: 0 missing, 0 extra, 0 duplicates.
  **Correction (found during remediation, see F13):** the coverage is exact as a *set*, but the doc's claim that rows follow "script order" is not accurate — the Event handlers group merges two script sections and orders its 238 rows by feature cluster. The claim has been corrected in the three places it appeared; the structure itself was left alone because it is what ties each row to the technical notes that specify it.
- **0 broken internal Markdown links** across every `.md` in the repo.
- `docs/index.md` follows its own map-only rule.
- Limitations are stated up front rather than discovered by users — hard links, reparse points, allocated size, snapshot semantics, and an explicit "do not file these as missing features" list in `docs/manual-testing.md:313`.

This is better documentation discipline than most production repositories. The only gap found is F10, and the only drift risk is that all of it is maintained by hand with no CI check (F1).

---

## 7. Recommended actions, in order

| # | Action | Status |
| --- | --- | --- |
| 1 | **Add CI** (F1) — Windows job for Pester + pytest + PSScriptAnalyzer, Linux job for `cargo test`/`clippy`/`fmt`, plus a doc-integrity job | **Done** — §9 |
| 2 | **Fix `rust/src/main.rs` root-symlink handling** (F3) so the binary honours its own README | **Done** — §9 |
| 3 | **Stop dropping `ReadDir` iteration errors in `rust/src/scan.rs`** (F4) | **Done** — §9 |
| 4 | **Move keyword matching after link dispatch in Rust** (F5) | **Done** — §9 |
| 5 | **Document the Rust↔PS accounting differences** (F6) in `rust/README.md` | **Done** — §9 |
| 6 | **Make `Generate-LargeTree.ps1` stop overwriting the tracked golden manifest** (F8) | **Done** — §9 |
| 7 | **Reconcile `docs/technical/issues-view.md` with the actual pytest bridge name** (F10) | Open — outside the F1–F8 request |
| 8 | Evaluate the section-sources → concatenated-artifact build described in F7 | **Evaluated, deferred** — `docs/technical/single-file-maintainability.md` |

Implementation order was deliberately **not** this list's order: code fixes first (F4, F5, F3), then the docs that describe them (F6), then the fixture guard (F8), then tooling (F7), then CI last (F1) — because the workflow has to reference files that already exist, and its steps encode decisions made by the earlier fixes.

---

## 8. Reproducing this audit's checks

```bash
# Static layer (runs anywhere; 141 pass, 100 skip without pwsh)
pip install pytest && python3 -m pytest -q

# Behavioural layer (Windows only)
Invoke-Pester -Path .\tests            # 85 suites
cd rust; cargo test; cargo clippy -- -D warnings; cargo fmt --check

# Hygiene checks used in §2/§4
grep -nE 'Invoke-Expression|Invoke-WebRequest|Invoke-RestMethod|Start-Process|Remove-Item|Set-Content|Add-Type' Sapwood.ps1
#   expected output: exactly one line, 134: Add-Type -AssemblyName $assemblyName -ErrorAction Stop
grep -c '^function ' Sapwood.ps1        # 447
wc -l -c Sapwood.ps1                    # 20768 lines, 727334 bytes
git ls-files | wc -l                    # 308
grep -c '^name = ' rust/Cargo.lock      # 1  (zero dependencies)
grep -c unsafe rust/src/*.rs            # 0 in all three files
git ls-remote --tags origin             # ps-v1.0.0, rust-v0.1.0
```

Note: `git ls-remote --tags origin` confirms `ps-v1.0.0` and `rust-v0.1.0` exist upstream, matching the README. A fresh local clone without `--tags` will not show them — that is a fetch artefact, not a repository defect.

---

## 9. Remediation log (F1–F8)

Implemented on this branch in the order given in §7. Verified in this sandbox where a toolchain existed; where it did not, the verification is deferred to the CI that F1 adds, and that is called out per item.

### F4 — Rust drops `ReadDir` iteration errors

`rust/src/scan.rs`: `for entry in entries.flatten()` became an explicit `match` on each `io::Result<DirEntry>`, incrementing `issue_count` on `Err`. All three error classes are now accounted for (`read_dir`, per-entry read, `metadata`), and the comment at the loop records why. Added the invariant to `tools/check_repo.py`'s sibling suite `tests/test_task52_rust_entry_errors.py`.

*Not verified by execution* — no `cargo` in the sandbox. `tests/test_task51_rust_link_root.py::test_cargo_test_passes` runs `cargo test --locked` and skips locally; the CI `rust` job runs it on Linux and Windows.

### F5 — Rust records keyword hits before the link decision

`rust/src/scan.rs`: matching moved into a named helper `count_keyword_hits(name, keywords, hits)`, called from inside the folder branch and the file branch — after the link check and after `file_type()` dispatch. A skipped link can no longer produce a hit, and a symlinked folder can no longer be filed as a file hit (the old code chose the bucket with `md.is_dir()` on link metadata). Two new `#[cfg(test)]` cases: `skipped_links_never_produce_keyword_hits`, `keyword_hits_still_land_in_the_right_bucket`.

### F3 — Rust scans a link root instead of rejecting it

Two layers, because `scan()` is a public API that a future GUI will call directly:

- `rust/src/main.rs`: new `classify_root(&Path) -> Result<(), String>` inspects the root with `fs::symlink_metadata` and rejects a missing root, a link, or a file with an operator-facing reason. The `if !root.is_dir()` gate is gone. The reason is emitted on stderr and in the summary JSON as a new `failureReason` field (`null` on success), with `state: FailedBeforeStart` and exit `1` as before.
- `rust/src/scan.rs`: new `pub fn is_link(&fs::Metadata)`, and `scan()` refuses a link root before traversal (`issue_count += 1`, no totals). On Windows `is_link` also treats **directory** reparse points — junctions, mount points — as links, which `FileType::is_symlink()` alone misses. **File** reparse points are deliberately excluded: those are Data Deduplication and Cloud Files placeholders whose `len()` is the real logical size, and the PowerShell edition counts them as `NonLinkReparse`. A blanket reparse check would have made the Rust edition *skip* deduplicated files — worse than the bug being fixed.
- Tests: `link_root_is_rejected_instead_of_followed` (main), `link_root_is_not_traversed` (scan).

While implementing this I also corrected a claim in my own §1 exploration notes: `DirEntry::metadata` does **not** traverse symlinks (unlike `fs::metadata`), so the pre-existing `ft.is_symlink()` entry check was already correct. Only the *root* gate was wrong.

### F6 — Rust/PS divergences undocumented

`rust/README.md`: added a **Differences from the PowerShell edition** table (age buckets, reparse policy, extension-key normalisation, issue reporting, guardrails, snapshot format, UNC/long paths, allocated size), a **Link handling** section, the `failureReason` row, an explicit "not output-compatible — do not diff a Rust summary against a `.fsnap`" warning, and a paragraph on what the two editions *do* share. The Test section now says which tests are `#[cfg(unix)]` and why.

### F8 — generator overwrites the tracked golden manifest

`tests/fixtures/Generate-LargeTree.ps1`: added `-Force` and a guard that throws when the resolved `-OutputDirectory` is the canonical `large-tree/` directory *and* the parameters differ from the committed defaults (`100000` / `500`, read from the same constants the manifest records). The guard runs **before** the destructive `Remove-Item`/`New-Item`/`Set-Content` work, so a refused call changes nothing on disk. Paths are compared with `GetFullPath` + `OrdinalIgnoreCase`, and `-OutputDirectory` gained `[ValidateNotNullOrEmpty()]`.

New suite `tests/LargeTreeGuard.Tests.ps1` (7 cases: both parameter deviations, an explicit canonical path with a trailing separator, manifest bytes unchanged via `Get-FileHash`, nothing created, scratch directories still work, `-Force` and the committed defaults present). `tests/test_task56_large_tree_guard.py` mirrors the static invariants and bridges to Pester. `.gitignore` gained `tests/fixtures/large-tree-*scratch*/` (the suites' scratch output, which previously lingered after an interrupted run) and `testResults/` (CI reports).

Existing callers are unaffected: `FixtureManifest.Tests.ps1` and `M1.Scanner.Tests.ps1` already pass a scratch `-OutputDirectory`.

*Not verified by execution* — no `pwsh`. The CI Windows job parses every `.ps1` with `Parser::ParseFile` before running Pester, so a syntax error in the new suite surfaces as such rather than as a confusing discovery failure.

### F7 — single-file scale

Mitigations, in place of the restructuring (which was evaluated and deferred):

- `.config/PSScriptAnalyzerSettings.psd1` — excludes exactly four rules, each with the reason recorded (`PSAvoidUsingEmptyCatchBlock` for the 21 deliberate cleanup catches, `PSUseShouldProcessForStateChangingFunctions` for a read-only product, `PSUseApprovedVerbs` and `PSUseSingularNouns` for internal helpers). No `IncludeRules`, so every other default rule still runs.
- `tools/check_repo.py` — 72 structural checks that need no PowerShell: hygiene metrics, the forbidden-pattern and destructive-cmdlet contract, the assembly allowlist, encoding policy, golden-CSV encoding, fixture byte totals, the generator guard's shape, Markdown link integrity, `docs/index.md` coverage, and function-reference completeness/grouping. Runs in about a second.
- `docs/technical/single-file-maintainability.md` — why one file, the measured shape, the gate table that substitutes for a compiler, the honest cost, the concatenation-build evaluation with four concrete revisit triggers, and six editing rules. Mapped in `docs/index.md`.
- `.gitattributes` — see F12.

Deferred: the section-sources → concatenated-artifact build. Rationale and triggers are in the new doc; the benefit is concentrated in multi-contributor editing and the repository has one contributor.

### F1 — CI

`.github/workflows/ci.yml`, three jobs:

| Job | Runner | Gates |
| --- | --- | --- |
| `repo-integrity` | ubuntu | `tools/check_repo.py --verbose`, pytest structural layer, JUnit artifact |
| `windows` | windows | `Parser::ParseFile` over every `.ps1`, full `Invoke-Pester` (JUnit artifact, throws on any failure), pytest bridges against `pwsh`, PSScriptAnalyzer at Error severity (`-EnableExit`), full analyzer report as an artifact |
| `rust` | ubuntu **and** windows | `cargo test --locked`, `cargo build --release --locked`, plus `fmt --check` and `clippy` |

`permissions: contents: read`, a concurrency group that cancels superseded runs, `if: always()` on report uploads, and timeouts per job. The Rust job runs on Windows specifically so the `#[cfg(windows)]` reparse branch in `is_link` is *compiled* — a Linux-only job would never type-check it.

Two deliberate non-blocking steps, both commented in the workflow and tracked here: `cargo fmt --check` and `cargo clippy -- -D warnings` are `continue-on-error` because the pre-existing source is not rustfmt-clean (e.g. the long `format!` line in `summary_json`) and I cannot run either tool in this sandbox to establish the baseline. Same reasoning for the analyzer's full report. **Promote all three to blocking once their first CI run shows the baseline**, otherwise they silently rot.

`requirements-dev.txt` (pytest, PyYAML) makes the Python test layer's dependencies explicit; previously `tests/test_task50_ci_workflow.py` would have needed an undeclared import.

*Not verified by execution* — no GitHub runner here. The workflow's YAML was parsed and structurally validated (jobs, steps, triggers, permissions, matrix, PowerShell line continuations) with PyYAML, and `tests/test_task50_ci_workflow.py` locks its shape. The first push is the real test.

### Verification summary for §9

```
python tools/check_repo.py     # 72 checks passed, 0 failed
python -m pytest -q            # 194 passed, 103 skipped  (was 141 passed, 100 skipped)
```

53 new tests across 9 new files (`tests/test_task50_*` … `tests/test_task58_*`) plus one new Pester suite. The 3 additional skips are the pwsh/cargo bridges, which run in CI.

---

## 10. New findings, discovered during remediation

Three defects that the original audit missed. All three are fixed; all three are the kind of thing that only no-CI repositories accumulate.

### F11 — High · The golden CSV fixture could never match its writer

`tests/CsvExportIntegration.Tests.ps1` compares `[System.IO.File]::ReadAllBytes` of a live export against `tests/fixtures/csv-export-integration.golden.csv`, byte for byte, including `.Count`. But:

- `Write-CsvFile` emits **UTF-8 with BOM** (`[System.Text.UTF8Encoding]::new($true)`) and **CRLF** — asserted by `tests/CsvFormat.Tests.ps1:57` (`$bytes[0..2] | Should Be @(0xEF, 0xBB, 0xBF)`) and documented in `docs/technical/csv-export-format.md`.
- The committed golden fixture was **616 bytes, no BOM, 11 LF, zero CRLF**.

So the export (630 bytes with BOM+CRLF) could never equal the fixture. This is a guaranteed suite failure that was invisible from Linux — its pytest bridge skips without `pwsh`, and there was no CI to run it on Windows. It is direct evidence for F1's severity: a v1.0.0-tagged release with a test that cannot pass.

**Fixed:** the fixture is now the writer's contract — BOM + CRLF, content bytes otherwise untouched (616 → 630). `tests/test_task57_csv_golden_encoding.py` pins fixture and writer together (BOM present, no bare LF, `Write-CsvFile` still uses `UTF8Encoding($true)` and `` `r`n ``, `.gitattributes` exemption present) and runs on Linux.

**Residual:** the *encoding* fix is deterministic and verified against the writer contract. Whether the fixture's *content* is also current can only be confirmed by a Windows Pester run — CI will answer that on its first execution.

### F12 — Medium · Fixture byte totals were one `core.autocrlf` away from failing on Windows

The committed fixtures are byte-size sensitive: `tests/FixtureManifest.Tests.ps1` asserts `logicalTotal` equals exact on-disk totals (`standard-tree` 397, `hidden-system` 118, `reparse-cases` 205 — all verified to match in this sandbox). `standard-tree/tree/a.txt` contains an LF line break. On a fresh Windows clone with git's default `core.autocrlf=true`, that file checks out one byte longer, the tree total becomes 398, and the manifest assertions fail on a correct product. Nothing in the repository declared a line-ending policy.

**Fixed:** added `.gitattributes` — `* text=auto eol=lf`, `*.png`/`*.jpg`/`*.ico` binary, and `tests/fixtures/csv-export-integration.golden.csv -text` so the byte-compared fixture (F11) is never normalised. Verified: every tracked text file was already LF without a BOM, so the policy documents reality rather than changing it (`git add --renormalize .` produced no unexpected modifications). `tools/check_repo.py` now fails if any tracked text file gains CRLF or a BOM, and if the golden CSV loses either.

This also protects `Sapwood.ps1` itself: a CRLF flip on a 20,768-line file produces a whole-file diff that hides real changes and invalidates an Authenticode signature, which covers exact bytes.

### F13 — Low · `docs/function-reference.md` overclaimed its ordering

The doc, `docs/index.md` and `README.md` all stated the reference lists every function "in script order". Coverage is exact as a set (447/447, no duplicates), but 11 order breaks exist, all inside the Event handlers group: it merges two script sections (its own plus *keyword search and discovery*, 102 rows, whose functions are Find/Keywords tab handlers) and orders 238 rows into seven `####` feature clusters, each under the technical notes that specify it.

The structure is right and the sentence was wrong. Flattening it into strict script order would have detached rows from their spec links, so **the claim was corrected, not the content** — in `docs/function-reference.md`, `docs/index.md` and `README.md`. `tools/check_repo.py` now locks the invariants that do hold: every function documented exactly once, every row under the group for its script section (with the merge encoded in `REFERENCE_GROUP_SECTIONS`), script order inside every group except Event handlers, and groups themselves in script order. `tests/test_task58_function_reference_claims.py` asserts the corrected wording and that the subsection structure survives.

---

## 11. What remains unverified in this sandbox

Stated plainly, because it bounds how much confidence §9 deserves:

| Not run here | Why | What covers it |
| --- | --- | --- |
| 85 Pester suites (now 86) | no `pwsh`; the product is Windows/WPF | CI `windows` job |
| `cargo test`, `clippy`, `fmt` | no Rust toolchain; release assets are on a host outside this sandbox's allowlist | CI `rust` job (Linux + Windows) |
| PSScriptAnalyzer | no `pwsh`, module not installable offline | CI `windows` job |
| The workflow itself | no GitHub runner | first push; `tests/test_task50_ci_workflow.py` locks its shape |
| New PowerShell syntax | no parser available | CI `Parser::ParseFile` step, which runs *before* Pester |

The new Rust and PowerShell code was hand-reviewed and checked for balance and type consistency, and every Python-verifiable invariant was executed. The first CI run is the real gate; expect to promote the three report-only steps (fmt, clippy, analyzer report) to blocking once it shows their baselines.

---

## 12. First CI run (PR #3) — what it proved and what it exposed

The workflow's first execution is the first time this repository's test claims were checked by a machine. Results:

| Job | Result | What it established |
| --- | --- | --- |
| `Rust edition (ubuntu-latest)` | **pass** (8s) | F3/F4/F5 compile and the new tests pass |
| `Rust edition (windows-latest)` | **pass** (36s) | The `#[cfg(windows)]` reparse branch in `is_link` compiles and the non-unix tests pass |
| `PowerShell, Pester and WPF (Windows)` | **fail** at step 7 of 12 | Steps 1–6 passed, including `Parser::ParseFile` over every `.ps1` — so the new `tests/LargeTreeGuard.Tests.ps1` and the modified `Generate-LargeTree.ps1` are syntactically valid. The failures are in **pre-existing** Pester suites (`AgeBucketing`, `AgeDisplay`, `AgeSubtreeBytes`, `CompactModelAgeLists`, `CopySummary`, …) |
| `Repository integrity (Linux)` | **fail** | `tools/check_repo.py` passed; the job's pytest step ran the pwsh bridges on Linux, where the product cannot work |

Two findings about the CI design itself, both now fixed:

1. **pytest cannot run on the Linux job.** Ubuntu runners have `pwsh` — and Pester — but no WPF assemblies and no Windows desktop. The 86 bridges detect `pwsh`, decide not to skip, and then fail on Windows-only behaviour. The bridge skip condition ("is `pwsh` present?") is too weak for a Linux runner that has `pwsh`. The Linux job now runs only `tools/check_repo.py`; the Windows job runs the full pytest suite. Recorded in `tests/test_task50_ci_workflow.py::test_linux_job_does_not_run_the_pwsh_bridges`.
2. **A red run was undiagnosable from outside the Actions UI.** GitHub's log-derived annotations carry Pester's `[-] test name 350ms` lines — names, no messages — and stop at ten. New `tools/report_failures.py` reads the JUnit reports that Pester and pytest already write and emits one `::error title=suite :: test::message` annotation per failing *suite*, so the ten-slot budget carries ten distinct suites with their messages. Pester now runs at `Output.Verbosity = 'None'` and reports through `testResults/pester.xml`. Covered by `tests/test_task59_failure_annotations.py` (9 cases, all runnable without PowerShell).

Also added: a **host capability probe** published as an annotation (PowerShell version, apartment state, language mode, OS, culture, time zone, and whether each of the four WPF assemblies loads). Age-bucket, "last activity in local time" and percent-formatting suites are exactly the ones that break under a runner's UTC time zone and invariant culture, so those facts are the first thing to compare. And a single arbiter step now fails the job when any of the three `continue-on-error` gates failed, so reporting cannot mask a red gate.

**Open:** why the pre-existing Windows Pester suites fail is not yet known — the first run predates the annotation channel. Candidates, in rough order of likelihood: time zone (runner is UTC; the failing suites are the age and local-time-formatting ones), culture-sensitive number formatting, Pester version differences against the suites' legacy `Should Be` syntax, or a fixture that needs an interactive desktop. The next run's annotations will say which.

**Not a regression from this branch:** the failing suites are all pre-existing, and `Sapwood.ps1` is unmodified here. This is precisely the F1 situation — the suites had never been run by a machine — made visible.

---

## 13. Second CI run — root cause: F14 (Pester 6) and F15 (skip condition)

Run `47563074894` was the first run whose failures were readable. Three of four jobs passed outright: `Repository integrity (Linux)` **success**, both Rust jobs **success**. The Windows job reached step 15 and failed there — the arbiter — with every gate having run and reported. The annotation channel did its job, and what it said was not what section 12 guessed.

The host probe ruled out the leading hypothesis immediately:

```
PowerShell 7.6.10 | Apartment STA | LanguageMode FullLanguage | OS 10.0.26100.0
Culture en-US | TimeZone UTC | WPF PresentationFramework loaded | WPF
PresentationCore loaded | WPF WindowsBase loaded | WPF System.Xaml loaded
```

STA, FullLanguage and all four WPF assemblies load, so the environment supports the product. Culture is `en-US` and the time zone is UTC, neither of which turned out to matter. What mattered was one line the probe also printed: **Pester 6.3.0** — reported *before* the install step, meaning `windows-latest` ships it pre-installed.

### F14 (High) — the Pester major in use rejects every suite, and the documented install command installs it

Two facts, both verified in this repository:

- All **86** `tests/*.Tests.ps1` files use the dash-less legacy form (`Should Be`, `Should Not`, `Should Match`, …): **1,653** assertions, and **0** uses of the dashed `Should -Be` form. Pester 5 accepts both; Pester 6 removed the legacy form.
- The suites were actually running under **Pester 6.3.0**, which fails them with: `RuntimeException: Legacy Should syntax (without dashes) is not supported. Use 'Should -Be' instead of 'Should Be'.`

Pester 6 also broke them a second way. Its stricter discovery/run scoping means functions dot-sourced at the top of a test file are not visible inside `It` blocks, which produced a wall of `CommandNotFoundException: The term 'New-SapwoodCompactModel' is not recognized…` against functions that are genuinely defined in `Sapwood.ps1` (and, for the fixture helpers, in `tests/fixtures/Common-*.ps1` or the suite itself). Those errors looked like missing production code and were not.

How CI ended up on Pester 6 in *both* runs:

| Run | Install command | Result |
| --- | --- | --- |
| 1 | `Install-Module -Name Pester -MinimumVersion 5.0.0 -RequiredVersion 5.7.1 … -ErrorAction SilentlyContinue` | `-MinimumVersion` and `-RequiredVersion` are mutually exclusive, so the command errored and `SilentlyContinue` hid it. The fallback guard then tested `Get-Module -ListAvailable -Name Pester \| Where-Object Version -ge 5.0.0`, which the pre-installed **6.3.0 satisfies** — so nothing was installed and 6.3.0 ran the suites. |
| 2 | `Install-Module -Name Pester -MinimumVersion 5.0.0 …` | Installs the newest major: **6.3.0**. |

The operator-facing documentation had the same defect: `docs/manual-testing.md` told readers to run `Install-Module Pester -MinimumVersion 5 -Scope CurrentUser`, which resolves to Pester 6 and fails all 86 suites. So this was not only a CI bug — following the repository's own setup instructions produced a broken test environment.

Fixed by pinning the major everywhere it matters, and by asserting the pin at run time:

- CI installs with `-MinimumVersion 5.0.0 -MaximumVersion 5.99.99` and imports with the same range. A separate step asserts `(Get-Module -ListAvailable Pester | Sort Version -Descending | Select -First 1).Version.Major -eq 5`, publishes the resolved version as an annotation, and fails the job with an explanation if it is not — autoloading otherwise silently picks 6.3.0 out from under the suites.
- All **85** pytest bridges spawn their own `pwsh -NoProfile -Command`, so a workflow-level `Import-Module` cannot reach them; each one's command string now begins with the same pinned import. `-ErrorAction Stop` makes a missing Pester 5 a clear error instead of a fallback to 6.
- `docs/manual-testing.md`, `README.md` and `tests/README.md` now give the pinned command and state why.

Two gates keep this from regressing silently: `test_the_suites_are_written_in_pester_5_syntax` (fails when the suites migrate to dashed `Should`, which is when the pin may be lifted) and `test_every_pwsh_bridge_pins_the_pester_major_it_needs` (fails if any bridge loses its pin, or imports after invoking).

*Not verified by execution:* no Pester run happened locally — `pwsh` is absent in this sandbox. The Pester 5.x behaviour is inferred from Pester 6's own error text naming the removed syntax, from the count of legacy assertions, and from the fact that these suites were written and passed under Pester 5 before CI existed. The next CI run is the first real evidence.

Migrating all 1,653 assertions to `Should -Be` would make the suites work under both majors, but that is a separate, mechanical change across 86 files and is not part of this audit's scope. It is recorded here as the eventual way to retire the pin.

### F15 (Medium) — "is pwsh present?" is not "can this host run the product?"

Every bridge skipped on `_resolve_powershell()`, which probes only for a `pwsh` binary at version 7.4+. GitHub's ubuntu runners have `pwsh`, so on the Linux job the bridges declined to skip, ran, and failed on the missing WPF assemblies and Windows desktop — reporting 10+ failures for an environment the product explicitly does not support. `Sapwood.ps1` itself gets this right: `Invoke-SapwoodPreflight` demands PowerShell 7.4+ *and* FullLanguage and exits 1 otherwise.

Fixed structurally: pytest no longer runs on the Linux job at all, which now runs only `tools/check_repo.py`. The Windows job runs the full pytest suite. `test_linux_job_does_not_run_the_pwsh_bridges` pins that split, and the reason is documented in the workflow, `README.md`, `tests/README.md` and `docs/manual-testing.md`.

*Still open:* the bridges' own skip condition remains `pwsh`-presence-only, so a developer running `python -m pytest` on Linux still gets failures rather than skips. The correct fix is to probe the same capabilities the product requires — Windows, FullLanguage, and that the WPF assemblies load — and skip otherwise. That touches 85 duplicated copies of `_resolve_powershell`, which should first be collapsed into one shared helper in a `tests/conftest.py`. Deferred deliberately: it does not affect CI now, and doing it as part of a diagnostics change would have mixed two concerns in one diff.

### What the second run established

- The Rust fixes (F3, F4, F5) pass on Linux **and** Windows, so the `#[cfg(windows)]` reparse branch in `scan::is_link` compiles and its tests pass on the platform it exists for.
- `Parser::ParseFile` over every `.ps1` passes on Windows, including the new `tests/LargeTreeGuard.Tests.ps1` and the modified `tests/fixtures/Generate-LargeTree.ps1` (F8).
- `tools/check_repo.py` passes on Linux (72 checks) and PSScriptAnalyzer reports 0 Error-severity findings against `Sapwood.ps1`.
- The PSScriptAnalyzer full report has a **443-finding** non-blocking baseline: 198 `PSUseOutputTypeCorrectly`, 125 `PSAvoidAssignmentToAutomaticVariable`, 117 `PSReviewUnusedParameter`, 2 `PSUseDeclaredVarsMoreThanAssignments`, 1 `PSUseBOMForUnicodeEncodedFile`. Worth a follow-up; `PSAvoidAssignmentToAutomaticVariable` at 125 occurrences is the one to look at first, since assigning to an automatic variable is a real bug class rather than a style preference.
- No suite in this repository has ever been observed passing on a machine, including now. F14 means the first green Pester run is still ahead.

---

## 14. F16 (High) — no Pester version runs these suites: they are written for Pester 4 semantics

Run `47564629831` pinned Pester 5.x as section 13 described. The legacy-syntax errors disappeared, which confirmed the F14 diagnosis about Pester 6 — and left a second, larger defect visible underneath it. The Windows job still failed at the arbiter, with two error classes:

```
CommandNotFoundException: The term 'New-SapwoodCompactModel' is not recognized as a name of
  a cmdlet, function, script file, or executable program.
ParameterBindingValidationException: Cannot bind argument to parameter 'Path' because it is null.
  at <ScriptBlock>, D:\a\Sapwood\Sapwood\tests\EnumerateSliceStarts.Tests.ps1:12
```

Both are the same bug. `EnumerateSliceStarts.Tests.ps1` line 12 is `Join-Path $repoRoot 'Sapwood.ps1'`, inside a `BeforeAll`, and `$repoRoot` is assigned on line 1 at file level. `New-SapwoodCompactModel` is genuinely defined in `Sapwood.ps1`, which line 4 dot-sources at file level. Under Pester 5 and 6, file-level code runs during **Discovery** and is *not* re-executed for **Run**, so during Run the file-level variables are null and the dot-sourced functions are undefined. The suites were written for Pester 4, where file-level code runs once in the same scope as the tests.

**Section 13 attributed the `CommandNotFoundException` wall to Pester 6's "stricter discovery scoping". That was wrong** — it is not a Pester 6 change, it is the Pester 5 execution model, and it is the reason the suites fail under 5 as well. Only the dash-less-`Should` rejection is genuinely Pester 6.

Measured across all 86 `tests/*.Tests.ps1`:

| Convention | Suites | Effect under Pester 5/6 |
| --- | --- | --- |
| Dot-source a script at file level (`. (Join-Path …)`) | **79** | Production and fixture-helper functions undefined during Run |
| Define helper functions at file level | **58** | Those helpers undefined during Run |
| Assign file-level variables that blocks read | **86** | Those variables null during Run |
| Dash-less `Should Be` / `Should Not` / … | **86** (1,653 assertions) | Deprecated under Pester 5, **removed** under Pester 6 |

And the reverse test, which is what settles the intent question: **0** suites use any Pester-5-only construct — no `BeforeDiscovery`, no `New-PesterConfiguration`, no `$PesterPreference`, no `Set-ItResult`, no dashed `Should` — and only **6** use `BeforeAll` at all. `0` use `Mock` or `InModuleScope`. There is no evidence the suites were ever written against Pester 5.

The documentation claimed otherwise. `README.md` said "Pester 5 runs individual files", `docs/manual-testing.md` prescribed `-MinimumVersion 5` and used `Invoke-Pester -Output Detailed` (a Pester-5-only parameter), and `tests/README.md` described a three-layer suite that CI ran. None of that had ever been executed, which is exactly what F1 (no CI) allowed: the repository's stated test framework and its actual test code had drifted apart with nothing to catch it. Those claims are corrected in this commit, and the CI pin is now labelled provisional in the workflow itself.

### Three candidate fixes

| Option | Change | Risk | Consequence |
| --- | --- | --- | --- |
| **A. Pin Pester 4.x** | `-MinimumVersion 4.0.0 -MaximumVersion 4.99.99` in CI and in all 85 bridges; the Pester gate step rewritten to Pester 4 parameters (`-Show None -PassThru -OutputFormat JUnitXml -OutputFile`), because `New-PesterConfiguration`, `Output.Verbosity` and `FailedContainers` are Pester-5-only; docs changed from "Pester 5" to "Pester 4" | Low code churn, but Pester 4.10.1 dates from 2020 and its behaviour on PowerShell 7.6 is unverified here | Suites run as authored. Locks the project to an unmaintained framework, and `-Output Detailed` in the docs becomes wrong in the other direction |
| **B. Migrate the suites to Pester 5** | Wrap each file-level header (dot-sources, variables, helper functions) in a file-level `BeforeAll { … }`, and rewrite 1,653 assertions to dashed `Should -Be` | Mechanical and scriptable — `0` suites use `-ForEach` on a block and only `1` interpolates a variable into an `It` name, so nothing needs `BeforeDiscovery` — but it touches all 86 files and cannot be validated in this sandbox (no `pwsh`) | Matches the documented intent, stays on a maintained framework, and is the fix the Pester migration guide prescribes. Largest diff of the three |
| **C. Leave it red and documented** | Nothing further | None | CI stays red with accurate annotations; the repository keeps 86 suites that have never passed on a machine |

Recommendation: **B**, because A trades a broken suite for an unmaintained framework and the migration is mechanical — but B is the project owner's call, not an audit follow-up, since it rewrites every test file. Whichever is chosen, the two gates added in section 13 (`test_the_suites_use_legacy_dashless_should_syntax`, `test_every_pwsh_bridge_pins_the_pester_major_it_needs`) should be updated in the same commit so they encode the decision rather than the interim state.

*Not verified by execution:* everything in this section comes from CI annotations and static measurement. No Pester run of any version has happened in this sandbox, so the claim that Pester 4 would make the suites pass is inference from the execution-model difference, not observation.

### Net state of the CI work

Green and verified on machines: `Repository integrity (Linux)`, `Rust edition (ubuntu-latest)`, `Rust edition (windows-latest)`, `Parse every PowerShell file` over all 86 suites plus `Sapwood.ps1`, and `PSScriptAnalyzer` at Error severity (0 findings against `Sapwood.ps1`, with a 440-finding non-blocking baseline). Red for one reason only, F16, which predates this branch and which this branch is the first thing ever to detect. The Rust remediation (F3, F4, F5), the fixture guard (F8), the encoding fixes (F11, F12) and the integrity gate (72 checks) are all confirmed by execution; the Pester suites (F1's purpose) are not, and cannot be until F16 is decided.

---

## 15. F16 resolved: the pilot passed, and all 86 suites are migrated to Pester 5

### The pilot

Three suites were migrated first, one per failure mode, and CI ran them separately from the full suite so their verdict was unambiguous:

| Suite | What it proved | Result |
| --- | --- | --- |
| `Constants.Tests.ps1` | A file-level `BeforeAll` and an `It` block share one script scope, so dot-sourcing `Sapwood.ps1` inside `BeforeAll` still lands the product script's `$script:` variables where the tests read them | **9 passed, 0 failed** |
| `EnumerateSliceStarts.Tests.ps1` | File-level variables moved into `BeforeAll` are visible to a nested `Describe`-level `BeforeAll` that runs second — the exact case that produced `Cannot bind argument to parameter 'Path' because it is null` at line 12 | **3 passed, 0 failed** |
| `Aggregation.Tests.ps1` | Helper functions defined inside `BeforeAll`, over a 73-line header, are visible to `It` blocks | **5 passed, 0 failed** |

`3 of 3 migrated suites pass`. The same three suites also disappeared from the pytest bridge failures, which reach Pester through a different path — each bridge spawns its own `pwsh -NoProfile -Command` with its own pinned `Import-Module` — so the result was confirmed twice by two independent mechanisms.

The first of those was the load-bearing question. If dot-sourcing inside `BeforeAll` had *not* shared script scope with the `It` blocks, the product script's `$script:` constants would have been unreadable and no amount of migration would have worked; the project would have been forced onto Pester 4.

### The full migration

All 86 suites now open with a file-level `BeforeAll` holding what used to be the file-level header, and all **1,653** assertions use the dashed `Should -Be` form (the count is unchanged, so no assertion was lost or duplicated). Verified statically after the rewrite: no legacy `Should` anywhere, no BOM, no CR, no tabs, no trailing whitespace, every file ends with a newline, braces balanced in all 86, and all 10 here-string terminators still at column 0.

Two details that a naive scripted rewrite would have got wrong:

- **Here-strings.** 9 suites carry worker-script or XAML payloads in the header as literal here-strings (77 lines). Indenting those would have changed the string values, and indenting the closing `'@` would have been a syntax error, because PowerShell requires the terminator at column 0. The rewrite tracks here-string state and indents only the lines outside one.
- **Equivalence, not plausibility.** For every file the rewrite de-indents the new `BeforeAll` body and asserts it reproduces the original header byte for byte. That is what makes an unvalidatable-here change worth making: the transformation is proven to be a move, not an edit.

### The one suite that needed hand-migration

`Compliance.Static.Tests.ps1` is the only suite that reads header data during **Discovery** rather than Run: it built five `It` blocks from a `foreach` over `$script:SapwoodForbiddenPatternCases`. Wrapping that array in `BeforeAll` would have moved the data to Run phase, the `foreach` would have iterated nothing, and the five tests would have silently ceased to exist — a suite reporting zero tests and therefore *passing*.

The old form had a second, subtler defect that the migration would have preserved. Pester 5 does not carry a Discovery-phase loop variable into Run, so inside the `It` body `$case.Pattern` would have been null, and `Should -Not -Match $null` passes against any input. The five security assertions — no `Add-Type -TypeDefinition`, no `Invoke-WebRequest`, no `Start-Process`, no `Import-Module`, no `NativeLibrary` — would have become five guaranteed greens testing nothing. That is the failure mode this audit exists to catch, and it was one mechanical rewrite away.

It now uses Pester 5's `-ForEach`, which takes the cases at Discovery and delivers each one to the `It` body as `$Label` and `$Pattern`:

```powershell
It 'does not contain <Label>' -ForEach $script:SapwoodForbiddenPatternCases {
    $script:ProductionScriptText | Should -Not -Match $Pattern
}
```

The array therefore stays at file level on purpose, while `$repoRoot`, `$scriptPath`, the allowed-assembly list and both helper functions moved into `BeforeAll`, because those are read only at Run. `test_discovery_phase_data_stays_at_file_level` pins that split.

### Guarding against the silent-empty-suite failure

Because a suite that discovers zero tests reports as a pass, the CI Pester step now fails if `$result.TotalCount` is below **388** — the static count of `It` blocks across `tests/*.Tests.ps1`. `-ForEach` can only multiply the runtime total, so it can never legitimately fall below the static count. `test_ci_enforces_a_floor_on_discovered_tests` recomputes that count from the suites and fails if the workflow's floor drifts from it, so the number cannot go stale silently. The pilot step, whose comment said to delete it once every suite was migrated, is deleted.

### Still unverified

The pilot's 3 suites and 17 tests are verified by execution on `windows-latest`. **The other 83 suites are not** — `pwsh` is absent in this sandbox, so the bulk migration is proven only by the static equivalence checks above and by the pilot having validated the identical transformation on three representative files. Four suites are also expected to fail for reasons unrelated to Pester semantics, and if they do it is information rather than regression:

- `Signing.Tests.ps1` calls `New-SelfSignedCertificate`, which needs a certificate store a hosted runner may not provide.
- `RepeatScan.Memory.Tests.ps1` asserts on `WorkingSet64` growth, which is noisy on shared runners.
- `CancelThroughput.Tests.ps1` asserts a 5-second wall-clock budget.
- `M2.UiSmoke.Tests.ps1` launches `pwsh.exe -STA` and drives WPF, which needs an interactive desktop.

The next CI run reports the real state of the suite for the first time in this repository's history.

---

## 16. The first full run: 381 tests, 353 passing, and four defects it found

Run `47569743116` was the first time the whole suite produced a real result: **Pester 5.9.2 resolved, 381 tests discovered, 353 passed, 25 failed, 71 of 86 suites healthy**. The migration worked for the large majority of suites on the first attempt, and the failures that remained were specific and diagnosable. Four defects, none of them guesses:

### 16.1 `Should BeOfType` survived the migration (my defect)

The dashing pass used an enumerated list of assertion names and `BeOfType` was not on it, so `Enumeration.Tests.ps1:27` kept `Should BeOfType [datetime]` and failed with `Cannot retrieve the dynamic parameters`. One occurrence in 86 files.

The lesson is in the gate rather than the fix: `LEGACY_SHOULD` is now `\bShould\s+(?!-)[A-Za-z]` — *any* word after `Should` that is not a dashed parameter — because an enumerated list can only ever be as complete as the person who wrote it.

### 16.2 File-level code *below* the first `Describe` (my defect)

The migration moved each file's header, defined as everything before the first `Describe`. Five suites define helper functions **between** `Describe` blocks, and that code stayed at file level, where Pester 5 runs it during Discovery only:

| Suite | Function left at file level | CI error |
| --- | --- | --- |
| `AgeSubtreeBytes.Tests.ps1` | `Add-SapwoodAgeBucketFile` (L84) | not recognized at L105 |
| `CompareSnapshots.Tests.ps1` | `Get-SapwoodCsvExportCommentLines` (L128) | not recognized at L200 |
| `FindTab.Tests.ps1` | `New-FindRowActionsTestModel` (L135) | not recognized at L153 |
| `FolderTree.Tests.ps1` | `Add-FolderTreeUiFolder` (L113) | not recognized at L180 |
| `Signing.Tests.ps1` | 9 functions + 1 `$script:` assignment (L48–222) | not reported; suite needs a certificate store |

Each suite failed on a name **it defines itself**, which is the signature of this defect. All 14 groups (175 lines in `Signing.Tests.ps1` alone) are now inside the file-level `BeforeAll`.

### 16.3 Statements placed directly in a `Describe` (pre-existing, and the dangerous kind)

22 statements sat directly inside a `Describe` across 8 suites. Under Pester 4 they shared the test scope; under Pester 5 they run during Discovery, before any `BeforeAll`. Three shapes:

- `CsvExportScanMetadata.Tests.ps1` called `New-CsvExportScanSessionSnapshotFields` and `New-CsvExportScanMetadataCompactLists` at the top of its `Describe`. Both are defined in `BeforeAll`, so the call failed at Discovery, the container errored, and the suite reported **0 discovered, 0 failed** — a green suite that tested nothing. This is exactly the failure mode the 388 floor was added for, and the floor is what surfaced it: 381 discovered against an expected 392.
- `AgeSubtreeBytes.Tests.ps1` and `SubtreeNewestUtcTicks.Tests.ps1` set `[long] $scanStart = 630822816000000000L` at `Describe` level, so every test using it compared against `$null`.
- `PathValidation.Tests.ps1` set `$uncLocalAdmin` and `$uncReachable` at `Describe` level. `$uncReachable` feeds `-Skip:`, which Pester evaluates at Discovery, while `$uncLocalAdmin` is read inside the `It` at Run. This one genuinely needs both phases, so the probe stays at block level with the path written out and the value the test body reads is set in `BeforeAll`.

Three `$fixture = $null` initializers (`EnumerateSliceStarts`, `SliceRequeueAcceptance`, `WorkerRequeue`) are also block-level and were deliberately left alone: `BeforeEach` overwrites them before every test and `AfterEach` tolerates them being unset. The pilot proved that shape passes.

`test_no_unexpected_discovery_phase_statements` now walks every suite with an indent-based block tracker, ignoring here-string bodies, and fails on any block-level statement outside a four-entry allowlist. `test_no_file_level_code_after_the_first_describe` covers 16.2. Both were mutation-tested: injecting a file-level function after a `Describe`, a statement into a `Describe`, and a legacy `Should` each produced the expected failure.

### 16.4 The F8 guard was bypassed by a trailing slash (my defect, found by my own test)

`LargeTreeGuard.Tests.ps1` failed 1 of 8, on *refuses the same parameters when the canonical directory is given explicitly*, which passes `Join-Path $fixturesRoot 'large-tree/'`. The guard compared `[System.IO.Path]::GetFullPath()` output on both sides, and `GetFullPath` **keeps an ending directory separator** — which is precisely why .NET added `TrimEndingDirectorySeparator`. So `'…\large-tree\'` never equalled `'…\large-tree'`, the guard concluded it was a scratch directory, and the generator ran.

It then rewrote the committed golden manifest with `FileCount 40`, which is why `FixtureManifest.Tests.ps1` failed in the same run reporting `Expected 100000, but got 40`. Two failures, one cause, and the causal chain is only visible because the per-suite diagnostic ran *after* the full run had already corrupted the fixture.

Both resolved paths are now trimmed of ending separators, with a `GetPathRoot` length check so a root path (`C:\` or `/`) keeps its only separator. `test_guard_ignores_an_ending_directory_separator` requires two `TrimEnd` calls, two `GetPathRoot` calls, both separator characters, trimming before the comparison, and that the trailing-slash case stays covered in the Pester suite. `test_the_golden_manifest_values_are_pinned` pins the manifest's exact contents, so an accidental `-Force` run fails a gate instead of quietly changing the golden total that four suites and a benchmark read.

The committed manifest in the repository was never affected — CI runs on an ephemeral checkout — but the guard that exists to protect it had a hole, and a test written for F8 is what found it.

### Remaining failures to triage

`PathReconstruction.Tests.ps1:87` expects `{ Get-FolderPath -Model $model -Index 3 }` to `Should -Throw 'out of range'` and no matching exception arrived. Unlike the four defects above, this one is not explained by migration mechanics: it is either a genuine behavioural difference or a test that was never run. It is the next thing to look at, along with whatever the 12-slot annotation cap hid — 25 tests failed and the diagnosis step reported 12 suites, so 3 unhealthy suites were not named.

---

## 17. Second full run: 391 tests, 380 passing, and a defect class that hides

Run `47571625966`: **391 discovered, 380 passed, 8 failed, 81 of 86 suites healthy** — up from 381/353/25/71. The 388 floor passed. The four defects from section 16 were confirmed fixed by the suites that had failed on them now passing.

Five suites were still unhealthy, and they split into three groups.

### 17.1 Discovery-phase expressions on block declarations

Two suites called into `BeforeAll` from a place Pester evaluates during Discovery, which is before `BeforeAll` has run:

- `Signing.Tests.ps1:249` gated an `It` on `-Skip:(-not (Test-SapwoodSigningIntegrationHostReady))`. The helper was defined in `BeforeAll`, so Pester failed the whole container with `New-Block: The term … is not recognized`. The suite reported 8 discovered and 8 passed — all from its *other* `Describe` — so the totals looked plausible while an entire integration container had vanished. The helper is needed in both phases (`BeforeAll` and `AfterAll` call it at Run, `-Skip:` reads it at Discovery), so the predicate is now computed at file level for Discovery and re-implemented inside `BeforeAll` for Run, with a comment on each copy.
- `Preflight.Tests.ps1:29` gated an `It` on `-Skip:(-not $script:PreflightMeetsHostVersion)`, and that variable was assigned inside `BeforeAll`. At Discovery it was `$null`, `-not $null` is `$true`, so the test was **skipped** — and a skipped test still counts as discovered and is not a failure. This suite reported *healthy* in CI. Neither the failure annotations, nor the pass/fail totals, nor the discovery floor could see it; the value moved to file level because it is read only there.

That second case is the reason `test_discovery_phase_calls_are_satisfiable` exists, and it found `Preflight` on its first run. It checks every `Describe`/`Context`/`It` declaration line that carries `-Skip`, `-Tag`, `-TestCases`, `-Name` or `-ForEach`, and fails if such a line calls a function defined only in `BeforeAll` or reads a `$script:` variable not assigned at file level. A silently skipped guard is worse than a failing one, because the coverage disappears without any signal.

### 17.2 Two encoding checks judged files that are not in the repository

`test_task57`'s `test_size_sensitive_fixture_trees_are_lf` walked the fixture trees with `rglob` and failed on `tests/fixtures/reparse-cases/tree/link-junction/marker.txt`. That file is **not tracked by git** and does not exist in a Linux checkout: git cannot store a junction, so `Setup-ReparseCasesFixture.ps1` builds that part of the tree during the test run, and on Windows the generated marker legitimately carries CRLF. The test now judges only files in `git ls-files`, which is what "committed byte-size fixtures" always meant.

`tools/check_repo.py`'s gate failed on Windows too, at `Text encoding and line endings == FAIL every tracked text file uses LF`. It uses `git ls-files`, so this is a genuinely tracked file — but `test_task55` asserted on the full ~30-line report, and the CI annotation truncated before the `FAIL` line, so the runner could not say which. The test now leads its assertion message with only the `FAIL` lines and their indented detail. **Which tracked file has CRLF on Windows is still unknown**; the next run names it. The likely candidate is the byte-compared golden CSV that F11 deliberately wrote as UTF-8 BOM + CRLF, if its `.gitattributes` exemption or the `ENCODING_EXEMPTIONS` set does not match on Windows path forms.

### 17.3 Four failures that are not migration artifacts

- `PathReconstruction.Tests.ps1:87` — `{ Get-FolderPath -Model $model -Index 3 } | Should -Throw 'out of range'`; no matching exception arrived.
- `SnapshotFile.Tests.ps1:220` — `{ Read-SapwoodSnapshotFile -Path $path } | Should -Throw "Unsupported SapwoodSnapshot version '2'"`; same shape.
- `SliceRangeHelpers.Tests.ps1:69` and `SliceRequeueAcceptance.Tests.ps1:140` — both fail inside `Assert-SapwoodReaderRangesMatchContiguousSlices`, which is an *assertion helper* in `tests/fixtures/Common-SliceInvariantHelpers.ps1`, not a missing command. Its dot-source is in `BeforeAll` and the other tests in those suites pass, so the helper is defined; the ErrorRecord header names the function because it threw.

The diagnostic step truncated its reason at 240 characters and formatted the whole `ErrorRecord`, whose `Out-String` opens with the invocation line and script stack trace — which is why "an invariant assertion failed" was indistinguishable from "a command was not recognized". It now prefers `ErrorRecord.Exception.Message`, allows 400 characters, and names up to 20 suites instead of 12 (25 tests had failed across more suites than the cap showed). These four may be genuine behavioural findings about `Sapwood.ps1`, or tests that were written against behaviour that never existed; nothing has run them before, so neither can be assumed. They are the next thing to read, with messages that will finally be legible.

---

## 18. Third full run: 392 tests, 381 passing, and the last five failures

Run `47573454711`: **392 discovered, 381 passed, 9 failed, 81 of 86 suites healthy**. The `Exception.Message` change made every remaining failure self-describing, and each turned out to be a distinct, named cause rather than a migration artifact.

### F17 (Medium) — the test run rewrites tracked fixtures with platform line endings

`tools/check_repo.py` failed its `every tracked text file uses LF` check on Windows, naming `tests/fixtures/enumeration/tree/hidden.dat`, `visible.txt`, `sub/nested.txt` and three `expected-logical.json` manifests. `git ls-files --eol` reports `i/lf w/lf attr/text=auto eol=lf` for all of them, so the committed bytes are LF and the `.gitattributes` policy is being applied. The files were not checked out with CRLF — **the Pester run rewrote them**. Five fixture setup scripts (`Setup-EnumerationFixtures`, `Setup-HiddenSystemFixture`, `Setup-PathValidationFixtures`, `Setup-ReparseCasesFixture`, `Setup-StandardTreeFixture`) build their trees with `Set-Content`, which emits CRLF on Windows, and the Windows job ran the integrity gate afterwards, through the pytest bridge, against the dirtied tree.

This is the second time a check judged a file the test run had changed; the first was `test_task57`'s LF check walking an untracked junction marker. The difference here is that these files *are* tracked, so scoping to `git ls-files` cannot help.

Fixed by restoring the tree before the gate: a `Restore fixtures the Pester suites rewrote` step reports how many fixture paths the run modified, publishes them as an annotation, and runs `git checkout -- tests/fixtures`. The gate then judges what is in the index, which is what every other machine checks out. `test_ci_restores_fixtures_before_the_integrity_gate` pins the step and its position ahead of pytest.

*Follow-up worth doing:* the setup scripts should write LF explicitly (`[System.IO.File]::WriteAllText` with `` "`n" ``) so a test run leaves the working tree clean on every platform. Restoring the tree treats the symptom; a dirty tree after a test run can also mask a genuine change to a committed fixture.

### F18 (Low) — the signing test needs a dialog a hosted runner cannot answer

`Signing.Tests.ps1` publishes its test certificate to the Root store through `certutil -f -user -addstore Root`, which raises the Windows security dialog. On the runner it hung: `certutil … did not exit within 30 seconds`. The suite now discovers 9 tests and 8 pass — the container that had vanished in section 17.1 is back — and the host-readiness predicate, in both of its copies, returns false when `$env:GITHUB_ACTIONS` is `true`, so the test skips on hosted runners and still runs on a developer machine where somebody can click.

This reduces CI coverage of the AllSigned path deliberately. The alternative is a runner with an interactive session, which GitHub does not provide.

### Two pre-existing test defects the run exposed

- **A shared helper still used Pester 4 assertions.** `tests/fixtures/Common-SliceInvariantHelpers.ps1` asserts with `Should Be` inside `Assert-SapwoodReaderRangesMatchContiguousSlices`. The migration rewrote `*.Tests.ps1` only, so `SliceRangeHelpers` and `SliceRequeueAcceptance` failed with `Legacy Should syntax … is not supported in Pester 5` — reported against the suite and naming a helper the suite merely calls, which is why the earlier `CommandNotFoundException` reading of these two looked plausible. All 8 assertions are dashed, and `test_no_legacy_should_anywhere_under_tests` now covers `tests/**/*.ps1` rather than the suites alone.
- **Six `Should -Throw` expectations could never have matched.** `Should -Throw 'text'` matches with `-like`, so a literal with no wildcard means *exact*. The six named a fragment of the product's message: `'out of range'` against `Folder index 3 is out of range (count 1).` (Sapwood.ps1:3200), and `"Unsupported SapwoodSnapshot version '2'"` against `Unsupported SapwoodSnapshot version '2'. Expected version 1.` (Sapwood.ps1:19222), plus four more at 3250, 19094, 19217 and 19280. Each expectation was checked against the real `throw` in `Sapwood.ps1` before being wrapped in wildcards, so the assertions still test what they meant to. `test_throw_expectations_are_wildcards_not_exact_matches` prevents a new one.

These are not regressions and not migration damage. They are assertions that were written against behaviour nobody had ever executed — F1's actual cost, itemised.

### Position

The repository went from *no suite ever observed running on a machine* to 392 tests discovered and 381 passing on `windows-latest`, with both Rust jobs, the Linux integrity gate, the PowerShell parse check over all 86 suites and `Sapwood.ps1`, and the Error-severity analyzer gate green. Every remaining failure has a name, a message and a cause recorded above.

---

## 19. Fourth full run: every Pester suite green

Run `47575216019` on `windows-latest`, PowerShell 7.6.10, Pester 5.9.2:

```
[notice] Pester totals: 392 tests discovered, 389 passed, 0 failed
Per-suite diagnosis: skipped (no unhealthy suite to report)
```

All 86 suites ran and all 86 passed. The five failures from section 18 are gone: the two `-Throw` expectations now match with wildcards, the shared helper is dashed, and the Root-store signing test skips instead of hanging on a dialog nobody can answer.

Two pytest bridges still failed, and both were defects in the tooling written during this work rather than in the product or the suites.

### F19 (Medium) — a skipped test reports green, and the only trace was a count

Fixing F18 removed one test from CI's coverage of the `AllSigned` path. Nothing said so: the totals line reported `392 discovered, 389 passed, 0 failed`, and the three-test difference was invisible. That is the same failure mode the zero-discovery floor exists to catch, one level down — a container that discovers no tests passes silently, and a test that skips passes silently.

Three tests skipped on that run. One is `Signing.Tests.ps1`'s `runs a signed Sapwood.ps1 copy under AllSigned without breaking the signature`, by design (F18). The other two are among the five environment-guarded `-Skip:` conditions in `PathValidation.Tests.ps1` and `ReparsePolicy.Tests.ps1`, which turn on whether the runner could create a symbolic link and reach a localhost admin share.

The Pester step now emits a `Pester skipped tests` annotation naming each skipped test by its expanded name, capped at twelve, or `none`. `test_ci_names_the_tests_it_skipped` requires the notice to come from `$result.Tests` where `Result -eq 'Skipped'` and to name tests rather than count them, so a deliberate skip stays visible and an accidental one — a Discovery-phase variable that evaluated to null — is caught by name instead of by inference.

### The LF gate failed a second time, and the first fix was the wrong layer

`test_task55_repo_integrity_gate` failed again on the same six fixtures, *after* the restore step had run and reported restoring them. The reason is that the pytest bridges also run Pester suites through `pwsh`, so the fixture setup scripts executed a second time during pytest and rewrote the files with CRLF again. Restoring the tree before pytest protected the tree from the first run only; the gate ran inside the second.

`git ls-files --eol` reports `i/lf w/lf` for all six, so the repository was never wrong — a test run was dirtying it. The fix belongs in the writers. Ten write sites across seven fixture scripts used `Set-Content -Encoding utf8`, which emits UTF-8 without a BOM on every platform but terminates lines with `[Environment]::NewLine`. Each now goes through `Write-SapwoodFixtureText`, which normalises CRLF to LF, guarantees exactly one trailing newline and writes through `[System.IO.File]::WriteAllText` with `UTF8Encoding($false)`. The committed fixtures are LF with one trailing newline and 8, 7, 7, 358, 377 and 469 bytes respectively, so the output is byte-identical to what `Set-Content` already produced on Linux and macOS.

Two gates hold this: `test_fixture_writers_emit_lf_so_a_test_run_leaves_the_tree_clean` rejects `Set-Content`, `Out-File` and `Add-Content` in code lines anywhere under `tests/fixtures/`, and `test_the_lf_fixture_helper_pins_both_line_endings_and_the_bom` checks the helper's four load-bearing details in all seven writers. The first was mutation-tested by putting a `Set-Content` back.

The CI restore step stays, re-labelled as a guard: it reports how many fixture paths a run modified and restores them, so any future platform-dependent writer surfaces as an annotation naming the paths rather than as a confusing integrity failure. `test_task56`'s ordering gate was updated to follow the manifest write to its new call site.

*The invariant worth stating:* a test run must leave the working tree clean. Two gates in this repository judge files by their bytes — the LF/no-BOM policy and the golden CSV comparison — and both are only meaningful if nothing rewrites the tree underneath them.

### A bridge assertion that depended on the suite failing

`test_phase2_43_snapshot_reader` asserted `"Read-SapwoodSnapshotFile" in (result.stdout + result.stderr)`. Pester 5's console output at normal verbosity names tests only when they fail, so the function name reached stdout *because* four tests in that suite were failing. When they started passing, the assertion started failing — a test that could only pass while the product was broken.

The bridge now emits its own machine-readable line, `PESTER_JSON:` with total, passed, failed, skipped and the expanded names of every test, and the assertion reads counts and names from it: no failures, at least one test discovered, and at least one expanded name under `Read-SapwoodSnapshotFile`. Three gates cover the parser without `pwsh`, so they run on the Linux job too where every bridge skips: it parses a synthetic line out of noisy ANSI output, it fails loudly when the line is missing, and the bridge command is required to report a structured result.

This was the only bridge asserting on PowerShell's console text; the other ten assertions of that shape read output from `tools/report_failures.py` and `tools/check_repo.py`, which is text this repository defines.

### Loose ends closed

- The discovery floor moved from the static It-block count (388) to the total CI actually observed (392 = 388 − 1 `<Label>` placeholder + 5 `-ForEach` cases). `test_ci_enforces_a_floor_on_discovered_tests` now pins the floor to that arithmetic and fails if the static count drifts, naming the `Pester totals` annotation as the source of truth for a new value.
- The 5.x pin in `ci.yml` is no longer provisional. F16 is resolved by the migration itself; the bounds stay explicit because autoloading picks the newest available major and Pester 6 changes Discovery scoping again.
- `README.md`, `tests/README.md` and `docs/manual-testing.md` no longer claim that no Pester version runs the suites. `tests/README.md` records the three migration conventions and the two traps that are easy to repeat: helper scripts under `fixtures/` are subject to the same rules because suites dot-source them, and fixture writes must go through the LF helper.

### Position

Four CI runs took the repository from *no suite ever observed running anywhere* to 392 tests discovered, 389 passing and none failing on `windows-latest`, with both Rust jobs, the Linux integrity gate, the parser check over all 86 suites and `Sapwood.ps1`, and the Error-severity analyzer gate green. F1 — no continuous integration — is closed. The remaining known-red items are report-only baselines, not failures: 443 PSScriptAnalyzer findings at Warning and Information severity (198 `PSUseOutputTypeCorrectly`, 125 `PSAvoidAssignmentToAutomaticVariable`, 117 `PSReviewUnusedParameter`), and F9's 21 empty `catch {}` blocks.

---

## 20. Fifth full run: Pester green again, and two ways a green suite still fails CI

Run `47576978742`, commit `20e01e4`. Pester: **392 discovered, 389 passed, 0 failed** — the second consecutive run with every suite green, which is the repeat the first one needed. Both Rust jobs, the Linux integrity gate, the parser check and the Error-severity analyzer passed. The arbiter failed on pytest alone, and the step list reads paradoxically: every gate step shows `success` because `continue-on-error: true` reports a *conclusion* of success while the *outcome* stays failure. The arbiter reads `outcome`, which is exactly what it is for.

### F19's annotation paid for itself immediately, and corrected the code that shipped with it

```
[notice] Pester skipped tests: 3 skipped: rejects a directory symlink root when the
fixture was created; skips a symlink file when the fixture was created; runs a signed
Sapwood.ps1 copy under AllSigned without breaking the signature
```

Two of the three were unknown until now: the runner could not create a symbolic link, so `PathValidation`'s directory-symlink root and `ReparsePolicy`'s symlink file both skipped. That is real coverage CI does not have, and it is now stated rather than inferred. The third is F18's deliberate skip.

The names also exposed a wrong assumption in the code section 19 shipped. `$test.ExpandedName` is the **leaf name only** on Pester 5.9.2, not `Describe.Context.It`. The annotation was readable but did not say which suite lost the coverage, and `test_phase2_43_snapshot_reader`'s new assertion — which looks for a test whose expanded name starts with `Read-SapwoodSnapshotFile` — failed outright, because no expanded name contains a block name. Both now carry `$_.Block.Name` explicitly: the annotation reads `PathValidation.rejects a directory symlink root …`, and the bridge emits `{block, name, result}` per test and asserts on the set of blocks. `ConvertTo-Json` collapses a one-element array to a bare object, so the parser normalises `tests` to a list and a gate covers that case.

### F20 (Medium) — a wall-clock budget on a shared runner measures the runner

`GridMaterialization`'s `sorts ten thousand rows in under two seconds` **passed in the Pester step and failed in the pytest bridge**, same machine, minutes apart: 4.36s against a 2s budget. The suite ran twice because the bridge re-runs it, and the second measurement landed on a loaded host. Nothing about the product changed between the two numbers.

The budget is published in `docs/technical/grid-materialization.md` ("10k file rows under root in under 2 seconds"), so the number stays. The measurement changed: three attempts, each timing a fresh `Copy-SapwoodCompactModelLists` copy, keeping the best. CPU a neighbour steals cannot fail it, and a genuine regression is slow all three times. The assertion also moved from `($sw.Elapsed.TotalSeconds -lt 2) | Should -Be $true` — which reported only `Expected $true, but got $false` — to `$bestSeconds | Should -BeLessThan 2`, so a failure carries the seconds.

Two gates hold it: `test_the_wall_clock_budget_takes_the_best_of_several_attempts` requires the attempt loop and checks the ordering *copy → start → stop* inside it, because timing a reused list would measure a warm cache instead of the product; `test_the_documented_grid_budget_matches_the_suite` pins the suite's `2` to the doc's published sentence. Both were mutation-tested by reverting the suite to a single cold measurement.

Three other budgets of this class exist and were left alone because they did not flake: `CancelThroughput` (5s wall clock for a headless cancel over 5,000 files), `Shutdown` (10s), and `RepeatScan.Memory` (working-set growth, which a shared runner makes meaningless rather than noisy). The best-of-N pattern is now in the repository for when they do.

`docs/manual-testing.md` gained the grid row, a paragraph on why budgeted tests take several attempts, and the named-skip list for `windows-latest`.

### Diagnosability, again

The bridge's failure message was `'\x1b[95m\n\x1b[95mStarting discovery in 1 files.\x1b[0m …'`: Pester colourises its console output, and the annotation reached the assertion only after the discovery banner. `test_task28_grid_materialization` now strips ANSI sequences before putting subprocess output in a message. The lesson from section 17 generalises — a diagnostic that is technically complete and practically unreadable is not a diagnostic.

### Position

Pester has now been green twice on `windows-latest`. The remaining failures in this run were both in the harness this work added, and both are fixed at their cause rather than at their symptom: a name that did not carry its block, and a timing budget measured once.

---

## 21. Closing F10, and turning the F17 guard into a gate

With CI green, the two Info-level findings and the follow-ups became the remaining work. This section covers what was closed and one thing deliberately left open.

### F10 closed: the Issues tab had a suite and no contract layer

`docs/technical/issues-view.md` ended its Tests section with "Pytest bridge: `tests/test_task31_issues_view.py` (when present in the repo)". It was not present. Tasks 30 and 32 through 39 all have a bridge; 31 was the gap, and the hedge in the doc was an admission of it. Every neighbouring detail view had a Python layer asserting how its functions are wired into the drain tick and the event handlers, while the Issues tab relied on its Pester suite alone.

`tests/test_task31_issues_view.py` now exists: eight contract checks and a Pester runner. Each assertion was read out of `Sapwood.ps1` before it was written, and the wiring claims name the enclosing function, so a call that moves fails with the move visible rather than with a bare substring miss:

- all thirteen functions the doc names are defined;
- grid rows are materialized `pscustomobject`s with the five documented columns, assigned through `Set-SapwoodGridItemsSourceIfChanged` behind a `Get-SapwoodIssuesGridSignature` / `LastIssuesSignature` gate;
- `Get-SapwoodIssuesUiModel` builds its rows through `Get-SapwoodIssuesGridRowsFromStore`, so the suite asserts the shape the UI actually displays rather than a private snapshot;
- `Invoke-SapwoodUiDrainQueueTick` refreshes the grid and appends `UiIssueSamples`; `Invoke-SapwoodUiSelectIssuesTab` selects `IssuesTabItem` and refreshes;
- `Update-SapwoodIssuesTruncationBanner` is called from all three places issue state changes (`Update-SapwoodIssuesGrid`, `Start-SapwoodUiHostedScan`, `Clear-SapwoodUiInMemoryScanResults`) — a capped scan must not finish with the banner hidden;
- `Update-SapwoodIssuesPathDetail` is wired in `Invoke-SapwoodRegisterMainWindowEventHandlers`;
- `Start-SapwoodUiHostedScan` resets every issue field, so a second scan does not inherit the first one's samples.

Writing it turned up two doc inaccuracies. The drain sentence was true but one indirection short: `Update-SapwoodUiDrainSummary` does not write `SummaryIssuesText` itself, it calls `Update-SapwoodUiIssueSummaryFromCounts` (Sapwood.ps1:9700), which does. The doc now names the helper. And `docs/technical/single-file-maintainability.md` said "all 85 Pester suites" — F8's `LargeTreeGuard.Tests.ps1` made that 86.

### The gate that would have caught F10

`check_docs_links` already fails on a broken relative Markdown *link*. F10 survived because the reference was a bare path in prose, not a link. `tools/check_repo.py` gains `check_docs_test_references`: every `tests/….py` and `tests/….ps1` path named in `docs/**` and `README.md` must exist. 276 references scanned. `AUDIT.md` is exempt by name, because an audit records findings — including files that do not exist yet — and this section is itself an example. Mutation-tested by pointing the doc at a nonexistent file: 74 checks became 73 passed, 1 failed, naming both the document and the path.

### A tripwire that fired exactly as designed

`test_every_pwsh_bridge_pins_the_pester_major_it_needs` asserts `len(bridges) == 85`. Adding the 86th bridge failed it. That is the point of a hard-coded count: it forced the check that the new bridge imports Pester with the 5.x bounds *before* `Invoke-Pester`, which it does. The count is now 86 with a comment saying it is a tripwire to re-check, not a fact to keep in sync.

### F17 hardened: the guard is now a gate

Section 18 added a step that restored rewritten fixtures and published a notice. Section 19 showed the notice was not enough — the bridges rewrote them again — and section 20's writers fixed the cause. But restoring the tree also *heals the evidence*: a future platform-dependent writer would produce a notice nobody reads and a green run.

The step now distinguishes the two cases a `git status --porcelain` sweep conflated:

- **tracked rewrites** (`git diff --name-only -- tests/fixtures`) are a defect. Fixtures are committed data. The step emits `::error` naming up to eight paths, restores the tree so the checks that follow still judge committed bytes, and exits non-zero. It carries `id: fixtures` and `continue-on-error: true`, and the arbiter fails the job with `fixture drift`, so pytest still runs and still reports.
- **untracked scratch** (`git ls-files --others --exclude-standard -- tests/fixtures`) is legitimate — junction markers, generated trees — and is reported as a notice only.

Both git commands were probed against a deliberately dirtied tree to confirm they classify correctly, and the step still runs before pytest, whose own bridges re-run Pester suites; `tools/check_repo.py` inside pytest covers drift introduced there, which is precisely how section 19's failure surfaced.

### Left open, with a reason

**Consolidating the 86 copies of `_resolve_powershell` into a shared helper.** Measured first: 88 files define a resolver in **four** distinct shapes — 69 accept only `pwsh` 7.4+, 14 also accept Windows PowerShell 5.1 (`powershell`, `powershell.exe`), and two files differ from each of those. The two policies are not interchangeable: a bridge that accepts 5.1 does so because it only checks structure, and one that requires 7.4 would fail on a host the product refuses to run on. A shared helper has to express both, and getting that wrong does not fail loudly — it makes `_resolve_powershell()` return `None`, the bridge **skips**, and CI loses coverage while reporting green. That is the F19 failure mode, imported into 88 files at once. It is worth doing as its own change, with the accepted-host set per file diffed before and after, and with the pytest pass/skip split on Windows compared across two runs.

Since this was written, the consolidation above has been done (§22) and F9 has been decided (§23). Still open: the 443-finding PSScriptAnalyzer baseline, which stays report-only until it is worked down.

---

## 22. Consolidating the 89 resolver copies, measured before and after

Section 21 left one item open with a reason: 89 bridges each carried their own `_resolve_powershell`, in four shapes, and getting a shared version wrong does not fail — it returns `None`, the bridge **skips**, and CI reports green. The way to make that safe is to publish the number that would move, first.

### The instrument, and the baseline it produced

`tools/report_failures.py` gained `--totals-title`, which reads the JUnit report's `testsuite` attributes and emits `::notice title=pytest totals::N collected, M passed, K skipped, F failed`. It is emitted *before* the tool's "no failures recorded" early return, because the green run is the only case that matters here: a failure count cannot show a bridge that stopped executing. The flag is opt-in so the Pester step, which already publishes its own totals, does not emit a second annotation. Sums the `testsuite` elements rather than reading the `testsuites` root as well — pytest writes one suite, Pester writes one per `Describe`, and reading both would double-count.

Baseline, run `47587443781` on `windows-latest`:

```
[notice] pytest totals: 347 collected, 347 passed, 0 skipped, 0 failed
```

**Zero skips on Windows.** Every bridge found a host and executed, which is F2's resolution stated as a number. Any policy narrowed by this consolidation shows up as a non-zero skip count against that baseline — on the same day, in the same annotation, rather than as an inference months later.

### What was actually there

89 files, 4 shapes, and **all 107 call sites argument-free** — so the `min_major`/`min_minor` parameters were decoration and the real variation was the candidate list and whether the host is asked its version:

| Policy | Files | Candidates | Probed |
| --- | --- | --- | --- |
| `POLICY_PRODUCT` | 70 | `pwsh` on PATH, `%ProgramFiles%\PowerShell\7\pwsh.exe` | yes, ≥ 7.4 |
| `POLICY_PRODUCT_ALLOW_PREVIEW` | 3 | the above plus `7-preview\pwsh.exe` | yes, ≥ 7.4 |
| `POLICY_ANY_SHELL` | 14 | `pwsh`, PF 7, `powershell`, `powershell.exe`, absolute System32 path | no |
| `POLICY_ANY_SHELL_NO_SYSTEM32` | 2 | the same without the System32 fallback | no |

The split is not arbitrary. A bridge that runs the product or a Pester suite needs 7.4+, because Preflight exits on an older host, WPF is absent from Windows PowerShell 5.1, and the suites are written for Pester 5. A bridge that only reads `Sapwood.ps1` as text or checks a parse tree does not care which shell answers. `test_task05_preflight.py` is the one file that needs both, and keeps both: `resolve_powershell(POLICY_PRODUCT_ALLOW_PREVIEW) or resolve_powershell(POLICY_ANY_SHELL)`.

### The shared module

`tests/pwsh_host.py` exposes the four policies as named constants, `host_candidates(policy)` separately from `resolve_powershell(policy, …)`, and `readable()` for stripping Pester's ANSI colour (two copies of that helper existed as well). Splitting the candidate list out matters: the order decides what a machine with several shells actually runs, and it can now be asserted without spawning a process.

One behaviour is deliberately better than the copies it replaced. They called `subprocess.run` on the probe with no handler, so a broken `pwsh` shim on PATH — present but not executable — raised `OSError` and errored every bridge on that machine. `_meets_minimum_version` treats an unexecutable candidate as a candidate that failed the probe and tries the next one.

`tests/test_pwsh_host.py` tests it: candidate order per policy, dropped candidates, an unknown policy raising rather than defaulting (a typo must not silently narrow a bridge), probed policies spawning exactly one probe, unprobed policies spawning none, a host that fails the probe being passed over, the minimum version reaching the probe command, an unexecutable candidate not being fatal, and `None` when nothing exists. Thirteen tests that run on the Linux job too, where no bridge executes anything — the resolver is tested for the first time, in the only place it can be tested without a Windows host.

Two gates keep it consolidated: no `tests/test_*.py` may define its own resolver, and every file that calls one must import the shared module. Both failed before the migration and listed all 89 files; both pass after.

### Result

89 files changed, **+271 / −2,764 lines**. The migration derived each file's policy from the body it was removing, so the mapping is not a hand-maintained table that can drift; unused `os`, `shutil` and `re` imports were pruned where nothing else referenced them, and every file was byte-compiled after the edit. Local run: 256 passed, 104 skipped — 360 collected, which is the 347 baseline plus the 13 new resolver tests. On Windows the expectation is **360 collected, 360 passed, 0 skipped**, and the run that follows this commit is the check.

### 22.1 What the first run with the consolidated resolver showed

Run `47588349193`: `pytest totals: 360 collected, 356 passed, **0 skipped**, 4 failed`. The number that mattered was the skip count — it did not move from the baseline's zero, so no policy was narrowed and all 89 migrated bridges still execute on Windows. That was the whole question, answered by one annotation instead of by reading 89 diffs.

The four failures were in `tests/test_pwsh_host.py` itself, and they were a platform bug in the tests rather than in the resolver. The fake filesystem matched candidate paths as raw strings, and `str(Path("/usr/bin/pwsh"))` is `\usr\bin\pwsh` on Windows, so no fake host "existed" there. Four tests asserted a specific host and failed; **two more asserted `None` and passed for the wrong reason** — the resolver never saw a candidate, which is indistinguishable from rejecting one. A false green in the tests written to prevent false greens.

The fixture now normalises through `Path` on both sides, and `test_the_fake_host_filesystem_matches_on_this_platform` pins that the patched filesystem is actually consulted, so a `None` assertion cannot pass vacuously again. Four failures predicted from the cause before the run, four observed: `test_product_policies_probe_the_version`, `test_any_shell_policies_accept_a_host_without_asking_its_version`, `test_a_host_that_fails_the_probe_is_passed_over`, `test_the_probe_minimum_is_passed_to_the_host`.

Worth stating plainly, because it is the third time in this audit: a check that only ever ran on one platform is a hypothesis. The resolver's own copies had that property for 89 files, and the first version of its replacement inherited it.

### 22.2 The same bug had a second site, and my first fix missed it

Run `47589632043`: `361 collected, 359 passed, 0 skipped, 2 failed`. The skip count held at zero again — the consolidation is verified — but two of the four resolver tests still failed, and `test_product_policies_probe_the_version` failed with the identical message.

The first fix normalised the fixture's *existence* matching and stopped there. The path crosses a string boundary in three places, not one: the fixture deciding whether a candidate exists, the stub deciding which result a probe gets (`self.results` was keyed on the POSIX literal while the resolver executes `str(Path(candidate))`), and the assertion comparing the recorded probe commands. Fixing the first left a probe that always looked like it returned 1, so the resolver correctly rejected a host the test believed was good — and `test_a_host_that_fails_the_probe_is_passed_over` still failed on its recorded-command comparison.

The general lesson is worth more than the fix: when a platform bug is about how a value is *represented*, enumerate every boundary that value crosses before declaring it fixed. One failing message with an unchanged shape should have been the tell that the same cause was still live somewhere.

`_RecordingSubprocess` now normalises its keys through the same `exe()` helper the assertions use, and `test_the_fake_host_filesystem_matches_on_this_platform` round-trips a probe through the stub so the two representations cannot drift apart again without a test named for the drift failing. A separate trap turned up while editing: the explanation of this bug contained a literal `\usr` inside a non-raw docstring, which Python reads as a truncated `\uXXXX` escape — the file failed to *collect*, so the fix had to be found by running it, not by reading it.

---

## 23. F9 decided: every empty `catch` keeps its shape and gains a reason

The standing instruction was to decide this one rather than ask. **Decision: leave all 23 empty `catch` blocks empty, and put a comment in each saying why nothing is done there.** No behaviour changed. `Sapwood.ps1` grew by 21 lines and 2,068 bytes — comments only — and this is the first revision of the audit in which that file differs from `main`.

### Why document rather than report

The finding's own suggestion was to emit a `section unavailable` marker. Three reasons not to generalise that:

- **The product has no logging channel.** It writes to disk in exactly three places, all exports the operator asked for by choosing a path first: `Write-CsvFile`, `Write-SapwoodDiagnosticsDumpToPath`, `Write-SapwoodSnapshotFile`, each through `[System.IO.File]::WriteAllText`. There is no log file, and `tools/check_repo.py`'s `DESTRUCTIVE_CMDLETS` contract forbids every cmdlet that could create one. Adding automatic logging is a design change to a WDAC-constrained single file, not a tidy-up of 23 handlers.
- **The only remaining channel is invisible.** `[Console]::Error.WriteLine` reaches nobody in a WPF app launched by double-click. The one site where stderr is genuinely seen — `Update-SapwoodAutoScanSmokeWatch`, a headless smoke path — *already* writes `$_.Exception.Message` there two lines below its empty catch, so logging inside the handler would be a duplicate.
- **19 of the 21 have nothing worth reporting.** They split into best-effort teardown (dispose, `Timer.Stop`, `Window.Close`, collection `Clear()` during shutdown), a failure already reported on the surrounding lines, and cosmetic UI steps.

### The triage

Sites are named by enclosing function rather than line number: this file's line numbers move every time it is edited, and they had already moved once between the triage and writing this down. `python3 tools/measure_script.py` re-prints the total, and `tests/test_script_metrics.py` fails if any empty catch loses its reason.

| Class | Sites | Functions |
| --- | --- | --- |
| Best-effort teardown / disposal | 13 | `Complete-SapwoodUiHostedScan` (4), `Invoke-SapwoodDisposeUiShutdownResources` (5), `Close-SapwoodUiHostedScan` (2), `Start-SapwoodUiHostedScan`, `Stop-SapwoodUiQueueDrainTimer` |
| Failure already reported beside it | 2 | `Update-SapwoodAutoScanSmokeWatch` (2) |
| Cosmetic UI step | 4 | `Select-SapwoodFolderInTree` (`BringIntoView`), `New-SapwoodCompareWindow` (window ownership), `Show-SapwoodCompareWindow` (2: activate-else-recreate, and clearing the reference after close) |
| Optional section in generated text | 1 | `Get-SapwoodHelpAboutText` |
| Fallback whose default is visible | 1 | `Test-SapwoodUiExplorerTargetIsFile` |
| Already commented before this change | 2 | `Invoke-SapwoodValidateScanRoot` (`ResolveLinkTarget`), `Invoke-SapwoodScanTraversal` (`FullName` on a vanishing entry) |

Two of those are worth naming because a reader might assume they swallow something real:

- **`Test-SapwoodUiExplorerTargetIsFile`** — the `return $true` after the catch is *pre-existing* behaviour for a path that is neither an existing file nor an existing directory; `File::Exists` and `Directory::Exists` return `$false` rather than throwing in that case, so the catch only widens the same answer to the rare path where .NET throws (over-long or malformed). Its result becomes `PathActionIsFile` and reaches `Start-ExplorerReveal`, which returns its own `Success`/`ErrorMessage` object and surfaces a `MessageBox` on failure — so a wrong classification here produces a visible Explorer failure, not a silent one. (The parent-folder fallback in that function is triggered by a `,` or `"` in the path, not by existence; an early version of this note claimed otherwise, which is why the mechanism was checked rather than assumed.)
- **`Show-SapwoodCompareWindow`** — if an existing compare window cannot be activated, control falls through to the code that creates a new one. The fallback is the next statement, not a swallowed error.

`Update-SapwoodAutoScanSmokeWatch` is the one site where an operator could actually see stderr, and it already writes `$_.Exception.Message` there itself — which is why its two empty catches are classified as "already reported" rather than teardown.

### Two stale counts this exposed, and the gates that now hold them

Fixing F9 changed the file's size, which surfaced two places where a hard-coded number was already wrong or about to become wrong. Both are now checked rather than trusted:

1. **`docs/technical/single-file-maintainability.md` claimed `tools/check_repo.py` re-measured its metrics table.** It did not. `check_script_hygiene` measures line count (as a floor), tabs, trailing whitespace, `TODO` markers, `Write-Host`, longest line and function names, and never compares any of them to the table — so the table was inherited from revision `4973d0c` and went stale the moment the script grew. Its rows are now measured: `python3 tools/measure_script.py` prints all 13, and the doc's prose says precisely which subset CI enforces.
2. **`.config/PSScriptAnalyzerSettings.psd1` hard-coded "21 empty catch blocks"** in the reason for excluding `PSAvoidUsingEmptyCatchBlock` — the same wrong count as the finding, and it was already wrong before this change.

While correcting (2) I found a third inaccuracy: that file's `PSUseShouldProcessForStateChangingFunctions` exclusion opened with *"The product is read-only: it contains no Remove-Item, Set-Content, New-Item, Move-Item or Copy-Item calls at all"*. The cmdlet claim is true and enforced, but "read-only" overstates it — the product writes the three exports above via .NET APIs the cmdlet contract does not see. The exclusion now says that plainly.

`tests/test_script_metrics.py` (8 gates, each mutation-tested) holds the whole arrangement: every table row must equal what the tool measures from the real script; the prose may only claim gates that exist in `check_repo.py`; no empty catch may be undocumented; the analyzer exclusion's count and its pointer to the gate must stay true; the destructive-cmdlet counter must not be vacuously zero; the documented CLI invocation must produce the table; and a missing script must exit 2. Stripping one reason comment fails 3 gates, staling one table value fails 2, swapping two table rows fails 1, and reverting the exclusion's count to 21 fails 1.

The gates earned their keep before this section was finished. Correcting the `Test-SapwoodUiExplorerTargetIsFile` comment changed the script's byte count by one, and `test_every_documented_metric_matches_the_measurement` failed on the stale `Bytes` row — the drift it was written to catch, caught on the first edit made after it existed.

### Measurement

| | before | after |
| --- | --- | --- |
| Lines | 20,768 | 20,789 |
| Bytes | 727,334 | 729,402 |
| Empty `catch` blocks | 23 (2 with a reason) | 23 (23 with a reason) |
| Functions / `$script:` vars / `[CmdletBinding()]` / `[Parameter(Mandatory)]` | 447 / 121 / 366 / 425 | unchanged |
| Tabs / trailing whitespace / `TODO` / `Write-Host` / longest line | 0 / 0 / 0 / 0 / 270 | unchanged |
| Destructive cmdlets | 0 | 0 |
| pytest | 257 passed, 104 skipped | 265 passed, 104 skipped |
| `tools/check_repo.py` | 74 passed | 74 passed |

### What CI said

Run `47594869442` on `31eed21` — the first run in which `Sapwood.ps1` differs from `main` — was **green on all four jobs**, with the arbiter (step 18) succeeding and the lost-test diagnostic (step 10) skipping as designed:

```
[notice] pytest totals: 369 collected, 369 passed, 0 skipped, 0 failed      <- 361 + the 8 new gates
[notice] Pester totals: 392 tests discovered, 389 passed, 0 failed          <- unchanged
[notice] Pester skipped tests: 3 skipped (two symlink fixtures, one AllSigned certificate dialog)
[notice] PSScriptAnalyzer: 443 findings                                     <- unchanged
[notice] Host: PowerShell 7.6.10 | STA | FullLanguage | OS 10.0.26100.0 | WPF loaded
```

Three of those four numbers are the point. Pester's discovery total did not move, so 21 new comments in the product changed no test's shape; the analyzer's finding count did not move, so the reworded exclusions still cover exactly what they covered; and the skip count stayed at zero on the pytest side, so no bridge lost its host. The comments are inert in every way that is measured, which is what "document rather than report" had to mean to be safe.
