# Issues tab (bounded sample and path detail)

The **Issues** tab surfaces the issue store’s **bounded detailed sample** on the UI thread while **exact category totals** appear in the summary strip. Store semantics and caps are in `docs/technical/issue-store.md`; sample deltas arrive on the drain tick via `docs/technical/ui-queue-drain.md`.

## UI elements

| Control | Role |
|---------|------|
| `SummaryIssuesText` | Summary row: total issues plus per-category counts (`Get-SapwoodIssueCategoryCountsSummaryText`) |
| `IssuesTruncationBannerText` | Visible when `UiIssuesIsTruncated`; text from `Get-SapwoodIssuesTruncationBannerText` |
| `IssuesGrid` | Columns: Timestamp, Category, Operation, Path, Message (bindings in `Initialize-SapwoodMainWindowDataGridBindings`) |
| `IssuesPathDetailText` | Full path for the selected grid row (`Update-SapwoodIssuesPathDetail` on grid `SelectionChanged`) |

Root validation failures (`FailedBeforeStart`) still populate `IssuesGrid` with a single row when `IssueCategory` is set (`Set-SapwoodUiScanRootValidationFeedback`).

## Window.Tag issue fields

| Key | Role |
|-----|------|
| `UiIssueSamples` | Append-only list of issue sample hashtables from worker batches |
| `UiIssueTotalCount` | Latest exact total from batch `Counts.IssueCount` |
| `UiIssueCategoryCounts` | Hashtable `byte` category id → count from `Counts.IssueCategoryCounts` |
| `UiIssuesIsTruncated` | From `Counts.IssuesIsTruncated` |
| `UiIssuesMaxSampleSize` | From `Counts.IssuesMaxSampleSize` (default cap `SapwoodIssueSampleCap`) |
| `LastIssuesSignature` | Signature for `Set-SapwoodGridItemsSourceIfChanged` |

## APIs

| Function | Role |
|----------|------|
| `Get-SapwoodIssuesUiModel` | Test-friendly snapshot: `Rows`, `RowCount`, `CategorySummary`, `TruncationBanner`, `IsTruncated` from an issue store |
| `Get-SapwoodIssuesGridRowsFromStore` | Materialize grid rows from parallel sample lists on a store |
| `Get-SapwoodIssuesGridRowsFromSamples` | Same row shape from `UiIssueSamples` |
| `Get-SapwoodIssuesGridSignature` | Samples + category counts + total + truncation for grid refresh |
| `Update-SapwoodIssuesGrid` | Refresh grid, banner, and path detail when signature changes |
| `Get-SapwoodIssueStoreCountsForBatch` | Worker `Counts` payload: files/folders/root logical plus `IssueCount`, `IssueCategoryCounts`, `IssuesIsTruncated`, `IssuesMaxSampleSize` |
| `Test-SapwoodUiIssuesTabIsSelected` | True when the selected tab header starts with `Issues` |

Grid rows are `pscustomobject` instances with `Timestamp` (`Format-SapwoodIssueTimestampDisplay`), display category name, operation, path, and message.

## Worker and drain

The worker appends new sample rows to each batch from `IssueCursor` through the current sample count. Batches also flush when **issue totals change** even if the sample list did not grow (sample cap), so truncation and summary counts stay current.

On each drain tick, `Update-SapwoodUiDrainSummary` applies the latest `Counts` to `SummaryIssuesText` through `Update-SapwoodUiIssueSummaryFromCounts`. `Update-SapwoodIssuesGrid` runs when new issue samples were added or when `Counts` updated issue metadata.

`DetailViewsTabControl` `SelectionChanged` refreshes **Largest Files** or **Issues** only for the active tab (captured `${function:...}` delegates), avoiding a forced Largest Files materialization when switching to Issues without model data.

## New scan reset

`Start-SapwoodUiHostedScan` clears `UiIssueSamples`, issue count/category/truncation tag fields, `LastIssuesSignature`, `IssuesGrid.ItemsSource`, sets `SummaryIssuesText` to `0`, and hides the truncation banner.

## Tests

`tests/IssuesView.Tests.ps1` (STA): ten sample rows from a store, truncation banner when capped, path detail TextBlock on selection. Pytest bridge: `tests/test_task31_issues_view.py` — contract checks that every function in the API table above is defined, that `Get-SapwoodIssuesUiModel` builds its rows through `Get-SapwoodIssuesGridRowsFromStore` so the suite asserts the shape the UI actually displays, that the drain tick and the tab handler both refresh the grid, that the truncation banner is updated wherever issue state changes, and that a new scan resets it — plus a Pester runner for the suite.
