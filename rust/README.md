# Sapwood — native Rust edition

This directory is the native Rust edition of Sapwood, living in the same repository as the PowerShell edition. The initial release is the **headless scanner core**: a single static binary that walks a folder tree and prints one JSON summary. There is no GUI in this drop; a Windows GUI can be layered on top of the same scanner core later.

Like the PowerShell edition, the scan is read-only: it never deletes or modifies scanned content, never follows symbolic links or junctions, and sends no telemetry.

## Build

```bash
cd rust
cargo build --release
```

No external crates are used; the binary depends only on the Rust standard library.

## Run

```bash
sapwood-rs --root D:\Data
sapwood-rs --root /mnt/share --snapshot-path baseline.json --keyword-file keywords.txt
```

Output is one JSON object on stdout:

| Field | Meaning |
| --- | --- |
| `root` | Scanned root path |
| `state` | `Completed`, `CompletedWithIssues`, or `FailedBeforeStart` |
| `logicalBytes` | Sum of file lengths |
| `fileCount` / `folderCount` | Files and descendant folders found (the root itself is not counted as a folder) |
| `issueCount` | Unreadable directories, unreadable entries, unreadable metadata, skipped links |
| `bytesOlderThanOneYear` | Logical bytes of files whose last write is at least one year old |
| `elapsedMs` / `filesPerSecond` | Worker-clock timing |
| `extensions` | Top 20 extensions by bytes (`extension`, `bytes`, `files`) |
| `keywordFolderHits` / `keywordFileHits` | Name matches per keyword, when `--keyword-file` is given |
| `snapshotPath` | Snapshot file written, if requested |
| `failureReason` | Operator-facing reason when `state` is `FailedBeforeStart`; otherwise `null` |

### Link handling

A `--root` that is itself a symbolic link, junction, or mount point is **rejected**, not resolved: the scan reports `state: FailedBeforeStart` with a `failureReason`, prints the reason on stderr, and exits `1`. This matches the PowerShell edition, which refuses a link root during path validation. Links found *inside* the tree are skipped, counted in `issueCount`, and contribute nothing to `logicalBytes`, `fileCount`, `folderCount`, or the keyword hits — so a skipped link can never also appear as a match.

Because a skipped entry never produces a keyword hit, `keywordFileHits` and `keywordFolderHits` describe only content that was actually counted.

## Differences from the PowerShell edition

The two editions share the read-only, logical-size, never-follow-links model, but they are **not** output-compatible. Do not diff a Rust summary against a PowerShell snapshot and treat the deltas as real changes. Known differences:

| Aspect | PowerShell edition (`Sapwood.ps1`) | Rust edition (this directory) |
| --- | --- | --- |
| Age buckets | Five: `<30d`, `30d–1y`, `1y–3y`, `>3y`, `Unknown` (30/365/1095-day boundaries, with tolerance for future timestamps) | One figure, `bytesOlderThanOneYear`, at a fixed 365-day year; no `Unknown` bucket |
| Reparse points | Link reparse points → `ReparseSkipped`: not traversed, not counted. Non-link reparse points → counted using `Length` and flagged `NonLinkReparse`; a non-link reparse *directory* may be traversed | Symbolic links always skipped. On Windows, **directory** reparse points (junctions, mount points) are skipped too. **File** reparse points (Data Deduplication, Cloud Files placeholders) are counted with their logical length, like `NonLinkReparse`, but are not flagged. Residual difference: a directory reparse point with no link target is traversed by the PowerShell edition and skipped here |
| Extension keys | Normalised by `Get-SapwoodFileExtensionKey`: dotless and leading-dot names → `none`; over-length or control-character extensions → `other`; full rollup retained | `Path::extension()` on the lower-cased name: a name ending in `.` produces an empty-string key instead of `none`; no length or control-character normalisation; output truncated to the top 20 by bytes |
| Issue reporting | Eight named categories (AccessDenied, NotFoundDuringScan, EnumerationFailed, MetadataFailed, ReparseSkipped, AllocationUnavailable, PathUnsupported, ResourceLimit) with a per-issue record (path, operation, message) | One undifferentiated `issueCount`; no per-issue detail |
| Guardrails | `MaxFileRecords` (2,000,000), `MaxWorkingSetMiB` (1536), cooperative cancellation, UNC validation, long-path policy hint | None. No cancellation and no record cap — the cap is unnecessary here because no per-file records are retained, only aggregates |
| Snapshot file | Versioned `.fsnap` written through a save dialog (UTF-8 with BOM, CRLF), readable back by the app | `--snapshot-path` writes the same JSON summary that goes to stdout; it is not a `.fsnap` and the PowerShell edition will not open it |
| UNC and long paths | Root normalisation and validation, plus a host long-path policy hint | Path handed to the OS as given; no normalisation, validation, or policy hint |
| Allocated size | `Unavailable`, with `AllocationUnavailable` surfaced as an issue category | Not reported at all |

Shared by both editions, and by design: logical size only, hard-linked paths counted once per path (totals are not unique physical consumption), hidden and system entries counted normally, and the root folder excluded from the folder count reported to the operator. (The PowerShell edition's internal model still holds the root at folder index 0, so its compact model and per-folder `SubtreeFolderCount` cells are root-inclusive by design; the summary subtracts it. The Rust edition never stores the root as a folder.)

## Test

```bash
cd rust
cargo test
```

The suite covers totals and extension rollup, keyword bucketing, link skipping, the link-root rejection, and the `FailedBeforeStart` reason field. Link tests are `#[cfg(unix)]` because creating a symbolic link on Windows needs a privilege the CI runner may not hold; the Windows junction path in `is_link` is exercised by the reparse-attribute check and by the PowerShell edition's fixtures.
