# Sapwood fork roadmap

This fork of [Sapwood](https://github.com/OlaProeis/Sapwood) shows disk use as a Windows treemap. The [usage guide](README.md) describes the read-only PowerShell edition. Looking at a folder does not delete its contents.

## Next

- Keep the scan read-only. Check large folders, folders the user cannot open, and paths that point to another location.
- Verify totals and cancellation on Windows with safe sample trees.
- Reconcile the [open audit changes](https://github.com/SeanShaffer88/Sapwood/pull/3) with the current default branch before accepting them.

Keep the PowerShell and Rust editions separate when describing what was tested.
