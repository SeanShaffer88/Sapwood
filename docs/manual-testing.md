# How to test Sapwood

Hands-on checks for the current Sapwood build: the WPF window, the scan engine, and the automated suite. Launch, permissions, and signing are in `docs/usage-guide.md` and `docs/signing.md`. Implementation detail for each area stays in `docs/technical/`.

Sapwood is read-only. Scans enumerate metadata and never delete, move, or rename anything under the path you pick. Cleanup, if you need it, happens in Explorer after **Open in Explorer** or **Copy Path**.

## Before you start

| Need | Why |
|------|-----|
| Windows x64 with a desktop session | WPF and Explorer actions need an interactive session. Windows 10/11 is fine for day-to-day checks. Windows Server with Desktop Experience is the primary delivery target. ARM64 is untested. |
| PowerShell **7.4 or later** (`pwsh`) | Preflight exits if the host is older. Windows PowerShell 5.1 will not run the GUI. |
| FullLanguage | Constrained Language mode blocks WPF and the scan worker. |
| Pester (automated section only) | `Install-Module Pester -MinimumVersion 5.0.0 -MaximumVersion 5.99.99 -Force -Scope CurrentUser -SkipPublisherCheck` — pin the upper bound, because `-MinimumVersion 5` alone installs Pester 6. Pester **5.9.2** runs all 86 suites green: CI run `47575216019` on `windows-latest` discovered 392 tests, passed 389, failed none and skipped three. Pester 6 is not validated here and changes Discovery scoping again, so keep the upper bound. The suites are written for Pester 5 conventions — header in a file-level `BeforeAll`, dashed `Should -Be` assertions, Discovery-phase data at file level — and `AUDIT.md` sections 15 to 19 record why. |
| Python 3 with pytest (optional) | `python -m pip install -r requirements-dev.txt`, then `python -m pytest` from the repo root runs the same Pester files through small Python drivers. PyYAML is only needed by `tests/test_task50_ci_workflow.py`. |

From the repository root, the operator launch line is:

```powershell
pwsh.exe -NoProfile -STA -File .\Sapwood.ps1
```

`-STA` is required for the window. Do not dot-source `Sapwood.ps1` for normal use; that loads functions without opening the window or running a headless scan.

On an isolated machine, set these in the same session before `pwsh` starts. Sapwood does not set them itself:

```powershell
$env:POWERSHELL_UPDATECHECK = 'Off'
$env:POWERSHELL_TELEMETRY_OPTOUT = '1'
```

Run unelevated. Inaccessible folders should show up as issues, not as empty successful folders.

### What “good” looks like on first launch

The window opens with:

- A root path box, **Browse**, **Scan**, and **Cancel**. Cancel stays disabled until a scan is running.
- Summary text **Ready**.
- Tabs: folder tree and **Folder Details**, plus **Largest Files**, **Issues**, and **Help/About**.
- Status-bar **Open in Explorer**, **Copy Path**, and **Export CSV**. The first two stay disabled until you select a row. Export stays disabled until a scan has results.
- **Allocated** size reported as **Unavailable** in the summary, with a tooltip. The Allocated column is hidden on the grids. That is the shipped M0 decision (`docs/allocation-feasibility.md`), not a failed scan. Logical size is the number to trust.

**Help/About** should mention logical size, allocated size, reparse points, and that the tool does not delete files. It also shows the long-path policy hint for this machine.

If preflight fails (PowerShell older than 7.4, Constrained Language, or the window started without STA), the process exits with a readable message and no window. That is the expected failure.

## Small fixtures you can scan by hand

These trees already have expected totals in `expected-logical.json`. In the GUI, browse or paste the `tree` folder, not the package folder above it.

| Paste this path | Files | Logical bytes | What it proves |
|-----------------|------:|--------------:|----------------|
| `tests\fixtures\standard-tree\tree` | 4 | 397 | Nested folders, one hidden file (`hidden.txt`, 40 bytes) |
| `tests\fixtures\hidden-system\tree` | 4 | 118 | Hidden file plus a system directory and system file are counted |
| `tests\fixtures\reparse-cases\tree` | 3 | 205 | A junction is skipped. Only `counted\` is in the total. Scan ends **Completed with issues** and the Issues tab has **ReparseSkipped** |

Headless mode accepts the package directory (`tests\fixtures\standard-tree`) and scans `tree` for you. The GUI does not do that rewrite; point it at `tree`.

If `reparse-cases\tree` has no junction yet, rebuild it once:

```powershell
pwsh.exe -NoProfile -File .\tests\fixtures\reparse-cases\Setup-ReparseCasesFixture.ps1
```

## GUI walkthrough

Work through these in order on `standard-tree\tree`. Each step names the result you should see.

### 1. Pick a folder and scan

1. Click **Browse** and choose `tests\fixtures\standard-tree\tree`, or paste that absolute path.
2. Click **Scan**.

While it runs:

- Summary status is **Scanning (provisional totals)**. Status bar is **Scanning…**.
- Logical total ends with **(provisional)**. File and folder counts climb. Elapsed time and current directory update.
- **Scan**, the path box, and **Browse** are disabled. **Cancel** is enabled.
- The **Largest Files** tab header says **Largest Files (provisional)**. Percent-of-root values on that tab are marked provisional.

When it finishes on `standard-tree` (no access errors):

- Summary status is **Completed**.
- Logical total is **397 bytes** (binary units are fine; the exact byte count is what matters). The **(provisional)** suffix is gone.
- File count is **4**. Descendant folder count does not include the root itself (`sub` and `sub\nested`).
- Hidden `hidden.txt` is in the totals. Sapwood does not use the default .NET skip of hidden and system files.

### 2. Tree and Folder Details

1. Expand the root in the left tree. Only immediate child folders appear. Headers show the folder name and its subtree logical size.
2. Select the root. **Folder Details** lists immediate children, largest logical size first, then name.
3. Select `sub`. The grid switches to that folder’s own children (`b.txt` and `nested`) without scanning the disk again.
4. Confirm `c.txt` (7 bytes) is under `nested`, and `hidden.txt` (40 bytes) is visible when the root is selected.

**Open in Explorer** and **Copy Path** enable only after a tree node or grid row is selected. They follow that selection.

### 3. Largest Files

Open **Largest Files** after the scan completes.

- Rows are the largest observed files, up to 1,000. This fixture has four, ordered by logical size: `sub\b.txt` (250), `a.txt` (100), `hidden.txt` (40), `sub\nested\c.txt` (7).
- The tab header no longer says provisional.
- Selecting a row enables **Open in Explorer** (reveal that file) and **Copy Path**.

### 4. Issues

On a clean `standard-tree` scan the Issues grid can be empty and the summary issue count is zero. The status is **Completed**, not **Completed with issues**.

Scan `tests\fixtures\reparse-cases\tree` next (confirm discard when asked; see step 7):

- Status becomes **Completed with issues**.
- Logical total is **205** bytes and the file count is **3**. Files that live only behind the junction are absent.
- **Issues** shows at least one **ReparseSkipped** row. Select it: the detail line under the grid shows the full path.
- The summary issue line counts categories. The grid is a bounded sample; if a scan ever truncates that sample, a banner says so and the summary count stays exact.

### 5. Open in Explorer and Copy Path

On a selected file:

- **Copy Path** puts the full path on the clipboard. Paste it somewhere and compare it to the row.
- **Open in Explorer** opens Explorer with that file selected (`/select`).

On a selected folder, Explorer opens that folder.

Paths longer than 260 characters cannot be handed to Explorer. The app should say so and point you at **Copy Path** instead of doing nothing. A file path that contains a comma, a quote, or a trailing space falls back to opening the parent folder and shows a notice.

### 6. Export CSV

**Export CSV** enables once results exist, including while a scan is still running and after a cancel.

1. Stay on **Folder Details**, select a folder, click **Export CSV**, and save a new `.csv`.
2. Open it in a text editor first (Excel will also work; the file is UTF-8 with BOM and CRLF).

Check the comment preamble and the rows:

- Scan id (a GUID), scan state, root, and whether results are partial.
- `# ExportScope:` matches the tab you were on: `CurrentView:FolderDetails` with the selected folder, `CurrentView:LargestFiles`, `CurrentView:Issues`, or `FolderTotals` when Help/About is selected.
- Logical sizes are raw byte counts, not the KiB/MiB labels from the grid.
- A cell whose text starts with `=`, `+`, `-`, `@`, tab, or carriage return is prefixed with a single quote so a spreadsheet will not treat it as a formula. Paths inside the app are unchanged.

Save again to the same path. You get a Yes/No overwrite prompt. **No** leaves the file as it was.

### 7. Scan again (discard)

There is no Clear button. With a finished scan on screen, click **Scan** again.

- A message asks you to discard the in-memory results.
- **No** leaves the tree, grids, and summary as they were.
- **Yes** clears them, then validates the path and starts a new scan. Summary returns through **Ready** into **Scanning (provisional totals)**.

Idle and **Failed before start** do not ask. You also cannot start a second scan while the first worker is still running.

### 8. Cancel

Use a larger folder than `standard-tree` so the scan lasts long enough to click **Cancel** (your user profile, or the generated tree in the next section).

1. Start the scan.
2. Click **Cancel**.

Immediately:

- Summary is **Cancelling (partial results retained)**.
- Status bar is **Cancelling — waiting for filesystem operation**.
- Scan and Cancel are both disabled. The window stays responsive.

When the worker stops:

- Summary is **Cancelled — partial results**.
- Logical total is labelled **(partial)**.
- Whatever was counted is still in the tree, grids, Issues, and CSV export. Export metadata says results are partial.

A cancel is cooperative. A stuck SMB call can sit on **Cancelling — waiting for filesystem operation** until Windows returns. There is no timeout you can set. Closing the window during a scan asks whether to cancel and close. **No** keeps the scan. **Yes** waits about five seconds, then signals the worker once more. If a network redirector never returns, ending the `pwsh` process is the remaining option. Help/About states that.

### 9. Bad paths (no scan starts)

Clear results if a previous scan is loaded, then try each of these and click **Scan**. Status should be **Failed before start**, with the reason in the status bar. Nothing is traversed.

| Input | Expected |
|-------|----------|
| Empty box | A message that a path is required |
| `docs` or any relative path | Rejected; the root must be an absolute local path or a UNC path |
| A folder that does not exist | Not-found message |
| `\\.\C:` | **PathUnsupported** |
| A directory symlink or junction used as the root | Rejected. Sapwood does not follow link reparse points. `tests\fixtures\path-validation\` can build a junction root via `Setup-PathValidationFixtures.ps1` |

A normal UNC path (`\\server\share\folder`) is valid when that share is already reachable as you. Type or paste it; **Browse** is for local folders. Sapwood does not ask for a password or list other shares. An inaccessible directory inside a scan is an **AccessDenied** issue, and its files are not counted as zero-byte successes.

### 10. Help/About diagnostics

On **Help/About**, click **Save diagnostics text…** and save a `.txt` file.

The file should include PowerShell version, language mode, apartment state, WPF load, allocated-size capability (**Unavailable**), scan state, queue limits, and the working-set / max-file caps. It must **not** list scanned file or folder paths. Use CSV export when you need paths. Overwrite of an existing diagnostics file asks Yes/No first.

### 11. Memory guard (optional)

Defaults are 2,000,000 file records and 1536 MiB working set. To see the guard on a tiny tree:

```powershell
pwsh.exe -NoProfile -STA -File .\Sapwood.ps1 -MaxFileRecords 2
```

Scan `standard-tree\tree` (4 files). The scan should stop as **Failed — partial results**, keep the rows already collected, and record a **ResourceLimit** issue. Logical totals are labelled **(partial)**.

## Headless scan (no window)

Same engine, no WPF, and STA is not required:

```powershell
pwsh.exe -NoProfile -File .\Sapwood.ps1 -Headless -RootPath .\tests\fixtures\standard-tree
```

One JSON object is printed. For that fixture expect `FileCount` **4**, `LogicalTotal` **397**, `IssueTotalCount` **0**, and `ScanState` **3** (Completed). The process exits **0**. `ScanGuid` is a new GUID each run.

`ScanState` numbers: 0 Idle, 1 Scanning, 2 Cancelling, 3 Completed, 4 CompletedWithIssues, 5 CancelledPartial, 6 FailedPartial, 7 FailedBeforeStart.

A bad root exits **1** with `ScanState` **7**. Example: `-RootPath .\does-not-exist`.

`SAPWOOD_TEST=1` is the same headless path. It is for test hosts, not for operators.

## Larger checks (when you want confidence, not every edit)

These are manual. CI uses smaller stand-ins.

**About 100,000 files.** From the repo root:

```powershell
pwsh.exe -NoProfile -File .\tests\fixtures\Generate-LargeTree.ps1
```

That writes `tests\fixtures\large-tree\tree`. The committed manifest expects logical total **12599823** and 100,000 files for the default layout. Scan that `tree` folder in the GUI, or:

```powershell
pwsh.exe -NoProfile -File .\Sapwood.ps1 -Headless -RootPath .\tests\fixtures\large-tree
```

Reference targets (measured, not a guarantee on every disk): under 512 MiB working set and at least 20,000 entries per second on a local SSD. Record the machine, PowerShell version, and numbers in a copy of `docs/validation-report-template.md` when you are doing a delivery run. `tests\Invoke-PerformanceBenchmark.ps1` prints JSON metrics; a full 100k run is manual (`docs/technical/performance-benchmark.md`).

**Cancel inside one huge directory.** Generate a flat folder of about 200,000 files with `tests\fixtures\Generate-FlatDir.ps1 -FileCount 200000`, scan it, and cancel. The UI should acknowledge cancel at once. The worker should stop within a couple of seconds when no filesystem call is stuck. Partial totals remain.

**Repeat scans.** Run several scans, close the window, and start again. The process should exit. A later launch should not keep growing without bound across fresh processes. Automated coverage is `tests\RepeatScan.Memory.Tests.ps1`.

**UNC.** Paste a share you can already read. Totals should match a local view of the same tree. Disconnecting the share mid-scan should surface an issue, not a silent empty folder.

**Dedup or DFS (server only).** On a Data Deduplication volume, files are still counted at their logical size and flagged non-link reparse. They are not skipped just because Windows marks them as reparse points. A DFS namespace used as the scan root should be recorded in your notes; a directory symlink or junction used as the root is rejected.

## Automated suite

From the repository root.

One Pester file (fast feedback while you are looking at one feature):

```powershell
pwsh.exe -NoProfile -STA -Command "Invoke-Pester -Path .\tests\M1.Scanner.Tests.ps1 -Output Detailed"
```

STA matters for any test that builds the WPF window (`UiPathInput`, `CancelUx`, `WpfXaml`, and most `tests\*.Tests.ps1` UI files). Headless scanner tests also run under `pwsh`; they do not need a logged-on desktop beyond what `pwsh` itself needs.

Skip the slower generator case inside the M1 file:

```powershell
pwsh.exe -NoProfile -STA -Command "Invoke-Pester -Path .\tests\M1.Scanner.Tests.ps1 -ExcludeTag Slow -Output Detailed"
```

Static contract check (no scan, well under a minute):

```powershell
pwsh.exe -NoProfile -Command "Invoke-Pester -Path .\tests\Compliance.Static.Tests.ps1 -Output Detailed"
```

Full pytest collection. It shells out to `pwsh` and Pester, and skips when `pwsh` is missing — but note that a Linux machine *with* `pwsh` is not a valid host: the bridges will run and fail, because the product needs WPF and a Windows desktop. Run them on Windows, or use `tools/check_repo.py` for the platform-independent checks:

```powershell
python -m pytest
```

Repository integrity gate (no PowerShell, no Windows, about a second). Run this before committing: script hygiene, the read-only/offline pattern contract, encoding policy, fixture byte totals, documentation links and `docs/function-reference.md` completeness.

```bash
python tools/check_repo.py --verbose
```

CI runs all three layers on every push and pull request ([.github/workflows/ci.yml](../.github/workflows/ci.yml)): this gate on Linux, and Pester, a `Parser::ParseFile` syntax check over every `.ps1` file, the pytest bridges and PSScriptAnalyzer on Windows. pytest runs only on Windows — GitHub's ubuntu runners have `pwsh`, so the bridges would execute rather than skip, and then fail on the missing WPF assemblies. The Rust edition is tested on Linux and Windows so the `#[cfg(windows)]` reparse-point branch is compiled.

Heavier files, if you run Pester across `tests\`:

| File | What it does |
|------|----------------|
| `tests\M1.Scanner.Tests.ps1` | Manifest totals, hidden/system, reparse skip, access denied. `-Tag Slow` builds a 2,500-file tree |
| `tests\CancelThroughput.Tests.ps1` | Headless cancel against a 5,000-file flat directory |
| `tests\RepeatScan.Memory.Tests.ps1` | Five headless scans and five window open/close cycles |
| `tests\GridMaterialization.Tests.ps1` | 10,000 grid rows against a 2-second wall-clock budget, measured best of three |
| `tests\Signing.Tests.ps1` | Windows-only AllSigned smoke with a temporary self-signed cert. Skips on GitHub Actions: publishing to the Root store raises a security dialog nobody can answer there |
| `tests\LargeTreeGuard.Tests.ps1` | Golden-manifest guard in `Generate-LargeTree.ps1`; builds a 40-file scratch tree |
| `tests\Invoke-PerformanceBenchmark.ps1` | Metrics script; the 100k tree is manual |

Three of these assert a wall-clock budget or a memory ceiling, and on a shared runner such a measurement is the runner's as much as the product's. CI run `47576978742` passed the 10,000-row grid sort in the Pester step and then measured 4.36s against its 2s budget in the pytest bridge, on the same machine minutes later. Budgets like that take the best of several attempts rather than a single cold one, and the published number in `docs/technical/grid-materialization.md` stays the budget — `tests/test_task28_grid_materialization.py` pins the two together.

A test that skips reports green, so CI names every skip in a `Pester skipped tests` annotation instead of only counting it. On `windows-latest` three tests skip: `PathValidation`'s directory-symlink root and `ReparsePolicy`'s symlink file, because the runner could not create a symbolic link, and `Signing`'s AllSigned integration test, for the dialog reason above. A skip you did not intend is usually a Discovery-phase variable that evaluated to null — see `AUDIT.md` sections 17 and 19.

`pytest.ini` keeps pytest from walking `tests\fixtures`, including any access-denied directories the fixtures create.

## Feature checklist

Use this as a pass list after a build you care about. Automated rows are the Pester file that already covers that behavior; still click through the GUI once on `standard-tree`.

| Feature | Pass when | Automated |
|---------|-----------|-----------|
| Preflight | 7.4+ STA FullLanguage opens the window; a bad host prints why and exits | `Preflight.Tests.ps1` |
| Browse and path rules | Local picker fills the box; relative, missing, device, and link roots fail before start; UNC can be pasted | `UiPathInput.Tests.ps1`, `PathValidation.Tests.ps1` |
| Scan and summary | Provisional totals while running; exact logical bytes and file count when done | `M1.Scanner.Tests.ps1`, `SummaryPanel.Tests.ps1` |
| Hidden and system files | Counted, not skipped | `M1.Scanner.Tests.ps1` |
| Tree | Lazy children; header shows subtree size; expanding does not rescan | `FolderTree.Tests.ps1` |
| Folder Details | Immediate children only; logical size descending, then name | `GridMaterialization.Tests.ps1` |
| Allocated size | Summary **Unavailable**, column hidden, tooltip present | `GridAllocatedColumn.Tests.ps1` |
| Largest Files | Top files by logical size; provisional label only while scanning | `LargestFilesView.Tests.ps1` |
| Issues | Category, path, message; reparse and access-denied show up; truncation is explicit | `IssuesView.Tests.ps1`, `M1.Scanner.Tests.ps1` |
| Cancel | Status changes immediately; ends **Cancelled — partial results** | `CancelUx.Tests.ps1` |
| New scan | Yes discards and scans; No keeps the previous results | `NewScanConfirm.Tests.ps1` |
| Close while scanning | No keeps working; Yes cancels, waits, then closes | `Shutdown.Tests.ps1` |
| Explorer and Copy Path | Selection enables both; file reveal or parent-folder fallback | `PathActions.Tests.ps1`, `ExplorerLauncher.Tests.ps1` |
| CSV | BOM, scope label, raw bytes, overwrite prompt, partial flag | `CsvExportIntegration.Tests.ps1`, `CsvFormat.Tests.ps1` |
| Help and diagnostics | Policy text; dump has capability and limits and no scanned paths | `HelpAbout.Tests.ps1`, `DiagnosticsDump.Tests.ps1` |
| Memory guard | Over the cap ends **Failed — partial results** with **ResourceLimit** | `MemoryGuard.Tests.ps1` |
| Headless JSON | `standard-tree` → 4 files, 397 bytes, exit 0 | `M1.Scanner.Tests.ps1` |

Out of scope for this edition, so do not file them as missing features: delete or move, duplicate finding, treemap, scan history, file-type breakdown, following symlinks and junctions, hard-link deduplication, and a real per-file allocated size.
