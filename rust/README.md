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
| `fileCount` / `folderCount` | Files and descendant folders found |
| `issueCount` | Unreadable directories, unreadable metadata, skipped links |
| `bytesOlderThanOneYear` | Logical bytes of files whose last write is at least one year old |
| `elapsedMs` / `filesPerSecond` | Worker-clock timing |
| `extensions` | Top 20 extensions by bytes (`extension`, `bytes`, `files`) |
| `keywordFolderHits` / `keywordFileHits` | Name matches per keyword, when `--keyword-file` is given |
| `snapshotPath` | Snapshot file written, if requested |

## Test

```bash
cd rust
cargo test
```
