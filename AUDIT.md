# Sapwood — repository audit

**Date:** 2026-12-05
**Branch audited:** `arena/ed0fca90-sapwood` (base `4973d0c`, merge of PR #2)
**Scope:** full static audit — architecture, security, correctness/parity, tests, docs, repo hygiene.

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
- `docs/function-reference.md` covers **all 447** functions in script order: 0 missing, 0 extra, 0 duplicates.
- **0 broken internal Markdown links** across every `.md` in the repo.
- `docs/index.md` follows its own map-only rule.
- Limitations are stated up front rather than discovered by users — hard links, reparse points, allocated size, snapshot semantics, and an explicit "do not file these as missing features" list in `docs/manual-testing.md:313`.

This is better documentation discipline than most production repositories. The only gap found is F10, and the only drift risk is that all of it is maintained by hand with no CI check (F1).

---

## 7. Recommended actions, in order

1. **Add CI** (F1) — Windows job for Pester + pytest + PSScriptAnalyzer, Linux job for `cargo test`/`clippy`/`fmt`, plus a doc-integrity job. This single change converts the project's biggest weakness (unverifiable claims) into its second-biggest strength.
2. **Fix `rust/src/main.rs` root-symlink handling** (F3) so the binary honours its own README.
3. **Stop dropping `ReadDir` iteration errors in `rust/src/scan.rs`** (F4) — a two-line change that closes a silent-undercount hole.
4. **Move keyword matching after link dispatch in Rust** (F5).
5. **Document the Rust↔PS accounting differences** (F6) in `rust/README.md`.
6. **Make `Generate-LargeTree.ps1` stop overwriting the tracked golden manifest** (F8).
7. **Reconcile `docs/technical/issues-view.md` with the actual pytest bridge name** (F10).
8. Longer term: evaluate the section-sources → concatenated-artifact build described in F7.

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
