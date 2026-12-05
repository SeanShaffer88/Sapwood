# Function reference

Every `function` in `Sapwood.ps1` is listed below exactly once, grouped by the area that specifies it. Group names follow the script's `# Section:` banners, with one merge: the functions in the script's *keyword search and discovery* section are Find/Keywords tab handlers, so they are documented inside **Event handlers**. Rows follow script order in every group except **Event handlers**, which is ordered by feature cluster so that each cluster sits under the technical notes that specify it. The linked document is where the behavior is specified. Test names in those documents are the Pester and pytest files that lock the contract.

Product overview, how to run the tool, and the accounting rules: [../README.md](../README.md).

### Requirements and preflight

[docs/technical/preflight.md](technical/preflight.md)

| Function | Role |
| --- | --- |
| `Get-SapwoodLongPathPolicyHint` | Read `LongPathsEnabled` and return the Help text. Does not change policy. |
| `Invoke-SapwoodPreflight` | Require PowerShell 7.4+, FullLanguage, STA (unless skipped), and the four WPF assemblies. Exit 1 with a readable message on failure. |

### Constants and data contracts

[docs/technical/constants-and-contracts.md](technical/constants-and-contracts.md) · [docs/technical/ui-scan-state-machine.md](technical/ui-scan-state-machine.md) · [docs/technical/path-validation.md](technical/path-validation.md)

| Function | Role |
| --- | --- |
| `Get-SapwoodScanStateValues` | Return the eight scan-state bytes. |
| `Test-SapwoodScanStateIsTerminalWithResults` | True for completed, completed-with-issues, cancelled-partial, and failed-partial. |
| `Get-NextScanState` | Pure transition from the current state and a UI event token. |
| `Get-SapwoodIssueCategoryValues` | Return the eight issue-category bytes. |
| `Format-SapwoodBinarySize` | Format a byte count in KiB/MiB/GiB/TiB. |
| `Test-SapwoodUncPath` | True when the path is a UNC root. |
| `Test-SapwoodAbsoluteScanRootPathFormat` | Accept an absolute local path or a UNC path. |
| `ConvertTo-SapwoodAbsoluteScanRootPath` | Normalize the operator's path before validation. |
| `Invoke-SapwoodValidateScanRoot` | Resolve the root, reject missing, inaccessible, and link-reparse roots, and return `FailedBeforeStart` when the scan must not start. |

### Scan worker

[docs/technical/reparse-policy.md](technical/reparse-policy.md) · [docs/technical/directory-enumeration.md](technical/directory-enumeration.md) · [docs/technical/scan-traversal.md](technical/scan-traversal.md) · [docs/technical/top-files-heap.md](technical/top-files-heap.md) · [docs/technical/memory-guard.md](technical/memory-guard.md) · [docs/technical/headless-scan.md](technical/headless-scan.md) · [docs/technical/headless-snapshot-path.md](technical/headless-snapshot-path.md) · [docs/technical/scan-worker-runspace.md](technical/scan-worker-runspace.md)

| Function | Role |
| --- | --- |
| `Test-SapwoodFileSystemEntryContainer` | True when the entry is a directory. |
| `Process-ReparseMetadata` | Distinguish link reparse points from non-link reparse points, set flags, and emit skip or metadata issues. |
| `Enumerate-DirectoryStack` | Iterative directory walk with explicit `EnumerationOptions`. |
| `Get-SapwoodEnumerationFailureCategory` | Map an enumeration exception to an issue category. |
| `Get-SapwoodTopFilesHeapPriority` | Priority key for the largest-files min-heap. |
| `New-SapwoodTopFilesHeap` | Create the top-1,000 heap and its admission threshold. |
| `Update-SapwoodTopFilesAdmissionState` | Refresh the threshold after a heap change. |
| `Test-SapwoodTopFilesCandidateBeatsWorst` | True when a file is large enough to enter the heap. |
| `Add-SapwoodTopFilesCandidate` | Insert a file index and evict the current smallest when over cap. |
| `Get-SapwoodTopFilesSnapshot` | Copy heap indexes and sort them for the UI. |
| `Get-SapwoodTopFilesHeapCount` | Current number of files retained in the heap. |
| `New-SapwoodMemoryGuardState` | Hold the record cap, working-set cap, and trip flag. |
| `Invoke-SapwoodMemoryGuardTrip` | Mark the scan `FailedPartial` and record a `ResourceLimit` issue. |
| `Test-SapwoodMemoryGuardFileRecordLimit` | Trip when retained file records exceed `-MaxFileRecords`. |
| `Test-SapwoodMemoryGuardWorkingSetSample` | Sample `WorkingSet64` on the check interval and trip when over `-MaxWorkingSetMiB`. |
| `Test-SapwoodMemoryGuardAfterBatch` | Re-check the guard after a batch is built. |
| `Invoke-SapwoodScanTraversal` | The scan. One listing per directory, compact-model records, reparse policy, age, extension rollup, cancellation, and close-time rollup. |
| `Invoke-SapwoodHeadlessScan` | Validate a root and run traversal on the caller thread. Returns the model, issues, and state. |
| `Resolve-SapwoodHeadlessRootPath` | Resolve a relative path, and scan `tree/` when the path is a fixture package. |
| `New-SapwoodHeadlessScanResultSummary` | Shape the JSON summary hashtable. |
| `Write-SapwoodHeadlessSnapshotIfRequested` | Write `-SnapshotPath` after traversal and record `snapshotPath` or `snapshotError`. |
| `Get-SapwoodHeadlessKeywordReport` | Read `-KeywordFile`, match names, and shape the `keywords` block or `keywordsError`. |
| `Invoke-SapwoodHeadlessEntryPoint` | CLI headless path: relaxed preflight, scan, JSON on stdout, exit code. |
| `New-SapwoodScanWorkerTerminal` | Terminal message the UI drain uses to finish a scan. |
| `Invoke-SapwoodScanWorkerCore` | Worker body: traversal, batches, terminal state. No WPF. |
| `Start-SapwoodScanWorker` | Open the MTA runspace and start the worker. |
| `Wait-SapwoodScanWorker` | Wait for the worker and dispose the runspace. |

### Aggregation

[docs/technical/compact-model.md](technical/compact-model.md) · [docs/technical/compact-model-slice-lists.md](technical/compact-model-slice-lists.md) · [docs/technical/compact-model-age-lists.md](technical/compact-model-age-lists.md) · [docs/technical/extension-rollup.md](technical/extension-rollup.md) · [docs/technical/age-bucketing.md](technical/age-bucketing.md) · [docs/technical/subtree-rollup.md](technical/subtree-rollup.md) · [docs/technical/subtree-newest-utc-ticks.md](technical/subtree-newest-utc-ticks.md) · [docs/technical/path-reconstruction.md](technical/path-reconstruction.md) · [docs/technical/slice-range-helpers.md](technical/slice-range-helpers.md) · [docs/technical/path-resolution.md](technical/path-resolution.md) · [docs/technical/allocation-capability.md](technical/allocation-capability.md) · [docs/technical/issue-store.md](technical/issue-store.md)

| Function | Role |
| --- | --- |
| `New-SapwoodCompactModel` | Allocate the parallel folder and file lists, including slice starts and age buckets. |
| `GetFolderCount` | `FolderNames.Count`. |
| `GetFileCount` | `FileNames.Count`. |
| `Test-SapwoodFolderIndex` | True when the index is inside the folder lists. |
| `Test-SapwoodFileIndex` | True when the index is inside the file lists. |
| `AddFolder` | Append one folder record and increment the parent's child-folder count. |
| `AddFile` | Append one file record under its parent folder. |
| `Get-SapwoodFileExtensionKey` | Extension key for rollup, including the empty-extension bucket. |
| `Initialize-SapwoodWorkerExtensionRollup` | Create the worker's extension byte and count dictionaries. |
| `Add-SapwoodExtensionRollupFile` | Add one file's logical bytes into the worker rollup. |
| `Add-SapwoodFolderOwnFileAggregate` | Add own-file bytes, counts, age bucket, and newest-write tick on ingest. |
| `Invoke-SapwoodCloseFolderRollup` | Propagate a closed folder's subtree totals into its parent. Own bytes are not added twice. |
| `Join-SapwoodReconstructedPathSegment` | Join a parent path and a name, with UNC and drive rules. |
| `Get-FolderPath` | Rebuild a folder's full path from parent indexes. |
| `Get-FilePath` | Rebuild a file's full path from its parent folder. |
| `Get-SapwoodOwnFileRange` | `(start, length)` of a folder's own files, using the reader rule. |
| `Get-SapwoodChildFolderRange` | `(start, length)` of a folder's immediate child folders. |
| `Test-SapwoodResolvedPathsEqual` | Ordinal path compare used while resolving a path to an index. |
| `Split-SapwoodRelativePathSegmentsUnderScanRoot` | Split a path into segments under the scan root. |
| `New-SapwoodPathResolutionFailure` | Failure object when a path does not resolve. |
| `Resolve-SapwoodPathToFolderIndex` | Walk slice ranges from an absolute path to a folder or file index. No full-path map. |
| `Get-AllocationCapability` | Report Unavailable or Available. This edition returns Unavailable. |
| `Test-SapwoodStoredAllocatedBytesKnown` | True when a stored allocated value is a real byte count. |
| `Resolve-SapwoodProviderAllocatedBytesForStorage` | Run the per-file provider. The default provider returns unknown. |
| `Get-SapwoodFileAllocatedBytes` | Nullable allocated bytes for one file index. |
| `AddFileWithResolvedAllocation` | `AddFile` plus the allocation provider result. |
| `Add-SapwoodAllocationUnavailableIssueForFile` | Record an allocation issue for one file when the capability is only partly available. Not used per file while the capability is globally Unavailable. |
| `Get-SapwoodFolderOwnAllocatedTotals` | Own-file allocated sum and coverage for one folder. |
| `New-SapwoodScanSummaryDto` | Summary object for logical, allocated, and coverage figures. |
| `Update-SapwoodScanSummaryAllocation` | Fill allocated totals without substituting logical size for unknown values. |
| `New-SapwoodIssueStore` | Bounded sample list plus an exact category-count dictionary. |
| `Get-SapwoodIssueSampleCount` | How many detailed issues are retained. |
| `Get-SapwoodIssueTotalCount` | Exact issue count, including those past the sample cap. |
| `Add-SapwoodIssue` | Append a sample row when under the cap, and always increment the category count. |
| `Get-SapwoodIssueCategoryCountsSnapshot` | Copy category counts for a batch or the UI. |
| `Get-SapwoodIssueStoreCountsForBatch` | Category counts and the truncation flag for one batch payload. |
| `Add-SapwoodExtensionRollupToBatchCounts` | Copy the worker rollup into a batch on the publish interval. |
| `Convert-SapwoodExtensionRollupBytesDictionaryToHashtable` | Dictionary to hashtable for batch and JSON output. |
| `Convert-SapwoodExtensionRollupCountsDictionaryToHashtable` | Same conversion for extension counts. |

Slice recording and the worker requeue (`PendingFolders`, open folder, parent on close) are part of `Invoke-SapwoodScanTraversal` and `Invoke-SapwoodScanWorkerCore`. See [docs/technical/enumerate-slice-starts.md](technical/enumerate-slice-starts.md), [docs/technical/worker-folder-requeue.md](technical/worker-folder-requeue.md), and [docs/technical/slice-requeue-acceptance.md](technical/slice-requeue-acceptance.md).

### Queues and cancellation

[docs/technical/scan-result-queue.md](technical/scan-result-queue.md) · [docs/technical/ui-queue-drain.md](technical/ui-queue-drain.md)

| Function | Role |
| --- | --- |
| `New-SapwoodHeapSnapshotThrottle` | Decide how often a batch carries a fresh largest-files snapshot. |
| `Update-SapwoodHeapSnapshotThrottle` | Advance that cadence after a batch. |
| `New-SapwoodScanBatch` | One worker batch: list deltas, counts, clocks, and optional rollup. |
| `New-SapwoodScanResultQueue` | Bounded `BlockingCollection` with entry and byte caps. |
| `Add-SapwoodScanResultBatch` | Enqueue with timeout and cancellation so backpressure observes Cancel. |
| `Receive-SapwoodScanResultBatch` | Dequeue one batch for the UI drain. |

### WPF XAML

[docs/technical/main-window-xaml.md](technical/main-window-xaml.md)

| Function | Role |
| --- | --- |
| `Get-SapwoodMainWindowXaml` | Embedded main-window markup: toolbar, tree, tabs, grids, status bar. |
| `Get-SapwoodCompareWindowXaml` | Markup for the compare-snapshots window. |

### UI construction

[docs/technical/ui-shell-boot.md](technical/ui-shell-boot.md) · [docs/technical/ui-scan-smoke.md](technical/ui-scan-smoke.md)

| Function | Role |
| --- | --- |
| `New-SapwoodMainWindow` | Parse the XAML, bind columns, and build the window object. |
| `Invoke-SapwoodGuiEntryPoint` | Show the window and run `Application.Run` on the STA thread. |
| `Invoke-SapwoodAutoScanSmokeWatch` | Test hook used when `SAPWOOD_AUTO_SCAN` is set. |
| `Update-SapwoodAutoScanSmokeWatch` | Emit `SAPWOOD_AUTO_SCAN_RESULT` when the automated scan finishes. |

### Event handlers

The UI section is most of the file. Subsections below match the technical docs.

#### Window context, scan state, recent paths

[docs/technical/ui-scan-state-machine.md](technical/ui-scan-state-machine.md) · [docs/technical/scan-progress-bar.md](technical/scan-progress-bar.md) · [docs/technical/recent-scan-paths.md](technical/recent-scan-paths.md) · [docs/technical/new-scan-confirm.md](technical/new-scan-confirm.md) · [docs/technical/cancel-ux.md](technical/cancel-ux.md) · [docs/technical/ui-path-input.md](technical/ui-path-input.md)

| Function | Role |
| --- | --- |
| `Get-SapwoodMainWindowNamedElement` | `FindName` helper for a required control. |
| `Get-SapwoodAllocationColumnUnavailableToolTip` | Tooltip used while allocated size is Unavailable. |
| `Get-SapwoodMainWindowDataGridAllocatedColumn` | The Allocated column on a grid. |
| `Set-SapwoodDataGridTextColumnBinding` | Bind one text column to a row property. |
| `Initialize-SapwoodMainWindowDataGridBindings` | Create and bind every main-window grid column. |
| `Get-SapwoodHelpAboutTextResource` | Static Help/About template. |
| `Get-SapwoodHelpAboutAgePolicyText` | Age and last-activity policy block. |
| `Get-SapwoodHelpAboutPhase2UiText` | Phase 2 operator copy: own versus subtree, Find, snapshots, compare. |
| `Get-SapwoodHelpAboutText` | Compose Help text with capability, tested versions, identity, and the long-path hint. |
| `Update-SapwoodHelpAboutPresentation` | Push that text into the Help tab. |
| `Update-SapwoodMainWindowAllocatedColumnPresentation` | Collapse the Allocated column and set its tooltip when the capability is Unavailable. |
| `Initialize-SapwoodWindowUiScanContext` | Create `Window.Tag`: state, model lists, selection, recent paths. |
| `Get-SapwoodWindowUiScanContext` | Read that context back. |
| `Get-SapwoodUiScanControlEnablement` | Which of Scan, Cancel, and the path box are enabled. |
| `Add-SapwoodRecentScanRootPath` | Insert a root into the in-memory MRU when a scan actually starts. Cap 10. |
| `Update-SapwoodRecentPathsComboBox` | Refresh the Recent dropdown. |
| `Invoke-SapwoodUiHandleRecentScanRootSelection` | Choosing a recent path fills the box and does not start a scan. |
| `Get-SapwoodUiScanStatePresentation` | Labels and progress-bar mode for the current state. |
| `Update-SapwoodUiScanStatePresentation` | Apply those labels, including provisional wording and the indeterminate bar. |
| `Invoke-SapwoodUiTransitionScanState` | Apply `Get-NextScanState` and refresh enablement. |
| `Invoke-SapwoodUiPromptDiscardScanResults` | Confirm before a new scan throws away loaded results. |
| `Invoke-SapwoodUiHandleCancelScan` | Signal the shared cancellation token. The button does not block. |
| `Test-SapwoodUiScanStateRequiresDiscardConfirm` | True when the loaded state has results worth confirming. |
| `Clear-SapwoodUiInMemoryScanResults` | Drop UI lists, tree, and grids before the next worker starts. |
| `Invoke-SapwoodShowOpenFolderDialog` | WPF `OpenFolderDialog` for a local folder. |
| `Set-SapwoodUiScanRootValidationFeedback` | Status and issue text when the root is rejected. |
| `Invoke-SapwoodUiHandleBrowseForScanRoot` | Browse button. |
| `Invoke-SapwoodUiHandleScanRootValidation` | Validate the box before a scan starts. |

#### Issues view

[docs/technical/issues-view.md](technical/issues-view.md)

| Function | Role |
| --- | --- |
| `Get-SapwoodIssueCategoryDisplayName` | Category byte to a label. |
| `Format-SapwoodIssueTimestampDisplay` | Local time for an issue row. |
| `Get-SapwoodIssueCategoryCountsSummaryText` | One-line category counts for the summary. |
| `Get-SapwoodIssuesTruncationBannerText` | Banner when the sample cap dropped detailed rows. |
| `Get-SapwoodIssuesGridRowsFromStore` | Build issue rows from the live store. |
| `Get-SapwoodIssuesGridRowsFromSamples` | Build issue rows from a sample list. |
| `Get-SapwoodIssuesUiModel` | Rows, counts, truncation, and the selected path detail. |
| `Get-SapwoodIssuesGridSignature` | Change signature so the grid rebinds only when the view changed. |
| `Update-SapwoodUiIssueSummaryFromCounts` | Write category counts into the summary strip. |
| `Update-SapwoodUiExtensionRollupFromCounts` | Store the latest whole-scan rollup from a batch. |
| `Update-SapwoodIssuesTruncationBanner` | Show or hide the truncation banner. |
| `Update-SapwoodIssuesPathDetail` | Full path of the selected issue. |
| `Update-SapwoodIssuesGrid` | Rebind the Issues grid when its signature changes. |
| `Invoke-SapwoodUiSelectIssuesTab` | Select the Issues tab. |
| `Test-SapwoodUiIssuesTabIsSelected` | True when Issues is the current tab. |

#### Path actions, copy, Explorer

[docs/technical/path-action-toolbar.md](technical/path-action-toolbar.md) · [docs/technical/copy-list-action.md](technical/copy-list-action.md) · [docs/technical/copy-summary-action.md](technical/copy-summary-action.md) · [docs/technical/explorer-launcher.md](technical/explorer-launcher.md) · [docs/technical/scan-identity.md](technical/scan-identity.md)

| Function | Role |
| --- | --- |
| `Clear-SapwoodUiPathActionTarget` | Clear the status-bar path target. |
| `Set-SapwoodUiPathActionTarget` | Remember the path, and whether it is a file, for Explorer and Copy Path. |
| `Test-SapwoodUiPathActionTargetAvailable` | True when a path action has a target. |
| `Get-SapwoodUiPathActionTarget` | Current path-action target. |
| `Test-SapwoodUiExplorerTargetIsFile` | True when Explorer should use `/select`. |
| `Update-SapwoodPathActionButtons` | Enable Open in Explorer and Copy Path. |
| `Get-SapwoodPathActionTargetFromFolderDetailsRow` | Path target from a Folder Details row. |
| `Update-SapwoodUiPathActionFromFolderTreeSelection` | Path target from the selected tree node. |
| `Update-SapwoodUiPathActionFromFolderDetailsSelection` | Path target from the Folder Details selection. |
| `Update-SapwoodUiPathActionFromLargestFilesSelection` | Path target from a Largest Files row. |
| `Update-SapwoodUiPathActionFromIssuesSelection` | Path target from an issue row. |
| `Update-SapwoodUiPathActionFromFindSelection` | Path target from a Find row. |
| `Set-SapwoodClipboardText` | Write text to the clipboard. |
| `Invoke-SapwoodUiHandleCopyPath` | Copy the current target path. |
| `Get-SapwoodUiActivePathListGrid` | The grid whose paths Copy list should read. |
| `Get-SapwoodCopyListPathFromGridRow` | Full path for one grid row. |
| `Get-SapwoodCopyListGridKindFromGrid` | Which grid is active, so the path column is read correctly. |
| `Get-SapwoodDataGridRowsForCopyList` | Selected rows, or all rows when the selection is empty. |
| `Get-SapwoodCopyListPathsFromWindow` | Ordered path list, capped at 100. |
| `Test-SapwoodUiCopyListAvailable` | True when Copy list has a grid to read. |
| `Update-SapwoodCopyListButton` | Enable or disable Copy list. |
| `Invoke-SapwoodUiHandleCopyList` | Copy the path list and report the cap in the status bar. |
| `Test-SapwoodUiCopySummaryAvailable` | True when a scan has something to summarize. |
| `Update-SapwoodCopySummaryButton` | Enable or disable Copy summary. |
| `Invoke-SapwoodUiHandleCopySummary` | Build the ticket text and copy it. |
| `Invoke-SapwoodUiHandleOpenInExplorer` | Reveal the current target, or open its parent when reveal cannot work. |
| `Get-SapwoodProcessScanIdentityName` | `WindowsIdentity.Name` for this process. |
| `Format-SapwoodSummaryScanIdentityText` | Summary line for that identity. |
| `Update-SapwoodUiScanIdentityPresentation` | Write the identity line into the summary. |
| `Invoke-SapwoodUiCaptureScanIdentityForScanStart` | Capture identity once, when the scan starts. Headless scans omit it. |
| `Get-SapwoodCopySummaryScanIdentityLine` | Identity line inside the ticket block. |
| `Get-SapwoodCopySummaryOlderThanOneYearLine` | Age line inside the ticket block. |
| `Get-SapwoodCopySummaryLastActivityLine` | Last-activity line inside the ticket block. |
| `Format-SapwoodCopySummaryTimestampFromUtcTicks` | Local timestamp for the ticket block. |
| `Format-SapwoodCopySummaryElapsedDurationText` | Elapsed time for the ticket block. |
| `Format-SapwoodCopySummaryFilesPerSecondRateText` | Files/second for the ticket block. |
| `Get-SapwoodCopySummaryIssueBreakdownText` | Category breakdown for the ticket block. |
| `Get-SapwoodCopySummaryIssuesLine` | Single issues line for the ticket block. |
| `Get-SapwoodCopySummaryAllocatedSizeLine` | Allocated-size line, including Unavailable. |
| `Build-SapwoodCopySummaryText` | The full ticket block. The root path is included once. |
| `Get-SapwoodSnapshotHeaderScanIdentityValue` | Identity field for a snapshot header. |

#### Summary, drain, tree

[docs/technical/summary-panel.md](technical/summary-panel.md) · [docs/technical/ui-queue-drain.md](technical/ui-queue-drain.md) · [docs/technical/ui-worker-lifecycle.md](technical/ui-worker-lifecycle.md) · [docs/technical/folder-tree.md](technical/folder-tree.md) · [docs/technical/tree-header-percent-bar.md](technical/tree-header-percent-bar.md) · [docs/technical/immediate-child-folder-lookup.md](technical/immediate-child-folder-lookup.md) · [docs/technical/scan-utc-clocks.md](technical/scan-utc-clocks.md)

| Function | Role |
| --- | --- |
| `Update-SapwoodUiDrainSummary` | Summary fields for one drain tick: totals, elapsed, files/second, current directory. |
| `Get-SapwoodSummaryPanelModel` | Values the summary strip binds. |
| `Set-SapwoodGridItemsSourceIfChanged` | Reassign `ItemsSource` only when the view signature changed. |
| `Get-SapwoodTreeItemFolderIndex` | Folder index stored on a `TreeViewItem`. |
| `Set-SapwoodTreeItemContext` | Store that index on the item's `Tag`. |
| `Get-SapwoodFolderTreeHeaderText` | Header text: name and subtree size. |
| `Get-SapwoodFolderTreePercentBarDenominator` | Parent subtree bytes used as 100% for the bar. |
| `Get-SapwoodFolderTreePercentBarFillWidth` | Pixel width of the bar fill. |
| `Get-SapwoodFolderTreePercentBarParentSubtreeBytes` | Parent subtree logical bytes for the bar. |
| `Invoke-SapwoodApplyFolderTreeHeaderContent` | Write header text and bar into an existing tree item. |
| `Format-SapwoodFolderTreeParentPercentDisplay` | Percent-of-parent text for the tooltip. |
| `Build-SapwoodFolderTreeItemTooltipText` | Tooltip: path, parent percent, age buckets. |
| `Update-SapwoodMaterializedFolderTreeItems` | Refresh headers for folders a batch marked dirty. |
| `Initialize-SapwoodFolderTreeItemHeader` | First-time header for a newly created node. |
| `Test-SapwoodFolderIndexHasChildFolders` | True when the child-folder range is non-empty. |
| `Compare-SapwoodFolderTreeChildOrder` | Subtree logical bytes descending, then folder name ordinal ascending. |
| `Sort-SapwoodFolderTreeChildIndices` | Sort folder indexes with that order. |
| `Get-SapwoodImmediateChildFolderIndices` | Child indexes sorted by subtree logical size, then name. |
| `Copy-SapwoodCompactModelLists` | Clone every parallel list for the UI runspace. |
| `Get-SapwoodUiEventForWorkerTerminal` | Map a worker terminal message to a scan-state event. |
| `Complete-SapwoodUiHostedScan` | Apply the terminal state after the queue drains. |
| `Close-SapwoodUiHostedScan` | Stop the drain timer, signal cancel, wait, and issue one `BeginStop` if the worker is still running. |
| `Start-SapwoodUiHostedScan` | Start the MTA worker from the UI thread with cloned lists and a shared cancellation source. |
| `Stop-SapwoodUiQueueDrainTimer` | Stop the drain timer. |
| `Start-SapwoodUiQueueDrainTimer` | Start the drain timer. |
| `Get-SapwoodUiOwnedList` | The UI copy of one parallel list. |
| `Sync-SapwoodUiListIndex` | Copy newly appended items into one UI list. |
| `Sync-SapwoodUiSnapshotSlot` | Copy one batch's list range into the UI snapshot. |
| `Invoke-SapwoodUiDrainQueueTick` | Drain batches within the entry and byte budget, sync lists, refresh summary and dirty tree nodes. |
| `Update-SapwoodFolderTreeHeaders` | Apply header, expander, and child-order updates for the folders touched this tick. |
| `Set-SapwoodFolderTreeSnapshot` | Replace the tree's root when a new scan's model arrives. |

#### Folder Details, Largest Files, age columns

[docs/technical/grid-materialization.md](technical/grid-materialization.md) · [docs/technical/grid-detail-columns.md](technical/grid-detail-columns.md) · [docs/technical/grid-allocated-column.md](technical/grid-allocated-column.md) · [docs/technical/largest-files-view.md](technical/largest-files-view.md) · [docs/technical/age-display-ui.md](technical/age-display-ui.md)

| Function | Role |
| --- | --- |
| `Format-SapwoodRootPercentDisplay` | Percent of the current root logical total. Zero root displays 0%. |
| `Format-SapwoodFileFlagsDisplay` | Compressed, Sparse, and NonLinkReparse flags as text. |
| `Format-SapwoodLocalTimeFromUtcTicks` | `yyyy-MM-dd HH:mm zzz`. Tick 0 is blank. |
| `Get-SapwoodFolderStaleSubtreeBytesFromLists` | Subtree bytes in age buckets 2 and 3. |
| `Get-SapwoodRootOlderThanOneYearBytesFromLists` | Same figure for the scan root, for the summary. |
| `Format-SapwoodFolderStaleDisplay` | Stale column text. |
| `Format-SapwoodSummaryOlderThanOneYearText` | Summary "older than 1 year" text. |
| `Get-SapwoodFolderLastActivityDisplayFromLists` | Last activity from `FolderSubtreeNewestUtcTicks`. |
| `Format-SapwoodFolderStatusDisplay` | Folder status byte as text. |
| `Get-SapwoodFileAllocatedDisplayFromLists` | Allocated cell. Blank when unknown. |
| `Get-SapwoodFolderDetailsGridRows` | Rows for the selected folder from its file and child-folder slices. |
| `Get-SapwoodFolderDetailsGridSignature` | Change signature for that grid. |
| `Test-SapwoodUiTotalsAreProvisional` | True while the scan is still running. |
| `Get-SapwoodCompactModelFromLists` | Wrap UI list copies as the model object readers expect. |
| `Get-SapwoodLargestFilesGridRows` | Heap snapshot indexes to grid rows, with rebuilt paths. |
| `Get-SapwoodLargestFilesGridSignature` | Change signature for Largest Files. |
| `Test-SapwoodUiLargestFilesTabIsSelected` | True when that tab is current. |
| `Update-SapwoodLargestFilesTabPresentation` | Provisional tab title while scanning. |
| `Update-SapwoodFolderDetailsGrid` | Rebind Folder Details when the signature changes. |
| `Update-SapwoodLargestFilesGrid` | Rebind Largest Files when the signature changes. |

#### Find, Keywords, Top Folders, Extensions, header sort

[docs/technical/find-tab.md](technical/find-tab.md) · [docs/technical/keywords-tab.md](technical/keywords-tab.md) · [docs/technical/top-folders-tab.md](technical/top-folders-tab.md) · [docs/technical/extensions-tab.md](technical/extensions-tab.md) · [docs/technical/datagrid-header-sort.md](technical/datagrid-header-sort.md)

| Function | Role |
| --- | --- |
| `Test-SapwoodNameContainsTerm` | Ordinal ignore-case substring test. |
| `Get-SapwoodFindResultRows` | Search folder and file names, stop at 1,000 hits. |
| `Update-SapwoodFindTabPresentation` | Cap banner, provisional banner, and the minimum-length hint. |
| `Invoke-SapwoodUiRunFind` | Run Find from the text box. |
| `Test-SapwoodUiFindTabIsSelected` | True when Find is the current tab. |
| `Get-SapwoodKeywordListFromText` | Normalize the keyword box: trim, drop short, blank, `#`, and duplicate lines; cap at 500. |
| `Read-SapwoodKeywordFile` | Read a keyword text file and normalize it. |
| `New-SapwoodKeywordPrefilterRegex` | One alternation over all keywords, used as a per-name pre-filter. |
| `Get-SapwoodKeywordIndicesForName` | Keyword indices whose ordinal ignore-case substring is in the name. |
| `Invoke-SapwoodKeywordSearch` | One pass over folder and file names; compact hit lists and per-keyword counts. |
| `Test-SapwoodKeywordHitMatchesFilter` | True when a hit includes the selected keyword, or no keyword is selected. |
| `Format-SapwoodKeywordNames` | Join matched keyword names with `; `. |
| `Get-SapwoodKeywordSummaryRows` | One row per keyword: folder hits, file hits, bytes. |
| `Get-SapwoodKeywordHitCounts` | Own and subtree hit counts per folder from the parent chain. |
| `Get-SapwoodKeywordFolderRows` | Name match and Hotspot rows ranked by own then subtree hits, capped at 1,000. |
| `Get-SapwoodKeywordFileRows` | Matching file rows by logical bytes, capped at 1,000. |
| `Get-SapwoodKeywordReport` | Search plus both views, for headless output. |
| `Test-SapwoodUiKeywordsTabIsSelected` | True when Keywords is the current tab. |
| `Get-SapwoodUiKeywordsActiveGrid` | Folders or Files grid, whichever last had a selection. |
| `Update-SapwoodKeywordsTabPresentation` | Provisional header and cap banner. |
| `Get-SapwoodKeywordsSelectedKeyword` | Keyword text for the current filter, or empty. |
| `Update-SapwoodKeywordsDetailGrids` | Rebuild folder and file grids for the selected keyword. |
| `Invoke-SapwoodUiRunKeywords` | Run the match from the keyword box and select the tab. |
| `Invoke-SapwoodUiHandleKeywordsSummarySelection` | Summary row selected: filter the detail grids. |
| `Invoke-SapwoodUiHandleKeywordsShowAll` | Clear the keyword filter. |
| `Invoke-SapwoodShowOpenKeywordFileDialog` | `OpenFileDialog` for a keyword list, with a test override. |
| `Invoke-SapwoodUiHandleKeywordsLoad` | Load a keyword file into the box and run the match. |
| `Clear-SapwoodUiKeywordsResults` | Drop results on a new scan; keep the typed list. |
| `Update-SapwoodUiPathActionFromKeywordsSelection` | Path target from the active Keywords grid row. |
| `Set-SapwoodUiKeywordsActiveGrid` | Record which detail grid owns the selection. |
| `Invoke-SapwoodUiHandleKeywordsGridActivate` | Double-click or Enter: folder to tree, file to Explorer. |
| `Register-SapwoodKeywordsTabEventHandlers` | Wire the Keywords tab controls and grids. |
| `Get-SapwoodTopFoldersScopeFromWindow` | Own size, own files, or empty. |
| `Get-SapwoodTopFoldersScopeLabel` | Label for that scope. |
| `Get-SapwoodTopFoldersOpenAncestorSet` | Folders still open, excluded from the empty scope while scanning. |
| `Format-SapwoodTopFoldersEmptyBanner` | Notice that empty counts skip the open folder until it closes. |
| `Get-SapwoodTopFoldersView` | Up to 1,000 rows for the selected scope. |
| `Test-SapwoodUiTopFoldersTabIsSelected` | True when Top Folders is current. |
| `Update-SapwoodTopFoldersTabPresentation` | Header and scope chrome. |
| `Update-SapwoodTopFoldersBanner` | Empty-scope notice. |
| `Set-SapwoodTopFoldersScopeSortGlyph` | Sort glyph for the active scope column. |
| `Update-SapwoodTopFoldersGrid` | Rebind Top Folders. Refresh is explicit, not every drain tick. |
| `Invoke-SapwoodUiRefreshTopFolders` | Rebuild the Top Folders view. |
| `Invoke-SapwoodUiHandleTopFoldersScopeChanged` | Scope combo changed. |
| `Update-SapwoodUiPathActionFromTopFoldersSelection` | Path target from a Top Folders row. |
| `Get-SapwoodExtensionsScopeFromWindow` | Whole scan, this folder, or subtree. |
| `Get-SapwoodExtensionScopeLabel` | Label for that scope. |
| `Get-SapwoodFolderListIntAt` | One integer from a folder parallel list. |
| `Add-SapwoodExtensionAggregateFromOwnFileRange` | Sum extensions across one folder's own files. |
| `Add-SapwoodExtensionAggregateSubtree` | Sum extensions across a subtree, within the row gate. |
| `New-SapwoodExtensionGridRowsFromDictionaries` | Grid rows from byte and count maps. |
| `Get-SapwoodExtensionScopeView` | Rows for the selected scope, including the truncation banner. |
| `Get-SapwoodExtensionsGridSignature` | Change signature for the Extensions grid. |
| `Test-SapwoodUiExtensionsTabIsSelected` | True when Extensions is current. |
| `Update-SapwoodExtensionsTabPresentation` | Scope chrome. |
| `Update-SapwoodExtensionsGrid` | Rebind Extensions. |
| `Invoke-SapwoodUiHandleExtensionsScopeChanged` | Scope combo changed. |
| `Invoke-SapwoodUiHandleExtensionsSummarize` | Compute the selected folder or subtree rollup on demand. |
| `Test-SapwoodDataGridSortPathIsNumericOrTime` | True when the first click should sort descending. |
| `Get-SapwoodDataGridFirstClickDirection` | Descending for numbers and times, ascending for text. |
| `Get-SapwoodDataGridTieBreakPath` | Name or Path, ascending, as the tiebreak. |
| `Get-SapwoodGridRowSortValue` | Sort key for one row. Bytes and ticks sort on the raw value. |
| `ConvertTo-SapwoodSortInt64` | Coerce a sort value to `[long]`. |
| `Sort-SapwoodDataGridRows` | In-place sort of the row list. No `ICollectionView`. |
| `Get-SapwoodDataGridSortState` | Persisted column and direction for one grid. |
| `Set-SapwoodDataGridSortGlyphs` | Header glyphs for the current sort. |
| `Set-SapwoodDataGridDefaultSortGlyph` | Default glyph: logical size descending. |
| `Reset-SapwoodDataGridSortState` | Clear persisted sorts when a new scan starts. |
| `Update-SapwoodDataGridSortGlyphFromState` | Reapply glyphs after a rebind. |
| `Invoke-SapwoodApplyPersistedDataGridSort` | Re-sort rebuilt rows with the persisted column. |
| `Register-SapwoodDataGridSortingHandler` | Handle `DataGrid.Sorting` and mark it handled. |
| `Invoke-SapwoodUiHandleDataGridSorting` | Header click: flip direction, sort, reassign `ItemsSource`. |

#### Show in tree, navigation, keyboard

[docs/technical/show-in-tree.md](technical/show-in-tree.md) · [docs/technical/grid-navigation.md](technical/grid-navigation.md) · [docs/technical/main-window-keyboard-shortcuts.md](technical/main-window-keyboard-shortcuts.md) · [docs/technical/help-about.md](technical/help-about.md)

| Function | Role |
| --- | --- |
| `New-SapwoodFolderTreeItem` | Create one lazy `TreeViewItem`. |
| `Expand-SapwoodFolderTreeItem` | Expand a node and create its children, honoring the 2,000-child cap. |
| `Get-SapwoodFolderTreeOverflowHeaderText` | Header for the "N more folders" row. |
| `Add-SapwoodFolderTreeExpanderPlaceholder` | One dummy child so a collapsed node shows an expander. |
| `Update-SapwoodCollapsedFolderTreeExpander` | Add that placeholder once child folders are known. |
| `Update-SapwoodExpandedFolderTreeChildren` | Reorder shown children and pick up siblings synced after expand. |
| `Update-SapwoodFolderTreeStructureForBatch` | Apply expander and order fixes for folders a batch marked dirty. |
| `Add-SapwoodFolderTreeCappedOutChild` | Insert a child that was past the cap when Show in tree needs it. |
| `Set-SapwoodUiStatusText` | Status-bar text. |
| `Clear-SapwoodUiShowInTreeTarget` | Clear the Show in tree target. |
| `Set-SapwoodUiShowInTreeTarget` | Remember the folder index Show in tree should select. |
| `Test-SapwoodUiShowInTreeTargetAvailable` | True when the current selection resolves to a folder. |
| `Get-SapwoodRowIntProperty` | Read an integer property from a grid row hashtable. |
| `Get-SapwoodShowInTreeTargetFromFolderDetailsRow` | Folder index for a folder row, or the parent folder for a file row. |
| `Get-SapwoodShowInTreeTargetFromLargestFilesRow` | Parent folder of a largest-file row. |
| `Get-SapwoodShowInTreeTargetFromIssuesRow` | Resolve an issue path to a folder index. |
| `Get-SapwoodFolderIndexAncestorChain` | Parent indexes from the target up to the root. |
| `Select-SapwoodFolderDetailsFileRow` | Select the file row after Show in tree lands on its folder. |
| `Select-SapwoodFolderInTree` | Expand ancestors, select the node, and scroll it into view. |
| `Invoke-SapwoodUiHandleShowInTree` | Run Show in tree for the current target. |
| `Invoke-SapwoodUiHandleFolderDetailsGridActivate` | Double-click or Enter: select a folder in the tree, or reveal a file. |
| `Invoke-SapwoodUiHandleIssuesGridActivate` | Activate an issue row. |
| `Invoke-SapwoodUiHandleLargestFilesGridActivate` | Reveal a largest file in Explorer. |
| `Invoke-SapwoodUiHandleFindGridActivate` | Activate a Find row: tree for a folder, Explorer for a file. |
| `Invoke-SapwoodUiHandleTopFoldersGridActivate` | Select a Top Folders row in the tree. |
| `Initialize-SapwoodUiMainWindowShortcutHandlerRefs` | Cache the button handlers used by keyboard shortcuts. |
| `Test-SapwoodUiMainWindowKeyboardShortcutFocusAllowed` | False while another top-level window has focus. |
| `Invoke-SapwoodUiTryFocusFindTextBox` | Focus Find and select its text. |
| `Invoke-SapwoodUiHandleMainWindowPreviewKeyDown` | Map F5, Esc, Ctrl+F, Ctrl+E, Ctrl+T, and Ctrl+Shift+C. |
| `Invoke-SapwoodRegisterMainWindowEventHandlers` | Wire buttons, grids, tabs, keys, and the closing handler. |
| `Invoke-SapwoodUiHandleScan` | Validate, confirm discard, and start a scan. |

### Export

Explorer launch lives at the start of this section. CSV, diagnostics, snapshots, and compare follow.

[docs/technical/explorer-launcher.md](technical/explorer-launcher.md) · [docs/technical/csv-export-format.md](technical/csv-export-format.md) · [docs/technical/csv-export-integration.md](technical/csv-export-integration.md) · [docs/technical/selected-subtree-export.md](technical/selected-subtree-export.md) · [docs/technical/diagnostics-dump.md](technical/diagnostics-dump.md) · [docs/technical/snapshot-file.md](technical/snapshot-file.md) · [docs/technical/snapshot-save-gui.md](technical/snapshot-save-gui.md) · [docs/technical/compare-snapshots.md](technical/compare-snapshots.md)

| Function | Role |
| --- | --- |
| `Test-SapwoodExplorerRevealRequiresParentFallback` | True for paths Explorer cannot `/select` (comma, quote, trailing space). |
| `Test-SapwoodExplorerPathExceedsMaxPath` | True when the path is longer than 260 characters. |
| `New-SapwoodExplorerProcessStartInfo` | `ProcessStartInfo` using `ArgumentList`, never a concatenated argument string. |
| `Start-ExplorerReveal` | Start `explorer.exe`, or open the parent and explain why. |
| `Test-SapwoodCsvCellNeedsFormulaPrefix` | True when a cell starts with `=`, `+`, `-`, `@`, tab, or CR. |
| `Format-CsvCell` | RFC 4180 quoting, plus the formula prefix when needed. |
| `Format-SapwoodCsvTimestampFromUtcTicks` | ISO 8601 with offset. Tick 0 is an empty cell. |
| `Format-SapwoodScanStateExportLabel` | Scan state as export text. |
| `Test-SapwoodScanStateIndicatesPartialResults` | True for partial terminal states and for a scan still running. |
| `Test-SapwoodScanStateIsTerminalPartialSummary` | True for cancelled-partial and failed-partial. |
| `Format-SapwoodSummaryTotalLogicalText` | Logical total, with a provisional suffix while scanning. |
| `Format-SapwoodSummaryFilesPerSecondText` | Files/second. An em dash under one second. |
| `Get-SapwoodCsvAccountingPolicyExportText` | Accounting-policy comment for the CSV preamble. |
| `Add-SapwoodCsvExportScanSessionFieldsFromWindow` | Add scan identity and UTC clocks from the window, including the compare owner. |
| `New-SapwoodCsvExportMetadataCommentLines` | `#` preamble: root, scan id, state, clocks, partial flag, scope. |
| `Format-SapwoodCsvRowLine` | One CSV record line. |
| `Write-CsvFile` | UTF-8 BOM, CRLF, overwrite of the chosen path. |
| `Format-SapwoodCsvRootPercentValue` | Percent cell for CSV. |
| `Get-SapwoodCsvExportFileModifiedCell` | Modified time cell. |
| `Get-SapwoodCsvExportAllocatedBytesCell` | Allocated cell, empty when unknown. |
| `Get-SapwoodCsvExportScopeLabel` | Human scope label for the preamble. |
| `Get-SapwoodCsvExportScopeKindFromWindow` | Which view is being exported. |
| `Test-SapwoodUiHelpAboutTabIsSelected` | True when Help/About is current. Export stays available there for folder totals. |
| `Test-SapwoodUiCsvExportAvailable` | True when the current view can export. |
| `Get-SapwoodFolderDetailsSelectedFolderIndex` | Folder index selected in Folder Details. |
| `Get-SapwoodExportSubtreeFolderIndex` | Folder index for Export subtree. |
| `Test-SapwoodUiExportSubtreeAvailable` | True when a folder is selected. |
| `Update-SapwoodExportSubtreeButton` | Enable or disable Export subtree. |
| `Update-SapwoodExportCsvButton` | Enable or disable Export CSV. |
| `Test-SapwoodUiSnapshotSaveAvailable` | True when the UI model can be snapshotted. |
| `Update-SapwoodSaveSnapshotButton` | Enable or disable Save snapshot. |
| `New-SapwoodSnapshotSaveUiCapture` | Capture model lists and extension rollup on the UI thread. |
| `New-SapwoodCsvExportUiSnapshot` | Capture the view being exported so the file matches the click. |
| `Get-SapwoodCsvExportMetadataFromSnapshot` | Preamble fields from that capture. |
| `Get-SapwoodCsvExportDataRowsFromSnapshot` | Dispatch to the row builder for the captured scope. |
| `Get-SapwoodCsvExportCompareRowsFromSnapshot` | Compare-window rows, including the unchanged-rows flag. |
| `Get-SapwoodCsvExportTopFoldersRowsFromSnapshot` | Top Folders rows. |
| `Get-SapwoodCsvExportFindRowsFromSnapshot` | Find rows, with the term and cap in the preamble. |
| `Copy-SapwoodKeywordExportRow` | Copy the export fields of one Keywords grid row. |
| `Get-SapwoodCsvExportKeywordsRowsFromSnapshot` | Keyword, folder, and file rows in one table with a `Kind` column. |
| `Get-SapwoodCsvExportExtensionsRowsFromSnapshot` | Extensions rows. |
| `Get-SapwoodCsvExportFolderDetailsRowsFromSnapshot` | Folder Details rows. |
| `Get-SapwoodCsvExportLargestFilesRowsFromSnapshot` | Largest Files rows. |
| `Get-SapwoodCsvExportIssuesRowsFromSnapshot` | Issues rows. |
| `Get-SapwoodCsvExportFolderTotalsRowsFromSnapshot` | Help/About folder-totals rows, including age and last activity. |
| `Get-SapwoodSelectedSubtreeLongCell` | One `[long]` cell for a subtree export row. |
| `Get-SapwoodSelectedSubtreeIntCell` | One integer cell for a subtree export row. |
| `Get-SapwoodCsvExportSelectedSubtreeRowsFromSnapshot` | Selected folder and descendants, walked through child-folder ranges. |
| `Export-SapwoodCsvFromSnapshot` | Write preamble and rows from a capture. |
| `Invoke-SapwoodUiPromptCsvOverwrite` | Confirm before replacing an existing file. |
| `Invoke-SapwoodCsvSaveFileDialog` | Save dialog for CSV. |
| `Invoke-SapwoodUiHandleExportCsv` | Export button on the main window. |
| `Invoke-SapwoodUiHandleExportSubtree` | Export subtree button. |
| `Get-SapwoodTreeChildCapHitFolderCount` | How many folders hit the 2,000-child tree cap. Used by diagnostics. |
| `Get-SapwoodDiagnosticsScanResultsLines` | Scan-result lines: clocks, files/second, root age buckets, caps. No scanned paths. |
| `Get-SapwoodEnvironmentPreflightDiagnosticsLines` | Host, language mode, apartment, capability. |
| `Get-SapwoodScanResultQueueDiagnosticsLines` | Queue depth and high-water. |
| `Get-SapwoodMemoryDiagnosticsLines` | Working set and record counts. |
| `Get-SapwoodUiRuntimeDiagnosticsSnapshot` | Collect the figures the dump will format. |
| `New-SapwoodDiagnosticsDumpText` | The full diagnostics document. |
| `Write-SapwoodDiagnosticsDumpToPath` | Write that text to the chosen path. |
| `Invoke-SapwoodDiagnosticsSaveFileDialog` | Save dialog for diagnostics. |
| `Invoke-SapwoodUiHandleSaveDiagnosticsDump` | Help/About save-diagnostics button. |
| `Invoke-SapwoodSnapshotSaveFileDialog` | Save dialog for `.fsnap`. |
| `Invoke-SapwoodUiHandleSaveSnapshot` | Help/About save-snapshot button. |
| `Format-SapwoodSnapshotCell` | One snapshot cell. Quoting without a formula prefix. |
| `Format-SapwoodSnapshotRowLine` | One snapshot record line. |
| `Format-SapwoodSnapshotInvariantInteger` | Integer text in invariant culture. |
| `Get-SapwoodSnapshotListCount` | Count of one list on a model or a list dictionary. |
| `Get-SapwoodSnapshotListItem` | One item from those lists. |
| `Get-SapwoodSnapshotRelativePaths` | Forward pass of relative paths. Root is `.`. |
| `Resolve-SapwoodSnapshotExtensionRollup` | Normalize extension bytes, counts, and the truncated flag. |
| `Get-SapwoodSnapshotExtensionKeys` | Sorted extension keys for the extension table. |
| `Get-SapwoodSnapshotDictionaryLong` | Read one `[long]` from a snapshot dictionary. |
| `Get-SapwoodSnapshotRootLeaf` | Root folder display name when metadata has no root path. |
| `ConvertTo-SapwoodSnapshotFileNameToken` | Safe token for a suggested file name. |
| `Get-SapwoodSuggestedSnapshotFileName` | Default `.fsnap` file name from the root. |
| `Write-SapwoodSnapshotFile` | Write the snapshot: header, folder table, extension table. Overwrites. Parent directory must exist. |
| `Read-SapwoodSnapshotCsvRecord` | Read one RFC 4180 record from a snapshot. |
| `ConvertTo-SapwoodSnapshotInt64Cell` | Parse an integer cell, or fail the file. |
| `ConvertTo-SapwoodSnapshotHeaderBoolean` | Parse a header boolean. |
| `Read-SapwoodSnapshotFile` | Strict reader. Unknown version or columns are errors. |
| `Get-SapwoodCompareRelativePathKey` | Compare key for a relative path, ordinal ignore case. |
| `Get-SapwoodCompareRootKey` | Key for the scan root, so two sides can be checked against each other. |
| `Test-SapwoodCompareRootsMatch` | True when both sides name the same root. |
| `Get-SapwoodCompareRowLong` | Read a `[long]` off a compare row. |
| `Format-SapwoodCompareSignedSize` | Signed byte delta for the compare grid. |
| `Get-SapwoodCompareChangeType` | Added, Removed, Grew, Shrank, or Unchanged. |
| `New-SapwoodCompareFolderRow` | One folder delta row. |
| `Get-SapwoodCompareFolderRows` | All folder deltas for two sides. |
| `Select-SapwoodCompareFolderRows` | Apply the "show unchanged" filter. |
| `Get-SapwoodCompareFolderSummary` | Counts of each change type. |
| `Get-SapwoodCompareFoldersFromModelLists` | Folder side built from a live scan's lists. |
| `Get-SapwoodCompareExtensionRollupFromExtensions` | Extension side from a rollup dictionary. |
| `New-SapwoodCompareSide` | One side of a compare: folders plus extensions. |
| `Get-SapwoodCompareSideFromSnapshot` | Build a side from a `.fsnap`. |
| `Get-SapwoodCompareSideFromModelLists` | Build a side from the current scan. |
| `New-SapwoodCompareExtensionRow` | One extension delta row. |
| `Get-SapwoodCompareExtensionRows` | Extension deltas for two sides. |
| `Test-SapwoodConfirmCompareRootMismatch` | Ask before comparing two different roots. |
| `Initialize-SapwoodCompareFolderGridBindings` | Bind the compare folder grid. |
| `Initialize-SapwoodCompareExtensionGridBindings` | Bind the compare extension grid. |
| `Test-SapwoodCompareUiCsvExportAvailable` | True when compare has rows to export. |
| `Update-SapwoodCompareExportCsvButton` | Enable or disable compare export. |
| `New-SapwoodCompareCsvExportSnapshot` | Capture compare rows and the unchanged-rows flag. |
| `Invoke-SapwoodCompareUiHandleExportCsv` | Compare window Export CSV. |
| `Update-SapwoodCompareFolderGridPresentation` | Rebind compare grids after a filter or sort. |
| `Test-SapwoodCompareUseCurrentScanEnabled` | True when the main window has a scan to use as a side. |
| `Update-SapwoodCompareUseCurrentScanButton` | Enable or disable Use current scan. |
| `Invoke-SapwoodApplyCompareSides` | Compute both grids from the two loaded sides. |
| `Import-SapwoodCompareSnapshotPath` | Read a `.fsnap` into one side. |
| `Invoke-SapwoodCompareUseCurrentScan` | Use the open scan as the current side. |
| `Invoke-SapwoodCompareBrowseSnapshot` | Browse for a snapshot file. |
| `New-SapwoodCompareWindow` | Build the compare window and its handlers. |
| `Show-SapwoodCompareWindow` | Open the compare window from the main window. |

### Shutdown

[docs/technical/window-shutdown.md](technical/window-shutdown.md)

| Function | Role |
| --- | --- |
| `Test-SapwoodUiScanStateRequiresCloseConfirm` | True while a scan is still running. |
| `Invoke-SapwoodUiPromptCloseWhileScanning` | Confirm close, then signal cancel. |
| `Invoke-SapwoodDisposeUiShutdownResources` | Stop the timer, dispose the queue, and drop UI resources. |
| `Invoke-SapwoodWindowClosing` | Closing handler: confirm, wait up to 5 seconds, then one `BeginStop`. The UI thread does not wait forever. |

### Entry point

[docs/technical/single-script-structure.md](technical/single-script-structure.md) · [docs/technical/headless-scan.md](technical/headless-scan.md)

| Function | Role |
| --- | --- |
| `Invoke-SapwoodEntryPoint` | Headless JSON when `-Headless` or `SAPWOOD_TEST=1` is set. Otherwise preflight and the GUI. |
