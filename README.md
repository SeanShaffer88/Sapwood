# Sapwood

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![PowerShell 7.4+](https://img.shields.io/badge/PowerShell-7.4%2B-5391FE?logo=powershell&logoColor=white)](#requirements)
[![Windows x64](https://img.shields.io/badge/Windows-x64-0078D6?logo=windows&logoColor=white)](#requirements)

Sapwood is a read-only disk-usage explorer for Windows. It ships as one PowerShell script, `Sapwood.ps1`, with a WPF window. Point it at a local folder or a UNC path, watch totals build while the scan runs, then open the heavy folders in Explorer and clean them up there.

Logical size is the number Sapwood reports. Per-file allocated size is **Unavailable** in this edition: there is no approved managed API that can report it without compiling code or generating interop stubs. See [docs/allocation-feasibility.md](docs/allocation-feasibility.md).

This repository hosts two editions: the PowerShell edition (`Sapwood.ps1`, Phase 2 complete, tagged `ps-v*`) and the native Rust edition under [`rust/`](rust/) (headless scanner core, tagged `rust-v*`).

## What it can do

**Watch a tree fill in.** Totals update while the scan is still running. The folder tree shows each folder's subtree size and a percent-of-parent bar. Select a folder and Folder Details lists its children: logical size, share of the root, last write, bytes older than a year, and file and subfolder counts.

![Folder Details after a scan of C:\Windows. The tree shows subtree size and percent-of-parent bars. The grid lists child folders with logical size, percent of the root, last activity, and stale bytes.](assets/folder-details.png)

**Search by name.** Find looks for a substring in folder and file names. Keywords takes a list you paste or load, matches those words against names only, and ranks the folders where the names cluster. File contents are never read.

![Keywords tab matching installer and png against names under C:\Windows. The summary counts folder and file hits. Hotspot folders and the matching files are listed beside it.](assets/keywords.png)

**Hand the result off.** Open a path in Explorer, copy it, copy a short summary for a ticket, or export the current view or a selected subtree as CSV. Help/About saves a diagnostics file and a `.fsnap` snapshot. **Compare snapshots** opens a second window for two snapshot files, or a snapshot against the current scan.

**Scan without a window.** `-Headless` walks a root and writes one JSON summary to stdout. Add `-SnapshotPath` for a baseline file, or `-KeywordFile` for the same name match in the JSON.

### The window

Top: path box, **Browse**, **Recent** (this process only, 10 paths), **Scan**, **Cancel**.

Summary: state, logical size, file and folder counts, elapsed time and files/second from the worker clock, issue counts, who the scan is running as, and how much of the root is older than one year. Totals are marked provisional while the scan is running.

Left: a lazy folder tree. A folder with more than 2000 child folders shows an overflow placeholder.

Right, in tabs:

| Tab | What it shows |
| --- | --- |
| Folder Details | Immediate child folders and files of the selected folder |
| Largest Files | Top 1,000 files by logical size, kept in a heap during the scan |
| Issues | Bounded sample of problems, plus exact category counts |
| Extensions | Bytes and counts by extension: whole scan, this folder, or subtree |
| Find | Name substring search (at least 2 characters, first 1,000 hits) |
| Keywords | Paste or load a keyword list; per-keyword hit counts, folders ranked as name matches and hotspots, and matching files (names only, first 1,000 rows per list) |
| Top Folders | Folders with the most own bytes, the most own files, or that are empty |
| Help/About | Accounting policy, limits, capability, long-path hint, shortcuts |

Status bar: progress activity (indeterminate while scanning; there is no fake percent), **Open in Explorer**, **Show in tree**, **Copy Path**, **Copy list**, **Copy summary**, **Export CSV**, **Export subtree**.

Grids sort from a header click. The sort is done in code and reassigns `ItemsSource`. Double-click or Enter on a folder row selects it in the tree. The same gesture on a file row reveals it in Explorer.

### Keyboard shortcuts

Active on the main window. They stay inactive while a modal dialog or the Compare window has focus. Plain Ctrl+C remains the grid's cell copy.

| Key | Action |
| --- | --- |
| F5 | Scan, when Scan is enabled |
| Esc | Cancel, when Cancel is enabled |
| Ctrl+F | Focus the Find box |
| Ctrl+E | Open in Explorer |
| Ctrl+T | Show in tree |
| Ctrl+Shift+C | Copy Path |

### Scan states

`Idle`, `Scanning`, `Cancelling`, `Completed`, `CompletedWithIssues`, `CancelledPartial`, `FailedPartial`, `FailedBeforeStart`.

Cancel is cooperative. The UI acknowledges it immediately and may sit on **Cancelling — waiting for filesystem operation** while a synchronous call, often SMB, returns. Closing the window during a scan asks for confirmation, signals cancel, waits up to 5 seconds, then calls `BeginStop` once. A provider that never returns can still hold the process. Partial results stay, and they are labelled partial in the window and in exports.

Starting a new scan while results are loaded asks you to discard them. There is no separate Clear button.

## AI-assisted development

Sapwood was built with substantial help from AI coding agents, against a written specification and a large automated test suite. AI-assisted code can still be wrong. Read the accounting rules before you trust a total, and review `Sapwood.ps1` before you deploy it under a strict execution policy. The [MIT license](LICENSE) applies. There is no warranty.

## Requirements

- Windows x64 with an interactive desktop. The primary target is a Windows Server jump box with Desktop Experience, used over RDP. Windows 10 and 11 are the desktop test environments. ARM64 is untested.
- PowerShell **7.4 or later** (`pwsh`, .NET 8). The script does not download or install PowerShell. Windows PowerShell 5.1 cannot run the GUI.
- **FullLanguage**. Constrained Language mode blocks WPF and the scan worker.
- An **STA** thread for the window. Launch with `-STA` even when pwsh already defaults to STA.

Run unelevated. Sapwood uses the current user's ACLs. Inaccessible folders show up as issues.

On an isolated machine, set these **before** `pwsh` starts. They belong to the PowerShell host, and Sapwood does not set them:

```powershell
$env:POWERSHELL_UPDATECHECK = 'Off'
$env:POWERSHELL_TELEMETRY_OPTOUT = '1'
```

Sapwood itself does no telemetry, update check, service install, or registry change. The only network use it starts is filesystem access to a path you chose.

Hosts under WDAC, AppLocker, or `AllSigned` need an Authenticode signature your organization trusts. Signing is a deployment step. See [docs/signing.md](docs/signing.md).

## Run it

From the directory that contains the script:

```powershell
pwsh.exe -NoProfile -STA -File .\Sapwood.ps1
```

`-NoProfile` keeps profile scripts from changing language mode. Do not dot-source the script for normal use. Dot-sourcing loads the functions and does not open the window.

Headless scan (no WPF, STA not required):

```powershell
pwsh.exe -NoProfile -File .\Sapwood.ps1 -Headless -RootPath D:\Data
```

Optional baseline file after a headless scan. `-SnapshotPath` is honored only with explicit `-Headless`:

```powershell
pwsh.exe -NoProfile -File .\Sapwood.ps1 -Headless -RootPath D:\Data -SnapshotPath D:\Baselines\data.fsnap
```

Optional keyword triage in the same run. `-KeywordFile` is a plain text list, one keyword per line, matched against folder and file names only:

```powershell
pwsh.exe -NoProfile -File .\Sapwood.ps1 -Headless -RootPath D:\Data -KeywordFile .\sensitive-keywords.txt
```

`SAPWOOD_TEST=1` selects the same headless path. That switch is for test hosts.

### Parameters

| Parameter | Default | Purpose |
| --- | --- | --- |
| `-MaxFileRecords` | `2000000` | Stop the scan as partial when retained file records hit this cap |
| `-MaxWorkingSetMiB` | `1536` | Stop the scan as partial when `WorkingSet64` exceeds this size |
| `-Headless` | off | Scan without WPF and write one JSON summary to stdout |
| `-RootPath` | (none) | Scan root. Required with `-Headless` |
| `-SnapshotPath` | (none) | With explicit `-Headless`, write a `.fsnap` after traversal |
| `-KeywordFile` | (none) | With `-Headless`, match a keyword list against scanned names and add a `keywords` block to the JSON |

The two caps use `[ValidateRange(1, …)]`. An invalid value fails at parameter binding.

Headless JSON includes the scan id, state, file count, logical total, issue counts, UTC start and finish ticks, root age buckets, newest write tick, the extension rollup, and (with `-KeywordFile`) per-keyword hit counts plus capped folder and file match lists. Exit code `0` means the scan ran. Exit code `1` means the root failed before the walk (`FailedBeforeStart`). Field list: [docs/technical/headless-scan.md](docs/technical/headless-scan.md).

## Accounting

Logical bytes are the sum of `Length` on observed file entries. Counters are explicit `[long]` values. Folder totals include descendants. The folder count excludes the folder itself. Sizes display in binary units (KiB, MiB, GiB, TiB), and exports keep the raw byte counts.

- Link reparse points (a symbolic link or junction: `ReparsePoint` with a non-null `LinkTarget`) are skipped, recorded as `ReparseSkipped`, and not traversed. A scan root that is itself a link reparse point is rejected.
- Other reparse points (Data Deduplication, cloud placeholders, and similar providers) are counted at their logical length, may be traversed when they are directories, and are flagged `NonLinkReparse`.
- Hard links cannot be detected under this runtime. Each path is counted. Totals are path-based, not unique physical disk consumption.
- Hidden and system entries are counted. An access-denied directory is an issue, never a successful empty folder.
- The scan reads metadata only. It does not read file contents, and it does not promise that a provider will stay idle while metadata is enumerated.
- Results reflect a changing filesystem. They are not a snapshot in the Volume Shadow Copy sense.
- Compressed and sparse are flags and counts, so you can see where logical size is likely to overstate disk use. They are not an allocated-size estimate.

Age is measured from scan start, using `LastWriteTimeUtc` only:

| Bucket | Age |
| --- | --- |
| 0 | Under 30 days, including up to one day in the future |
| 1 | 30 days up to under 1 year |
| 2 | 1 year up to under 3 years |
| 3 | 3 years or older |
| Unknown | Missing timestamps, or more than one day in the future |

**Stale (>1y)** is buckets 2 and 3. **Last activity** is the newest write in buckets 0–3 under that folder. Unknown-only folders stay blank.

Extension rollup for one selected folder is computed when you ask for it, from that folder's file range. The whole-scan rollup is maintained by the worker. Very large own-file or subtree ranges show a truncation banner (100,000 own files, 200,000 subtree files) instead of walking an unbounded set on the UI thread.

Issue categories: AccessDenied, NotFoundDuringScan, EnumerationFailed, MetadataFailed, ReparseSkipped, AllocationUnavailable, PathUnsupported, ResourceLimit. The sample grid is capped (5,000). Category counts stay exact, and truncation is labelled.

## Exports and snapshots

Writes happen only where you pick a path, or where `-SnapshotPath` points.

- **CSV** is UTF-8 with BOM and CRLF. Timestamps are ISO 8601 with offset. Cells that would look like spreadsheet formulas are prefixed with a quote in the export only. The file records scan id, identity, clocks, state, partial flag, and accounting policy. Scope follows the active view, including compare and the selected subtree.
- **Keywords** export writes one table with a `Kind` column (`Keyword`, `Name match`, `Hotspot`, `File`) and records the keyword list and any selected filter in the preamble.
- **Copy summary** builds a short ticket block for the current scan.
- **Copy list** copies selected paths, or every path in the active grid, up to 100 lines.
- **Export subtree** writes folder totals for the selected folder and its descendants.
- A **`.fsnap` snapshot** stores folder totals and the extension summary. It is a baseline for compare. It is not a way to reopen the live tree, and it does not store every file. Encoding is UTF-8 BOM and CRLF. Snapshot cells are not formula-prefixed. Format: [docs/technical/snapshot-file.md](docs/technical/snapshot-file.md).
- **Diagnostics** is a plain-text dump of preflight, capability, scan state, clocks, and queue and memory figures. It omits scanned paths.

Explorer is launched with `ProcessStartInfo.ArgumentList`. Paths longer than 260 characters are refused with a message that offers Copy Path. Paths that Explorer mishandles (comma, quote, trailing space) fall back to opening the parent folder, with a notice.

## How the script is built

`Sapwood.ps1` is the whole product. There is no module, config file, or companion executable. Comment headers mark twelve sections:

1. requirements/preflight
2. constants and data contracts
3. scan-worker scriptblock
4. aggregation
5. queues/cancellation
6. WPF XAML
7. UI construction
8. event handlers
9. keyword search and discovery (names only; no file contents)
10. export
11. shutdown
12. entry point

`Invoke-SapwoodEntryPoint` is called at the bottom of the file. Headless mode runs the traversal on the caller thread. The GUI runs preflight, then `Application.Run` on the main window.

The UI thread owns every WPF object. One MTA runspace (`UseNewThread`) walks the tree. The worker scriptblock receives its inputs as arguments. It does not touch WPF, and it does not call functions by reaching back into the UI runspace. The script defines no PowerShell `class`. State is `List[T]`, `Dictionary`, `PriorityQueue`, `BlockingCollection`, and hashtables for the current grid page.

Traversal is an explicit stack. Each directory is listed once, with `EnumerationOptions` set so hidden and system files are included and access-denied directories are not treated as empty. The hot path uses `foreach`, not the pipeline. Full paths are rebuilt by walking parent indexes. They are not stored on every record.

Files that belong to one folder are one contiguous slice of the file lists, and immediate child folders are one contiguous slice of the folder lists. Those slices are recorded when enumeration of that folder starts. Readers use `Get-SapwoodOwnFileRange` and `Get-SapwoodChildFolderRange` instead of scanning every record. The UI copy lags the worker by up to one batch, so a reader stops when the parent index changes rather than trusting a count that may still be growing.

The worker emits batches on a bounded queue. A `DispatcherTimer` (about 200 ms) drains them with a per-tick budget. Tree nodes are created when you expand them. Grids materialize only the current page of rows.

Layout and the section map: [docs/technical/single-script-structure.md](docs/technical/single-script-structure.md).

On a 100,000-file local tree, a reference run on Windows 10 with PowerShell 7.6 measured about 43,000 entries per second and about 200 MiB peak working set. The published targets are at least 20,000 entries per second and under 512 MiB for that shape of tree. Those are measurements on one machine, not a guarantee. See [docs/technical/performance-benchmark.md](docs/technical/performance-benchmark.md).

## Function reference

Every function in `Sapwood.ps1` is listed once in [docs/function-reference.md](docs/function-reference.md), grouped by the section or feature area that specifies it. Each row names the role and links to the technical note that specifies it.

## Documentation

[docs/index.md](docs/index.md) is the map. Start here:

| You want | Read |
| --- | --- |
| Every function in `Sapwood.ps1` | [docs/function-reference.md](docs/function-reference.md) |
| Launch, offline host settings, permissions, cancel behavior | [docs/usage-guide.md](docs/usage-guide.md) |
| Click-through of the window and the fixtures | [docs/manual-testing.md](docs/manual-testing.md) |
| Signing | [docs/signing.md](docs/signing.md) |
| Why allocated size is Unavailable | [docs/allocation-feasibility.md](docs/allocation-feasibility.md) |
| Approved runtime assumptions | [docs/m0-assumptions.md](docs/m0-assumptions.md) |
| Phase 1 requirements | [docs/prd.md](docs/prd.md) |
| Phase 2 requirements | [docs/prd-phase-2.md](docs/prd-phase-2.md) |
| Per-feature implementation notes | [docs/technical/](docs/technical/) |

Phase 1 still holds: one script, read-only scans, logical-size accounting, the compact model, one worker, and Unavailable allocated size. Phase 2 adds the operator workflow on top of that. It does not add deletion, duplicate finding, a treemap, content hashing, a second scan worker, or allocated-size interop.

## Tests

Small fixtures under `tests/fixtures/` have expected logical totals. The 100,000-file tree and the flat 5,000-file directories are generated and are not in git. Rebuild them with:

```powershell
pwsh.exe -NoProfile -File .\tests\fixtures\Generate-LargeTree.ps1
pwsh.exe -NoProfile -File .\tests\fixtures\Generate-FlatDir.ps1 -OutputDirectory .\tests\fixtures\flat-dir-5000 -FileCount 5000
```

`Generate-LargeTree.ps1` refuses non-default parameters against `tests/fixtures/large-tree/`, because the `expected-logical.json` there is the committed golden total that four suites compare against. Pass `-OutputDirectory` to build a scratch tree, or `-Force` to overwrite the golden manifest deliberately.

Pester 5 runs individual files, for example:

```powershell
Invoke-Pester -Path .\tests\Compliance.Static.Tests.ps1
```

From the repo root, the Python drivers run the same Pester files:

```powershell
python -m pytest
```

`pytest.ini` does not recurse into `tests/fixtures`. Hands-on checks, fixture totals, and which suites are slow are in [docs/manual-testing.md](docs/manual-testing.md) and [tests/README.md](tests/README.md).

The structural checks that need neither Windows nor PowerShell — script hygiene, the read-only/offline pattern contract, encoding policy, fixture byte totals, and documentation integrity — run through one gate:

```bash
python -m pip install -r requirements-dev.txt
python tools/check_repo.py
```

All three layers run in CI on every push and pull request. [.github/workflows/ci.yml](.github/workflows/ci.yml) runs the Pester suites, the PowerShell parser check, the pytest bridges and PSScriptAnalyzer on Windows; `cargo test` on Linux and Windows; and the repository integrity gate on Linux. The pytest bridges run on Windows only: GitHub's ubuntu runners have `pwsh`, so they would execute instead of skipping and then fail on the missing WPF assemblies. **All 86 suites run green on Pester 5.** On `windows-latest` with PowerShell 7.6.10 and Pester 5.9.2, CI run `47575216019` discovered 392 tests, passed 389, failed none and skipped three. They had been written for Pester 4 semantics — top-level dot-sourcing, top-level variables and helper functions, dash-less `Should` — and had never been executed on any machine, so Pester 5 ran file-level code during Discovery only and every suite failed with `CommandNotFoundException` or a null path. The migration moved each suite's header into a file-level `BeforeAll`, dashed 1,653 assertions, and kept the data that a `-Skip:`, `-Tag:` or `-ForEach:` reads at file level, because Pester evaluates those during Discovery too. `tests/test_task50_ci_workflow.py` enforces all three conventions, and `AUDIT.md` sections 15 to 19 record the evidence.

## Roadmap

- **PowerShell edition** — Phase 1 and Phase 2 are complete and tagged `ps-v1.0.0`. Next: validation reports on real server hardware ([docs/validation-report-template.md](docs/validation-report-template.md)) and fixes from user reports.
- **Rust edition** — `rust-v0.1.0` ships the headless scanner core. Next: a Windows GUI front end over the same scanner core, and snapshot comparison against the PowerShell edition's `.fsnap` format (today the Rust `--snapshot-path` writes its own JSON; see the differences table in [rust/README.md](rust/README.md)).
- **Both editions** — CI now runs on every push and pull request ([.github/workflows/ci.yml](.github/workflows/ci.yml)): Pester, the PowerShell parser check and the pytest bridges on Windows; `cargo test` on Linux and Windows; the repository integrity gate on Linux. Next: work down the PSScriptAnalyzer and `cargo fmt`/`clippy` baselines until those report-only steps can block, and see whether the single-file authoring layout needs to change ([docs/technical/single-file-maintainability.md](docs/technical/single-file-maintainability.md)).

## License

[MIT](LICENSE). Copyright (c) 2026 Sapwood contributors.
