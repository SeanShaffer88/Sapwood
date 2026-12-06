# Sapwood — PowerShell Edition
# Launch: pwsh.exe -NoProfile -STA -File .\Sapwood.ps1
# Headless tests: pwsh.exe -NoProfile -File .\Sapwood.ps1 -Headless -RootPath <path>
# (or set SAPWOOD_TEST=1 for the same preflight/headless path; test hosts only)

[CmdletBinding()]
param(
    [Parameter()]
    [ValidateRange(1, [long]::MaxValue)]
    [long] $MaxFileRecords = 2000000,

    [Parameter()]
    [ValidateRange(1, [int]::MaxValue)]
    [int] $MaxWorkingSetMiB = 1536,

    [Parameter()]
    [switch] $Headless,

    [Parameter()]
    [string] $RootPath,

    [Parameter()]
    [string] $SnapshotPath,

    [Parameter()]
    [string] $KeywordFile
)

# =============================================================================
# Section: requirements/preflight
# =============================================================================

[string[]] $script:SapwoodPreflightWpfAssemblies = @(
    'PresentationFramework'
    'PresentationCore'
    'WindowsBase'
    'System.Xaml'
)

function Get-SapwoodLongPathPolicyHint {
    [CmdletBinding()]
    param()

    $policyKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem'
    $reading = 'could not be determined on this host'

    try {
        $entry = Get-ItemProperty -LiteralPath $policyKey -Name 'LongPathsEnabled' -ErrorAction Stop
        if ($entry.LongPathsEnabled -eq 1) {
            $reading = 'LongPathsEnabled registry value is 1 (OS long-path aware policy is on)'
        }
        else {
            $reading = 'LongPathsEnabled registry value is 0 or unset (classic MAX_PATH limits may apply)'
        }
    }
    catch {
        $reading = 'registry LongPathsEnabled could not be read (classic MAX_PATH limits may apply)'
    }

    return (
        'Long-path policy awareness: Windows long paths depend on kernel support and the ' +
        'LongPathsEnabled setting under HKLM\SYSTEM\CurrentControlSet\Control\FileSystem. ' +
        "Sapwood does not change system policy. Status on this host: $reading."
    )
}

function Invoke-SapwoodPreflight {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $suppressExit = [bool]$TestOverride['SuppressExit']

    $fail = {
        param([string] $Message)
        $Host.UI.WriteErrorLine($Message)
        if (-not $suppressExit) {
            exit 1
        }
        throw $Message
    }

    $requiredPsVersion = [version]'7.4'
    $psVersion = if ($TestOverride.ContainsKey('PSVersion')) {
        [version]$TestOverride['PSVersion']
    }
    else {
        [version]$PSVersionTable.PSVersion
    }

    if ($psVersion -lt $requiredPsVersion) {
        & $fail (
            "Sapwood requires PowerShell 7.4 or later; this host reports version $psVersion."
        )
    }

    $languageMode = if ($TestOverride.ContainsKey('LanguageMode')) {
        [string]$TestOverride['LanguageMode']
    }
    else {
        [string]$ExecutionContext.SessionState.LanguageMode
    }

    if ($languageMode -ne 'FullLanguage') {
        & $fail (
            "Sapwood requires FullLanguage mode. ConstrainedLanguage and other restricted " +
            "language modes cannot load WPF or create the runspaces this application needs " +
            "(current mode: $languageMode)."
        )
    }

    $apartmentState = if ($TestOverride.ContainsKey('ApartmentState')) {
        $TestOverride['ApartmentState']
    }
    else {
        [Threading.Thread]::CurrentThread.GetApartmentState()
    }

    if (-not [bool]$TestOverride['SkipStaCheck']) {
        if ($apartmentState -ne [Threading.ApartmentState]::STA) {
            & $fail (
                "Sapwood requires an STA UI thread for WPF. Launch with " +
                'pwsh.exe -NoProfile -STA -File .\Sapwood.ps1 ' +
                "(current apartment state: $apartmentState, expected STA)."
            )
        }
    }

    if (-not $TestOverride['SkipWpfLoad']) {
        foreach ($assemblyName in $script:SapwoodPreflightWpfAssemblies) {
            try {
                Add-Type -AssemblyName $assemblyName -ErrorAction Stop
            }
            catch {
                & $fail (
                    "Sapwood could not load required WPF assembly '$assemblyName': " +
                    $_.Exception.Message
                )
            }
        }
    }

    $hint = Get-SapwoodLongPathPolicyHint
    $script:SapwoodLongPathPolicyHint = $hint
    Write-Information -MessageData $hint -Tags 'Sapwood', 'LongPathPolicy'
}

# =============================================================================
# Section: constants and data contracts
# =============================================================================

# Scan state identifiers (byte-sized for compact model/UI storage)
[byte] $script:SapwoodScanState_Idle = 0
[byte] $script:SapwoodScanState_Scanning = 1
[byte] $script:SapwoodScanState_Cancelling = 2
[byte] $script:SapwoodScanState_Completed = 3
[byte] $script:SapwoodScanState_CompletedWithIssues = 4
[byte] $script:SapwoodScanState_CancelledPartial = 5
[byte] $script:SapwoodScanState_FailedPartial = 6
[byte] $script:SapwoodScanState_FailedBeforeStart = 7

# UI scan state machine events (string tokens for Get-NextScanState)
[string] $script:SapwoodScanStateEvent_ConfirmDiscardResults = 'ConfirmDiscardResults'
[string] $script:SapwoodScanStateEvent_RootValidationFailed = 'RootValidationFailed'
[string] $script:SapwoodScanStateEvent_ValidationSucceeded = 'ValidationSucceeded'
[string] $script:SapwoodScanStateEvent_WorkerStartFailed = 'WorkerStartFailed'
[string] $script:SapwoodScanStateEvent_ScanStarted = 'ScanStarted'
[string] $script:SapwoodScanStateEvent_CancelRequested = 'CancelRequested'
[string] $script:SapwoodScanStateEvent_WorkerCompletedClean = 'WorkerCompletedClean'
[string] $script:SapwoodScanStateEvent_WorkerCompletedWithIssues = 'WorkerCompletedWithIssues'
[string] $script:SapwoodScanStateEvent_WorkerCancelled = 'WorkerCancelled'
[string] $script:SapwoodScanStateEvent_WorkerFailedPartial = 'WorkerFailedPartial'

# Issue category identifiers (byte-sized; exact counts keyed by these values)
[byte] $script:SapwoodIssueCategory_AccessDenied = 0
[byte] $script:SapwoodIssueCategory_NotFoundDuringScan = 1
[byte] $script:SapwoodIssueCategory_EnumerationFailed = 2
[byte] $script:SapwoodIssueCategory_MetadataFailed = 3
[byte] $script:SapwoodIssueCategory_ReparseSkipped = 4
[byte] $script:SapwoodIssueCategory_AllocationUnavailable = 5
[byte] $script:SapwoodIssueCategory_PathUnsupported = 6
[byte] $script:SapwoodIssueCategory_ResourceLimit = 7

# Per-file/folder record flags (combinable bits in a single status byte)
[byte] $script:SapwoodFileFlag_Compressed = 0x01
[byte] $script:SapwoodFileFlag_Sparse = 0x02
[byte] $script:SapwoodFileFlag_NonLinkReparse = 0x04

# Result queue / UI drain timer (DispatcherTimer interval bounds, milliseconds)
[int] $script:SapwoodQueueDrainIntervalMinMs = 150
[int] $script:SapwoodQueueDrainIntervalMaxMs = 250
[int] $script:SapwoodQueueDrainIntervalDefaultMs = 200
# Per DispatcherTimer tick. A tick always applies at least one batch so a single oversized batch cannot stall the queue.
# Sized for the range-copy drain (~1 µs per file record); 32768 entries keeps a tick near 50 ms
# on reference hardware while letting the drain keep pace with a ~40k entries/s worker.
[int] $script:SapwoodQueueDrainMaxEntriesPerTick = 32768
[long] $script:SapwoodQueueDrainMaxPayloadBytesPerTick = 1048576

# Bounded worker→UI batch queue (batch count, represented entries, and payload bytes).
[int] $script:SapwoodScanQueueBoundedCapacity = 32
[int] $script:SapwoodScanQueueMaxQueuedEntries = 65536
[long] $script:SapwoodScanQueueMaxQueuedPayloadBytes = 8388608
[int] $script:SapwoodScanQueueTryAddTimeoutMs = 5000
[int] $script:SapwoodHeapSnapshotBatchInterval = 4

# Worker cancellation token check cadence (entries between checks; N <= 256 per PRD)
[int] $script:SapwoodCancellationCheckIntervalMax = 256
[int] $script:SapwoodCancellationCheckIntervalDefault = 256

# Window close waits this long after cancel before a single PowerShell.BeginStop().
[int] $script:SapwoodUiWorkerCloseWaitMilliseconds = 5000

# Memory guard working-set sample cadence (entries between WorkingSet64 checks; N <= 256)
[int] $script:SapwoodMemoryGuardWorkingSetCheckIntervalMax = 256
[int] $script:SapwoodMemoryGuardWorkingSetCheckIntervalDefault = 256

# Allocated-size gate (PRD section 4; docs/allocation-feasibility.md). $false = Unavailable path.
[bool] $script:SapwoodAllocationCapability = $false
[string] $script:SapwoodAllocationCapabilityStatus_Unavailable = 'Unavailable'
[string] $script:SapwoodAllocationCapabilityStatus_Available = 'Available'
[string] $script:SapwoodAllocationColumnUnavailableToolTip = 'Per-file disk allocated size is not available in this edition (no approved managed API under the no-compilation constraint). Logical sizes are still shown.'
[int] $script:SapwoodDataGridAllocatedColumnIndex = 2

# Default per-file provider returns unknown ($null); replace only after an approved managed API is documented.
[scriptblock] $script:SapwoodPerFileAllocationProvider = {
    param(
        [Parameter(Mandatory)]
        [long] $LogicalBytes,

        [Parameter()]
        [string] $FileName = '',

        [Parameter()]
        [string] $FullPath = ''
    )

    return $null
}

# Largest Files view capacity
[int] $script:SapwoodTopFilesCap = 1000

# Find view: ordinal ignore-case substring on entry names, stopped at the cap.
[int] $script:SapwoodFindMaxResults = 1000
[int] $script:SapwoodFindMinTermLength = 2
[string] $script:SapwoodFindMinLengthStatus = 'Enter at least 2 characters to find.'
[string] $script:SapwoodFindCapBanner = 'Showing first 1,000 matches; narrow the term.'
[string] $script:SapwoodFindProvisionalBanner = 'Results are from a running scan.'

# Keywords view: one ordinal ignore-case substring pass over entry names for every keyword (names only, no file contents).
[int] $script:SapwoodKeywordsMaxRows = 1000
[int] $script:SapwoodKeywordMinLength = 2
[int] $script:SapwoodKeywordsMaxKeywords = 500
[string] $script:SapwoodKeywordsEmptyStatus = 'Enter at least one keyword of 2 or more characters (one per line).'
[string] $script:SapwoodKeywordsTooManyStatus = 'Keyword list is limited to 500 keywords.'
[string] $script:SapwoodKeywordsCapBanner = 'Folder and file lists show the first 1,000 rows each; the keyword summary counts are exact.'
[string] $script:SapwoodKeywordsProvisionalBanner = 'Results are from a running scan.'
[string] $script:SapwoodKeywordsLoadErrorStatus = 'Could not read the keyword file: {0}'
[string] $script:SapwoodKeywordsFolderKind_NameMatch = 'Name match'
[string] $script:SapwoodKeywordsFolderKind_Hotspot = 'Hotspot'
[string] $script:SapwoodKeywordsJoinSeparator = '; '

# Compare snapshots window: folder delta by relative path (ordinal ignore case).
[string] $script:SapwoodCompareChange_Added = 'Added'
[string] $script:SapwoodCompareChange_Removed = 'Removed'
[string] $script:SapwoodCompareChange_Grew = 'Grew'
[string] $script:SapwoodCompareChange_Shrank = 'Shrank'
[string] $script:SapwoodCompareChange_Unchanged = 'Unchanged'
[string] $script:SapwoodCompareCurrentScanLabel = '(current scan)'

# Top Folders view: own-size, own-file, and empty scopes over folder lists.
[int] $script:SapwoodTopFoldersMaxRows = 1000
[string] $script:SapwoodTopFoldersScope_LargestOwnSize = 'LargestOwnSize'
[string] $script:SapwoodTopFoldersScope_MostOwnFiles = 'MostOwnFiles'
[string] $script:SapwoodTopFoldersScope_Empty = 'Empty'
[string] $script:SapwoodTopFoldersEmptyScanningNotice = 'Empty counts exclude the open folder and its ancestors until they close.'

# Issues grid / CSV detailed sample cap (exact category counts are unbounded)
[int] $script:SapwoodIssueSampleCap = 5000

# Copy list clipboard action (one full path per line)
[int] $script:SapwoodCopyListPathCap = 100
[string] $script:SapwoodCopyListCapStatusMessage = 'Copied the first {0} paths ({1} total).'

# In-process Recent scan roots dropdown (no disk persistence)
[int] $script:SapwoodRecentScanRootPathCap = 10

# Explorer launch (PRD section 11): explorer.exe respects classic MAX_PATH, not extended-length paths.
[int] $script:SapwoodExplorerMaxPathLength = 260
[string] $script:SapwoodExplorerRevealFallbackNotice = 'Explorer could not select this item because the path contains characters Explorer mishandles (comma, quote, or trailing space). Opened the containing folder instead.'
[string] $script:SapwoodExplorerPathTooLongMessage = 'Explorer cannot open paths longer than MAX_PATH (260 characters). Use Copy Path to copy the full path to the clipboard instead.'

# Release-tested host versions (update constants at each release)
[string] $script:SapwoodTestedPowerShellVersion = 'PowerShell 7.4.x (pwsh -STA)'
[string] $script:SapwoodTestedOperatingSystem = 'Windows 10 / Windows 11 (64-bit)'

[string] $script:SapwoodHelpAboutTextResource = @'
Sapwood — PowerShell Edition

Scan local and UNC folder trees with live partial totals during a scan.

Accounting policy
- Logical size is the file length reported by the filesystem for each entry.
- allocated size is on-disk space charged to a file when the allocation capability is Available; unknown values are omitted from totals rather than inferred from logical size.
- Sapwood does not delete files or folders; it only reads directory metadata.

Reparse points and links
- ReparsePoint entries with a link target are skipped (ReparseSkipped) and are not counted or traversed.
- ReparsePoint entries without a link target use Length for logical size and may be traversed; NonLinkReparse is recorded on the entry.
- Hard links and junctions can make the same bytes appear under more than one path; totals are path-based and are not deduplicated across paths.

Snapshots and partial results
- Grids and exports reflect a UI snapshot taken during the scan; live totals may differ while a scan is in progress.
- Cancelled or failed scans may show partial totals according to scan state.

Closing the window
- Closing while a scan is running asks for confirmation, signals cancel, and waits up to 5 seconds for the worker to finish.
- If the worker is still running after that wait, Sapwood calls BeginStop once on the scan runspace PowerShell instance and does not wait indefinitely on the UI thread.
- A filesystem call blocked on SMB (or another network redirector) may ignore cancel until the call returns or the redirector times out, so shutdown can still be delayed after BeginStop.

Keywords tab (sensitive-data triage by name)
- Paste one keyword per line or load a plain text list; Match runs an ordinal ignore-case substring search over folder and file names only. File contents are never read.
- The keyword summary shows exact folder and file hit counts per keyword; selecting a keyword filters the folder and file lists to it.
- Folders list: "Name match" rows are folders whose own name contains a keyword; "Hotspot" rows rank folders by matching entries directly inside them and across their subtree.
- Folder and file lists cap at 1,000 rows each. Export CSV on this tab writes keyword, folder, and file rows with a Kind column; -KeywordFile adds the same block to headless JSON.

Keyboard shortcuts (main window; inactive while a modal dialog or Compare window has focus)
- F5 — Scan when the Scan button is enabled
- Esc — Cancel when the Cancel button is enabled
- Ctrl+F — Focus the Find box and select its text
- Ctrl+E — Open in Explorer for the current selection
- Ctrl+T — Show in tree for the current selection
- Ctrl+Shift+C — Copy Path (plain Ctrl+C remains the DataGrid cell copy default)

Allocation capability on this edition: {0}

Tested versions (last release validation)
- PowerShell: {1}
- Operating system: {2}
'@

function Get-SapwoodScanStateValues {
    [CmdletBinding()]
    param()

    @(
        $script:SapwoodScanState_Idle
        $script:SapwoodScanState_Scanning
        $script:SapwoodScanState_Cancelling
        $script:SapwoodScanState_Completed
        $script:SapwoodScanState_CompletedWithIssues
        $script:SapwoodScanState_CancelledPartial
        $script:SapwoodScanState_FailedPartial
        $script:SapwoodScanState_FailedBeforeStart
    )
}

function Test-SapwoodScanStateIsTerminalWithResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $State
    )

    switch ($State) {
        { $_ -eq $script:SapwoodScanState_Completed -or
            $_ -eq $script:SapwoodScanState_CompletedWithIssues -or
            $_ -eq $script:SapwoodScanState_CancelledPartial -or
            $_ -eq $script:SapwoodScanState_FailedPartial } { return $true }
        default { return $false }
    }
}

function Get-NextScanState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $CurrentState,

        [Parameter(Mandatory)]
        [string] $Event
    )

    $idle = $script:SapwoodScanState_Idle
    $scanning = $script:SapwoodScanState_Scanning
    $cancelling = $script:SapwoodScanState_Cancelling
    $completed = $script:SapwoodScanState_Completed
    $completedWithIssues = $script:SapwoodScanState_CompletedWithIssues
    $cancelledPartial = $script:SapwoodScanState_CancelledPartial
    $failedPartial = $script:SapwoodScanState_FailedPartial
    $failedBeforeStart = $script:SapwoodScanState_FailedBeforeStart

    $nextState = $null
    switch ("$CurrentState|$Event") {
        "$idle|$($script:SapwoodScanStateEvent_RootValidationFailed)" { $nextState = $failedBeforeStart }
        "$idle|$($script:SapwoodScanStateEvent_WorkerStartFailed)" { $nextState = $failedBeforeStart }
        "$idle|$($script:SapwoodScanStateEvent_ScanStarted)" { $nextState = $scanning }

        "$failedBeforeStart|$($script:SapwoodScanStateEvent_RootValidationFailed)" { $nextState = $failedBeforeStart }
        "$failedBeforeStart|$($script:SapwoodScanStateEvent_WorkerStartFailed)" { $nextState = $failedBeforeStart }
        "$failedBeforeStart|$($script:SapwoodScanStateEvent_ValidationSucceeded)" { $nextState = $idle }
        "$failedBeforeStart|$($script:SapwoodScanStateEvent_ScanStarted)" { $nextState = $scanning }

        "$scanning|$($script:SapwoodScanStateEvent_CancelRequested)" { $nextState = $cancelling }
        "$scanning|$($script:SapwoodScanStateEvent_WorkerCompletedClean)" { $nextState = $completed }
        "$scanning|$($script:SapwoodScanStateEvent_WorkerCompletedWithIssues)" { $nextState = $completedWithIssues }
        "$scanning|$($script:SapwoodScanStateEvent_WorkerFailedPartial)" { $nextState = $failedPartial }

        "$cancelling|$($script:SapwoodScanStateEvent_WorkerCancelled)" { $nextState = $cancelledPartial }
        "$cancelling|$($script:SapwoodScanStateEvent_WorkerFailedPartial)" { $nextState = $failedPartial }

        "$completed|$($script:SapwoodScanStateEvent_ConfirmDiscardResults)" { $nextState = $idle }
        "$completedWithIssues|$($script:SapwoodScanStateEvent_ConfirmDiscardResults)" { $nextState = $idle }
        "$cancelledPartial|$($script:SapwoodScanStateEvent_ConfirmDiscardResults)" { $nextState = $idle }
        "$failedPartial|$($script:SapwoodScanStateEvent_ConfirmDiscardResults)" { $nextState = $idle }
    }

    if ($null -eq $nextState) {
        return [pscustomobject]@{
            IsAccepted = $false
            NextState  = $CurrentState
            Reason     = "Transition from state $CurrentState on event '$Event' is not allowed."
        }
    }

    return [pscustomobject]@{
        IsAccepted = $true
        NextState  = [byte]$nextState
        Reason     = ''
    }
}

function Get-SapwoodIssueCategoryValues {
    [CmdletBinding()]
    param()

    @(
        $script:SapwoodIssueCategory_AccessDenied
        $script:SapwoodIssueCategory_NotFoundDuringScan
        $script:SapwoodIssueCategory_EnumerationFailed
        $script:SapwoodIssueCategory_MetadataFailed
        $script:SapwoodIssueCategory_ReparseSkipped
        $script:SapwoodIssueCategory_AllocationUnavailable
        $script:SapwoodIssueCategory_PathUnsupported
        $script:SapwoodIssueCategory_ResourceLimit
    )
}

function Format-SapwoodBinarySize {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $ByteCount
    )

    if ($ByteCount -lt 0) {
        throw 'ByteCount must be non-negative.'
    }

    $unitLabels = @('B', 'KiB', 'MiB', 'GiB', 'TiB')
    $kib = 1024L

    if ($ByteCount -lt $kib) {
        return ('{0} B' -f $ByteCount)
    }

    $unitIndex = 0
    $scaled = [double]$ByteCount
    while ($unitIndex -lt ($unitLabels.Count - 1) -and $scaled -ge $kib) {
        $scaled /= $kib
        $unitIndex++
    }

    if ($scaled -ge 100 -or ($scaled -eq [math]::Floor($scaled))) {
        return ('{0:0} {1}' -f $scaled, $unitLabels[$unitIndex])
    }

    return ('{0:0.##} {1}' -f $scaled, $unitLabels[$unitIndex])
}

# Compact indexed model: root folder is always index 0; root parent index is -1.
[int] $script:SapwoodCompactRootFolderIndex = 0
[int] $script:SapwoodCompactRootParentIndex = -1
# File allocated-bytes list uses this sentinel when the provider value is unknown.
[long] $script:SapwoodAllocatedBytesUnknown = [long]::MinValue

# Age bucket edges (phase 2 section 8; age reference is scan-start UTC ticks).
[long] $script:SapwoodTicksPerDay = 864000000000L
[long] $script:SapwoodAgeBucket30DaysTicks = 30L * $script:SapwoodTicksPerDay
[long] $script:SapwoodAgeBucket365DaysTicks = 365L * $script:SapwoodTicksPerDay
[long] $script:SapwoodAgeBucket1095DaysTicks = 1095L * $script:SapwoodTicksPerDay
[long] $script:SapwoodAgeFutureToleranceTicks = $script:SapwoodTicksPerDay

# Extension rollup keys (phase 2 section 10; worker dictionaries only).
[string] $script:SapwoodExtensionKey_None = '(none)'
[string] $script:SapwoodExtensionKey_Other = '(other)'
[int] $script:SapwoodExtensionKeyMaxLength = 32
[int] $script:SapwoodExtensionKeyMaxDistinct = 512
[string] $script:SapwoodExtensionScope_WholeScan = 'WholeScan'
[string] $script:SapwoodExtensionScope_ThisFolder = 'ThisFolder'
[string] $script:SapwoodExtensionScope_Subtree = 'Subtree'
[int] $script:SapwoodExtensionOwnFileAutoLimit = 100000
[int] $script:SapwoodExtensionSubtreeFileBudget = 200000
[string] $script:SapwoodExtensionSubtreeRefusalStatus = 'This folder and its subfolders exceed 200,000 files. Pick a smaller folder or use the whole-scan rollup.'
[string] $script:SapwoodExtensionTruncationBanner = 'Further extensions are grouped into (other).'

[string[]] $script:SapwoodFolderTreeAgeBucketLabels = @('< 30d', '30d–1y', '1y–3y', '> 3y', 'Unknown')
[string[]] $script:SapwoodFolderTreeAgeBucketListNames = @(
    'FolderAgeSubtreeBytes0'
    'FolderAgeSubtreeBytes1'
    'FolderAgeSubtreeBytes2'
    'FolderAgeSubtreeBytes3'
    'FolderAgeSubtreeBytesUnknown'
)

# Path normalization and scan root validation (PRD section 8; workflow 2).

function Test-SapwoodUncPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    $candidate = $Path.Trim()

    if ($candidate.StartsWith('\\?\UNC\', [StringComparison]::OrdinalIgnoreCase)) {
        $remainder = $candidate.Substring(8)
        $segments = $remainder.Split('\', [StringSplitOptions]::RemoveEmptyEntries)
        return $segments.Count -ge 2
    }

    if (-not $candidate.StartsWith('\\', [StringComparison]::Ordinal)) {
        return $false
    }

    if ($candidate.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    $remainder = $candidate.Substring(2)
    $segments = $remainder.Split('\', [StringSplitOptions]::RemoveEmptyEntries)
    return $segments.Count -ge 2
}

function Test-SapwoodAbsoluteScanRootPathFormat {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    $candidate = $Path.Trim()

    if (Test-SapwoodUncPath -Path $candidate) {
        return $true
    }

    if ($candidate.StartsWith('\\?\', [StringComparison]::OrdinalIgnoreCase)) {
        $extended = $candidate.Substring(4)
        if ($extended -match '^[a-zA-Z]:\\') {
            return $true
        }

        return $false
    }

    if (-not [System.IO.Path]::IsPathRooted($candidate)) {
        return $false
    }

    $pathRoot = [System.IO.Path]::GetPathRoot($candidate)
    if ([string]::IsNullOrEmpty($pathRoot)) {
        return $false
    }

    return $pathRoot -match '^[a-zA-Z]:\\'
}

function ConvertTo-SapwoodAbsoluteScanRootPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $RootPath
    )

    $failure = {
        param(
            [string] $Message,
            [nullable[byte]] $IssueCategory = $null
        )

        return [pscustomobject]@{
            Success       = $false
            Path          = [string]::Empty
            Message       = $Message
            IssueCategory = $IssueCategory
        }
    }

    $trimmed = $RootPath.Trim()
    if ([string]::IsNullOrEmpty($trimmed)) {
        return & $failure 'Scan root path is empty.'
    }

    if ($trimmed.StartsWith('\\.\', [StringComparison]::Ordinal)) {
        return & $failure `
            'Device paths and kernel object namespaces are not supported scan roots.' `
            $script:SapwoodIssueCategory_PathUnsupported
    }

    if (-not (Test-SapwoodAbsoluteScanRootPathFormat -Path $trimmed)) {
        return & $failure 'Scan root must be an absolute local or UNC path (server\share\...).'
    }

    try {
        $normalized = [System.IO.Path]::GetFullPath($trimmed)
    }
    catch {
        return & $failure (
            'The scan root path could not be normalized: ' + $_.Exception.Message
        ) $script:SapwoodIssueCategory_PathUnsupported
    }

    if ([string]::IsNullOrEmpty($normalized)) {
        return & $failure 'The scan root path could not be normalized.' `
            $script:SapwoodIssueCategory_PathUnsupported
    }

    return [pscustomobject]@{
        Success       = $true
        Path          = $normalized
        Message       = [string]::Empty
        IssueCategory = $null
    }
}

function Invoke-SapwoodValidateScanRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $RootPath,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $failedState = $script:SapwoodScanState_FailedBeforeStart

    $invalid = {
        param(
            [string] $Message,
            [string] $NormalizedPath = '',
            [bool] $IsUnc = $false,
            [nullable[byte]] $IssueCategory = $null
        )

        return [pscustomobject]@{
            IsValid         = $false
            NormalizedPath  = $NormalizedPath
            ScanState       = $failedState
            Message         = $Message
            IssueCategory   = $IssueCategory
            IsUnc           = $IsUnc
        }
    }

    $convert = ConvertTo-SapwoodAbsoluteScanRootPath -RootPath $RootPath
    if (-not $convert.Success) {
        return & $invalid -Message $convert.Message -IssueCategory $convert.IssueCategory
    }

    $normalizedPath = $convert.Path
    $isUnc = Test-SapwoodUncPath -Path $normalizedPath

    $directoryInfo = $null
    if ($TestOverride.ContainsKey('DirectoryInfo')) {
        $directoryInfo = $TestOverride['DirectoryInfo']
    }
    else {
        try {
            $directoryInfo = Get-Item -LiteralPath $normalizedPath -Force -ErrorAction Stop
        }
        catch {
            return & $invalid -Message (
                "Scan root was not found or is not accessible: $normalizedPath"
            ) -NormalizedPath $normalizedPath -IsUnc $isUnc
        }
    }

    if (-not $directoryInfo.PSIsContainer) {
        return & $invalid -Message 'Scan root must be a directory, not a file.' `
            -NormalizedPath $normalizedPath -IsUnc $isUnc
    }

    $linkTarget = $null
    if ($TestOverride.ContainsKey('LinkTarget')) {
        $linkTarget = $TestOverride['LinkTarget']
    }
    elseif ($directoryInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $linkTarget = $directoryInfo.LinkTarget

        if ([string]::IsNullOrEmpty($linkTarget)) {
            $targetProperty = $directoryInfo.PSObject.Properties['Target']
            if ($null -ne $targetProperty -and $null -ne $targetProperty.Value) {
                $targetValue = $targetProperty.Value
                if ($targetValue -is [string]) {
                    $linkTarget = $targetValue
                }
                elseif ($targetValue -is [System.Collections.IEnumerable]) {
                    foreach ($entry in $targetValue) {
                        if (-not [string]::IsNullOrEmpty([string]$entry)) {
                            $linkTarget = [string]$entry
                            break
                        }
                    }
                }
            }
        }

        if ([string]::IsNullOrEmpty($linkTarget) `
            -and ($directoryInfo.PSObject.Methods.Name -contains 'ResolveLinkTarget')) {
            try {
                $resolved = $directoryInfo.ResolveLinkTarget($true)
                if ($null -ne $resolved) {
                    $linkTarget = $resolved.FullName
                }
            }
            catch {
                # Non-link reparse points do not resolve as link targets.
            }
        }
    }

    if ($null -ne $linkTarget -and $linkTarget -ne [string]::Empty) {
        return & $invalid -Message (
            'The selected root is a symbolic link or junction (link reparse point). ' +
            'Sapwood does not follow link reparse points; choose the target folder instead.'
        ) -NormalizedPath $normalizedPath -IsUnc $isUnc `
            -IssueCategory $script:SapwoodIssueCategory_ReparseSkipped
    }

    return [pscustomobject]@{
        IsValid        = $true
        NormalizedPath = $normalizedPath
        ScanState      = $script:SapwoodScanState_Idle
        Message        = [string]::Empty
        IssueCategory  = $null
        IsUnc          = $isUnc
    }
}

# =============================================================================
# Section: scan-worker scriptblock
# =============================================================================

function Test-SapwoodFileSystemEntryContainer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Entry
    )

    if (($Entry.Attributes -band [System.IO.FileAttributes]::Directory) -ne 0) {
        return $true
    }

    return [bool]$Entry.PSIsContainer
}

function Process-ReparseMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Entry,

        [Parameter()]
        $IssueStore = $null,

        [Parameter()]
        [string] $EntryPath = '',

        [Parameter()]
        [string] $Operation = 'ProcessEntry',

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    [byte] $recordFlags = [byte]0
    $isDirectory = Test-SapwoodFileSystemEntryContainer -Entry $Entry
    if (-not $isDirectory) {
        if ($Entry.Attributes -band [IO.FileAttributes]::Compressed) {
            $recordFlags = $recordFlags -bor $script:SapwoodFileFlag_Compressed
        }

        if ($Entry.Attributes -band [IO.FileAttributes]::SparseFile) {
            $recordFlags = $recordFlags -bor $script:SapwoodFileFlag_Sparse
        }
    }

    $result = [pscustomobject]@{
        SkipEntry      = $false
        ShouldTraverse = $false
        LogicalLength  = [long]0
        RecordFlags    = $recordFlags
    }

    if (($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
        if ($isDirectory) {
            $result.ShouldTraverse = $true
        }
        else {
            $result.LogicalLength = [long]$Entry.Length
        }

        return $result
    }

    $linkTarget = $null
    try {
        if ($TestOverride.ContainsKey('LinkTarget')) {
            $overrideValue = $TestOverride['LinkTarget']
            if ($overrideValue -eq 'Throw') {
                throw (New-Object System.IO.IOException 'LinkTarget could not be read.')
            }

            $linkTarget = $overrideValue
        }
        elseif ($Entry -is [System.IO.FileSystemInfo]) {
            $linkTarget = $Entry.LinkTarget
        }
        elseif ($Entry.PSObject.Methods['LinkTarget']) {
            $linkTarget = $Entry.LinkTarget()
        }
        else {
            $linkTarget = $Entry.LinkTarget
        }
    }
    catch {
        if ($null -ne $IssueStore) {
            $path = if ([string]::IsNullOrEmpty($EntryPath)) { $Entry.FullName } else { $EntryPath }
            Add-SapwoodIssue -Store $IssueStore `
                -Category $script:SapwoodIssueCategory_MetadataFailed `
                -Operation $Operation -Path $path `
                -Message ('Could not read link target: ' + $_.Exception.Message)
        }

        $result.SkipEntry = $true
        return $result
    }

    if ($null -ne $linkTarget -and $linkTarget -ne [string]::Empty) {
        if ($null -ne $IssueStore) {
            $path = if ([string]::IsNullOrEmpty($EntryPath)) { $Entry.FullName } else { $EntryPath }
            Add-SapwoodIssue -Store $IssueStore `
                -Category $script:SapwoodIssueCategory_ReparseSkipped `
                -Operation $Operation -Path $path `
                -Message 'Link reparse point (symbolic link or junction); entry was not traversed or counted.'
        }

        $result.SkipEntry = $true
        return $result
    }

    $recordFlags = $recordFlags -bor $script:SapwoodFileFlag_NonLinkReparse
    $result.RecordFlags = $recordFlags
    $result.LogicalLength = [long]$Entry.Length

    if ($isDirectory) {
        $result.ShouldTraverse = $true
    }

    return $result
}

function Enumerate-DirectoryStack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Root,

        [Parameter()]
        [scriptblock] $ErrorHandler = $null
    )

    $enumerationOptions = [System.IO.EnumerationOptions]@{
        RecurseSubdirectories    = $false
        IgnoreInaccessible         = $false
        AttributesToSkip           = [System.IO.FileAttributes]::None
        ReturnSpecialDirectories   = $false
    }

    $directoryStack = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $directoryStack.Push([System.IO.DirectoryInfo]::new($Root))

    while ($directoryStack.Count -gt 0) {
        $currentDirectory = $directoryStack.Pop()

        try {
            $entries = $currentDirectory.EnumerateFileSystemInfos('*', $enumerationOptions)
        }
        catch {
            if ($null -ne $ErrorHandler) {
                & $ErrorHandler $currentDirectory.FullName $_
            }

            continue
        }

        foreach ($entry in $entries) {
            $name = $entry.Name
            $attributes = $entry.Attributes
            $lastWriteTimeUtc = $entry.LastWriteTimeUtc
            if ($entry.PSIsContainer) {
                $length = [long]0
            }
            else {
                $length = [long]$entry.Length
            }

            [pscustomobject]@{
                Name             = $name
                Length           = $length
                Attributes       = $attributes
                LastWriteTimeUtc = $lastWriteTimeUtc
                Entry            = $entry
            }

            if (Test-SapwoodFileSystemEntryContainer -Entry $entry) {
                $directoryStack.Push([System.IO.DirectoryInfo]$entry)
            }
        }
    }
}

function Get-SapwoodEnumerationFailureCategory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ErrorRecord
    )

    $exception = $ErrorRecord.Exception
    while ($null -ne $exception) {
        if ($exception -is [System.UnauthorizedAccessException] -or
            $exception -is [System.Security.SecurityException]) {
            return $script:SapwoodIssueCategory_AccessDenied
        }

        if ($exception.HResult -eq [int]0x80070005) {
            return $script:SapwoodIssueCategory_AccessDenied
        }

        $exception = $exception.InnerException
    }

    return $script:SapwoodIssueCategory_EnumerationFailed
}

function Get-SapwoodTopFilesHeapPriority {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $LogicalBytes,

        [Parameter(Mandatory)]
        [int] $FileIndex
    )

    # Min-heap priority: smallest value is the worst retained entry (smallest size, then highest index).
    [bigint] $scaled = ([bigint]$LogicalBytes -shl 31) - [bigint]$FileIndex
    if ($scaled -gt [bigint][long]::MaxValue) {
        return [long]::MaxValue
    }

    if ($scaled -lt [bigint][long]::MinValue) {
        return [long]::MinValue
    }

    return [long]$scaled
}

function New-SapwoodTopFilesHeap {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $Capacity = $script:SapwoodTopFilesCap
    )

    return [pscustomobject]@{
        Capacity                = $Capacity
        Queue                   = [System.Collections.Generic.PriorityQueue[int, long]]::new()
        AdmissionLogicalBytes   = [long]::MinValue
        AdmissionWorstFileIndex = -1
    }
}

function Update-SapwoodTopFilesAdmissionState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Heap,

        [Parameter(Mandatory)]
        $Model
    )

    if ($Heap.Queue.Count -lt $Heap.Capacity) {
        $Heap.AdmissionLogicalBytes = [long]::MinValue
        $Heap.AdmissionWorstFileIndex = -1
        return
    }

    [int] $worstIndex = 0
    [long] $worstPriority = 0
    if ($Heap.Queue.TryPeek([ref]$worstIndex, [ref]$worstPriority)) {
        $Heap.AdmissionWorstFileIndex = $worstIndex
        $Heap.AdmissionLogicalBytes = $Model.FileLogicalBytes[$worstIndex]
    }
}

function Test-SapwoodTopFilesCandidateBeatsWorst {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $NewFileIndex,

        [Parameter(Mandatory)]
        [int] $WorstFileIndex
    )

    [long] $newSize = $Model.FileLogicalBytes[$NewFileIndex]
    [long] $worstSize = $Model.FileLogicalBytes[$WorstFileIndex]

    if ($newSize -gt $worstSize) {
        return $true
    }

    if ($newSize -lt $worstSize) {
        return $false
    }

    return $NewFileIndex -lt $WorstFileIndex
}

function Add-SapwoodTopFilesCandidate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Heap,

        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $FileIndex
    )

    if (-not (Test-SapwoodFileIndex -Model $Model -Index $FileIndex)) {
        throw ('FileIndex {0} is not a valid file index (count {1}).' -f $FileIndex, $Model.FileNames.Count)
    }

    [long] $logicalBytes = $Model.FileLogicalBytes[$FileIndex]
    [long] $priority = Get-SapwoodTopFilesHeapPriority -LogicalBytes $logicalBytes -FileIndex $FileIndex

    if ($Heap.Queue.Count -lt $Heap.Capacity) {
        $null = $Heap.Queue.Enqueue($FileIndex, $priority)
        Update-SapwoodTopFilesAdmissionState -Heap $Heap -Model $Model
        return
    }

    [int] $worstIndex = 0
    [long] $worstPriority = 0
    if (-not $Heap.Queue.TryPeek([ref]$worstIndex, [ref]$worstPriority)) {
        return
    }

    if (-not (Test-SapwoodTopFilesCandidateBeatsWorst -Model $Model -NewFileIndex $FileIndex -WorstFileIndex $worstIndex)) {
        return
    }

    $null = $Heap.Queue.Dequeue()
    $null = $Heap.Queue.Enqueue($FileIndex, $priority)
    Update-SapwoodTopFilesAdmissionState -Heap $Heap -Model $Model
}

function Get-SapwoodTopFilesSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Heap,

        [Parameter(Mandatory)]
        $Model
    )

    # Read the retained set without draining and refilling the heap. Sorting runs entirely in
    # .NET (no PowerShell comparison callbacks): a primary Array.Sort on negated sizes, then only
    # runs of equal size are re-sorted by (lower-cased name, index) ValueTuple keys. Order matches
    # the previous Sort-Object expressions: size descending, name ascending (culture-aware,
    # case-insensitive), file index ascending. ~25 ms -> ~1 ms per 1000 entries; the worker
    # publishes a snapshot every few batches.
    [int] $retainedCount = $Heap.Queue.Count
    $indices = [int[]]::new($retainedCount)
    $negatedSizes = [long[]]::new($retainedCount)
    $fileLogicalBytes = $Model.FileLogicalBytes
    $fileNames = $Model.FileNames
    [int] $slot = 0
    foreach ($item in $Heap.Queue.UnorderedItems) {
        [int] $fileIndex = [int]$item.Item1
        $indices[$slot] = $fileIndex
        $negatedSizes[$slot] = -([long]$fileLogicalBytes[$fileIndex])
        $slot++
    }

    [System.Array]::Sort([Array]$negatedSizes, [Array]$indices)

    [int] $runStart = 0
    while ($runStart -lt $retainedCount) {
        [int] $runEnd = $runStart + 1
        while ($runEnd -lt $retainedCount -and $negatedSizes[$runEnd] -eq $negatedSizes[$runStart]) {
            $runEnd++
        }

        [int] $runLength = $runEnd - $runStart
        if ($runLength -gt 1) {
            $runKeys = [System.ValueTuple[string, int][]]::new($runLength)
            $runItems = [int[]]::new($runLength)
            for ($offset = 0; $offset -lt $runLength; $offset++) {
                [int] $runFileIndex = $indices[$runStart + $offset]
                $runItems[$offset] = $runFileIndex
                $runKeys[$offset] = [System.ValueTuple[string, int]]::new(
                    ([string]$fileNames[$runFileIndex]).ToLowerInvariant(), $runFileIndex)
            }

            [System.Array]::Sort([Array]$runKeys, [Array]$runItems)
            [System.Array]::Copy($runItems, 0, $indices, $runStart, $runLength)
        }

        $runStart = $runEnd
    }

    return $indices
}

function Get-SapwoodTopFilesHeapCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Heap
    )

    return $Heap.Queue.Count
}

function New-SapwoodMemoryGuardState {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $MaxFileRecords = $MaxFileRecords,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $MaxWorkingSetMiB = $MaxWorkingSetMiB,

        [Parameter()]
        [ValidateRange(1, 256)]
        [int] $WorkingSetCheckInterval = $script:SapwoodMemoryGuardWorkingSetCheckIntervalDefault
    )

    if ($WorkingSetCheckInterval -gt $script:SapwoodMemoryGuardWorkingSetCheckIntervalMax) {
        throw (
            'WorkingSetCheckInterval {0} exceeds the maximum of {1} entries.' -f
            $WorkingSetCheckInterval, $script:SapwoodMemoryGuardWorkingSetCheckIntervalMax
        )
    }

    [long] $maxWorkingSetBytes = [long]$MaxWorkingSetMiB * 1024L * 1024L

    return [pscustomobject]@{
        MaxFileRecords           = [long]$MaxFileRecords
        MaxWorkingSetBytes       = $maxWorkingSetBytes
        WorkingSetCheckInterval  = $WorkingSetCheckInterval
        EntriesSinceWorkingSetCheck = 0
        Tripped                  = $false
        ResourceIssueEmitted     = $false
    }
}

function Invoke-SapwoodMemoryGuardTrip {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Guard,

        [Parameter(Mandatory)]
        $IssueStore,

        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter(Mandatory)]
        [string] $Message
    )

    $Guard.Tripped = $true
    if (-not $Guard.ResourceIssueEmitted) {
        Add-SapwoodIssue -Store $IssueStore `
            -Category $script:SapwoodIssueCategory_ResourceLimit `
            -Operation 'MemoryGuard' -Path $RootPath -Message $Message
        $Guard.ResourceIssueEmitted = $true
    }
}

function Test-SapwoodMemoryGuardFileRecordLimit {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Guard,

        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        $IssueStore,

        [Parameter(Mandatory)]
        [string] $RootPath
    )

    if ($Guard.Tripped) {
        return $true
    }

    if ((GetFileCount -Model $Model) -ge $Guard.MaxFileRecords) {
        Invoke-SapwoodMemoryGuardTrip -Guard $Guard -IssueStore $IssueStore -RootPath $RootPath `
            -Message (
                'Scan stopped because the retained file record limit ({0}) was reached.' -f
                $Guard.MaxFileRecords
            )
        return $true
    }

    return $false
}

function Test-SapwoodMemoryGuardWorkingSetSample {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Guard,

        [Parameter(Mandatory)]
        $IssueStore,

        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter()]
        [switch] $Force
    )

    if ($Guard.Tripped) {
        return $true
    }

    if (-not $Force) {
        $Guard.EntriesSinceWorkingSetCheck++
        if ($Guard.EntriesSinceWorkingSetCheck -lt $Guard.WorkingSetCheckInterval) {
            return $false
        }

        $Guard.EntriesSinceWorkingSetCheck = 0
    }

    [long] $workingSet = [long][System.Diagnostics.Process]::GetCurrentProcess().WorkingSet64
    if ($workingSet -gt $Guard.MaxWorkingSetBytes) {
        [long] $observedMiB = [long][Math]::Ceiling($workingSet / (1024.0 * 1024.0))
        [long] $limitMiB = [long][Math]::Ceiling($Guard.MaxWorkingSetBytes / (1024.0 * 1024.0))
        Invoke-SapwoodMemoryGuardTrip -Guard $Guard -IssueStore $IssueStore -RootPath $RootPath `
            -Message (
                'Scan stopped because process working set ({0} MiB) exceeded the limit ({1} MiB).' -f
                $observedMiB, $limitMiB
            )
        return $true
    }

    return $false
}

function Test-SapwoodMemoryGuardAfterBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Guard,

        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        $IssueStore,

        [Parameter(Mandatory)]
        [string] $RootPath
    )

    if (Test-SapwoodMemoryGuardFileRecordLimit -Guard $Guard -Model $Model `
            -IssueStore $IssueStore -RootPath $RootPath) {
        return $true
    }

    return (Test-SapwoodMemoryGuardWorkingSetSample -Guard $Guard -IssueStore $IssueStore `
            -RootPath $RootPath -Force)
}

function Invoke-SapwoodScanTraversal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter()]
        $Model,

        [Parameter()]
        $IssueStore,

        [Parameter()]
        [System.Threading.CancellationToken] $CancellationToken,

        [Parameter()]
        [ValidateRange(1, 256)]
        [int] $CancellationCheckInterval = $script:SapwoodCancellationCheckIntervalDefault,

        [Parameter()]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $MaxFileRecords = $MaxFileRecords,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $MaxWorkingSetMiB = $MaxWorkingSetMiB,

        [Parameter()]
        $MemoryGuard,

        [Parameter()]
        [scriptblock] $OnEntryProcessed,

        [Parameter()]
        [scriptblock] $OnFolderEnumerateStarted,

        [Parameter()]
        [scriptblock] $OnFolderClosed,

        [Parameter()]
        [hashtable] $ScanClock
    )

    if ($CancellationCheckInterval -gt $script:SapwoodCancellationCheckIntervalMax) {
        throw (
            'CancellationCheckInterval {0} exceeds the maximum of {1} entries.' -f
            $CancellationCheckInterval, $script:SapwoodCancellationCheckIntervalMax
        )
    }

    $normalizedRoot = ConvertTo-SapwoodAbsoluteScanRootPath -RootPath $RootPath
    if (-not $normalizedRoot.Success) {
        throw $normalizedRoot.Message
    }

    if ($null -eq $Model) {
        $Model = New-SapwoodCompactModel -RootFolderName $normalizedRoot.Path
    }

    if ($null -eq $IssueStore) {
        $IssueStore = New-SapwoodIssueStore
    }

    if ($null -eq $MemoryGuard) {
        $MemoryGuard = New-SapwoodMemoryGuardState -MaxFileRecords $MaxFileRecords `
            -MaxWorkingSetMiB $MaxWorkingSetMiB
    }

    $token = $CancellationToken
    if (-not $PSBoundParameters.ContainsKey('CancellationToken')) {
        $token = [System.Threading.CancellationToken]::None
    }

    $enumerationOptions = [System.IO.EnumerationOptions]@{
        RecurseSubdirectories  = $false
        IgnoreInaccessible     = $false
        AttributesToSkip       = [System.IO.FileAttributes]::None
        ReturnSpecialDirectories = $false
    }

    $enumeratePhase = 0
    $closePhase = 1
    $frameStack = [System.Collections.Generic.Stack[object]]::new()
    $rootDirectory = [System.IO.DirectoryInfo]::new($normalizedRoot.Path)
    $null = $frameStack.Push([pscustomobject]@{
            Phase       = $closePhase
            FolderIndex = $script:SapwoodCompactRootFolderIndex
        })
    $null = $frameStack.Push([pscustomobject]@{
            Phase       = $enumeratePhase
            FolderIndex = $script:SapwoodCompactRootFolderIndex
            Directory   = $rootDirectory
        })

    [int] $entriesSinceCheck = 0
    [int] $entriesProcessed = 0
    [bool] $cancelled = $false
    [bool] $resourceLimited = $false
    [string] $scanRootPath = $normalizedRoot.Path
    [long] $scanStartedUtcTicks = [DateTime]::UtcNow.Ticks
    if ($null -ne $ScanClock) {
        $ScanClock['ScanStartedUtcTicks'] = $scanStartedUtcTicks
    }

    # Hot-path locals. PRD §7: the bottleneck is PowerShell per-item overhead (a function call
    # costs ~6-7 µs, a property read ~0.3 µs), so the plain-entry body below is straight-line code
    # over cached list references. It must stay equivalent to AddFolder, AddFile,
    # Add-SapwoodFolderOwnFileAggregate, Get-SapwoodFileExtensionKey and
    # Add-SapwoodExtensionRollupFile, which remain the canonical implementations and still
    # serve the rare reparse-point path, Enumerate-DirectoryStack and the tests.
    $folderNames = $Model.FolderNames
    $folderParentIndices = $Model.FolderParentIndices
    $folderOwnLogicalBytes = $Model.FolderOwnLogicalBytes
    $folderSubtreeLogicalBytes = $Model.FolderSubtreeLogicalBytes
    $folderOwnFileCounts = $Model.FolderOwnFileCounts
    $folderOwnFileStartIndices = $Model.FolderOwnFileStartIndices
    $folderChildFolderStartIndices = $Model.FolderChildFolderStartIndices
    $folderChildFolderCounts = $Model.FolderChildFolderCounts
    $folderSubtreeFileCounts = $Model.FolderSubtreeFileCounts
    $folderSubtreeFolderCounts = $Model.FolderSubtreeFolderCounts
    $folderCompressedSparseCounts = $Model.FolderCompressedSparseCounts
    $folderStatusBytes = $Model.FolderStatusBytes
    $folderAgeSubtreeBytes0 = $Model.FolderAgeSubtreeBytes0
    $folderAgeSubtreeBytes1 = $Model.FolderAgeSubtreeBytes1
    $folderAgeSubtreeBytes2 = $Model.FolderAgeSubtreeBytes2
    $folderAgeSubtreeBytes3 = $Model.FolderAgeSubtreeBytes3
    $folderAgeSubtreeBytesUnknown = $Model.FolderAgeSubtreeBytesUnknown
    $folderSubtreeNewestUtcTicks = $Model.FolderSubtreeNewestUtcTicks
    $fileNames = $Model.FileNames
    $fileParentFolderIndices = $Model.FileParentFolderIndices
    $fileLogicalBytes = $Model.FileLogicalBytes
    $fileAllocatedBytes = $Model.FileAllocatedBytes
    $fileUtcTicks = $Model.FileUtcTicks
    $fileFlagsBytes = $Model.FileFlagsBytes

    [int] $attributeDirectory = [int][System.IO.FileAttributes]::Directory
    [int] $attributeReparsePoint = [int][System.IO.FileAttributes]::ReparsePoint
    [int] $attributeCompressed = [int][System.IO.FileAttributes]::Compressed
    [int] $attributeSparseFile = [int][System.IO.FileAttributes]::SparseFile
    [byte] $flagCompressed = $script:SapwoodFileFlag_Compressed
    [byte] $flagSparse = $script:SapwoodFileFlag_Sparse
    [byte] $flagCompressedOrSparse = $flagCompressed -bor $flagSparse
    [long] $allocatedBytesUnknown = $script:SapwoodAllocatedBytesUnknown
    [long] $ageFutureLimitTicks = $scanStartedUtcTicks + $script:SapwoodAgeFutureToleranceTicks
    [long] $ageBucket30DaysTicks = $script:SapwoodAgeBucket30DaysTicks
    [long] $ageBucket365DaysTicks = $script:SapwoodAgeBucket365DaysTicks
    [long] $ageBucket1095DaysTicks = $script:SapwoodAgeBucket1095DaysTicks
    [long] $maxFileRecordsLocal = [long]$MemoryGuard.MaxFileRecords
    [int] $workingSetCheckInterval = [int]$MemoryGuard.WorkingSetCheckInterval
    [int] $entriesSinceWorkingSetCheck = [int]$MemoryGuard.EntriesSinceWorkingSetCheck
    [bool] $hasEntryCallback = $null -ne $OnEntryProcessed

    $rollupBytes = $null
    $rollupCounts = $null
    if ($null -ne $ScanClock -and $null -ne $ScanClock['ExtensionRollupBytes']) {
        $rollupBytes = $ScanClock['ExtensionRollupBytes']
        $rollupCounts = $ScanClock['ExtensionRollupCounts']
    }
    [string] $extensionKeyNone = $script:SapwoodExtensionKey_None
    [string] $extensionKeyOther = $script:SapwoodExtensionKey_Other
    [int] $extensionKeyMaxLength = $script:SapwoodExtensionKeyMaxLength
    [int] $extensionKeyMaxDistinct = $script:SapwoodExtensionKeyMaxDistinct

    while ($frameStack.Count -gt 0) {
        $frame = $frameStack.Pop()

        if ($frame.Phase -eq $closePhase) {
            Invoke-SapwoodCloseFolderRollup -Model $Model -FolderIndex $frame.FolderIndex
            if ($null -ne $OnFolderClosed) {
                & $OnFolderClosed ([int]$frame.FolderIndex)
            }

            continue
        }

        if ($resourceLimited -or $MemoryGuard.Tripped) {
            $resourceLimited = $true
            continue
        }

        if ($cancelled -or $token.IsCancellationRequested) {
            $cancelled = $true
            continue
        }

        [int] $enumerateFolderIndex = [int]$frame.FolderIndex
        $folderOwnFileStartIndices[$enumerateFolderIndex] = $fileNames.Count
        $folderChildFolderStartIndices[$enumerateFolderIndex] = $folderNames.Count
        if ($null -ne $OnFolderEnumerateStarted) {
            & $OnFolderEnumerateStarted $enumerateFolderIndex
        }

        $currentDirectory = [System.IO.DirectoryInfo]$frame.Directory
        try {
            foreach ($entry in $currentDirectory.EnumerateFileSystemInfos('*', $enumerationOptions)) {
                $entriesSinceCheck++
                if ($entriesSinceCheck -ge $CancellationCheckInterval) {
                    $entriesSinceCheck = 0
                    if ($token.IsCancellationRequested) {
                        $cancelled = $true
                        break
                    }
                }

                # Memory guard: Tripped is checked per entry (a batch hook may trip it), the
                # working-set sample keeps its WorkingSetCheckInterval cadence via a local counter.
                if ($MemoryGuard.Tripped) {
                    $resourceLimited = $true
                    break
                }

                $entriesSinceWorkingSetCheck++
                if ($entriesSinceWorkingSetCheck -ge $workingSetCheckInterval) {
                    $entriesSinceWorkingSetCheck = 0
                    $MemoryGuard.EntriesSinceWorkingSetCheck = 0
                    if (Test-SapwoodMemoryGuardWorkingSetSample -Guard $MemoryGuard `
                            -IssueStore $IssueStore -RootPath $scanRootPath -Force) {
                        $resourceLimited = $true
                        break
                    }
                }

                # Metadata reads are the only per-entry operations that may legitimately fail;
                # failures there become MetadataFailed issues. Callback or model errors propagate.
                $name = $null
                [int] $attributes = 0
                [long] $logicalLength = 0
                [long] $utcTicks = 0
                [bool] $isDirectory = $false
                $policy = $null
                try {
                    $name = $entry.Name
                    $attributes = [int]$entry.Attributes
                    $isDirectory = ($attributes -band $attributeDirectory) -ne 0
                    if (($attributes -band $attributeReparsePoint) -ne 0) {
                        $policy = Process-ReparseMetadata -Entry $entry -IssueStore $IssueStore `
                            -EntryPath $entry.FullName -Operation 'ScanEntry'
                        if (-not $isDirectory -and -not $policy.SkipEntry) {
                            $utcTicks = [long]$entry.LastWriteTimeUtc.Ticks
                        }
                    }
                    elseif (-not $isDirectory) {
                        $logicalLength = [long]$entry.Length
                        $utcTicks = [long]$entry.LastWriteTimeUtc.Ticks
                    }
                }
                catch {
                    $entryPath = $currentDirectory.FullName
                    try {
                        if (-not [string]::IsNullOrEmpty($entry.FullName)) {
                            $entryPath = $entry.FullName
                        }
                    }
                    catch {
                        # FullName can fail for entries that disappear during the read.
                    }

                    $category = Get-SapwoodEnumerationFailureCategory -ErrorRecord $_
                    if ($category -eq $script:SapwoodIssueCategory_EnumerationFailed) {
                        $category = $script:SapwoodIssueCategory_MetadataFailed
                    }

                    $message = $_.Exception.Message
                    if ([string]::IsNullOrEmpty($message)) {
                        $message = 'Entry metadata could not be read.'
                    }

                    Add-SapwoodIssue -Store $IssueStore -Category $category `
                        -Operation 'ScanEntry' -Path $entryPath -Message $message
                    continue
                }

                $entriesProcessed++
                if ($hasEntryCallback) {
                    & $OnEntryProcessed $entriesProcessed $entry.FullName
                }

                if ($null -ne $policy) {
                    # Rare path: reparse point. Policy, flags and records come from the canonical
                    # functions so link/non-link behaviour is defined in exactly one place.
                    if ($policy.SkipEntry) {
                        continue
                    }

                    if ($isDirectory) {
                        if ($policy.ShouldTraverse) {
                            if ($resourceLimited -or $MemoryGuard.Tripped) {
                                $resourceLimited = $true
                                break
                            }

                            $childIndex = AddFolder -Model $Model -Name $name -ParentIndex $enumerateFolderIndex
                            $null = $frameStack.Push([pscustomobject]@{
                                    Phase       = $closePhase
                                    FolderIndex = $childIndex
                                })
                            $null = $frameStack.Push([pscustomobject]@{
                                    Phase       = $enumeratePhase
                                    FolderIndex = $childIndex
                                    Directory   = [System.IO.DirectoryInfo]$entry
                                })
                        }

                        continue
                    }

                    if (Test-SapwoodMemoryGuardFileRecordLimit -Guard $MemoryGuard -Model $Model `
                            -IssueStore $IssueStore -RootPath $scanRootPath) {
                        $resourceLimited = $true
                        break
                    }

                    $null = AddFile -Model $Model -Name $name -ParentFolderIndex $enumerateFolderIndex `
                        -LogicalBytes ([long]$policy.LogicalLength) `
                        -AllocatedBytes $allocatedBytesUnknown `
                        -UtcTicks $utcTicks -Flags $policy.RecordFlags
                    Add-SapwoodFolderOwnFileAggregate -Model $Model -FolderIndex $enumerateFolderIndex `
                        -LogicalBytes ([long]$policy.LogicalLength) -Flags $policy.RecordFlags `
                        -ScanStartedUtcTicks $scanStartedUtcTicks -FileUtcTicks $utcTicks
                    if ($null -ne $rollupBytes) {
                        Add-SapwoodExtensionRollupFile -WorkerState $ScanClock -FileName $name `
                            -LogicalBytes ([long]$policy.LogicalLength)
                    }

                    continue
                }

                if ($isDirectory) {
                    if ($resourceLimited -or $MemoryGuard.Tripped) {
                        $resourceLimited = $true
                        break
                    }

                    # Inline AddFolder.
                    [int] $childIndex = $folderNames.Count
                    $folderNames.Add($name)
                    $folderParentIndices.Add($enumerateFolderIndex)
                    $folderOwnLogicalBytes.Add(0L)
                    $folderSubtreeLogicalBytes.Add(0L)
                    $folderOwnFileCounts.Add(0)
                    $folderOwnFileStartIndices.Add(0)
                    $folderChildFolderStartIndices.Add(0)
                    $folderChildFolderCounts.Add(0)
                    $folderSubtreeFileCounts.Add(0)
                    $folderSubtreeFolderCounts.Add(0)
                    $folderCompressedSparseCounts.Add(0)
                    $folderStatusBytes.Add([byte]0)
                    $folderAgeSubtreeBytes0.Add(0L)
                    $folderAgeSubtreeBytes1.Add(0L)
                    $folderAgeSubtreeBytes2.Add(0L)
                    $folderAgeSubtreeBytes3.Add(0L)
                    $folderAgeSubtreeBytesUnknown.Add(0L)
                    $folderSubtreeNewestUtcTicks.Add(0L)
                    $folderChildFolderCounts[$enumerateFolderIndex] = $folderChildFolderCounts[$enumerateFolderIndex] + 1

                    $null = $frameStack.Push([pscustomobject]@{
                            Phase       = $closePhase
                            FolderIndex = $childIndex
                        })
                    $null = $frameStack.Push([pscustomobject]@{
                            Phase       = $enumeratePhase
                            FolderIndex = $childIndex
                            Directory   = [System.IO.DirectoryInfo]$entry
                        })

                    continue
                }

                # Plain file. Record cap check mirrors Test-SapwoodMemoryGuardFileRecordLimit;
                # the function is only invoked when it would trip so the issue text stays with it.
                if ($fileNames.Count -ge $maxFileRecordsLocal) {
                    if (Test-SapwoodMemoryGuardFileRecordLimit -Guard $MemoryGuard -Model $Model `
                            -IssueStore $IssueStore -RootPath $scanRootPath) {
                        $resourceLimited = $true
                        break
                    }
                }

                [byte] $recordFlags = 0
                if (($attributes -band $attributeCompressed) -ne 0) {
                    $recordFlags = $recordFlags -bor $flagCompressed
                }
                if (($attributes -band $attributeSparseFile) -ne 0) {
                    $recordFlags = $recordFlags -bor $flagSparse
                }

                # Inline AddFile.
                $fileNames.Add($name)
                $fileParentFolderIndices.Add($enumerateFolderIndex)
                $fileLogicalBytes.Add($logicalLength)
                $fileAllocatedBytes.Add($allocatedBytesUnknown)
                $fileUtcTicks.Add($utcTicks)
                $fileFlagsBytes.Add($recordFlags)

                # Inline Add-SapwoodFolderOwnFileAggregate.
                $folderOwnLogicalBytes[$enumerateFolderIndex] = $folderOwnLogicalBytes[$enumerateFolderIndex] + $logicalLength
                $folderOwnFileCounts[$enumerateFolderIndex] = $folderOwnFileCounts[$enumerateFolderIndex] + 1
                $folderSubtreeLogicalBytes[$enumerateFolderIndex] = $folderSubtreeLogicalBytes[$enumerateFolderIndex] + $logicalLength
                $folderSubtreeFileCounts[$enumerateFolderIndex] = $folderSubtreeFileCounts[$enumerateFolderIndex] + 1

                if ($utcTicks -gt 0 -and $utcTicks -le $ageFutureLimitTicks) {
                    [long] $ageTicks = $scanStartedUtcTicks - $utcTicks
                    if ($ageTicks -lt $ageBucket30DaysTicks) {
                        $folderAgeSubtreeBytes0[$enumerateFolderIndex] = $folderAgeSubtreeBytes0[$enumerateFolderIndex] + $logicalLength
                    }
                    elseif ($ageTicks -lt $ageBucket365DaysTicks) {
                        $folderAgeSubtreeBytes1[$enumerateFolderIndex] = $folderAgeSubtreeBytes1[$enumerateFolderIndex] + $logicalLength
                    }
                    elseif ($ageTicks -lt $ageBucket1095DaysTicks) {
                        $folderAgeSubtreeBytes2[$enumerateFolderIndex] = $folderAgeSubtreeBytes2[$enumerateFolderIndex] + $logicalLength
                    }
                    else {
                        $folderAgeSubtreeBytes3[$enumerateFolderIndex] = $folderAgeSubtreeBytes3[$enumerateFolderIndex] + $logicalLength
                    }

                    if ($utcTicks -gt $folderSubtreeNewestUtcTicks[$enumerateFolderIndex]) {
                        $folderSubtreeNewestUtcTicks[$enumerateFolderIndex] = $utcTicks
                    }
                }
                else {
                    $folderAgeSubtreeBytesUnknown[$enumerateFolderIndex] = $folderAgeSubtreeBytesUnknown[$enumerateFolderIndex] + $logicalLength
                }

                if (($recordFlags -band $flagCompressedOrSparse) -ne 0) {
                    $folderCompressedSparseCounts[$enumerateFolderIndex] = $folderCompressedSparseCounts[$enumerateFolderIndex] + 1
                }

                if ($null -eq $rollupBytes) {
                    continue
                }

                # Inline Get-SapwoodFileExtensionKey + Add-SapwoodExtensionRollupFile.
                [string] $extensionKey = $extensionKeyNone
                [int] $lastDot = $name.LastIndexOf('.')
                if ($lastDot -ge 1 -and $lastDot -lt ($name.Length - 1)) {
                    $extensionKey = $name.Substring($lastDot + 1).ToLowerInvariant()
                    if ($extensionKey.Length -gt $extensionKeyMaxLength) {
                        $extensionKey = $extensionKeyOther
                    }
                    else {
                        foreach ($extensionChar in $extensionKey.ToCharArray()) {
                            if ([char]::IsControl($extensionChar)) {
                                $extensionKey = $extensionKeyOther
                                break
                            }
                        }
                    }
                }

                if ($extensionKey -ne $extensionKeyOther -and -not $rollupBytes.ContainsKey($extensionKey)) {
                    [int] $distinctKeys = $rollupBytes.Count
                    if ($rollupBytes.ContainsKey($extensionKeyOther)) {
                        $distinctKeys--
                    }

                    if ($distinctKeys -ge $extensionKeyMaxDistinct) {
                        $extensionKey = $extensionKeyOther
                        $ScanClock['ExtensionRollupTruncated'] = $true
                    }
                }

                [long] $rollupCurrentBytes = 0L
                if ($rollupBytes.ContainsKey($extensionKey)) {
                    $rollupCurrentBytes = $rollupBytes[$extensionKey]
                }
                $rollupBytes[$extensionKey] = $rollupCurrentBytes + $logicalLength

                [int] $rollupCurrentCount = 0
                if ($rollupCounts.ContainsKey($extensionKey)) {
                    $rollupCurrentCount = $rollupCounts[$extensionKey]
                }
                $rollupCounts[$extensionKey] = $rollupCurrentCount + 1
            }
        }
        catch {
            $category = Get-SapwoodEnumerationFailureCategory -ErrorRecord $_
            $message = $_.Exception.Message
            if ([string]::IsNullOrEmpty($message)) {
                $message = 'Directory enumeration failed.'
            }

            Add-SapwoodIssue -Store $IssueStore -Category $category `
                -Operation 'EnumerateDirectory' -Path $currentDirectory.FullName -Message $message
        }
    }

    $MemoryGuard.EntriesSinceWorkingSetCheck = $entriesSinceWorkingSetCheck

    [byte] $scanState = $script:SapwoodScanState_Completed
    if ($resourceLimited -or $MemoryGuard.Tripped) {
        $scanState = $script:SapwoodScanState_FailedPartial
    }
    elseif ($cancelled -or $token.IsCancellationRequested) {
        $scanState = $script:SapwoodScanState_CancelledPartial
    }
    elseif ((Get-SapwoodIssueTotalCount -Store $IssueStore) -gt 0) {
        $scanState = $script:SapwoodScanState_CompletedWithIssues
    }

    [long] $scanFinishedUtcTicks = [DateTime]::UtcNow.Ticks
    if ($null -ne $ScanClock) {
        $ScanClock['ScanFinishedUtcTicks'] = $scanFinishedUtcTicks
    }

    return [pscustomobject]@{
        Model                = $Model
        IssueStore           = $IssueStore
        ScanState            = $scanState
        EntriesProcessed     = $entriesProcessed
        MemoryGuard          = $MemoryGuard
        ScanStartedUtcTicks  = $scanStartedUtcTicks
        ScanFinishedUtcTicks = $scanFinishedUtcTicks
    }
}

function Invoke-SapwoodHeadlessScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter()]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $MaxFileRecords = $MaxFileRecords,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $MaxWorkingSetMiB = $MaxWorkingSetMiB,

        [Parameter()]
        [System.Threading.CancellationToken] $CancellationToken,

        [Parameter()]
        [scriptblock] $OnEntryProcessed
    )

    $validation = Invoke-SapwoodValidateScanRoot -RootPath $RootPath
    if (-not $validation.IsValid) {
        $issueStore = New-SapwoodIssueStore
        if ($null -ne $validation.IssueCategory) {
            Add-SapwoodIssue -Store $issueStore -Category $validation.IssueCategory `
                -Operation 'ValidateScanRoot' -Path $RootPath -Message $validation.Message
        }

        return [pscustomobject]@{
            Model            = $null
            IssueStore       = $issueStore
            ScanState        = $validation.ScanState
            EntriesProcessed = 0
            MemoryGuard      = $null
            Validation       = $validation
        }
    }

    $traversalParams = @{
        RootPath          = $validation.NormalizedPath
        MaxFileRecords    = $MaxFileRecords
        MaxWorkingSetMiB  = $MaxWorkingSetMiB
    }

    if ($PSBoundParameters.ContainsKey('CancellationToken')) {
        $traversalParams['CancellationToken'] = $CancellationToken
    }

    if ($null -ne $OnEntryProcessed) {
        $traversalParams['OnEntryProcessed'] = $OnEntryProcessed
    }

    $scanClock = @{}
    Initialize-SapwoodWorkerExtensionRollup -WorkerState $scanClock
    $traversalParams['ScanClock'] = $scanClock
    $traversalResult = Invoke-SapwoodScanTraversal @traversalParams

    return [pscustomobject]@{
        Model                   = $traversalResult.Model
        IssueStore              = $traversalResult.IssueStore
        ScanState               = $traversalResult.ScanState
        EntriesProcessed        = $traversalResult.EntriesProcessed
        MemoryGuard             = $traversalResult.MemoryGuard
        ScanStartedUtcTicks     = $traversalResult.ScanStartedUtcTicks
        ScanFinishedUtcTicks    = $traversalResult.ScanFinishedUtcTicks
        ExtensionRollupIncluded = $true
        ExtensionRollupTruncated = [bool]$scanClock['ExtensionRollupTruncated']
        ExtensionRollupBytes    = [System.Collections.Generic.Dictionary[string, long]]::new($scanClock['ExtensionRollupBytes'])
        ExtensionRollupCounts   = [System.Collections.Generic.Dictionary[string, int]]::new($scanClock['ExtensionRollupCounts'])
    }
}

function Resolve-SapwoodHeadlessRootPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RootPath
    )

    $trimmed = $RootPath.Trim()
    if ([string]::IsNullOrEmpty($trimmed)) {
        return $trimmed
    }

    $absolute = if (Test-SapwoodAbsoluteScanRootPathFormat -Path $trimmed) {
        [System.IO.Path]::GetFullPath($trimmed)
    }
    else {
        [System.IO.Path]::GetFullPath((Join-Path (Get-Location).Path $trimmed))
    }

    $manifestPath = Join-Path $absolute 'expected-logical.json'
    $treeRoot = Join-Path $absolute 'tree'
    $setupScript = Join-Path $absolute 'Setup-StandardTreeFixture.ps1'

    if (-not (Test-Path -LiteralPath $treeRoot -PathType Container) -and (Test-Path -LiteralPath $setupScript)) {
        $null = & $setupScript
    }

    if ((Test-Path -LiteralPath $manifestPath) -and (Test-Path -LiteralPath $treeRoot -PathType Container)) {
        return $treeRoot
    }

    return $absolute
}

function New-SapwoodHeadlessScanResultSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ScanResult,

        [Parameter(Mandatory)]
        [string] $ScanGuid
    )

    [int] $fileCount = 0
    [long] $logicalTotal = 0
    if ($null -ne $ScanResult.Model) {
        $fileCount = GetFileCount -Model $ScanResult.Model
        $logicalTotal = [long]$ScanResult.Model.FolderSubtreeLogicalBytes[$script:SapwoodCompactRootFolderIndex]
    }

    [int] $issueTotal = 0
    $categoryCounts = @{}
    if ($null -ne $ScanResult.IssueStore) {
        $issueTotal = Get-SapwoodIssueTotalCount -Store $ScanResult.IssueStore
        foreach ($entry in $ScanResult.IssueStore.CategoryCounts.GetEnumerator()) {
            if ($entry.Value -gt 0) {
                $categoryCounts[[string]$entry.Key] = [int]$entry.Value
            }
        }
    }

    $summary = @{
        ScanGuid              = $ScanGuid
        ScanState             = [byte]$ScanResult.ScanState
        FileCount             = $fileCount
        LogicalTotal          = $logicalTotal
        IssueTotalCount       = $issueTotal
        IssueCategoryCounts   = $categoryCounts
    }

    if ($null -ne $ScanResult.PSObject.Properties['ScanStartedUtcTicks']) {
        $summary['scanStartedUtcTicks'] = [long]$ScanResult.ScanStartedUtcTicks
    }

    if ($null -ne $ScanResult.PSObject.Properties['ScanFinishedUtcTicks']) {
        $summary['scanFinishedUtcTicks'] = [long]$ScanResult.ScanFinishedUtcTicks
    }

    if ($null -ne $ScanResult.Model) {
        [int] $rootIndex = $script:SapwoodCompactRootFolderIndex
        $summary['rootAge0Bytes'] = [long]$ScanResult.Model.FolderAgeSubtreeBytes0[$rootIndex]
        $summary['rootAge1Bytes'] = [long]$ScanResult.Model.FolderAgeSubtreeBytes1[$rootIndex]
        $summary['rootAge2Bytes'] = [long]$ScanResult.Model.FolderAgeSubtreeBytes2[$rootIndex]
        $summary['rootAge3Bytes'] = [long]$ScanResult.Model.FolderAgeSubtreeBytes3[$rootIndex]
        $summary['rootAgeUnknownBytes'] = [long]$ScanResult.Model.FolderAgeSubtreeBytesUnknown[$rootIndex]
        $summary['rootNewestWriteUtcTicks'] = [long]$ScanResult.Model.FolderSubtreeNewestUtcTicks[$rootIndex]
    }

    if ($null -ne $ScanResult.PSObject.Properties['ExtensionRollupIncluded']) {
        $summary['extensionRollupIncluded'] = [bool]$ScanResult.ExtensionRollupIncluded
    }

    if ($null -ne $ScanResult.PSObject.Properties['ExtensionRollupTruncated']) {
        $summary['extensionRollupTruncated'] = [bool]$ScanResult.ExtensionRollupTruncated
    }

    if ($null -ne $ScanResult.PSObject.Properties['ExtensionRollupBytes'] -and
        $null -ne $ScanResult.ExtensionRollupBytes) {
        $summary['extensionRollupBytes'] = Convert-SapwoodExtensionRollupBytesDictionaryToHashtable `
            -Dictionary $ScanResult.ExtensionRollupBytes
    }

    if ($null -ne $ScanResult.PSObject.Properties['ExtensionRollupCounts'] -and
        $null -ne $ScanResult.ExtensionRollupCounts) {
        $summary['extensionRollupCounts'] = Convert-SapwoodExtensionRollupCountsDictionaryToHashtable `
            -Dictionary $ScanResult.ExtensionRollupCounts
    }

    return $summary
}

function Write-SapwoodHeadlessSnapshotIfRequested {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ScanResult,

        [Parameter(Mandatory)]
        [string] $ScanGuid,

        [Parameter(Mandatory)]
        [string] $ScanRootPath,

        [Parameter(Mandatory)]
        [string] $SnapshotPath
    )

    $outcome = @{}

    if ($null -eq $ScanResult.Model) {
        $outcome['snapshotError'] = 'Snapshot requires a completed scan model.'
        return $outcome
    }

    $trimmed = $SnapshotPath.Trim()
    if ([string]::IsNullOrEmpty($trimmed)) {
        return $outcome
    }

    try {
        $destination = [System.IO.Path]::GetFullPath($trimmed)
    }
    catch {
        $outcome['snapshotError'] = $_.Exception.Message
        return $outcome
    }

    $parentDir = [System.IO.Path]::GetDirectoryName($destination)
    if ([string]::IsNullOrEmpty($parentDir) -or -not (Test-Path -LiteralPath $parentDir -PathType Container)) {
        $outcome['snapshotError'] = 'Snapshot parent directory does not exist.'
        return $outcome
    }

    $extensionRollup = $null
    if ($null -ne $ScanResult.PSObject.Properties['ExtensionRollupBytes'] -and
        $null -ne $ScanResult.ExtensionRollupBytes) {
        $extensionRollup = @{
            Bytes     = $ScanResult.ExtensionRollupBytes
            Counts    = $ScanResult.ExtensionRollupCounts
            Truncated = [bool]$ScanResult.ExtensionRollupTruncated
        }
    }

    $allocation = (Get-AllocationCapability).Status

    $metadata = @{
        ScanId                     = $ScanGuid
        RootPath                   = $ScanRootPath
        ScanState                  = [byte]$ScanResult.ScanState
        ScanIdentity               = ''
        AllocationCapabilityStatus = $allocation
    }

    if ($null -ne $ScanResult.PSObject.Properties['ScanStartedUtcTicks']) {
        $metadata['ScanStartedUtcTicks'] = [long]$ScanResult.ScanStartedUtcTicks
    }

    if ($null -ne $ScanResult.PSObject.Properties['ScanFinishedUtcTicks']) {
        $metadata['ScanFinishedUtcTicks'] = [long]$ScanResult.ScanFinishedUtcTicks
    }

    if ($null -ne $ScanResult.PSObject.Properties['ExtensionRollupTruncated']) {
        $metadata['ExtensionTruncated'] = [bool]$ScanResult.ExtensionRollupTruncated
    }

    try {
        Write-SapwoodSnapshotFile -Path $destination -Model $ScanResult.Model `
            -ExtensionRollup $extensionRollup -Metadata $metadata
        $outcome['snapshotPath'] = $destination
    }
    catch {
        $outcome['snapshotError'] = $_.Exception.Message
    }

    return $outcome
}

function Get-SapwoodHeadlessKeywordReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ScanResult,

        [Parameter(Mandatory)]
        [string] $KeywordFile
    )

    $outcome = @{}

    try {
        $loaded = Read-SapwoodKeywordFile -Path $KeywordFile
    }
    catch {
        $outcome['keywordsError'] = $_.Exception.Message
        return $outcome
    }

    if ($null -eq $ScanResult.Model) {
        $outcome['keywordsError'] = 'Keyword matching requires a scan model.'
        return $outcome
    }

    $report = Get-SapwoodKeywordReport -ModelLists $ScanResult.Model -Keywords $loaded.Keywords
    $search = $report.Search

    $perKeyword = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($row in $report.SummaryRows) {
        $null = $perKeyword.Add(@{
                keyword    = [string]$row['Keyword']
                folderHits = [int]$row['FolderHits']
                fileHits   = [int]$row['FileHits']
                fileBytes  = [long]$row['LogicalBytes']
            })
    }

    $folders = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($row in $report.FolderRows) {
        $null = $folders.Add(@{
                path        = [string]$row['Path']
                kind        = [string]$row['Kind']
                keywords    = [string]$row['Keywords']
                ownHits     = [int]$row['OwnHits']
                subtreeHits = [int]$row['SubtreeHits']
                logicalBytes = [long]$row['LogicalBytes']
            })
    }

    $files = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($row in $report.FileRows) {
        $null = $files.Add(@{
                path         = [string]$row['Path']
                keywords     = [string]$row['Keywords']
                logicalBytes = [long]$row['LogicalBytes']
            })
    }

    $outcome['keywords'] = @{
        keywordFile          = [string]$loaded.Path
        keywords             = [string[]]$loaded.Keywords
        skippedShort         = [int]$loaded.SkippedShort
        skippedDuplicate     = [int]$loaded.SkippedDuplicate
        keywordListTruncated = [bool]$loaded.Truncated
        folderNameMatchCount = [int]$search.FolderHitIndices.Count
        fileMatchCount       = [int]$search.FileHitIndices.Count
        folderRowTotal       = [int]$report.FolderTotal
        fileRowTotal         = [int]$report.FileTotal
        capped               = [bool]$report.IsCapped
        perKeyword           = @($perKeyword)
        folders              = @($folders)
        files                = @($files)
    }

    return $outcome
}

function Invoke-SapwoodHeadlessEntryPoint {
    [CmdletBinding()]
    param()

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
        SkipWpfLoad  = $true
    }

    if ([string]::IsNullOrWhiteSpace($RootPath)) {
        $Host.UI.WriteErrorLine('Headless scan requires -RootPath.')
        exit 1
    }

    $scanGuid = [guid]::NewGuid().ToString()
    $resolvedRoot = Resolve-SapwoodHeadlessRootPath -RootPath $RootPath
    $scanResult = Invoke-SapwoodHeadlessScan -RootPath $resolvedRoot `
        -MaxFileRecords $MaxFileRecords -MaxWorkingSetMiB $MaxWorkingSetMiB
    $summary = New-SapwoodHeadlessScanResultSummary -ScanResult $scanResult -ScanGuid $scanGuid

    if (-not [string]::IsNullOrWhiteSpace($KeywordFile)) {
        $keywordOutcome = Get-SapwoodHeadlessKeywordReport -ScanResult $scanResult -KeywordFile $KeywordFile
        foreach ($entry in $keywordOutcome.GetEnumerator()) {
            $summary[$entry.Key] = $entry.Value
        }
    }

    if ([bool]$Headless -and -not [string]::IsNullOrWhiteSpace($SnapshotPath)) {
        $snapshotOutcome = Write-SapwoodHeadlessSnapshotIfRequested `
            -ScanResult $scanResult `
            -ScanGuid $scanGuid `
            -ScanRootPath $resolvedRoot `
            -SnapshotPath $SnapshotPath
        foreach ($entry in $snapshotOutcome.GetEnumerator()) {
            $summary[$entry.Key] = $entry.Value
        }
    }

    # Depth 5 keeps the nested keywords block (perKeyword/folders/files arrays of objects) as JSON objects.
    $summary | ConvertTo-Json -Compress -Depth 5 | Write-Output

    if ([byte]$scanResult.ScanState -eq $script:SapwoodScanState_FailedBeforeStart) {
        exit 1
    }

    exit 0
}

function New-SapwoodScanWorkerTerminal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState,

        [Parameter()]
        [string] $Message = '',

        [Parameter()]
        [long] $ScanFinishedUtcTicks = 0
    )

    return [pscustomobject]@{
        Kind                 = 'Terminal'
        ScanState            = $ScanState
        Message              = $Message
        EntryCount           = 0
        PayloadBytes         = [long]0
        ScanFinishedUtcTicks = $ScanFinishedUtcTicks
    }
}

# Parsed and invoked inside the worker runspace after that runspace dot-sources this script.
# No parent-scope variables; Start-SapwoodScanWorker passes arguments only.
$script:SapwoodScanWorkerScript = @'
param(
    [string] $RootPath,
    $CancellationToken,
    $ResultQueue,
    $ModelLists,
    [bool] $AllocationCapability,
    [long] $MaxFileRecords,
    [int] $MaxWorkingSetMiB
)
$script:SapwoodAllocationCapability = $AllocationCapability
Invoke-SapwoodScanWorkerCore -RootPath $RootPath -CancellationToken $CancellationToken -ResultQueue $ResultQueue -ModelLists $ModelLists -AllocationCapability $AllocationCapability -MaxFileRecords $MaxFileRecords -MaxWorkingSetMiB $MaxWorkingSetMiB
'@

function Invoke-SapwoodScanWorkerCore {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter(Mandatory)]
        $ResultQueue,

        [Parameter()]
        $CancellationToken,

        [Parameter()]
        $ModelLists,

        [Parameter()]
        [bool] $AllocationCapability = $false,

        [Parameter()]
        [long] $MaxFileRecords = 2000000,

        [Parameter()]
        [int] $MaxWorkingSetMiB = 1536
    )

    $script:SapwoodAllocationCapability = $AllocationCapability

    $userToken = [System.Threading.CancellationToken]::None
    if ($null -ne $CancellationToken) {
        $userToken = [System.Threading.CancellationToken]$CancellationToken
    }

    $linked = [System.Threading.CancellationTokenSource]::CreateLinkedTokenSource($userToken)
    $terminal = $null

    $script:SapwoodActiveWorkerState = @{
        Queue         = $ResultQueue
        ModelLists    = $ModelLists
        Linked        = $linked
        QueueFailed   = $false
        FileCursor    = 0
        IssueCursor   = 0
        EntriesAtFlush = 0
        LastProgress  = ''
        PendingFolders = [System.Collections.Generic.HashSet[int]]::new()
        Model         = $null
        Issues        = $null
        Guard         = $null
        Heap          = $null
        Throttle           = $null
        RootPath           = $RootPath
        LastSentIssueTotal = 0
        OpenFolderIndex    = -1
        ScanStartedUtcTicks  = 0
        ScanFinishedUtcTicks = 0
    }

    function Send-SapwoodWorkerBatch {
        param(
            [bool] $Force,
            [bool] $ForceHeap
        )

        if ($script:SapwoodActiveWorkerState.QueueFailed -or $null -eq $script:SapwoodActiveWorkerState.Model) {
            return
        }

        if ($script:SapwoodActiveWorkerState.Linked.IsCancellationRequested -and -not $Force) {
            return
        }

        [int] $fileCount = GetFileCount -Model $script:SapwoodActiveWorkerState.Model
        $heap = $script:SapwoodActiveWorkerState.Heap
        $heapModel = $script:SapwoodActiveWorkerState.Model
        $heapLogicalBytes = $heapModel.FileLogicalBytes
        [int] $heapCapacity = [int]$heap.Capacity
        for ($i = [int]$script:SapwoodActiveWorkerState.FileCursor; $i -lt $fileCount; $i++) {
            # Admission pre-check: once the heap is full a candidate only enters when it is strictly
            # larger than the retained worst (a newer index never wins a size tie), so the call and
            # its bigint priority are skipped for the common rejected file.
            if ($heap.Queue.Count -ge $heapCapacity -and $heapLogicalBytes[$i] -le $heap.AdmissionLogicalBytes) {
                continue
            }

            Add-SapwoodTopFilesCandidate -Heap $heap -Model $heapModel -FileIndex $i
        }

        [int] $newFileCount = $fileCount - [int]$script:SapwoodActiveWorkerState.FileCursor
        [int] $sampleCount = $script:SapwoodActiveWorkerState.Issues.SampleTimestampUtcTicks.Count
        $issueSamples = [System.Collections.Generic.List[hashtable]]::new()
        for ($s = [int]$script:SapwoodActiveWorkerState.IssueCursor; $s -lt $sampleCount; $s++) {
            $null = $issueSamples.Add(@{
                    Category          = [byte]$script:SapwoodActiveWorkerState.Issues.SampleCategoryBytes[$s]
                    Operation         = [string]$script:SapwoodActiveWorkerState.Issues.SampleOperations[$s]
                    Path              = [string]$script:SapwoodActiveWorkerState.Issues.SamplePaths[$s]
                    Message           = [string]$script:SapwoodActiveWorkerState.Issues.SampleMessages[$s]
                    TimestampUtcTicks = [long]$script:SapwoodActiveWorkerState.Issues.SampleTimestampUtcTicks[$s]
                })
        }

        [int] $openFolderIndex = [int]$script:SapwoodActiveWorkerState.OpenFolderIndex
        if (Test-SapwoodFolderIndex -Model $script:SapwoodActiveWorkerState.Model -Index $openFolderIndex) {
            $null = $script:SapwoodActiveWorkerState.PendingFolders.Add($openFolderIndex)
        }

        $folderUpdates = [int[]]::new($script:SapwoodActiveWorkerState.PendingFolders.Count)
        [int] $folderSlot = 0
        foreach ($folderIndex in $script:SapwoodActiveWorkerState.PendingFolders) {
            $folderUpdates[$folderSlot] = $folderIndex
            $folderSlot++
        }

        [int] $issueTotal = (Get-SapwoodIssueTotalCount -Store $script:SapwoodActiveWorkerState.Issues)
        [bool] $issueTotalChanged = $issueTotal -ne [int]$script:SapwoodActiveWorkerState.LastSentIssueTotal
        $hasWork = $Force -or $newFileCount -gt 0 -or $issueSamples.Count -gt 0 -or $folderUpdates.Length -gt 0 -or $issueTotalChanged
        if (-not $hasWork) {
            return
        }

        $includeHeap = Update-SapwoodHeapSnapshotThrottle -Throttle $script:SapwoodActiveWorkerState.Throttle
        if ($ForceHeap) {
            $includeHeap = $true
        }

        $heapSnapshot = $null
        if ($includeHeap) {
            $heapSnapshot = @(Get-SapwoodTopFilesSnapshot -Heap $script:SapwoodActiveWorkerState.Heap -Model $script:SapwoodActiveWorkerState.Model)
        }

        [long] $rootLogical = [long]$script:SapwoodActiveWorkerState.Model.FolderSubtreeLogicalBytes[$script:SapwoodCompactRootFolderIndex]
        $batchCounts = Get-SapwoodIssueStoreCountsForBatch `
            -Store $script:SapwoodActiveWorkerState.Issues `
            -FileCount $fileCount `
            -FolderCount (GetFolderCount -Model $script:SapwoodActiveWorkerState.Model) `
            -RootSubtreeLogicalBytes $rootLogical `
            -ScanStartedUtcTicks $script:SapwoodActiveWorkerState.ScanStartedUtcTicks
        Add-SapwoodExtensionRollupToBatchCounts -Counts $batchCounts `
            -WorkerState $script:SapwoodActiveWorkerState -IncludeExtensionRollup $includeHeap

        $batch = New-SapwoodScanBatch `
            -FolderIndexUpdates $folderUpdates `
            -NewFileIndexStart ([int]$script:SapwoodActiveWorkerState.FileCursor) `
            -NewFileIndexCount $newFileCount `
            -IssueSamples $issueSamples.ToArray() `
            -ProgressPath $script:SapwoodActiveWorkerState.LastProgress `
            -Counts $batchCounts `
            -HeapSnapshot $heapSnapshot `
            -IncludeHeapSnapshot $includeHeap `
            -OpenFolderIndex ([int]$script:SapwoodActiveWorkerState.OpenFolderIndex)

        $added = Add-SapwoodScanResultBatch -Queue $script:SapwoodActiveWorkerState.Queue -Batch $batch `
            -TimeoutMilliseconds -1 -CancellationToken $script:SapwoodActiveWorkerState.Linked.Token
        if (-not $added) {
            if (-not $script:SapwoodActiveWorkerState.Linked.IsCancellationRequested) {
                $script:SapwoodActiveWorkerState.QueueFailed = $true
                $script:SapwoodActiveWorkerState.Linked.Cancel()
            }

            return
        }

        $script:SapwoodActiveWorkerState.FileCursor = $fileCount
        $script:SapwoodActiveWorkerState.IssueCursor = $sampleCount
        $script:SapwoodActiveWorkerState.LastSentIssueTotal = $issueTotal
        $script:SapwoodActiveWorkerState.PendingFolders.Clear()
    }

    function Publish-SapwoodWorkerModelLists {
        param($Model)

        if ($null -eq $script:SapwoodActiveWorkerState.ModelLists -or $null -eq $Model) {
            return
        }

        foreach ($property in $Model.PSObject.Properties) {
            $script:SapwoodActiveWorkerState.ModelLists[$property.Name] = $property.Value
        }
    }

    function Send-SapwoodWorkerTerminal {
        param(
            [byte] $ScanState,
            [string] $Message,
            [long] $ScanFinishedUtcTicks = 0
        )

        $terminalState = New-SapwoodScanWorkerTerminal -ScanState $ScanState -Message $Message `
            -ScanFinishedUtcTicks $ScanFinishedUtcTicks
        if (-not $script:SapwoodActiveWorkerState.QueueFailed) {
            $added = Add-SapwoodScanResultBatch -Queue $script:SapwoodActiveWorkerState.Queue -Batch $terminalState `
                -TimeoutMilliseconds -1 -CancellationToken $script:SapwoodActiveWorkerState.Linked.Token
            if (-not $added -and -not $script:SapwoodActiveWorkerState.Linked.IsCancellationRequested) {
                $script:SapwoodActiveWorkerState.QueueFailed = $true
            }
        }

        if ($script:SapwoodActiveWorkerState.QueueFailed -and $terminalState.ScanState -ne $script:SapwoodScanState_FailedPartial) {
            $terminalState = New-SapwoodScanWorkerTerminal `
                -ScanState $script:SapwoodScanState_FailedPartial `
                -Message 'Scan result queue rejected a worker batch.'
            $null = Add-SapwoodScanResultBatch -Queue $script:SapwoodActiveWorkerState.Queue -Batch $terminalState `
                -TimeoutMilliseconds 1000 -CancellationToken ([System.Threading.CancellationToken]::None)
        }

        return $terminalState
    }

    try {
        $validation = Invoke-SapwoodValidateScanRoot -RootPath $RootPath
        if (-not $validation.IsValid) {
            $terminal = Send-SapwoodWorkerTerminal -ScanState $validation.ScanState -Message $validation.Message
            return $terminal
        }

        $script:SapwoodActiveWorkerState.RootPath = $validation.NormalizedPath
        $script:SapwoodActiveWorkerState.LastProgress = $validation.NormalizedPath
        $script:SapwoodActiveWorkerState.Model = New-SapwoodCompactModel -RootFolderName $validation.NormalizedPath
        $script:SapwoodActiveWorkerState.Issues = New-SapwoodIssueStore
        $script:SapwoodActiveWorkerState.Guard = New-SapwoodMemoryGuardState -MaxFileRecords $MaxFileRecords -MaxWorkingSetMiB $MaxWorkingSetMiB
        $script:SapwoodActiveWorkerState.Heap = New-SapwoodTopFilesHeap
        $script:SapwoodActiveWorkerState.Throttle = New-SapwoodHeapSnapshotThrottle
        Initialize-SapwoodWorkerExtensionRollup -WorkerState $script:SapwoodActiveWorkerState
        Publish-SapwoodWorkerModelLists -Model $script:SapwoodActiveWorkerState.Model

        $result = Invoke-SapwoodScanTraversal -RootPath $validation.NormalizedPath `
            -Model $script:SapwoodActiveWorkerState.Model -IssueStore $script:SapwoodActiveWorkerState.Issues -MemoryGuard $script:SapwoodActiveWorkerState.Guard `
            -CancellationToken $linked.Token -MaxFileRecords $MaxFileRecords -MaxWorkingSetMiB $MaxWorkingSetMiB `
            -ScanClock $script:SapwoodActiveWorkerState `
            -OnFolderEnumerateStarted {
                param([int] $FolderIndex)
                $null = $script:SapwoodActiveWorkerState.PendingFolders.Add($FolderIndex)
                $script:SapwoodActiveWorkerState.OpenFolderIndex = $FolderIndex
            } -OnFolderClosed {
                param([int] $FolderIndex)
                $null = $script:SapwoodActiveWorkerState.PendingFolders.Add($FolderIndex)
                [int] $parentIndex = [int]$script:SapwoodActiveWorkerState.Model.FolderParentIndices[$FolderIndex]
                if (Test-SapwoodFolderIndex -Model $script:SapwoodActiveWorkerState.Model -Index $parentIndex) {
                    $null = $script:SapwoodActiveWorkerState.PendingFolders.Add($parentIndex)
                    $script:SapwoodActiveWorkerState.OpenFolderIndex = $parentIndex
                }
                else {
                    $script:SapwoodActiveWorkerState.OpenFolderIndex = -1
                }
            } -OnEntryProcessed {
                param([int] $ProcessedCount, [string] $EntryPath)
                if (-not [string]::IsNullOrEmpty($EntryPath)) {
                    $script:SapwoodActiveWorkerState.LastProgress = $EntryPath
                }

                $sinceFlush = $ProcessedCount - [int]$script:SapwoodActiveWorkerState.EntriesAtFlush
                if ($sinceFlush -ge $script:SapwoodCancellationCheckIntervalDefault) {
                    Send-SapwoodWorkerBatch -Force $false -ForceHeap $false
                    if (Test-SapwoodMemoryGuardAfterBatch -Guard $script:SapwoodActiveWorkerState.Guard -Model $script:SapwoodActiveWorkerState.Model `
                            -IssueStore $script:SapwoodActiveWorkerState.Issues -RootPath $script:SapwoodActiveWorkerState.RootPath) {
                        $script:SapwoodActiveWorkerState.Linked.Cancel()
                    }

                    $script:SapwoodActiveWorkerState.EntriesAtFlush = $ProcessedCount
                }
            }

        Send-SapwoodWorkerBatch -Force $true -ForceHeap $true
        if (Test-SapwoodMemoryGuardAfterBatch -Guard $script:SapwoodActiveWorkerState.Guard -Model $script:SapwoodActiveWorkerState.Model `
                -IssueStore $script:SapwoodActiveWorkerState.Issues -RootPath $script:SapwoodActiveWorkerState.RootPath) {
            $resultScanState = $script:SapwoodScanState_FailedPartial
        }
        else {
            $resultScanState = $result.ScanState
        }

        if ($script:SapwoodActiveWorkerState.QueueFailed) {
            $resultScanState = $script:SapwoodScanState_FailedPartial
        }

        $terminal = Send-SapwoodWorkerTerminal -ScanState $resultScanState -Message '' `
            -ScanFinishedUtcTicks $result.ScanFinishedUtcTicks
        return $terminal
    }
    catch {
        $message = $_.Exception.Message
        if ([string]::IsNullOrEmpty($message)) {
            $message = 'Scan worker failed.'
        }

        try {
            $terminal = Send-SapwoodWorkerTerminal -ScanState $script:SapwoodScanState_FailedPartial -Message $message
        }
        catch {
            $terminal = New-SapwoodScanWorkerTerminal -ScanState $script:SapwoodScanState_FailedPartial -Message $message
        }

        return $terminal
    }
    finally {
        $linked.Dispose()
        $script:SapwoodActiveWorkerState = $null
    }
}

function Start-SapwoodScanWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter(Mandatory)]
        $ResultQueue,

        [Parameter()]
        [System.Threading.CancellationToken] $CancellationToken,

        [Parameter()]
        $ModelLists = $null,

        [Parameter()]
        [bool] $AllocationCapability = $false,

        [Parameter()]
        [long] $MaxFileRecords = 2000000,

        [Parameter()]
        [int] $MaxWorkingSetMiB = 1536,

        [Parameter()]
        [string] $ScriptPath,

        [Parameter()]
        [string] $WorkerPipelineScript
    )

    if ([string]::IsNullOrEmpty($ScriptPath)) {
        $ScriptPath = Join-Path $PSScriptRoot 'Sapwood.ps1'
    }

    if ($null -eq $ModelLists) {
        $ModelLists = @{}
    }

    $token = [System.Threading.CancellationToken]::None
    if ($PSBoundParameters.ContainsKey('CancellationToken')) {
        $token = $CancellationToken
    }

    $initialState = [System.Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
    $runspace = [runspacefactory]::CreateRunspace($initialState)
    $runspace.Name = 'SapwoodScanWorker'
    $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
    $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
    $runspace.Open()

    $powershell = [powershell]::Create()
    $powershell.Runspace = $runspace
    if (-not [string]::IsNullOrEmpty($WorkerPipelineScript)) {
        $null = $powershell.AddScript($WorkerPipelineScript).
            AddArgument($RootPath).
            AddArgument($token).
            AddArgument($ResultQueue).
            AddArgument($ModelLists).
            AddArgument([bool]$AllocationCapability).
            AddArgument([long]$MaxFileRecords).
            AddArgument([int]$MaxWorkingSetMiB)
    }
    else {
        $null = $powershell.AddScript('param([string] $Path) . $Path').AddArgument($ScriptPath)
        $null = $powershell.AddStatement()
        $null = $powershell.AddScript($script:SapwoodScanWorkerScript).
            AddArgument($RootPath).
            AddArgument($token).
            AddArgument($ResultQueue).
            AddArgument($ModelLists).
            AddArgument([bool]$AllocationCapability).
            AddArgument([long]$MaxFileRecords).
            AddArgument([int]$MaxWorkingSetMiB)
    }

    $handle = $powershell.BeginInvoke()
    return [pscustomobject]@{
        Runspace    = $runspace
        PowerShell  = $powershell
        Handle      = $handle
        ModelLists  = $ModelLists
    }
}

function Wait-SapwoodScanWorker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Session,

        [Parameter()]
        [int] $TimeoutMilliseconds = 60000
    )

    $finished = $Session.Handle.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)
    if (-not $finished) {
        $Session.PowerShell.Stop()
        throw "Scan worker did not exit within $TimeoutMilliseconds ms."
    }

    $output = @($Session.PowerShell.EndInvoke($Session.Handle))
    $errors = @($Session.PowerShell.Streams.Error)
    $Session.PowerShell.Dispose()
    if ($Session.Runspace.RunspaceStateInfo.State -eq [System.Management.Automation.Runspaces.RunspaceState]::Opened) {
        $Session.Runspace.Close()
    }

    $Session.Runspace.Dispose()

    if ($errors.Count -gt 0) {
        $text = ($errors | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
        throw $text
    }

    return $output
}

# =============================================================================
# Section: aggregation
# =============================================================================

function New-SapwoodCompactModel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $RootFolderName
    )

    $model = [pscustomobject]@{
        FolderNames                   = [System.Collections.Generic.List[string]]::new()
        FolderParentIndices           = [System.Collections.Generic.List[int]]::new()
        FolderOwnLogicalBytes         = [System.Collections.Generic.List[long]]::new()
        FolderSubtreeLogicalBytes     = [System.Collections.Generic.List[long]]::new()
        FolderOwnFileCounts           = [System.Collections.Generic.List[int]]::new()
        FolderOwnFileStartIndices     = [System.Collections.Generic.List[int]]::new()
        FolderChildFolderStartIndices = [System.Collections.Generic.List[int]]::new()
        FolderChildFolderCounts       = [System.Collections.Generic.List[int]]::new()
        FolderSubtreeFileCounts       = [System.Collections.Generic.List[int]]::new()
        FolderSubtreeFolderCounts     = [System.Collections.Generic.List[int]]::new()
        FolderCompressedSparseCounts  = [System.Collections.Generic.List[int]]::new()
        FolderStatusBytes             = [System.Collections.Generic.List[byte]]::new()
        FolderAgeSubtreeBytes0        = [System.Collections.Generic.List[long]]::new()
        FolderAgeSubtreeBytes1        = [System.Collections.Generic.List[long]]::new()
        FolderAgeSubtreeBytes2        = [System.Collections.Generic.List[long]]::new()
        FolderAgeSubtreeBytes3        = [System.Collections.Generic.List[long]]::new()
        FolderAgeSubtreeBytesUnknown  = [System.Collections.Generic.List[long]]::new()
        FolderSubtreeNewestUtcTicks   = [System.Collections.Generic.List[long]]::new()
        FileNames                     = [System.Collections.Generic.List[string]]::new()
        FileParentFolderIndices       = [System.Collections.Generic.List[int]]::new()
        FileLogicalBytes              = [System.Collections.Generic.List[long]]::new()
        FileAllocatedBytes            = [System.Collections.Generic.List[long]]::new()
        FileUtcTicks                  = [System.Collections.Generic.List[long]]::new()
        FileFlagsBytes                = [System.Collections.Generic.List[byte]]::new()
    }

    $null = $model.FolderNames.Add($RootFolderName)
    $null = $model.FolderParentIndices.Add($script:SapwoodCompactRootParentIndex)
    $null = $model.FolderOwnLogicalBytes.Add([long]0)
    $null = $model.FolderSubtreeLogicalBytes.Add([long]0)
    $null = $model.FolderOwnFileCounts.Add(0)
    $null = $model.FolderOwnFileStartIndices.Add(0)
    $null = $model.FolderChildFolderStartIndices.Add(0)
    $null = $model.FolderChildFolderCounts.Add(0)
    $null = $model.FolderSubtreeFileCounts.Add(0)
    $null = $model.FolderSubtreeFolderCounts.Add(0)
    $null = $model.FolderCompressedSparseCounts.Add(0)
    $null = $model.FolderStatusBytes.Add([byte]0)
    $null = $model.FolderAgeSubtreeBytes0.Add([long]0)
    $null = $model.FolderAgeSubtreeBytes1.Add([long]0)
    $null = $model.FolderAgeSubtreeBytes2.Add([long]0)
    $null = $model.FolderAgeSubtreeBytes3.Add([long]0)
    $null = $model.FolderAgeSubtreeBytesUnknown.Add([long]0)
    $null = $model.FolderSubtreeNewestUtcTicks.Add([long]0)

    return $model
}

function GetFolderCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model
    )

    return $Model.FolderNames.Count
}

function GetFileCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model
    )

    return $Model.FileNames.Count
}

function Test-SapwoodFolderIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $Index
    )

    return ($Index -ge 0 -and $Index -lt $Model.FolderNames.Count)
}

function Test-SapwoodFileIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $Index
    )

    return ($Index -ge 0 -and $Index -lt $Model.FileNames.Count)
}

function AddFolder {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [int] $ParentIndex
    )

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $ParentIndex)) {
        throw ('ParentIndex {0} is not a valid folder index (count {1}).' -f $ParentIndex, $Model.FolderNames.Count)
    }

    $index = $Model.FolderNames.Count
    $null = $Model.FolderNames.Add($Name)
    $null = $Model.FolderParentIndices.Add($ParentIndex)
    $null = $Model.FolderOwnLogicalBytes.Add([long]0)
    $null = $Model.FolderSubtreeLogicalBytes.Add([long]0)
    $null = $Model.FolderOwnFileCounts.Add(0)
    $null = $Model.FolderOwnFileStartIndices.Add(0)
    $null = $Model.FolderChildFolderStartIndices.Add(0)
    $null = $Model.FolderChildFolderCounts.Add(0)
    $null = $Model.FolderSubtreeFileCounts.Add(0)
    $null = $Model.FolderSubtreeFolderCounts.Add(0)
    $null = $Model.FolderCompressedSparseCounts.Add(0)
    $null = $Model.FolderStatusBytes.Add([byte]0)
    $null = $Model.FolderAgeSubtreeBytes0.Add([long]0)
    $null = $Model.FolderAgeSubtreeBytes1.Add([long]0)
    $null = $Model.FolderAgeSubtreeBytes2.Add([long]0)
    $null = $Model.FolderAgeSubtreeBytes3.Add([long]0)
    $null = $Model.FolderAgeSubtreeBytesUnknown.Add([long]0)
    $null = $Model.FolderSubtreeNewestUtcTicks.Add([long]0)

    [int] $parentChildCount = [int]$Model.FolderChildFolderCounts[$ParentIndex]
    $Model.FolderChildFolderCounts[$ParentIndex] = $parentChildCount + 1

    return $index
}

function AddFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [int] $ParentFolderIndex,

        [Parameter(Mandatory)]
        [long] $LogicalBytes,

        [long]
        $AllocatedBytes = $script:SapwoodAllocatedBytesUnknown,

        [Parameter(Mandatory)]
        [long] $UtcTicks,

        [Parameter(Mandatory)]
        [byte] $Flags
    )

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $ParentFolderIndex)) {
        throw ('ParentFolderIndex {0} is not a valid folder index (count {1}).' -f $ParentFolderIndex, $Model.FolderNames.Count)
    }

    $index = $Model.FileNames.Count
    $null = $Model.FileNames.Add($Name)
    $null = $Model.FileParentFolderIndices.Add($ParentFolderIndex)
    $null = $Model.FileLogicalBytes.Add($LogicalBytes)
    $null = $Model.FileAllocatedBytes.Add([long]$AllocatedBytes)
    $null = $Model.FileUtcTicks.Add($UtcTicks)
    $null = $Model.FileFlagsBytes.Add($Flags)

    return $index
}

function Get-SapwoodFileExtensionKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $FileName
    )

    if ([string]::IsNullOrEmpty($FileName)) {
        return $script:SapwoodExtensionKey_None
    }

    [int] $lastDot = $FileName.LastIndexOf('.')
    if ($lastDot -lt 1) {
        return $script:SapwoodExtensionKey_None
    }

    [string] $extension = $FileName.Substring($lastDot + 1)
    if ($extension.Length -eq 0) {
        return $script:SapwoodExtensionKey_None
    }

    [string] $key = $extension.ToLowerInvariant()
    if ($key.Length -gt $script:SapwoodExtensionKeyMaxLength) {
        return $script:SapwoodExtensionKey_Other
    }

    foreach ($ch in $key.ToCharArray()) {
        if ([char]::IsControl($ch)) {
            return $script:SapwoodExtensionKey_Other
        }
    }

    return $key
}

function Initialize-SapwoodWorkerExtensionRollup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $WorkerState
    )

    $WorkerState['ExtensionRollupBytes'] = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
    $WorkerState['ExtensionRollupCounts'] = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    $WorkerState['ExtensionRollupTruncated'] = $false
}

function Add-SapwoodExtensionRollupFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $WorkerState,

        [Parameter(Mandatory)]
        [string] $FileName,

        [Parameter(Mandatory)]
        [long] $LogicalBytes
    )

    $rollupBytes = $WorkerState['ExtensionRollupBytes']
    $rollupCounts = $WorkerState['ExtensionRollupCounts']
    if ($null -eq $rollupBytes -or $null -eq $rollupCounts) {
        throw 'WorkerState is missing extension rollup dictionaries.'
    }

    [string] $key = Get-SapwoodFileExtensionKey -FileName $FileName
    if ($key -ne $script:SapwoodExtensionKey_Other -and -not $rollupBytes.ContainsKey($key)) {
        [int] $distinctKeys = $rollupBytes.Count
        if ($rollupBytes.ContainsKey($script:SapwoodExtensionKey_Other)) {
            $distinctKeys--
        }

        if ($distinctKeys -ge $script:SapwoodExtensionKeyMaxDistinct) {
            $key = $script:SapwoodExtensionKey_Other
            $WorkerState['ExtensionRollupTruncated'] = $true
        }
    }

    [long] $currentBytes = [long]0
    if ($rollupBytes.ContainsKey($key)) {
        $currentBytes = [long]$rollupBytes[$key]
    }

    [long] $updatedBytes = $currentBytes + $LogicalBytes
    $rollupBytes[$key] = $updatedBytes

    [int] $currentCount = 0
    if ($rollupCounts.ContainsKey($key)) {
        $currentCount = [int]$rollupCounts[$key]
    }

    $rollupCounts[$key] = $currentCount + 1
}

function Add-SapwoodFolderOwnFileAggregate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $FolderIndex,

        [Parameter(Mandatory)]
        [long] $LogicalBytes,

        [Parameter(Mandatory)]
        [byte] $Flags,

        [Parameter()]
        [long] $ScanStartedUtcTicks = 0,

        [Parameter()]
        [long] $FileUtcTicks = 0
    )

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $FolderIndex)) {
        throw ('FolderIndex {0} is not a valid folder index (count {1}).' -f $FolderIndex, $Model.FolderNames.Count)
    }

    [long] $ownLogical = [long]$Model.FolderOwnLogicalBytes[$FolderIndex]
    [long] $updatedOwnLogical = $ownLogical + $LogicalBytes
    $Model.FolderOwnLogicalBytes[$FolderIndex] = $updatedOwnLogical

    [int] $ownFileCount = $Model.FolderOwnFileCounts[$FolderIndex]
    $Model.FolderOwnFileCounts[$FolderIndex] = $ownFileCount + 1

    [long] $subtreeLogical = [long]$Model.FolderSubtreeLogicalBytes[$FolderIndex]
    [long] $updatedSubtreeLogical = $subtreeLogical + $LogicalBytes
    $Model.FolderSubtreeLogicalBytes[$FolderIndex] = $updatedSubtreeLogical

    [int] $subtreeFileCount = $Model.FolderSubtreeFileCounts[$FolderIndex]
    $Model.FolderSubtreeFileCounts[$FolderIndex] = $subtreeFileCount + 1

    $ageList = $Model.FolderAgeSubtreeBytesUnknown
    [bool] $fileCountsForSubtreeNewest = $false
    if ($FileUtcTicks -gt 0) {
        [long] $futureLimit = $ScanStartedUtcTicks + $script:SapwoodAgeFutureToleranceTicks
        if ($FileUtcTicks -le $futureLimit) {
            [long] $ageTicks = $ScanStartedUtcTicks - $FileUtcTicks
            if ($ageTicks -lt $script:SapwoodAgeBucket30DaysTicks) {
                $ageList = $Model.FolderAgeSubtreeBytes0
                $fileCountsForSubtreeNewest = $true
            }
            elseif ($ageTicks -lt $script:SapwoodAgeBucket365DaysTicks) {
                $ageList = $Model.FolderAgeSubtreeBytes1
                $fileCountsForSubtreeNewest = $true
            }
            elseif ($ageTicks -lt $script:SapwoodAgeBucket1095DaysTicks) {
                $ageList = $Model.FolderAgeSubtreeBytes2
                $fileCountsForSubtreeNewest = $true
            }
            else {
                $ageList = $Model.FolderAgeSubtreeBytes3
                $fileCountsForSubtreeNewest = $true
            }
        }
    }

    [long] $ageBytes = [long]$ageList[$FolderIndex]
    [long] $updatedAgeBytes = $ageBytes + $LogicalBytes
    $ageList[$FolderIndex] = $updatedAgeBytes

    if ($fileCountsForSubtreeNewest) {
        [long] $currentNewest = [long]$Model.FolderSubtreeNewestUtcTicks[$FolderIndex]
        if ($FileUtcTicks -gt $currentNewest) {
            $Model.FolderSubtreeNewestUtcTicks[$FolderIndex] = $FileUtcTicks
        }
    }

    $isCompressedOrSparse = ($Flags -band ($script:SapwoodFileFlag_Compressed -bor $script:SapwoodFileFlag_Sparse)) -ne 0
    if ($isCompressedOrSparse) {
        [int] $compressedSparseCount = $Model.FolderCompressedSparseCounts[$FolderIndex]
        $Model.FolderCompressedSparseCounts[$FolderIndex] = $compressedSparseCount + 1
    }
}

function Invoke-SapwoodCloseFolderRollup {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $FolderIndex
    )

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $FolderIndex)) {
        throw ('FolderIndex {0} is not a valid folder index (count {1}).' -f $FolderIndex, $Model.FolderNames.Count)
    }

    # Own bytes already sit in the subtree slot; ownLogicalBytes stays a [long] local for the promotion contract.
    [long] $ownLogicalBytes = [long]$Model.FolderOwnLogicalBytes[$FolderIndex]
    [long] $finalSubtreeLogicalBytes = [long]$Model.FolderSubtreeLogicalBytes[$FolderIndex]
    $null = $ownLogicalBytes

    [int] $finalSubtreeFileCount = $Model.FolderSubtreeFileCounts[$FolderIndex]

    $parentIndex = $Model.FolderParentIndices[$FolderIndex]
    if ($parentIndex -eq $script:SapwoodCompactRootParentIndex) {
        return
    }

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $parentIndex)) {
        throw ('ParentIndex {0} is not a valid folder index (count {1}).' -f $parentIndex, $Model.FolderNames.Count)
    }

    [long] $parentSubtreeLogicalBytes = [long]$Model.FolderSubtreeLogicalBytes[$parentIndex]
    [long] $updatedParentSubtreeLogicalBytes = $parentSubtreeLogicalBytes + $finalSubtreeLogicalBytes
    $Model.FolderSubtreeLogicalBytes[$parentIndex] = $updatedParentSubtreeLogicalBytes

    [int] $parentSubtreeFileCount = $Model.FolderSubtreeFileCounts[$parentIndex]
    $Model.FolderSubtreeFileCounts[$parentIndex] = $parentSubtreeFileCount + $finalSubtreeFileCount

    [long] $childAgeBytes0 = [long]$Model.FolderAgeSubtreeBytes0[$FolderIndex]
    [long] $parentAgeBytes0 = [long]$Model.FolderAgeSubtreeBytes0[$parentIndex]
    [long] $updatedParentAgeBytes0 = $parentAgeBytes0 + $childAgeBytes0
    $Model.FolderAgeSubtreeBytes0[$parentIndex] = $updatedParentAgeBytes0

    [long] $childAgeBytes1 = [long]$Model.FolderAgeSubtreeBytes1[$FolderIndex]
    [long] $parentAgeBytes1 = [long]$Model.FolderAgeSubtreeBytes1[$parentIndex]
    [long] $updatedParentAgeBytes1 = $parentAgeBytes1 + $childAgeBytes1
    $Model.FolderAgeSubtreeBytes1[$parentIndex] = $updatedParentAgeBytes1

    [long] $childAgeBytes2 = [long]$Model.FolderAgeSubtreeBytes2[$FolderIndex]
    [long] $parentAgeBytes2 = [long]$Model.FolderAgeSubtreeBytes2[$parentIndex]
    [long] $updatedParentAgeBytes2 = $parentAgeBytes2 + $childAgeBytes2
    $Model.FolderAgeSubtreeBytes2[$parentIndex] = $updatedParentAgeBytes2

    [long] $childAgeBytes3 = [long]$Model.FolderAgeSubtreeBytes3[$FolderIndex]
    [long] $parentAgeBytes3 = [long]$Model.FolderAgeSubtreeBytes3[$parentIndex]
    [long] $updatedParentAgeBytes3 = $parentAgeBytes3 + $childAgeBytes3
    $Model.FolderAgeSubtreeBytes3[$parentIndex] = $updatedParentAgeBytes3

    [long] $childAgeBytesUnknown = [long]$Model.FolderAgeSubtreeBytesUnknown[$FolderIndex]
    [long] $parentAgeBytesUnknown = [long]$Model.FolderAgeSubtreeBytesUnknown[$parentIndex]
    [long] $updatedParentAgeBytesUnknown = $parentAgeBytesUnknown + $childAgeBytesUnknown
    $Model.FolderAgeSubtreeBytesUnknown[$parentIndex] = $updatedParentAgeBytesUnknown

    [long] $childNewestUtcTicks = [long]$Model.FolderSubtreeNewestUtcTicks[$FolderIndex]
    [long] $parentNewestUtcTicks = [long]$Model.FolderSubtreeNewestUtcTicks[$parentIndex]
    if ($childNewestUtcTicks -gt $parentNewestUtcTicks) {
        $Model.FolderSubtreeNewestUtcTicks[$parentIndex] = $childNewestUtcTicks
    }

    [int] $parentSubtreeFolderCount = $Model.FolderSubtreeFolderCounts[$parentIndex]
    [int] $childDescendantFolderCount = $Model.FolderSubtreeFolderCounts[$FolderIndex]
    $Model.FolderSubtreeFolderCounts[$parentIndex] = $parentSubtreeFolderCount + 1 + $childDescendantFolderCount

    [int] $parentCompressedSparseCount = $Model.FolderCompressedSparseCounts[$parentIndex]
    [int] $childCompressedSparseCount = $Model.FolderCompressedSparseCounts[$FolderIndex]
    $Model.FolderCompressedSparseCounts[$parentIndex] = $parentCompressedSparseCount + $childCompressedSparseCount

    # FolderStatusBytes are per-folder; own vs descendant incompleteness is not merged on rollup.
}

function Join-SapwoodReconstructedPathSegment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $ParentPath,

        [Parameter(Mandatory)]
        [string] $Segment
    )

    if ([string]::IsNullOrEmpty($Segment)) {
        throw 'Path segment must not be null or empty.'
    }

    if ([string]::IsNullOrEmpty($ParentPath)) {
        return $Segment
    }

    if ($ParentPath -match '^[A-Za-z]:$') {
        return ('{0}\{1}' -f $ParentPath, $Segment)
    }

    if ($ParentPath.EndsWith('\', [StringComparison]::Ordinal)) {
        if ($ParentPath -match '^[A-Za-z]:\\$' -or (Test-SapwoodUncPath -Path $ParentPath)) {
            return $ParentPath + $Segment
        }

        $trimmed = $ParentPath.TrimEnd('\')
        if ([string]::IsNullOrEmpty($trimmed)) {
            throw 'Invalid parent path for reconstruction.'
        }

        return ('{0}\{1}' -f $trimmed, $Segment)
    }

    return ('{0}\{1}' -f $ParentPath, $Segment)
}

function Get-FolderPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $Index
    )

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $Index)) {
        throw ('Folder index {0} is out of range (count {1}).' -f $Index, $Model.FolderNames.Count)
    }

    if ($Index -eq $script:SapwoodCompactRootFolderIndex) {
        return $Model.FolderNames[$Index]
    }

    $segments = [System.Collections.Generic.List[string]]::new()
    $current = $Index
    $visited = @{}

    while ($current -ne $script:SapwoodCompactRootFolderIndex) {
        if ($visited.ContainsKey($current)) {
            throw ('Folder parent chain contains a cycle at index {0}.' -f $current)
        }

        $visited[$current] = $true

        if (-not (Test-SapwoodFolderIndex -Model $Model -Index $current)) {
            throw ('Folder index {0} in parent chain is out of range (count {1}).' -f $current, $Model.FolderNames.Count)
        }

        $null = $segments.Add($Model.FolderNames[$current])
        $parentIndex = $Model.FolderParentIndices[$current]
        if ($parentIndex -eq $script:SapwoodCompactRootParentIndex) {
            throw ('Folder index {0} has invalid parent index {1}.' -f $current, $script:SapwoodCompactRootParentIndex)
        }

        $current = $parentIndex
    }

    $path = $Model.FolderNames[$script:SapwoodCompactRootFolderIndex]
    for ($i = $segments.Count - 1; $i -ge 0; $i--) {
        $path = Join-SapwoodReconstructedPathSegment -ParentPath $path -Segment $segments[$i]
    }

    return $path
}

function Get-FilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $FileIndex
    )

    if (-not (Test-SapwoodFileIndex -Model $Model -Index $FileIndex)) {
        throw ('File index {0} is out of range (count {1}).' -f $FileIndex, $Model.FileNames.Count)
    }

    $folderIndex = $Model.FileParentFolderIndices[$FileIndex]
    $folderPath = Get-FolderPath -Model $Model -Index $folderIndex
    $fileName = $Model.FileNames[$FileIndex]

    return Join-SapwoodReconstructedPathSegment -ParentPath $folderPath -Segment $fileName
}

function Get-SapwoodOwnFileRange {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [int] $FolderIndex
    )

    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $FolderIndex -lt 0 -or $FolderIndex -ge $folderNames.Count) {
        throw ('FolderIndex {0} is not a valid folder index (count {1}).' -f $FolderIndex, $(if ($null -eq $folderNames) { 0 } else { $folderNames.Count }))
    }

    $startIndices = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderOwnFileStartIndices'
    [int] $start = 0
    if ($null -ne $startIndices -and $FolderIndex -lt $startIndices.Count) {
        $start = [int]$startIndices[$FolderIndex]
    }

    $parentIndices = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileParentFolderIndices'
    [int] $length = 0
    if ($null -ne $parentIndices) {
        [int] $index = $start
        while ($index -lt $parentIndices.Count -and [int]$parentIndices[$index] -eq $FolderIndex) {
            $length++
            $index++
        }
    }

    return ,@($start, $length)
}

function Get-SapwoodChildFolderRange {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [int] $FolderIndex
    )

    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $FolderIndex -lt 0 -or $FolderIndex -ge $folderNames.Count) {
        throw ('FolderIndex {0} is not a valid folder index (count {1}).' -f $FolderIndex, $(if ($null -eq $folderNames) { 0 } else { $folderNames.Count }))
    }

    $startIndices = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderChildFolderStartIndices'
    [int] $start = 0
    if ($null -ne $startIndices -and $FolderIndex -lt $startIndices.Count) {
        $start = [int]$startIndices[$FolderIndex]
    }

    $parentIndices = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderParentIndices'
    [int] $length = 0
    if ($null -ne $parentIndices) {
        [int] $index = $start
        while ($index -lt $parentIndices.Count -and [int]$parentIndices[$index] -eq $FolderIndex) {
            $length++
            $index++
        }
    }

    return ,@($start, $length)
}

function Test-SapwoodResolvedPathsEqual {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $LeftPath,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $RightPath
    )

    $left = $LeftPath.Trim()
    $right = $RightPath.Trim()
    if ($left.Length -eq 0 -or $right.Length -eq 0) {
        return $false
    }

    $leftTrimmed = $left.TrimEnd('\')
    $rightTrimmed = $right.TrimEnd('\')
    if ($leftTrimmed.Length -eq 0 -or $rightTrimmed.Length -eq 0) {
        return $false
    }

    return [string]::Equals($leftTrimmed, $rightTrimmed, [StringComparison]::OrdinalIgnoreCase)
}

function Split-SapwoodRelativePathSegmentsUnderScanRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $ScanRootPath,

        [Parameter(Mandatory)]
        [string] $AbsolutePath
    )

    if (-not (Test-SapwoodResolvedPathsEqual -LeftPath $ScanRootPath -RightPath $AbsolutePath)) {
        $scanRootTrimmed = $ScanRootPath.Trim().TrimEnd('\')
        $absoluteTrimmed = $AbsolutePath.Trim().TrimEnd('\')
        if ($scanRootTrimmed.Length -eq 0) {
            return $null
        }

        $prefix = $scanRootTrimmed + '\'
        if (-not $absoluteTrimmed.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
            return $null
        }

        $relative = $absoluteTrimmed.Substring($prefix.Length)
        if ([string]::IsNullOrEmpty($relative)) {
            return ,@()
        }

        return ,@($relative.Split('\', [StringSplitOptions]::RemoveEmptyEntries))
    }

    return ,@()
}

function New-SapwoodPathResolutionFailure {
    return [pscustomobject]@{
        Success     = $false
        FolderIndex = -1
        FileIndex   = -1
    }
}

function Resolve-SapwoodPathToFolderIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [string] $AbsolutePath
    )

    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $folderNames.Count -lt 1) {
        return New-SapwoodPathResolutionFailure
    }

    $scanRootPath = [string]$folderNames[$script:SapwoodCompactRootFolderIndex]
    if ([string]::IsNullOrWhiteSpace($scanRootPath)) {
        return New-SapwoodPathResolutionFailure
    }

    try {
        $normalizedAbsolute = [System.IO.Path]::GetFullPath($AbsolutePath.Trim())
        $normalizedScanRoot = [System.IO.Path]::GetFullPath($scanRootPath.Trim())
    }
    catch {
        return New-SapwoodPathResolutionFailure
    }

    if ([string]::IsNullOrEmpty($normalizedAbsolute) -or [string]::IsNullOrEmpty($normalizedScanRoot)) {
        return New-SapwoodPathResolutionFailure
    }

    $segments = Split-SapwoodRelativePathSegmentsUnderScanRoot `
        -ScanRootPath $normalizedScanRoot `
        -AbsolutePath $normalizedAbsolute
    if ($null -eq $segments) {
        return New-SapwoodPathResolutionFailure
    }

    [int] $folderIndex = $script:SapwoodCompactRootFolderIndex
    if ($segments.Count -eq 0) {
        return [pscustomobject]@{
            Success     = $true
            FolderIndex = $folderIndex
            FileIndex   = -1
        }
    }

    $childFolderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $fileNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileNames'

    for ($segmentIndex = 0; $segmentIndex -lt $segments.Count; $segmentIndex++) {
        $segment = $segments[$segmentIndex]
        $isFinalSegment = ($segmentIndex -eq ($segments.Count - 1))

        if ($isFinalSegment) {
            $childRange = Get-SapwoodChildFolderRange -ModelLists $ModelLists -FolderIndex $folderIndex
            [int] $childStart = [int]$childRange[0]
            [int] $childLength = [int]$childRange[1]
            for ($childIndex = $childStart; $childIndex -lt ($childStart + $childLength); $childIndex++) {
                $childName = [string]$childFolderNames[$childIndex]
                if ([string]::Equals($childName, $segment, [StringComparison]::OrdinalIgnoreCase)) {
                    return [pscustomobject]@{
                        Success     = $true
                        FolderIndex = $childIndex
                        FileIndex   = -1
                    }
                }
            }

            $ownFileRange = Get-SapwoodOwnFileRange -ModelLists $ModelLists -FolderIndex $folderIndex
            [int] $ownFileStart = [int]$ownFileRange[0]
            [int] $ownFileLength = [int]$ownFileRange[1]
            for ($fileIndex = $ownFileStart; $fileIndex -lt ($ownFileStart + $ownFileLength); $fileIndex++) {
                $fileName = [string]$fileNames[$fileIndex]
                if ([string]::Equals($fileName, $segment, [StringComparison]::OrdinalIgnoreCase)) {
                    return [pscustomobject]@{
                        Success     = $true
                        FolderIndex = $folderIndex
                        FileIndex   = $fileIndex
                    }
                }
            }

            return New-SapwoodPathResolutionFailure
        }

        $childRange = Get-SapwoodChildFolderRange -ModelLists $ModelLists -FolderIndex $folderIndex
        [int] $childStart = [int]$childRange[0]
        [int] $childLength = [int]$childRange[1]
        [int] $nextFolderIndex = -1
        for ($childIndex = $childStart; $childIndex -lt ($childStart + $childLength); $childIndex++) {
            $childName = [string]$childFolderNames[$childIndex]
            if ([string]::Equals($childName, $segment, [StringComparison]::OrdinalIgnoreCase)) {
                $nextFolderIndex = $childIndex
                break
            }
        }

        if ($nextFolderIndex -lt 0) {
            return New-SapwoodPathResolutionFailure
        }

        $folderIndex = $nextFolderIndex
    }

    return New-SapwoodPathResolutionFailure
}

function Get-AllocationCapability {
    [CmdletBinding()]
    param()

    if (-not $script:SapwoodAllocationCapability) {
        return [pscustomobject]@{
            Status      = $script:SapwoodAllocationCapabilityStatus_Unavailable
            IsAvailable = $false
        }
    }

    return [pscustomobject]@{
        Status      = $script:SapwoodAllocationCapabilityStatus_Available
        IsAvailable = $true
    }
}

function Test-SapwoodStoredAllocatedBytesKnown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $RawValue
    )

    return ($RawValue -ne $script:SapwoodAllocatedBytesUnknown)
}

function Resolve-SapwoodProviderAllocatedBytesForStorage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $LogicalBytes,

        [Parameter()]
        [string] $FileName = '',

        [Parameter()]
        [string] $FullPath = ''
    )

    if (-not (Get-AllocationCapability).IsAvailable) {
        return $script:SapwoodAllocatedBytesUnknown
    }

    $providerValue = & $script:SapwoodPerFileAllocationProvider `
        -LogicalBytes $LogicalBytes -FileName $FileName -FullPath $FullPath

    if ($null -eq $providerValue) {
        return $script:SapwoodAllocatedBytesUnknown
    }

    [long] $allocated = $providerValue
    if ($allocated -lt 0) {
        throw 'Per-file allocation provider returned a negative byte value.'
    }

    return $allocated
}

function Get-SapwoodFileAllocatedBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $FileIndex
    )

    if (-not (Test-SapwoodFileIndex -Model $Model -Index $FileIndex)) {
        throw ('FileIndex {0} is not a valid file index (count {1}).' -f $FileIndex, $Model.FileNames.Count)
    }

    if (-not (Get-AllocationCapability).IsAvailable) {
        return $null
    }

    $raw = $Model.FileAllocatedBytes[$FileIndex]
    if (-not (Test-SapwoodStoredAllocatedBytesKnown -RawValue $raw)) {
        return $null
    }

    return [long]$raw
}

function AddFileWithResolvedAllocation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [int] $ParentFolderIndex,

        [Parameter(Mandatory)]
        [long] $LogicalBytes,

        [Parameter(Mandatory)]
        [long] $UtcTicks,

        [Parameter(Mandatory)]
        [byte] $Flags,

        [Parameter()]
        [string] $FullPath = ''
    )

    $allocatedStorage = Resolve-SapwoodProviderAllocatedBytesForStorage `
        -LogicalBytes $LogicalBytes -FileName $Name -FullPath $FullPath

    return AddFile -Model $Model -Name $Name -ParentFolderIndex $ParentFolderIndex `
        -LogicalBytes $LogicalBytes -AllocatedBytes $allocatedStorage -UtcTicks $UtcTicks -Flags $Flags
}

function Add-SapwoodAllocationUnavailableIssueForFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store,

        [Parameter(Mandatory)]
        [string] $Operation,

        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [string] $Message,

        [Parameter()]
        [switch] $ProviderReportedFailure,

        [Parameter()]
        [long] $TimestampUtcTicks = [DateTime]::UtcNow.Ticks
    )

    if (-not (Get-AllocationCapability).IsAvailable) {
        return
    }

    if (-not $ProviderReportedFailure) {
        return
    }

    Add-SapwoodIssue -Store $Store `
        -Category $script:SapwoodIssueCategory_AllocationUnavailable `
        -Operation $Operation -Path $Path -Message $Message `
        -TimestampUtcTicks $TimestampUtcTicks
}

function Get-SapwoodFolderOwnAllocatedTotals {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Model,

        [Parameter(Mandatory)]
        [int] $FolderIndex
    )

    if (-not (Test-SapwoodFolderIndex -Model $Model -Index $FolderIndex)) {
        throw ('FolderIndex {0} is not a valid folder index (count {1}).' -f $FolderIndex, $Model.FolderNames.Count)
    }

    $cap = Get-AllocationCapability
    [int] $totalFiles = 0
    [int] $knownFiles = 0
    [long] $knownBytes = 0L

    if ($cap.IsAvailable) {
        $fileCount = GetFileCount -Model $Model
        for ($i = 0; $i -lt $fileCount; $i++) {
            if ($Model.FileParentFolderIndices[$i] -ne $FolderIndex) {
                continue
            }

            $totalFiles++
            $raw = $Model.FileAllocatedBytes[$i]
            if (Test-SapwoodStoredAllocatedBytesKnown -RawValue $raw) {
                $knownFiles++
                $knownBytes += $raw
            }
        }
    }

    return [pscustomobject]@{
        FolderIndex                 = $FolderIndex
        TotalFileCount              = $totalFiles
        KnownAllocatedFileCount     = $knownFiles
        KnownAllocatedBytesTotal    = $knownBytes
        IsAllocatedTotalPartial     = ($cap.IsAvailable -and $knownFiles -lt $totalFiles)
    }
}

function New-SapwoodScanSummaryDto {
    [CmdletBinding()]
    param()

    $cap = Get-AllocationCapability

    return [pscustomobject]@{
        AllocationCapabilityStatus  = $cap.Status
        AllocationCapabilityAvailable = $cap.IsAvailable
        TotalFileCount              = 0
        KnownAllocatedFileCount     = 0
        KnownAllocatedBytesTotal    = [long]0
        IsAllocatedBytesTotalPartial = $false
        RootFolderKnownAllocatedBytes = [long]0
    }
}

function Update-SapwoodScanSummaryAllocation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Summary,

        [Parameter(Mandatory)]
        $Model
    )

    $cap = Get-AllocationCapability
    $Summary.AllocationCapabilityStatus = $cap.Status
    $Summary.AllocationCapabilityAvailable = $cap.IsAvailable

    $fileCount = GetFileCount -Model $Model
    $Summary.TotalFileCount = $fileCount

    if (-not $cap.IsAvailable) {
        $Summary.KnownAllocatedFileCount = 0
        $Summary.KnownAllocatedBytesTotal = [long]0
        $Summary.IsAllocatedBytesTotalPartial = $false
        $Summary.RootFolderKnownAllocatedBytes = [long]0
        return $Summary
    }

    [int] $knownFiles = 0
    [long] $knownBytes = 0L
    for ($i = 0; $i -lt $fileCount; $i++) {
        $raw = $Model.FileAllocatedBytes[$i]
        if (Test-SapwoodStoredAllocatedBytesKnown -RawValue $raw) {
            $knownFiles++
            $knownBytes += $raw
        }
    }

    $Summary.KnownAllocatedFileCount = $knownFiles
    $Summary.KnownAllocatedBytesTotal = $knownBytes
    $Summary.IsAllocatedBytesTotalPartial = ($knownFiles -lt $fileCount)
    $Summary.RootFolderKnownAllocatedBytes = $knownBytes

    $rootOwn = Get-SapwoodFolderOwnAllocatedTotals -Model $Model -FolderIndex $script:SapwoodCompactRootFolderIndex
    $Summary | Add-Member -NotePropertyName RootFolderOwnKnownAllocatedBytes -NotePropertyValue $rootOwn.KnownAllocatedBytesTotal -Force
    $Summary | Add-Member -NotePropertyName RootFolderOwnAllocatedCoverage -NotePropertyValue (
        [pscustomobject]@{
            KnownAllocatedFileCount = $rootOwn.KnownAllocatedFileCount
            TotalFileCount          = $rootOwn.TotalFileCount
        }
    ) -Force

    return $Summary
}

function New-SapwoodIssueStore {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $MaxSampleSize = $script:SapwoodIssueSampleCap
    )

    $categoryCounts = [System.Collections.Generic.Dictionary[byte, int]]::new()
    foreach ($category in Get-SapwoodIssueCategoryValues) {
        $categoryCounts[$category] = 0
    }

    return [pscustomobject]@{
        MaxSampleSize             = $MaxSampleSize
        IsTruncated               = $false
        CategoryCounts            = $categoryCounts
        SampleTimestampUtcTicks   = [System.Collections.Generic.List[long]]::new()
        SampleCategoryBytes       = [System.Collections.Generic.List[byte]]::new()
        SampleOperations          = [System.Collections.Generic.List[string]]::new()
        SamplePaths               = [System.Collections.Generic.List[string]]::new()
        SampleMessages            = [System.Collections.Generic.List[string]]::new()
    }
}

function Get-SapwoodIssueSampleCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store
    )

    return $Store.SampleTimestampUtcTicks.Count
}

function Get-SapwoodIssueTotalCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store
    )

    [int] $total = 0
    foreach ($entry in $Store.CategoryCounts.GetEnumerator()) {
        $total += $entry.Value
    }

    return $total
}

function Add-SapwoodIssue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store,

        [Parameter(Mandatory)]
        [byte] $Category,

        [Parameter(Mandatory)]
        [string] $Operation,

        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [string] $Message,

        [Parameter()]
        [long] $TimestampUtcTicks = [DateTime]::UtcNow.Ticks
    )

    if (-not $Store.CategoryCounts.ContainsKey($Category)) {
        $Store.CategoryCounts[$Category] = 0
    }

    $Store.CategoryCounts[$Category] = $Store.CategoryCounts[$Category] + 1

    if ($Store.SampleTimestampUtcTicks.Count -lt $Store.MaxSampleSize) {
        $null = $Store.SampleTimestampUtcTicks.Add($TimestampUtcTicks)
        $null = $Store.SampleCategoryBytes.Add($Category)
        $null = $Store.SampleOperations.Add($Operation)
        $null = $Store.SamplePaths.Add($Path)
        $null = $Store.SampleMessages.Add($Message)
    }

    if ((Get-SapwoodIssueTotalCount -Store $Store) -gt $Store.MaxSampleSize) {
        $Store.IsTruncated = $true
    }
}

function Get-SapwoodIssueCategoryCountsSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store
    )

    $snapshot = @{}
    foreach ($entry in $Store.CategoryCounts.GetEnumerator()) {
        if ([int]$entry.Value -gt 0) {
            $snapshot[[byte]$entry.Key] = [int]$entry.Value
        }
    }

    return $snapshot
}

function Get-SapwoodIssueStoreCountsForBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store,

        [Parameter()]
        [int] $FileCount = 0,

        [Parameter()]
        [int] $FolderCount = 0,

        [Parameter()]
        [long] $RootSubtreeLogicalBytes = 0,

        [Parameter()]
        [long] $ScanStartedUtcTicks = 0
    )

    return @{
        FileCount               = $FileCount
        FolderCount             = $FolderCount
        RootSubtreeLogicalBytes = $RootSubtreeLogicalBytes
        IssueCount              = (Get-SapwoodIssueTotalCount -Store $Store)
        IssueCategoryCounts     = (Get-SapwoodIssueCategoryCountsSnapshot -Store $Store)
        IssuesIsTruncated       = [bool]$Store.IsTruncated
        IssuesMaxSampleSize     = [int]$Store.MaxSampleSize
        ScanStartedUtcTicks     = $ScanStartedUtcTicks
    }
}

function Add-SapwoodExtensionRollupToBatchCounts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Counts,

        [Parameter(Mandatory)]
        [hashtable] $WorkerState,

        [Parameter(Mandatory)]
        [bool] $IncludeExtensionRollup
    )

    if (-not $IncludeExtensionRollup) {
        $Counts['ExtensionRollupIncluded'] = $false
        return
    }

    $sourceBytes = $WorkerState['ExtensionRollupBytes']
    $sourceCounts = $WorkerState['ExtensionRollupCounts']
    if ($null -eq $sourceBytes -or $null -eq $sourceCounts) {
        $Counts['ExtensionRollupIncluded'] = $false
        return
    }

    $Counts['ExtensionRollupIncluded'] = $true
    $Counts['ExtensionRollupTruncated'] = [bool]$WorkerState['ExtensionRollupTruncated']
    $Counts['ExtensionRollupBytes'] = [System.Collections.Generic.Dictionary[string, long]]::new($sourceBytes)
    $Counts['ExtensionRollupCounts'] = [System.Collections.Generic.Dictionary[string, int]]::new($sourceCounts)
}

function Convert-SapwoodExtensionRollupBytesDictionaryToHashtable {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Dictionary
    )

    $result = @{}
    if ($null -eq $Dictionary) {
        return $result
    }

    foreach ($entry in $Dictionary.GetEnumerator()) {
        $result[[string]$entry.Key] = [long]$entry.Value
    }

    return $result
}

function Convert-SapwoodExtensionRollupCountsDictionaryToHashtable {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Dictionary
    )

    $result = @{}
    if ($null -eq $Dictionary) {
        return $result
    }

    foreach ($entry in $Dictionary.GetEnumerator()) {
        $result[[string]$entry.Key] = [int]$entry.Value
    }

    return $result
}

# =============================================================================
# Section: queues/cancellation
# =============================================================================

function New-SapwoodHeapSnapshotThrottle {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $IntervalBatches = $script:SapwoodHeapSnapshotBatchInterval
    )

    return [pscustomobject]@{
        IntervalBatches      = $IntervalBatches
        BatchesSinceSnapshot = 0
    }
}

function Update-SapwoodHeapSnapshotThrottle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Throttle
    )

    $Throttle.BatchesSinceSnapshot = $Throttle.BatchesSinceSnapshot + 1
    if ($Throttle.BatchesSinceSnapshot -ge $Throttle.IntervalBatches) {
        $Throttle.BatchesSinceSnapshot = 0
        return $true
    }

    return $false
}

function New-SapwoodScanBatch {
    [CmdletBinding()]
    param(
        [Parameter()]
        [int[]] $FolderIndexUpdates = @(),

        [Parameter()]
        [int] $NewFileIndexStart = 0,

        [Parameter()]
        [ValidateRange(0, [int]::MaxValue)]
        [int] $NewFileIndexCount = 0,

        [Parameter()]
        [hashtable[]] $IssueSamples = @(),

        [Parameter()]
        [string] $ProgressPath = '',

        [Parameter()]
        [hashtable] $Counts = @{},

        [Parameter()]
        [int[]] $HeapSnapshot = $null,

        [Parameter()]
        [bool] $IncludeHeapSnapshot = $false,

        [Parameter()]
        [int] $OpenFolderIndex = -1
    )

    $folderUpdates = [System.Collections.Generic.List[int]]::new()
    foreach ($folderIndex in $FolderIndexUpdates) {
        $null = $folderUpdates.Add($folderIndex)
    }

    $issues = [System.Collections.Generic.List[hashtable]]::new()
    [long] $issueChars = 0
    foreach ($sample in $IssueSamples) {
        $operation = [string]$sample['Operation']
        $path = [string]$sample['Path']
        $message = [string]$sample['Message']
        $category = [byte]$sample['Category']
        $ticks = [long]$sample['TimestampUtcTicks']
        $null = $issues.Add(@{
                Category           = $category
                Operation          = $operation
                Path               = $path
                Message            = $message
                TimestampUtcTicks  = $ticks
            })
        $issueChars += $operation.Length + $path.Length + $message.Length
    }

    $countCopy = @{}
    foreach ($key in $Counts.Keys) {
        $countCopy[$key] = $Counts[$key]
    }

    $heapCopy = $null
    [int] $heapCount = 0
    if ($IncludeHeapSnapshot -and $null -ne $HeapSnapshot) {
        $heapCopy = [int[]]::new($HeapSnapshot.Length)
        [array]::Copy($HeapSnapshot, $heapCopy, $HeapSnapshot.Length)
        $heapCount = $heapCopy.Length
    }

    [int] $entryCount = $folderUpdates.Count + $NewFileIndexCount + $issues.Count + $heapCount
    if (-not [string]::IsNullOrEmpty($ProgressPath)) {
        $entryCount++
    }

    [long] $payloadBytes = 32
    $payloadBytes += [long]$folderUpdates.Count * 4
    $payloadBytes += 8
    $payloadBytes += [long]$ProgressPath.Length * 2
    $payloadBytes += $issueChars * 2
    $payloadBytes += [long]$issues.Count * 16
    $payloadBytes += [long]$countCopy.Count * 16
    $payloadBytes += [long]$heapCount * 4

    return [pscustomobject]@{
        FolderIndexUpdates = $folderUpdates
        NewFileIndexStart  = $NewFileIndexStart
        NewFileIndexCount  = $NewFileIndexCount
        IssueSamples       = $issues
        ProgressPath       = $ProgressPath
        Counts             = $countCopy
        HeapSnapshot       = $heapCopy
        EntryCount         = $entryCount
        PayloadBytes       = $payloadBytes
        OpenFolderIndex    = $OpenFolderIndex
    }
}

function New-SapwoodScanResultQueue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $BoundedCapacity = $script:SapwoodScanQueueBoundedCapacity,

        [Parameter()]
        [ValidateRange(1, [int]::MaxValue)]
        [int] $MaxQueuedEntries = $script:SapwoodScanQueueMaxQueuedEntries,

        [Parameter()]
        [ValidateRange(1, [long]::MaxValue)]
        [long] $MaxQueuedPayloadBytes = $script:SapwoodScanQueueMaxQueuedPayloadBytes
    )

    $collection = [System.Collections.Concurrent.BlockingCollection[object]]::new($BoundedCapacity)

    return [pscustomobject]@{
        Collection            = $collection
        BoundedCapacity       = $BoundedCapacity
        MaxQueuedEntries      = $MaxQueuedEntries
        MaxQueuedPayloadBytes = $MaxQueuedPayloadBytes
        QueuedEntryCount      = [long]0
        QueuedPayloadBytes    = [long]0
        SyncRoot              = [object]::new()
        SpaceAvailable        = [System.Threading.ManualResetEventSlim]::new($true)
    }
}

function Add-SapwoodScanResultBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Queue,

        [Parameter(Mandatory)]
        $Batch,

        [Parameter()]
        [int] $TimeoutMilliseconds = $script:SapwoodScanQueueTryAddTimeoutMs,

        [Parameter()]
        [System.Threading.CancellationToken] $CancellationToken
    )

    # An omitted struct parameter arrives as $null; TryAdd's token overload will not bind null.
    $token = [System.Threading.CancellationToken]::None
    if ($PSBoundParameters.ContainsKey('CancellationToken')) {
        $token = $CancellationToken
    }

    if ($Batch.EntryCount -gt $Queue.MaxQueuedEntries -or $Batch.PayloadBytes -gt $Queue.MaxQueuedPayloadBytes) {
        return $false
    }

    $deadlineTicks = [long]::MaxValue
    if ($TimeoutMilliseconds -ge 0) {
        $deadlineTicks = [DateTime]::UtcNow.Ticks + ([TimeSpan]::FromMilliseconds($TimeoutMilliseconds).Ticks)
    }

    while ($true) {
        if ($token.IsCancellationRequested) {
            return $false
        }

        [int] $remaining = [int]::MaxValue
        if ($TimeoutMilliseconds -ge 0) {
            $remainingTicks = $deadlineTicks - [DateTime]::UtcNow.Ticks
            if ($remainingTicks -le 0) {
                return $false
            }

            $remainingMs = [TimeSpan]::FromTicks($remainingTicks).TotalMilliseconds
            if ($remainingMs -gt [int]::MaxValue) {
                $remaining = [int]::MaxValue
            }
            else {
                $remaining = [int][Math]::Ceiling($remainingMs)
            }
        }

        $reserved = $false
        [System.Threading.Monitor]::Enter($Queue.SyncRoot)
        try {
            $projectedEntries = $Queue.QueuedEntryCount + [long]$Batch.EntryCount
            $projectedBytes = $Queue.QueuedPayloadBytes + [long]$Batch.PayloadBytes
            $countRoom = $Queue.Collection.Count -lt $Queue.BoundedCapacity
            if ($countRoom -and $projectedEntries -le $Queue.MaxQueuedEntries -and $projectedBytes -le $Queue.MaxQueuedPayloadBytes) {
                $Queue.QueuedEntryCount = $projectedEntries
                $Queue.QueuedPayloadBytes = $projectedBytes
                $reserved = $true
                $filled = ($Queue.Collection.Count + 1) -ge $Queue.BoundedCapacity
                $filled = $filled -or ($projectedEntries -ge $Queue.MaxQueuedEntries)
                $filled = $filled -or ($projectedBytes -ge $Queue.MaxQueuedPayloadBytes)
                if ($filled) {
                    $Queue.SpaceAvailable.Reset()
                }
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($Queue.SyncRoot)
        }

        if ($reserved) {
            $added = $false
            try {
                if ($TimeoutMilliseconds -lt 0) {
                    $added = $Queue.Collection.TryAdd($Batch, [System.Threading.Timeout]::Infinite, $token)
                }
                else {
                    $added = $Queue.Collection.TryAdd($Batch, $remaining, $token)
                }
            }
            catch [System.OperationCanceledException] {
                $added = $false
            }

            if ($added) {
                return $true
            }

            [System.Threading.Monitor]::Enter($Queue.SyncRoot)
            try {
                $Queue.QueuedEntryCount = $Queue.QueuedEntryCount - [long]$Batch.EntryCount
                $Queue.QueuedPayloadBytes = $Queue.QueuedPayloadBytes - [long]$Batch.PayloadBytes
                if ($Queue.QueuedEntryCount -lt 0) {
                    $Queue.QueuedEntryCount = [long]0
                }
                if ($Queue.QueuedPayloadBytes -lt 0) {
                    $Queue.QueuedPayloadBytes = [long]0
                }
                $Queue.SpaceAvailable.Set()
            }
            finally {
                [System.Threading.Monitor]::Exit($Queue.SyncRoot)
            }

            return $false
        }

        [int] $waitMs = 50
        if ($remaining -lt $waitMs) {
            $waitMs = $remaining
        }

        try {
            $null = $Queue.SpaceAvailable.Wait($waitMs, $token)
        }
        catch [System.OperationCanceledException] {
            return $false
        }
    }
}

function Receive-SapwoodScanResultBatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Queue,

        [Parameter()]
        [int] $TimeoutMilliseconds = $script:SapwoodScanQueueTryAddTimeoutMs,

        [Parameter()]
        [System.Threading.CancellationToken] $CancellationToken
    )

    $token = [System.Threading.CancellationToken]::None
    if ($PSBoundParameters.ContainsKey('CancellationToken')) {
        $token = $CancellationToken
    }

    $batch = $null
    $taken = $false
    try {
        if ($TimeoutMilliseconds -lt 0) {
            $taken = $Queue.Collection.TryTake([ref]$batch, [System.Threading.Timeout]::Infinite, $token)
        }
        else {
            $taken = $Queue.Collection.TryTake([ref]$batch, $TimeoutMilliseconds, $token)
        }
    }
    catch [System.OperationCanceledException] {
        return $null
    }

    if (-not $taken -or $null -eq $batch) {
        return $null
    }

    [System.Threading.Monitor]::Enter($Queue.SyncRoot)
    try {
        $Queue.QueuedEntryCount = $Queue.QueuedEntryCount - [long]$batch.EntryCount
        $Queue.QueuedPayloadBytes = $Queue.QueuedPayloadBytes - [long]$batch.PayloadBytes
        if ($Queue.QueuedEntryCount -lt 0) {
            $Queue.QueuedEntryCount = [long]0
        }
        if ($Queue.QueuedPayloadBytes -lt 0) {
            $Queue.QueuedPayloadBytes = [long]0
        }

        $underCapacity = $Queue.Collection.Count -lt $Queue.BoundedCapacity
        $underEntries = $Queue.QueuedEntryCount -lt $Queue.MaxQueuedEntries
        $underBytes = $Queue.QueuedPayloadBytes -lt $Queue.MaxQueuedPayloadBytes
        if ($underCapacity -and $underEntries -and $underBytes) {
            $Queue.SpaceAvailable.Set()
        }
    }
    finally {
        [System.Threading.Monitor]::Exit($Queue.SyncRoot)
    }

    return $batch
}

# =============================================================================
# Section: WPF XAML
# =============================================================================

[string] $script:SapwoodMainWindowXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Sapwood"
        MinWidth="960"
        MinHeight="600"
        FontFamily="Segoe UI"
        FontSize="12"
        UseLayoutRounding="True"
        SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Display"
        TextOptions.TextRenderingMode="ClearType">
    <DockPanel LastChildFill="True">
        <Border DockPanel.Dock="Top"
                BorderBrush="#FFD0D0D0"
                BorderThickness="0,0,0,1"
                Padding="8,6">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*" MinWidth="240" />
                    <ColumnDefinition Width="Auto" />
                    <ColumnDefinition Width="Auto" />
                    <ColumnDefinition Width="Auto" />
                    <ColumnDefinition Width="Auto" />
                </Grid.ColumnDefinitions>
                <TextBox x:Name="RootPathTextBox"
                         Grid.Column="0"
                         Margin="0,0,8,0"
                         VerticalContentAlignment="Center"
                         AutomationProperties.Name="Scan root path" />
                <Button x:Name="BrowseButton"
                        Grid.Column="1"
                        Margin="0,0,8,0"
                        MinWidth="72"
                        Padding="12,4"
                        Content="Browse"
                        AutomationProperties.Name="Browse for scan root folder" />
                <ComboBox x:Name="RecentPathsComboBox"
                          Grid.Column="2"
                          Margin="0,0,8,0"
                          MinWidth="88"
                          Padding="8,4"
                          VerticalContentAlignment="Center"
                          IsEditable="False"
                          AutomationProperties.Name="Recent scan root paths" />
                <Button x:Name="ScanButton"
                        Grid.Column="3"
                        Margin="0,0,8,0"
                        MinWidth="72"
                        Padding="12,4"
                        Content="Scan"
                        AutomationProperties.Name="Start scan" />
                <Button x:Name="CancelButton"
                        Grid.Column="4"
                        MinWidth="72"
                        Padding="12,4"
                        Content="Cancel"
                        AutomationProperties.Name="Cancel scan" />
            </Grid>
        </Border>

        <Border DockPanel.Dock="Top"
                BorderBrush="#FFE8E8E8"
                BorderThickness="0,0,0,1"
                Padding="8,6">
            <StackPanel Orientation="Horizontal">
                <TextBlock Text="Find"
                           VerticalAlignment="Center"
                           Margin="0,0,8,0" />
                <TextBox x:Name="FindTextBox"
                         Width="280"
                         Margin="0,0,8,0"
                         VerticalContentAlignment="Center"
                         AutomationProperties.Name="Find files and folders by name" />
                <Button x:Name="FindButton"
                        MinWidth="72"
                        Padding="12,4"
                        Content="Find"
                        AutomationProperties.Name="Find files and folders by name" />
            </StackPanel>
        </Border>

        <Border DockPanel.Dock="Top"
                BorderBrush="#FFE8E8E8"
                BorderThickness="0,0,0,1"
                Padding="8,6">
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto" />
                    <RowDefinition Height="Auto" />
                </Grid.RowDefinitions>
                <Grid Grid.Row="0" Margin="0,0,0,4">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="*" MinWidth="120" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                    </Grid.ColumnDefinitions>
                    <TextBlock x:Name="SummaryTotalLogicalText"
                               Grid.Column="0"
                               Margin="0,0,20,0"
                               VerticalAlignment="Center"
                               FontSize="18"
                               FontWeight="SemiBold"
                               Text="—" />
                    <TextBlock x:Name="SummaryScanStateText"
                               Grid.Column="1"
                               Margin="0,0,16,0"
                               VerticalAlignment="Center"
                               FontWeight="SemiBold"
                               TextTrimming="CharacterEllipsis"
                               Text="Ready" />
                    <TextBlock Grid.Column="2"
                               Margin="0,0,6,0"
                               VerticalAlignment="Center"
                               Text="Elapsed:" />
                    <TextBlock x:Name="SummaryElapsedText"
                               Grid.Column="3"
                               Margin="0,0,20,0"
                               VerticalAlignment="Center"
                               FontWeight="SemiBold"
                               Text="00:00:00" />
                    <StackPanel Grid.Column="4"
                                Orientation="Horizontal"
                                VerticalAlignment="Center">
                        <TextBlock Margin="0,0,6,0"
                                   VerticalAlignment="Center"
                                   Text="files/s:" />
                        <TextBlock x:Name="SummaryFilesPerSecondText"
                                   VerticalAlignment="Center"
                                   FontWeight="SemiBold"
                                   Text="—" />
                    </StackPanel>
                </Grid>
                <Grid Grid.Row="1">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="Auto" />
                        <ColumnDefinition Width="*" MinWidth="80" />
                        <ColumnDefinition Width="*" MinWidth="80" />
                    </Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0"
                                Orientation="Horizontal"
                                Margin="0,0,12,0"
                                VerticalAlignment="Center">
                        <TextBlock Margin="0,0,6,0"
                                   VerticalAlignment="Center"
                                   Text="Folders:" />
                        <TextBlock x:Name="SummaryFolderCountText"
                                   Margin="0,0,12,0"
                                   VerticalAlignment="Center"
                                   FontWeight="SemiBold"
                                   Text="—" />
                        <TextBlock Margin="0,0,6,0"
                                   VerticalAlignment="Center"
                                   Text="Files:" />
                        <TextBlock x:Name="SummaryFileCountText"
                                   VerticalAlignment="Center"
                                   FontWeight="SemiBold"
                                   Text="—" />
                    </StackPanel>
                    <StackPanel Grid.Column="1"
                                Orientation="Horizontal"
                                Margin="0,0,12,0"
                                VerticalAlignment="Center">
                        <TextBlock Margin="0,0,6,0"
                                   VerticalAlignment="Center"
                                   Text="Allocated:" />
                        <TextBlock x:Name="SummaryTotalAllocatedText"
                                   VerticalAlignment="Center"
                                   FontWeight="SemiBold"
                                   Text="—" />
                    </StackPanel>
                    <Button x:Name="SummaryIssuesButton"
                            Grid.Column="2"
                            Margin="0,0,12,0"
                            Padding="8,2"
                            VerticalAlignment="Center"
                            AutomationProperties.Name="Show issues tab">
                        <TextBlock x:Name="SummaryIssuesText"
                                   FontWeight="SemiBold"
                                   Text="—" />
                    </Button>
                    <StackPanel Grid.Column="3"
                                Orientation="Horizontal"
                                Margin="0,0,12,0"
                                VerticalAlignment="Center">
                        <TextBlock Margin="0,0,6,0"
                                   VerticalAlignment="Center"
                                   Text="Older than 1y:" />
                        <TextBlock x:Name="SummaryOlderThanOneYearText"
                                   VerticalAlignment="Center"
                                   FontWeight="SemiBold"
                                   Text="—" />
                    </StackPanel>
                    <StackPanel Grid.Column="4"
                                Orientation="Horizontal"
                                Margin="0,0,12,0"
                                VerticalAlignment="Center">
                        <TextBlock Margin="0,0,6,0"
                                   VerticalAlignment="Center"
                                   Text="Identity:" />
                        <TextBlock x:Name="SummaryScanIdentityText"
                                   VerticalAlignment="Center"
                                   FontWeight="SemiBold"
                                   TextTrimming="CharacterEllipsis"
                                   MaxWidth="160"
                                   Text="—" />
                    </StackPanel>
                    <TextBlock Grid.Column="5"
                               Margin="0,0,6,0"
                               VerticalAlignment="Center"
                               Text="Current:" />
                    <TextBlock x:Name="SummaryCurrentDirectoryText"
                               Grid.Column="6"
                               Margin="0,0,12,0"
                               VerticalAlignment="Center"
                               FontWeight="SemiBold"
                               Text="—"
                               TextTrimming="CharacterEllipsis"
                               ToolTip="—" />
                    <TextBlock Grid.Column="7"
                               Margin="0,0,6,0"
                               VerticalAlignment="Center"
                               Text="Root:" />
                    <TextBlock x:Name="SummaryScanRootText"
                               Grid.Column="8"
                               VerticalAlignment="Center"
                               FontWeight="SemiBold"
                               Text="—"
                               TextTrimming="CharacterEllipsis"
                               ToolTip="—" />
                </Grid>
                <TextBlock x:Name="SummaryProvisionalPercentText"
                           Grid.Row="1"
                           Visibility="Collapsed"
                           Text="—" />
            </Grid>
        </Border>

        <StatusBar DockPanel.Dock="Bottom">
            <StatusBarItem>
                <ProgressBar x:Name="ScanProgressBar"
                               Width="140"
                               Height="16"
                               Minimum="0"
                               Maximum="100"
                               AutomationProperties.Name="Scan progress" />
            </StatusBarItem>
            <StatusBarItem HorizontalContentAlignment="Stretch">
                <TextBlock x:Name="StatusTextBlock"
                           Text="Ready"
                           AutomationProperties.Name="Status message" />
            </StatusBarItem>
            <Separator />
            <Button x:Name="OpenInExplorerButton"
                    MinWidth="120"
                    Padding="8,2"
                    Content="Open in Explorer"
                    AutomationProperties.Name="Open selected path in Explorer" />
            <Button x:Name="ShowInTreeButton"
                    MinWidth="100"
                    Padding="8,2"
                    Content="Show in tree"
                    AutomationProperties.Name="Show selected folder in the tree" />
            <Button x:Name="CopyPathButton"
                    MinWidth="88"
                    Padding="8,2"
                    Content="Copy Path"
                    AutomationProperties.Name="Copy selected path to clipboard" />
            <Button x:Name="CopyListButton"
                    MinWidth="80"
                    Padding="8,2"
                    Content="Copy list"
                    AutomationProperties.Name="Copy paths from the active grid to clipboard" />
            <Button x:Name="CopySummaryButton"
                    MinWidth="96"
                    Padding="8,2"
                    Content="Copy summary"
                    AutomationProperties.Name="Copy scan summary ticket text to clipboard" />
            <Button x:Name="ExportCsvButton"
                    MinWidth="88"
                    Padding="8,2"
                    Content="Export CSV"
                    AutomationProperties.Name="Export scan results to CSV" />
            <Button x:Name="ExportSubtreeButton"
                    MinWidth="110"
                    Padding="8,2"
                    IsEnabled="False"
                    Content="Export subtree…"
                    AutomationProperties.Name="Export the selected folder subtree to CSV" />
        </StatusBar>

        <Grid Margin="8">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="280"
                                  MinWidth="180"
                                  MaxWidth="480" />
                <ColumnDefinition Width="Auto" />
                <ColumnDefinition Width="*" MinWidth="320" />
            </Grid.ColumnDefinitions>
            <TreeView x:Name="FolderTree"
                      Grid.Column="0"
                      AutomationProperties.Name="Folder tree" />
            <GridSplitter Grid.Column="1"
                          Width="5"
                          HorizontalAlignment="Center"
                          VerticalAlignment="Stretch"
                          Background="#FFE0E0E0"
                          ShowsPreview="True"
                          AutomationProperties.Name="Resize folder tree pane" />
            <TabControl x:Name="DetailViewsTabControl"
                        Grid.Column="2"
                        AutomationProperties.Name="Detail views">
                <TabItem Header="Folder Details">
                    <DataGrid x:Name="FolderDetailsGrid"
                              AutoGenerateColumns="False"
                              IsReadOnly="True"
                              CanUserAddRows="False"
                              CanUserDeleteRows="False"
                              AutomationProperties.Name="Folder details files">
                        <DataGrid.Columns>
                            <DataGridTextColumn Header="Name"
                                                Width="*" />
                            <DataGridTextColumn Header="Logical"
                                                Width="100" />
                            <DataGridTextColumn Header="Allocated"
                                                Width="100" />
                            <DataGridTextColumn Header="% of Root"
                                                Width="88" />
                            <DataGridTextColumn Header="Modified"
                                                Width="168" />
                            <DataGridTextColumn Header="Last activity"
                                                Width="168" />
                            <DataGridTextColumn Header="Stale (&gt;1y)"
                                                Width="96" />
                            <DataGridTextColumn Header="Files"
                                                Width="72" />
                            <DataGridTextColumn Header="Subfolders"
                                                Width="96" />
                            <DataGridTextColumn Header="Compressed/Sparse"
                                                Width="140" />
                            <DataGridTextColumn Header="Flags"
                                                Width="120" />
                            <DataGridTextColumn Header="Status"
                                                Width="72" />
                        </DataGrid.Columns>
                    </DataGrid>
                </TabItem>
                <TabItem x:Name="LargestFilesTabItem"
                         Header="Largest Files">
                    <DataGrid x:Name="FilesGrid"
                              AutoGenerateColumns="False"
                              IsReadOnly="True"
                              CanUserAddRows="False"
                              CanUserDeleteRows="False"
                              AutomationProperties.Name="Largest files">
                        <DataGrid.Columns>
                            <DataGridTextColumn Header="Path"
                                                Width="*" />
                            <DataGridTextColumn Header="Logical"
                                                Width="100" />
                            <DataGridTextColumn Header="Allocated"
                                                Width="100" />
                            <DataGridTextColumn Header="% of Root"
                                                Width="88" />
                            <DataGridTextColumn Header="Modified"
                                                Width="168" />
                            <DataGridTextColumn Header="Flags"
                                                Width="120" />
                        </DataGrid.Columns>
                    </DataGrid>
                </TabItem>
                <TabItem x:Name="IssuesTabItem"
                         Header="Issues">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="*" />
                            <RowDefinition Height="Auto" />
                        </Grid.RowDefinitions>
                        <TextBlock x:Name="IssuesTruncationBannerText"
                                   Grid.Row="0"
                                   Margin="0,0,0,6"
                                   Padding="8,4"
                                   Background="#FFFFF3CD"
                                   TextWrapping="Wrap"
                                   Visibility="Collapsed"
                                   AutomationProperties.Name="Issues sample truncation notice" />
                        <DataGrid x:Name="IssuesGrid"
                                  Grid.Row="1"
                                  AutoGenerateColumns="False"
                                  IsReadOnly="True"
                                  CanUserAddRows="False"
                                  CanUserDeleteRows="False"
                                  AutomationProperties.Name="Scan issues">
                            <DataGrid.Columns>
                                <DataGridTextColumn Header="Timestamp"
                                                    Width="140" />
                                <DataGridTextColumn Header="Category"
                                                    Width="120" />
                                <DataGridTextColumn Header="Operation"
                                                    Width="100" />
                                <DataGridTextColumn Header="Path"
                                                    Width="*" />
                                <DataGridTextColumn Header="Message"
                                                    Width="*" />
                            </DataGrid.Columns>
                        </DataGrid>
                        <TextBlock x:Name="IssuesPathDetailText"
                                   Grid.Row="2"
                                   Margin="0,6,0,0"
                                   TextWrapping="Wrap"
                                   AutomationProperties.Name="Selected issue full path">
                            Select an issue to view the full path.
                        </TextBlock>
                    </Grid>
                </TabItem>
                <TabItem x:Name="ExtensionsTabItem"
                         Header="Extensions">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="*" />
                        </Grid.RowDefinitions>
                        <DockPanel Grid.Row="0"
                                   Margin="0,0,0,6"
                                   LastChildFill="False">
                            <TextBlock Text="Scope"
                                       VerticalAlignment="Center"
                                       Margin="0,0,8,0" />
                            <ComboBox x:Name="ExtensionsScopeComboBox"
                                      Width="220"
                                      SelectedIndex="0"
                                      AutomationProperties.Name="Extensions scope">
                                <ComboBoxItem Content="Whole scan"
                                              Tag="WholeScan" />
                                <ComboBoxItem Content="This folder"
                                              Tag="ThisFolder" />
                                <ComboBoxItem Content="This folder and subfolders"
                                              Tag="Subtree" />
                            </ComboBox>
                            <Button x:Name="ExtensionsSummarizeButton"
                                    Content="Summarize this folder"
                                    Margin="8,0,0,0"
                                    Padding="10,4"
                                    Visibility="Collapsed"
                                    AutomationProperties.Name="Summarize this folder" />
                        </DockPanel>
                        <TextBlock x:Name="ExtensionsScopeBannerText"
                                   Grid.Row="1"
                                   Margin="0,0,0,6"
                                   TextWrapping="Wrap"
                                   Text="Scope: Whole scan"
                                   AutomationProperties.Name="Extensions scope notice" />
                        <TextBlock x:Name="ExtensionsTruncationBannerText"
                                   Grid.Row="2"
                                   Margin="0,0,0,6"
                                   Padding="8,4"
                                   Background="#FFFFF3CD"
                                   TextWrapping="Wrap"
                                   Visibility="Collapsed"
                                   AutomationProperties.Name="Extensions truncation notice" />
                        <DataGrid x:Name="ExtensionsGrid"
                                  Grid.Row="3"
                                  AutoGenerateColumns="False"
                                  IsReadOnly="True"
                                  CanUserAddRows="False"
                                  CanUserDeleteRows="False"
                                  AutomationProperties.Name="Extensions">
                            <DataGrid.Columns>
                                <DataGridTextColumn Header="Extension"
                                                    Width="*" />
                                <DataGridTextColumn Header="Logical"
                                                    Width="100" />
                                <DataGridTextColumn Header="Files"
                                                    Width="80" />
                                <DataGridTextColumn Header="% of Root"
                                                    Width="120" />
                            </DataGrid.Columns>
                        </DataGrid>
                    </Grid>
                </TabItem>
                <TabItem x:Name="FindTabItem"
                         Header="Find">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="*" />
                        </Grid.RowDefinitions>
                        <TextBlock x:Name="FindResultsBannerText"
                                   Grid.Row="0"
                                   Margin="0,0,0,6"
                                   Padding="8,4"
                                   Background="#FFFFF3CD"
                                   TextWrapping="Wrap"
                                   Visibility="Collapsed"
                                   AutomationProperties.Name="Find results notice" />
                        <DataGrid x:Name="FindGrid"
                                  Grid.Row="1"
                                  AutoGenerateColumns="False"
                                  IsReadOnly="True"
                                  CanUserAddRows="False"
                                  CanUserDeleteRows="False"
                                  AutomationProperties.Name="Find results">
                            <DataGrid.Columns>
                                <DataGridTextColumn Header="Name"
                                                    Width="*" />
                                <DataGridTextColumn Header="Kind"
                                                    Width="80" />
                                <DataGridTextColumn Header="Path"
                                                    Width="2*" />
                                <DataGridTextColumn Header="Logical"
                                                    Width="100" />
                                <DataGridTextColumn Header="Modified / Last activity"
                                                    Width="180" />
                            </DataGrid.Columns>
                        </DataGrid>
                    </Grid>
                </TabItem>
                <TabItem x:Name="KeywordsTabItem"
                         Header="Keywords">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="*" />
                        </Grid.RowDefinitions>
                        <Grid Grid.Row="0"
                              Margin="0,0,0,6">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="Auto" />
                                <ColumnDefinition Width="*" />
                            </Grid.ColumnDefinitions>
                            <TextBox x:Name="KeywordsTextBox"
                                     Grid.Column="0"
                                     Width="320"
                                     Height="76"
                                     AcceptsReturn="True"
                                     TextWrapping="NoWrap"
                                     VerticalScrollBarVisibility="Auto"
                                     AutomationProperties.Name="Keywords, one per line" />
                            <StackPanel Grid.Column="1"
                                        Margin="8,0,0,0"
                                        VerticalAlignment="Top">
                                <TextBlock Text="One keyword per line. Matches folder and file names only; file contents are never read."
                                           TextWrapping="Wrap"
                                           Margin="0,0,0,6" />
                                <StackPanel Orientation="Horizontal">
                                    <Button x:Name="KeywordsRunButton"
                                            MinWidth="72"
                                            Padding="12,4"
                                            Margin="0,0,8,0"
                                            Content="Match"
                                            ToolTip="Match keywords against scanned names (Ctrl+Enter in the keyword box)"
                                            AutomationProperties.Name="Match keywords against scanned names" />
                                    <Button x:Name="KeywordsLoadButton"
                                            MinWidth="72"
                                            Padding="12,4"
                                            Margin="0,0,8,0"
                                            Content="Load list…"
                                            AutomationProperties.Name="Load keywords from a text file" />
                                    <Button x:Name="KeywordsShowAllButton"
                                            MinWidth="72"
                                            Padding="12,4"
                                            Content="All keywords"
                                            IsEnabled="False"
                                            AutomationProperties.Name="Clear the keyword filter" />
                                </StackPanel>
                            </StackPanel>
                        </Grid>
                        <TextBlock x:Name="KeywordsBannerText"
                                   Grid.Row="1"
                                   Margin="0,0,0,6"
                                   Padding="8,4"
                                   Background="#FFFFF3CD"
                                   TextWrapping="Wrap"
                                   Visibility="Collapsed"
                                   AutomationProperties.Name="Keywords results notice" />
                        <Grid Grid.Row="2">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="340" MinWidth="200" />
                                <ColumnDefinition Width="Auto" />
                                <ColumnDefinition Width="*" />
                            </Grid.ColumnDefinitions>
                            <DockPanel Grid.Column="0">
                                <TextBlock DockPanel.Dock="Top"
                                           Text="Keyword summary"
                                           FontWeight="SemiBold"
                                           Margin="0,0,0,4" />
                                <DataGrid x:Name="KeywordsSummaryGrid"
                                          AutoGenerateColumns="False"
                                          IsReadOnly="True"
                                          CanUserAddRows="False"
                                          CanUserDeleteRows="False"
                                          SelectionMode="Single"
                                          AutomationProperties.Name="Keyword summary">
                                    <DataGrid.Columns>
                                        <DataGridTextColumn Header="Keyword"
                                                            Width="*" />
                                        <DataGridTextColumn Header="Folders"
                                                            Width="64" />
                                        <DataGridTextColumn Header="Files"
                                                            Width="64" />
                                        <DataGridTextColumn Header="Logical"
                                                            Width="90" />
                                    </DataGrid.Columns>
                                </DataGrid>
                            </DockPanel>
                            <GridSplitter Grid.Column="1"
                                          Width="6"
                                          HorizontalAlignment="Center"
                                          VerticalAlignment="Stretch"
                                          Background="#FFE8E8E8" />
                            <Grid Grid.Column="2"
                                  Margin="6,0,0,0">
                                <Grid.RowDefinitions>
                                    <RowDefinition Height="*" />
                                    <RowDefinition Height="Auto" />
                                    <RowDefinition Height="*" />
                                </Grid.RowDefinitions>
                                <DockPanel Grid.Row="0">
                                    <TextBlock x:Name="KeywordsFoldersHeaderText"
                                               DockPanel.Dock="Top"
                                               Text="Folders"
                                               FontWeight="SemiBold"
                                               Margin="0,0,0,4" />
                                    <DataGrid x:Name="KeywordsFoldersGrid"
                                              AutoGenerateColumns="False"
                                              IsReadOnly="True"
                                              CanUserAddRows="False"
                                              CanUserDeleteRows="False"
                                              AutomationProperties.Name="Folders matching keywords">
                                        <DataGrid.Columns>
                                            <DataGridTextColumn Header="Folder"
                                                                Width="*" />
                                            <DataGridTextColumn Header="Kind"
                                                                Width="90" />
                                            <DataGridTextColumn Header="Keywords"
                                                                Width="140" />
                                            <DataGridTextColumn Header="Own hits"
                                                                Width="72" />
                                            <DataGridTextColumn Header="Subtree hits"
                                                                Width="88" />
                                            <DataGridTextColumn Header="Path"
                                                                Width="2*" />
                                            <DataGridTextColumn Header="Subtree logical"
                                                                Width="110" />
                                            <DataGridTextColumn Header="Last activity"
                                                                Width="168" />
                                        </DataGrid.Columns>
                                    </DataGrid>
                                </DockPanel>
                                <GridSplitter Grid.Row="1"
                                              Height="6"
                                              HorizontalAlignment="Stretch"
                                              VerticalAlignment="Center"
                                              Background="#FFE8E8E8" />
                                <DockPanel Grid.Row="2"
                                           Margin="0,6,0,0">
                                    <TextBlock x:Name="KeywordsFilesHeaderText"
                                               DockPanel.Dock="Top"
                                               Text="Files"
                                               FontWeight="SemiBold"
                                               Margin="0,0,0,4" />
                                    <DataGrid x:Name="KeywordsFilesGrid"
                                              AutoGenerateColumns="False"
                                              IsReadOnly="True"
                                              CanUserAddRows="False"
                                              CanUserDeleteRows="False"
                                              AutomationProperties.Name="Files matching keywords">
                                        <DataGrid.Columns>
                                            <DataGridTextColumn Header="Name"
                                                                Width="*" />
                                            <DataGridTextColumn Header="Keywords"
                                                                Width="140" />
                                            <DataGridTextColumn Header="Path"
                                                                Width="2*" />
                                            <DataGridTextColumn Header="Logical"
                                                                Width="100" />
                                            <DataGridTextColumn Header="Modified"
                                                                Width="168" />
                                        </DataGrid.Columns>
                                    </DataGrid>
                                </DockPanel>
                            </Grid>
                        </Grid>
                    </Grid>
                </TabItem>
                <TabItem x:Name="TopFoldersTabItem"
                         Header="Top Folders">
                    <Grid>
                        <Grid.RowDefinitions>
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="Auto" />
                            <RowDefinition Height="*" />
                        </Grid.RowDefinitions>
                        <DockPanel Grid.Row="0"
                                   Margin="0,0,0,6"
                                   LastChildFill="False">
                            <TextBlock Text="Scope"
                                       VerticalAlignment="Center"
                                       Margin="0,0,8,0" />
                            <ComboBox x:Name="TopFoldersScopeComboBox"
                                      Width="220"
                                      SelectedIndex="0"
                                      AutomationProperties.Name="Top Folders scope">
                                <ComboBoxItem Content="Largest own size"
                                              Tag="LargestOwnSize" />
                                <ComboBoxItem Content="Most own files"
                                              Tag="MostOwnFiles" />
                                <ComboBoxItem Content="Empty"
                                              Tag="Empty" />
                            </ComboBox>
                            <Button x:Name="TopFoldersRefreshButton"
                                    Content="Refresh"
                                    Margin="8,0,0,0"
                                    Padding="10,4"
                                    AutomationProperties.Name="Refresh top folders" />
                        </DockPanel>
                        <TextBlock x:Name="TopFoldersBannerText"
                                   Grid.Row="1"
                                   Margin="0,0,0,6"
                                   Padding="8,4"
                                   Background="#FFFFF3CD"
                                   TextWrapping="Wrap"
                                   Visibility="Collapsed"
                                   AutomationProperties.Name="Top Folders notice" />
                        <DataGrid x:Name="TopFoldersGrid"
                                  Grid.Row="2"
                                  AutoGenerateColumns="False"
                                  IsReadOnly="True"
                                  CanUserAddRows="False"
                                  CanUserDeleteRows="False"
                                  AutomationProperties.Name="Top folders">
                            <DataGrid.Columns>
                                <DataGridTextColumn Header="Path"
                                                    Width="2*" />
                                <DataGridTextColumn Header="Own logical"
                                                    Width="110" />
                                <DataGridTextColumn Header="Own files"
                                                    Width="90" />
                                <DataGridTextColumn Header="Subtree logical"
                                                    Width="120" />
                                <DataGridTextColumn Header="Subfolders"
                                                    Width="90" />
                                <DataGridTextColumn Header="Last activity"
                                                    Width="168" />
                                <DataGridTextColumn Header="Status"
                                                    Width="72" />
                            </DataGrid.Columns>
                        </DataGrid>
                    </Grid>
                </TabItem>
                <TabItem Header="Help/About">
                    <ScrollViewer VerticalScrollBarVisibility="Auto"
                                  Padding="12">
                        <StackPanel>
                            <TextBlock x:Name="HelpAboutTextBlock"
                                       TextWrapping="Wrap"
                                       AutomationProperties.Name="Help and about" />
                            <StackPanel Orientation="Horizontal"
                                        Margin="0,12,0,0">
                                <Button x:Name="SaveSnapshotButton"
                                        Content="Save snapshot…"
                                        Margin="0,0,8,0"
                                        HorizontalAlignment="Left"
                                        Padding="10,4"
                                        AutomationProperties.Name="Save folder snapshot file" />
                                <Button x:Name="CompareSnapshotsButton"
                                        Content="Compare snapshots…"
                                        Margin="0,0,8,0"
                                        HorizontalAlignment="Left"
                                        Padding="10,4"
                                        AutomationProperties.Name="Compare folder snapshots" />
                                <Button x:Name="SaveDiagnosticsDumpButton"
                                        Content="Save diagnostics text…"
                                        HorizontalAlignment="Left"
                                        Padding="10,4"
                                        AutomationProperties.Name="Save diagnostics text dump" />
                            </StackPanel>
                        </StackPanel>
                    </ScrollViewer>
                </TabItem>
            </TabControl>
        </Grid>
    </DockPanel>
</Window>
'@

function Get-SapwoodMainWindowXaml {
    return $script:SapwoodMainWindowXaml
}

[string] $script:SapwoodCompareWindowXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Compare snapshots"
        Width="980"
        Height="640"
        MinWidth="720"
        MinHeight="420"
        FontFamily="Segoe UI"
        FontSize="12"
        UseLayoutRounding="True"
        SnapsToDevicePixels="True"
        WindowStartupLocation="CenterOwner">
    <DockPanel LastChildFill="True" Margin="8">
        <StackPanel DockPanel.Dock="Top">
            <Grid Margin="0,0,0,6">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto" />
                    <ColumnDefinition Width="*" />
                    <ColumnDefinition Width="Auto" />
                </Grid.ColumnDefinitions>
                <TextBlock Grid.Column="0"
                           Margin="0,0,8,0"
                           VerticalAlignment="Center"
                           Text="Baseline" />
                <TextBox x:Name="CompareBaselinePathTextBox"
                         Grid.Column="1"
                         Margin="0,0,8,0"
                         IsReadOnly="True"
                         VerticalContentAlignment="Center"
                         AutomationProperties.Name="Baseline snapshot path" />
                <Button x:Name="CompareBrowseBaselineButton"
                        Grid.Column="2"
                        MinWidth="88"
                        Padding="12,4"
                        Content="Browse…"
                        AutomationProperties.Name="Browse for baseline snapshot" />
            </Grid>
            <Grid Margin="0,0,0,6">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto" />
                    <ColumnDefinition Width="*" />
                    <ColumnDefinition Width="Auto" />
                    <ColumnDefinition Width="Auto" />
                </Grid.ColumnDefinitions>
                <TextBlock Grid.Column="0"
                           Margin="0,0,8,0"
                           VerticalAlignment="Center"
                           Text="Current" />
                <TextBox x:Name="CompareCurrentPathTextBox"
                         Grid.Column="1"
                         Margin="0,0,8,0"
                         IsReadOnly="True"
                         VerticalContentAlignment="Center"
                         AutomationProperties.Name="Current snapshot path" />
                <Button x:Name="CompareBrowseCurrentButton"
                        Grid.Column="2"
                        Margin="0,0,8,0"
                        MinWidth="88"
                        Padding="12,4"
                        Content="Browse…"
                        AutomationProperties.Name="Browse for current snapshot" />
                <Button x:Name="CompareUseCurrentScanButton"
                        Grid.Column="3"
                        MinWidth="120"
                        Padding="12,4"
                        Content="Use current scan"
                        AutomationProperties.Name="Use current scan as compare current side" />
            </Grid>
            <DockPanel Margin="0,0,0,6" LastChildFill="True">
                <Button x:Name="CompareExportCsvButton"
                        DockPanel.Dock="Right"
                        Margin="8,0,0,0"
                        MinWidth="100"
                        Padding="12,4"
                        Content="Export CSV…"
                        AutomationProperties.Name="Export compare results to CSV" />
                <CheckBox x:Name="CompareShowUnchangedCheckBox"
                          DockPanel.Dock="Right"
                          VerticalAlignment="Center"
                          Content="Show unchanged"
                          IsChecked="False"
                          AutomationProperties.Name="Show unchanged compare rows" />
                <TextBlock x:Name="CompareSummaryText"
                           VerticalAlignment="Center"
                           TextWrapping="Wrap"
                           Text="Choose a baseline and a current snapshot."
                           AutomationProperties.Name="Folder compare summary" />
            </DockPanel>
        </StackPanel>
        <Grid>
            <Grid.RowDefinitions>
                <RowDefinition Height="*" />
                <RowDefinition Height="*" />
            </Grid.RowDefinitions>
            <DataGrid x:Name="CompareFolderGrid"
                      Grid.Row="0"
                      AutoGenerateColumns="False"
                      IsReadOnly="True"
                      CanUserAddRows="False"
                      CanUserDeleteRows="False"
                      AutomationProperties.Name="Folder snapshot compare">
                <DataGrid.Columns>
                    <DataGridTextColumn Header="Relative path" Width="2*" />
                    <DataGridTextColumn Header="Change" Width="100" />
                    <DataGridTextColumn Header="Baseline logical" Width="120" />
                    <DataGridTextColumn Header="Current logical" Width="120" />
                    <DataGridTextColumn Header="Delta logical" Width="120" />
                    <DataGridTextColumn Header="Baseline files" Width="100" />
                    <DataGridTextColumn Header="Current files" Width="100" />
                    <DataGridTextColumn Header="Delta files" Width="90" />
                </DataGrid.Columns>
            </DataGrid>
            <DataGrid x:Name="CompareExtensionGrid"
                      Grid.Row="1"
                      Margin="0,8,0,0"
                      AutoGenerateColumns="False"
                      IsReadOnly="True"
                      CanUserAddRows="False"
                      CanUserDeleteRows="False"
                      AutomationProperties.Name="Extension snapshot compare">
                <DataGrid.Columns>
                    <DataGridTextColumn Header="Extension" Width="*" />
                    <DataGridTextColumn Header="Baseline logical" Width="120" />
                    <DataGridTextColumn Header="Current logical" Width="120" />
                    <DataGridTextColumn Header="Delta logical" Width="120" />
                </DataGrid.Columns>
            </DataGrid>
        </Grid>
    </DockPanel>
</Window>
'@

function Get-SapwoodCompareWindowXaml {
    return $script:SapwoodCompareWindowXaml
}

# =============================================================================
# Section: UI construction
# =============================================================================

function New-SapwoodMainWindow {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $xaml = Get-SapwoodMainWindowXaml
    # Message loop is [System.Windows.Application]::Run on the window returned here.
    $window = [System.Windows.Markup.XamlReader]::Parse($xaml)
    Initialize-SapwoodWindowUiScanContext -Window $window
    Initialize-SapwoodMainWindowDataGridBindings -Window $window
    Update-SapwoodMainWindowAllocatedColumnPresentation -Window $window
    Update-SapwoodHelpAboutPresentation -Window $window
    Invoke-SapwoodRegisterMainWindowEventHandlers -Window $window -TestOverride $TestOverride
    Update-SapwoodRecentPathsComboBox -Window $window
    Update-SapwoodUiScanStatePresentation -Window $window
    return [System.Windows.Window]$window
}

function Invoke-SapwoodGuiEntryPoint {
    [CmdletBinding()]
    param()

    $window = New-SapwoodMainWindow
    if ($env:SAPWOOD_UI_SMOKE -eq '1') {
        $null = $window.Add_Loaded({
            param($Sender, $EventArgs)
            $Sender.Close()
        })
    }

    $autoScanRoot = [string]$env:SAPWOOD_AUTO_SCAN
    if (-not [string]::IsNullOrWhiteSpace($autoScanRoot)) {
        $startAutoScan = ${function:Invoke-SapwoodAutoScanSmokeWatch}
        $null = $window.Add_Loaded({
            param($Sender, $EventArgs)
            & $startAutoScan -Window $Sender -RootPath $autoScanRoot
        }.GetNewClosure())
    }

    # One Application per process. Application.Run shuts that instance down when the
    # window closes, and the next .\Sapwood.ps1 in this session then throws
    # "Cannot create more than one System.Windows.Application instance".
    # OnExplicitShutdown plus a dispatcher frame leaves the instance alive for relaunch.
    $application = [System.Windows.Application]::Current
    if ($null -ne $application -and $application.HasShutdownStarted) {
        throw (
            'This PowerShell session already shut down its WPF application, so Sapwood cannot open again here. ' +
            'Close this terminal, open a new one, and run: pwsh.exe -NoProfile -STA -File .\Sapwood.ps1'
        )
    }

    if ($null -eq $application) {
        $application = [System.Windows.Application]::new()
        $application.ShutdownMode = [System.Windows.ShutdownMode]::OnExplicitShutdown
    }

    $application.MainWindow = $window
    $frame = [System.Windows.Threading.DispatcherFrame]::new($true)
    $exitLoop = {
        param($Sender, $EventArgs)
        $frame.Continue = $false
    }.GetNewClosure()
    $window.Add_Closed($exitLoop)
    try {
        $window.Show()
        [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    }
    finally {
        $window.Remove_Closed($exitLoop)
    }
}

function Invoke-SapwoodAutoScanSmokeWatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [string] $RootPath
    )

    $rootBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RootPathTextBox'
    $rootBox.Text = $RootPath
    $null = Invoke-SapwoodUiHandleScan -Window $Window

    $deadlineUtc = [datetime]::UtcNow.AddSeconds(90)
    $watchTick = ${function:Update-SapwoodAutoScanSmokeWatch}
    $timer = [System.Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [timespan]::FromMilliseconds(200)
    $tickHandler = {
        param($Sender, $EventArgs)
        & $watchTick -Window $Window -Timer $Sender -DeadlineUtc $deadlineUtc
    }.GetNewClosure()
    $timer.Add_Tick($tickHandler)
    $timer.Start()
}

function Update-SapwoodAutoScanSmokeWatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [System.Windows.Threading.DispatcherTimer] $Timer,

        [Parameter(Mandatory)]
        [datetime] $DeadlineUtc
    )

    try {
        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        [byte] $scanState = [byte]$ctx.ScanState
        $terminal = (Test-SapwoodScanStateIsTerminalWithResults -State $scanState) -or
            ($scanState -eq $script:SapwoodScanState_FailedBeforeStart)
        $timedOut = [datetime]::UtcNow -ge $DeadlineUtc
        if (-not $terminal -and -not $timedOut) {
            return
        }

        $Timer.Stop()

        [long] $logicalBytes = 0
        $subtreeBytes = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderSubtreeLogicalBytes'
        if ($null -ne $subtreeBytes -and $subtreeBytes.Count -gt 0) {
            $logicalBytes = [long]$subtreeBytes[0]
        }

        $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
        [int] $treeRootCount = $tree.Items.Count
        $summary = Get-SapwoodSummaryPanelModel -Window $Window
        $stateLabel = Format-SapwoodScanStateExportLabel -ScanState $scanState
        $summaryLogical = ([string]$summary.TotalLogical) -replace '[\r\n|]', ' '
        [Console]::Out.WriteLine(
            "SAPWOOD_AUTO_SCAN_RESULT ScanState=$stateLabel LogicalBytes=$logicalBytes TreeRootCount=$treeRootCount SummaryLogical=$summaryLogical")
        $Window.Close()
    }
    catch {
        try {
            $Timer.Stop()
        }
        catch {
            # Stopping the timer cannot make the smoke result worse, and the outer catch reports the real failure below.
        }

        [Console]::Error.WriteLine($_.Exception.Message)
        try {
            $Window.Close()
        }
        catch {
            # Closing the window is best effort here; the failure is already on stderr.
        }
    }
}

# =============================================================================
# Section: event handlers
# =============================================================================

function Get-SapwoodMainWindowNamedElement {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [string] $Name
    )

    $element = $Window.FindName($Name)
    if ($null -eq $element) {
        throw "Main window is missing required element '$Name'."
    }

    return $element
}

function Get-SapwoodAllocationColumnUnavailableToolTip {
    [CmdletBinding()]
    param()

    return $script:SapwoodAllocationColumnUnavailableToolTip
}

function Get-SapwoodMainWindowDataGridAllocatedColumn {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Controls.DataGrid] $Grid
    )

    [int] $index = $script:SapwoodDataGridAllocatedColumnIndex
    if ($Grid.Columns.Count -le $index) {
        throw "Data grid is missing the allocated column at index $index."
    }

    $column = $Grid.Columns[$index]
    if ($column -isnot [System.Windows.Controls.DataGridTextColumn]) {
        throw 'The allocated grid column is not a DataGridTextColumn.'
    }

    return [System.Windows.Controls.DataGridTextColumn]$column
}

function Set-SapwoodDataGridTextColumnBinding {
    param(
        [System.Windows.Controls.DataGridTextColumn] $Column,
        [string] $Path,

        # Hashtable rows have no CLR properties named Name/Logical/Path.
        # A property path leaves every cell blank; "[Name]" reads the key.
        [switch] $DictionaryKey,

        [string] $SortMemberPath = ''
    )

    [string] $bindingPath = $Path
    if ($DictionaryKey) {
        $bindingPath = ('[{0}]' -f $Path)
    }

    $Column.Binding = [System.Windows.Data.Binding]::new($bindingPath)
    if (-not [string]::IsNullOrWhiteSpace($SortMemberPath)) {
        $Column.SortMemberPath = $SortMemberPath
    }
}

function Initialize-SapwoodMainWindowDataGridBindings {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $folderGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $folderBindings = @(
        @{ Index = 0; Path = 'Name'; SortMemberPath = 'Name' },
        @{ Index = 1; Path = 'Logical'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 2; Path = 'Allocated'; SortMemberPath = 'AllocatedBytes' },
        @{ Index = 3; Path = 'RootPercent'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 4; Path = 'Modified'; SortMemberPath = 'UtcTicks' },
        @{ Index = 5; Path = 'LastActivity'; SortMemberPath = 'NewestUtcTicks' },
        @{ Index = 6; Path = 'Stale'; SortMemberPath = 'StaleBytes' },
        @{ Index = 7; Path = 'Files'; SortMemberPath = 'Files' },
        @{ Index = 8; Path = 'Subfolders'; SortMemberPath = 'Subfolders' },
        @{ Index = 9; Path = 'CompressedSparseCount'; SortMemberPath = 'CompressedSparseCount' },
        @{ Index = 10; Path = 'Flags'; SortMemberPath = 'Flags' },
        @{ Index = 11; Path = 'Status'; SortMemberPath = 'Status' }
    )
    foreach ($entry in $folderBindings) {
        $column = $folderGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $filesBindings = @(
        @{ Index = 0; Path = 'Path'; SortMemberPath = 'Path' },
        @{ Index = 1; Path = 'Logical'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 2; Path = 'Allocated'; SortMemberPath = 'AllocatedBytes' },
        @{ Index = 3; Path = 'RootPercent'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 4; Path = 'Modified'; SortMemberPath = 'UtcTicks' },
        @{ Index = 5; Path = 'Flags'; SortMemberPath = 'Flags' }
    )
    foreach ($entry in $filesBindings) {
        $column = $filesGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $issuesBindings = @(
        @{ Index = 0; Path = 'Timestamp'; SortMemberPath = 'TimestampUtcTicks' },
        @{ Index = 1; Path = 'Category'; SortMemberPath = 'Category' },
        @{ Index = 2; Path = 'Operation'; SortMemberPath = 'Operation' },
        @{ Index = 3; Path = 'Path'; SortMemberPath = 'Path' },
        @{ Index = 4; Path = 'Message'; SortMemberPath = 'Message' }
    )
    foreach ($entry in $issuesBindings) {
        $column = $issuesGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath
        }
    }

    $extensionsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsGrid'
    $extensionBindings = @(
        @{ Index = 0; Path = 'Extension'; SortMemberPath = 'Extension' },
        @{ Index = 1; Path = 'Logical'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 2; Path = 'Files'; SortMemberPath = 'Files' },
        @{ Index = 3; Path = 'RootPercent'; SortMemberPath = 'LogicalBytes' }
    )
    foreach ($entry in $extensionBindings) {
        $column = $extensionsGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $findGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    $findBindings = @(
        @{ Index = 0; Path = 'Name'; SortMemberPath = 'Name' },
        @{ Index = 1; Path = 'Kind'; SortMemberPath = 'Kind' },
        @{ Index = 2; Path = 'Path'; SortMemberPath = 'Path' },
        @{ Index = 3; Path = 'Logical'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 4; Path = 'Activity'; SortMemberPath = 'ActivityUtcTicks' }
    )
    foreach ($entry in $findBindings) {
        $column = $findGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $keywordsSummaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
    $keywordsSummaryBindings = @(
        @{ Index = 0; Path = 'Keyword'; SortMemberPath = 'Keyword' },
        @{ Index = 1; Path = 'FolderHits'; SortMemberPath = 'FolderHits' },
        @{ Index = 2; Path = 'FileHits'; SortMemberPath = 'FileHits' },
        @{ Index = 3; Path = 'Logical'; SortMemberPath = 'LogicalBytes' }
    )
    foreach ($entry in $keywordsSummaryBindings) {
        $column = $keywordsSummaryGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $keywordsFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFoldersGrid'
    $keywordsFoldersBindings = @(
        @{ Index = 0; Path = 'Name'; SortMemberPath = 'Name' },
        @{ Index = 1; Path = 'Kind'; SortMemberPath = 'Kind' },
        @{ Index = 2; Path = 'Keywords'; SortMemberPath = 'Keywords' },
        @{ Index = 3; Path = 'OwnHits'; SortMemberPath = 'OwnHits' },
        @{ Index = 4; Path = 'SubtreeHits'; SortMemberPath = 'SubtreeHits' },
        @{ Index = 5; Path = 'Path'; SortMemberPath = 'Path' },
        @{ Index = 6; Path = 'Logical'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 7; Path = 'Activity'; SortMemberPath = 'ActivityUtcTicks' }
    )
    foreach ($entry in $keywordsFoldersBindings) {
        $column = $keywordsFoldersGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $keywordsFilesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFilesGrid'
    $keywordsFilesBindings = @(
        @{ Index = 0; Path = 'Name'; SortMemberPath = 'Name' },
        @{ Index = 1; Path = 'Keywords'; SortMemberPath = 'Keywords' },
        @{ Index = 2; Path = 'Path'; SortMemberPath = 'Path' },
        @{ Index = 3; Path = 'Logical'; SortMemberPath = 'LogicalBytes' },
        @{ Index = 4; Path = 'Activity'; SortMemberPath = 'ActivityUtcTicks' }
    )
    foreach ($entry in $keywordsFilesBindings) {
        $column = $keywordsFilesGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    $topFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    $topFoldersBindings = @(
        @{ Index = 0; Path = 'Path'; SortMemberPath = 'Path' },
        @{ Index = 1; Path = 'OwnLogical'; SortMemberPath = 'OwnLogicalBytes' },
        @{ Index = 2; Path = 'OwnFiles'; SortMemberPath = 'OwnFiles' },
        @{ Index = 3; Path = 'SubtreeLogical'; SortMemberPath = 'SubtreeLogicalBytes' },
        @{ Index = 4; Path = 'Subfolders'; SortMemberPath = 'Subfolders' },
        @{ Index = 5; Path = 'LastActivity'; SortMemberPath = 'ActivityUtcTicks' },
        @{ Index = 6; Path = 'Status'; SortMemberPath = 'Status' }
    )
    foreach ($entry in $topFoldersBindings) {
        $column = $topFoldersGrid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath -DictionaryKey
        }
    }

    Reset-SapwoodDataGridSortState -Window $Window
}

function Get-SapwoodHelpAboutTextResource {
    [CmdletBinding()]
    param()

    return $script:SapwoodHelpAboutTextResource
}

function Get-SapwoodHelpAboutAgePolicyText {
    [CmdletBinding()]
    param()

    return @'
Age and last activity
- Subtree ages compare each file last-write UTC time to the scan-start instant (365-day year ticks, not calendar anniversaries).
- Bucket edges: under 30 days, 30 days to 1 year, 1 to 3 years, over 3 years; timestamps more than one day after scan start count as Unknown.
- Stale (>1y) and summary Older than 1y use logical bytes in subtree age buckets 1y–3y and over 3y; Last activity is the newest qualifying file write in the subtree.
'@
}

function Get-SapwoodHelpAboutPhase2UiText {
    [CmdletBinding()]
    param()

    return @'
Folder and file totals
- Folder Details lists immediate children of the selected folder. Subtree logical and subtree file counts include all descendants; Own columns count only files stored directly in that folder.
- Top Folders ranks folders by own logical size, own file count, or empty folders; each row still shows subtree totals for context.

Tree and navigation
- The folder tree bar shows each folder as a percent of its parent subtree logical bytes. Expanding a node shows at most 2000 immediate children; larger folders get a placeholder directing you to Find or Folder Details. Show in tree can materialize one capped-out child.

Extensions tab
- Extension keys come from the portion after the final dot (32-character max). When more than 512 distinct keys appear, further keys roll into (other).

Find
- Find matches a case-insensitive substring in file and folder names only (not full paths), requires at least 2 characters, and shows at most 1000 matches.

Snapshots and compare
- Save snapshot writes a .fsnap baseline from the current UI scan snapshot. Compare snapshots loads two files or uses the current scan as one side.
- Headless scans optionally accept -SnapshotPath together with -Headless to write the same format after traversal (parent directory must exist; overwrite is silent).

Scan identity
- At scan start the summary shows Scanning as DOMAIN\user from the process Windows identity (informational only; Sapwood does not prompt for credentials).
'@
}

function Get-SapwoodHelpAboutText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Window
    )

    $capability = Get-AllocationCapability
    $longPathNote = $script:SapwoodLongPathPolicyHint
    if ([string]::IsNullOrWhiteSpace($longPathNote)) {
        $longPathNote = Get-SapwoodLongPathPolicyHint
    }

    $core = [string]::Format(
        $script:SapwoodHelpAboutTextResource,
        [string]$capability.Status,
        $script:SapwoodTestedPowerShellVersion,
        $script:SapwoodTestedOperatingSystem
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    $null = $parts.Add($core)

    if ($null -ne $Window) {
        try {
            $ctx = Get-SapwoodWindowUiScanContext -Window $Window
            $identity = [string]$ctx.ScanIdentity
            if (-not [string]::IsNullOrWhiteSpace($identity)) {
                $null = $parts.Add('')
                $null = $parts.Add('Runtime (this session)')
                $null = $parts.Add(('Scan identity: {0}' -f $identity))
            }
        }
        catch {
            # The runtime section is optional: without it the help text omits this session's scan identity and nothing else changes.
        }
    }

    $null = $parts.Add('')
    $null = $parts.Add($longPathNote)
    $null = $parts.Add('')
    $null = $parts.Add((Get-SapwoodHelpAboutPhase2UiText))
    $null = $parts.Add('')
    $null = $parts.Add((Get-SapwoodHelpAboutAgePolicyText))

    return ($parts -join [Environment]::NewLine)
}

function Update-SapwoodHelpAboutPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $helpText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'HelpAboutTextBlock'
    $helpText.Text = Get-SapwoodHelpAboutText -Window $Window
}

function Update-SapwoodMainWindowAllocatedColumnPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $capability = Get-AllocationCapability
    $folderGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $allocatedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalAllocatedText'
    $columns = @(
        (Get-SapwoodMainWindowDataGridAllocatedColumn -Grid $folderGrid),
        (Get-SapwoodMainWindowDataGridAllocatedColumn -Grid $filesGrid)
    )

    if (-not $capability.IsAvailable) {
        foreach ($column in $columns) {
            $column.Visibility = [System.Windows.Visibility]::Collapsed
            $column.Header = 'Allocated'
        }

        $allocatedText.ToolTip = Get-SapwoodAllocationColumnUnavailableToolTip
        if ($allocatedText.Text -eq '—' -or [string]::IsNullOrEmpty($allocatedText.Text)) {
            $allocatedText.Text = [string]$capability.Status
        }
    }
    else {
        foreach ($column in $columns) {
            $column.Visibility = [System.Windows.Visibility]::Visible
            $column.Header = 'Allocated'
        }

        $allocatedText.ToolTip = $null
    }
}

function Initialize-SapwoodWindowUiScanContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $Window.Tag = @{
        ScanState              = $script:SapwoodScanState_Idle
        WorkerActive           = $false
        ProvisionalRootPercent = $null
        ActiveScanRootPath     = ''
        StatusDetailMessage    = ''
        ScanId                 = $null
        CancellationSource     = $null
        ResultQueue            = $null
        WorkerSession          = $null
        UiModelLists           = $null
        WorkerModelLists       = $null
        BeginStopIssued        = $false
        UiIssueSamples         = [System.Collections.Generic.List[hashtable]]::new()
        UiIssueTotalCount      = 0
        UiIssueCategoryCounts  = @{}
        UiIssuesIsTruncated    = $false
        UiIssuesMaxSampleSize  = $script:SapwoodIssueSampleCap
        DrainStash             = $null
        DrainTimer             = $null
        ScanStartedUtcTicks    = $null
        ScanFinishedUtcTicks   = $null
        ScanIdentity           = ''
        SelectedFolderIndex    = 0
        LastHeapSnapshot       = $null
        UiExtensionRollupBytes    = $null
        UiExtensionRollupCounts   = $null
        UiExtensionRollupTruncated = $false
        ExtensionsScope           = $script:SapwoodExtensionScope_WholeScan
        ExtensionsManualSummarizeScope = ''
        ExtensionsManualSummarizeFolderIndex = -1
        FolderTreeItems        = [System.Collections.Generic.Dictionary[int, System.Windows.Controls.TreeViewItem]]::new()
        FolderTreeMaterialized = [System.Collections.Generic.HashSet[int]]::new()
        PathActionPath         = $null
        PathActionIsFile       = $null
        ShowInTreeFolderIndex  = $null
        ShowInTreeFileIndex    = -1
        RecentScanRootPaths    = [System.Collections.Generic.List[string]]::new()
        RecentScanRootPathsUpdating = $false
        DataGridSortStates     = @{}
        FindHasRun             = $false
        FindIsCapped           = $false
        FindTerm               = ''
        KeywordsHasRun         = $false
        KeywordsIsCapped       = $false
        KeywordsList           = @()
        KeywordsSearch         = $null
        KeywordsSelectedIndex  = -1
        KeywordsActiveGridName = 'KeywordsFoldersGrid'
        TopFoldersScope        = $script:SapwoodTopFoldersScope_LargestOwnSize
        TopFoldersOpenFolderIndex = -1
    }
}

[string] $script:SapwoodFolderTreePlaceholderTag = '__SapwoodTreePlaceholder__'
[int] $script:SapwoodTreeMaxChildrenPerNode = 2000
[double] $script:SapwoodFolderTreePercentBarTrackWidth = 72
[string] $script:SapwoodStatusPathNotInScanResults = 'The path is not in the scanned results.'
[string] $script:SapwoodStatusFileMissingFromFolderDetails = 'The file is not listed in Folder Details.'

function Get-SapwoodWindowUiScanContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    if ($null -eq $Window.Tag -or $Window.Tag -isnot [hashtable]) {
        throw 'Main window UI scan context is not initialized.'
    }

    return $Window.Tag
}

function Get-SapwoodUiScanControlEnablement {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState,

        [Parameter()]
        [bool] $WorkerActive = $false
    )

    $scanEnabled = $false
    $cancelEnabled = $false
    $rootInputEnabled = $true

    switch ($ScanState) {
        $script:SapwoodScanState_Scanning {
            $scanEnabled = $false
            $cancelEnabled = $true
            $rootInputEnabled = $false
        }
        $script:SapwoodScanState_Cancelling {
            $scanEnabled = $false
            $cancelEnabled = $false
            $rootInputEnabled = $false
        }
        default {
            $scanEnabled = -not $WorkerActive
            $cancelEnabled = $false
            $rootInputEnabled = $true
        }
    }

    return [pscustomobject]@{
        ScanButtonEnabled           = $scanEnabled
        CancelButtonEnabled         = $cancelEnabled
        RootPathInputEnabled        = $rootInputEnabled
        BrowseButtonEnabled         = $rootInputEnabled
        RecentPathsComboBoxEnabled  = $rootInputEnabled
    }
}

function Add-SapwoodRecentScanRootPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [string] $RootPath
    )

    $trimmed = $RootPath.Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.RecentScanRootPaths) {
        $ctx.RecentScanRootPaths = [System.Collections.Generic.List[string]]::new()
    }

    $list = $ctx.RecentScanRootPaths
    for ($index = $list.Count - 1; $index -ge 0; $index--) {
        if ([StringComparer]::OrdinalIgnoreCase.Equals($list[$index], $trimmed)) {
            $list.RemoveAt($index)
            break
        }
    }

    $list.Insert(0, $trimmed)
    while ($list.Count -gt $script:SapwoodRecentScanRootPathCap) {
        $list.RemoveAt($list.Count - 1)
    }

    Update-SapwoodRecentPathsComboBox -Window $Window
}

function Update-SapwoodRecentPathsComboBox {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $combo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RecentPathsComboBox'
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $list = $ctx.RecentScanRootPaths
    if ($null -eq $list) {
        $list = [System.Collections.Generic.List[string]]::new()
        $ctx.RecentScanRootPaths = $list
    }

    $ctx.RecentScanRootPathsUpdating = $true
    try {
        $combo.ItemsSource = $null
        if ($list.Count -gt 0) {
            $combo.ItemsSource = $list.ToArray()
        }

        $combo.SelectedIndex = -1
    }
    finally {
        $ctx.RecentScanRootPathsUpdating = $false
    }

    $enablement = Get-SapwoodUiScanControlEnablement `
        -ScanState ([byte]$ctx.ScanState) `
        -WorkerActive ([bool]$ctx.WorkerActive)
    $combo.IsEnabled = [bool]$enablement.RecentPathsComboBoxEnabled -and ($list.Count -gt 0)
}

function Invoke-SapwoodUiHandleRecentScanRootSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ([bool]$ctx.RecentScanRootPathsUpdating) {
        return
    }

    $combo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RecentPathsComboBox'
    $selected = [string]$combo.SelectedItem
    if ([string]::IsNullOrWhiteSpace($selected)) {
        return
    }

    $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RootPathTextBox'
    $rootPathTextBox.Text = $selected
}

function Get-SapwoodUiScanStatePresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState,

        [Parameter()]
        $ProvisionalRootPercent,

        [Parameter()]
        [string] $StatusDetailMessage = ''
    )

    $summaryLabel = 'Ready'
    $statusText = 'Ready'
    $provisionalText = '—'

    switch ($ScanState) {
        $script:SapwoodScanState_Idle {
            $summaryLabel = 'Ready'
            $statusText = 'Ready'
        }
        $script:SapwoodScanState_Scanning {
            $summaryLabel = 'Scanning (provisional totals)'
            $statusText = 'Scanning…'
            if ($null -ne $ProvisionalRootPercent) {
                $provisionalText = ('{0:F1}% of root (provisional)' -f [double]$ProvisionalRootPercent)
            }
            else {
                $provisionalText = '— (provisional)'
            }
        }
        $script:SapwoodScanState_Cancelling {
            $summaryLabel = 'Cancelling (partial results retained)'
            $statusText = 'Cancelling — waiting for filesystem operation'
            $provisionalText = '— (provisional)'
        }
        $script:SapwoodScanState_Completed {
            $summaryLabel = 'Completed'
            $statusText = 'Completed'
        }
        $script:SapwoodScanState_CompletedWithIssues {
            $summaryLabel = 'Completed with issues'
            $statusText = 'Completed with issues'
        }
        $script:SapwoodScanState_CancelledPartial {
            $summaryLabel = 'Cancelled — partial results'
            $statusText = 'Cancelled — partial results retained'
        }
        $script:SapwoodScanState_FailedPartial {
            $summaryLabel = 'Failed — partial results'
            $statusText = 'Failed — partial results retained'
        }
        $script:SapwoodScanState_FailedBeforeStart {
            $summaryLabel = 'Failed before start'
            if (-not [string]::IsNullOrWhiteSpace($StatusDetailMessage)) {
                $statusText = $StatusDetailMessage
            }
            else {
                $statusText = 'Scan could not start.'
            }
        }
    }

    return [pscustomobject]@{
        SummaryScanStateText          = $summaryLabel
        StatusText                    = $statusText
        SummaryProvisionalPercentText = $provisionalText
    }
}

function Update-SapwoodUiScanStatePresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $detail = [string]$ctx.StatusDetailMessage

    $presentation = Get-SapwoodUiScanStatePresentation `
        -ScanState ([byte]$ctx.ScanState) `
        -ProvisionalRootPercent $ctx.ProvisionalRootPercent `
        -StatusDetailMessage $detail

    $enablement = Get-SapwoodUiScanControlEnablement `
        -ScanState ([byte]$ctx.ScanState) `
        -WorkerActive ([bool]$ctx.WorkerActive)

    $statusText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'StatusTextBlock'
    $scanButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ScanButton'
    $cancelButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CancelButton'
    $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RootPathTextBox'
    $browseButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'BrowseButton'
    $recentPathsComboBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RecentPathsComboBox'
    $summaryScanStateText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanStateText'
    $summaryProvisionalPercentText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryProvisionalPercentText'
    $scanProgressBar = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ScanProgressBar'

    [byte] $scanState = [byte]$ctx.ScanState
    if ($scanState -eq $script:SapwoodScanState_Scanning -or
        $scanState -eq $script:SapwoodScanState_Cancelling) {
        $scanProgressBar.IsIndeterminate = $true
    }
    else {
        $scanProgressBar.IsIndeterminate = $false
        $scanProgressBar.Value = 0
    }

    $summaryScanStateText.Text = [string]$presentation.SummaryScanStateText
    $summaryProvisionalPercentText.Text = [string]$presentation.SummaryProvisionalPercentText
    $scanButton.IsEnabled = [bool]$enablement.ScanButtonEnabled
    $cancelButton.IsEnabled = [bool]$enablement.CancelButtonEnabled
    $rootPathTextBox.IsEnabled = [bool]$enablement.RootPathInputEnabled
    $browseButton.IsEnabled = [bool]$enablement.BrowseButtonEnabled
    $recentList = $ctx.RecentScanRootPaths
    $recentCount = 0
    if ($null -ne $recentList) {
        $recentCount = $recentList.Count
    }

    $recentPathsComboBox.IsEnabled = [bool]$enablement.RecentPathsComboBoxEnabled -and ($recentCount -gt 0)

    if ([byte]$ctx.ScanState -eq $script:SapwoodScanState_FailedBeforeStart -and
        -not [string]::IsNullOrWhiteSpace([string]$ctx.StatusDetailMessage)) {
        $statusText.Text = [string]$ctx.StatusDetailMessage
    }
    else {
        $statusText.Text = [string]$presentation.StatusText
    }

    Update-SapwoodLargestFilesTabPresentation -Window $Window
    Update-SapwoodFindTabPresentation -Window $Window
    Update-SapwoodKeywordsTabPresentation -Window $Window
    Update-SapwoodTopFoldersTabPresentation -Window $Window
    if (Test-SapwoodUiLargestFilesTabIsSelected -Window $Window) {
        $null = Update-SapwoodLargestFilesGrid -Window $Window
    }

    if ((Test-SapwoodUiTopFoldersTabIsSelected -Window $Window) -and
        -not (Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState))) {
        $null = Update-SapwoodTopFoldersGrid -Window $Window -ForceRefresh
    }

    Update-SapwoodExportCsvButton -Window $Window
    Update-SapwoodExportSubtreeButton -Window $Window
    Update-SapwoodSaveSnapshotButton -Window $Window
    Update-SapwoodCompareUseCurrentScanButton -OwnerWindow $Window
    Update-SapwoodCopyListButton -Window $Window
    Update-SapwoodCopySummaryButton -Window $Window
}

function Invoke-SapwoodUiTransitionScanState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [string] $Event,

        [Parameter()]
        [string] $StatusDetailMessage = '',

        [Parameter()]
        $ProvisionalRootPercent
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $current = [byte]$ctx.ScanState
    $transition = Get-NextScanState -CurrentState $current -Event $Event
    if (-not $transition.IsAccepted) {
        return $transition
    }

    $ctx.ScanState = [byte]$transition.NextState

    switch ($Event) {
        $script:SapwoodScanStateEvent_ScanStarted {
            $ctx.WorkerActive = $true
            if (-not [string]::IsNullOrWhiteSpace([string]$ctx.ActiveScanRootPath)) {
                Add-SapwoodRecentScanRootPath -Window $Window -RootPath ([string]$ctx.ActiveScanRootPath)
            }
        }
        $script:SapwoodScanStateEvent_WorkerCompletedClean { $ctx.WorkerActive = $false }
        $script:SapwoodScanStateEvent_WorkerCompletedWithIssues { $ctx.WorkerActive = $false }
        $script:SapwoodScanStateEvent_WorkerCancelled { $ctx.WorkerActive = $false }
        $script:SapwoodScanStateEvent_WorkerFailedPartial { $ctx.WorkerActive = $false }
        $script:SapwoodScanStateEvent_WorkerStartFailed { $ctx.WorkerActive = $false }
        $script:SapwoodScanStateEvent_ConfirmDiscardResults {
            $ctx.WorkerActive = $false
            Clear-SapwoodUiInMemoryScanResults -Window $Window
        }
    }

    if ($PSBoundParameters.ContainsKey('StatusDetailMessage')) {
        $ctx.StatusDetailMessage = $StatusDetailMessage
    }
    elseif ($Event -eq $script:SapwoodScanStateEvent_ValidationSucceeded -or
        $Event -eq $script:SapwoodScanStateEvent_ScanStarted) {
        $ctx.StatusDetailMessage = ''
    }

    if ($PSBoundParameters.ContainsKey('ProvisionalRootPercent')) {
        $ctx.ProvisionalRootPercent = $ProvisionalRootPercent
    }
    elseif ($Event -ne $script:SapwoodScanStateEvent_ScanStarted) {
        if ([byte]$ctx.ScanState -ne $script:SapwoodScanState_Scanning) {
            $ctx.ProvisionalRootPercent = $null
        }
    }

    Update-SapwoodUiScanStatePresentation -Window $Window
    return $transition
}

function Invoke-SapwoodUiPromptDiscardScanResults {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('DiscardScanResultsConfirmed')) {
        return [bool]$TestOverride['DiscardScanResultsConfirmed']
    }

    $result = [System.Windows.MessageBox]::Show(
        'Discard the current scan results and start a new scan?',
        'Sapwood',
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )

    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Invoke-SapwoodUiHandleCancelScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ([byte]$ctx.ScanState -ne $script:SapwoodScanState_Scanning) {
        return
    }

    $null = Invoke-SapwoodUiTransitionScanState `
        -Window $Window `
        -Event $script:SapwoodScanStateEvent_CancelRequested

    if ($null -ne $ctx.CancellationSource -and -not $ctx.CancellationSource.IsCancellationRequested) {
        $ctx.CancellationSource.Cancel()
    }
}

function Test-SapwoodUiScanStateRequiresDiscardConfirm {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    return Test-SapwoodScanStateIsTerminalWithResults -State $ScanState
}

function Clear-SapwoodUiInMemoryScanResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window

    $ctx.UiModelLists = $null
    $ctx.WorkerModelLists = $null
    $ctx.LastHeapSnapshot = $null
    $ctx.UiExtensionRollupBytes = $null
    $ctx.UiExtensionRollupCounts = $null
    $ctx.UiExtensionRollupTruncated = $false
    $ctx.ExtensionsManualSummarizeScope = ''
    $ctx.ExtensionsManualSummarizeFolderIndex = -1
    $ctx['LastExtensionsSignature'] = $null
    $ctx.ScanId = $null
    $ctx.ScanStartedUtcTicks = $null
    $ctx.ScanFinishedUtcTicks = $null
    $ctx.ScanIdentity = ''
    $ctx.SelectedFolderIndex = 0
    $ctx.ProvisionalRootPercent = $null
    $ctx.ActiveScanRootPath = ''
    $ctx['LastFilesSignature'] = $null
    $ctx['LastIssuesSignature'] = $null
    $ctx['LastFolderDetailsSignature'] = $null
    $ctx['LastProgressPath'] = $null
    $ctx.UiIssueSamples = [System.Collections.Generic.List[hashtable]]::new()
    $ctx.UiIssueTotalCount = 0
    $ctx.UiIssueCategoryCounts = @{}
    $ctx.UiIssuesIsTruncated = $false
    $ctx.UiIssuesMaxSampleSize = $script:SapwoodIssueSampleCap
    $ctx.DrainStash = $null

    if ($null -ne $ctx.FolderTreeItems) {
        $ctx.FolderTreeItems.Clear()
    }

    if ($null -ne $ctx.FolderTreeMaterialized) {
        $ctx.FolderTreeMaterialized.Clear()
    }

    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $filesGrid.ItemsSource = @()

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $issuesGrid.ItemsSource = @()

    $folderDetailsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $folderDetailsGrid.ItemsSource = @()

    $extensionsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsGrid'
    $extensionsGrid.ItemsSource = @()
    $extensionsScopeBanner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsScopeBannerText'
    $extensionsScopeBanner.Text = 'Scope: Whole scan'
    $extensionsTruncationBanner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsTruncationBannerText'
    $extensionsTruncationBanner.Visibility = [System.Windows.Visibility]::Collapsed
    $extensionsSummarizeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsSummarizeButton'
    $extensionsSummarizeButton.Visibility = [System.Windows.Visibility]::Collapsed

    $ctx.FindHasRun = $false
    $ctx.FindIsCapped = $false
    $ctx.FindTerm = ''
    $ctx.TopFoldersOpenFolderIndex = -1
    $findGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    $findGrid.ItemsSource = @()
    Update-SapwoodFindTabPresentation -Window $Window
    Clear-SapwoodUiKeywordsResults -Window $Window
    $topFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    $topFoldersGrid.ItemsSource = @()
    $topFoldersBanner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersBannerText'
    $topFoldersBanner.Text = ''
    $topFoldersBanner.Visibility = [System.Windows.Visibility]::Collapsed
    Update-SapwoodTopFoldersTabPresentation -Window $Window

    Reset-SapwoodDataGridSortState -Window $Window

    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $tree.Items.Clear()

    $logicalText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalLogicalText'
    $allocatedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalAllocatedText'
    $folderCountText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFolderCountText'
    $fileCountText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFileCountText'
    $elapsedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryElapsedText'
    $currentDirectoryText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryCurrentDirectoryText'
    $summaryIssuesText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryIssuesText'
    $summaryScanRootText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanRootText'

    $logicalText.Text = '—'
    $folderCountText.Text = '—'
    $fileCountText.Text = '—'
    $elapsedText.Text = '00:00:00'
    $currentDirectoryText.Text = '—'
    $currentDirectoryText.ToolTip = '—'
    $summaryIssuesText.Text = '—'
    $summaryScanRootText.Text = '—'
    $summaryScanRootText.ToolTip = '—'

    $filesPerSecondText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFilesPerSecondText'
    $filesPerSecondText.Text = '—'
    $olderThanOneYearText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryOlderThanOneYearText'
    $olderThanOneYearText.Text = '—'
    $scanIdentityText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanIdentityText'
    $scanIdentityText.Text = '—'

    $capability = Get-AllocationCapability
    if (-not $capability.IsAvailable) {
        $allocatedText.Text = [string]$capability.Status
        $allocatedText.ToolTip = Get-SapwoodAllocationColumnUnavailableToolTip
    }
    else {
        $allocatedText.Text = '—'
        $allocatedText.ToolTip = $null
    }

    Update-SapwoodMainWindowAllocatedColumnPresentation -Window $Window
    Update-SapwoodIssuesPathDetail -Window $Window
    Update-SapwoodIssuesTruncationBanner -Window $Window
    Clear-SapwoodUiPathActionTarget -Window $Window
    Update-SapwoodPathActionButtons -Window $Window
}

function Get-SapwoodIssueCategoryDisplayName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $Category
    )

    switch ($Category) {
        { $_ -eq $script:SapwoodIssueCategory_AccessDenied } { return 'AccessDenied' }
        { $_ -eq $script:SapwoodIssueCategory_NotFoundDuringScan } { return 'NotFoundDuringScan' }
        { $_ -eq $script:SapwoodIssueCategory_EnumerationFailed } { return 'EnumerationFailed' }
        { $_ -eq $script:SapwoodIssueCategory_MetadataFailed } { return 'MetadataFailed' }
        { $_ -eq $script:SapwoodIssueCategory_ReparseSkipped } { return 'ReparseSkipped' }
        { $_ -eq $script:SapwoodIssueCategory_AllocationUnavailable } { return 'AllocationUnavailable' }
        { $_ -eq $script:SapwoodIssueCategory_PathUnsupported } { return 'PathUnsupported' }
        { $_ -eq $script:SapwoodIssueCategory_ResourceLimit } { return 'ResourceLimit' }
        default { return "Category$Category" }
    }
}

function Format-SapwoodIssueTimestampDisplay {
    [CmdletBinding()]
    param(
        [Parameter()]
        [long] $TimestampUtcTicks = 0
    )

    if ($TimestampUtcTicks -le 0) {
        return ''
    }

    try {
        $utc = [DateTime]::new($TimestampUtcTicks, [DateTimeKind]::Utc)
        return $utc.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss')
    }
    catch {
        return ''
    }
}

function Get-SapwoodIssueCategoryCountsSummaryText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $CategoryCounts = @{},

        [Parameter()]
        [int] $TotalCount = -1
    )

    if ($TotalCount -lt 0) {
        $TotalCount = 0
        foreach ($entry in $CategoryCounts.GetEnumerator()) {
            $TotalCount += [int]$entry.Value
        }
    }

    if ($TotalCount -le 0) {
        return '0'
    }

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($category in Get-SapwoodIssueCategoryValues) {
        if (-not $CategoryCounts.ContainsKey($category)) {
            continue
        }

        [int] $count = [int]$CategoryCounts[$category]
        if ($count -le 0) {
            continue
        }

        $label = Get-SapwoodIssueCategoryDisplayName -Category ([byte]$category)
        $null = $parts.Add(('{0}: {1}' -f $label, $count))
    }

    if ($parts.Count -eq 0) {
        return [string]$TotalCount
    }

    return ('{0} ({1})' -f $TotalCount, ($parts -join ', '))
}

function Get-SapwoodIssuesTruncationBannerText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [bool] $IsTruncated = $false,

        [Parameter()]
        [int] $TotalCount = 0,

        [Parameter()]
        [int] $SampleCount = 0,

        [Parameter()]
        [int] $MaxSampleSize = $script:SapwoodIssueSampleCap
    )

    if (-not $IsTruncated) {
        return ''
    }

    return ('Issue details truncated: showing {0} sample rows of {1} total issues (cap {2}). Category counts in the summary remain exact.' `
        -f $SampleCount, $TotalCount, $MaxSampleSize)
}

function Get-SapwoodIssuesGridRowsFromStore {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Store
    )

    $rows = [System.Collections.Generic.List[object]]::new()
    [int] $sampleCount = Get-SapwoodIssueSampleCount -Store $Store
    for ($i = 0; $i -lt $sampleCount; $i++) {
        $null = $rows.Add([pscustomobject]@{
                Timestamp = Format-SapwoodIssueTimestampDisplay -TimestampUtcTicks ([long]$Store.SampleTimestampUtcTicks[$i])
                Category  = Get-SapwoodIssueCategoryDisplayName -Category ([byte]$Store.SampleCategoryBytes[$i])
                Operation = [string]$Store.SampleOperations[$i]
                Path      = [string]$Store.SamplePaths[$i]
                Message   = [string]$Store.SampleMessages[$i]
            })
    }

    return ,$rows
}

function Get-SapwoodIssuesGridRowsFromSamples {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Collections.Generic.IEnumerable[hashtable]] $Samples
    )

    $rows = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Samples) {
        return ,$rows
    }

    foreach ($sample in $Samples) {
        if ($null -eq $sample) {
            continue
        }

        $null = $rows.Add([pscustomobject]@{
                Timestamp         = Format-SapwoodIssueTimestampDisplay -TimestampUtcTicks ([long]$sample['TimestampUtcTicks'])
                TimestampUtcTicks = [long]$sample['TimestampUtcTicks']
                Category          = Get-SapwoodIssueCategoryDisplayName -Category ([byte]$sample['Category'])
                Operation         = [string]$sample['Operation']
                Path              = [string]$sample['Path']
                Message           = [string]$sample['Message']
            })
    }

    return ,$rows
}

function Get-SapwoodIssuesUiModel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $IssueStore
    )

    $categoryCounts = Get-SapwoodIssueCategoryCountsSnapshot -Store $IssueStore
    [int] $totalCount = Get-SapwoodIssueTotalCount -Store $IssueStore
    [int] $sampleCount = Get-SapwoodIssueSampleCount -Store $IssueStore
    $rows = Get-SapwoodIssuesGridRowsFromStore -Store $IssueStore

    return [pscustomobject]@{
        Rows             = $rows
        RowCount         = $rows.Count
        CategorySummary  = (Get-SapwoodIssueCategoryCountsSummaryText -CategoryCounts $categoryCounts -TotalCount $totalCount)
        TruncationBanner = (Get-SapwoodIssuesTruncationBannerText `
            -IsTruncated ([bool]$IssueStore.IsTruncated) `
            -TotalCount $totalCount `
            -SampleCount $sampleCount `
            -MaxSampleSize ([int]$IssueStore.MaxSampleSize))
        IsTruncated      = [bool]$IssueStore.IsTruncated
    }
}

function Get-SapwoodIssuesGridSignature {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Samples,

        [Parameter()]
        [hashtable] $CategoryCounts = @{},

        [Parameter()]
        [bool] $IsTruncated = $false,

        [Parameter()]
        [int] $TotalCount = 0
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    $null = $parts.Add([string]$TotalCount)
    $null = $parts.Add([string]$IsTruncated)

    foreach ($category in Get-SapwoodIssueCategoryValues) {
        [int] $count = 0
        if ($CategoryCounts.ContainsKey($category)) {
            $count = [int]$CategoryCounts[$category]
        }

        $null = $parts.Add(('{0}:{1}' -f $category, $count))
    }

    if ($null -ne $Samples) {
        foreach ($sample in $Samples) {
            if ($null -eq $sample) {
                continue
            }

            $null = $parts.Add(('{0}|{1}|{2}|{3}|{4}' -f `
                    [long]$sample['TimestampUtcTicks'], `
                    [byte]$sample['Category'], `
                    [string]$sample['Operation'], `
                    [string]$sample['Path'], `
                    [string]$sample['Message']))
        }
    }

    return ($parts -join ';')
}

function Update-SapwoodUiIssueSummaryFromCounts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        $Counts
    )

    if ($null -eq $Counts) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($Counts.ContainsKey('IssueCount')) {
        $ctx.UiIssueTotalCount = [int]$Counts['IssueCount']
    }

    if ($Counts.ContainsKey('IssueCategoryCounts') -and $null -ne $Counts['IssueCategoryCounts']) {
        $ctx.UiIssueCategoryCounts = @{}
        foreach ($entry in $Counts['IssueCategoryCounts'].GetEnumerator()) {
            $ctx.UiIssueCategoryCounts[[byte]$entry.Key] = [int]$entry.Value
        }
    }

    if ($Counts.ContainsKey('IssuesIsTruncated')) {
        $ctx.UiIssuesIsTruncated = [bool]$Counts['IssuesIsTruncated']
    }

    if ($Counts.ContainsKey('IssuesMaxSampleSize')) {
        $ctx.UiIssuesMaxSampleSize = [int]$Counts['IssuesMaxSampleSize']
    }

    $summaryIssuesText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryIssuesText'
    $summaryIssuesText.Text = Get-SapwoodIssueCategoryCountsSummaryText `
        -CategoryCounts $ctx.UiIssueCategoryCounts `
        -TotalCount ([int]$ctx.UiIssueTotalCount)
}

function Update-SapwoodUiExtensionRollupFromCounts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        $Counts
    )

    if ($null -eq $Counts -or -not $Counts.ContainsKey('ExtensionRollupIncluded')) {
        return
    }

    if (-not [bool]$Counts['ExtensionRollupIncluded']) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $sourceBytes = $Counts['ExtensionRollupBytes']
    $sourceCounts = $Counts['ExtensionRollupCounts']
    if ($null -eq $sourceBytes -or $null -eq $sourceCounts) {
        return
    }

    $ctx.UiExtensionRollupBytes = [System.Collections.Generic.Dictionary[string, long]]::new($sourceBytes)
    $ctx.UiExtensionRollupCounts = [System.Collections.Generic.Dictionary[string, int]]::new($sourceCounts)
    if ($Counts.ContainsKey('ExtensionRollupTruncated')) {
        $ctx.UiExtensionRollupTruncated = [bool]$Counts['ExtensionRollupTruncated']
    }

    if ((Test-SapwoodUiExtensionsTabIsSelected -Window $Window) -and
        (Get-SapwoodExtensionsScopeFromWindow -Window $Window) -eq $script:SapwoodExtensionScope_WholeScan) {
        $null = Update-SapwoodExtensionsGrid -Window $Window -ForceRefresh
    }
}

function Update-SapwoodIssuesTruncationBanner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $banner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesTruncationBannerText'
    [int] $sampleCount = 0
    if ($null -ne $ctx.UiIssueSamples) {
        $sampleCount = $ctx.UiIssueSamples.Count
    }

    $bannerText = Get-SapwoodIssuesTruncationBannerText `
        -IsTruncated ([bool]$ctx.UiIssuesIsTruncated) `
        -TotalCount ([int]$ctx.UiIssueTotalCount) `
        -SampleCount $sampleCount `
        -MaxSampleSize ([int]$ctx.UiIssuesMaxSampleSize)

    if ([string]::IsNullOrEmpty($bannerText)) {
        $banner.Visibility = [System.Windows.Visibility]::Collapsed
        $banner.Text = ''
    }
    else {
        $banner.Text = $bannerText
        $banner.Visibility = [System.Windows.Visibility]::Visible
    }
}

function Update-SapwoodIssuesPathDetail {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $detailText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesPathDetailText'
    $selected = $issuesGrid.SelectedItem
    if ($null -eq $selected) {
        $detailText.Text = 'Select an issue to view the full path.'
        return
    }

    $path = [string]$selected.Path
    if ([string]::IsNullOrEmpty($path)) {
        $detailText.Text = 'Select an issue to view the full path.'
        return
    }

    $detailText.Text = $path
}

function Clear-SapwoodUiPathActionTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.PathActionPath = $null
    $ctx.PathActionIsFile = $null
    Clear-SapwoodUiShowInTreeTarget -Window $Window
}

function Set-SapwoodUiPathActionTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [bool] $IsFile
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.PathActionPath = [string]$Path
    $ctx.PathActionIsFile = [bool]$IsFile
}

function Test-SapwoodUiPathActionTargetAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    return -not [string]::IsNullOrWhiteSpace([string]$ctx.PathActionPath)
}

function Get-SapwoodUiPathActionTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $path = [string]$ctx.PathActionPath
    if ([string]::IsNullOrWhiteSpace($path)) {
        return $null
    }

    return [pscustomobject]@{
        Path   = $path
        IsFile = [bool]$ctx.PathActionIsFile
    }
}

function Test-SapwoodUiExplorerTargetIsFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    $normalized = [string]$Path
    if ($normalized.EndsWith('\') -or $normalized.EndsWith('/')) {
        return $false
    }

    try {
        if ([System.IO.File]::Exists($normalized)) {
            return $true
        }

        if ([System.IO.Directory]::Exists($normalized)) {
            return $false
        }
    }
    catch {
        # A path .NET will not classify takes the file answer below; the reveal that consumes it reports its own failure.
    }

    return $true
}

function Update-SapwoodPathActionButtons {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $enabled = Test-SapwoodUiPathActionTargetAvailable -Window $Window
    $openButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'OpenInExplorerButton'
    $copyButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopyPathButton'
    $showInTreeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ShowInTreeButton'
    $openButton.IsEnabled = [bool]$enabled
    $copyButton.IsEnabled = [bool]$enabled
    $showInTreeButton.IsEnabled = Test-SapwoodUiShowInTreeTargetAvailable -Window $Window
    Update-SapwoodExportSubtreeButton -Window $Window
}

function Get-SapwoodPathActionTargetFromFolderDetailsRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Row,

        [Parameter(Mandatory)]
        $ModelLists
    )

    if ($null -eq $Row) {
        return $null
    }

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
    $isFolder = $false
    if ($Row -is [System.Collections.IDictionary]) {
        if ($Row.Contains('IsFolder')) {
            $isFolder = [bool]$Row['IsFolder']
        }
    }
    elseif ($null -ne $Row.PSObject.Properties['IsFolder']) {
        $isFolder = [bool]$Row.IsFolder
    }

    if ($isFolder) {
        $folderIndexRaw = $null
        if ($Row -is [System.Collections.IDictionary]) {
            if (-not $Row.Contains('FolderIndex')) {
                return $null
            }

            $folderIndexRaw = $Row['FolderIndex']
        }
        elseif ($null -eq $Row.PSObject.Properties['FolderIndex']) {
            return $null
        }
        else {
            $folderIndexRaw = $Row.FolderIndex
        }

        [int] $folderIndex = [int]$folderIndexRaw
        if ($folderIndex -lt 0) {
            return $null
        }

        $path = Get-FolderPath -Model $model -Index $folderIndex
        return [pscustomobject]@{
            Path   = $path
            IsFile = $false
        }
    }

    $fileIndexRaw = $null
    if ($Row -is [System.Collections.IDictionary]) {
        if (-not $Row.Contains('FileIndex')) {
            return $null
        }

        $fileIndexRaw = $Row['FileIndex']
    }
    elseif ($null -eq $Row.PSObject.Properties['FileIndex']) {
        return $null
    }
    else {
        $fileIndexRaw = $Row.FileIndex
    }

    [int] $fileIndex = [int]$fileIndexRaw
    if ($fileIndex -lt 0) {
        return $null
    }

    $path = Get-FilePath -Model $model -FileIndex $fileIndex
    return [pscustomobject]@{
        Path   = $path
        IsFile = $true
    }
}

function Update-SapwoodUiPathActionFromFolderTreeSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $selected = $tree.SelectedItem
    if ($selected -isnot [System.Windows.Controls.TreeViewItem]) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $folderIndexRaw = Get-SapwoodTreeItemFolderIndex -Item $selected
    if ($null -eq $folderIndexRaw) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    [int] $folderIndex = [int]$folderIndexRaw
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $ctx.SelectedFolderIndex = $folderIndex
    Update-SapwoodFolderDetailsGrid -Window $Window
    if (Test-SapwoodUiExtensionsTabIsSelected -Window $Window) {
        $null = Update-SapwoodExtensionsGrid -Window $Window -ForceRefresh
    }

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ctx.UiModelLists
    $path = Get-FolderPath -Model $model -Index $folderIndex
    Set-SapwoodUiPathActionTarget -Window $Window -Path $path -IsFile $false
    Set-SapwoodUiShowInTreeTarget -Window $Window -FolderIndex $folderIndex -FileIndex -1
}

function Update-SapwoodUiPathActionFromFolderDetailsSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    if ($null -eq $grid.SelectedItem) {
        return
    }

    $target = Get-SapwoodPathActionTargetFromFolderDetailsRow `
        -Row $grid.SelectedItem `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $target) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    Set-SapwoodUiPathActionTarget -Window $Window -Path $target.Path -IsFile $target.IsFile
    $showTarget = Get-SapwoodShowInTreeTargetFromFolderDetailsRow `
        -Row $grid.SelectedItem `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $showTarget) {
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiShowInTreeTarget `
        -Window $Window `
        -FolderIndex $showTarget.FolderIndex `
        -FileIndex $showTarget.FileIndex
}

function Update-SapwoodUiPathActionFromLargestFilesSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $selected = $grid.SelectedItem
    if ($null -eq $selected) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $path = [string]$selected.Path
    if ([string]::IsNullOrWhiteSpace($path)) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    Set-SapwoodUiPathActionTarget -Window $Window -Path $path -IsFile $true
    $showTarget = Get-SapwoodShowInTreeTargetFromLargestFilesRow `
        -Row $selected `
        -ModelLists (Get-SapwoodWindowUiScanContext -Window $Window).UiModelLists
    if ($null -eq $showTarget) {
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiShowInTreeTarget `
        -Window $Window `
        -FolderIndex $showTarget.FolderIndex `
        -FileIndex $showTarget.FileIndex
}

function Update-SapwoodUiPathActionFromIssuesSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $selected = $issuesGrid.SelectedItem
    if ($null -eq $selected) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $path = [string]$selected.Path
    if ([string]::IsNullOrWhiteSpace($path)) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        return
    }

    $isFile = Test-SapwoodUiExplorerTargetIsFile -Path $path
    Set-SapwoodUiPathActionTarget -Window $Window -Path $path -IsFile $isFile
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $showTarget = Get-SapwoodShowInTreeTargetFromIssuesRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $showTarget) {
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiShowInTreeTarget `
        -Window $Window `
        -FolderIndex $showTarget.FolderIndex `
        -FileIndex $showTarget.FileIndex
}

function Update-SapwoodUiPathActionFromFindSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    $selected = $grid.SelectedItem
    if ($null -eq $selected) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    $target = Get-SapwoodPathActionTargetFromFolderDetailsRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $target) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiPathActionTarget -Window $Window -Path $target.Path -IsFile $target.IsFile
    $showTarget = Get-SapwoodShowInTreeTargetFromFolderDetailsRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $showTarget) {
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiShowInTreeTarget `
        -Window $Window `
        -FolderIndex $showTarget.FolderIndex `
        -FileIndex $showTarget.FileIndex
}

function Set-SapwoodClipboardText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Text,

        [Parameter()]
        [int] $MaxAttempts = 5
    )

    for ($attempt = 0; $attempt -lt $MaxAttempts; $attempt++) {
        try {
            [System.Windows.Clipboard]::SetText($Text)
            return
        }
        catch {
            if ($attempt -ge ($MaxAttempts - 1)) {
                throw
            }

            Start-Sleep -Milliseconds 40
        }
    }
}

function Invoke-SapwoodUiHandleCopyPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $target = Get-SapwoodUiPathActionTarget -Window $Window
    if ($null -eq $target) {
        return [pscustomobject]@{
            Copied  = $false
            Path    = $null
            Message = 'No path is selected.'
        }
    }

    Set-SapwoodClipboardText -Text $target.Path

    if ($TestOverride.ContainsKey('SetClipboardText')) {
        $setter = $TestOverride['SetClipboardText']
        if ($null -ne $setter) {
            & $setter $target.Path
        }
    }

    return [pscustomobject]@{
        Copied  = $true
        Path    = $target.Path
        Message = $null
    }
}

function Get-SapwoodUiActivePathListGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    if (Test-SapwoodUiHelpAboutTabIsSelected -Window $Window) {
        return $null
    }

    if (Test-SapwoodUiExtensionsTabIsSelected -Window $Window) {
        return $null
    }

    if (Test-SapwoodUiLargestFilesTabIsSelected -Window $Window) {
        return Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    }

    if (Test-SapwoodUiIssuesTabIsSelected -Window $Window) {
        return Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    }

    if (Test-SapwoodUiFindTabIsSelected -Window $Window) {
        return Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    }

    if (Test-SapwoodUiKeywordsTabIsSelected -Window $Window) {
        return Get-SapwoodUiKeywordsActiveGrid -Window $Window
    }

    if (Test-SapwoodUiTopFoldersTabIsSelected -Window $Window) {
        return Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    }

    return Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
}

function Get-SapwoodCopyListPathFromGridRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Row,

        [Parameter(Mandatory)]
        [ValidateSet('FolderDetails', 'LargestFiles', 'Issues', 'Find', 'Keywords', 'TopFolders')]
        [string] $GridKind,

        [Parameter()]
        $ModelLists
    )

    if ($null -eq $Row) {
        return $null
    }

    switch ($GridKind) {
        'FolderDetails' {
            if ($null -eq $ModelLists) {
                return $null
            }

            $target = Get-SapwoodPathActionTargetFromFolderDetailsRow `
                -Row $Row `
                -ModelLists $ModelLists
            if ($null -eq $target) {
                return $null
            }

            return [string]$target.Path
        }
        'LargestFiles' {
            $path = [string]$Row.Path
            if ([string]::IsNullOrWhiteSpace($path)) {
                return $null
            }

            return $path
        }
        'Issues' {
            $path = [string]$Row.Path
            if ([string]::IsNullOrWhiteSpace($path)) {
                return $null
            }

            return $path
        }
        'Find' {
            $path = ''
            if ($Row -is [System.Collections.IDictionary]) {
                if ($Row.Contains('Path')) {
                    $path = [string]$Row['Path']
                }
            }
            elseif ($null -ne $Row.PSObject.Properties['Path']) {
                $path = [string]$Row.Path
            }

            if ([string]::IsNullOrWhiteSpace($path)) {
                return $null
            }

            return $path
        }
        'Keywords' {
            $path = ''
            if ($Row -is [System.Collections.IDictionary]) {
                if ($Row.Contains('Path')) {
                    $path = [string]$Row['Path']
                }
            }
            elseif ($null -ne $Row.PSObject.Properties['Path']) {
                $path = [string]$Row.Path
            }

            if ([string]::IsNullOrWhiteSpace($path)) {
                return $null
            }

            return $path
        }
        'TopFolders' {
            $path = ''
            if ($Row -is [System.Collections.IDictionary]) {
                if ($Row.Contains('Path')) {
                    $path = [string]$Row['Path']
                }
            }
            elseif ($null -ne $Row.PSObject.Properties['Path']) {
                $path = [string]$Row.Path
            }

            if ([string]::IsNullOrWhiteSpace($path)) {
                return $null
            }

            return $path
        }
    }
}

function Get-SapwoodCopyListGridKindFromGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Controls.DataGrid] $Grid
    )

    switch ([string]$Grid.Name) {
        'FilesGrid' { return 'LargestFiles' }
        'IssuesGrid' { return 'Issues' }
        'FindGrid' { return 'Find' }
        'KeywordsFoldersGrid' { return 'Keywords' }
        'KeywordsFilesGrid' { return 'Keywords' }
        'TopFoldersGrid' { return 'TopFolders' }
        default { return 'FolderDetails' }
    }
}

function Get-SapwoodDataGridRowsForCopyList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Controls.DataGrid] $Grid
    )

    if ($Grid.SelectedItems.Count -gt 0) {
        $selected = [System.Collections.Generic.HashSet[object]]::new()
        foreach ($item in $Grid.SelectedItems) {
            if ($null -ne $item) {
                $null = $selected.Add($item)
            }
        }

        $ordered = [System.Collections.Generic.List[object]]::new()
        foreach ($item in $Grid.Items) {
            if ($selected.Contains($item)) {
                $null = $ordered.Add($item)
            }
        }

        if ($ordered.Count -eq 0) {
            return @()
        }

        return @($ordered.ToArray())
    }

    $all = [System.Collections.Generic.List[object]]::new()
    foreach ($item in $Grid.Items) {
        if ($null -ne $item) {
            $null = $all.Add($item)
        }
    }

    if ($all.Count -eq 0) {
        return @()
    }

    return @($all.ToArray())
}

function Get-SapwoodCopyListPathsFromWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $grid = Get-SapwoodUiActivePathListGrid -Window $Window
    if ($null -eq $grid) {
        return @()
    }

    $gridKind = Get-SapwoodCopyListGridKindFromGrid -Grid $grid
    $modelLists = $null
    if ($gridKind -eq 'FolderDetails') {
        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        $modelLists = $ctx.UiModelLists
        if ($null -eq $modelLists) {
            return @()
        }
    }

    $paths = [System.Collections.Generic.List[string]]::new()
    foreach ($row in (Get-SapwoodDataGridRowsForCopyList -Grid $grid)) {
        $path = Get-SapwoodCopyListPathFromGridRow `
            -Row $row `
            -GridKind $gridKind `
            -ModelLists $modelLists
        if (-not [string]::IsNullOrWhiteSpace($path)) {
            $null = $paths.Add($path)
        }
    }

    if ($paths.Count -eq 0) {
        return @()
    }

    return [string[]]$paths.ToArray()
}

function Test-SapwoodUiCopyListAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    if (Test-SapwoodUiHelpAboutTabIsSelected -Window $Window) {
        return $false
    }

    if (Test-SapwoodUiExtensionsTabIsSelected -Window $Window) {
        return $false
    }

    return Test-SapwoodUiCsvExportAvailable -Window $Window
}

function Update-SapwoodCopyListButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $copyListButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopyListButton'
    $copyListButton.IsEnabled = Test-SapwoodUiCopyListAvailable -Window $Window
}

function Invoke-SapwoodUiHandleCopyList {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodUiCopyListAvailable -Window $Window)) {
        return [pscustomobject]@{
            Copied      = $false
            LineCount   = 0
            Truncated   = $false
            TotalCount  = 0
            Message     = 'Copy list is not available for the current view.'
            ClipboardText = $null
        }
    }

    $paths = @(Get-SapwoodCopyListPathsFromWindow -Window $Window)
    [int] $totalCount = $paths.Count
    [int] $cap = $script:SapwoodCopyListPathCap
    [bool] $truncated = $false
    $statusMessage = $null

    if ($totalCount -gt $cap) {
        $paths = @($paths[0..($cap - 1)])
        $truncated = $true
        $statusMessage = $script:SapwoodCopyListCapStatusMessage -f $cap, $totalCount
        Set-SapwoodUiStatusText -Window $Window -Text $statusMessage
    }

    $clipboardText = ''
    if ($paths.Count -gt 0) {
        $clipboardText = [string]::Join([Environment]::NewLine, $paths)
        Set-SapwoodClipboardText -Text $clipboardText

        if ($TestOverride.ContainsKey('SetClipboardText')) {
            $setter = $TestOverride['SetClipboardText']
            if ($null -ne $setter) {
                & $setter $clipboardText
            }
        }
    }

    return [pscustomobject]@{
        Copied        = ($paths.Count -gt 0)
        LineCount     = $paths.Count
        Truncated     = $truncated
        TotalCount    = $totalCount
        Message       = $statusMessage
        ClipboardText = $clipboardText
    }
}

function Test-SapwoodUiCopySummaryAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    return Test-SapwoodUiCsvExportAvailable -Window $Window
}

function Update-SapwoodCopySummaryButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $copySummaryButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopySummaryButton'
    $copySummaryButton.IsEnabled = Test-SapwoodUiCopySummaryAvailable -Window $Window
}

function Invoke-SapwoodUiHandleCopySummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodUiCopySummaryAvailable -Window $Window)) {
        return [pscustomobject]@{
            Copied        = $false
            ClipboardText = $null
            Message       = 'Copy summary is not available until scan results exist.'
        }
    }

    $clipboardText = Build-SapwoodCopySummaryText -Window $Window
    Set-SapwoodClipboardText -Text $clipboardText

    if ($TestOverride.ContainsKey('SetClipboardText')) {
        $setter = $TestOverride['SetClipboardText']
        if ($null -ne $setter) {
            & $setter $clipboardText
        }
    }

    return [pscustomobject]@{
        Copied        = $true
        ClipboardText = $clipboardText
        Message       = $null
    }
}

function Invoke-SapwoodUiHandleOpenInExplorer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $target = Get-SapwoodUiPathActionTarget -Window $Window
    if ($null -eq $target) {
        return [pscustomobject]@{
            Invoked = $false
            Result  = $null
            Message = 'No path is selected.'
        }
    }

    $revealOverride = @{}
    if ($TestOverride.ContainsKey('SkipProcessStart')) {
        $revealOverride['SkipProcessStart'] = $TestOverride['SkipProcessStart']
    }
    if ($TestOverride.ContainsKey('ProcessStartCallback')) {
        $revealOverride['ProcessStartCallback'] = $TestOverride['ProcessStartCallback']
    }

    $result = Start-ExplorerReveal -Path $target.Path -IsFile $target.IsFile -TestOverride $revealOverride

    $suppressMessages = [bool]$TestOverride['SuppressExplorerMessages']
    if (-not $suppressMessages) {
        if (-not [string]::IsNullOrEmpty([string]$result.ErrorMessage)) {
            [void] [System.Windows.MessageBox]::Show(
                [string]$result.ErrorMessage,
                'Sapwood',
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Warning
            )
        }
        elseif (-not [string]::IsNullOrEmpty([string]$result.UserNotice)) {
            [void] [System.Windows.MessageBox]::Show(
                [string]$result.UserNotice,
                'Sapwood',
                [System.Windows.MessageBoxButton]::OK,
                [System.Windows.MessageBoxImage]::Information
            )
        }
    }

    return [pscustomobject]@{
        Invoked = $true
        Result  = $result
        Message = $null
    }
}

function Invoke-SapwoodUiHandleFolderDetailsGridActivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $row = $grid.SelectedItem
    if ($null -eq $row) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $isFolder = $false
    if ($row -is [System.Collections.IDictionary]) {
        if ($row.Contains('IsFolder')) {
            $isFolder = [bool]$row['IsFolder']
        }
    }
    elseif ($null -ne $row.PSObject.Properties['IsFolder']) {
        $isFolder = [bool]$row.IsFolder
    }

    if ($isFolder) {
        $folderIndex = Get-SapwoodRowIntProperty -Row $row -Name 'FolderIndex'
        if ($null -eq $folderIndex -or $folderIndex -lt 0) {
            return [pscustomobject]@{
                Handled = $false
            }
        }

        if ($TestOverride.ContainsKey('SelectFolderInTree')) {
            $selectStub = $TestOverride['SelectFolderInTree']
            if ($null -ne $selectStub) {
                & $selectStub -Window $Window -FolderIndex ([int]$folderIndex) -FileIndex -1
            }
        }
        else {
            $null = Select-SapwoodFolderInTree `
                -Window $Window `
                -FolderIndex ([int]$folderIndex) `
                -FileIndex -1
        }

        return [pscustomobject]@{
            Handled       = $true
            Action        = 'SelectInTree'
            FolderIndex   = [int]$folderIndex
            FileIndex     = -1
        }
    }

    Update-SapwoodUiPathActionFromFolderDetailsSelection -Window $Window
    $openResult = Invoke-SapwoodUiHandleOpenInExplorer -Window $Window -TestOverride $TestOverride
    return [pscustomobject]@{
        Handled    = $true
        Action     = 'OpenInExplorer'
        OpenResult = $openResult
    }
}

function Invoke-SapwoodUiHandleIssuesGridActivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $selected = $issuesGrid.SelectedItem
    if ($null -eq $selected) {
        return [pscustomobject]@{
            Handled   = $false
            Navigated = $false
        }
    }

    $path = ''
    if ($selected -is [System.Collections.IDictionary]) {
        if ($selected.Contains('Path')) {
            $path = [string]$selected['Path']
        }
    }
    elseif ($null -ne $selected.PSObject.Properties['Path']) {
        $path = [string]$selected.Path
    }

    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Handled   = $false
            Navigated = $false
        }
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return [pscustomobject]@{
            Handled   = $false
            Navigated = $false
        }
    }

    $resolved = Resolve-SapwoodPathToFolderIndex `
        -ModelLists $ctx.UiModelLists `
        -AbsolutePath $path
    if (-not $resolved.Success) {
        return [pscustomobject]@{
            Handled   = $false
            Navigated = $false
        }
    }

    [int] $folderIndex = [int]$resolved.FolderIndex
    [int] $fileIndex = -1
    if ($null -ne $resolved.FileIndex) {
        $fileIndex = [int]$resolved.FileIndex
    }

    if ($TestOverride.ContainsKey('SelectFolderInTree')) {
        $selectStub = $TestOverride['SelectFolderInTree']
        if ($null -ne $selectStub) {
            & $selectStub -Window $Window -FolderIndex $folderIndex -FileIndex $fileIndex
        }

        return [pscustomobject]@{
            Handled       = $true
            Navigated     = $true
            FolderIndex   = $folderIndex
            FileIndex     = $fileIndex
        }
    }

    $navigateResult = Select-SapwoodFolderInTree `
        -Window $Window `
        -FolderIndex $folderIndex `
        -FileIndex $fileIndex

    return [pscustomobject]@{
        Handled       = $true
        Navigated     = [bool]$navigateResult.Navigated
        FolderIndex   = $folderIndex
        FileIndex     = $fileIndex
        NavigateResult = $navigateResult
    }
}

function Invoke-SapwoodUiHandleLargestFilesGridActivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $row = $grid.SelectedItem
    if ($null -eq $row) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    Update-SapwoodUiPathActionFromLargestFilesSelection -Window $Window
    $openResult = Invoke-SapwoodUiHandleOpenInExplorer -Window $Window -TestOverride $TestOverride
    return [pscustomobject]@{
        Handled    = $true
        Action     = 'OpenInExplorer'
        OpenResult = $openResult
    }
}

function Invoke-SapwoodUiHandleFindGridActivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    $row = $grid.SelectedItem
    if ($null -eq $row) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $isFolder = $false
    if ($row -is [System.Collections.IDictionary]) {
        if ($row.Contains('IsFolder')) {
            $isFolder = [bool]$row['IsFolder']
        }
    }
    elseif ($null -ne $row.PSObject.Properties['IsFolder']) {
        $isFolder = [bool]$row.IsFolder
    }

    if ($isFolder) {
        $folderIndex = Get-SapwoodRowIntProperty -Row $row -Name 'FolderIndex'
        if ($null -eq $folderIndex -or $folderIndex -lt 0) {
            return [pscustomobject]@{
                Handled = $false
            }
        }

        if ($TestOverride.ContainsKey('SelectFolderInTree')) {
            $selectStub = $TestOverride['SelectFolderInTree']
            if ($null -ne $selectStub) {
                & $selectStub -Window $Window -FolderIndex ([int]$folderIndex) -FileIndex -1
            }
        }
        else {
            $null = Select-SapwoodFolderInTree `
                -Window $Window `
                -FolderIndex ([int]$folderIndex) `
                -FileIndex -1
        }

        return [pscustomobject]@{
            Handled       = $true
            Action        = 'SelectInTree'
            FolderIndex   = [int]$folderIndex
            FileIndex     = -1
        }
    }

    Update-SapwoodUiPathActionFromFindSelection -Window $Window
    $openResult = Invoke-SapwoodUiHandleOpenInExplorer -Window $Window -TestOverride $TestOverride
    return [pscustomobject]@{
        Handled    = $true
        Action     = 'OpenInExplorer'
        OpenResult = $openResult
    }
}

function Update-SapwoodIssuesGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $signature = Get-SapwoodIssuesGridSignature `
        -Samples $ctx.UiIssueSamples `
        -CategoryCounts $ctx.UiIssueCategoryCounts `
        -IsTruncated ([bool]$ctx.UiIssuesIsTruncated) `
        -TotalCount ([int]$ctx.UiIssueTotalCount)
    $rows = Get-SapwoodIssuesGridRowsFromSamples -Samples $ctx.UiIssueSamples
    $rows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $issuesGrid -Rows $rows

    $changed = Set-SapwoodGridItemsSourceIfChanged `
        -Grid $issuesGrid `
        -Signature $signature `
        -Rows $rows `
        -Context $ctx `
        -SignatureKey 'LastIssuesSignature'

    Update-SapwoodIssuesTruncationBanner -Window $Window
    if ($changed) {
        Update-SapwoodIssuesPathDetail -Window $Window
        Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $issuesGrid
    }
}

function Invoke-SapwoodShowOpenFolderDialog {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Owner,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('OpenFolderDialogResult')) {
        $mockResult = $TestOverride['OpenFolderDialogResult']
        if ($null -eq $mockResult) {
            return $null
        }

        if ($mockResult -is [hashtable]) {
            if (-not [bool]$mockResult['Accepted']) {
                return $null
            }

            return [string]$mockResult['FolderPath']
        }

        return [string]$mockResult
    }

    $dialog = [Microsoft.Win32.OpenFolderDialog]::new()
    $dialog.Title = 'Select folder to scan'
    $dialog.Multiselect = $false

    $accepted = $false
    if ($null -ne $Owner) {
        $accepted = [bool]$dialog.ShowDialog($Owner)
    }
    else {
        $accepted = [bool]$dialog.ShowDialog()
    }

    if (-not $accepted) {
        return $null
    }

    return [string]$dialog.FolderName
}

function Set-SapwoodUiScanRootValidationFeedback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [AllowNull()]
        $ValidationResult
    )

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'

    if ($null -eq $ValidationResult -or $ValidationResult.IsValid) {
        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        if ([byte]$ctx.ScanState -eq $script:SapwoodScanState_FailedBeforeStart) {
            $null = Invoke-SapwoodUiTransitionScanState `
                -Window $Window `
                -Event $script:SapwoodScanStateEvent_ValidationSucceeded
        }
        else {
            Update-SapwoodUiScanStatePresentation -Window $Window
        }

        $issuesGrid.ItemsSource = @()
        Update-SapwoodIssuesPathDetail -Window $Window
        Update-SapwoodIssuesTruncationBanner -Window $Window
        return
    }

    $null = Invoke-SapwoodUiTransitionScanState `
        -Window $Window `
        -Event $script:SapwoodScanStateEvent_RootValidationFailed `
        -StatusDetailMessage ([string]$ValidationResult.Message)

    $issueRows = @()
    if ($null -ne $ValidationResult.IssueCategory) {
        $categoryName = Get-SapwoodIssueCategoryDisplayName -Category ([byte]$ValidationResult.IssueCategory)
        $issueRows += [pscustomobject]@{
            Timestamp = ''
            Category  = $categoryName
            Operation = 'ValidateRoot'
            Path      = [string]$ValidationResult.NormalizedPath
            Message   = [string]$ValidationResult.Message
        }
    }

    $issuesGrid.ItemsSource = $issueRows
    Update-SapwoodIssuesPathDetail -Window $Window
    Update-SapwoodIssuesTruncationBanner -Window $Window
}

function Invoke-SapwoodUiHandleBrowseForScanRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RootPathTextBox'
    $selectedPath = Invoke-SapwoodShowOpenFolderDialog -Owner $Window -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($selectedPath)) {
        return
    }

    $rootPathTextBox.Text = $selectedPath
}

function Invoke-SapwoodUiHandleScanRootValidation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [string] $RootPath,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if (Test-SapwoodUiScanStateRequiresDiscardConfirm -ScanState ([byte]$ctx.ScanState)) {
        $TestOverride['DiscardConfirmPromptRequested'] = $true
        $confirmed = Invoke-SapwoodUiPromptDiscardScanResults -TestOverride $TestOverride
        if (-not $confirmed) {
            return $null
        }

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $Window `
            -Event $script:SapwoodScanStateEvent_ConfirmDiscardResults
    }

    $validationParams = @{
        RootPath = $RootPath
    }
    if ($TestOverride.ContainsKey('ValidateScanRoot')) {
        $validationParams['TestOverride'] = $TestOverride['ValidateScanRoot']
    }

    $validation = Invoke-SapwoodValidateScanRoot @validationParams
    Set-SapwoodUiScanRootValidationFeedback -Window $Window -ValidationResult $validation
    return $validation
}

function Initialize-SapwoodUiMainWindowShortcutHandlerRefs {
    if ($null -ne $script:SapwoodUiMainWindowShortcutHandlerRefs) {
        return
    }

    $script:SapwoodUiMainWindowShortcutHandlerRefs = @{
        StartScan      = ${function:Invoke-SapwoodUiHandleScan}
        CancelScan     = ${function:Invoke-SapwoodUiHandleCancelScan}
        CopyPath       = ${function:Invoke-SapwoodUiHandleCopyPath}
        OpenInExplorer = ${function:Invoke-SapwoodUiHandleOpenInExplorer}
        ShowInTree     = ${function:Invoke-SapwoodUiHandleShowInTree}
    }
}

function Test-SapwoodUiMainWindowKeyboardShortcutFocusAllowed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $focused = [System.Windows.Input.Keyboard]::FocusedElement
    if ($null -eq $focused) {
        return $true
    }

    $focusWindow = [System.Windows.Window]::GetWindow($focused)
    if ($null -eq $focusWindow) {
        return $true
    }

    return [object]::ReferenceEquals($focusWindow, $Window)
}

function Invoke-SapwoodUiTryFocusFindTextBox {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $findBox = $Window.FindName('FindTextBox')
    if ($null -eq $findBox) {
        return $false
    }

    $focusedElement = [System.Windows.Input.Keyboard]::Focus($findBox)
    if ($null -eq $focusedElement) {
        return $false
    }

    $findBox.SelectAll()
    return $true
}

function Invoke-SapwoodUiHandleMainWindowPreviewKeyDown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(ParameterSetName = 'Event')]
        [System.Windows.Input.KeyEventArgs] $KeyEventArgs,

        [Parameter(ParameterSetName = 'Key', Mandatory)]
        [System.Windows.Input.Key] $Key,

        [Parameter(ParameterSetName = 'Key')]
        [System.Windows.Input.ModifierKeys] $KeyboardModifiers = [System.Windows.Input.ModifierKeys]::None,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodUiMainWindowKeyboardShortcutFocusAllowed -Window $Window)) {
        return $false
    }

    if ($PSCmdlet.ParameterSetName -eq 'Event') {
        $Key = $KeyEventArgs.Key
        # KeyEventArgs has no KeyboardModifiers member. A missing property is $null,
        # and assigning that to this [ModifierKeys] parameter exits the dispatcher frame.
        $KeyboardModifiers = [System.Windows.Input.ModifierKeys]::None
        $keyboardDevice = $KeyEventArgs.KeyboardDevice
        if ($null -ne $keyboardDevice) {
            $eventModifiers = $keyboardDevice.Modifiers
            if ($null -ne $eventModifiers) {
                $KeyboardModifiers = $eventModifiers
            }
        }
    }

    $controlMask = [System.Windows.Input.ModifierKeys]::Control
    $shiftMask = [System.Windows.Input.ModifierKeys]::Shift
    $hasControl = ($KeyboardModifiers -band $controlMask) -eq $controlMask
    $hasShift = ($KeyboardModifiers -band $shiftMask) -eq $shiftMask

    Initialize-SapwoodUiMainWindowShortcutHandlerRefs
    $handlers = $script:SapwoodUiMainWindowShortcutHandlerRefs

    switch ($Key) {
        ([System.Windows.Input.Key]::F5) {
            $scanButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ScanButton'
            if (-not $scanButton.IsEnabled) {
                return $false
            }

            & $handlers.StartScan -Window $Window -TestOverride $TestOverride | Out-Null
            return $true
        }
        ([System.Windows.Input.Key]::Escape) {
            $cancelButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CancelButton'
            if (-not $cancelButton.IsEnabled) {
                return $false
            }

            & $handlers.CancelScan -Window $Window
            return $true
        }
        ([System.Windows.Input.Key]::F) {
            if (-not $hasControl -or $hasShift) {
                return $false
            }

            return (Invoke-SapwoodUiTryFocusFindTextBox -Window $Window)
        }
        ([System.Windows.Input.Key]::E) {
            if (-not $hasControl -or $hasShift) {
                return $false
            }

            $openInExplorerButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'OpenInExplorerButton'
            if (-not $openInExplorerButton.IsEnabled) {
                return $false
            }

            & $handlers.OpenInExplorer -Window $Window -TestOverride $TestOverride | Out-Null
            return $true
        }
        ([System.Windows.Input.Key]::T) {
            if (-not $hasControl -or $hasShift) {
                return $false
            }

            $showInTreeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ShowInTreeButton'
            if (-not $showInTreeButton.IsEnabled) {
                return $false
            }

            & $handlers.ShowInTree -Window $Window
            return $true
        }
        ([System.Windows.Input.Key]::C) {
            if (-not $hasControl -or -not $hasShift) {
                return $false
            }

            $copyPathButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopyPathButton'
            if (-not $copyPathButton.IsEnabled) {
                return $false
            }

            & $handlers.CopyPath -Window $Window -TestOverride $TestOverride | Out-Null
            return $true
        }
        default {
            return $false
        }
    }
}

function Invoke-SapwoodRegisterMainWindowEventHandlers {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RootPathTextBox'
    $browseButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'BrowseButton'
    $scanButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ScanButton'
    $cancelButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CancelButton'

    $browseScanRoot = ${function:Invoke-SapwoodUiHandleBrowseForScanRoot}
    $startScan = ${function:Invoke-SapwoodUiHandleScan}
    $cancelScan = ${function:Invoke-SapwoodUiHandleCancelScan}
    $closeScan = ${function:Close-SapwoodUiHostedScan}

    $browseHandler = {
        param($Sender, $EventArgs)
        & $browseScanRoot -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $browseButton.Add_Click($browseHandler)

    $recentPathsComboBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RecentPathsComboBox'
    $applyRecentPath = ${function:Invoke-SapwoodUiHandleRecentScanRootSelection}
    $recentSelectionHandler = {
        param($Sender, $EventArgs)
        & $applyRecentPath -Window $Window
    }.GetNewClosure()
    $recentPathsComboBox.Add_SelectionChanged($recentSelectionHandler)

    $scanHandler = {
        param($Sender, $EventArgs)
        & $startScan -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $scanButton.Add_Click($scanHandler)

    $cancelHandler = {
        param($Sender, $EventArgs)
        & $cancelScan -Window $Window
    }.GetNewClosure()
    $cancelButton.Add_Click($cancelHandler)

    $summaryIssuesButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryIssuesButton'
    $selectIssuesTab = ${function:Invoke-SapwoodUiSelectIssuesTab}
    $summaryIssuesHandler = {
        param($Sender, $EventArgs)
        & $selectIssuesTab -Window $Window
    }.GetNewClosure()
    $summaryIssuesButton.Add_Click($summaryIssuesHandler)

    $detailTabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $refreshLargestFiles = ${function:Update-SapwoodLargestFilesGrid}
    $refreshIssuesGrid = ${function:Update-SapwoodIssuesGrid}
    $testLargestFilesTab = ${function:Test-SapwoodUiLargestFilesTabIsSelected}
    $testIssuesTab = ${function:Test-SapwoodUiIssuesTabIsSelected}
    $testHelpAboutTab = ${function:Test-SapwoodUiHelpAboutTabIsSelected}
    $refreshHelpAbout = ${function:Update-SapwoodHelpAboutPresentation}
    $testExtensionsTab = ${function:Test-SapwoodUiExtensionsTabIsSelected}
    $refreshExtensions = ${function:Update-SapwoodExtensionsGrid}
    $testFindTab = ${function:Test-SapwoodUiFindTabIsSelected}
    $updateFindPathAction = ${function:Update-SapwoodUiPathActionFromFindSelection}
    $testKeywordsTab = ${function:Test-SapwoodUiKeywordsTabIsSelected}
    $updateKeywordsPathAction = ${function:Update-SapwoodUiPathActionFromKeywordsSelection}
    $testTopFoldersTab = ${function:Test-SapwoodUiTopFoldersTabIsSelected}
    $refreshTopFolders = ${function:Update-SapwoodTopFoldersGrid}
    $updateTopFoldersPathAction = ${function:Update-SapwoodUiPathActionFromTopFoldersSelection}
    $updatePathActionButtons = ${function:Update-SapwoodPathActionButtons}
    $updateCopyListButton = ${function:Update-SapwoodCopyListButton}
    $tabSelectionHandler = {
        param($Sender, $EventArgs)
        if (& $testLargestFilesTab -Window $Window) {
            & $refreshLargestFiles -Window $Window -ForceRefresh:$true
        }
        elseif (& $testIssuesTab -Window $Window) {
            & $refreshIssuesGrid -Window $Window
        }
        elseif (& $testHelpAboutTab -Window $Window) {
            & $refreshHelpAbout -Window $Window
        }
        elseif (& $testExtensionsTab -Window $Window) {
            & $refreshExtensions -Window $Window -ForceRefresh:$true
        }
        elseif (& $testFindTab -Window $Window) {
            & $updateFindPathAction -Window $Window
            & $updatePathActionButtons -Window $Window
        }
        elseif (& $testKeywordsTab -Window $Window) {
            & $updateKeywordsPathAction -Window $Window
            & $updatePathActionButtons -Window $Window
        }
        elseif (& $testTopFoldersTab -Window $Window) {
            & $refreshTopFolders -Window $Window -ForceRefresh:$true
            & $updateTopFoldersPathAction -Window $Window
            & $updatePathActionButtons -Window $Window
        }

        & $updateCopyListButton -Window $Window
    }.GetNewClosure()
    $detailTabControl.Add_SelectionChanged($tabSelectionHandler)

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $updateIssuePathDetail = ${function:Update-SapwoodIssuesPathDetail}
    $updateIssuesPathAction = ${function:Update-SapwoodUiPathActionFromIssuesSelection}
    $issuesSelectionHandler = {
        param($Sender, $EventArgs)
        & $updateIssuePathDetail -Window $Window
        & $updateIssuesPathAction -Window $Window
        & $updatePathActionButtons -Window $Window
    }.GetNewClosure()
    $issuesGrid.Add_SelectionChanged($issuesSelectionHandler)
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $issuesGrid

    $folderTree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $updateTreePathAction = ${function:Update-SapwoodUiPathActionFromFolderTreeSelection}
    $treeSelectionHandler = {
        param($Sender, $EventArgs)
        & $updateTreePathAction -Window $Window
        & $updatePathActionButtons -Window $Window
    }.GetNewClosure()
    $folderTree.Add_SelectedItemChanged($treeSelectionHandler)

    $folderDetailsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $updateFolderDetailsPathAction = ${function:Update-SapwoodUiPathActionFromFolderDetailsSelection}
    $folderDetailsSelectionHandler = {
        param($Sender, $EventArgs)
        & $updateFolderDetailsPathAction -Window $Window
        & $updatePathActionButtons -Window $Window
    }.GetNewClosure()
    $folderDetailsGrid.Add_SelectionChanged($folderDetailsSelectionHandler)

    $folderDetailsActivate = ${function:Invoke-SapwoodUiHandleFolderDetailsGridActivate}
    $folderDetailsDoubleClickHandler = {
        param($Sender, $EventArgs)
        & $folderDetailsActivate -Window $Window -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $folderDetailsGrid.Add_MouseDoubleClick($folderDetailsDoubleClickHandler)

    $folderDetailsKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter) {
            return
        }

        $activateResult = & $folderDetailsActivate -Window $Window -TestOverride $TestOverride
        if ($activateResult.Handled) {
            $EventArgs.Handled = $true
        }
    }.GetNewClosure()
    $folderDetailsGrid.Add_PreviewKeyDown($folderDetailsKeyHandler)
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $folderDetailsGrid

    $issuesGridActivate = ${function:Invoke-SapwoodUiHandleIssuesGridActivate}
    $issuesDoubleClickHandler = {
        param($Sender, $EventArgs)
        & $issuesGridActivate -Window $Window -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $issuesGrid.Add_MouseDoubleClick($issuesDoubleClickHandler)

    $issuesKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter) {
            return
        }

        $activateResult = & $issuesGridActivate -Window $Window -TestOverride $TestOverride
        if ($activateResult.Handled) {
            $EventArgs.Handled = $true
        }
    }.GetNewClosure()
    $issuesGrid.Add_PreviewKeyDown($issuesKeyHandler)

    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $updateLargestFilesPathAction = ${function:Update-SapwoodUiPathActionFromLargestFilesSelection}
    $filesSelectionHandler = {
        param($Sender, $EventArgs)
        & $updateLargestFilesPathAction -Window $Window
        & $updatePathActionButtons -Window $Window
    }.GetNewClosure()
    $filesGrid.Add_SelectionChanged($filesSelectionHandler)
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $filesGrid

    $largestFilesGridActivate = ${function:Invoke-SapwoodUiHandleLargestFilesGridActivate}
    $filesDoubleClickHandler = {
        param($Sender, $EventArgs)
        & $largestFilesGridActivate -Window $Window -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $filesGrid.Add_MouseDoubleClick($filesDoubleClickHandler)

    $filesKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter) {
            return
        }

        $activateResult = & $largestFilesGridActivate -Window $Window -TestOverride $TestOverride
        if ($activateResult.Handled) {
            $EventArgs.Handled = $true
        }
    }.GetNewClosure()
    $filesGrid.Add_PreviewKeyDown($filesKeyHandler)

    $extensionsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsGrid'
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $extensionsGrid
    $extensionsScopeCombo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsScopeComboBox'
    $extensionsScopeChanged = ${function:Invoke-SapwoodUiHandleExtensionsScopeChanged}
    $extensionsScopeHandler = {
        param($Sender, $EventArgs)
        & $extensionsScopeChanged -Window $Window
    }.GetNewClosure()
    $extensionsScopeCombo.Add_SelectionChanged($extensionsScopeHandler)
    $extensionsSummarizeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsSummarizeButton'
    $extensionsSummarize = ${function:Invoke-SapwoodUiHandleExtensionsSummarize}
    $extensionsSummarizeHandler = {
        param($Sender, $EventArgs)
        & $extensionsSummarize -Window $Window
    }.GetNewClosure()
    $extensionsSummarizeButton.Add_Click($extensionsSummarizeHandler)

    $findButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindButton'
    $runFind = ${function:Invoke-SapwoodUiRunFind}
    $findClickHandler = {
        param($Sender, $EventArgs)
        & $runFind -Window $Window
    }.GetNewClosure()
    $findButton.Add_Click($findClickHandler)

    $findTextBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindTextBox'
    $findKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter -and
            $EventArgs.Key -ne [System.Windows.Input.Key]::Return) {
            return
        }

        & $runFind -Window $Window
        $EventArgs.Handled = $true
    }.GetNewClosure()
    $findTextBox.Add_KeyDown($findKeyHandler)

    $findGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $findGrid
    $updateFindPathAction = ${function:Update-SapwoodUiPathActionFromFindSelection}
    $findSelectionHandler = {
        param($Sender, $EventArgs)
        & $updateFindPathAction -Window $Window
        & $updatePathActionButtons -Window $Window
    }.GetNewClosure()
    $findGrid.Add_SelectionChanged($findSelectionHandler)

    $findGridActivate = ${function:Invoke-SapwoodUiHandleFindGridActivate}
    $findDoubleClickHandler = {
        param($Sender, $EventArgs)
        & $findGridActivate -Window $Window -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $findGrid.Add_MouseDoubleClick($findDoubleClickHandler)

    $findKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter) {
            return
        }

        $activateResult = & $findGridActivate -Window $Window -TestOverride $TestOverride
        if ($activateResult.Handled) {
            $EventArgs.Handled = $true
        }
    }.GetNewClosure()
    $findGrid.Add_PreviewKeyDown($findKeyHandler)

    Register-SapwoodKeywordsTabEventHandlers -Window $Window -TestOverride $TestOverride

    $topFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $topFoldersGrid
    $updateTopFoldersPathAction = ${function:Update-SapwoodUiPathActionFromTopFoldersSelection}
    $topFoldersSelectionHandler = {
        param($Sender, $EventArgs)
        & $updateTopFoldersPathAction -Window $Window
        & $updatePathActionButtons -Window $Window
    }.GetNewClosure()
    $topFoldersGrid.Add_SelectionChanged($topFoldersSelectionHandler)

    $topFoldersActivate = ${function:Invoke-SapwoodUiHandleTopFoldersGridActivate}
    $topFoldersDoubleClickHandler = {
        param($Sender, $EventArgs)
        & $topFoldersActivate -Window $Window -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $topFoldersGrid.Add_MouseDoubleClick($topFoldersDoubleClickHandler)

    $topFoldersKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter) {
            return
        }

        $activateResult = & $topFoldersActivate -Window $Window -TestOverride $TestOverride
        if ($activateResult.Handled) {
            $EventArgs.Handled = $true
        }
    }.GetNewClosure()
    $topFoldersGrid.Add_PreviewKeyDown($topFoldersKeyHandler)

    $topFoldersScopeCombo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersScopeComboBox'
    $topFoldersScopeChanged = ${function:Invoke-SapwoodUiHandleTopFoldersScopeChanged}
    $topFoldersScopeHandler = {
        param($Sender, $EventArgs)
        & $topFoldersScopeChanged -Window $Window
    }.GetNewClosure()
    $topFoldersScopeCombo.Add_SelectionChanged($topFoldersScopeHandler)

    $topFoldersRefreshButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersRefreshButton'
    $refreshTopFoldersOnDemand = ${function:Invoke-SapwoodUiRefreshTopFolders}
    $topFoldersRefreshHandler = {
        param($Sender, $EventArgs)
        & $refreshTopFoldersOnDemand -Window $Window
    }.GetNewClosure()
    $topFoldersRefreshButton.Add_Click($topFoldersRefreshHandler)

    $copyPathHandler = ${function:Invoke-SapwoodUiHandleCopyPath}
    $openExplorerHandler = ${function:Invoke-SapwoodUiHandleOpenInExplorer}
    $copyPathButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopyPathButton'
    $openInExplorerButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'OpenInExplorerButton'
    $copyPathClickHandler = {
        param($Sender, $EventArgs)
        & $copyPathHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $copyPathButton.Add_Click($copyPathClickHandler)

    $copyListHandler = ${function:Invoke-SapwoodUiHandleCopyList}
    $copyListButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopyListButton'
    $copyListClickHandler = {
        param($Sender, $EventArgs)
        & $copyListHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $copyListButton.Add_Click($copyListClickHandler)

    $copySummaryHandler = ${function:Invoke-SapwoodUiHandleCopySummary}
    $copySummaryButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CopySummaryButton'
    $copySummaryClickHandler = {
        param($Sender, $EventArgs)
        & $copySummaryHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $copySummaryButton.Add_Click($copySummaryClickHandler)

    $openExplorerClickHandler = {
        param($Sender, $EventArgs)
        & $openExplorerHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $openInExplorerButton.Add_Click($openExplorerClickHandler)

    $showInTreeHandler = ${function:Invoke-SapwoodUiHandleShowInTree}
    $showInTreeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ShowInTreeButton'
    $showInTreeClickHandler = {
        param($Sender, $EventArgs)
        & $showInTreeHandler -Window $Window
    }.GetNewClosure()
    $showInTreeButton.Add_Click($showInTreeClickHandler)

    $exportCsvHandler = ${function:Invoke-SapwoodUiHandleExportCsv}
    $exportCsvButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExportCsvButton'
    $exportCsvClickHandler = {
        param($Sender, $EventArgs)
        & $exportCsvHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $exportCsvButton.Add_Click($exportCsvClickHandler)

    $exportSubtreeHandler = ${function:Invoke-SapwoodUiHandleExportSubtree}
    $exportSubtreeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExportSubtreeButton'
    $exportSubtreeClickHandler = {
        param($Sender, $EventArgs)
        & $exportSubtreeHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $exportSubtreeButton.Add_Click($exportSubtreeClickHandler)

    $saveSnapshotHandler = ${function:Invoke-SapwoodUiHandleSaveSnapshot}
    $saveSnapshotButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SaveSnapshotButton'
    $saveSnapshotClickHandler = {
        param($Sender, $EventArgs)
        & $saveSnapshotHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $saveSnapshotButton.Add_Click($saveSnapshotClickHandler)

    $openCompare = ${function:Show-SapwoodCompareWindow}
    $compareSnapshotsButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareSnapshotsButton'
    $compareSnapshotsClickHandler = {
        param($Sender, $EventArgs)
        & $openCompare -OwnerWindow $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $compareSnapshotsButton.Add_Click($compareSnapshotsClickHandler)

    $saveDiagnosticsHandler = ${function:Invoke-SapwoodUiHandleSaveDiagnosticsDump}
    $saveDiagnosticsButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SaveDiagnosticsDumpButton'
    $saveDiagnosticsClickHandler = {
        param($Sender, $EventArgs)
        & $saveDiagnosticsHandler -Window $Window -TestOverride $TestOverride
    }.GetNewClosure()
    $saveDiagnosticsButton.Add_Click($saveDiagnosticsClickHandler)

    Update-SapwoodPathActionButtons -Window $Window
    Update-SapwoodExportCsvButton -Window $Window
    Update-SapwoodExportSubtreeButton -Window $Window
    Update-SapwoodSaveSnapshotButton -Window $Window
    Update-SapwoodCopyListButton -Window $Window
    Update-SapwoodCopySummaryButton -Window $Window

    $mainWindowPreviewKeyHandler = ${function:Invoke-SapwoodUiHandleMainWindowPreviewKeyDown}
    $previewKeyDownHandler = {
        param($Sender, $EventArgs)
        $handled = & $mainWindowPreviewKeyHandler -Window $Window -KeyEventArgs $EventArgs -TestOverride $TestOverride
        if ($handled) {
            $EventArgs.Handled = $true
        }
    }.GetNewClosure()
    $Window.Add_PreviewKeyDown($previewKeyDownHandler)

    $closeWindow = ${function:Invoke-SapwoodWindowClosing}
    $closingHandler = {
        param($Sender, $EventArgs)
        & $closeWindow -Window $Sender -CancelEventArgs $EventArgs -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $Window.Add_Closing($closingHandler)
}

function Copy-SapwoodCompactModelLists {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Source
    )

    $template = New-SapwoodCompactModel -RootFolderName '.'
    $copy = @{}
    foreach ($property in $template.PSObject.Properties) {
        $name = [string]$property.Name
        $sourceList = $property.Value
        if ($null -ne $Source) {
            if ($Source -is [System.Collections.IDictionary] -and $Source.Contains($name) -and $null -ne $Source[$name]) {
                $sourceList = $Source[$name]
            }
            elseif ($null -ne $Source.PSObject.Properties[$name] -and $null -ne $Source.$name) {
                $sourceList = $Source.$name
            }
        }

        $cloned = [System.Activator]::CreateInstance($sourceList.GetType())
        foreach ($item in $sourceList) {
            $null = $cloned.Add($item)
        }

        $copy[$name] = $cloned
    }

    return $copy
}

function Get-SapwoodUiEventForWorkerTerminal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    if ($ScanState -eq $script:SapwoodScanState_Completed) {
        return $script:SapwoodScanStateEvent_WorkerCompletedClean
    }

    if ($ScanState -eq $script:SapwoodScanState_CompletedWithIssues) {
        return $script:SapwoodScanStateEvent_WorkerCompletedWithIssues
    }

    if ($ScanState -eq $script:SapwoodScanState_CancelledPartial) {
        return $script:SapwoodScanStateEvent_WorkerCancelled
    }

    if ($ScanState -eq $script:SapwoodScanState_FailedPartial) {
        return $script:SapwoodScanStateEvent_WorkerFailedPartial
    }

    if ($ScanState -eq $script:SapwoodScanState_FailedBeforeStart) {
        return $script:SapwoodScanStateEvent_WorkerStartFailed
    }

    return $null
}

function Complete-SapwoodUiHostedScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    Stop-SapwoodUiQueueDrainTimer -Window $Window
    $session = $ctx.WorkerSession
    if ($null -eq $session) {
        return
    }

    $output = @()
    if ($null -ne $session.PowerShell -and $null -ne $session.Handle) {
        try {
            $output = @($session.PowerShell.EndInvoke($session.Handle))
        }
        catch {
            $output = @()
        }
    }

    if ($null -ne $session.PowerShell) {
        try {
            $session.PowerShell.Dispose()
        }
        catch {
            # Teardown: a dispose failure must not stop the runspace and cancellation cleanup that follow.
        }

        $session.PowerShell = $null
    }

    if ($null -ne $session.Runspace) {
        try {
            if ($session.Runspace.RunspaceStateInfo.State -eq [System.Management.Automation.Runspaces.RunspaceState]::Opened) {
                $session.Runspace.Close()
            }
        }
        catch {
            # Teardown: the runspace may already be faulted, and Dispose below still runs.
        }

        try {
            $session.Runspace.Dispose()
        }
        catch {
            # Teardown: the reference is dropped on the next line either way.
        }

        $session.Runspace = $null
    }

    if ($null -ne $ctx.CancellationSource) {
        try {
            $ctx.CancellationSource.Dispose()
        }
        catch {
            # Teardown: disposing the cancellation source is best effort.
        }

        $ctx.CancellationSource = $null
    }

    $ctx.WorkerSession = $null
    $ctx.ResultQueue = $null
    $ctx.WorkerModelLists = $null

    $terminalEvent = $null
    if ($output.Count -gt 0 -and $null -ne $output[-1].PSObject.Properties['ScanState']) {
        $terminalEvent = Get-SapwoodUiEventForWorkerTerminal -ScanState ([byte]$output[-1].ScanState)
    }
    elseif ([byte]$ctx.ScanState -eq $script:SapwoodScanState_Cancelling) {
        $terminalEvent = $script:SapwoodScanStateEvent_WorkerCancelled
    }

    if (-not [string]::IsNullOrEmpty($terminalEvent)) {
        $null = Invoke-SapwoodUiTransitionScanState -Window $Window -Event $terminalEvent
    }
}

function Start-SapwoodUiHostedScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [string] $RootPath,

        [Parameter()]
        [hashtable] $TestOverride = @{},

        [Parameter()]
        [long] $MaxFileRecords = 2000000,

        [Parameter()]
        [int] $MaxWorkingSetMiB = 1536
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -ne $ctx.WorkerSession) {
        return [pscustomobject]@{
            Started = $false
            Blocked = $true
            Reason  = 'WorkerActive'
            ScanId  = $ctx.ScanId
        }
    }

    $scanId = [guid]::NewGuid().ToString()
    if ($null -eq $ctx.UiModelLists) {
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
    }

    $workerLists = Copy-SapwoodCompactModelLists -Source $ctx.UiModelLists
    $queue = New-SapwoodScanResultQueue
    $cts = [System.Threading.CancellationTokenSource]::new()

    $workerParams = @{
        RootPath             = $RootPath
        ResultQueue          = $queue
        CancellationToken    = $cts.Token
        ModelLists           = $workerLists
        AllocationCapability = [bool]$script:SapwoodAllocationCapability
        MaxFileRecords       = $MaxFileRecords
        MaxWorkingSetMiB     = $MaxWorkingSetMiB
    }
    if ($TestOverride.ContainsKey('WorkerPipelineScript') -and -not [string]::IsNullOrEmpty([string]$TestOverride['WorkerPipelineScript'])) {
        $workerParams['WorkerPipelineScript'] = [string]$TestOverride['WorkerPipelineScript']
    }

    if ($TestOverride.ContainsKey('ScriptPath')) {
        $workerParams['ScriptPath'] = [string]$TestOverride['ScriptPath']
    }

    try {
        $session = Start-SapwoodScanWorker @workerParams
    }
    catch {
        try {
            $cts.Dispose()
        }
        catch {
            # The worker failed to start and the catch below reports that; disposing the source must not mask it.
        }

        $message = $_.Exception.Message
        if ([string]::IsNullOrEmpty($message)) {
            $message = 'Scan worker could not be started.'
        }

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $Window `
            -Event $script:SapwoodScanStateEvent_WorkerStartFailed `
            -StatusDetailMessage $message

        return [pscustomobject]@{
            Started = $false
            Blocked = $false
            Reason  = 'WorkerStartFailed'
            ScanId  = $null
            Message = $message
        }
    }

    $ctx.ScanId = $scanId
    $ctx.CancellationSource = $cts
    $ctx.ResultQueue = $queue
    $ctx.WorkerSession = $session
    $ctx.WorkerModelLists = $workerLists
    $ctx.BeginStopIssued = $false
    $ctx.DrainStash = $null
    $ctx.UiIssueSamples = [System.Collections.Generic.List[hashtable]]::new()
    $ctx.LastHeapSnapshot = $null
    $ctx.UiExtensionRollupBytes = $null
    $ctx.UiExtensionRollupCounts = $null
    $ctx.UiExtensionRollupTruncated = $false
    $ctx.ExtensionsManualSummarizeScope = ''
    $ctx.ExtensionsManualSummarizeFolderIndex = -1
    $ctx['LastFilesSignature'] = $null
    $ctx['LastExtensionsSignature'] = $null
    $ctx.SelectedFolderIndex = 0
    $ctx.ActiveScanRootPath = [string]$RootPath

    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $filesGrid.ItemsSource = @()

    $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesGrid'
    $issuesGrid.ItemsSource = @()

    $extensionsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsGrid'
    $extensionsGrid.ItemsSource = @()
    $ctx.FindHasRun = $false
    $ctx.FindIsCapped = $false
    $ctx.FindTerm = ''
    $findGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    $findGrid.ItemsSource = @()
    Update-SapwoodFindTabPresentation -Window $Window
    Clear-SapwoodUiKeywordsResults -Window $Window
    $ctx.TopFoldersOpenFolderIndex = -1
    $topFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    $topFoldersGrid.ItemsSource = @()
    $topFoldersBanner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersBannerText'
    $topFoldersBanner.Text = ''
    $topFoldersBanner.Visibility = [System.Windows.Visibility]::Collapsed
    Update-SapwoodTopFoldersTabPresentation -Window $Window
    Reset-SapwoodDataGridSortState -Window $Window
    $ctx.UiIssueTotalCount = 0
    $ctx.UiIssueCategoryCounts = @{}
    $ctx.UiIssuesIsTruncated = $false
    $ctx.UiIssuesMaxSampleSize = $script:SapwoodIssueSampleCap
    $ctx['LastIssuesSignature'] = $null
    $summaryIssuesText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryIssuesText'
    $summaryIssuesText.Text = '0'
    Update-SapwoodIssuesPathDetail -Window $Window
    Update-SapwoodIssuesTruncationBanner -Window $Window

    Invoke-SapwoodUiCaptureScanIdentityForScanStart -Window $Window

    $null = Invoke-SapwoodUiTransitionScanState `
        -Window $Window `
        -Event $script:SapwoodScanStateEvent_ScanStarted

    Start-SapwoodUiQueueDrainTimer -Window $Window | Out-Null

    return [pscustomobject]@{
        Started = $true
        Blocked = $false
        Reason  = 'Started'
        ScanId  = $scanId
        Session = $session
    }
}

function Stop-SapwoodUiQueueDrainTimer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -ne $ctx.DrainTimer) {
        try {
            $ctx.DrainTimer.Stop()
        }
        catch {
            # Teardown: the timer reference is dropped on the next line whether or not it stops cleanly.
        }

        $ctx.DrainTimer = $null
    }
}

function Start-SapwoodUiQueueDrainTimer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [int] $IntervalMilliseconds = $script:SapwoodQueueDrainIntervalDefaultMs
    )

    if ($IntervalMilliseconds -lt $script:SapwoodQueueDrainIntervalMinMs) {
        $IntervalMilliseconds = $script:SapwoodQueueDrainIntervalMinMs
    }
    elseif ($IntervalMilliseconds -gt $script:SapwoodQueueDrainIntervalMaxMs) {
        $IntervalMilliseconds = $script:SapwoodQueueDrainIntervalMaxMs
    }

    Stop-SapwoodUiQueueDrainTimer -Window $Window

    $drainTick = ${function:Invoke-SapwoodUiDrainQueueTick}
    $timer = [System.Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [timespan]::FromMilliseconds($IntervalMilliseconds)
    $tickHandler = {
        param($Sender, $EventArgs)
        & $drainTick -Window $Window
    }.GetNewClosure()
    $timer.Add_Tick($tickHandler)

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.DrainTimer = $timer
    $timer.Start()
    return $timer
}

function Get-SapwoodUiOwnedList {
    param(
        $ModelLists,
        [string] $Name
    )

    if ($null -eq $ModelLists) {
        return $null
    }

    $list = $null
    if ($ModelLists -is [System.Collections.IDictionary]) {
        if ($ModelLists.Contains($Name)) {
            $list = $ModelLists[$Name]
        }
    }
    else {
        $property = $ModelLists.PSObject.Properties[$Name]
        if ($null -ne $property) {
            $list = $property.Value
        }
    }

    if ($null -eq $list) {
        return $null
    }

    # Comma prevents PowerShell from unrolling List[T] (empty lists become $null; one item becomes the item).
    return ,$list
}

function Sync-SapwoodUiListIndex {
    param(
        $Destination,
        $Source,
        [int] $Index
    )

    if ($null -eq $Destination -or $null -eq $Source) {
        return
    }

    if ($Index -lt 0 -or $Index -ge $Source.Count) {
        return
    }

    while ($Destination.Count -lt $Index) {
        $null = $Destination.Add($Source[$Destination.Count])
    }

    if ($Destination.Count -eq $Index) {
        $null = $Destination.Add($Source[$Index])
        return
    }

    $Destination[$Index] = $Source[$Index]
}

function Sync-SapwoodUiSnapshotSlot {
    param(
        $UiLists,
        $WorkerLists,
        [string[]] $ListNames,
        [int] $Index
    )

    foreach ($name in $ListNames) {
        Sync-SapwoodUiListIndex `
            -Destination (Get-SapwoodUiOwnedList -ModelLists $UiLists -Name $name) `
            -Source (Get-SapwoodUiOwnedList -ModelLists $WorkerLists -Name $name) `
            -Index $Index
    }
}

function Get-SapwoodProcessScanIdentityName {
    [CmdletBinding()]
    param()

    try {
        return [string][System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    }
    catch {
        return ''
    }
}

function Format-SapwoodSummaryScanIdentityText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [string] $ScanIdentity = ''
    )

    if ([string]::IsNullOrWhiteSpace($ScanIdentity)) {
        return '—'
    }

    return ('Scanning as {0}' -f $ScanIdentity)
}

function Update-SapwoodUiScanIdentityPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $scanIdentityText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanIdentityText'
    $scanIdentityText.Text = Format-SapwoodSummaryScanIdentityText -ScanIdentity ([string]$ctx.ScanIdentity)
}

function Invoke-SapwoodUiCaptureScanIdentityForScanStart {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.ScanIdentity = Get-SapwoodProcessScanIdentityName
    Update-SapwoodUiScanIdentityPresentation -Window $Window
}

function Get-SapwoodCopySummaryScanIdentityLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ([string]::IsNullOrWhiteSpace([string]$ctx.ScanIdentity)) {
        return ''
    }

    return Format-SapwoodSummaryScanIdentityText -ScanIdentity ([string]$ctx.ScanIdentity)
}

function Get-SapwoodCopySummaryOlderThanOneYearLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return 'Older than 1y:   —'
    }

    [long] $staleBytes = Get-SapwoodRootOlderThanOneYearBytesFromLists -ModelLists $ctx.UiModelLists
    [long] $rootLogical = 0
    $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderSubtreeLogicalBytes'
    if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
        $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
    }

    $value = Format-SapwoodSummaryOlderThanOneYearText `
        -StaleSubtreeBytes $staleBytes `
        -RootLogicalBytes $rootLogical `
        -ScanState ([byte]$ctx.ScanState)

    return ('Older than 1y:   {0}' -f $value)
}

function Get-SapwoodCopySummaryLastActivityLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return 'Last activity:   —'
    }

    $activity = Get-SapwoodFolderLastActivityDisplayFromLists `
        -ModelLists $ctx.UiModelLists `
        -FolderIndex $script:SapwoodCompactRootFolderIndex
    if ([string]::IsNullOrEmpty($activity)) {
        return 'Last activity:   —'
    }

    return ('Last activity:   {0}' -f $activity)
}

function Format-SapwoodCopySummaryTimestampFromUtcTicks {
    [CmdletBinding()]
    param(
        [Parameter()]
        [long] $UtcTicks = 0
    )

    if ($UtcTicks -le 0) {
        return ''
    }

    try {
        $utc = [DateTime]::new($UtcTicks, [DateTimeKind]::Utc)
        return $utc.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz')
    }
    catch {
        return ''
    }
}

function Format-SapwoodCopySummaryElapsedDurationText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [timespan] $Elapsed
    )

    if ($Elapsed -lt [timespan]::Zero) {
        $Elapsed = [timespan]::Zero
    }

    [int] $totalSeconds = [int][math]::Floor($Elapsed.TotalSeconds)
    if ($totalSeconds -le 0) {
        return '0s'
    }

    [int] $hours = [int][math]::Floor($totalSeconds / 3600)
    [int] $minutes = [int][math]::Floor(($totalSeconds % 3600) / 60)
    [int] $seconds = $totalSeconds % 60

    $parts = [System.Collections.Generic.List[string]]::new()
    if ($hours -gt 0) {
        $null = $parts.Add(('{0}h' -f $hours))
    }

    if ($minutes -gt 0) {
        $null = $parts.Add(('{0}m' -f $minutes))
    }

    if ($seconds -gt 0 -or $parts.Count -eq 0) {
        $null = $parts.Add(('{0}s' -f $seconds))
    }

    return ($parts -join ' ')
}

function Format-SapwoodCopySummaryFilesPerSecondRateText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $FileCount,

        [Parameter(Mandatory)]
        [timespan] $Elapsed,

        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    if ($Elapsed.TotalSeconds -lt 1.0) {
        return '—'
    }

    [long] $rate = [long][math]::Round($FileCount / $Elapsed.TotalSeconds, 0)
    $display = '{0:N0}' -f $rate
    if (Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState) {
        return ('{0} (provisional)' -f $display)
    }

    return $display
}

function Get-SapwoodCopySummaryIssueBreakdownText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $CategoryCounts = @{},

        [Parameter()]
        [int] $TotalCount = 0
    )

    if ($TotalCount -le 0) {
        return '0'
    }

    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($category in Get-SapwoodIssueCategoryValues) {
        if (-not $CategoryCounts.ContainsKey($category)) {
            continue
        }

        [int] $count = [int]$CategoryCounts[$category]
        if ($count -le 0) {
            continue
        }

        $label = Get-SapwoodIssueCategoryDisplayName -Category ([byte]$category)
        $null = $parts.Add(('{0} {1}' -f $label, $count))
    }

    if ($parts.Count -eq 0) {
        return [string]$TotalCount
    }

    return ('{0} ({1})' -f $TotalCount, ($parts -join ', '))
}

function Get-SapwoodCopySummaryIssuesLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $breakdown = Get-SapwoodCopySummaryIssueBreakdownText `
        -CategoryCounts $ctx.UiIssueCategoryCounts `
        -TotalCount ([int]$ctx.UiIssueTotalCount)

    return ('Issues:          {0}' -f $breakdown)
}

function Get-SapwoodCopySummaryAllocatedSizeLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $capability = Get-AllocationCapability
    if (-not $capability.IsAvailable) {
        return ('Allocated size:  {0} on this edition' -f $capability.Status)
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return ('Allocated size:  {0}' -f $capability.Status)
    }

    try {
        $model = Get-SapwoodCompactModelFromLists -ModelLists $ctx.UiModelLists
        $totals = Get-SapwoodFolderOwnAllocatedTotals `
            -Model $model `
            -FolderIndex $script:SapwoodCompactRootFolderIndex
        $display = Format-SapwoodBinarySize -ByteCount ([long]$totals.KnownAllocatedBytesTotal)
        if ($totals.IsAllocatedTotalPartial) {
            $display = ('{0} (partial)' -f $display)
        }

        if (Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState)) {
            $display = ('{0} (provisional)' -f $display)
        }

        return ('Allocated size:  {0}' -f $display)
    }
    catch {
        return ('Allocated size:  {0}' -f $capability.Status)
    }
}

function Build-SapwoodCopySummaryText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    [byte] $scanState = [byte]$ctx.ScanState
    $lines = [System.Collections.Generic.List[string]]::new()
    $null = $lines.Add('Sapwood summary')

    [string] $rootPath = [string]$ctx.ActiveScanRootPath
    if ([string]::IsNullOrWhiteSpace($rootPath) -and $null -ne $ctx.UiModelLists) {
        try {
            $rootModel = Get-SapwoodCompactModelFromLists -ModelLists $ctx.UiModelLists
            $rootPath = Get-FolderPath -Model $rootModel -Index $script:SapwoodCompactRootFolderIndex
        }
        catch {
            $rootPath = ''
        }
    }

    $null = $lines.Add(('Root:            {0}' -f $rootPath))

    [bool] $partialResults = Test-SapwoodScanStateIndicatesPartialResults -ScanState $scanState
    $partialLabel = $(if ($partialResults) { 'yes' } else { 'no' })
    $stateLabel = Format-SapwoodScanStateExportLabel -ScanState $scanState
    $null = $lines.Add(('State:           {0} (partial: {1})' -f $stateLabel, $partialLabel))

    [string] $scanIdentity = [string]$ctx.ScanIdentity
    if ([string]::IsNullOrWhiteSpace($scanIdentity)) {
        $null = $lines.Add('Scanned as:      —')
    }
    else {
        $null = $lines.Add(('Scanned as:      {0}' -f $scanIdentity))
    }

    [string] $startedAt = ''
    if ($null -ne $ctx.ScanStartedUtcTicks) {
        $startedAt = Format-SapwoodCopySummaryTimestampFromUtcTicks -UtcTicks ([long]$ctx.ScanStartedUtcTicks)
    }

    if ([string]::IsNullOrEmpty($startedAt)) {
        $startedAt = '—'
    }

    if ((Test-SapwoodUiTotalsAreProvisional -ScanState $scanState) -and $startedAt -ne '—') {
        $startedAt = ('{0} (provisional)' -f $startedAt)
    }

    $null = $lines.Add(('Started:         {0}' -f $startedAt))

    [datetime] $elapsedEndUtc = [datetime]::UtcNow
    [bool] $hasFinishTicks = $false
    if ($null -ne $ctx.ScanFinishedUtcTicks) {
        $elapsedEndUtc = [datetime]::new([long]$ctx.ScanFinishedUtcTicks, 'Utc')
        $hasFinishTicks = $true
    }

    [string] $finishedAt = ''
    if ($hasFinishTicks) {
        $finishedAt = Format-SapwoodCopySummaryTimestampFromUtcTicks -UtcTicks ([long]$ctx.ScanFinishedUtcTicks)
    }

    [timespan] $elapsed = [timespan]::Zero
    if ($null -ne $ctx.ScanStartedUtcTicks) {
        $elapsed = $elapsedEndUtc - [datetime]::new([long]$ctx.ScanStartedUtcTicks, 'Utc')
        if ($elapsed -lt [timespan]::Zero) {
            $elapsed = [timespan]::Zero
        }
    }

    [long] $fileCount = 0
    if ($null -ne $ctx.UiModelLists) {
        $fileCounts = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderSubtreeFileCounts'
        if ($null -ne $fileCounts -and $fileCounts.Count -gt 0) {
            $fileCount = [long]$fileCounts[$script:SapwoodCompactRootFolderIndex]
        }
    }

    if ([string]::IsNullOrEmpty($finishedAt)) {
        if (Test-SapwoodUiTotalsAreProvisional -ScanState $scanState) {
            $null = $lines.Add('Finished:        — (provisional)')
        }
        else {
            $null = $lines.Add('Finished:        —')
        }
    }
    else {
        $durationText = Format-SapwoodCopySummaryElapsedDurationText -Elapsed $elapsed
        $rateText = Format-SapwoodCopySummaryFilesPerSecondRateText `
            -FileCount $fileCount `
            -Elapsed $elapsed `
            -ScanState $scanState
        $null = $lines.Add(('Finished:        {0}  ({1}, {2} files/s)' -f $finishedAt, $durationText, $rateText))
    }

    [long] $rootLogicalBytes = 0
    if ($null -ne $ctx.UiModelLists) {
        $logicalList = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderSubtreeLogicalBytes'
        if ($null -ne $logicalList -and $logicalList.Count -gt 0) {
            $rootLogicalBytes = [long]$logicalList[$script:SapwoodCompactRootFolderIndex]
        }
    }

    $logicalDisplay = Format-SapwoodSummaryTotalLogicalText `
        -RootSubtreeLogicalBytes $rootLogicalBytes `
        -ScanState $scanState
    $null = $lines.Add(('Logical total:   {0} ({1:N0} bytes)' -f $logicalDisplay, $rootLogicalBytes))

    [long] $folderCount = 0
    if ($null -ne $ctx.UiModelLists) {
        $folderNames = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderNames'
        if ($null -ne $folderNames) {
            [long] $rawFolderCount = [long]$folderNames.Count
            if ($rawFolderCount -gt 0) {
                $folderCount = $rawFolderCount - 1
            }
        }
    }

    $null = $lines.Add(('Folders / files: {0:N0} / {1:N0}' -f $folderCount, $fileCount))

    $null = $lines.Add((Get-SapwoodCopySummaryOlderThanOneYearLine -Window $Window))
    $null = $lines.Add((Get-SapwoodCopySummaryLastActivityLine -Window $Window))
    $null = $lines.Add((Get-SapwoodCopySummaryIssuesLine -Window $Window))
    $null = $lines.Add((Get-SapwoodCopySummaryAllocatedSizeLine -Window $Window))

    return ($lines -join [Environment]::NewLine)
}

function Get-SapwoodSnapshotHeaderScanIdentityValue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Window
    )

    if ($null -eq $Window) {
        return ''
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    return [string]$ctx.ScanIdentity
}

function Update-SapwoodUiDrainSummary {
    param(
        [System.Windows.Window] $Window,
        $Counts,
        [string] $ProgressPath
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    [byte] $scanState = [byte]$ctx.ScanState

    $logicalText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalLogicalText'
    $allocatedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalAllocatedText'
    $folderCountText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFolderCountText'
    $fileCountText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFileCountText'
    $elapsedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryElapsedText'
    $filesPerSecondText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFilesPerSecondText'
    $currentDirectoryText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryCurrentDirectoryText'
    $summaryScanRootText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanRootText'
    $olderThanOneYearText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryOlderThanOneYearText'

    if (-not [string]::IsNullOrWhiteSpace([string]$ctx.ActiveScanRootPath)) {
        $rootPathDisplay = [string]$ctx.ActiveScanRootPath
        $summaryScanRootText.Text = $rootPathDisplay
        $summaryScanRootText.ToolTip = $rootPathDisplay
    }

    if ($null -ne $Counts) {
        if ($Counts.ContainsKey('ProvisionalRootPercent') -and
            (Test-SapwoodUiTotalsAreProvisional -ScanState $scanState)) {
            $ctx.ProvisionalRootPercent = [double]$Counts['ProvisionalRootPercent']
        }

        if ($Counts.ContainsKey('RootSubtreeLogicalBytes')) {
            [long] $rootLogical = [long]$Counts['RootSubtreeLogicalBytes']
            $logicalText.Text = Format-SapwoodSummaryTotalLogicalText `
                -RootSubtreeLogicalBytes $rootLogical `
                -ScanState $scanState
        }

        if ($Counts.ContainsKey('FileCount')) {
            $fileCountText.Text = [string]([long]$Counts['FileCount'])
        }

        if ($Counts.ContainsKey('FolderCount')) {
            [long] $folderCount = [long]$Counts['FolderCount']
            if ($folderCount -gt 0) {
                $folderCount = $folderCount - 1
            }

            $folderCountText.Text = [string]$folderCount
        }
    }
    elseif (Test-SapwoodScanStateIsTerminalPartialSummary -ScanState $scanState) {
        [string] $logicalDisplay = [string]$logicalText.Text
        if ($logicalDisplay -ne '—' -and $logicalDisplay -notmatch '\(partial\)$') {
            $logicalDisplay = ($logicalDisplay -replace ' \(provisional\)$', '')
            $logicalText.Text = ('{0} (partial)' -f $logicalDisplay)
        }
    }

    $capability = Get-AllocationCapability
    if (-not $capability.IsAvailable) {
        $allocatedText.Text = [string]$capability.Status
        $allocatedText.ToolTip = Get-SapwoodAllocationColumnUnavailableToolTip
    }
    elseif ($null -ne $Counts -and $Counts.ContainsKey('KnownAllocatedBytesTotal')) {
        [long] $knownAllocated = [long]$Counts['KnownAllocatedBytesTotal']
        $allocatedText.Text = Format-SapwoodBinarySize -ByteCount $knownAllocated
        if ($Counts.ContainsKey('IsAllocatedBytesTotalPartial') -and [bool]$Counts['IsAllocatedBytesTotalPartial']) {
            $allocatedText.Text = ('{0} (partial)' -f $allocatedText.Text)
        }

        $allocatedText.ToolTip = $null
    }

    Update-SapwoodMainWindowAllocatedColumnPresentation -Window $Window

    [long] $rateFileCount = 0
    $hasRateFileCount = $false
    if ($null -ne $Counts -and $Counts.ContainsKey('FileCount')) {
        $rateFileCount = [long]$Counts['FileCount']
        $hasRateFileCount = $true
    }
    elseif ([long]::TryParse([string]$fileCountText.Text, [ref]$rateFileCount)) {
        $hasRateFileCount = $true
    }

    [datetime] $elapsedEndUtc = [datetime]::UtcNow
    if ($null -ne $ctx.ScanFinishedUtcTicks) {
        $elapsedEndUtc = [datetime]::new([long]$ctx.ScanFinishedUtcTicks, 'Utc')
    }

    [timespan] $elapsed = [timespan]::Zero
    $hasElapsedClock = $false
    if ($null -ne $ctx.ScanStartedUtcTicks) {
        $elapsed = $elapsedEndUtc - [datetime]::new([long]$ctx.ScanStartedUtcTicks, 'Utc')
        $hasElapsedClock = $true
        $hours = [int][math]::Floor($elapsed.TotalHours)
        $elapsedText.Text = ('{0:00}:{1:00}:{2:00}' -f $hours, $elapsed.Minutes, $elapsed.Seconds)
    }

    if ($hasElapsedClock -and $hasRateFileCount) {
        $filesPerSecondText.Text = Format-SapwoodSummaryFilesPerSecondText `
            -FileCount $rateFileCount `
            -Elapsed $elapsed `
            -ScanState $scanState
    }
    else {
        $filesPerSecondText.Text = '—'
    }

    if (-not [string]::IsNullOrEmpty($ProgressPath)) {
        $ctx.LastProgressPath = $ProgressPath
        $currentDirectoryText.Text = $ProgressPath
        $currentDirectoryText.ToolTip = $ProgressPath
    }

    if ($null -ne $ctx.UiModelLists) {
        [long] $staleBytes = Get-SapwoodRootOlderThanOneYearBytesFromLists -ModelLists $ctx.UiModelLists
        [long] $rootLogicalForAge = 0
        if ($null -ne $Counts -and $Counts.ContainsKey('RootSubtreeLogicalBytes')) {
            $rootLogicalForAge = [long]$Counts['RootSubtreeLogicalBytes']
        }
        else {
            $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderSubtreeLogicalBytes'
            if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
                $rootLogicalForAge = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
            }
        }

        $olderThanOneYearText.Text = Format-SapwoodSummaryOlderThanOneYearText `
            -StaleSubtreeBytes $staleBytes `
            -RootLogicalBytes $rootLogicalForAge `
            -ScanState $scanState
    }

    Update-SapwoodUiIssueSummaryFromCounts -Window $Window -Counts $Counts
    Update-SapwoodUiScanStatePresentation -Window $Window
}

function Get-SapwoodSummaryPanelModel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $logicalText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalLogicalText'
    $allocatedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryTotalAllocatedText'
    $folderCountText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFolderCountText'
    $fileCountText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFileCountText'
    $scanStateText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanStateText'
    $rootCoverageText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryProvisionalPercentText'
    $scanRootText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanRootText'
    $elapsedText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryElapsedText'
    $filesPerSecondText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryFilesPerSecondText'
    $currentDirectoryText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryCurrentDirectoryText'
    $issuesText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryIssuesText'
    $scanIdentityText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SummaryScanIdentityText'

    return [pscustomobject]@{
        TotalLogical         = [string]$logicalText.Text
        TotalAllocated       = [string]$allocatedText.Text
        FolderCount          = [string]$folderCountText.Text
        FileCount            = [string]$fileCountText.Text
        ScanState            = [string]$scanStateText.Text
        ScanRoot             = [string]$scanRootText.Text
        RootCoverage         = [string]$rootCoverageText.Text
        Elapsed              = [string]$elapsedText.Text
        FilesPerSecond       = [string]$filesPerSecondText.Text
        CurrentDirectory     = [string]$currentDirectoryText.Text
        Issues               = [string]$issuesText.Text
        ScanIdentity         = [string]$scanIdentityText.Text
    }
}

function Set-SapwoodGridItemsSourceIfChanged {
    param(
        $Grid,
        [string] $Signature,
        $Rows,
        $Context,
        [string] $SignatureKey
    )

    $previous = [string]$Context[$SignatureKey]
    if ($previous -eq $Signature) {
        return $false
    }

    $Grid.ItemsSource = $Rows
    $Context[$SignatureKey] = $Signature
    return $true
}

function Get-SapwoodTreeItemFolderIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Item
    )

    if ($null -eq $Item) {
        return $null
    }

    $tag = $Item.Tag
    if ($null -eq $tag) {
        return $null
    }

    if ($tag -is [string]) {
        return $null
    }

    if ($tag -is [hashtable]) {
        if (-not $tag.ContainsKey('FolderIndex')) {
            return $null
        }

        return [int]$tag.FolderIndex
    }

    return [int]$tag
}

function Set-SapwoodTreeItemContext {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Controls.TreeViewItem] $Item,

        [Parameter(Mandatory)]
        [int] $FolderIndex,

        [Parameter()]
        [hashtable] $Elements = $null
    )

    $context = @{
        FolderIndex = $FolderIndex
    }
    if ($null -ne $Elements) {
        $context.Elements = $Elements
    }

    $Item.Tag = $context
}

function Get-SapwoodFolderTreeHeaderText {
    param(
        $ModelLists,
        [int] $FolderIndex
    )

    $names = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $bytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $name = ''
    if ($null -ne $names -and $FolderIndex -ge 0 -and $FolderIndex -lt $names.Count) {
        $name = [string]$names[$FolderIndex]
    }

    [long] $byteCount = 0
    if ($null -ne $bytes -and $FolderIndex -ge 0 -and $FolderIndex -lt $bytes.Count) {
        $byteCount = [long]$bytes[$FolderIndex]
    }

    return ('{0}  {1}' -f $name, (Format-SapwoodBinarySize -ByteCount $byteCount))
}

function Get-SapwoodFolderTreePercentBarDenominator {
    param(
        [long] $ChildSubtreeLogicalBytes,
        [long] $ParentSubtreeLogicalBytes
    )

    if ($ChildSubtreeLogicalBytes -gt $ParentSubtreeLogicalBytes) {
        return $ChildSubtreeLogicalBytes
    }

    if ($ParentSubtreeLogicalBytes -le 0) {
        if ($ChildSubtreeLogicalBytes -gt 0) {
            return $ChildSubtreeLogicalBytes
        }

        return [long]1
    }

    return $ParentSubtreeLogicalBytes
}

function Get-SapwoodFolderTreePercentBarFillWidth {
    param(
        [long] $ChildSubtreeLogicalBytes,
        [long] $ParentSubtreeLogicalBytes,
        [double] $TrackWidth = $script:SapwoodFolderTreePercentBarTrackWidth
    )

    [long] $denominator = Get-SapwoodFolderTreePercentBarDenominator `
        -ChildSubtreeLogicalBytes $ChildSubtreeLogicalBytes `
        -ParentSubtreeLogicalBytes $ParentSubtreeLogicalBytes
    [double] $ratio = [double]$ChildSubtreeLogicalBytes / [double]$denominator
    if ($ratio -gt 1.0) {
        $ratio = 1.0
    }

    if ($ratio -lt 0.0) {
        $ratio = 0.0
    }

    return [double]($TrackWidth * $ratio)
}

function Get-SapwoodFolderTreePercentBarParentSubtreeBytes {
    param(
        $ModelLists,
        [int] $FolderIndex
    )

    $bytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $parents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderParentIndices'
    if ($null -eq $bytes -or $FolderIndex -lt 0 -or $FolderIndex -ge $bytes.Count) {
        return [long]0
    }

    [long] $childBytes = [long]$bytes[$FolderIndex]
    if ($FolderIndex -eq 0) {
        return $childBytes
    }

    if ($null -eq $parents -or $FolderIndex -ge $parents.Count) {
        return [long]0
    }

    [int] $parentIndex = [int]$parents[$FolderIndex]
    if ($parentIndex -lt 0 -or $parentIndex -ge $bytes.Count) {
        return [long]0
    }

    return [long]$bytes[$parentIndex]
}

function Invoke-SapwoodApplyFolderTreeHeaderContent {
    param(
        $ModelLists,
        [int] $FolderIndex,
        [hashtable] $Elements
    )

    if ($null -eq $Elements) {
        return
    }

    $names = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $bytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $name = ''
    if ($null -ne $names -and $FolderIndex -ge 0 -and $FolderIndex -lt $names.Count) {
        $name = [string]$names[$FolderIndex]
    }

    [long] $byteCount = 0
    if ($null -ne $bytes -and $FolderIndex -ge 0 -and $FolderIndex -lt $bytes.Count) {
        $byteCount = [long]$bytes[$FolderIndex]
    }

    [long] $parentBytes = Get-SapwoodFolderTreePercentBarParentSubtreeBytes `
        -ModelLists $ModelLists `
        -FolderIndex $FolderIndex
    [double] $fillWidth = Get-SapwoodFolderTreePercentBarFillWidth `
        -ChildSubtreeLogicalBytes $byteCount `
        -ParentSubtreeLogicalBytes $parentBytes

    if ($Elements.ContainsKey('NameText') -and $null -ne $Elements.NameText) {
        $Elements.NameText.Text = $name
    }

    if ($Elements.ContainsKey('SizeText') -and $null -ne $Elements.SizeText) {
        $Elements.SizeText.Text = Format-SapwoodBinarySize -ByteCount $byteCount
    }

    if ($Elements.ContainsKey('FillBorder') -and $null -ne $Elements.FillBorder) {
        $Elements.FillBorder.Width = $fillWidth
    }
}

function Format-SapwoodFolderTreeParentPercentDisplay {
    param(
        [long] $SubtreeLogicalBytes,
        [long] $ParentSubtreeLogicalBytes
    )

    if ($ParentSubtreeLogicalBytes -le 0) {
        return '0%'
    }

    [double] $percent = (100.0 * $SubtreeLogicalBytes) / $ParentSubtreeLogicalBytes
    return ('{0:F1}%' -f $percent)
}

function Build-SapwoodFolderTreeItemTooltipText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [int] $FolderIndex,

        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    if (Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState) {
        $null = $lines.Add('Provisional')
    }

    $path = ''
    try {
        $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
        $path = Get-FolderPath -Model $model -Index $FolderIndex
    }
    catch {
        $path = ''
    }

    if (-not [string]::IsNullOrEmpty($path)) {
        $null = $lines.Add($path)
    }

    $bytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    [long] $byteCount = 0
    if ($null -ne $bytes -and $FolderIndex -ge 0 -and $FolderIndex -lt $bytes.Count) {
        $byteCount = [long]$bytes[$FolderIndex]
    }

    $null = $lines.Add(('Logical: {0}' -f (Format-SapwoodBinarySize -ByteCount $byteCount)))

    [long] $parentBytes = Get-SapwoodFolderTreePercentBarParentSubtreeBytes `
        -ModelLists $ModelLists `
        -FolderIndex $FolderIndex
    $parentPercent = Format-SapwoodFolderTreeParentPercentDisplay `
        -SubtreeLogicalBytes $byteCount `
        -ParentSubtreeLogicalBytes $parentBytes
    $null = $lines.Add(('Parent: {0}' -f $parentPercent))

    [string] $lastActivity = Get-SapwoodFolderLastActivityDisplayFromLists `
        -ModelLists $ModelLists `
        -FolderIndex $FolderIndex
    if ([string]::IsNullOrEmpty($lastActivity)) {
        $null = $lines.Add('Last activity:')
    }
    else {
        $null = $lines.Add(('Last activity: {0}' -f $lastActivity))
    }

    for ($bucketIndex = 0; $bucketIndex -lt $script:SapwoodFolderTreeAgeBucketLabels.Count; $bucketIndex++) {
        [string] $label = [string]$script:SapwoodFolderTreeAgeBucketLabels[$bucketIndex]
        [string] $listName = [string]$script:SapwoodFolderTreeAgeBucketListNames[$bucketIndex]
        [long] $bucketBytes = 0
        $ageList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name $listName
        if ($null -ne $ageList -and $FolderIndex -ge 0 -and $FolderIndex -lt $ageList.Count) {
            $bucketBytes = [long]$ageList[$FolderIndex]
        }

        $null = $lines.Add(('{0}: {1}' -f $label, (Format-SapwoodBinarySize -ByteCount $bucketBytes)))
    }

    return ($lines -join [Environment]::NewLine)
}

function Update-SapwoodMaterializedFolderTreeItems {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [byte] $ScanState,

        [Parameter()]
        $UpdatedFolderIndices = $null
    )

    if ($null -eq $UpdatedFolderIndices -or $UpdatedFolderIndices.Count -eq 0) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.FolderTreeItems) {
        return
    }

    foreach ($folderIndex in $UpdatedFolderIndices) {
        [int] $index = [int]$folderIndex
        if (-not $ctx.FolderTreeItems.ContainsKey($index)) {
            continue
        }

        $item = $ctx.FolderTreeItems[$index]
        $tag = $item.Tag
        if (-not ($tag -is [hashtable] -and $tag.ContainsKey('Elements') -and $null -ne $tag.Elements)) {
            continue
        }

        Invoke-SapwoodApplyFolderTreeHeaderContent `
            -ModelLists $ModelLists `
            -FolderIndex $index `
            -Elements $tag.Elements
        $item.ToolTip = Build-SapwoodFolderTreeItemTooltipText `
            -ModelLists $ModelLists `
            -FolderIndex $index `
            -ScanState $ScanState
    }
}

function Initialize-SapwoodFolderTreeItemHeader {
    param(
        [System.Windows.Controls.TreeViewItem] $Item,
        $ModelLists,
        [int] $FolderIndex,

        [System.Windows.Window] $Window = $null
    )

    $tag = $Item.Tag
    if ($tag -is [hashtable] -and $tag.ContainsKey('Elements') -and $null -ne $tag.Elements) {
        Invoke-SapwoodApplyFolderTreeHeaderContent `
            -ModelLists $ModelLists `
            -FolderIndex $FolderIndex `
            -Elements $tag.Elements
        [byte] $existingScanState = $script:SapwoodScanState_Idle
        if ($null -ne $Window) {
            $existingCtx = Get-SapwoodWindowUiScanContext -Window $Window
            $existingScanState = [byte]$existingCtx.ScanState
        }

        $Item.ToolTip = Build-SapwoodFolderTreeItemTooltipText `
            -ModelLists $ModelLists `
            -FolderIndex $FolderIndex `
            -ScanState $existingScanState
        return
    }

    $nameText = [System.Windows.Controls.TextBlock]::new()
    $nameText.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $nameText.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

    $sizeText = [System.Windows.Controls.TextBlock]::new()
    $sizeText.Margin = [System.Windows.Thickness]::new(0, 0, 8, 0)
    $sizeText.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

    $trackBorder = [System.Windows.Controls.Border]::new()
    $trackBorder.Width = $script:SapwoodFolderTreePercentBarTrackWidth
    $trackBorder.Height = 10
    $trackBorder.CornerRadius = [System.Windows.CornerRadius]::new(2)
    $trackBorder.Background = [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.Color]::FromRgb(0xE8, 0xE8, 0xE8))
    $trackBorder.VerticalAlignment = [System.Windows.VerticalAlignment]::Center

    $fillBorder = [System.Windows.Controls.Border]::new()
    $fillBorder.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Left
    $fillBorder.VerticalAlignment = [System.Windows.VerticalAlignment]::Stretch
    $fillBorder.CornerRadius = [System.Windows.CornerRadius]::new(2)
    $fillBorder.Background = [System.Windows.Media.SolidColorBrush]::new([System.Windows.Media.Color]::FromRgb(0x4A, 0x90, 0xD9))
    $trackBorder.Child = $fillBorder

    $panel = [System.Windows.Controls.StackPanel]::new()
    $panel.Orientation = [System.Windows.Controls.Orientation]::Horizontal
    $null = $panel.Children.Add($nameText)
    $null = $panel.Children.Add($sizeText)
    $null = $panel.Children.Add($trackBorder)

    $elements = @{
        NameText    = $nameText
        SizeText    = $sizeText
        TrackBorder = $trackBorder
        FillBorder  = $fillBorder
    }
    Invoke-SapwoodApplyFolderTreeHeaderContent `
        -ModelLists $ModelLists `
        -FolderIndex $FolderIndex `
        -Elements $elements

    $Item.Header = $panel
    Set-SapwoodTreeItemContext -Item $Item -FolderIndex $FolderIndex -Elements $elements

    [byte] $scanState = $script:SapwoodScanState_Idle
    if ($null -ne $Window) {
        $headerCtx = Get-SapwoodWindowUiScanContext -Window $Window
        $scanState = [byte]$headerCtx.ScanState
    }

    $Item.ToolTip = Build-SapwoodFolderTreeItemTooltipText `
        -ModelLists $ModelLists `
        -FolderIndex $FolderIndex `
        -ScanState $scanState
}

function Test-SapwoodFolderIndexHasChildFolders {
    param(
        $ModelLists,
        [int] $FolderIndex
    )

    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $FolderIndex -lt 0 -or $FolderIndex -ge $folderNames.Count) {
        return $false
    }

    $childFolderRange = Get-SapwoodChildFolderRange -ModelLists $ModelLists -FolderIndex $FolderIndex
    return ([int]$childFolderRange[1] -gt 0)
}

function Compare-SapwoodFolderTreeChildOrder {
    param(
        $Bytes,
        $Names,
        [int] $LeftIndex,
        [int] $RightIndex
    )

    [long] $leftBytes = 0
    [long] $rightBytes = 0
    if ($null -ne $Bytes) {
        if ($LeftIndex -ge 0 -and $LeftIndex -lt $Bytes.Count) {
            $leftBytes = [long]$Bytes[$LeftIndex]
        }

        if ($RightIndex -ge 0 -and $RightIndex -lt $Bytes.Count) {
            $rightBytes = [long]$Bytes[$RightIndex]
        }
    }

    if ($leftBytes -gt $rightBytes) {
        return -1
    }

    if ($leftBytes -lt $rightBytes) {
        return 1
    }

    [string] $leftName = ''
    [string] $rightName = ''
    if ($null -ne $Names) {
        if ($LeftIndex -ge 0 -and $LeftIndex -lt $Names.Count) {
            $leftName = [string]$Names[$LeftIndex]
        }

        if ($RightIndex -ge 0 -and $RightIndex -lt $Names.Count) {
            $rightName = [string]$Names[$RightIndex]
        }
    }

    return [System.StringComparer]::Ordinal.Compare($leftName, $rightName)
}

function Sort-SapwoodFolderTreeChildIndices {
    param(
        $ModelLists,
        [int[]] $Indices
    )

    if ($null -eq $Indices -or $Indices.Length -lt 2) {
        return
    }

    $names = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $bytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $compareChildOrder = ${function:Compare-SapwoodFolderTreeChildOrder}
    $comparison = [System.Comparison[int]] {
        param([int] $leftIndex, [int] $rightIndex)

        return (& $compareChildOrder -Bytes $bytes -Names $names -LeftIndex $leftIndex -RightIndex $rightIndex)
    }

    [System.Array]::Sort($Indices, $comparison)
}

function Get-SapwoodImmediateChildFolderIndices {
    param(
        $ModelLists,
        [int] $ParentIndex
    )

    $result = [System.Collections.Generic.List[int]]::new()
    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $ParentIndex -lt 0 -or $ParentIndex -ge $folderNames.Count) {
        return $result
    }

    $childFolderRange = Get-SapwoodChildFolderRange `
        -ModelLists $ModelLists `
        -FolderIndex $ParentIndex
    [int] $childFolderStart = [int]$childFolderRange[0]
    [int] $childFolderLength = [int]$childFolderRange[1]
    if ($childFolderLength -le 0) {
        return $result
    }

    $indices = [int[]]::new($childFolderLength)
    for ($offset = 0; $offset -lt $childFolderLength; $offset++) {
        $indices[$offset] = $childFolderStart + $offset
    }

    Sort-SapwoodFolderTreeChildIndices -ModelLists $ModelLists -Indices $indices
    foreach ($index in $indices) {
        $null = $result.Add([int]$index)
    }

    return $result
}

function Format-SapwoodRootPercentDisplay {
    param(
        [long] $LogicalBytes,
        [long] $RootLogicalBytes
    )

    if ($RootLogicalBytes -le 0) {
        return '0%'
    }

    [double] $percent = (100.0 * $LogicalBytes) / $RootLogicalBytes
    return ('{0:F1}%' -f $percent)
}

function Format-SapwoodFileFlagsDisplay {
    param(
        [byte] $Flags
    )

    $labels = [System.Collections.Generic.List[string]]::new()
    if (($Flags -band $script:SapwoodFileFlag_Compressed) -ne 0) {
        $null = $labels.Add('Compressed')
    }

    if (($Flags -band $script:SapwoodFileFlag_Sparse) -ne 0) {
        $null = $labels.Add('Sparse')
    }

    if (($Flags -band $script:SapwoodFileFlag_NonLinkReparse) -ne 0) {
        $null = $labels.Add('NonLinkReparse')
    }

    if ($labels.Count -eq 0) {
        return ''
    }

    return ($labels -join ', ')
}

function Format-SapwoodLocalTimeFromUtcTicks {
    param(
        [long] $UtcTicks = 0
    )

    if ($UtcTicks -le 0) {
        return ''
    }

    try {
        $utc = [datetime]::new($UtcTicks, [System.DateTimeKind]::Utc)
        return $utc.ToLocalTime().ToString('yyyy-MM-dd HH:mm zzz')
    }
    catch {
        return ''
    }
}

function Get-SapwoodFolderStaleSubtreeBytesFromLists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $FolderIndex = $script:SapwoodCompactRootFolderIndex
    )

    [long] $bucket2 = 0
    [long] $bucket3 = 0
    $ageList2 = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderAgeSubtreeBytes2'
    if ($null -ne $ageList2 -and $FolderIndex -ge 0 -and $FolderIndex -lt $ageList2.Count) {
        $bucket2 = [long]$ageList2[$FolderIndex]
    }

    $ageList3 = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderAgeSubtreeBytes3'
    if ($null -ne $ageList3 -and $FolderIndex -ge 0 -and $FolderIndex -lt $ageList3.Count) {
        $bucket3 = [long]$ageList3[$FolderIndex]
    }

    return ([long]($bucket2 + $bucket3))
}

function Get-SapwoodRootOlderThanOneYearBytesFromLists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists
    )

    return (Get-SapwoodFolderStaleSubtreeBytesFromLists `
            -ModelLists $ModelLists `
            -FolderIndex $script:SapwoodCompactRootFolderIndex)
}

function Format-SapwoodFolderStaleDisplay {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $StaleSubtreeBytes
    )

    if ($StaleSubtreeBytes -le 0) {
        return ''
    }

    return (Format-SapwoodBinarySize -ByteCount $StaleSubtreeBytes)
}

function Format-SapwoodSummaryOlderThanOneYearText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $StaleSubtreeBytes,

        [Parameter(Mandatory)]
        [long] $RootLogicalBytes,

        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    $sizeDisplay = Format-SapwoodBinarySize -ByteCount $StaleSubtreeBytes
    $percentDisplay = Format-SapwoodRootPercentDisplay `
        -LogicalBytes $StaleSubtreeBytes `
        -RootLogicalBytes $RootLogicalBytes
    $display = ('{0} ({1})' -f $sizeDisplay, $percentDisplay)

    if (Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState) {
        return ('{0} (provisional)' -f $display)
    }

    if (Test-SapwoodScanStateIsTerminalPartialSummary -ScanState $ScanState) {
        return ('{0} (partial)' -f $display)
    }

    return $display
}

function Get-SapwoodFolderLastActivityDisplayFromLists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $FolderIndex = $script:SapwoodCompactRootFolderIndex
    )

    [long] $newestTicks = 0
    $newestList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeNewestUtcTicks'
    if ($null -ne $newestList -and $FolderIndex -ge 0 -and $FolderIndex -lt $newestList.Count) {
        $newestTicks = [long]$newestList[$FolderIndex]
    }

    return (Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $newestTicks)
}

function Format-SapwoodFolderStatusDisplay {
    param(
        [byte] $Status
    )

    if ($Status -eq 0) {
        return ''
    }

    return ('0x{0:X2}' -f $Status)
}

function Get-SapwoodFileAllocatedDisplayFromLists {
    param(
        $ModelLists,
        [int] $FileIndex
    )

    if (-not (Get-AllocationCapability).IsAvailable) {
        return $null
    }

    $allocatedList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileAllocatedBytes'
    if ($null -eq $allocatedList -or $FileIndex -lt 0 -or $FileIndex -ge $allocatedList.Count) {
        return $null
    }

    $raw = $allocatedList[$FileIndex]
    if (-not (Test-SapwoodStoredAllocatedBytesKnown -RawValue $raw)) {
        return $null
    }

    return Format-SapwoodBinarySize -ByteCount ([long]$raw)
}

function Get-SapwoodFolderDetailsGridRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $SelectedFolderIndex = $script:SapwoodCompactRootFolderIndex
    )

    $rootLogical = [long]0
    $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
        $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
    }

    $rows = [System.Collections.Generic.List[hashtable]]::new()
    $childFolderRange = Get-SapwoodChildFolderRange `
        -ModelLists $ModelLists `
        -FolderIndex $SelectedFolderIndex
    [int] $childFolderStart = [int]$childFolderRange[0]
    [int] $childFolderLength = [int]$childFolderRange[1]
    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $folderSubtreeBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $folderSubtreeFileCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFileCounts'
    $folderSubtreeFolderCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFolderCounts'
    $folderCompressedSparseCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderCompressedSparseCounts'
    $folderStatusBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderStatusBytes'
    $folderSubtreeNewestUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeNewestUtcTicks'

    for ($childOffset = 0; $childOffset -lt $childFolderLength; $childOffset++) {
        [int] $index = $childFolderStart + $childOffset
        $name = ''
        if ($null -ne $folderNames -and $index -lt $folderNames.Count) {
            $name = [string]$folderNames[$index]
        }

        [long] $logicalBytes = 0
        if ($null -ne $folderSubtreeBytes -and $index -lt $folderSubtreeBytes.Count) {
            $logicalBytes = [long]$folderSubtreeBytes[$index]
        }

        [int] $files = 0
        if ($null -ne $folderSubtreeFileCounts -and $index -lt $folderSubtreeFileCounts.Count) {
            $files = [int]$folderSubtreeFileCounts[$index]
        }

        [int] $subfolders = 0
        if ($null -ne $folderSubtreeFolderCounts -and $index -lt $folderSubtreeFolderCounts.Count) {
            $subfolders = [int]$folderSubtreeFolderCounts[$index]
        }

        [int] $compressedSparse = 0
        if ($null -ne $folderCompressedSparseCounts -and $index -lt $folderCompressedSparseCounts.Count) {
            $compressedSparse = [int]$folderCompressedSparseCounts[$index]
        }

        [byte] $status = 0
        if ($null -ne $folderStatusBytes -and $index -lt $folderStatusBytes.Count) {
            $status = [byte]$folderStatusBytes[$index]
        }

        [long] $newestUtcTicks = 0
        if ($null -ne $folderSubtreeNewestUtcTicks -and $index -lt $folderSubtreeNewestUtcTicks.Count) {
            $newestUtcTicks = [long]$folderSubtreeNewestUtcTicks[$index]
        }

        [long] $staleBytes = Get-SapwoodFolderStaleSubtreeBytesFromLists `
            -ModelLists $ModelLists `
            -FolderIndex $index

        $null = $rows.Add(@{
                Name                  = $name
                Logical               = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes          = $logicalBytes
                Allocated             = ''
                RootPercent           = Format-SapwoodRootPercentDisplay -LogicalBytes $logicalBytes -RootLogicalBytes $rootLogical
                Modified              = ''
                LastActivity          = (Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $newestUtcTicks)
                Stale                 = (Format-SapwoodFolderStaleDisplay -StaleSubtreeBytes $staleBytes)
                Files                 = $files
                Subfolders            = $subfolders
                CompressedSparseCount = $compressedSparse
                Flags                 = ''
                Status                = Format-SapwoodFolderStatusDisplay -Status $status
                IsFolder              = $true
                FolderIndex           = $index
                FileIndex             = -1
                AllocatedBytes        = $script:SapwoodAllocatedBytesUnknown
                UtcTicks              = [long]0
                NewestUtcTicks        = $newestUtcTicks
                StaleBytes            = $staleBytes
            })
    }

    $ownFileRange = Get-SapwoodOwnFileRange `
        -ModelLists $ModelLists `
        -FolderIndex $SelectedFolderIndex
    [int] $ownFileStart = [int]$ownFileRange[0]
    [int] $ownFileLength = [int]$ownFileRange[1]
    $fileNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileNames'
    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    $fileFlagsBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileFlagsBytes'
    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'
    $fileAllocatedBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileAllocatedBytes'
    for ($fileOffset = 0; $fileOffset -lt $ownFileLength; $fileOffset++) {
        [int] $fileIndex = $ownFileStart + $fileOffset
        $name = ''
        if ($null -ne $fileNames -and $fileIndex -lt $fileNames.Count) {
            $name = [string]$fileNames[$fileIndex]
        }

        [long] $logicalBytes = 0
        if ($null -ne $fileLogicalBytes -and $fileIndex -lt $fileLogicalBytes.Count) {
            $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        }

        [byte] $flags = 0
        if ($null -ne $fileFlagsBytes -and $fileIndex -lt $fileFlagsBytes.Count) {
            $flags = [byte]$fileFlagsBytes[$fileIndex]
        }

        [long] $utcTicks = 0
        if ($null -ne $fileUtcTicks -and $fileIndex -lt $fileUtcTicks.Count) {
            $utcTicks = [long]$fileUtcTicks[$fileIndex]
        }

        $allocatedDisplay = Get-SapwoodFileAllocatedDisplayFromLists -ModelLists $ModelLists -FileIndex $fileIndex
        if ($null -eq $allocatedDisplay) {
            $allocatedDisplay = ''
        }

        [long] $allocatedRaw = $script:SapwoodAllocatedBytesUnknown
        if ($null -ne $fileAllocatedBytes -and $fileIndex -ge 0 -and $fileIndex -lt $fileAllocatedBytes.Count) {
            $allocatedRaw = [long]$fileAllocatedBytes[$fileIndex]
        }

        $null = $rows.Add(@{
                Name                  = $name
                Logical               = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes          = $logicalBytes
                Allocated             = $allocatedDisplay
                AllocatedBytes        = $allocatedRaw
                RootPercent           = Format-SapwoodRootPercentDisplay -LogicalBytes $logicalBytes -RootLogicalBytes $rootLogical
                Modified              = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $utcTicks
                LastActivity          = ''
                Stale                 = ''
                Files                 = ''
                Subfolders            = ''
                CompressedSparseCount = ''
                Flags                 = Format-SapwoodFileFlagsDisplay -Flags $flags
                Status                = ''
                IsFolder              = $false
                FolderIndex           = -1
                FileIndex             = $fileIndex
                UtcTicks              = $utcTicks
                NewestUtcTicks        = [long]0
                StaleBytes            = [long]0
            })
    }

    $sorted = $rows | Sort-Object `
        @{ Expression = { [long]$_.LogicalBytes }; Descending = $true }, `
        @{ Expression = { [string]$_.Name }; Descending = $false }

    $result = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($row in $sorted) {
        $null = $result.Add($row)
    }

    return ,$result
}

function Get-SapwoodFolderDetailsGridSignature {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $SelectedFolderIndex = $script:SapwoodCompactRootFolderIndex
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    $null = $parts.Add([string]$SelectedFolderIndex)

    $childFolderRange = Get-SapwoodChildFolderRange `
        -ModelLists $ModelLists `
        -FolderIndex $SelectedFolderIndex
    [int] $childFolderStart = [int]$childFolderRange[0]
    [int] $childFolderLength = [int]$childFolderRange[1]
    $folderSubtreeBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $folderSubtreeFileCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFileCounts'
    $folderSubtreeFolderCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFolderCounts'
    $folderCompressedSparseCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderCompressedSparseCounts'
    $folderStatusBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderStatusBytes'
    $folderSubtreeNewestUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeNewestUtcTicks'
    for ($childOffset = 0; $childOffset -lt $childFolderLength; $childOffset++) {
        [int] $index = $childFolderStart + $childOffset
        [long] $logicalBytes = 0
        if ($null -ne $folderSubtreeBytes -and $index -lt $folderSubtreeBytes.Count) {
            $logicalBytes = [long]$folderSubtreeBytes[$index]
        }

        [int] $files = 0
        if ($null -ne $folderSubtreeFileCounts -and $index -lt $folderSubtreeFileCounts.Count) {
            $files = [int]$folderSubtreeFileCounts[$index]
        }

        [int] $subfolders = 0
        if ($null -ne $folderSubtreeFolderCounts -and $index -lt $folderSubtreeFolderCounts.Count) {
            $subfolders = [int]$folderSubtreeFolderCounts[$index]
        }

        [int] $compressedSparse = 0
        if ($null -ne $folderCompressedSparseCounts -and $index -lt $folderCompressedSparseCounts.Count) {
            $compressedSparse = [int]$folderCompressedSparseCounts[$index]
        }

        [byte] $status = 0
        if ($null -ne $folderStatusBytes -and $index -lt $folderStatusBytes.Count) {
            $status = [byte]$folderStatusBytes[$index]
        }

        [long] $staleBytes = Get-SapwoodFolderStaleSubtreeBytesFromLists `
            -ModelLists $ModelLists `
            -FolderIndex $index
        [long] $newestUtcTicks = 0
        if ($null -ne $folderSubtreeNewestUtcTicks -and $index -lt $folderSubtreeNewestUtcTicks.Count) {
            $newestUtcTicks = [long]$folderSubtreeNewestUtcTicks[$index]
        }

        $null = $parts.Add(('{0}:{1}:{2}:{3}:{4}:{5}:{6}:{7}' -f $index, $logicalBytes, $files, $subfolders, $compressedSparse, $status, $staleBytes, $newestUtcTicks))
    }

    $ownFileRange = Get-SapwoodOwnFileRange `
        -ModelLists $ModelLists `
        -FolderIndex $SelectedFolderIndex
    [int] $ownFileStart = [int]$ownFileRange[0]
    [int] $ownFileLength = [int]$ownFileRange[1]
    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    $fileAllocatedBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileAllocatedBytes'
    $fileFlagsBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileFlagsBytes'
    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'
    for ($fileOffset = 0; $fileOffset -lt $ownFileLength; $fileOffset++) {
        [int] $fileIndex = $ownFileStart + $fileOffset
        [long] $logicalBytes = 0
        if ($null -ne $fileLogicalBytes -and $fileIndex -lt $fileLogicalBytes.Count) {
            $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        }

        [long] $allocatedRaw = $script:SapwoodAllocatedBytesUnknown
        if ($null -ne $fileAllocatedBytes -and $fileIndex -lt $fileAllocatedBytes.Count) {
            $allocatedRaw = [long]$fileAllocatedBytes[$fileIndex]
        }

        [byte] $flags = 0
        if ($null -ne $fileFlagsBytes -and $fileIndex -lt $fileFlagsBytes.Count) {
            $flags = [byte]$fileFlagsBytes[$fileIndex]
        }

        [long] $utcTicks = 0
        if ($null -ne $fileUtcTicks -and $fileIndex -lt $fileUtcTicks.Count) {
            $utcTicks = [long]$fileUtcTicks[$fileIndex]
        }

        $null = $parts.Add(('{0}:{1}:{2}:{3}:{4}' -f $fileIndex, $logicalBytes, $allocatedRaw, $flags, $utcTicks))
    }

    return ($parts -join '|')
}

function Test-SapwoodUiTotalsAreProvisional {
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    return ($ScanState -eq $script:SapwoodScanState_Scanning -or
        $ScanState -eq $script:SapwoodScanState_Cancelling)
}

function Get-SapwoodCompactModelFromLists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists
    )

    if ($ModelLists -is [System.Collections.IDictionary]) {
        $props = @{}
        foreach ($entry in $ModelLists.GetEnumerator()) {
            $props[$entry.Key] = $entry.Value
        }

        return [pscustomobject]$props
    }

    return $ModelLists
}

function Test-SapwoodNameContainsTerm {
    param(
        [string] $Name,
        [Parameter(Mandatory)]
        [string] $Term
    )

    if ([string]::IsNullOrEmpty($Name)) {
        return $false
    }

    return ($Name.IndexOf($Term, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
}

function Get-SapwoodFindResultRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [string] $Term,

        [Parameter()]
        [int] $MaxResults = $script:SapwoodFindMaxResults
    )

    $rows = [System.Collections.Generic.List[hashtable]]::new()
    $isCapped = $false
    if ($MaxResults -lt 1) {
        return [pscustomobject]@{
            Rows     = $rows
            IsCapped = $true
        }
    }

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $folderSubtreeBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $folderNewestTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeNewestUtcTicks'
    $fileNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileNames'
    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'

    $folderCount = 0
    if ($null -ne $folderNames) {
        $folderCount = $folderNames.Count
    }

    $stoppedForCap = $false
    for ($folderIndex = 0; $folderIndex -lt $folderCount; $folderIndex++) {
        $name = [string]$folderNames[$folderIndex]
        if (-not (Test-SapwoodNameContainsTerm -Name $name -Term $Term)) {
            continue
        }

        if ($rows.Count -ge $MaxResults) {
            $isCapped = $true
            $stoppedForCap = $true
            break
        }

        [long] $logicalBytes = 0
        if ($null -ne $folderSubtreeBytes -and $folderIndex -lt $folderSubtreeBytes.Count) {
            $logicalBytes = [long]$folderSubtreeBytes[$folderIndex]
        }

        [long] $activityTicks = 0
        if ($null -ne $folderNewestTicks -and $folderIndex -lt $folderNewestTicks.Count) {
            $activityTicks = [long]$folderNewestTicks[$folderIndex]
        }

        $path = ''
        try {
            $path = Get-FolderPath -Model $model -Index $folderIndex
        }
        catch {
            $path = ''
        }

        $null = $rows.Add(@{
                Name             = $name
                Kind             = 'Folder'
                Path             = $path
                Logical          = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes     = $logicalBytes
                Activity         = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $activityTicks
                ActivityUtcTicks = $activityTicks
                IsFolder         = $true
                FolderIndex      = $folderIndex
                FileIndex        = -1
            })
    }

    $fileCount = 0
    if (-not $stoppedForCap -and $null -ne $fileNames) {
        $fileCount = $fileNames.Count
    }

    for ($fileIndex = 0; $fileIndex -lt $fileCount; $fileIndex++) {
        $name = [string]$fileNames[$fileIndex]
        if (-not (Test-SapwoodNameContainsTerm -Name $name -Term $Term)) {
            continue
        }

        if ($rows.Count -ge $MaxResults) {
            $isCapped = $true
            break
        }

        [long] $logicalBytes = 0
        if ($null -ne $fileLogicalBytes -and $fileIndex -lt $fileLogicalBytes.Count) {
            $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        }

        [long] $activityTicks = 0
        if ($null -ne $fileUtcTicks -and $fileIndex -lt $fileUtcTicks.Count) {
            $activityTicks = [long]$fileUtcTicks[$fileIndex]
        }

        $path = ''
        try {
            $path = Get-FilePath -Model $model -FileIndex $fileIndex
        }
        catch {
            $path = ''
        }

        $null = $rows.Add(@{
                Name             = $name
                Kind             = 'File'
                Path             = $path
                Logical          = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes     = $logicalBytes
                Activity         = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $activityTicks
                ActivityUtcTicks = $activityTicks
                IsFolder         = $false
                FolderIndex      = -1
                FileIndex        = $fileIndex
            })
    }

    $sorted = $rows | Sort-Object `
        @{ Expression = { [long]$_.LogicalBytes }; Descending = $true }, `
        @{ Expression = { [string]$_.Name }; Descending = $false }

    $result = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($row in @($sorted)) {
        if ($null -ne $row) {
            $null = $result.Add($row)
        }
    }

    return [pscustomobject]@{
        Rows     = $result
        IsCapped = $isCapped
    }
}

function Update-SapwoodFindTabPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindTabItem'
    $provisional = Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState)
    if ($provisional) {
        $tab.Header = 'Find (provisional)'
    }
    else {
        $tab.Header = 'Find'
    }

    $banner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindResultsBannerText'
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($provisional -and [bool]$ctx.FindHasRun) {
        $null = $parts.Add($script:SapwoodFindProvisionalBanner)
    }

    if ([bool]$ctx.FindHasRun -and [bool]$ctx.FindIsCapped) {
        $null = $parts.Add($script:SapwoodFindCapBanner)
    }

    if ($parts.Count -eq 0) {
        $banner.Text = ''
        $banner.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }

    $banner.Text = ($parts -join ' ')
    $banner.Visibility = [System.Windows.Visibility]::Visible
}

function Invoke-SapwoodUiRunFind {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $findBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindTextBox'
    $term = [string]$findBox.Text
    if ($term.Length -lt $script:SapwoodFindMinTermLength) {
        $status = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'StatusTextBlock'
        $status.Text = $script:SapwoodFindMinLengthStatus
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $modelLists = $ctx.UiModelLists
    if ($null -eq $modelLists) {
        $modelLists = Copy-SapwoodCompactModelLists
    }

    $found = Get-SapwoodFindResultRows -ModelLists $modelLists -Term $term
    $ctx.FindHasRun = $true
    $ctx.FindIsCapped = [bool]$found.IsCapped
    $ctx.FindTerm = $term

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
    $rows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $grid -Rows $found.Rows
    $grid.ItemsSource = $rows
    Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $grid
    Update-SapwoodFindTabPresentation -Window $Window

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $findTab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindTabItem'
    $tabControl.SelectedItem = $findTab
}

# =============================================================================
# Section: keyword search and discovery (names only; no file contents)
# =============================================================================

function Get-SapwoodKeywordListFromText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Text,

        [Parameter()]
        [int] $MinLength = $script:SapwoodKeywordMinLength,

        [Parameter()]
        [int] $MaxKeywords = $script:SapwoodKeywordsMaxKeywords
    )

    $keywords = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    [int] $skippedShort = 0
    [int] $skippedDuplicate = 0
    [bool] $truncated = $false

    if (-not [string]::IsNullOrEmpty($Text)) {
        foreach ($rawLine in ($Text -split "`r?`n")) {
            $line = ([string]$rawLine).Trim()
            if ($line.Length -eq 0 -or $line.StartsWith('#')) {
                continue
            }

            if ($line.Length -lt $MinLength) {
                $skippedShort++
                continue
            }

            if (-not $seen.Add($line)) {
                $skippedDuplicate++
                continue
            }

            if ($keywords.Count -ge $MaxKeywords) {
                $truncated = $true
                break
            }

            $null = $keywords.Add($line)
        }
    }

    return [pscustomobject]@{
        Keywords         = [string[]]$keywords.ToArray()
        SkippedShort     = $skippedShort
        SkippedDuplicate = $skippedDuplicate
        Truncated        = $truncated
    }
}

function Read-SapwoodKeywordFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    $trimmed = $Path.Trim()
    if ([string]::IsNullOrEmpty($trimmed)) {
        throw 'Keyword file path is empty.'
    }

    $fullPath = [System.IO.Path]::GetFullPath($trimmed)
    if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
        throw ('Keyword file not found: {0}' -f $fullPath)
    }

    $text = [System.IO.File]::ReadAllText($fullPath)
    $parsed = Get-SapwoodKeywordListFromText -Text $text
    return [pscustomobject]@{
        Path             = $fullPath
        Text             = $text
        Keywords         = $parsed.Keywords
        SkippedShort     = $parsed.SkippedShort
        SkippedDuplicate = $parsed.SkippedDuplicate
        Truncated        = $parsed.Truncated
    }
}

function New-SapwoodKeywordPrefilterRegex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string[]] $Keywords
    )

    # One alternation over all keywords is the fast pre-filter; each candidate name is then confirmed
    # per keyword with an ordinal ignore-case IndexOf so match semantics equal the Find box.
    $escaped = foreach ($keyword in $Keywords) { [regex]::Escape($keyword) }
    $pattern = '(?:' + ($escaped -join '|') + ')'
    $options = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor
        [System.Text.RegularExpressions.RegexOptions]::CultureInvariant
    return [regex]::new($pattern, $options)
}

function Get-SapwoodKeywordIndicesForName {
    param(
        [string] $Name,
        [string[]] $Keywords
    )

    if ([string]::IsNullOrEmpty($Name)) {
        return $null
    }

    $hits = $null
    $comparison = [System.StringComparison]::OrdinalIgnoreCase
    for ($k = 0; $k -lt $Keywords.Length; $k++) {
        if ($Name.IndexOf($Keywords[$k], $comparison) -ge 0) {
            if ($null -eq $hits) {
                $hits = [System.Collections.Generic.List[int]]::new()
            }

            $null = $hits.Add($k)
        }
    }

    if ($null -eq $hits) {
        return $null
    }

    return ,([int[]]$hits.ToArray())
}

function Invoke-SapwoodKeywordSearch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Keywords
    )

    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $fileNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileNames'
    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'

    [int] $keywordCount = $Keywords.Length
    $keywordFolderHits = [int[]]::new($keywordCount)
    $keywordFileHits = [int[]]::new($keywordCount)
    $keywordFileBytes = [long[]]::new($keywordCount)

    $folderHitIndices = [System.Collections.Generic.List[int]]::new()
    $folderHitKeywordIndices = [System.Collections.Generic.List[int[]]]::new()
    $fileHitIndices = [System.Collections.Generic.List[int]]::new()
    $fileHitKeywordIndices = [System.Collections.Generic.List[int[]]]::new()

    [int] $folderCount = 0
    if ($null -ne $folderNames) {
        $folderCount = $folderNames.Count
    }

    [int] $fileCount = 0
    if ($null -ne $fileNames) {
        $fileCount = $fileNames.Count
    }

    if ($keywordCount -gt 0) {
        $prefilter = New-SapwoodKeywordPrefilterRegex -Keywords $Keywords

        for ($folderIndex = 0; $folderIndex -lt $folderCount; $folderIndex++) {
            $name = [string]$folderNames[$folderIndex]
            if ([string]::IsNullOrEmpty($name) -or -not $prefilter.IsMatch($name)) {
                continue
            }

            $matched = Get-SapwoodKeywordIndicesForName -Name $name -Keywords $Keywords
            if ($null -eq $matched) {
                continue
            }

            $null = $folderHitIndices.Add($folderIndex)
            $null = $folderHitKeywordIndices.Add($matched)
            foreach ($k in $matched) {
                $keywordFolderHits[$k]++
            }
        }

        for ($fileIndex = 0; $fileIndex -lt $fileCount; $fileIndex++) {
            $name = [string]$fileNames[$fileIndex]
            if ([string]::IsNullOrEmpty($name) -or -not $prefilter.IsMatch($name)) {
                continue
            }

            $matched = Get-SapwoodKeywordIndicesForName -Name $name -Keywords $Keywords
            if ($null -eq $matched) {
                continue
            }

            [long] $bytes = 0
            if ($null -ne $fileLogicalBytes -and $fileIndex -lt $fileLogicalBytes.Count) {
                $bytes = [long]$fileLogicalBytes[$fileIndex]
            }

            $null = $fileHitIndices.Add($fileIndex)
            $null = $fileHitKeywordIndices.Add($matched)
            foreach ($k in $matched) {
                $keywordFileHits[$k]++
                $keywordFileBytes[$k] += $bytes
            }
        }
    }

    return [pscustomobject]@{
        Keywords                = $Keywords
        FolderCount             = $folderCount
        FileCount               = $fileCount
        FolderHitIndices        = $folderHitIndices
        FolderHitKeywordIndices = $folderHitKeywordIndices
        FileHitIndices          = $fileHitIndices
        FileHitKeywordIndices   = $fileHitKeywordIndices
        KeywordFolderHits       = $keywordFolderHits
        KeywordFileHits         = $keywordFileHits
        KeywordFileBytes        = $keywordFileBytes
    }
}

function Test-SapwoodKeywordHitMatchesFilter {
    param(
        [int[]] $HitKeywordIndices,
        [int] $KeywordIndex
    )

    if ($KeywordIndex -lt 0) {
        return $true
    }

    return ([System.Array]::IndexOf($HitKeywordIndices, $KeywordIndex) -ge 0)
}

function Format-SapwoodKeywordNames {
    param(
        [string[]] $Keywords,
        [int[]] $KeywordIndices
    )

    if ($null -eq $KeywordIndices -or $KeywordIndices.Length -eq 0) {
        return ''
    }

    $names = foreach ($k in $KeywordIndices) {
        if ($k -ge 0 -and $k -lt $Keywords.Length) {
            $Keywords[$k]
        }
    }

    return ([string[]]@($names) -join $script:SapwoodKeywordsJoinSeparator)
}

function Get-SapwoodKeywordSummaryRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Search
    )

    $rows = [System.Collections.Generic.List[hashtable]]::new()
    $keywords = [string[]]$Search.Keywords
    for ($k = 0; $k -lt $keywords.Length; $k++) {
        [long] $bytes = [long]$Search.KeywordFileBytes[$k]
        $null = $rows.Add(@{
                Keyword      = $keywords[$k]
                KeywordIndex = $k
                FolderHits   = [int]$Search.KeywordFolderHits[$k]
                FileHits     = [int]$Search.KeywordFileHits[$k]
                Logical      = Format-SapwoodBinarySize -ByteCount $bytes
                LogicalBytes = $bytes
            })
    }

    return ,$rows
}

function Get-SapwoodKeywordHitCounts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Search,

        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $KeywordIndex = -1
    )

    $folderParents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderParentIndices'
    $fileParents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileParentFolderIndices'
    [int] $folderCount = [int]$Search.FolderCount
    $own = [int[]]::new($folderCount)
    $subtree = [int[]]::new($folderCount)

    $addHitUnder = {
        param([int] $Parent)
        if ($Parent -lt 0 -or $Parent -ge $folderCount) {
            return
        }

        $own[$Parent]++
        [int] $cursor = $Parent
        while ($cursor -ge 0 -and $cursor -lt $folderCount) {
            $subtree[$cursor]++
            if ($null -eq $folderParents -or $cursor -ge $folderParents.Count) {
                break
            }

            $cursor = [int]$folderParents[$cursor]
        }
    }

    $fileHits = $Search.FileHitIndices
    $fileHitKeywords = $Search.FileHitKeywordIndices
    for ($i = 0; $i -lt $fileHits.Count; $i++) {
        if (-not (Test-SapwoodKeywordHitMatchesFilter -HitKeywordIndices $fileHitKeywords[$i] -KeywordIndex $KeywordIndex)) {
            continue
        }

        [int] $fileIndex = $fileHits[$i]
        if ($null -eq $fileParents -or $fileIndex -ge $fileParents.Count) {
            continue
        }

        & $addHitUnder -Parent ([int]$fileParents[$fileIndex])
    }

    $folderHits = $Search.FolderHitIndices
    $folderHitKeywords = $Search.FolderHitKeywordIndices
    for ($i = 0; $i -lt $folderHits.Count; $i++) {
        if (-not (Test-SapwoodKeywordHitMatchesFilter -HitKeywordIndices $folderHitKeywords[$i] -KeywordIndex $KeywordIndex)) {
            continue
        }

        [int] $folderIndex = $folderHits[$i]
        if ($null -eq $folderParents -or $folderIndex -ge $folderParents.Count) {
            continue
        }

        & $addHitUnder -Parent ([int]$folderParents[$folderIndex])
    }

    return [pscustomobject]@{
        Own     = $own
        Subtree = $subtree
    }
}

function Get-SapwoodKeywordFolderRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Search,

        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $KeywordIndex = -1,

        [Parameter()]
        [int] $MaxRows = $script:SapwoodKeywordsMaxRows
    )

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $folderSubtreeBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $folderNewestTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeNewestUtcTicks'
    $keywords = [string[]]$Search.Keywords
    [int] $folderCount = [int]$Search.FolderCount

    $counts = Get-SapwoodKeywordHitCounts -Search $Search -ModelLists $ModelLists -KeywordIndex $KeywordIndex
    $own = $counts.Own
    $subtree = $counts.Subtree

    # Folders whose own name matched (filtered) keep their keyword list; every other folder with hits below it is a hotspot.
    $nameMatchKeywords = [System.Collections.Generic.Dictionary[int, int[]]]::new()
    $folderHits = $Search.FolderHitIndices
    $folderHitKeywords = $Search.FolderHitKeywordIndices
    for ($i = 0; $i -lt $folderHits.Count; $i++) {
        $matched = $folderHitKeywords[$i]
        if (-not (Test-SapwoodKeywordHitMatchesFilter -HitKeywordIndices $matched -KeywordIndex $KeywordIndex)) {
            continue
        }

        $nameMatchKeywords[[int]$folderHits[$i]] = $matched
    }

    $candidates = [System.Collections.Generic.List[int]]::new()
    for ($folderIndex = 0; $folderIndex -lt $folderCount; $folderIndex++) {
        if ($subtree[$folderIndex] -gt 0 -or $nameMatchKeywords.ContainsKey($folderIndex)) {
            $null = $candidates.Add($folderIndex)
        }
    }

    [int] $totalCount = $candidates.Count
    if ($totalCount -eq 0) {
        return [pscustomobject]@{
            Rows       = [System.Collections.Generic.List[hashtable]]::new()
            TotalCount = 0
            IsCapped   = $false
        }
    }

    # Rank: own hits desc, then subtree hits desc. Composite long key, ascending Array.Sort, read from the end.
    $keys = [long[]]::new($totalCount)
    $items = [int[]]::new($totalCount)
    for ($i = 0; $i -lt $totalCount; $i++) {
        [int] $folderIndex = $candidates[$i]
        $keys[$i] = ([long]$own[$folderIndex] -shl 32) + [long]$subtree[$folderIndex]
        $items[$i] = $folderIndex
    }

    [System.Array]::Sort($keys, $items)

    [int] $take = [Math]::Min($MaxRows, $totalCount)
    $rows = [System.Collections.Generic.List[hashtable]]::new($take)
    for ($i = $totalCount - 1; $i -ge $totalCount - $take; $i--) {
        [int] $folderIndex = $items[$i]
        $name = ''
        if ($null -ne $folderNames -and $folderIndex -lt $folderNames.Count) {
            $name = [string]$folderNames[$folderIndex]
        }

        [long] $logicalBytes = 0
        if ($null -ne $folderSubtreeBytes -and $folderIndex -lt $folderSubtreeBytes.Count) {
            $logicalBytes = [long]$folderSubtreeBytes[$folderIndex]
        }

        [long] $activityTicks = 0
        if ($null -ne $folderNewestTicks -and $folderIndex -lt $folderNewestTicks.Count) {
            $activityTicks = [long]$folderNewestTicks[$folderIndex]
        }

        $path = ''
        try {
            $path = Get-FolderPath -Model $model -Index $folderIndex
        }
        catch {
            $path = ''
        }

        $kind = $script:SapwoodKeywordsFolderKind_Hotspot
        $matchedText = ''
        if ($nameMatchKeywords.ContainsKey($folderIndex)) {
            $kind = $script:SapwoodKeywordsFolderKind_NameMatch
            $matchedText = Format-SapwoodKeywordNames -Keywords $keywords -KeywordIndices $nameMatchKeywords[$folderIndex]
        }

        $null = $rows.Add(@{
                Name             = $name
                Kind             = $kind
                Keywords         = $matchedText
                OwnHits          = [int]$own[$folderIndex]
                SubtreeHits      = [int]$subtree[$folderIndex]
                Path             = $path
                Logical          = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes     = $logicalBytes
                Activity         = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $activityTicks
                ActivityUtcTicks = $activityTicks
                IsFolder         = $true
                FolderIndex      = $folderIndex
                FileIndex        = -1
            })
    }

    return [pscustomobject]@{
        Rows       = $rows
        TotalCount = $totalCount
        IsCapped   = ($totalCount -gt $take)
    }
}

function Get-SapwoodKeywordFileRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Search,

        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int] $KeywordIndex = -1,

        [Parameter()]
        [int] $MaxRows = $script:SapwoodKeywordsMaxRows
    )

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
    $fileNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileNames'
    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'
    $keywords = [string[]]$Search.Keywords

    $fileHits = $Search.FileHitIndices
    $fileHitKeywords = $Search.FileHitKeywordIndices
    $selected = [System.Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $fileHits.Count; $i++) {
        if (Test-SapwoodKeywordHitMatchesFilter -HitKeywordIndices $fileHitKeywords[$i] -KeywordIndex $KeywordIndex) {
            $null = $selected.Add($i)
        }
    }

    [int] $totalCount = $selected.Count
    if ($totalCount -eq 0) {
        return [pscustomobject]@{
            Rows       = [System.Collections.Generic.List[hashtable]]::new()
            TotalCount = 0
            IsCapped   = $false
        }
    }

    # Logical bytes descending via ascending Array.Sort read from the end; rows are built only for the kept slice.
    $keys = [long[]]::new($totalCount)
    $items = [int[]]::new($totalCount)
    for ($i = 0; $i -lt $totalCount; $i++) {
        [int] $hitPosition = $selected[$i]
        [int] $fileIndex = $fileHits[$hitPosition]
        [long] $bytes = 0
        if ($null -ne $fileLogicalBytes -and $fileIndex -lt $fileLogicalBytes.Count) {
            $bytes = [long]$fileLogicalBytes[$fileIndex]
        }

        $keys[$i] = $bytes
        $items[$i] = $hitPosition
    }

    [System.Array]::Sort($keys, $items)

    [int] $take = [Math]::Min($MaxRows, $totalCount)
    $rows = [System.Collections.Generic.List[hashtable]]::new($take)
    for ($i = $totalCount - 1; $i -ge $totalCount - $take; $i--) {
        [int] $hitPosition = $items[$i]
        [int] $fileIndex = $fileHits[$hitPosition]
        $name = ''
        if ($null -ne $fileNames -and $fileIndex -lt $fileNames.Count) {
            $name = [string]$fileNames[$fileIndex]
        }

        [long] $logicalBytes = $keys[$i]
        [long] $activityTicks = 0
        if ($null -ne $fileUtcTicks -and $fileIndex -lt $fileUtcTicks.Count) {
            $activityTicks = [long]$fileUtcTicks[$fileIndex]
        }

        $path = ''
        try {
            $path = Get-FilePath -Model $model -FileIndex $fileIndex
        }
        catch {
            $path = ''
        }

        $null = $rows.Add(@{
                Name             = $name
                Kind             = 'File'
                Keywords         = Format-SapwoodKeywordNames -Keywords $keywords -KeywordIndices $fileHitKeywords[$hitPosition]
                Path             = $path
                Logical          = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes     = $logicalBytes
                Activity         = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $activityTicks
                ActivityUtcTicks = $activityTicks
                IsFolder         = $false
                FolderIndex      = -1
                FileIndex        = $fileIndex
            })
    }

    return [pscustomobject]@{
        Rows       = $rows
        TotalCount = $totalCount
        IsCapped   = ($totalCount -gt $take)
    }
}

function Get-SapwoodKeywordReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]] $Keywords,

        [Parameter()]
        [int] $KeywordIndex = -1,

        [Parameter()]
        [int] $MaxRows = $script:SapwoodKeywordsMaxRows
    )

    $search = Invoke-SapwoodKeywordSearch -ModelLists $ModelLists -Keywords $Keywords
    $folderView = Get-SapwoodKeywordFolderRows -Search $search -ModelLists $ModelLists -KeywordIndex $KeywordIndex -MaxRows $MaxRows
    $fileView = Get-SapwoodKeywordFileRows -Search $search -ModelLists $ModelLists -KeywordIndex $KeywordIndex -MaxRows $MaxRows

    return [pscustomobject]@{
        Search      = $search
        SummaryRows = Get-SapwoodKeywordSummaryRows -Search $search
        FolderRows  = $folderView.Rows
        FolderTotal = [int]$folderView.TotalCount
        FileRows    = $fileView.Rows
        FileTotal   = [int]$fileView.TotalCount
        IsCapped    = ([bool]$folderView.IsCapped -or [bool]$fileView.IsCapped)
    }
}

function Test-SapwoodUiKeywordsTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Keywords*')
    }

    return $false
}

function Get-SapwoodUiKeywordsActiveGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $name = [string]$ctx.KeywordsActiveGridName
    if ($name -ne 'KeywordsFilesGrid') {
        $name = 'KeywordsFoldersGrid'
    }

    return Get-SapwoodMainWindowNamedElement -Window $Window -Name $name
}

function Update-SapwoodKeywordsTabPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsTabItem'
    $provisional = Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState)
    if ($provisional) {
        $tab.Header = 'Keywords (provisional)'
    }
    else {
        $tab.Header = 'Keywords'
    }

    $banner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsBannerText'
    $parts = [System.Collections.Generic.List[string]]::new()
    if ($provisional -and [bool]$ctx.KeywordsHasRun) {
        $null = $parts.Add($script:SapwoodKeywordsProvisionalBanner)
    }

    if ([bool]$ctx.KeywordsHasRun -and [bool]$ctx.KeywordsIsCapped) {
        $null = $parts.Add($script:SapwoodKeywordsCapBanner)
    }

    if ($parts.Count -eq 0) {
        $banner.Text = ''
        $banner.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }

    $banner.Text = ($parts -join ' ')
    $banner.Visibility = [System.Windows.Visibility]::Visible
}

function Get-SapwoodKeywordsSelectedKeyword {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    [int] $index = [int]$ctx.KeywordsSelectedIndex
    $keywords = [string[]]@($ctx.KeywordsList)
    if ($index -lt 0 -or $index -ge $keywords.Length) {
        return ''
    }

    return $keywords[$index]
}

function Update-SapwoodKeywordsDetailGrids {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $foldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFoldersGrid'
    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFilesGrid'
    $foldersHeader = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFoldersHeaderText'
    $filesHeader = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFilesHeaderText'
    $showAllButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsShowAllButton'

    $search = $ctx.KeywordsSearch
    $modelLists = $ctx.UiModelLists
    if ($null -eq $search -or $null -eq $modelLists) {
        $foldersGrid.ItemsSource = @()
        $filesGrid.ItemsSource = @()
        $foldersHeader.Text = 'Folders'
        $filesHeader.Text = 'Files'
        $showAllButton.IsEnabled = $false
        $ctx.KeywordsIsCapped = $false
        Update-SapwoodKeywordsTabPresentation -Window $Window
        return
    }

    [int] $keywordIndex = [int]$ctx.KeywordsSelectedIndex
    $folderView = Get-SapwoodKeywordFolderRows -Search $search -ModelLists $modelLists -KeywordIndex $keywordIndex
    $fileView = Get-SapwoodKeywordFileRows -Search $search -ModelLists $modelLists -KeywordIndex $keywordIndex

    $folderRows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $foldersGrid -Rows $folderView.Rows
    $foldersGrid.ItemsSource = $folderRows
    Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $foldersGrid

    $fileRows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $filesGrid -Rows $fileView.Rows
    $filesGrid.ItemsSource = $fileRows
    Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $filesGrid

    $selectedKeyword = Get-SapwoodKeywordsSelectedKeyword -Window $Window
    $scopeSuffix = ''
    if (-not [string]::IsNullOrEmpty($selectedKeyword)) {
        $scopeSuffix = (' for "{0}"' -f $selectedKeyword)
    }

    $foldersHeader.Text = ('Folders{0} — {1:N0} shown of {2:N0}' -f $scopeSuffix, $folderView.Rows.Count, $folderView.TotalCount)
    $filesHeader.Text = ('Files{0} — {1:N0} shown of {2:N0}' -f $scopeSuffix, $fileView.Rows.Count, $fileView.TotalCount)
    $showAllButton.IsEnabled = ($keywordIndex -ge 0)
    $ctx.KeywordsIsCapped = ([bool]$folderView.IsCapped -or [bool]$fileView.IsCapped)
    Update-SapwoodKeywordsTabPresentation -Window $Window
}

function Invoke-SapwoodUiRunKeywords {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $status = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'StatusTextBlock'
    $keywordsBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsTextBox'
    $parsed = Get-SapwoodKeywordListFromText -Text ([string]$keywordsBox.Text)
    if ($parsed.Keywords.Length -eq 0) {
        $status.Text = $script:SapwoodKeywordsEmptyStatus
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $modelLists = $ctx.UiModelLists
    if ($null -eq $modelLists) {
        $modelLists = Copy-SapwoodCompactModelLists
    }

    $search = Invoke-SapwoodKeywordSearch -ModelLists $modelLists -Keywords $parsed.Keywords
    $ctx.KeywordsHasRun = $true
    $ctx.KeywordsList = $parsed.Keywords
    $ctx.KeywordsSearch = $search
    $ctx.KeywordsSelectedIndex = -1

    $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
    $summaryRows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $summaryGrid -Rows (Get-SapwoodKeywordSummaryRows -Search $search)
    $summaryGrid.ItemsSource = $summaryRows
    $summaryGrid.SelectedItem = $null
    Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $summaryGrid

    Update-SapwoodKeywordsDetailGrids -Window $Window

    if ($parsed.Truncated) {
        $status.Text = $script:SapwoodKeywordsTooManyStatus
    }
    else {
        $status.Text = ('Matched {0:N0} keywords: {1:N0} folder names, {2:N0} files.' -f `
            $parsed.Keywords.Length, $search.FolderHitIndices.Count, $search.FileHitIndices.Count)
    }

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $keywordsTab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsTabItem'
    $tabControl.SelectedItem = $keywordsTab
}

function Invoke-SapwoodUiHandleKeywordsSummarySelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
    $row = $summaryGrid.SelectedItem
    [int] $newIndex = -1
    if ($null -ne $row) {
        $raw = Get-SapwoodRowIntProperty -Row $row -Name 'KeywordIndex'
        if ($null -ne $raw) {
            $newIndex = [int]$raw
        }
    }

    if ($newIndex -eq [int]$ctx.KeywordsSelectedIndex) {
        return
    }

    $ctx.KeywordsSelectedIndex = $newIndex
    if ([bool]$ctx.KeywordsHasRun) {
        Update-SapwoodKeywordsDetailGrids -Window $Window
    }
}

function Invoke-SapwoodUiHandleKeywordsShowAll {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
    $summaryGrid.SelectedItem = $null
    Invoke-SapwoodUiHandleKeywordsSummarySelection -Window $Window
}

function Invoke-SapwoodShowOpenKeywordFileDialog {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Owner,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('OpenKeywordFileDialogResult')) {
        $mockResult = $TestOverride['OpenKeywordFileDialogResult']
        if ($null -eq $mockResult) {
            return $null
        }

        return [string]$mockResult
    }

    $dialog = [Microsoft.Win32.OpenFileDialog]::new()
    $dialog.Title = 'Load keyword list'
    $dialog.Filter = 'Text files (*.txt)|*.txt|All files (*.*)|*.*'
    $dialog.Multiselect = $false
    $dialog.CheckFileExists = $true

    $accepted = $false
    if ($null -ne $Owner) {
        $accepted = [bool]$dialog.ShowDialog($Owner)
    }
    else {
        $accepted = [bool]$dialog.ShowDialog()
    }

    if (-not $accepted) {
        return $null
    }

    return [string]$dialog.FileName
}

function Invoke-SapwoodUiHandleKeywordsLoad {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $status = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'StatusTextBlock'
    $path = Invoke-SapwoodShowOpenKeywordFileDialog -Owner $Window -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Loaded = $false
            Path   = $null
        }
    }

    try {
        $loaded = Read-SapwoodKeywordFile -Path $path
    }
    catch {
        $status.Text = ($script:SapwoodKeywordsLoadErrorStatus -f $_.Exception.Message)
        return [pscustomobject]@{
            Loaded = $false
            Path   = $path
            Error  = $_.Exception.Message
        }
    }

    $keywordsBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsTextBox'
    $keywordsBox.Text = ([string[]]$loaded.Keywords -join [Environment]::NewLine)

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -ne $ctx.UiModelLists -and $loaded.Keywords.Length -gt 0) {
        Invoke-SapwoodUiRunKeywords -Window $Window
    }
    else {
        $status.Text = ('Loaded {0:N0} keywords from {1}.' -f $loaded.Keywords.Length, $loaded.Path)
    }

    return [pscustomobject]@{
        Loaded       = $true
        Path         = $loaded.Path
        KeywordCount = $loaded.Keywords.Length
    }
}

function Clear-SapwoodUiKeywordsResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    # The keyword list in the text box stays; only results tied to the previous scan model are dropped.
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.KeywordsHasRun = $false
    $ctx.KeywordsIsCapped = $false
    $ctx.KeywordsSearch = $null
    $ctx.KeywordsSelectedIndex = -1
    $ctx.KeywordsActiveGridName = 'KeywordsFoldersGrid'

    $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
    $summaryGrid.ItemsSource = @()
    Update-SapwoodKeywordsDetailGrids -Window $Window
}

function Update-SapwoodUiPathActionFromKeywordsSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $grid = Get-SapwoodUiKeywordsActiveGrid -Window $Window
    $selected = $grid.SelectedItem
    if ($null -eq $selected) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    $target = Get-SapwoodPathActionTargetFromFolderDetailsRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $target) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiPathActionTarget -Window $Window -Path $target.Path -IsFile $target.IsFile
    $showTarget = Get-SapwoodShowInTreeTargetFromFolderDetailsRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $showTarget) {
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiShowInTreeTarget `
        -Window $Window `
        -FolderIndex $showTarget.FolderIndex `
        -FileIndex $showTarget.FileIndex
}

function Set-SapwoodUiKeywordsActiveGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [ValidateSet('KeywordsFoldersGrid', 'KeywordsFilesGrid')]
        [string] $GridName
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name $GridName
    if ($null -eq $grid.SelectedItem) {
        return
    }

    $ctx.KeywordsActiveGridName = $GridName
    $otherName = if ($GridName -eq 'KeywordsFilesGrid') { 'KeywordsFoldersGrid' } else { 'KeywordsFilesGrid' }
    $other = Get-SapwoodMainWindowNamedElement -Window $Window -Name $otherName
    if ($null -ne $other.SelectedItem) {
        $other.SelectedItem = $null
    }
}

function Invoke-SapwoodUiHandleKeywordsGridActivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $grid = Get-SapwoodUiKeywordsActiveGrid -Window $Window
    $row = $grid.SelectedItem
    if ($null -eq $row) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $isFolder = $false
    if ($row -is [System.Collections.IDictionary]) {
        if ($row.Contains('IsFolder')) {
            $isFolder = [bool]$row['IsFolder']
        }
    }
    elseif ($null -ne $row.PSObject.Properties['IsFolder']) {
        $isFolder = [bool]$row.IsFolder
    }

    if ($isFolder) {
        $folderIndex = Get-SapwoodRowIntProperty -Row $row -Name 'FolderIndex'
        if ($null -eq $folderIndex -or $folderIndex -lt 0) {
            return [pscustomobject]@{
                Handled = $false
            }
        }

        if ($TestOverride.ContainsKey('SelectFolderInTree')) {
            $selectStub = $TestOverride['SelectFolderInTree']
            if ($null -ne $selectStub) {
                & $selectStub -Window $Window -FolderIndex ([int]$folderIndex) -FileIndex -1
            }
        }
        else {
            $null = Select-SapwoodFolderInTree `
                -Window $Window `
                -FolderIndex ([int]$folderIndex) `
                -FileIndex -1
        }

        return [pscustomobject]@{
            Handled     = $true
            Action      = 'SelectInTree'
            FolderIndex = [int]$folderIndex
            FileIndex   = -1
        }
    }

    Update-SapwoodUiPathActionFromKeywordsSelection -Window $Window
    $openResult = Invoke-SapwoodUiHandleOpenInExplorer -Window $Window -TestOverride $TestOverride
    return [pscustomobject]@{
        Handled    = $true
        Action     = 'OpenInExplorer'
        OpenResult = $openResult
    }
}

function Register-SapwoodKeywordsTabEventHandlers {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $runKeywords = ${function:Invoke-SapwoodUiRunKeywords}
    $runButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsRunButton'
    $runClickHandler = {
        param($Sender, $EventArgs)
        & $runKeywords -Window $Window
    }.GetNewClosure()
    $runButton.Add_Click($runClickHandler)

    $keywordsBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsTextBox'
    $keywordsBoxKeyHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter -and
            $EventArgs.Key -ne [System.Windows.Input.Key]::Return) {
            return
        }

        if (([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne [System.Windows.Input.ModifierKeys]::Control) {
            return
        }

        & $runKeywords -Window $Window
        $EventArgs.Handled = $true
    }.GetNewClosure()
    $keywordsBox.Add_PreviewKeyDown($keywordsBoxKeyHandler)

    $loadKeywords = ${function:Invoke-SapwoodUiHandleKeywordsLoad}
    $loadButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsLoadButton'
    $loadClickHandler = {
        param($Sender, $EventArgs)
        & $loadKeywords -Window $Window -TestOverride $TestOverride | Out-Null
    }.GetNewClosure()
    $loadButton.Add_Click($loadClickHandler)

    $showAll = ${function:Invoke-SapwoodUiHandleKeywordsShowAll}
    $showAllButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsShowAllButton'
    $showAllClickHandler = {
        param($Sender, $EventArgs)
        & $showAll -Window $Window
    }.GetNewClosure()
    $showAllButton.Add_Click($showAllClickHandler)

    $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
    Register-SapwoodDataGridSortingHandler -Window $Window -Grid $summaryGrid
    $summarySelection = ${function:Invoke-SapwoodUiHandleKeywordsSummarySelection}
    $summarySelectionHandler = {
        param($Sender, $EventArgs)
        & $summarySelection -Window $Window
    }.GetNewClosure()
    $summaryGrid.Add_SelectionChanged($summarySelectionHandler)

    $setActiveGrid = ${function:Set-SapwoodUiKeywordsActiveGrid}
    $updateKeywordsPathAction = ${function:Update-SapwoodUiPathActionFromKeywordsSelection}
    $updatePathActionButtons = ${function:Update-SapwoodPathActionButtons}
    $gridActivate = ${function:Invoke-SapwoodUiHandleKeywordsGridActivate}
    foreach ($gridName in @('KeywordsFoldersGrid', 'KeywordsFilesGrid')) {
        $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name $gridName
        Register-SapwoodDataGridSortingHandler -Window $Window -Grid $grid

        $selectionHandler = {
            param($Sender, $EventArgs)
            & $setActiveGrid -Window $Window -GridName $gridName
            & $updateKeywordsPathAction -Window $Window
            & $updatePathActionButtons -Window $Window
        }.GetNewClosure()
        $grid.Add_SelectionChanged($selectionHandler)

        $doubleClickHandler = {
            param($Sender, $EventArgs)
            & $gridActivate -Window $Window -TestOverride $TestOverride | Out-Null
        }.GetNewClosure()
        $grid.Add_MouseDoubleClick($doubleClickHandler)

        $keyHandler = {
            param($Sender, $EventArgs)
            if ($EventArgs.Key -ne [System.Windows.Input.Key]::Enter) {
                return
            }

            $activateResult = & $gridActivate -Window $Window -TestOverride $TestOverride
            if ($activateResult.Handled) {
                $EventArgs.Handled = $true
            }
        }.GetNewClosure()
        $grid.Add_PreviewKeyDown($keyHandler)
    }
}

function Get-SapwoodTopFoldersScopeFromWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $combo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersScopeComboBox'
    $selected = $combo.SelectedItem
    if ($selected -is [System.Windows.Controls.ComboBoxItem] -and $null -ne $selected.Tag) {
        return [string]$selected.Tag
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if (-not [string]::IsNullOrEmpty([string]$ctx.TopFoldersScope)) {
        return [string]$ctx.TopFoldersScope
    }

    return $script:SapwoodTopFoldersScope_LargestOwnSize
}

function Get-SapwoodTopFoldersScopeLabel {
    param(
        [Parameter(Mandatory)]
        [string] $Scope
    )

    switch ($Scope) {
        $script:SapwoodTopFoldersScope_MostOwnFiles { return 'Most own files' }
        $script:SapwoodTopFoldersScope_Empty { return 'Empty' }
        default { return 'Largest own size' }
    }
}

function Get-SapwoodTopFoldersOpenAncestorSet {
    param(
        $ModelLists,
        [int] $OpenFolderIndex
    )

    $excluded = [System.Collections.Generic.HashSet[int]]::new()
    if ($OpenFolderIndex -lt 0) {
        return $excluded
    }

    $names = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $parents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderParentIndices'
    if ($null -eq $names -or $OpenFolderIndex -ge $names.Count -or $null -eq $parents) {
        return $excluded
    }

    [int] $current = $OpenFolderIndex
    while ($true) {
        if (-not $excluded.Add($current)) {
            break
        }

        if ($current -eq $script:SapwoodCompactRootFolderIndex) {
            break
        }

        if ($current -lt 0 -or $current -ge $parents.Count) {
            break
        }

        $current = [int]$parents[$current]
        if ($current -lt 0 -or $current -ge $names.Count) {
            break
        }
    }

    return $excluded
}

function Format-SapwoodTopFoldersEmptyBanner {
    param(
        [int] $QualifiedCount,
        [int] $ShownCount,
        [bool] $Scanning
    )

    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    [string] $qualifiedText = $QualifiedCount.ToString('N0', $culture)
    [string] $countText = ('{0} empty folders' -f $qualifiedText)
    if ($QualifiedCount -gt $ShownCount) {
        [string] $shownText = $ShownCount.ToString('N0', $culture)
        $countText = ('{0} empty folders (showing {1})' -f $qualifiedText, $shownText)
    }

    if ($Scanning) {
        return ('{0} {1}' -f $script:SapwoodTopFoldersEmptyScanningNotice, $countText)
    }

    return $countText
}

function Get-SapwoodTopFoldersView {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [string] $Scope,

        [Parameter()]
        [byte] $ScanState = 0,

        [Parameter()]
        [int] $OpenFolderIndex = -1
    )

    $rows = [System.Collections.Generic.List[hashtable]]::new()
    $emptyResult = [pscustomobject]@{
        Rows            = $rows
        QualifiedCount  = 0
        ShownCount      = 0
        IsCapped        = $false
        Scope           = $Scope
        BannerText      = ''
    }

    $folderNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $folderNames.Count -eq 0) {
        if ($Scope -eq $script:SapwoodTopFoldersScope_Empty) {
            $emptyResult.BannerText = Format-SapwoodTopFoldersEmptyBanner `
                -QualifiedCount 0 -ShownCount 0 `
                -Scanning (Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState)
        }

        return $emptyResult
    }

    [int] $folderCount = $folderNames.Count
    $ownLogical = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderOwnLogicalBytes'
    $ownFiles = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderOwnFileCounts'
    $subtreeLogical = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $subtreeFiles = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFileCounts'
    $subtreeFolders = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFolderCounts'
    $statusBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderStatusBytes'
    $newestTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeNewestUtcTicks'

    [bool] $scanning = Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState
    $excluded = $null
    if ($scanning -and $Scope -eq $script:SapwoodTopFoldersScope_Empty) {
        $excluded = Get-SapwoodTopFoldersOpenAncestorSet -ModelLists $ModelLists -OpenFolderIndex $OpenFolderIndex
    }

    $qualified = [System.Collections.Generic.List[int]]::new()
    for ([int] $folderIndex = 0; $folderIndex -lt $folderCount; $folderIndex++) {
        if ($Scope -eq $script:SapwoodTopFoldersScope_Empty) {
            [int] $ownFileCount = 0
            if ($null -ne $ownFiles -and $folderIndex -lt $ownFiles.Count) {
                $ownFileCount = [int]$ownFiles[$folderIndex]
            }

            [int] $subtreeFileCount = 0
            if ($null -ne $subtreeFiles -and $folderIndex -lt $subtreeFiles.Count) {
                $subtreeFileCount = [int]$subtreeFiles[$folderIndex]
            }

            [int] $subtreeFolderCount = 0
            if ($null -ne $subtreeFolders -and $folderIndex -lt $subtreeFolders.Count) {
                $subtreeFolderCount = [int]$subtreeFolders[$folderIndex]
            }

            [byte] $status = 0
            if ($null -ne $statusBytes -and $folderIndex -lt $statusBytes.Count) {
                $status = [byte]$statusBytes[$folderIndex]
            }

            if ($ownFileCount -ne 0 -or $subtreeFileCount -ne 0 -or $subtreeFolderCount -ne 0 -or $status -ne 0) {
                continue
            }

            if ($null -ne $excluded -and $excluded.Contains($folderIndex)) {
                continue
            }
        }

        $null = $qualified.Add($folderIndex)
    }

    $indices = [int[]]::new($qualified.Count)
    for ([int] $qualifiedSlot = 0; $qualifiedSlot -lt $qualified.Count; $qualifiedSlot++) {
        $indices[$qualifiedSlot] = [int]$qualified[$qualifiedSlot]
    }
    if ($indices.Length -gt 1) {
        if ($Scope -eq $script:SapwoodTopFoldersScope_Empty) {
            $modelForPaths = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
            $pathCache = @{}
            $pathComparison = [System.Comparison[int]] {
                param([int] $leftIndex, [int] $rightIndex)

                if (-not $pathCache.ContainsKey($leftIndex)) {
                    $pathCache[$leftIndex] = [string](Get-FolderPath -Model $modelForPaths -Index $leftIndex)
                }

                if (-not $pathCache.ContainsKey($rightIndex)) {
                    $pathCache[$rightIndex] = [string](Get-FolderPath -Model $modelForPaths -Index $rightIndex)
                }

                return [System.StringComparer]::Ordinal.Compare(
                    [string]$pathCache[$leftIndex],
                    [string]$pathCache[$rightIndex])
            }
            [System.Array]::Sort($indices, $pathComparison)
        }
        else {
            $rankComparison = [System.Comparison[int]] {
                param([int] $leftIndex, [int] $rightIndex)

                [long] $leftKey = 0
                [long] $rightKey = 0
                if ($Scope -eq $script:SapwoodTopFoldersScope_MostOwnFiles) {
                    if ($null -ne $ownFiles -and $leftIndex -lt $ownFiles.Count) {
                        $leftKey = [long]$ownFiles[$leftIndex]
                    }

                    if ($null -ne $ownFiles -and $rightIndex -lt $ownFiles.Count) {
                        $rightKey = [long]$ownFiles[$rightIndex]
                    }
                }
                else {
                    if ($null -ne $ownLogical -and $leftIndex -lt $ownLogical.Count) {
                        $leftKey = [long]$ownLogical[$leftIndex]
                    }

                    if ($null -ne $ownLogical -and $rightIndex -lt $ownLogical.Count) {
                        $rightKey = [long]$ownLogical[$rightIndex]
                    }
                }

                if ($leftKey -gt $rightKey) {
                    return -1
                }

                if ($leftKey -lt $rightKey) {
                    return 1
                }

                [string] $leftName = ''
                [string] $rightName = ''
                if ($leftIndex -lt $folderNames.Count) {
                    $leftName = [string]$folderNames[$leftIndex]
                }

                if ($rightIndex -lt $folderNames.Count) {
                    $rightName = [string]$folderNames[$rightIndex]
                }

                return [System.StringComparer]::Ordinal.Compare($leftName, $rightName)
            }
            [System.Array]::Sort($indices, $rankComparison)
        }
    }

    [int] $qualifiedCount = $indices.Length
    [int] $shownCount = $qualifiedCount
    if ($shownCount -gt $script:SapwoodTopFoldersMaxRows) {
        $shownCount = $script:SapwoodTopFoldersMaxRows
    }

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
    for ([int] $slot = 0; $slot -lt $shownCount; $slot++) {
        [int] $index = [int]$indices[$slot]
        [long] $ownLogicalBytes = 0
        if ($null -ne $ownLogical -and $index -lt $ownLogical.Count) {
            $ownLogicalBytes = [long]$ownLogical[$index]
        }

        [int] $ownFileCount = 0
        if ($null -ne $ownFiles -and $index -lt $ownFiles.Count) {
            $ownFileCount = [int]$ownFiles[$index]
        }

        [long] $subtreeLogicalBytes = 0
        if ($null -ne $subtreeLogical -and $index -lt $subtreeLogical.Count) {
            $subtreeLogicalBytes = [long]$subtreeLogical[$index]
        }

        [int] $subfolderCount = 0
        if ($null -ne $subtreeFolders -and $index -lt $subtreeFolders.Count) {
            $subfolderCount = [int]$subtreeFolders[$index]
        }

        [byte] $status = 0
        if ($null -ne $statusBytes -and $index -lt $statusBytes.Count) {
            $status = [byte]$statusBytes[$index]
        }

        [long] $activityTicks = 0
        if ($null -ne $newestTicks -and $index -lt $newestTicks.Count) {
            $activityTicks = [long]$newestTicks[$index]
        }

        $null = $rows.Add(@{
                Path                 = (Get-FolderPath -Model $model -Index $index)
                OwnLogical           = (Format-SapwoodBinarySize -ByteCount $ownLogicalBytes)
                OwnLogicalBytes      = $ownLogicalBytes
                OwnFiles             = $ownFileCount
                SubtreeLogical       = (Format-SapwoodBinarySize -ByteCount $subtreeLogicalBytes)
                SubtreeLogicalBytes  = $subtreeLogicalBytes
                Subfolders           = $subfolderCount
                LastActivity         = (Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $activityTicks)
                ActivityUtcTicks     = $activityTicks
                Status               = (Format-SapwoodFolderStatusDisplay -Status $status)
                IsFolder             = $true
                FolderIndex          = $index
                FileIndex            = -1
            })
    }

    [string] $bannerText = ''
    if ($Scope -eq $script:SapwoodTopFoldersScope_Empty) {
        $bannerText = Format-SapwoodTopFoldersEmptyBanner `
            -QualifiedCount $qualifiedCount `
            -ShownCount $shownCount `
            -Scanning $scanning
    }

    return [pscustomobject]@{
        Rows           = $rows
        QualifiedCount = $qualifiedCount
        ShownCount     = $shownCount
        IsCapped       = ($qualifiedCount -gt $shownCount)
        Scope          = $Scope
        BannerText     = $bannerText
    }
}

function Test-SapwoodUiTopFoldersTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Top Folders*')
    }

    return $false
}

function Update-SapwoodTopFoldersTabPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersTabItem'
    if (Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState)) {
        $tab.Header = 'Top Folders (provisional)'
    }
    else {
        $tab.Header = 'Top Folders'
    }
}

function Update-SapwoodTopFoldersBanner {
    param(
        [System.Windows.Window] $Window,
        [string] $BannerText
    )

    $banner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersBannerText'
    if ([string]::IsNullOrEmpty($BannerText)) {
        $banner.Text = ''
        $banner.Visibility = [System.Windows.Visibility]::Collapsed
        return
    }

    $banner.Text = $BannerText
    $banner.Visibility = [System.Windows.Visibility]::Visible
}

function Set-SapwoodTopFoldersScopeSortGlyph {
    param(
        [System.Windows.Controls.DataGrid] $Grid,
        [string] $Scope
    )

    foreach ($column in @($Grid.Columns)) {
        $column.SortDirection = $null
    }

    [string] $sortPath = 'OwnLogicalBytes'
    [string] $header = 'Own logical'
    [string] $direction = 'Descending'
    if ($Scope -eq $script:SapwoodTopFoldersScope_MostOwnFiles) {
        $sortPath = 'OwnFiles'
        $header = 'Own files'
    }
    elseif ($Scope -eq $script:SapwoodTopFoldersScope_Empty) {
        $sortPath = 'Path'
        $header = 'Path'
        $direction = 'Ascending'
    }

    foreach ($column in @($Grid.Columns)) {
        if ([string]$column.SortMemberPath -eq $sortPath -and [string]$column.Header -eq $header) {
            $column.SortDirection = [System.ComponentModel.ListSortDirection]$direction
            return
        }
    }
}

function Update-SapwoodTopFoldersGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [switch] $ForceRefresh
    )

    if (-not $ForceRefresh -and -not (Test-SapwoodUiTopFoldersTabIsSelected -Window $Window)) {
        return $false
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    [string] $scope = Get-SapwoodTopFoldersScopeFromWindow -Window $Window
    $ctx.TopFoldersScope = $scope
    [byte] $scanState = 0
    if ($null -ne $ctx.ScanState) {
        $scanState = [byte]$ctx.ScanState
    }

    [int] $openFolderIndex = -1
    if ($null -ne $ctx.TopFoldersOpenFolderIndex) {
        $openFolderIndex = [int]$ctx.TopFoldersOpenFolderIndex
    }

    $modelLists = $ctx.UiModelLists
    if ($null -eq $modelLists) {
        $modelLists = Copy-SapwoodCompactModelLists
    }

    $view = Get-SapwoodTopFoldersView `
        -ModelLists $modelLists `
        -Scope $scope `
        -ScanState $scanState `
        -OpenFolderIndex $openFolderIndex

    Update-SapwoodTopFoldersBanner -Window $Window -BannerText ([string]$view.BannerText)
    Update-SapwoodTopFoldersTabPresentation -Window $Window

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    $rows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $grid -Rows $view.Rows
    $grid.ItemsSource = $rows
    $sortState = Get-SapwoodDataGridSortState -Window $Window -GridName $grid.Name
    if ($null -eq $sortState -or [string]::IsNullOrEmpty([string]$sortState.SortMemberPath)) {
        Set-SapwoodTopFoldersScopeSortGlyph -Grid $grid -Scope $scope
    }
    else {
        Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $grid
    }

    return $true
}

function Invoke-SapwoodUiRefreshTopFolders {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $null = Update-SapwoodTopFoldersGrid -Window $Window -ForceRefresh
}

function Invoke-SapwoodUiHandleTopFoldersScopeChanged {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.TopFoldersScope = Get-SapwoodTopFoldersScopeFromWindow -Window $Window
    $ctx.DataGridSortStates.Remove('TopFoldersGrid')
    $null = Update-SapwoodTopFoldersGrid -Window $Window -ForceRefresh
}

function Update-SapwoodUiPathActionFromTopFoldersSelection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    $selected = $grid.SelectedItem
    if ($null -eq $selected) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    $target = Get-SapwoodPathActionTargetFromFolderDetailsRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $target) {
        Clear-SapwoodUiPathActionTarget -Window $Window
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiPathActionTarget -Window $Window -Path $target.Path -IsFile $false
    $showTarget = Get-SapwoodShowInTreeTargetFromFolderDetailsRow `
        -Row $selected `
        -ModelLists $ctx.UiModelLists
    if ($null -eq $showTarget) {
        Clear-SapwoodUiShowInTreeTarget -Window $Window
        return
    }

    Set-SapwoodUiShowInTreeTarget `
        -Window $Window `
        -FolderIndex $showTarget.FolderIndex `
        -FileIndex $showTarget.FileIndex
}

function Invoke-SapwoodUiHandleTopFoldersGridActivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
    $row = $grid.SelectedItem
    if ($null -eq $row) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    $folderIndex = Get-SapwoodRowIntProperty -Row $row -Name 'FolderIndex'
    if ($null -eq $folderIndex -or $folderIndex -lt 0) {
        return [pscustomobject]@{
            Handled = $false
        }
    }

    if ($TestOverride.ContainsKey('SelectFolderInTree')) {
        $selectStub = $TestOverride['SelectFolderInTree']
        if ($null -ne $selectStub) {
            & $selectStub -Window $Window -FolderIndex ([int]$folderIndex) -FileIndex -1
        }
    }
    else {
        $null = Select-SapwoodFolderInTree `
            -Window $Window `
            -FolderIndex ([int]$folderIndex) `
            -FileIndex -1
    }

    return [pscustomobject]@{
        Handled     = $true
        Action      = 'SelectInTree'
        FolderIndex = [int]$folderIndex
        FileIndex   = -1
    }
}

function Get-SapwoodLargestFilesGridRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int[]] $HeapFileIndices = @(),

        [Parameter()]
        [byte] $ScanState = $script:SapwoodScanState_Idle
    )

    $rows = [System.Collections.Generic.List[hashtable]]::new()
    $heapIndices = @($HeapFileIndices)
    if ($null -eq $HeapFileIndices -or $heapIndices.Count -eq 0) {
        return $rows
    }

    $model = Get-SapwoodCompactModelFromLists -ModelLists $ModelLists
    $rootLogical = [long]0
    $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
        $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
    }

    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    $fileFlagsBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileFlagsBytes'
    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'
    $fileAllocatedBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileAllocatedBytes'
    $isProvisional = Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState
    [int] $cap = $script:SapwoodTopFilesCap
    [int] $limit = [Math]::Min($heapIndices.Count, $cap)

    for ($i = 0; $i -lt $limit; $i++) {
        [int] $fileIndex = [int]$heapIndices[$i]
        if ($null -eq $fileLogicalBytes -or $fileIndex -lt 0 -or $fileIndex -ge $fileLogicalBytes.Count) {
            continue
        }

        [long] $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        [byte] $flags = 0
        if ($null -ne $fileFlagsBytes -and $fileIndex -lt $fileFlagsBytes.Count) {
            $flags = [byte]$fileFlagsBytes[$fileIndex]
        }

        $path = ''
        try {
            $path = Get-FilePath -Model $model -FileIndex $fileIndex
        }
        catch {
            $path = ''
        }

        $allocatedDisplay = Get-SapwoodFileAllocatedDisplayFromLists -ModelLists $ModelLists -FileIndex $fileIndex
        if ($null -eq $allocatedDisplay) {
            $allocatedDisplay = ''
        }

        $rootPercent = Format-SapwoodRootPercentDisplay -LogicalBytes $logicalBytes -RootLogicalBytes $rootLogical
        if ($isProvisional) {
            $rootPercent = ('{0} (provisional)' -f $rootPercent)
        }

        [long] $utcTicks = 0
        if ($null -ne $fileUtcTicks -and $fileIndex -lt $fileUtcTicks.Count) {
            $utcTicks = [long]$fileUtcTicks[$fileIndex]
        }

        [long] $allocatedRaw = $script:SapwoodAllocatedBytesUnknown
        if ($null -ne $fileAllocatedBytes -and $fileIndex -ge 0 -and $fileIndex -lt $fileAllocatedBytes.Count) {
            $allocatedRaw = [long]$fileAllocatedBytes[$fileIndex]
        }

        $null = $rows.Add(@{
                Path           = $path
                FileIndex      = $fileIndex
                Logical        = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes   = $logicalBytes
                Allocated      = $allocatedDisplay
                AllocatedBytes = $allocatedRaw
                RootPercent    = $rootPercent
                Modified       = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $utcTicks
                UtcTicks       = $utcTicks
                Flags          = Format-SapwoodFileFlagsDisplay -Flags $flags
            })
    }

    return ,$rows
}

function Get-SapwoodLargestFilesGridSignature {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [int[]] $HeapFileIndices = @(),

        [Parameter()]
        [byte] $ScanState = $script:SapwoodScanState_Idle
    )

    $heapIndices = @($HeapFileIndices)
    if ($null -eq $HeapFileIndices -or $heapIndices.Count -eq 0) {
        return ('empty|{0}' -f $ScanState)
    }

    $parts = [System.Collections.Generic.List[string]]::new()
    $null = $parts.Add([string]$ScanState)

    $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    [long] $rootLogical = 0
    if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
        $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
    }

    $null = $parts.Add([string]$rootLogical)

    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    $fileAllocatedBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileAllocatedBytes'
    $fileFlagsBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileFlagsBytes'
    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'
    [int] $cap = $script:SapwoodTopFilesCap
    [int] $limit = [Math]::Min($heapIndices.Count, $cap)

    for ($i = 0; $i -lt $limit; $i++) {
        [int] $fileIndex = [int]$heapIndices[$i]
        [long] $logicalBytes = 0
        if ($null -ne $fileLogicalBytes -and $fileIndex -ge 0 -and $fileIndex -lt $fileLogicalBytes.Count) {
            $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        }

        [long] $allocatedRaw = $script:SapwoodAllocatedBytesUnknown
        if ($null -ne $fileAllocatedBytes -and $fileIndex -ge 0 -and $fileIndex -lt $fileAllocatedBytes.Count) {
            $allocatedRaw = [long]$fileAllocatedBytes[$fileIndex]
        }

        [byte] $flags = 0
        if ($null -ne $fileFlagsBytes -and $fileIndex -ge 0 -and $fileIndex -lt $fileFlagsBytes.Count) {
            $flags = [byte]$fileFlagsBytes[$fileIndex]
        }

        [long] $utcTicks = 0
        if ($null -ne $fileUtcTicks -and $fileIndex -ge 0 -and $fileIndex -lt $fileUtcTicks.Count) {
            $utcTicks = [long]$fileUtcTicks[$fileIndex]
        }

        $null = $parts.Add(('{0}:{1}:{2}:{3}:{4}' -f $fileIndex, $logicalBytes, $allocatedRaw, $flags, $utcTicks))
    }

    return ($parts -join '|')
}

function Test-SapwoodUiLargestFilesTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Largest Files*')
    }

    return $false
}

function Invoke-SapwoodUiSelectIssuesTab {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $issuesTab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'IssuesTabItem'
    $tabControl.SelectedItem = $issuesTab
    Update-SapwoodIssuesGrid -Window $Window
}

function Test-SapwoodUiIssuesTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Issues*')
    }

    return $false
}

function Test-SapwoodUiFindTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Find*')
    }

    return $false
}

function Update-SapwoodLargestFilesTabPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'LargestFilesTabItem'
    if (Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState)) {
        $tab.Header = 'Largest Files (provisional)'
    }
    else {
        $tab.Header = 'Largest Files'
    }
}

function Test-SapwoodDataGridSortPathIsNumericOrTime {
    param(
        [string] $SortMemberPath
    )

    switch ($SortMemberPath) {
        'LogicalBytes' { return $true }
        'AllocatedBytes' { return $true }
        'OwnLogicalBytes' { return $true }
        'StaleBytes' { return $true }
        'Files' { return $true }
        'Subfolders' { return $true }
        'CompressedSparseCount' { return $true }
        'UtcTicks' { return $true }
        'NewestUtcTicks' { return $true }
        'TimestampUtcTicks' { return $true }
        'FileUtcTicks' { return $true }
        'ActivityUtcTicks' { return $true }
        'OwnLogicalBytes' { return $true }
        'OwnFiles' { return $true }
        'SubtreeLogicalBytes' { return $true }
        'Subfolders' { return $true }
        'FolderHits' { return $true }
        'FileHits' { return $true }
        'OwnHits' { return $true }
        'SubtreeHits' { return $true }
        'BaselineSubtreeLogicalBytes' { return $true }
        'CurrentSubtreeLogicalBytes' { return $true }
        'DeltaSubtreeLogicalBytes' { return $true }
        'BaselineSubtreeFileCount' { return $true }
        'CurrentSubtreeFileCount' { return $true }
        'DeltaSubtreeFileCount' { return $true }
        'BaselineExtensionLogicalBytes' { return $true }
        'CurrentExtensionLogicalBytes' { return $true }
        'DeltaExtensionLogicalBytes' { return $true }
        default { return $false }
    }
}

function Get-SapwoodDataGridFirstClickDirection {
    param(
        [string] $SortMemberPath
    )

    if (Test-SapwoodDataGridSortPathIsNumericOrTime -SortMemberPath $SortMemberPath) {
        return 'Descending'
    }

    return 'Ascending'
}

function Get-SapwoodDataGridTieBreakPath {
    param(
        [string] $GridName
    )

    switch ($GridName) {
        'FilesGrid' { return 'Path' }
        'IssuesGrid' { return 'Path' }
        'ExtensionsGrid' { return 'Extension' }
        'TopFoldersGrid' { return 'Path' }
        'KeywordsSummaryGrid' { return 'Keyword' }
        'KeywordsFoldersGrid' { return 'Path' }
        'CompareFolderGrid' { return 'RelativePath' }
        'CompareExtensionGrid' { return 'Extension' }
        default { return 'Name' }
    }
}

function Get-SapwoodGridRowSortValue {
    param(
        $Row,
        [string] $Key
    )

    if ($null -eq $Row -or [string]::IsNullOrEmpty($Key)) {
        return $null
    }

    if ($Row -is [System.Collections.IDictionary]) {
        if ($Row.Contains($Key)) {
            return $Row[$Key]
        }

        return $null
    }

    $property = $Row.PSObject.Properties[$Key]
    if ($null -eq $property) {
        return $null
    }

    return $property.Value
}

function ConvertTo-SapwoodSortInt64 {
    param(
        $Value
    )

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [string] -and [string]::IsNullOrEmpty($Value)) {
        return $null
    }

    if ($Value -is [long] -or $Value -is [int] -or $Value -is [byte] -or $Value -is [double] -or $Value -is [decimal]) {
        return [long]$Value
    }

    $parsed = [long]0
    if ([long]::TryParse([string]$Value, [ref]$parsed)) {
        return $parsed
    }

    return $null
}

function Sort-SapwoodDataGridRows {
    param(
        $Rows,
        [string] $SortMemberPath,
        [string] $Direction,
        [string] $TieBreakPath
    )

    $sorted = [System.Collections.Generic.List[object]]::new()
    if ($null -eq $Rows) {
        return ,$sorted
    }

    foreach ($row in @($Rows)) {
        if ($null -ne $row) {
            $null = $sorted.Add($row)
        }
    }

    if ($sorted.Count -lt 2 -or [string]::IsNullOrEmpty($SortMemberPath)) {
        return ,$sorted
    }

    $isDescending = ($Direction -eq 'Descending')
    $isNumeric = Test-SapwoodDataGridSortPathIsNumericOrTime -SortMemberPath $SortMemberPath
    $wrapped = foreach ($row in $sorted) {
        $primaryValue = Get-SapwoodGridRowSortValue -Row $row -Key $SortMemberPath
        if ($isNumeric) {
            $primaryKey = ConvertTo-SapwoodSortInt64 -Value $primaryValue
            if ($null -eq $primaryKey) {
                $primaryKey = [long]::MinValue
            }
        }
        else {
            $primaryKey = [string]$primaryValue
        }

        [pscustomobject]@{
            Row     = $row
            Primary = $primaryKey
            Tie     = [string](Get-SapwoodGridRowSortValue -Row $row -Key $TieBreakPath)
        }
    }

    $ordered = @($wrapped | Sort-Object `
        @{ Expression = { $_.Primary }; Descending = $isDescending }, `
        @{ Expression = { $_.Tie }; Descending = $false })

    $result = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $ordered) {
        $null = $result.Add($entry.Row)
    }

    return ,$result
}

function Get-SapwoodDataGridSortState {
    param(
        [System.Windows.Window] $Window,
        [string] $GridName
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.DataGridSortStates) {
        return $null
    }

    if (-not $ctx.DataGridSortStates.ContainsKey($GridName)) {
        return $null
    }

    return $ctx.DataGridSortStates[$GridName]
}

function Set-SapwoodDataGridSortGlyphs {
    param(
        [System.Windows.Controls.DataGrid] $Grid,
        $ActiveColumn,
        [string] $Direction
    )

    foreach ($column in @($Grid.Columns)) {
        $column.SortDirection = $null
    }

    if ($null -eq $ActiveColumn -or [string]::IsNullOrEmpty($Direction)) {
        return
    }

    $ActiveColumn.SortDirection = [System.ComponentModel.ListSortDirection]$Direction
}

function Set-SapwoodDataGridDefaultSortGlyph {
    param(
        [System.Windows.Controls.DataGrid] $Grid
    )

    foreach ($column in @($Grid.Columns)) {
        $column.SortDirection = $null
    }

    if ($Grid.Name -eq 'IssuesGrid' -or $Grid.Name -eq 'KeywordsSummaryGrid') {
        return
    }

    if ($Grid.Name -eq 'KeywordsFoldersGrid') {
        foreach ($column in @($Grid.Columns)) {
            if ([string]$column.SortMemberPath -eq 'OwnHits') {
                $column.SortDirection = [System.ComponentModel.ListSortDirection]::Descending
                return
            }
        }

        return
    }

    if ($Grid.Name -eq 'TopFoldersGrid') {
        foreach ($column in @($Grid.Columns)) {
            if ([string]$column.SortMemberPath -eq 'OwnLogicalBytes' -and [string]$column.Header -eq 'Own logical') {
                $column.SortDirection = [System.ComponentModel.ListSortDirection]::Descending
                return
            }
        }

        return
    }

    foreach ($column in @($Grid.Columns)) {
        if ([string]$column.SortMemberPath -eq 'LogicalBytes' -and [string]$column.Header -eq 'Logical') {
            $column.SortDirection = [System.ComponentModel.ListSortDirection]::Descending
            return
        }
    }
}

function Reset-SapwoodDataGridSortState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.DataGridSortStates = @{}

    foreach ($gridName in @('FolderDetailsGrid', 'FilesGrid', 'IssuesGrid', 'ExtensionsGrid', 'FindGrid', 'TopFoldersGrid', 'KeywordsSummaryGrid', 'KeywordsFoldersGrid', 'KeywordsFilesGrid')) {
        $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name $gridName
        Set-SapwoodDataGridDefaultSortGlyph -Grid $grid

        # Issues keeps sample order; the Keywords grids keep their own rank order (hits desc) until the next run.
        if ($gridName -eq 'IssuesGrid' -or $gridName -like 'Keywords*') {
            continue
        }

        $rows = $grid.ItemsSource
        if ($null -eq $rows) {
            continue
        }

        $sorted = Sort-SapwoodDataGridRows `
            -Rows $rows `
            -SortMemberPath 'LogicalBytes' `
            -Direction 'Descending' `
            -TieBreakPath (Get-SapwoodDataGridTieBreakPath -GridName $gridName)
        if (@($sorted).Count -eq 0) {
            continue
        }

        $grid.ItemsSource = $sorted
        Set-SapwoodDataGridDefaultSortGlyph -Grid $grid
    }
}

function Update-SapwoodDataGridSortGlyphFromState {
    param(
        [System.Windows.Window] $Window,
        [System.Windows.Controls.DataGrid] $Grid
    )

    $state = Get-SapwoodDataGridSortState -Window $Window -GridName $Grid.Name
    if ($null -eq $state -or [string]::IsNullOrEmpty([string]$state.SortMemberPath)) {
        Set-SapwoodDataGridDefaultSortGlyph -Grid $Grid
        return
    }

    $active = $null
    foreach ($column in @($Grid.Columns)) {
        if ([string]$column.SortMemberPath -eq [string]$state.SortMemberPath -and
            [string]$column.Header -eq [string]$state.Header) {
            $active = $column
            break
        }
    }

    if ($null -eq $active) {
        foreach ($column in @($Grid.Columns)) {
            if ([string]$column.SortMemberPath -eq [string]$state.SortMemberPath) {
                $active = $column
                break
            }
        }
    }

    Set-SapwoodDataGridSortGlyphs -Grid $Grid -ActiveColumn $active -Direction ([string]$state.Direction)
}

function Invoke-SapwoodApplyPersistedDataGridSort {
    param(
        [System.Windows.Window] $Window,
        [System.Windows.Controls.DataGrid] $Grid,
        $Rows
    )

    $state = Get-SapwoodDataGridSortState -Window $Window -GridName $Grid.Name
    if ($null -eq $state -or [string]::IsNullOrEmpty([string]$state.SortMemberPath)) {
        # A one-row List is enumerated by return, which assigns the row instead of the list.
        return ,$Rows
    }

    $sorted = Sort-SapwoodDataGridRows `
        -Rows $Rows `
        -SortMemberPath ([string]$state.SortMemberPath) `
        -Direction ([string]$state.Direction) `
        -TieBreakPath (Get-SapwoodDataGridTieBreakPath -GridName $Grid.Name)
    return ,$sorted
}

function Register-SapwoodDataGridSortingHandler {
    param(
        [System.Windows.Window] $Window,
        [System.Windows.Controls.DataGrid] $Grid
    )

    $handleSort = ${function:Invoke-SapwoodUiHandleDataGridSorting}
    $handler = {
        param($Sender, $EventArgs)
        & $handleSort -Window $Window -Grid $Sender -EventArgs $EventArgs
    }.GetNewClosure()
    $Grid.Add_Sorting($handler)
}

function Invoke-SapwoodUiHandleDataGridSorting {
    param(
        [System.Windows.Window] $Window,
        [System.Windows.Controls.DataGrid] $Grid,
        $EventArgs
    )

    $EventArgs.Handled = $true
    if ($null -ne $Grid.Items -and $null -ne $Grid.Items.SortDescriptions) {
        $Grid.Items.SortDescriptions.Clear()
    }

    $column = $EventArgs.Column
    if ($null -eq $column) {
        return
    }

    [string] $sortPath = [string]$column.SortMemberPath
    if ([string]::IsNullOrEmpty($sortPath)) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.DataGridSortStates) {
        $ctx.DataGridSortStates = @{}
    }

    $current = Get-SapwoodDataGridSortState -Window $Window -GridName $Grid.Name
    [string] $direction = Get-SapwoodDataGridFirstClickDirection -SortMemberPath $sortPath
    if ($null -ne $current -and [string]$current.SortMemberPath -eq $sortPath) {
        if ([string]$current.Direction -eq 'Descending') {
            $direction = 'Ascending'
        }
        else {
            $direction = 'Descending'
        }
    }

    $ctx.DataGridSortStates[$Grid.Name] = @{
        SortMemberPath = $sortPath
        Direction      = $direction
        Header         = [string]$column.Header
    }

    $sorted = Sort-SapwoodDataGridRows `
        -Rows $Grid.ItemsSource `
        -SortMemberPath $sortPath `
        -Direction $direction `
        -TieBreakPath (Get-SapwoodDataGridTieBreakPath -GridName $Grid.Name)
    $Grid.ItemsSource = $sorted
    Set-SapwoodDataGridSortGlyphs -Grid $Grid -ActiveColumn $column -Direction $direction
}

function Get-SapwoodExtensionsScopeFromWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $combo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsScopeComboBox'
    $selected = $combo.SelectedItem
    if ($selected -is [System.Windows.Controls.ComboBoxItem] -and $null -ne $selected.Tag) {
        return [string]$selected.Tag
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if (-not [string]::IsNullOrEmpty([string]$ctx.ExtensionsScope)) {
        return [string]$ctx.ExtensionsScope
    }

    return $script:SapwoodExtensionScope_WholeScan
}

function Get-SapwoodExtensionScopeLabel {
    param(
        [Parameter(Mandatory)]
        [string] $Scope
    )

    switch ($Scope) {
        $script:SapwoodExtensionScope_ThisFolder { return 'This folder' }
        $script:SapwoodExtensionScope_Subtree { return 'This folder and subfolders' }
        default { return 'Whole scan' }
    }
}

function Get-SapwoodFolderListIntAt {
    param(
        $ModelLists,
        [string] $Name,
        [int] $FolderIndex
    )

    $list = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name $Name
    if ($null -eq $list -or $FolderIndex -lt 0 -or $FolderIndex -ge $list.Count) {
        return 0
    }

    return [int]$list[$FolderIndex]
}

function Add-SapwoodExtensionAggregateFromOwnFileRange {
    param(
        $ModelLists,
        [int] $FolderIndex,
        [hashtable] $WorkerState
    )

    $ownFileRange = Get-SapwoodOwnFileRange -ModelLists $ModelLists -FolderIndex $FolderIndex
    [int] $ownFileStart = [int]$ownFileRange[0]
    [int] $ownFileLength = [int]$ownFileRange[1]
    if ($ownFileLength -le 0) {
        return
    }

    $fileNames = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileNames'
    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileLogicalBytes'
    for ($fileOffset = 0; $fileOffset -lt $ownFileLength; $fileOffset++) {
        [int] $fileIndex = $ownFileStart + $fileOffset
        [string] $fileName = ''
        if ($null -ne $fileNames -and $fileIndex -lt $fileNames.Count) {
            $fileName = [string]$fileNames[$fileIndex]
        }

        [long] $logicalBytes = 0
        if ($null -ne $fileLogicalBytes -and $fileIndex -lt $fileLogicalBytes.Count) {
            $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        }

        Add-SapwoodExtensionRollupFile -WorkerState $WorkerState -FileName $fileName -LogicalBytes $logicalBytes
    }
}

function Add-SapwoodExtensionAggregateSubtree {
    param(
        $ModelLists,
        [int] $FolderIndex,
        [hashtable] $WorkerState
    )

    $pending = [System.Collections.Generic.Stack[int]]::new()
    $pending.Push($FolderIndex)
    while ($pending.Count -gt 0) {
        [int] $current = $pending.Pop()
        Add-SapwoodExtensionAggregateFromOwnFileRange -ModelLists $ModelLists -FolderIndex $current -WorkerState $WorkerState
        $childRange = Get-SapwoodChildFolderRange -ModelLists $ModelLists -FolderIndex $current
        [int] $childStart = [int]$childRange[0]
        [int] $childLength = [int]$childRange[1]
        for ($childOffset = 0; $childOffset -lt $childLength; $childOffset++) {
            $pending.Push($childStart + $childOffset)
        }
    }
}

function New-SapwoodExtensionGridRowsFromDictionaries {
    param(
        $RollupBytes,
        $RollupCounts,
        [long] $RootLogicalBytes,
        [byte] $ScanState
    )

    $rows = [System.Collections.Generic.List[hashtable]]::new()
    if ($null -eq $RollupBytes) {
        return ,$rows
    }

    $isProvisional = Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState
    foreach ($key in @($RollupBytes.Keys)) {
        [string] $extensionKey = [string]$key
        [long] $logicalBytes = [long]$RollupBytes[$key]
        [int] $fileCount = 0
        if ($null -ne $RollupCounts -and $RollupCounts.ContainsKey($extensionKey)) {
            $fileCount = [int]$RollupCounts[$extensionKey]
        }

        $rootPercent = Format-SapwoodRootPercentDisplay -LogicalBytes $logicalBytes -RootLogicalBytes $RootLogicalBytes
        if ($isProvisional) {
            $rootPercent = ('{0} (provisional)' -f $rootPercent)
        }

        $null = $rows.Add(@{
                Extension    = $extensionKey
                Logical      = Format-SapwoodBinarySize -ByteCount $logicalBytes
                LogicalBytes = $logicalBytes
                Files        = $fileCount
                RootPercent  = $rootPercent
            })
    }

    $sorted = Sort-SapwoodDataGridRows `
        -Rows $rows `
        -SortMemberPath 'LogicalBytes' `
        -Direction 'Descending' `
        -TieBreakPath 'Extension'
    return ,$sorted
}

function Get-SapwoodExtensionScopeView {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Scope,

        $ModelLists,

        [int] $FolderIndex = 0,

        $RollupBytes,

        $RollupCounts,

        [bool] $RollupTruncated = $false,

        [byte] $ScanState = 0,

        [switch] $AllowLargeAggregate
    )

    [string] $scopeLabel = Get-SapwoodExtensionScopeLabel -Scope $Scope
    [long] $rootLogical = 0
    if ($null -ne $ModelLists) {
        $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
        if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
            $rootLogical = [long]$rootBytesList[0]
        }
    }

    $emptyRows = [System.Collections.Generic.List[hashtable]]::new()
    if ($Scope -eq $script:SapwoodExtensionScope_WholeScan) {
        $rows = New-SapwoodExtensionGridRowsFromDictionaries `
            -RollupBytes $RollupBytes `
            -RollupCounts $RollupCounts `
            -RootLogicalBytes $rootLogical `
            -ScanState $ScanState
        [bool] $hasOther = $false
        if ($null -ne $RollupBytes -and $RollupBytes.ContainsKey($script:SapwoodExtensionKey_Other)) {
            $hasOther = $true
        }

        return [pscustomobject]@{
            Rows                = $rows
            ScopeLabel          = $scopeLabel
            ScopeText           = ('Scope: {0}' -f $scopeLabel)
            ShowSummarizeButton = $false
            Refused             = $false
            StatusMessage       = $null
            ShowTruncationBanner = ($RollupTruncated -or $hasOther)
            Truncated           = [bool]$RollupTruncated
        }
    }

    if ($null -eq $ModelLists) {
        return [pscustomobject]@{
            Rows                 = $emptyRows
            ScopeLabel           = $scopeLabel
            ScopeText            = ('Scope: {0}' -f $scopeLabel)
            ShowSummarizeButton  = $false
            Refused              = $false
            StatusMessage        = $null
            ShowTruncationBanner = $false
            Truncated            = $false
        }
    }

    [int] $ownFileCount = Get-SapwoodFolderListIntAt -ModelLists $ModelLists -Name 'FolderOwnFileCounts' -FolderIndex $FolderIndex
    [int] $subtreeFileCount = Get-SapwoodFolderListIntAt -ModelLists $ModelLists -Name 'FolderSubtreeFileCounts' -FolderIndex $FolderIndex
    $overOwnLimit = ($Scope -eq $script:SapwoodExtensionScope_ThisFolder -and $ownFileCount -gt $script:SapwoodExtensionOwnFileAutoLimit)
    $overSubtreeBudget = ($Scope -eq $script:SapwoodExtensionScope_Subtree -and $subtreeFileCount -gt $script:SapwoodExtensionSubtreeFileBudget)

    if ($overSubtreeBudget) {
        [string] $subtreeText = ('Scope: {0}. This folder''s subtree is above {1:N0} files.' -f $scopeLabel, $script:SapwoodExtensionSubtreeFileBudget)
        [string] $statusMessage = $null
        [bool] $refused = $false
        if ($AllowLargeAggregate) {
            $refused = $true
            $statusMessage = $script:SapwoodExtensionSubtreeRefusalStatus
            $subtreeText = ('Scope: {0}. {1}' -f $scopeLabel, $statusMessage)
        }

        return [pscustomobject]@{
            Rows                 = $emptyRows
            ScopeLabel           = $scopeLabel
            ScopeText            = $subtreeText
            ShowSummarizeButton  = $true
            Refused              = $refused
            StatusMessage        = $statusMessage
            ShowTruncationBanner = $false
            Truncated            = $false
        }
    }

    if ($overOwnLimit -and -not $AllowLargeAggregate) {
        return [pscustomobject]@{
            Rows                 = $emptyRows
            ScopeLabel           = $scopeLabel
            ScopeText            = ('Scope: {0}. This folder has more than {1:N0} own files. Use Summarize this folder to aggregate them.' -f $scopeLabel, $script:SapwoodExtensionOwnFileAutoLimit)
            ShowSummarizeButton  = $true
            Refused              = $false
            StatusMessage        = $null
            ShowTruncationBanner = $false
            Truncated            = $false
        }
    }

    $workerState = @{}
    Initialize-SapwoodWorkerExtensionRollup -WorkerState $workerState
    if ($Scope -eq $script:SapwoodExtensionScope_Subtree) {
        Add-SapwoodExtensionAggregateSubtree -ModelLists $ModelLists -FolderIndex $FolderIndex -WorkerState $workerState
    }
    else {
        Add-SapwoodExtensionAggregateFromOwnFileRange -ModelLists $ModelLists -FolderIndex $FolderIndex -WorkerState $workerState
    }

    $rows = New-SapwoodExtensionGridRowsFromDictionaries `
        -RollupBytes $workerState['ExtensionRollupBytes'] `
        -RollupCounts $workerState['ExtensionRollupCounts'] `
        -RootLogicalBytes $rootLogical `
        -ScanState $ScanState
    [bool] $folderTruncated = [bool]$workerState['ExtensionRollupTruncated']
    [bool] $folderHasOther = $workerState['ExtensionRollupBytes'].ContainsKey($script:SapwoodExtensionKey_Other)
    return [pscustomobject]@{
        Rows                 = $rows
        ScopeLabel           = $scopeLabel
        ScopeText            = ('Scope: {0}' -f $scopeLabel)
        ShowSummarizeButton  = $false
        Refused              = $false
        StatusMessage        = $null
        ShowTruncationBanner = ($folderTruncated -or $folderHasOther)
        Truncated            = $folderTruncated
    }
}

function Get-SapwoodExtensionsGridSignature {
    param(
        $View,
        [string] $Scope,
        [int] $FolderIndex,
        [byte] $ScanState
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    $null = $parts.Add($Scope)
    $null = $parts.Add([string]$FolderIndex)
    $null = $parts.Add([string]$ScanState)
    $null = $parts.Add([string]$View.ShowSummarizeButton)
    $null = $parts.Add([string]$View.Refused)
    $null = $parts.Add([string]$View.Truncated)
    foreach ($row in @($View.Rows)) {
        if ($null -eq $row) {
            continue
        }

        $null = $parts.Add(('{0}:{1}:{2}' -f $row.Extension, $row.LogicalBytes, $row.Files))
    }

    return ($parts -join '|')
}

function Test-SapwoodUiExtensionsTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Extensions*')
    }

    return $false
}

function Update-SapwoodExtensionsTabPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tab = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsTabItem'
    if (Test-SapwoodUiTotalsAreProvisional -ScanState ([byte]$ctx.ScanState)) {
        $tab.Header = 'Extensions (provisional)'
    }
    else {
        $tab.Header = 'Extensions'
    }
}

function Update-SapwoodExtensionsGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [switch] $ForceRefresh
    )

    if (-not $ForceRefresh -and -not (Test-SapwoodUiExtensionsTabIsSelected -Window $Window)) {
        return $false
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    [string] $scope = Get-SapwoodExtensionsScopeFromWindow -Window $Window
    $ctx.ExtensionsScope = $scope
    [int] $folderIndex = 0
    if ($null -ne $ctx.SelectedFolderIndex) {
        $folderIndex = [int]$ctx.SelectedFolderIndex
    }

    [bool] $allowLarge = (
        [string]$ctx.ExtensionsManualSummarizeScope -eq $scope -and
        [int]$ctx.ExtensionsManualSummarizeFolderIndex -eq $folderIndex)
    [byte] $scanState = 0
    if ($null -ne $ctx.ScanState) {
        $scanState = [byte]$ctx.ScanState
    }

    $view = Get-SapwoodExtensionScopeView `
        -Scope $scope `
        -ModelLists $ctx.UiModelLists `
        -FolderIndex $folderIndex `
        -RollupBytes $ctx.UiExtensionRollupBytes `
        -RollupCounts $ctx.UiExtensionRollupCounts `
        -RollupTruncated ([bool]$ctx.UiExtensionRollupTruncated) `
        -ScanState $scanState `
        -AllowLargeAggregate:$allowLarge

    $scopeBanner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsScopeBannerText'
    $scopeBanner.Text = [string]$view.ScopeText
    $truncationBanner = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsTruncationBannerText'
    if ($view.ShowTruncationBanner) {
        $truncationBanner.Text = $script:SapwoodExtensionTruncationBanner
        $truncationBanner.Visibility = [System.Windows.Visibility]::Visible
    }
    else {
        $truncationBanner.Visibility = [System.Windows.Visibility]::Collapsed
    }

    $summarizeButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsSummarizeButton'
    if ($view.ShowSummarizeButton) {
        $summarizeButton.Visibility = [System.Windows.Visibility]::Visible
    }
    else {
        $summarizeButton.Visibility = [System.Windows.Visibility]::Collapsed
    }

    if ($view.Refused -and -not [string]::IsNullOrEmpty([string]$view.StatusMessage)) {
        Set-SapwoodUiStatusText -Window $Window -Text ([string]$view.StatusMessage)
    }

    Update-SapwoodExtensionsTabPresentation -Window $Window

    $extensionsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExtensionsGrid'
    $signature = Get-SapwoodExtensionsGridSignature `
        -View $view `
        -Scope $scope `
        -FolderIndex $folderIndex `
        -ScanState $scanState
    if (-not $ForceRefresh -and [string]$ctx['LastExtensionsSignature'] -eq $signature) {
        return $false
    }

    $rows = Invoke-SapwoodApplyPersistedDataGridSort `
        -Window $Window `
        -Grid $extensionsGrid `
        -Rows $view.Rows
    $changed = Set-SapwoodGridItemsSourceIfChanged `
        -Grid $extensionsGrid `
        -Signature $signature `
        -Rows $rows `
        -Context $ctx `
        -SignatureKey 'LastExtensionsSignature'
    if ($changed) {
        Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $extensionsGrid
    }

    return $changed
}

function Invoke-SapwoodUiHandleExtensionsScopeChanged {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.ExtensionsScope = Get-SapwoodExtensionsScopeFromWindow -Window $Window
    $null = Update-SapwoodExtensionsGrid -Window $Window -ForceRefresh
}

function Invoke-SapwoodUiHandleExtensionsSummarize {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    [string] $scope = Get-SapwoodExtensionsScopeFromWindow -Window $Window
    [int] $folderIndex = 0
    if ($null -ne $ctx.SelectedFolderIndex) {
        $folderIndex = [int]$ctx.SelectedFolderIndex
    }

    $ctx.ExtensionsManualSummarizeScope = $scope
    $ctx.ExtensionsManualSummarizeFolderIndex = $folderIndex
    $null = Update-SapwoodExtensionsGrid -Window $Window -ForceRefresh
}

function Update-SapwoodFolderDetailsGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return $false
    }

    [int] $selectedFolder = $script:SapwoodCompactRootFolderIndex
    if ($null -ne $ctx.SelectedFolderIndex) {
        $selectedFolder = [int]$ctx.SelectedFolderIndex
    }

    $folderDetailsGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $folderSignature = Get-SapwoodFolderDetailsGridSignature `
        -ModelLists $ctx.UiModelLists `
        -SelectedFolderIndex $selectedFolder
    if ([string]$ctx['LastFolderDetailsSignature'] -eq $folderSignature) {
        return $false
    }

    $folderRows = Get-SapwoodFolderDetailsGridRows `
        -ModelLists $ctx.UiModelLists `
        -SelectedFolderIndex $selectedFolder
    $folderRows = Invoke-SapwoodApplyPersistedDataGridSort `
        -Window $Window `
        -Grid $folderDetailsGrid `
        -Rows $folderRows

    $changed = Set-SapwoodGridItemsSourceIfChanged `
        -Grid $folderDetailsGrid `
        -Signature $folderSignature `
        -Rows $folderRows `
        -Context $ctx `
        -SignatureKey 'LastFolderDetailsSignature'
    if ($changed) {
        Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $folderDetailsGrid
    }

    return $changed
}

function Update-SapwoodLargestFilesGrid {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [switch] $ForceRefresh
    )

    if (-not $ForceRefresh -and -not (Test-SapwoodUiLargestFilesTabIsSelected -Window $Window)) {
        return $false
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $filesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FilesGrid'
    $heapIndices = @()
    if ($null -ne $ctx.LastHeapSnapshot) {
        $heapIndices = @($ctx.LastHeapSnapshot)
    }

    $signature = Get-SapwoodLargestFilesGridSignature `
        -ModelLists $ctx.UiModelLists `
        -HeapFileIndices $heapIndices `
        -ScanState ([byte]$ctx.ScanState)
    $rows = Get-SapwoodLargestFilesGridRows `
        -ModelLists $ctx.UiModelLists `
        -HeapFileIndices $heapIndices `
        -ScanState ([byte]$ctx.ScanState)
    $rows = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $filesGrid -Rows $rows

    $changed = Set-SapwoodGridItemsSourceIfChanged `
        -Grid $filesGrid `
        -Signature $signature `
        -Rows $rows `
        -Context $ctx `
        -SignatureKey 'LastFilesSignature'
    if ($changed) {
        Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $filesGrid
    }

    return $changed
}

function New-SapwoodFolderTreeItem {
    param(
        [System.Windows.Window] $Window,
        [int] $FolderIndex
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $item = [System.Windows.Controls.TreeViewItem]::new()
    Initialize-SapwoodFolderTreeItemHeader -Item $item -ModelLists $ctx.UiModelLists -FolderIndex $FolderIndex -Window $Window
    if (Test-SapwoodFolderIndexHasChildFolders -ModelLists $ctx.UiModelLists -FolderIndex $FolderIndex) {
        Add-SapwoodFolderTreeExpanderPlaceholder -Item $item
    }

    $expandNode = ${function:Expand-SapwoodFolderTreeItem}
    $expandHandler = {
        param($Sender, $EventArgs)
        if ($EventArgs.OriginalSource -ne $Sender) {
            return
        }

        & $expandNode -Window $Window -Item $Sender
    }.GetNewClosure()
    $item.Add_Expanded($expandHandler)
    return $item
}

function Expand-SapwoodFolderTreeItem {
    param(
        [System.Windows.Window] $Window,
        $Item
    )

    if ($null -eq $Item) {
        return
    }

    $folderIndexRaw = Get-SapwoodTreeItemFolderIndex -Item $Item
    if ($null -eq $folderIndexRaw) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.FolderTreeItems) {
        $ctx.FolderTreeItems = [System.Collections.Generic.Dictionary[int, System.Windows.Controls.TreeViewItem]]::new()
    }

    if ($null -eq $ctx.FolderTreeMaterialized) {
        $ctx.FolderTreeMaterialized = [System.Collections.Generic.HashSet[int]]::new()
    }

    [int] $folderIndex = [int]$folderIndexRaw
    if ($ctx.FolderTreeMaterialized.Contains($folderIndex)) {
        return
    }

    $null = $ctx.FolderTreeMaterialized.Add($folderIndex)
    $Item.Items.Clear()
    $children = Get-SapwoodImmediateChildFolderIndices -ModelLists $ctx.UiModelLists -ParentIndex $folderIndex
    [int] $materializeCount = $children.Count
    if ($materializeCount -gt $script:SapwoodTreeMaxChildrenPerNode) {
        $materializeCount = $script:SapwoodTreeMaxChildrenPerNode
    }

    for ($childOffset = 0; $childOffset -lt $materializeCount; $childOffset++) {
        [int] $child = [int]$children[$childOffset]
        if ($ctx.FolderTreeItems.ContainsKey($child)) {
            $childItem = $ctx.FolderTreeItems[$child]
        }
        else {
            $childItem = New-SapwoodFolderTreeItem -Window $Window -FolderIndex $child
            $ctx.FolderTreeItems[$child] = $childItem
        }

        $null = $Item.Items.Add($childItem)
    }

    if ($children.Count -gt $script:SapwoodTreeMaxChildrenPerNode) {
        [int] $omittedCount = $children.Count - $script:SapwoodTreeMaxChildrenPerNode
        $overflow = [System.Windows.Controls.TreeViewItem]::new()
        $overflow.Tag = $script:SapwoodFolderTreePlaceholderTag
        $overflow.Header = Get-SapwoodFolderTreeOverflowHeaderText -OmittedCount $omittedCount
        $null = $Item.Items.Add($overflow)
    }
}

function Get-SapwoodFolderTreeOverflowHeaderText {
    param(
        [int] $OmittedCount
    )

    return ('… {0} more folders — use Find or Folder Details' -f $OmittedCount)
}

function Add-SapwoodFolderTreeExpanderPlaceholder {
    param(
        $Item
    )

    if ($null -eq $Item -or $Item.Items.Count -gt 0) {
        return
    }

    $placeholder = [System.Windows.Controls.TreeViewItem]::new()
    $placeholder.Tag = $script:SapwoodFolderTreePlaceholderTag
    $null = $Item.Items.Add($placeholder)
}

function Update-SapwoodCollapsedFolderTreeExpander {
    param(
        [System.Windows.Window] $Window,
        $Item
    )

    if ($null -eq $Item -or $Item.IsExpanded) {
        return
    }

    $folderIndexRaw = Get-SapwoodTreeItemFolderIndex -Item $Item
    if ($null -eq $folderIndexRaw) {
        return
    }

    [int] $folderIndex = [int]$folderIndexRaw
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -ne $ctx.FolderTreeMaterialized -and $ctx.FolderTreeMaterialized.Contains($folderIndex)) {
        return
    }

    if (-not (Test-SapwoodFolderIndexHasChildFolders -ModelLists $ctx.UiModelLists -FolderIndex $folderIndex)) {
        return
    }

    Add-SapwoodFolderTreeExpanderPlaceholder -Item $Item
}

function Update-SapwoodExpandedFolderTreeChildren {
    param(
        [System.Windows.Window] $Window,
        $ParentItem,
        $UpdatedFolderIndices
    )

    if ($null -eq $ParentItem) {
        return
    }

    $parentIndexRaw = Get-SapwoodTreeItemFolderIndex -Item $ParentItem
    if ($null -eq $parentIndexRaw) {
        return
    }

    [int] $parentIndex = [int]$parentIndexRaw
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.FolderTreeMaterialized -or -not $ctx.FolderTreeMaterialized.Contains($parentIndex)) {
        return
    }

    if ($null -eq $ctx.FolderTreeItems) {
        $ctx.FolderTreeItems = [System.Collections.Generic.Dictionary[int, System.Windows.Controls.TreeViewItem]]::new()
    }

    $existingIndices = [System.Collections.Generic.HashSet[int]]::new()
    $currentOrder = [System.Collections.Generic.List[int]]::new()
    $overflow = $null
    foreach ($childItem in @($ParentItem.Items)) {
        $childIndexRaw = Get-SapwoodTreeItemFolderIndex -Item $childItem
        if ($null -eq $childIndexRaw) {
            $overflow = $childItem
            continue
        }

        [int] $childIndex = [int]$childIndexRaw
        if ($existingIndices.Add($childIndex)) {
            $null = $currentOrder.Add($childIndex)
        }
    }

    $childCounts = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderChildFolderCounts'
    [int] $childCountHint = 0
    if ($null -ne $childCounts -and $parentIndex -ge 0 -and $parentIndex -lt $childCounts.Count) {
        $childCountHint = [int]$childCounts[$parentIndex]
    }

    $directChildMissing = $false
    $parentIndices = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderParentIndices'
    if ($null -ne $UpdatedFolderIndices -and $null -ne $parentIndices) {
        foreach ($folderIndex in $UpdatedFolderIndices) {
            [int] $candidate = [int]$folderIndex
            if ($candidate -lt 0 -or $candidate -ge $parentIndices.Count) {
                continue
            }

            if ([int]$parentIndices[$candidate] -ne $parentIndex) {
                continue
            }

            if (-not $existingIndices.Contains($candidate)) {
                $directChildMissing = $true
                break
            }
        }
    }

    # A full child-slice sort is only needed to discover siblings that are not on screen yet.
    # Size changes among folders already shown are an adjacent-pair check, then a sort of that
    # shown set (at most the 2,000 cap plus a Show in tree extra).
    [int] $shownCount = $currentOrder.Count
    $needFullChildList = ($shownCount -lt $script:SapwoodTreeMaxChildrenPerNode) -and
        ($childCountHint -gt $shownCount -or $directChildMissing)

    $desired = [System.Collections.Generic.List[int]]::new()
    [string] $overflowHeader = $null
    if ($needFullChildList) {
        $sortedChildren = @(Get-SapwoodImmediateChildFolderIndices -ModelLists $ctx.UiModelLists -ParentIndex $parentIndex)
        $visible = [System.Collections.Generic.HashSet[int]]::new()
        foreach ($existingIndex in $existingIndices) {
            $null = $visible.Add([int]$existingIndex)
        }

        [int] $slotsForNew = $script:SapwoodTreeMaxChildrenPerNode - $visible.Count
        if ($slotsForNew -lt 0) {
            $slotsForNew = 0
        }

        foreach ($sortedIndexRaw in $sortedChildren) {
            if ($slotsForNew -le 0) {
                break
            }

            [int] $sortedIndex = [int]$sortedIndexRaw
            if ($visible.Contains($sortedIndex)) {
                continue
            }

            $null = $visible.Add($sortedIndex)
            $slotsForNew--
        }

        $desiredSet = [System.Collections.Generic.HashSet[int]]::new()
        foreach ($sortedIndexRaw in $sortedChildren) {
            [int] $sortedIndex = [int]$sortedIndexRaw
            if (-not $visible.Contains($sortedIndex)) {
                continue
            }

            if ($desiredSet.Add($sortedIndex)) {
                $null = $desired.Add($sortedIndex)
            }
        }

        foreach ($existingIndex in $currentOrder) {
            [int] $keepIndex = [int]$existingIndex
            if ($desiredSet.Add($keepIndex)) {
                $null = $desired.Add($keepIndex)
            }
        }

        if ($sortedChildren.Count -gt $script:SapwoodTreeMaxChildrenPerNode) {
            [int] $omittedCount = $sortedChildren.Count - $script:SapwoodTreeMaxChildrenPerNode
            $overflowHeader = Get-SapwoodFolderTreeOverflowHeaderText -OmittedCount $omittedCount
        }
    }
    else {
        if ($shownCount -gt 0) {
            $shownIndices = [int[]]::new($shownCount)
            $currentOrder.CopyTo($shownIndices, 0)
            $bytes = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderSubtreeLogicalBytes'
            $names = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderNames'
            $shownInOrder = $true
            for ($pairIndex = 1; $pairIndex -lt $shownIndices.Length; $pairIndex++) {
                [int] $pairCompare = Compare-SapwoodFolderTreeChildOrder `
                    -Bytes $bytes `
                    -Names $names `
                    -LeftIndex $shownIndices[$pairIndex - 1] `
                    -RightIndex $shownIndices[$pairIndex]
                if ($pairCompare -gt 0) {
                    $shownInOrder = $false
                    break
                }
            }

            if (-not $shownInOrder) {
                Sort-SapwoodFolderTreeChildIndices -ModelLists $ctx.UiModelLists -Indices $shownIndices
            }

            foreach ($shownIndex in $shownIndices) {
                $null = $desired.Add([int]$shownIndex)
            }
        }

        if ($childCountHint -gt $script:SapwoodTreeMaxChildrenPerNode) {
            [int] $omittedCount = $childCountHint - $script:SapwoodTreeMaxChildrenPerNode
            $overflowHeader = Get-SapwoodFolderTreeOverflowHeaderText -OmittedCount $omittedCount
        }
        elseif ($null -ne $overflow) {
            $overflowHeader = [string]$overflow.Header
        }
    }

    $orderUnchanged = $currentOrder.Count -eq $desired.Count
    if ($orderUnchanged) {
        for ($orderIndex = 0; $orderIndex -lt $desired.Count; $orderIndex++) {
            if ([int]$currentOrder[$orderIndex] -ne [int]$desired[$orderIndex]) {
                $orderUnchanged = $false
                break
            }
        }
    }

    $overflowUnchanged = $false
    if ([string]::IsNullOrEmpty($overflowHeader)) {
        $overflowUnchanged = $null -eq $overflow
    }
    elseif ($null -ne $overflow -and [string]$overflow.Header -eq $overflowHeader) {
        $overflowUnchanged = $true
    }

    if ($orderUnchanged -and $overflowUnchanged) {
        return
    }

    if ($orderUnchanged) {
        if ([string]::IsNullOrEmpty($overflowHeader)) {
            if ($null -ne $overflow) {
                $null = $ParentItem.Items.Remove($overflow)
            }
        }
        elseif ($null -eq $overflow) {
            $overflow = [System.Windows.Controls.TreeViewItem]::new()
            $overflow.Tag = $script:SapwoodFolderTreePlaceholderTag
            $overflow.Header = $overflowHeader
            $null = $ParentItem.Items.Add($overflow)
        }
        else {
            $overflow.Header = $overflowHeader
        }

        return
    }

    $expandedChildren = [System.Collections.Generic.HashSet[int]]::new()
    $selectedIndex = $null
    $itemsToShow = [System.Collections.Generic.List[System.Windows.Controls.TreeViewItem]]::new()
    foreach ($desiredIndexRaw in $desired) {
        [int] $desiredIndex = [int]$desiredIndexRaw
        if ($ctx.FolderTreeItems.ContainsKey($desiredIndex)) {
            $childItem = $ctx.FolderTreeItems[$desiredIndex]
        }
        else {
            $childItem = New-SapwoodFolderTreeItem -Window $Window -FolderIndex $desiredIndex
            $ctx.FolderTreeItems[$desiredIndex] = $childItem
        }

        if ($childItem.IsExpanded) {
            $null = $expandedChildren.Add($desiredIndex)
        }

        if ($childItem.IsSelected) {
            $selectedIndex = $desiredIndex
        }

        $null = $itemsToShow.Add($childItem)
    }

    foreach ($childItem in @($ParentItem.Items)) {
        $null = $ParentItem.Items.Remove($childItem)
    }

    foreach ($childItem in $itemsToShow) {
        $null = $ParentItem.Items.Add($childItem)
    }

    if (-not [string]::IsNullOrEmpty($overflowHeader)) {
        if ($null -eq $overflow) {
            $overflow = [System.Windows.Controls.TreeViewItem]::new()
            $overflow.Tag = $script:SapwoodFolderTreePlaceholderTag
        }

        $overflow.Header = $overflowHeader
        $null = $ParentItem.Items.Add($overflow)
    }

    foreach ($childItem in $itemsToShow) {
        $restoredIndexRaw = Get-SapwoodTreeItemFolderIndex -Item $childItem
        if ($null -eq $restoredIndexRaw) {
            continue
        }

        [int] $restoredIndex = [int]$restoredIndexRaw
        if ($expandedChildren.Contains($restoredIndex) -and -not $childItem.IsExpanded) {
            $childItem.IsExpanded = $true
        }

        if ($null -ne $selectedIndex -and $restoredIndex -eq $selectedIndex -and -not $childItem.IsSelected) {
            $childItem.IsSelected = $true
        }
    }
}

function Update-SapwoodFolderTreeStructureForBatch {
    param(
        [System.Windows.Window] $Window,
        $UpdatedFolderIndices
    )

    if ($null -eq $UpdatedFolderIndices -or $UpdatedFolderIndices.Count -eq 0) {
        return
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.FolderTreeItems -or $ctx.FolderTreeItems.Count -eq 0) {
        return
    }

    $parents = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderParentIndices'
    $parentsToReorder = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($folderIndex in $UpdatedFolderIndices) {
        [int] $index = [int]$folderIndex
        if ($ctx.FolderTreeItems.ContainsKey($index)) {
            Update-SapwoodCollapsedFolderTreeExpander -Window $Window -Item $ctx.FolderTreeItems[$index]
        }

        if ($null -eq $parents -or $index -lt 0 -or $index -ge $parents.Count) {
            continue
        }

        [int] $parentIndex = [int]$parents[$index]
        if ($parentIndex -lt 0 -or -not $ctx.FolderTreeItems.ContainsKey($parentIndex)) {
            continue
        }

        $parentItem = $ctx.FolderTreeItems[$parentIndex]
        $parentMaterialized = $null -ne $ctx.FolderTreeMaterialized -and $ctx.FolderTreeMaterialized.Contains($parentIndex)
        if ($parentMaterialized) {
            $null = $parentsToReorder.Add($parentIndex)
        }
        else {
            Update-SapwoodCollapsedFolderTreeExpander -Window $Window -Item $parentItem
        }
    }

    foreach ($parentIndex in $parentsToReorder) {
        if (-not $ctx.FolderTreeItems.ContainsKey($parentIndex)) {
            continue
        }

        Update-SapwoodExpandedFolderTreeChildren `
            -Window $Window `
            -ParentItem $ctx.FolderTreeItems[$parentIndex] `
            -UpdatedFolderIndices $UpdatedFolderIndices
    }
}

function Add-SapwoodFolderTreeCappedOutChild {
    param(
        [System.Windows.Window] $Window,
        $ParentItem,
        [int] $ChildIndex
    )

    if ($null -eq $ParentItem -or $ParentItem.Items.Count -lt 1) {
        return $null
    }

    $placeholder = $ParentItem.Items[$ParentItem.Items.Count - 1]
    if ($placeholder.Tag -ne $script:SapwoodFolderTreePlaceholderTag) {
        return $null
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $parents = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderParentIndices'
    $parentIndex = Get-SapwoodTreeItemFolderIndex -Item $ParentItem
    if ($null -eq $parents -or $null -eq $parentIndex -or $ChildIndex -lt 0 -or $ChildIndex -ge $parents.Count) {
        return $null
    }

    if ([int]$parents[$ChildIndex] -ne [int]$parentIndex) {
        return $null
    }

    if ($ctx.FolderTreeItems.ContainsKey($ChildIndex)) {
        return $ctx.FolderTreeItems[$ChildIndex]
    }

    $childItem = New-SapwoodFolderTreeItem -Window $Window -FolderIndex $ChildIndex
    $ctx.FolderTreeItems[$ChildIndex] = $childItem
    [int] $insertAt = $ParentItem.Items.Count - 1
    $null = $ParentItem.Items.Insert($insertAt, $childItem)
    return $childItem
}

function Set-SapwoodUiStatusText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Text
    )

    $statusText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'StatusTextBlock'
    $statusText.Text = $Text
}

function Clear-SapwoodUiShowInTreeTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.ShowInTreeFolderIndex = $null
    $ctx.ShowInTreeFileIndex = -1
}

function Set-SapwoodUiShowInTreeTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [int] $FolderIndex,

        [Parameter()]
        [int] $FileIndex = -1
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.ShowInTreeFolderIndex = $FolderIndex
    $ctx.ShowInTreeFileIndex = $FileIndex
}

function Test-SapwoodUiShowInTreeTargetAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    return ($null -ne $ctx.ShowInTreeFolderIndex -and [int]$ctx.ShowInTreeFolderIndex -ge 0)
}

function Get-SapwoodRowIntProperty {
    param(
        $Row,
        [string] $Name
    )

    if ($null -eq $Row) {
        return $null
    }

    $raw = $null
    if ($Row -is [System.Collections.IDictionary]) {
        if (-not $Row.Contains($Name)) {
            return $null
        }

        $raw = $Row[$Name]
    }
    elseif ($null -eq $Row.PSObject.Properties[$Name]) {
        return $null
    }
    else {
        $raw = $Row.$Name
    }

    if ($null -eq $raw) {
        return $null
    }

    return [int]$raw
}

function Get-SapwoodShowInTreeTargetFromFolderDetailsRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Row,

        [Parameter(Mandatory)]
        $ModelLists
    )

    if ($null -eq $Row) {
        return $null
    }

    $isFolder = $false
    if ($Row -is [System.Collections.IDictionary]) {
        if ($Row.Contains('IsFolder')) {
            $isFolder = [bool]$Row['IsFolder']
        }
    }
    elseif ($null -ne $Row.PSObject.Properties['IsFolder']) {
        $isFolder = [bool]$Row.IsFolder
    }

    if ($isFolder) {
        $folderIndex = Get-SapwoodRowIntProperty -Row $Row -Name 'FolderIndex'
        if ($null -eq $folderIndex -or $folderIndex -lt 0) {
            return $null
        }

        return [pscustomobject]@{
            FolderIndex = [int]$folderIndex
            FileIndex   = -1
        }
    }

    $fileIndex = Get-SapwoodRowIntProperty -Row $Row -Name 'FileIndex'
    if ($null -eq $fileIndex -or $fileIndex -lt 0) {
        return $null
    }

    $parents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileParentFolderIndices'
    if ($null -eq $parents -or $fileIndex -ge $parents.Count) {
        return $null
    }

    return [pscustomobject]@{
        FolderIndex = [int]$parents[$fileIndex]
        FileIndex   = [int]$fileIndex
    }
}

function Get-SapwoodShowInTreeTargetFromLargestFilesRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Row,

        $ModelLists
    )

    if ($null -eq $Row -or $null -eq $ModelLists) {
        return $null
    }

    $fileIndex = Get-SapwoodRowIntProperty -Row $Row -Name 'FileIndex'
    if ($null -eq $fileIndex) {
        $path = ''
        if ($Row -is [System.Collections.IDictionary]) {
            if ($Row.Contains('Path')) {
                $path = [string]$Row['Path']
            }
        }
        elseif ($null -ne $Row.PSObject.Properties['Path']) {
            $path = [string]$Row.Path
        }

        if ([string]::IsNullOrWhiteSpace($path)) {
            return $null
        }

        $resolved = Resolve-SapwoodPathToFolderIndex -ModelLists $ModelLists -AbsolutePath $path
        if (-not $resolved.Success -or [int]$resolved.FileIndex -lt 0) {
            return $null
        }

        return [pscustomobject]@{
            FolderIndex = [int]$resolved.FolderIndex
            FileIndex   = [int]$resolved.FileIndex
        }
    }

    if ($fileIndex -lt 0) {
        return $null
    }

    $parents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileParentFolderIndices'
    if ($null -eq $parents -or $fileIndex -ge $parents.Count) {
        return $null
    }

    return [pscustomobject]@{
        FolderIndex = [int]$parents[$fileIndex]
        FileIndex   = [int]$fileIndex
    }
}

function Get-SapwoodShowInTreeTargetFromIssuesRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Row,

        $ModelLists
    )

    if ($null -eq $Row -or $null -eq $ModelLists) {
        return $null
    }

    $path = ''
    if ($Row -is [System.Collections.IDictionary]) {
        if ($Row.Contains('Path')) {
            $path = [string]$Row['Path']
        }
    }
    elseif ($null -ne $Row.PSObject.Properties['Path']) {
        $path = [string]$Row.Path
    }

    if ([string]::IsNullOrWhiteSpace($path)) {
        return $null
    }

    $resolved = Resolve-SapwoodPathToFolderIndex -ModelLists $ModelLists -AbsolutePath $path
    if (-not $resolved.Success) {
        return $null
    }

    [int] $fileIndex = -1
    if ($null -ne $resolved.FileIndex) {
        $fileIndex = [int]$resolved.FileIndex
    }

    return [pscustomobject]@{
        FolderIndex = [int]$resolved.FolderIndex
        FileIndex   = $fileIndex
    }
}

function Get-SapwoodFolderIndexAncestorChain {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter(Mandatory)]
        [int] $FolderIndex
    )

    $names = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $parents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderParentIndices'
    if ($null -eq $names -or $FolderIndex -lt 0 -or $FolderIndex -ge $names.Count -or $null -eq $parents) {
        return $null
    }

    $leafToRoot = [System.Collections.Generic.List[int]]::new()
    $seen = @{}
    [int] $current = $FolderIndex
    while ($true) {
        if ($seen.ContainsKey($current)) {
            return $null
        }

        $seen[$current] = $true
        $null = $leafToRoot.Add($current)
        if ($current -eq $script:SapwoodCompactRootFolderIndex) {
            break
        }

        if ($current -ge $parents.Count) {
            return $null
        }

        [int] $parentIndex = [int]$parents[$current]
        if ($parentIndex -lt 0 -or $parentIndex -ge $names.Count) {
            return $null
        }

        $current = $parentIndex
    }

    $chain = [int[]]::new($leafToRoot.Count)
    for ($i = 0; $i -lt $leafToRoot.Count; $i++) {
        $chain[$leafToRoot.Count - 1 - $i] = [int]$leafToRoot[$i]
    }

    return ,$chain
}

function Select-SapwoodFolderDetailsFileRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [int] $FolderIndex,

        [Parameter(Mandatory)]
        [int] $FileIndex
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $range = Get-SapwoodOwnFileRange -ModelLists $ctx.UiModelLists -FolderIndex $FolderIndex
    [int] $start = [int]$range[0]
    [int] $length = [int]$range[1]
    $inRange = ($FileIndex -ge $start -and $FileIndex -lt ($start + $length))
    if (-not $inRange) {
        return $false
    }

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    foreach ($row in @($grid.Items)) {
        $rowFileIndex = Get-SapwoodRowIntProperty -Row $row -Name 'FileIndex'
        if ($null -ne $rowFileIndex -and $rowFileIndex -eq $FileIndex) {
            $grid.SelectedItem = $row
            return $true
        }
    }

    return $false
}

function Select-SapwoodFolderInTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [int] $FolderIndex,

        [Parameter()]
        [int] $FileIndex = -1
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $previousItem = $tree.SelectedItem
    $previousFolderIndex = $ctx.SelectedFolderIndex

    $chain = $null
    if ($null -ne $ctx.UiModelLists) {
        $chain = Get-SapwoodFolderIndexAncestorChain -ModelLists $ctx.UiModelLists -FolderIndex $FolderIndex
    }

    if ($null -eq $chain) {
        Set-SapwoodUiStatusText -Window $Window -Text $script:SapwoodStatusPathNotInScanResults
        return [pscustomobject]@{
            Navigated       = $false
            FolderIndex     = $previousFolderIndex
            FileRowSelected = $false
            StatusMessage   = $script:SapwoodStatusPathNotInScanResults
        }
    }

    if ($null -eq $ctx.FolderTreeItems) {
        $ctx.FolderTreeItems = [System.Collections.Generic.Dictionary[int, System.Windows.Controls.TreeViewItem]]::new()
    }

    [int] $targetIndex = [int]$chain[$chain.Count - 1]
    for ($i = 0; $i -lt ($chain.Count - 1); $i++) {
        [int] $ancestorIndex = [int]$chain[$i]
        if (-not $ctx.FolderTreeItems.ContainsKey($ancestorIndex)) {
            if ($previousItem -is [System.Windows.Controls.TreeViewItem]) {
                $previousItem.IsSelected = $true
            }

            $ctx.SelectedFolderIndex = $previousFolderIndex
            Set-SapwoodUiStatusText -Window $Window -Text $script:SapwoodStatusPathNotInScanResults
            return [pscustomobject]@{
                Navigated       = $false
                FolderIndex     = $previousFolderIndex
                FileRowSelected = $false
                StatusMessage   = $script:SapwoodStatusPathNotInScanResults
            }
        }

        $ancestorItem = $ctx.FolderTreeItems[$ancestorIndex]
        Expand-SapwoodFolderTreeItem -Window $Window -Item $ancestorItem
        if (-not $ancestorItem.IsExpanded) {
            $ancestorItem.IsExpanded = $true
        }
    }

    if (-not $ctx.FolderTreeItems.ContainsKey($targetIndex)) {
        $parentItem = $null
        if ($chain.Count -ge 2) {
            [int] $parentIndex = [int]$chain[$chain.Count - 2]
            if ($ctx.FolderTreeItems.ContainsKey($parentIndex)) {
                $parentItem = $ctx.FolderTreeItems[$parentIndex]
            }
        }

        $inserted = Add-SapwoodFolderTreeCappedOutChild `
            -Window $Window `
            -ParentItem $parentItem `
            -ChildIndex $targetIndex
        if ($null -eq $inserted) {
            if ($previousItem -is [System.Windows.Controls.TreeViewItem]) {
                $previousItem.IsSelected = $true
            }

            $ctx.SelectedFolderIndex = $previousFolderIndex
            Set-SapwoodUiStatusText -Window $Window -Text $script:SapwoodStatusPathNotInScanResults
            return [pscustomobject]@{
                Navigated       = $false
                FolderIndex     = $previousFolderIndex
                FileRowSelected = $false
                StatusMessage   = $script:SapwoodStatusPathNotInScanResults
            }
        }
    }

    $targetItem = $ctx.FolderTreeItems[$targetIndex]
    $targetItem.IsSelected = $true
    try {
        $targetItem.BringIntoView()
    }
    catch {
        # Selection is already set above; scrolling the row into view is cosmetic.
    }

    $ctx.SelectedFolderIndex = $targetIndex
    $null = Update-SapwoodFolderDetailsGrid -Window $Window
    if (Test-SapwoodUiExtensionsTabIsSelected -Window $Window) {
        $null = Update-SapwoodExtensionsGrid -Window $Window -ForceRefresh
    }

    $fileRowSelected = $false
    $statusMessage = $null
    if ($FileIndex -ge 0) {
        $fileRowSelected = Select-SapwoodFolderDetailsFileRow `
            -Window $Window `
            -FolderIndex $targetIndex `
            -FileIndex $FileIndex
        if (-not $fileRowSelected) {
            $statusMessage = $script:SapwoodStatusFileMissingFromFolderDetails
            Set-SapwoodUiStatusText -Window $Window -Text $statusMessage
        }
    }

    return [pscustomobject]@{
        Navigated       = $true
        FolderIndex     = $targetIndex
        FileRowSelected = [bool]$fileRowSelected
        StatusMessage   = $statusMessage
    }
}

function Invoke-SapwoodUiHandleShowInTree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $previousItem = $tree.SelectedItem
    $previousFolderIndex = $ctx.SelectedFolderIndex

    if (-not (Test-SapwoodUiShowInTreeTargetAvailable -Window $Window)) {
        if ($previousItem -is [System.Windows.Controls.TreeViewItem]) {
            $previousItem.IsSelected = $true
        }

        $ctx.SelectedFolderIndex = $previousFolderIndex
        Set-SapwoodUiStatusText -Window $Window -Text $script:SapwoodStatusPathNotInScanResults
        return [pscustomobject]@{
            Navigated       = $false
            FolderIndex     = $previousFolderIndex
            FileRowSelected = $false
            StatusMessage   = $script:SapwoodStatusPathNotInScanResults
        }
    }

    [int] $folderIndex = [int]$ctx.ShowInTreeFolderIndex
    [int] $fileIndex = -1
    if ($null -ne $ctx.ShowInTreeFileIndex) {
        $fileIndex = [int]$ctx.ShowInTreeFileIndex
    }

    return Select-SapwoodFolderInTree `
        -Window $Window `
        -FolderIndex $folderIndex `
        -FileIndex $fileIndex
}

function Update-SapwoodFolderTreeHeaders {
    param(
        [System.Windows.Window] $Window,

        [Parameter()]
        $UpdatedFolderIndices = $null
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.FolderTreeItems) {
        $ctx.FolderTreeItems = [System.Collections.Generic.Dictionary[int, System.Windows.Controls.TreeViewItem]]::new()
    }

    $names = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name 'FolderNames'
    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    if ($null -ne $names -and $names.Count -gt 0 -and -not $ctx.FolderTreeItems.ContainsKey(0)) {
        $rootItem = New-SapwoodFolderTreeItem -Window $Window -FolderIndex 0
        $null = $tree.Items.Add($rootItem)
        $ctx.FolderTreeItems[0] = $rootItem
    }

    if ($null -ne $UpdatedFolderIndices -and $UpdatedFolderIndices.Count -gt 0) {
        Update-SapwoodMaterializedFolderTreeItems `
            -Window $Window `
            -ModelLists $ctx.UiModelLists `
            -ScanState ([byte]$ctx.ScanState) `
            -UpdatedFolderIndices $UpdatedFolderIndices
    }

    foreach ($pair in @($ctx.FolderTreeItems.GetEnumerator())) {
        [int] $folderIndex = $pair.Key
        $item = $pair.Value
        $tag = $item.Tag
        if ($tag -is [hashtable] -and $tag.ContainsKey('Elements') -and $null -ne $tag.Elements) {
            continue
        }

        Initialize-SapwoodFolderTreeItemHeader `
            -Item $item `
            -ModelLists $ctx.UiModelLists `
            -FolderIndex $folderIndex `
            -Window $Window
    }

    Update-SapwoodFolderTreeStructureForBatch -Window $Window -UpdatedFolderIndices $UpdatedFolderIndices
}

function Set-SapwoodFolderTreeSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        $Model
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $Model
    if ($null -eq $ctx.FolderTreeItems) {
        $ctx.FolderTreeItems = [System.Collections.Generic.Dictionary[int, System.Windows.Controls.TreeViewItem]]::new()
    }
    else {
        $ctx.FolderTreeItems.Clear()
    }

    if ($null -eq $ctx.FolderTreeMaterialized) {
        $ctx.FolderTreeMaterialized = [System.Collections.Generic.HashSet[int]]::new()
    }
    else {
        $ctx.FolderTreeMaterialized.Clear()
    }

    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $tree.Items.Clear()
    Update-SapwoodFolderTreeHeaders -Window $Window
}

function Invoke-SapwoodUiDrainQueueTick {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [int] $MaxEntriesPerTick = $script:SapwoodQueueDrainMaxEntriesPerTick,

        [Parameter()]
        [long] $MaxPayloadBytesPerTick = $script:SapwoodQueueDrainMaxPayloadBytesPerTick
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $workerFinished = $false
    if ($null -ne $ctx.WorkerSession -and $null -ne $ctx.WorkerSession.Handle) {
        $workerFinished = [bool]$ctx.WorkerSession.Handle.IsCompleted
    }

    if ($null -ne $ctx.CancellationSource -and
        $ctx.CancellationSource.IsCancellationRequested -and
        [byte]$ctx.ScanState -eq $script:SapwoodScanState_Scanning) {
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $Window `
            -Event $script:SapwoodScanStateEvent_CancelRequested
    }

    if ($null -eq $ctx.UiModelLists) {
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
    }

    if ($null -eq $ctx.UiIssueSamples) {
        $ctx.UiIssueSamples = [System.Collections.Generic.List[hashtable]]::new()
    }

    $folderListNames = @(
        'FolderNames',
        'FolderParentIndices',
        'FolderOwnLogicalBytes',
        'FolderSubtreeLogicalBytes',
        'FolderOwnFileCounts',
        'FolderOwnFileStartIndices',
        'FolderChildFolderStartIndices',
        'FolderChildFolderCounts',
        'FolderSubtreeFileCounts',
        'FolderSubtreeFolderCounts',
        'FolderCompressedSparseCounts',
        'FolderStatusBytes',
        'FolderAgeSubtreeBytes0',
        'FolderAgeSubtreeBytes1',
        'FolderAgeSubtreeBytes2',
        'FolderAgeSubtreeBytes3',
        'FolderAgeSubtreeBytesUnknown',
        'FolderSubtreeNewestUtcTicks'
    )
    $fileListNames = @(
        'FileNames',
        'FileParentFolderIndices',
        'FileLogicalBytes',
        'FileAllocatedBytes',
        'FileUtcTicks',
        'FileFlagsBytes'
    )

    [int] $batchesProcessed = 0
    [long] $entriesProcessed = 0
    [long] $payloadProcessed = 0
    $stoppedForBudget = $false
    $latestCounts = $null
    $latestProgress = [string]$ctx.LastProgressPath
    $issuesAdded = 0
    $heapChanged = $false
    [int] $selectedFolder = 0
    if ($null -ne $ctx.SelectedFolderIndex) {
        $selectedFolder = [int]$ctx.SelectedFolderIndex
    }

    $folderIndicesUpdated = [System.Collections.Generic.HashSet[int]]::new()

    # UI/worker list pairs are resolved once per tick, after the first batch has been taken (the
    # worker publishes its lists before it sends any batch). Per-slot sync through
    # Sync-SapwoodUiSnapshotSlot costs ~100 µs per file (19 function calls); the inline copy
    # below applies the same destination-grows-to-index rule over cached references.
    $folderListPairs = $null
    $fileListPairs = $null

    while ($true) {
        $batch = $null
        if ($null -ne $ctx.DrainStash) {
            $batch = $ctx.DrainStash
            $ctx.DrainStash = $null
        }
        elseif ($null -ne $ctx.ResultQueue) {
            $batch = Receive-SapwoodScanResultBatch -Queue $ctx.ResultQueue -TimeoutMilliseconds 0
        }

        if ($null -eq $batch) {
            break
        }

        $isTerminal = $false
        if ($null -ne $batch.PSObject.Properties['Kind'] -and [string]$batch.Kind -eq 'Terminal') {
            $isTerminal = $true
        }

        if (-not $isTerminal) {
            [long] $batchEntries = 0
            [long] $batchBytes = 0
            if ($null -ne $batch.PSObject.Properties['EntryCount']) {
                $batchEntries = [long]$batch.EntryCount
            }
            if ($null -ne $batch.PSObject.Properties['PayloadBytes']) {
                $batchBytes = [long]$batch.PayloadBytes
            }

            $overEntryBudget = ($entriesProcessed + $batchEntries) -gt $MaxEntriesPerTick
            $overByteBudget = ($payloadProcessed + $batchBytes) -gt $MaxPayloadBytesPerTick
            if ($batchesProcessed -gt 0 -and ($overEntryBudget -or $overByteBudget)) {
                $ctx.DrainStash = $batch
                $stoppedForBudget = $true
                break
            }

            if ($null -eq $fileListPairs) {
                $folderListPairs = [System.Collections.Generic.List[object]]::new()
                foreach ($name in $folderListNames) {
                    $uiList = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name $name
                    $workerList = Get-SapwoodUiOwnedList -ModelLists $ctx.WorkerModelLists -Name $name
                    if ($null -ne $uiList -and $null -ne $workerList) {
                        $null = $folderListPairs.Add(@($uiList, $workerList))
                    }
                }

                $fileListPairs = [System.Collections.Generic.List[object]]::new()
                foreach ($name in $fileListNames) {
                    $uiList = Get-SapwoodUiOwnedList -ModelLists $ctx.UiModelLists -Name $name
                    $workerList = Get-SapwoodUiOwnedList -ModelLists $ctx.WorkerModelLists -Name $name
                    if ($null -ne $uiList -and $null -ne $workerList) {
                        $null = $fileListPairs.Add(@($uiList, $workerList))
                    }
                }
            }

            if ($null -ne $batch.FolderIndexUpdates) {
                foreach ($folderIndex in $batch.FolderIndexUpdates) {
                    [int] $updatedIndex = [int]$folderIndex
                    $null = $folderIndicesUpdated.Add($updatedIndex)
                    foreach ($pair in $folderListPairs) {
                        $destination = $pair[0]
                        $source = $pair[1]
                        if ($updatedIndex -lt 0 -or $updatedIndex -ge $source.Count) {
                            continue
                        }

                        while ($destination.Count -lt $updatedIndex) {
                            $destination.Add($source[$destination.Count])
                        }

                        if ($destination.Count -eq $updatedIndex) {
                            $destination.Add($source[$updatedIndex])
                        }
                        else {
                            $destination[$updatedIndex] = $source[$updatedIndex]
                        }
                    }
                }
            }

            if ($null -ne $batch.NewFileIndexCount -and [int]$batch.NewFileIndexCount -gt 0) {
                [int] $fileStart = [int]$batch.NewFileIndexStart
                [int] $fileEnd = $fileStart + [int]$batch.NewFileIndexCount
                foreach ($pair in $fileListPairs) {
                    $destination = $pair[0]
                    $source = $pair[1]
                    [int] $copyEnd = [Math]::Min($fileEnd, $source.Count)
                    if ($copyEnd -le $fileStart) {
                        continue
                    }

                    # File records are append-only, so the new slice is normally exactly the
                    # destination's tail: one range copy instead of a per-index sync.
                    if ($destination.Count -eq $fileStart) {
                        $destination.AddRange($source.GetRange($fileStart, $copyEnd - $fileStart))
                        continue
                    }

                    for ($fileIndex = $fileStart; $fileIndex -lt $copyEnd; $fileIndex++) {
                        while ($destination.Count -lt $fileIndex) {
                            $destination.Add($source[$destination.Count])
                        }

                        if ($destination.Count -eq $fileIndex) {
                            $destination.Add($source[$fileIndex])
                        }
                        else {
                            $destination[$fileIndex] = $source[$fileIndex]
                        }
                    }
                }
            }

            if ($null -ne $batch.IssueSamples) {
                foreach ($sample in $batch.IssueSamples) {
                    $null = $ctx.UiIssueSamples.Add(@{
                            Category          = [byte]$sample['Category']
                            Operation         = [string]$sample['Operation']
                            Path              = [string]$sample['Path']
                            Message           = [string]$sample['Message']
                            TimestampUtcTicks = [long]$sample['TimestampUtcTicks']
                        })
                    $issuesAdded++
                }
            }

            if ($null -ne $batch.HeapSnapshot) {
                $ctx.LastHeapSnapshot = @($batch.HeapSnapshot)
                $heapChanged = $true
            }

            if ($null -ne $batch.Counts) {
                $latestCounts = $batch.Counts
                Update-SapwoodUiExtensionRollupFromCounts -Window $Window -Counts $batch.Counts
                if ($batch.Counts.ContainsKey('ScanStartedUtcTicks') -and $null -eq $ctx.ScanStartedUtcTicks) {
                    [long] $startTicks = [long]$batch.Counts['ScanStartedUtcTicks']
                    if ($startTicks -gt 0) {
                        $ctx.ScanStartedUtcTicks = $startTicks
                    }
                }
            }

            if (-not [string]::IsNullOrEmpty([string]$batch.ProgressPath)) {
                $latestProgress = [string]$batch.ProgressPath
            }

            if ($null -ne $batch.PSObject.Properties['OpenFolderIndex']) {
                $ctx.TopFoldersOpenFolderIndex = [int]$batch.OpenFolderIndex
            }

            $entriesProcessed += $batchEntries
            $payloadProcessed += $batchBytes
            $batchesProcessed++

            if ($entriesProcessed -ge $MaxEntriesPerTick -or $payloadProcessed -ge $MaxPayloadBytesPerTick) {
                $stoppedForBudget = $true
                break
            }

            continue
        }

        if ($null -ne $batch.PSObject.Properties['ScanFinishedUtcTicks']) {
            $ctx.ScanFinishedUtcTicks = [long]$batch.ScanFinishedUtcTicks
        }

        $terminalEvent = Get-SapwoodUiEventForWorkerTerminal -ScanState ([byte]$batch.ScanState)
        if ($null -ne $ctx.WorkerSession) {
            Complete-SapwoodUiHostedScan -Window $Window
        }
        elseif (-not [string]::IsNullOrEmpty($terminalEvent)) {
            $null = Invoke-SapwoodUiTransitionScanState `
                -Window $Window `
                -Event $terminalEvent `
                -StatusDetailMessage ([string]$batch.Message)
        }

        break
    }

    if ($workerFinished -and $null -ne $ctx.WorkerSession -and $null -eq $ctx.DrainStash) {
        [int] $stillQueued = 0
        if ($null -ne $ctx.ResultQueue -and $null -ne $ctx.ResultQueue.PSObject.Properties['Collection']) {
            $stillQueued = $ctx.ResultQueue.Collection.Count
        }

        if ($stillQueued -eq 0) {
            Complete-SapwoodUiHostedScan -Window $Window
        }
    }

    Update-SapwoodUiDrainSummary -Window $Window -Counts $latestCounts -ProgressPath $latestProgress
    Update-SapwoodFolderTreeHeaders -Window $Window -UpdatedFolderIndices $folderIndicesUpdated

    if ($issuesAdded -gt 0 -or $null -ne $latestCounts) {
        $null = Update-SapwoodIssuesGrid -Window $Window
    }

    if ($heapChanged) {
        $ctx['LastFilesSignature'] = $null
    }

    if ($heapChanged -or (Test-SapwoodUiLargestFilesTabIsSelected -Window $Window)) {
        $null = Update-SapwoodLargestFilesGrid -Window $Window
    }

    Update-SapwoodFolderDetailsGrid -Window $Window

    [int] $queuedRemaining = 0
    if ($null -ne $ctx.ResultQueue) {
        $queuedRemaining = $ctx.ResultQueue.Collection.Count
    }
    if ($null -ne $ctx.DrainStash) {
        $queuedRemaining++
    }

    return [pscustomobject]@{
        BatchesProcessed      = $batchesProcessed
        EntriesProcessed      = $entriesProcessed
        PayloadBytesProcessed = $payloadProcessed
        StoppedForBudget      = $stoppedForBudget
        QueueRemaining        = $queuedRemaining
        IssuesAdded           = $issuesAdded
    }
}

function Close-SapwoodUiHostedScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [int] $TimeoutMilliseconds = $script:SapwoodUiWorkerCloseWaitMilliseconds
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    Stop-SapwoodUiQueueDrainTimer -Window $Window
    $session = $ctx.WorkerSession
    if ($null -eq $session) {
        return [pscustomobject]@{
            BeginStopIssued = [bool]$ctx.BeginStopIssued
            Disposed        = $true
        }
    }

    if ([byte]$ctx.ScanState -eq $script:SapwoodScanState_Scanning) {
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $Window `
            -Event $script:SapwoodScanStateEvent_CancelRequested
    }

    if ($null -ne $ctx.CancellationSource -and -not $ctx.CancellationSource.IsCancellationRequested) {
        try {
            $ctx.CancellationSource.Cancel()
        }
        catch {
            # Closing: Cancel throws if the source is already disposed, and the close continues either way.
        }
    }

    $finished = $false
    try {
        $finished = $session.Handle.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)
    }
    catch {
        $finished = $true
    }

    if (-not $finished -and -not [bool]$ctx.BeginStopIssued) {
        try {
            $null = $session.PowerShell.BeginStop($null, $null)
        }
        catch {
            # Closing: BeginStop is a nudge, and BeginStopIssued is set below whether or not it landed.
        }

        $ctx.BeginStopIssued = $true
        try {
            $finished = $session.Handle.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)
        }
        catch {
            $finished = $false
        }
    }

    if ($finished) {
        Complete-SapwoodUiHostedScan -Window $Window
    }

    return [pscustomobject]@{
        BeginStopIssued = [bool]$ctx.BeginStopIssued
        Disposed        = ($null -eq (Get-SapwoodWindowUiScanContext -Window $Window).WorkerSession)
    }
}

function Invoke-SapwoodUiHandleScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'RootPathTextBox'
    $validation = Invoke-SapwoodUiHandleScanRootValidation `
        -Window $Window `
        -RootPath ([string]$rootPathTextBox.Text) `
        -TestOverride $TestOverride
    if ($null -eq $validation -or -not $validation.IsValid) {
        return $null
    }

    return Start-SapwoodUiHostedScan `
        -Window $Window `
        -RootPath ([string]$validation.NormalizedPath) `
        -TestOverride $TestOverride
}

# =============================================================================
# Section: export
# =============================================================================

function Test-SapwoodExplorerRevealRequiresParentFallback {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Path
    )

    if ([string]::IsNullOrEmpty($Path)) {
        return $false
    }

    if ($Path.Contains(',')) {
        return $true
    }

    if ($Path.Contains('"')) {
        return $true
    }

    if ($Path -ne $Path.TrimEnd()) {
        return $true
    }

    return $false
}

function Test-SapwoodExplorerPathExceedsMaxPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Path
    )

    return $Path.Length -ge $script:SapwoodExplorerMaxPathLength
}

function New-SapwoodExplorerProcessStartInfo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [bool] $IsFile
    )

    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = 'explorer.exe'
    $psi.UseShellExecute = $false

    if ($IsFile) {
        [void] $psi.ArgumentList.Add('/select,')
        [void] $psi.ArgumentList.Add($Path)
    }
    else {
        [void] $psi.ArgumentList.Add($Path)
    }

    return $psi
}

function Start-ExplorerReveal {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [bool] $IsFile,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return [pscustomobject]@{
            Success          = $false
            ProcessStarted   = $false
            UserNotice       = $null
            ErrorMessage     = 'Path is empty.'
            ProcessStartInfo = $null
            UsedParentFallback = $false
        }
    }

    $launchPath = [string]$Path
    $launchIsFile = [bool]$IsFile
    $userNotice = $null
    $usedParentFallback = $false

    if ($IsFile -and (Test-SapwoodExplorerRevealRequiresParentFallback -Path $Path)) {
        $parentDirectory = [System.IO.Path]::GetDirectoryName($Path)
        if ([string]::IsNullOrEmpty($parentDirectory)) {
            return [pscustomobject]@{
                Success              = $false
                ProcessStarted       = $false
                UserNotice           = $null
                ErrorMessage         = 'Could not determine a containing folder for Explorer fallback.'
                ProcessStartInfo     = $null
                UsedParentFallback   = $false
            }
        }

        $launchPath = $parentDirectory
        $launchIsFile = $false
        $userNotice = $script:SapwoodExplorerRevealFallbackNotice
        $usedParentFallback = $true
    }
    elseif (-not $IsFile -and ($Path -ne $Path.TrimEnd())) {
        $trimmedPath = $Path.TrimEnd()
        $parentDirectory = [System.IO.Path]::GetDirectoryName($trimmedPath.TrimEnd('\'))
        if (-not [string]::IsNullOrEmpty($parentDirectory)) {
            $launchPath = $parentDirectory
            $launchIsFile = $false
            $userNotice = $script:SapwoodExplorerRevealFallbackNotice
            $usedParentFallback = $true
        }
    }

    if (Test-SapwoodExplorerPathExceedsMaxPath -Path $launchPath) {
        return [pscustomobject]@{
            Success              = $false
            ProcessStarted       = $false
            UserNotice           = $null
            ErrorMessage         = $script:SapwoodExplorerPathTooLongMessage
            ProcessStartInfo     = $null
            UsedParentFallback   = $usedParentFallback
        }
    }

    $processStartInfo = New-SapwoodExplorerProcessStartInfo -Path $launchPath -IsFile $launchIsFile

    $skipProcessStart = [bool]$TestOverride['SkipProcessStart']
    $processStarted = $false

    if ($TestOverride.ContainsKey('ProcessStartCallback')) {
        $callback = $TestOverride['ProcessStartCallback']
        if ($null -ne $callback) {
            & $callback $processStartInfo
        }
    }

    if (-not $skipProcessStart) {
        [void] [System.Diagnostics.Process]::Start($processStartInfo)
        $processStarted = $true
    }

    return [pscustomobject]@{
        Success              = $true
        ProcessStarted       = $processStarted
        UserNotice           = $userNotice
        ErrorMessage         = $null
        ProcessStartInfo     = $processStartInfo
        UsedParentFallback   = $usedParentFallback
    }
}

function Test-SapwoodCsvCellNeedsFormulaPrefix {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string] $Value
    )

    if ([string]::IsNullOrEmpty($Value)) {
        return $false
    }

    $first = $Value[0]
    return (
        $first -eq '=' -or
        $first -eq '+' -or
        $first -eq '-' -or
        $first -eq '@' -or
        $first -eq "`t" -or
        $first -eq "`r"
    )
}

function Format-CsvCell {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        $Value
    )

    if ($null -eq $Value) {
        $Value = ''
    }
    else {
        $Value = [string]$Value
    }

    if (Test-SapwoodCsvCellNeedsFormulaPrefix -Value $Value) {
        $Value = "'$Value"
    }

    $needsQuote = $false
    if ($Value.Contains(',') -or $Value.Contains('"') -or $Value.Contains("`r") -or $Value.Contains("`n")) {
        $needsQuote = $true
    }

    if (-not $needsQuote) {
        return $Value
    }

    $escaped = $Value.Replace('"', '""')
    return '"' + $escaped + '"'
}

function Format-SapwoodCsvTimestampFromUtcTicks {
    [CmdletBinding()]
    param(
        [Parameter()]
        [long] $TimestampUtcTicks = 0
    )

    if ($TimestampUtcTicks -le 0) {
        return ''
    }

    try {
        $utc = [DateTime]::new($TimestampUtcTicks, [DateTimeKind]::Utc)
        return $utc.ToLocalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffffffzzz')
    }
    catch {
        return ''
    }
}

function Format-SapwoodScanStateExportLabel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    switch ($ScanState) {
        { $_ -eq $script:SapwoodScanState_Idle } { return 'Idle' }
        { $_ -eq $script:SapwoodScanState_Scanning } { return 'Scanning' }
        { $_ -eq $script:SapwoodScanState_Cancelling } { return 'Cancelling' }
        { $_ -eq $script:SapwoodScanState_Completed } { return 'Completed' }
        { $_ -eq $script:SapwoodScanState_CompletedWithIssues } { return 'CompletedWithIssues' }
        { $_ -eq $script:SapwoodScanState_CancelledPartial } { return 'CancelledPartial' }
        { $_ -eq $script:SapwoodScanState_FailedPartial } { return 'FailedPartial' }
        { $_ -eq $script:SapwoodScanState_FailedBeforeStart } { return 'FailedBeforeStart' }
        default { return "ScanState$ScanState" }
    }
}

function Test-SapwoodScanStateIndicatesPartialResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    return (
        $ScanState -eq $script:SapwoodScanState_Cancelling -or
        $ScanState -eq $script:SapwoodScanState_CancelledPartial -or
        $ScanState -eq $script:SapwoodScanState_FailedPartial
    )
}

function Test-SapwoodScanStateIsTerminalPartialSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    return (
        $ScanState -eq $script:SapwoodScanState_CancelledPartial -or
        $ScanState -eq $script:SapwoodScanState_FailedPartial
    )
}

function Format-SapwoodSummaryTotalLogicalText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $RootSubtreeLogicalBytes,

        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    $display = Format-SapwoodBinarySize -ByteCount $RootSubtreeLogicalBytes
    if (Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState) {
        return ('{0} (provisional)' -f $display)
    }

    if (Test-SapwoodScanStateIsTerminalPartialSummary -ScanState $ScanState) {
        return ('{0} (partial)' -f $display)
    }

    return $display
}

function Format-SapwoodSummaryFilesPerSecondText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long] $FileCount,

        [Parameter(Mandatory)]
        [timespan] $Elapsed,

        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    if ($Elapsed.TotalSeconds -lt 1.0) {
        return '—'
    }

    [long] $rate = [long][math]::Round($FileCount / $Elapsed.TotalSeconds, 0)
    $display = '{0:N0}' -f $rate
    if (Test-SapwoodUiTotalsAreProvisional -ScanState $ScanState) {
        return ('{0} (provisional)' -f $display)
    }

    return $display
}

function Get-SapwoodCsvAccountingPolicyExportText {
    [CmdletBinding()]
    param()

    return (
        'Logical size is filesystem length; allocated values appear only when allocation capability is Available and known per file (unknown values omitted, never inferred from logical size).'
    )
}

function Add-SapwoodCsvExportScanSessionFieldsFromWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot,

        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $Snapshot['ScanIdentity'] = [string]$ctx.ScanIdentity
    if ($null -ne $ctx.ScanStartedUtcTicks) {
        $Snapshot['ScanStartedUtcTicks'] = [long]$ctx.ScanStartedUtcTicks
    }

    if ($null -ne $ctx.ScanFinishedUtcTicks) {
        $Snapshot['ScanFinishedUtcTicks'] = [long]$ctx.ScanFinishedUtcTicks
    }

    if (-not [string]::IsNullOrWhiteSpace([string]$ctx.ScanId)) {
        $Snapshot['ScanId'] = [string]$ctx.ScanId
    }

    return $Snapshot
}

function New-SapwoodCsvExportMetadataCommentLines {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $Metadata = @{}
    )

    $lines = [System.Collections.Generic.List[string]]::new()
    $null = $lines.Add('# Sapwood CSV export')

    $capStatus = $null
    if ($Metadata.ContainsKey('AllocationCapabilityStatus') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['AllocationCapabilityStatus'])) {
        $capStatus = [string]$Metadata['AllocationCapabilityStatus']
    }
    else {
        $capStatus = (Get-AllocationCapability).Status
    }
    $null = $lines.Add(('# AllocationCapability: {0}' -f $capStatus))

    $partial = $null
    if ($Metadata.ContainsKey('IsPartialResults')) {
        $partial = [bool]$Metadata['IsPartialResults']
    }
    elseif ($Metadata.ContainsKey('ScanState')) {
        $partial = Test-SapwoodScanStateIndicatesPartialResults -ScanState ([byte]$Metadata['ScanState'])
    }
    else {
        $partial = $false
    }
    $null = $lines.Add(('# PartialResults: {0}' -f ($(if ($partial) { 'true' } else { 'false' }))))

    if ($Metadata.ContainsKey('IsIssuesSampleTruncated')) {
        $null = $lines.Add(('# IssuesSampleTruncated: {0}' -f ($(if ([bool]$Metadata['IsIssuesSampleTruncated']) { 'true' } else { 'false' }))))
    }

    $null = $lines.Add(('# AccountingPolicy: {0}' -f (Get-SapwoodCsvAccountingPolicyExportText)))

    if ($Metadata.ContainsKey('ScanId') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['ScanId'])) {
        $null = $lines.Add(('# ScanId: {0}' -f [string]$Metadata['ScanId']))
    }

    if ($Metadata.ContainsKey('ScanIdentity') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['ScanIdentity'])) {
        $null = $lines.Add(('# ScanIdentity: {0}' -f [string]$Metadata['ScanIdentity']))
    }

    if ($Metadata.ContainsKey('ScanStartedUtcTicks')) {
        $startedAt = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks ([long]$Metadata['ScanStartedUtcTicks'])
        if (-not [string]::IsNullOrEmpty($startedAt)) {
            $null = $lines.Add(('# ScanStartedUtc: {0}' -f $startedAt))
        }
    }

    if ($Metadata.ContainsKey('ScanFinishedUtcTicks')) {
        $finishedAt = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks ([long]$Metadata['ScanFinishedUtcTicks'])
        if (-not [string]::IsNullOrEmpty($finishedAt)) {
            $null = $lines.Add(('# ScanFinishedUtc: {0}' -f $finishedAt))
        }
    }

    if ($Metadata.ContainsKey('RootPath') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['RootPath'])) {
        $null = $lines.Add(('# RootPath: {0}' -f [string]$Metadata['RootPath']))
    }

    if ($Metadata.ContainsKey('ScanState')) {
        $null = $lines.Add(('# ScanState: {0}' -f (Format-SapwoodScanStateExportLabel -ScanState ([byte]$Metadata['ScanState']))))
    }

    if ($Metadata.ContainsKey('ExportScope') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['ExportScope'])) {
        $null = $lines.Add(('# ExportScope: {0}' -f [string]$Metadata['ExportScope']))
    }

    if ($Metadata.ContainsKey('ExtensionsScopeLabel') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['ExtensionsScopeLabel'])) {
        $null = $lines.Add(('# ExtensionsScope: {0}' -f [string]$Metadata['ExtensionsScopeLabel']))
    }

    if ($Metadata.ContainsKey('FindTerm') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['FindTerm'])) {
        $null = $lines.Add(('# FindTerm: {0}' -f [string]$Metadata['FindTerm']))
    }

    if ($Metadata.ContainsKey('FindResultsCapped')) {
        $null = $lines.Add(('# FindResultsCapped: {0}' -f ($(if ([bool]$Metadata['FindResultsCapped']) { 'true' } else { 'false' }))))
    }

    if ($Metadata.ContainsKey('Keywords') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['Keywords'])) {
        $null = $lines.Add(('# Keywords: {0}' -f [string]$Metadata['Keywords']))
    }

    if ($Metadata.ContainsKey('KeywordsSelected') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['KeywordsSelected'])) {
        $null = $lines.Add(('# KeywordsSelected: {0}' -f [string]$Metadata['KeywordsSelected']))
    }

    if ($Metadata.ContainsKey('KeywordsResultsCapped')) {
        $null = $lines.Add(('# KeywordsResultsCapped: {0}' -f ($(if ([bool]$Metadata['KeywordsResultsCapped']) { 'true' } else { 'false' }))))
    }

    if ($Metadata.ContainsKey('TopFoldersScopeLabel') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['TopFoldersScopeLabel'])) {
        $null = $lines.Add(('# TopFoldersScope: {0}' -f [string]$Metadata['TopFoldersScopeLabel']))
    }

    if ($Metadata.ContainsKey('TopFoldersQualifiedCount')) {
        $null = $lines.Add(('# TopFoldersQualifiedCount: {0}' -f [string]$Metadata['TopFoldersQualifiedCount']))
    }

    if ($Metadata.ContainsKey('TopFoldersShownCount')) {
        $null = $lines.Add(('# TopFoldersShownCount: {0}' -f [string]$Metadata['TopFoldersShownCount']))
    }

    if ($Metadata.ContainsKey('TopFoldersResultsCapped')) {
        $null = $lines.Add(('# TopFoldersResultsCapped: {0}' -f ($(if ([bool]$Metadata['TopFoldersResultsCapped']) { 'true' } else { 'false' }))))
    }

    if ($Metadata.ContainsKey('CompareIncludeUnchanged')) {
        $null = $lines.Add(('# CompareIncludeUnchanged: {0}' -f ($(if ([bool]$Metadata['CompareIncludeUnchanged']) { 'true' } else { 'false' }))))
    }

    if ($Metadata.ContainsKey('SelectedFolderPath') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['SelectedFolderPath'])) {
        $null = $lines.Add(('# SelectedFolderPath: {0}' -f [string]$Metadata['SelectedFolderPath']))
    }

    if ($Metadata.ContainsKey('SubtreeFolderCount')) {
        $null = $lines.Add(('# SubtreeFolderCount: {0}' -f [string]$Metadata['SubtreeFolderCount']))
    }

    if ($Metadata.ContainsKey('ExportTimestampUtcTicks')) {
        $exportedAt = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks ([long]$Metadata['ExportTimestampUtcTicks'])
        if (-not [string]::IsNullOrEmpty($exportedAt)) {
            $null = $lines.Add(('# ExportedAt: {0}' -f $exportedAt))
        }
    }

    return @($lines)
}

function Format-SapwoodCsvRowLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]] $Cells
    )

    $formatted = @($Cells | ForEach-Object {
            if ($null -eq $_) {
                Format-CsvCell -Value ''
            }
            else {
                Format-CsvCell -Value ([string]$_)
            }
        })
    return (($formatted -join ',') + "`r`n")
}

function Write-CsvFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [object[]] $Rows,

        [Parameter()]
        [string[]] $CommentLines = @(),

        [Parameter()]
        [hashtable] $Metadata,

        [Parameter()]
        [object[]] $MetadataRows = @()
    )

    $sb = [System.Text.StringBuilder]::new()
    $commentBlock = @($CommentLines)
    if ($null -ne $Metadata) {
        $commentBlock += New-SapwoodCsvExportMetadataCommentLines -Metadata $Metadata
    }

    foreach ($line in $commentBlock) {
        if ([string]::IsNullOrEmpty($line)) {
            continue
        }

        if (-not $line.StartsWith('#')) {
            $line = '# ' + $line
        }

        [void] $sb.Append($line)
        [void] $sb.Append("`r`n")
    }

    $hasPreamble = ($commentBlock.Count -gt 0)
    $hasBody = ($MetadataRows.Count -gt 0) -or ($Rows.Count -gt 0)
    if ($hasPreamble -and $hasBody) {
        [void] $sb.Append("`r`n")
    }

    foreach ($metaRow in $MetadataRows) {
        [void] $sb.Append((Format-SapwoodCsvRowLine -Cells @($metaRow)))
    }

    if ($MetadataRows.Count -gt 0 -and $Rows.Count -gt 0) {
        [void] $sb.Append("`r`n")
    }

    foreach ($row in $Rows) {
        [void] $sb.Append((Format-SapwoodCsvRowLine -Cells @($row)))
    }

    $encoding = [System.Text.UTF8Encoding]::new($true)
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), $encoding)
}

function Format-SapwoodCsvRootPercentValue {
    [CmdletBinding()]
    param(
        [Parameter()]
        [long] $LogicalBytes = 0,

        [Parameter()]
        [long] $RootLogicalBytes = 0
    )

    if ($RootLogicalBytes -le 0) {
        return '0'
    }

    [double] $percent = (100.0 * $LogicalBytes) / $RootLogicalBytes
    return ('{0:F1}' -f $percent)
}

function Get-SapwoodCsvExportFileModifiedCell {
    [CmdletBinding()]
    param(
        [Parameter()]
        $ModelLists,

        [Parameter()]
        [int] $FileIndex = -1
    )

    if ($FileIndex -lt 0) {
        return ''
    }

    $fileUtcTicks = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileUtcTicks'
    [long] $ticks = 0
    if ($null -ne $fileUtcTicks -and $FileIndex -lt $fileUtcTicks.Count) {
        $ticks = [long]$fileUtcTicks[$FileIndex]
    }

    return Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $ticks
}

function Get-SapwoodCsvExportAllocatedBytesCell {
    [CmdletBinding()]
    param(
        [Parameter()]
        $ModelLists,

        [Parameter()]
        [int] $FileIndex = -1
    )

    if (-not (Get-AllocationCapability).IsAvailable) {
        return ''
    }

    if ($FileIndex -lt 0) {
        return ''
    }

    $allocatedList = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FileAllocatedBytes'
    if ($null -eq $allocatedList -or $FileIndex -ge $allocatedList.Count) {
        return ''
    }

    [long] $raw = [long]$allocatedList[$FileIndex]
    if (-not (Test-SapwoodStoredAllocatedBytesKnown -RawValue $raw)) {
        return ''
    }

    return [string]$raw
}

function Get-SapwoodCsvExportScopeLabel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $ScopeKind,

        [Parameter()]
        [string] $SelectedFolderPath = '',

        [Parameter()]
        [string] $RootPath = ''
    )

    switch ($ScopeKind) {
        'FolderDetails' {
            if ([string]::IsNullOrWhiteSpace($SelectedFolderPath)) {
                return 'CurrentView:FolderDetails'
            }

            return ('CurrentView:FolderDetails;Folder={0}' -f $SelectedFolderPath)
        }
        'LargestFiles' { return 'CurrentView:LargestFiles' }
        'Issues' { return 'CurrentView:Issues' }
        'Extensions' { return 'CurrentView:Extensions' }
        'Find' { return 'CurrentView:Find' }
        'Keywords' { return 'CurrentView:Keywords' }
        'TopFolders' { return 'CurrentView:TopFolders' }
        'Compare' { return 'CurrentView:Compare' }
        'FolderTotals' {
            if ([string]::IsNullOrWhiteSpace($SelectedFolderPath)) {
                return 'FolderTotals'
            }

            return ('FolderTotals;Folder={0}' -f $SelectedFolderPath)
        }
        'SelectedSubtree' {
            if ([string]::IsNullOrWhiteSpace($SelectedFolderPath)) {
                return 'SelectedSubtree'
            }

            return ('SelectedSubtree;Folder={0}' -f $SelectedFolderPath)
        }
        default { return $ScopeKind }
    }
}

function Get-SapwoodCsvExportScopeKindFromWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    if (Test-SapwoodUiHelpAboutTabIsSelected -Window $Window) {
        return 'FolderTotals'
    }

    if (Test-SapwoodUiLargestFilesTabIsSelected -Window $Window) {
        return 'LargestFiles'
    }

    if (Test-SapwoodUiIssuesTabIsSelected -Window $Window) {
        return 'Issues'
    }

    if (Test-SapwoodUiExtensionsTabIsSelected -Window $Window) {
        return 'Extensions'
    }

    if (Test-SapwoodUiFindTabIsSelected -Window $Window) {
        return 'Find'
    }

    if (Test-SapwoodUiKeywordsTabIsSelected -Window $Window) {
        return 'Keywords'
    }

    if (Test-SapwoodUiTopFoldersTabIsSelected -Window $Window) {
        return 'TopFolders'
    }

    return 'FolderDetails'
}

function Test-SapwoodUiHelpAboutTabIsSelected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $tabControl = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'DetailViewsTabControl'
    $selected = $tabControl.SelectedItem
    if ($selected -is [System.Windows.Controls.TabItem]) {
        $header = [string]$selected.Header
        return ($header -like 'Help*')
    }

    return $false
}

function Test-SapwoodUiCsvExportAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return $false
    }

    [byte] $scanState = [byte]$ctx.ScanState
    if ($scanState -eq $script:SapwoodScanState_Idle -or
        $scanState -eq $script:SapwoodScanState_FailedBeforeStart) {
        return $false
    }

    return $true
}

function Get-SapwoodFolderDetailsSelectedFolderIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderDetailsGrid'
    $row = $grid.SelectedItem
    if ($null -eq $row) {
        return -1
    }

    $isFolder = $false
    $folderIndexRaw = $null
    if ($row -is [System.Collections.IDictionary]) {
        if ($row.Contains('IsFolder')) {
            $isFolder = [bool]$row['IsFolder']
        }

        if ($row.Contains('FolderIndex')) {
            $folderIndexRaw = $row['FolderIndex']
        }
    }
    else {
        if ($null -ne $row.PSObject.Properties['IsFolder']) {
            $isFolder = [bool]$row.IsFolder
        }

        if ($null -ne $row.PSObject.Properties['FolderIndex']) {
            $folderIndexRaw = $row.FolderIndex
        }
    }

    if (-not $isFolder -or $null -eq $folderIndexRaw) {
        return -1
    }

    [int] $folderIndex = [int]$folderIndexRaw
    if ($folderIndex -lt 0) {
        return -1
    }

    return $folderIndex
}

function Get-SapwoodExportSubtreeFolderIndex {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return -1
    }

    [int] $detailsFolder = Get-SapwoodFolderDetailsSelectedFolderIndex -Window $Window
    if ($detailsFolder -ge 0) {
        return $detailsFolder
    }

    $tree = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FolderTree'
    $selected = $tree.SelectedItem
    if ($selected -is [System.Windows.Controls.TreeViewItem]) {
        $treeFolder = Get-SapwoodTreeItemFolderIndex -Item $selected
        if ($null -ne $treeFolder) {
            return [int]$treeFolder
        }
    }

    if ($null -ne $ctx.SelectedFolderIndex) {
        return [int]$ctx.SelectedFolderIndex
    }

    return -1
}

function Test-SapwoodUiExportSubtreeAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    if (-not (Test-SapwoodUiCsvExportAvailable -Window $Window)) {
        return $false
    }

    return (Get-SapwoodExportSubtreeFolderIndex -Window $Window) -ge 0
}

function Update-SapwoodExportSubtreeButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $exportButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExportSubtreeButton'
    $exportButton.IsEnabled = Test-SapwoodUiExportSubtreeAvailable -Window $Window
}

function Update-SapwoodExportCsvButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $exportButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'ExportCsvButton'
    $exportButton.IsEnabled = Test-SapwoodUiCsvExportAvailable -Window $Window
}

function Test-SapwoodUiSnapshotSaveAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    return Test-SapwoodUiCsvExportAvailable -Window $Window
}

function Update-SapwoodSaveSnapshotButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $saveSnapshotButton = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'SaveSnapshotButton'
    $saveSnapshotButton.IsEnabled = Test-SapwoodUiSnapshotSaveAvailable -Window $Window
}

function New-SapwoodSnapshotSaveUiCapture {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return $null
    }

    [byte] $scanState = [byte]$ctx.ScanState
    if ($scanState -eq $script:SapwoodScanState_Idle -or
        $scanState -eq $script:SapwoodScanState_FailedBeforeStart) {
        return $null
    }

    $modelLists = Copy-SapwoodCompactModelLists -Source $ctx.UiModelLists
    $model = Get-SapwoodCompactModelFromLists -ModelLists $modelLists

    $rootPath = ''
    try {
        $rootPath = Get-FolderPath -Model $model -Index $script:SapwoodCompactRootFolderIndex
    }
    catch {
        $rootPath = ''
    }

    $rollupBytes = $null
    $rollupCounts = $null
    [bool] $rollupTruncated = $false
    if ($null -ne $ctx.UiExtensionRollupBytes) {
        $rollupBytes = [System.Collections.Generic.Dictionary[string, long]]::new($ctx.UiExtensionRollupBytes)
    }

    if ($null -ne $ctx.UiExtensionRollupCounts) {
        $rollupCounts = [System.Collections.Generic.Dictionary[string, int]]::new($ctx.UiExtensionRollupCounts)
    }

    $rollupTruncated = [bool]$ctx.UiExtensionRollupTruncated

    $capability = Get-AllocationCapability
    $partial = Test-SapwoodScanStateIndicatesPartialResults -ScanState $scanState
    if ($scanState -eq $script:SapwoodScanState_Scanning -or
        $scanState -eq $script:SapwoodScanState_Cancelling) {
        $partial = $true
    }

    return @{
        UiModelLists               = $modelLists
        RootPath                   = $rootPath
        ScanState                  = $scanState
        ScanId                     = [string]$ctx.ScanId
        ScanIdentity               = [string]$ctx.ScanIdentity
        ScanStartedUtcTicks        = $ctx.ScanStartedUtcTicks
        ScanFinishedUtcTicks       = $ctx.ScanFinishedUtcTicks
        SavedUtcTicks                = [DateTime]::UtcNow.Ticks
        AllocationCapabilityStatus = [string]$capability.Status
        IsPartialResults           = $partial
        ExtensionRollupBytes       = $rollupBytes
        ExtensionRollupCounts      = $rollupCounts
        ExtensionRollupTruncated   = $rollupTruncated
    }
}

function New-SapwoodCsvExportUiSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [string] $ForcedScopeKind = '',

        [Parameter()]
        [int] $FolderIndex = -1,

        [Parameter()]
        [switch] $UseExplicitFolderIndex
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.UiModelLists) {
        return $null
    }

    [byte] $scanState = [byte]$ctx.ScanState
    if ($scanState -eq $script:SapwoodScanState_Idle -or
        $scanState -eq $script:SapwoodScanState_FailedBeforeStart) {
        return $null
    }

    $modelLists = Copy-SapwoodCompactModelLists -Source $ctx.UiModelLists
    $model = Get-SapwoodCompactModelFromLists -ModelLists $modelLists

    [int] $selectedFolder = $script:SapwoodCompactRootFolderIndex
    if ($UseExplicitFolderIndex) {
        $selectedFolder = $FolderIndex
    }
    elseif ($null -ne $ctx.SelectedFolderIndex) {
        $selectedFolder = [int]$ctx.SelectedFolderIndex
    }

    $rootPath = ''
    $selectedFolderPath = ''
    try {
        $rootPath = Get-FolderPath -Model $model -Index $script:SapwoodCompactRootFolderIndex
        $selectedFolderPath = Get-FolderPath -Model $model -Index $selectedFolder
    }
    catch {
        $rootPath = ''
        $selectedFolderPath = ''
    }

    $scopeKind = Get-SapwoodCsvExportScopeKindFromWindow -Window $Window
    if (-not [string]::IsNullOrWhiteSpace($ForcedScopeKind)) {
        $scopeKind = $ForcedScopeKind
    }
    $exportScope = Get-SapwoodCsvExportScopeLabel `
        -ScopeKind $scopeKind `
        -SelectedFolderPath $selectedFolderPath `
        -RootPath $rootPath

    $issueSamples = [System.Collections.Generic.List[hashtable]]::new()
    if ($null -ne $ctx.UiIssueSamples) {
        foreach ($sample in $ctx.UiIssueSamples) {
            if ($null -eq $sample) {
                continue
            }

            $null = $issueSamples.Add(@{
                    Category          = [byte]$sample['Category']
                    Operation         = [string]$sample['Operation']
                    Path              = [string]$sample['Path']
                    Message           = [string]$sample['Message']
                    TimestampUtcTicks = [long]$sample['TimestampUtcTicks']
                })
        }
    }

    $heapCopy = @()
    if ($null -ne $ctx.LastHeapSnapshot) {
        $heapCopy = @([int[]]$ctx.LastHeapSnapshot)
    }

    $extensionsScope = ''
    $extensionsAllowLargeAggregate = $false
    $extensionsRollupBytes = $null
    $extensionsRollupCounts = $null
    $extensionsRollupTruncated = $false
    if ($scopeKind -eq 'Extensions') {
        $extensionsScope = Get-SapwoodExtensionsScopeFromWindow -Window $Window
        [int] $extensionsFolderIndex = $selectedFolder
        $extensionsAllowLargeAggregate = (
            [string]$ctx.ExtensionsManualSummarizeScope -eq $extensionsScope -and
            [int]$ctx.ExtensionsManualSummarizeFolderIndex -eq $extensionsFolderIndex)
        if ($null -ne $ctx.UiExtensionRollupBytes) {
            $extensionsRollupBytes = [System.Collections.Generic.Dictionary[string, long]]::new($ctx.UiExtensionRollupBytes)
        }

        if ($null -ne $ctx.UiExtensionRollupCounts) {
            $extensionsRollupCounts = [System.Collections.Generic.Dictionary[string, int]]::new($ctx.UiExtensionRollupCounts)
        }

        $extensionsRollupTruncated = [bool]$ctx.UiExtensionRollupTruncated
    }

    $findTerm = ''
    $findIsCapped = $false
    $findResultRows = [System.Collections.Generic.List[hashtable]]::new()
    if ($scopeKind -eq 'Find') {
        $findTerm = [string]$ctx.FindTerm
        $findIsCapped = [bool]$ctx.FindIsCapped
        $findGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'FindGrid'
        foreach ($row in @($findGrid.ItemsSource)) {
            if ($null -eq $row) {
                continue
            }

            $name = ''
            $kind = ''
            $path = ''
            [long] $logicalBytes = 0
            [long] $activityTicks = 0
            if ($row -is [System.Collections.IDictionary]) {
                if ($row.Contains('Name')) { $name = [string]$row['Name'] }
                if ($row.Contains('Kind')) { $kind = [string]$row['Kind'] }
                if ($row.Contains('Path')) { $path = [string]$row['Path'] }
                if ($row.Contains('LogicalBytes')) { $logicalBytes = [long]$row['LogicalBytes'] }
                if ($row.Contains('ActivityUtcTicks')) { $activityTicks = [long]$row['ActivityUtcTicks'] }
            }
            else {
                if ($null -ne $row.PSObject.Properties['Name']) { $name = [string]$row.Name }
                if ($null -ne $row.PSObject.Properties['Kind']) { $kind = [string]$row.Kind }
                if ($null -ne $row.PSObject.Properties['Path']) { $path = [string]$row.Path }
                if ($null -ne $row.PSObject.Properties['LogicalBytes']) { $logicalBytes = [long]$row.LogicalBytes }
                if ($null -ne $row.PSObject.Properties['ActivityUtcTicks']) { $activityTicks = [long]$row.ActivityUtcTicks }
            }

            $null = $findResultRows.Add(@{
                    Name             = $name
                    Kind             = $kind
                    Path             = $path
                    LogicalBytes     = $logicalBytes
                    ActivityUtcTicks = $activityTicks
                })
        }
    }

    $keywordsList = @()
    $keywordsSelected = ''
    $keywordsIsCapped = $false
    $keywordsSummaryRows = [System.Collections.Generic.List[hashtable]]::new()
    $keywordsFolderRows = [System.Collections.Generic.List[hashtable]]::new()
    $keywordsFileRows = [System.Collections.Generic.List[hashtable]]::new()
    if ($scopeKind -eq 'Keywords') {
        $keywordsList = [string[]]@($ctx.KeywordsList)
        $keywordsSelected = Get-SapwoodKeywordsSelectedKeyword -Window $Window
        $keywordsIsCapped = [bool]$ctx.KeywordsIsCapped
        $keywordsSummaryGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsSummaryGrid'
        foreach ($row in @($keywordsSummaryGrid.ItemsSource)) {
            if ($null -ne $row) {
                $null = $keywordsSummaryRows.Add((Copy-SapwoodKeywordExportRow -Row $row))
            }
        }

        $keywordsFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFoldersGrid'
        foreach ($row in @($keywordsFoldersGrid.ItemsSource)) {
            if ($null -ne $row) {
                $null = $keywordsFolderRows.Add((Copy-SapwoodKeywordExportRow -Row $row))
            }
        }

        $keywordsFilesGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'KeywordsFilesGrid'
        foreach ($row in @($keywordsFilesGrid.ItemsSource)) {
            if ($null -ne $row) {
                $null = $keywordsFileRows.Add((Copy-SapwoodKeywordExportRow -Row $row))
            }
        }
    }

    $topFoldersScope = ''
    $topFoldersQualifiedCount = 0
    $topFoldersShownCount = 0
    $topFoldersIsCapped = $false
    $topFoldersResultRows = [System.Collections.Generic.List[hashtable]]::new()
    if ($scopeKind -eq 'TopFolders') {
        $topFoldersScope = Get-SapwoodTopFoldersScopeFromWindow -Window $Window
        [int] $openFolderIndex = -1
        if ($null -ne $ctx.TopFoldersOpenFolderIndex) {
            $openFolderIndex = [int]$ctx.TopFoldersOpenFolderIndex
        }

        $topFoldersView = Get-SapwoodTopFoldersView `
            -ModelLists $modelLists `
            -Scope $topFoldersScope `
            -ScanState $scanState `
            -OpenFolderIndex $openFolderIndex
        $topFoldersQualifiedCount = [int]$topFoldersView.QualifiedCount
        $topFoldersShownCount = [int]$topFoldersView.ShownCount
        $topFoldersIsCapped = [bool]$topFoldersView.IsCapped

        $topFoldersGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersGrid'
        foreach ($row in @($topFoldersGrid.ItemsSource)) {
            if ($null -eq $row) {
                continue
            }

            $path = ''
            [long] $ownLogicalBytes = 0
            [int] $ownFiles = 0
            [long] $subtreeLogicalBytes = 0
            [int] $subfolders = 0
            [long] $activityTicks = 0
            $status = ''
            if ($row -is [System.Collections.IDictionary]) {
                if ($row.Contains('Path')) { $path = [string]$row['Path'] }
                if ($row.Contains('OwnLogicalBytes')) { $ownLogicalBytes = [long]$row['OwnLogicalBytes'] }
                if ($row.Contains('OwnFiles')) { $ownFiles = [int]$row['OwnFiles'] }
                if ($row.Contains('SubtreeLogicalBytes')) { $subtreeLogicalBytes = [long]$row['SubtreeLogicalBytes'] }
                if ($row.Contains('Subfolders')) { $subfolders = [int]$row['Subfolders'] }
                if ($row.Contains('ActivityUtcTicks')) { $activityTicks = [long]$row['ActivityUtcTicks'] }
                if ($row.Contains('Status')) { $status = [string]$row['Status'] }
            }
            else {
                if ($null -ne $row.PSObject.Properties['Path']) { $path = [string]$row.Path }
                if ($null -ne $row.PSObject.Properties['OwnLogicalBytes']) { $ownLogicalBytes = [long]$row.OwnLogicalBytes }
                if ($null -ne $row.PSObject.Properties['OwnFiles']) { $ownFiles = [int]$row.OwnFiles }
                if ($null -ne $row.PSObject.Properties['SubtreeLogicalBytes']) { $subtreeLogicalBytes = [long]$row.SubtreeLogicalBytes }
                if ($null -ne $row.PSObject.Properties['Subfolders']) { $subfolders = [int]$row.Subfolders }
                if ($null -ne $row.PSObject.Properties['ActivityUtcTicks']) { $activityTicks = [long]$row.ActivityUtcTicks }
                if ($null -ne $row.PSObject.Properties['Status']) { $status = [string]$row.Status }
            }

            $null = $topFoldersResultRows.Add(@{
                    Path                = $path
                    OwnLogicalBytes     = $ownLogicalBytes
                    OwnFiles            = $ownFiles
                    SubtreeLogicalBytes = $subtreeLogicalBytes
                    Subfolders          = $subfolders
                    ActivityUtcTicks    = $activityTicks
                    Status              = $status
                })
        }
    }

    $capability = Get-AllocationCapability
    $partial = Test-SapwoodScanStateIndicatesPartialResults -ScanState $scanState
    if ($scanState -eq $script:SapwoodScanState_Scanning -or
        $scanState -eq $script:SapwoodScanState_Cancelling) {
        $partial = $true
    }

    $snapshot = @{
        ScopeKind                   = $scopeKind
        ExportScope                 = $exportScope
        ScanState                   = $scanState
        ScanId                      = [string]$ctx.ScanId
        RootPath                    = $rootPath
        SelectedFolderIndex         = $selectedFolder
        SelectedFolderPath          = $selectedFolderPath
        ExportTimestampUtcTicks     = [DateTime]::UtcNow.Ticks
        UiModelLists                = $modelLists
        HeapFileIndices             = $heapCopy
        UiIssueSamples              = $issueSamples
        IsIssuesSampleTruncated     = [bool]$ctx.UiIssuesIsTruncated
        AllocationCapabilityStatus  = [string]$capability.Status
        IsPartialResults            = $partial
        ExtensionsScope             = $extensionsScope
        ExtensionsAllowLargeAggregate = $extensionsAllowLargeAggregate
        UiExtensionRollupBytes      = $extensionsRollupBytes
        UiExtensionRollupCounts     = $extensionsRollupCounts
        UiExtensionRollupTruncated  = $extensionsRollupTruncated
        FindTerm                    = $findTerm
        FindIsCapped                = $findIsCapped
        FindResultRows              = $findResultRows
        KeywordsList                = $keywordsList
        KeywordsSelected            = $keywordsSelected
        KeywordsIsCapped            = $keywordsIsCapped
        KeywordsSummaryRows         = $keywordsSummaryRows
        KeywordsFolderRows          = $keywordsFolderRows
        KeywordsFileRows            = $keywordsFileRows
        TopFoldersScope             = $topFoldersScope
        TopFoldersQualifiedCount    = $topFoldersQualifiedCount
        TopFoldersShownCount        = $topFoldersShownCount
        TopFoldersIsCapped          = $topFoldersIsCapped
        TopFoldersResultRows        = $topFoldersResultRows
    }

    return (Add-SapwoodCsvExportScanSessionFieldsFromWindow -Snapshot $snapshot -Window $Window)
}

function Get-SapwoodCsvExportMetadataFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $metadata = @{
        ScanState                  = [byte]$Snapshot['ScanState']
        ExportScope                = [string]$Snapshot['ExportScope']
        AllocationCapabilityStatus = [string]$Snapshot['AllocationCapabilityStatus']
        IsPartialResults           = [bool]$Snapshot['IsPartialResults']
    }

    if ($Snapshot.ContainsKey('ExportTimestampUtcTicks')) {
        $metadata['ExportTimestampUtcTicks'] = [long]$Snapshot['ExportTimestampUtcTicks']
    }

    if (-not [string]::IsNullOrWhiteSpace([string]$Snapshot['ScanId'])) {
        $metadata['ScanId'] = [string]$Snapshot['ScanId']
    }

    if (-not [string]::IsNullOrWhiteSpace([string]$Snapshot['RootPath'])) {
        $metadata['RootPath'] = [string]$Snapshot['RootPath']
    }

    if ([bool]$Snapshot['IsIssuesSampleTruncated']) {
        $metadata['IsIssuesSampleTruncated'] = $true
    }

    if ($Snapshot.ContainsKey('ScanIdentity') -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot['ScanIdentity'])) {
        $metadata['ScanIdentity'] = [string]$Snapshot['ScanIdentity']
    }

    if ($Snapshot.ContainsKey('ScanStartedUtcTicks') -and $null -ne $Snapshot['ScanStartedUtcTicks']) {
        [long] $startTicks = [long]$Snapshot['ScanStartedUtcTicks']
        if ($startTicks -gt 0) {
            $metadata['ScanStartedUtcTicks'] = $startTicks
        }
    }

    if ($Snapshot.ContainsKey('ScanFinishedUtcTicks') -and $null -ne $Snapshot['ScanFinishedUtcTicks']) {
        [long] $finishTicks = [long]$Snapshot['ScanFinishedUtcTicks']
        if ($finishTicks -gt 0) {
            $metadata['ScanFinishedUtcTicks'] = $finishTicks
        }
    }

    if ($Snapshot.ContainsKey('ExtensionsScope') -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot['ExtensionsScope'])) {
        $metadata['ExtensionsScopeLabel'] = Get-SapwoodExtensionScopeLabel -Scope ([string]$Snapshot['ExtensionsScope'])
    }

    if ($Snapshot.ContainsKey('FindTerm') -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot['FindTerm'])) {
        $metadata['FindTerm'] = [string]$Snapshot['FindTerm']
    }

    if ($Snapshot.ContainsKey('FindIsCapped')) {
        $metadata['FindResultsCapped'] = [bool]$Snapshot['FindIsCapped']
    }

    if ([string]$Snapshot['ScopeKind'] -eq 'Keywords') {
        $keywordsList = [string[]]@($Snapshot['KeywordsList'])
        if ($keywordsList.Length -gt 0) {
            $metadata['Keywords'] = ($keywordsList -join $script:SapwoodKeywordsJoinSeparator)
        }

        if ($Snapshot.ContainsKey('KeywordsSelected') -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot['KeywordsSelected'])) {
            $metadata['KeywordsSelected'] = [string]$Snapshot['KeywordsSelected']
        }

        if ($Snapshot.ContainsKey('KeywordsIsCapped')) {
            $metadata['KeywordsResultsCapped'] = [bool]$Snapshot['KeywordsIsCapped']
        }
    }

    if ($Snapshot.ContainsKey('TopFoldersScope') -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot['TopFoldersScope'])) {
        $metadata['TopFoldersScopeLabel'] = Get-SapwoodTopFoldersScopeLabel -Scope ([string]$Snapshot['TopFoldersScope'])
    }

    if ($Snapshot.ContainsKey('TopFoldersQualifiedCount')) {
        $metadata['TopFoldersQualifiedCount'] = [string]$Snapshot['TopFoldersQualifiedCount']
    }

    if ($Snapshot.ContainsKey('TopFoldersShownCount')) {
        $metadata['TopFoldersShownCount'] = [string]$Snapshot['TopFoldersShownCount']
    }

    if ($Snapshot.ContainsKey('TopFoldersIsCapped')) {
        $metadata['TopFoldersResultsCapped'] = [bool]$Snapshot['TopFoldersIsCapped']
    }

    if ($Snapshot.ContainsKey('CompareIncludeUnchanged')) {
        $metadata['CompareIncludeUnchanged'] = [bool]$Snapshot['CompareIncludeUnchanged']
    }

    if ([string]$Snapshot['ScopeKind'] -eq 'SelectedSubtree') {
        if (-not [string]::IsNullOrWhiteSpace([string]$Snapshot['SelectedFolderPath'])) {
            $metadata['SelectedFolderPath'] = [string]$Snapshot['SelectedFolderPath']
        }

        if ($Snapshot.ContainsKey('SubtreeFolderCount')) {
            $metadata['SubtreeFolderCount'] = [string]$Snapshot['SubtreeFolderCount']
        }
    }

    return $metadata
}

function Get-SapwoodCsvExportDataRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $scopeKind = [string]$Snapshot['ScopeKind']
    switch ($scopeKind) {
        'LargestFiles' {
            return ,@(Get-SapwoodCsvExportLargestFilesRowsFromSnapshot -Snapshot $Snapshot)
        }
        'Issues' {
            return ,@(Get-SapwoodCsvExportIssuesRowsFromSnapshot -Snapshot $Snapshot)
        }
        'FolderTotals' {
            return ,@(Get-SapwoodCsvExportFolderTotalsRowsFromSnapshot -Snapshot $Snapshot)
        }
        'Extensions' {
            return ,@(Get-SapwoodCsvExportExtensionsRowsFromSnapshot -Snapshot $Snapshot)
        }
        'Find' {
            return ,@(Get-SapwoodCsvExportFindRowsFromSnapshot -Snapshot $Snapshot)
        }
        'Keywords' {
            return ,@(Get-SapwoodCsvExportKeywordsRowsFromSnapshot -Snapshot $Snapshot)
        }
        'TopFolders' {
            return ,@(Get-SapwoodCsvExportTopFoldersRowsFromSnapshot -Snapshot $Snapshot)
        }
        'Compare' {
            return ,@(Get-SapwoodCsvExportCompareRowsFromSnapshot -Snapshot $Snapshot)
        }
        'SelectedSubtree' {
            return ,@(Get-SapwoodCsvExportSelectedSubtreeRowsFromSnapshot -Snapshot $Snapshot)
        }
        default {
            return ,@(Get-SapwoodCsvExportFolderDetailsRowsFromSnapshot -Snapshot $Snapshot)
        }
    }
}

function Get-SapwoodCsvExportCompareRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add(@(
            'RelativePath', 'Change', 'BaselineLogicalBytes', 'CurrentLogicalBytes', 'DeltaLogicalBytes',
            'BaselineFileCount', 'CurrentFileCount', 'DeltaFileCount'
        ))

    $folderRows = $Snapshot['CompareFolderExportRows']
    if ($null -ne $folderRows) {
        foreach ($gridRow in @($folderRows)) {
            if ($null -eq $gridRow) {
                continue
            }

            $path = ''
            $change = ''
            [long] $baselineBytes = 0
            [long] $currentBytes = 0
            [long] $deltaBytes = 0
            [long] $baselineFiles = 0
            [long] $currentFiles = 0
            [long] $deltaFiles = 0
            if ($gridRow -is [System.Collections.IDictionary]) {
                if ($gridRow.Contains('RelativePath')) { $path = [string]$gridRow['RelativePath'] }
                if ($gridRow.Contains('Change')) { $change = [string]$gridRow['Change'] }
                if ($gridRow.Contains('BaselineSubtreeLogicalBytes')) { $baselineBytes = [long]$gridRow['BaselineSubtreeLogicalBytes'] }
                if ($gridRow.Contains('CurrentSubtreeLogicalBytes')) { $currentBytes = [long]$gridRow['CurrentSubtreeLogicalBytes'] }
                if ($gridRow.Contains('DeltaSubtreeLogicalBytes')) { $deltaBytes = [long]$gridRow['DeltaSubtreeLogicalBytes'] }
                if ($gridRow.Contains('BaselineSubtreeFileCount')) { $baselineFiles = [long]$gridRow['BaselineSubtreeFileCount'] }
                if ($gridRow.Contains('CurrentSubtreeFileCount')) { $currentFiles = [long]$gridRow['CurrentSubtreeFileCount'] }
                if ($gridRow.Contains('DeltaSubtreeFileCount')) { $deltaFiles = [long]$gridRow['DeltaSubtreeFileCount'] }
            }
            else {
                if ($null -ne $gridRow.PSObject.Properties['RelativePath']) { $path = [string]$gridRow.RelativePath }
                if ($null -ne $gridRow.PSObject.Properties['Change']) { $change = [string]$gridRow.Change }
                if ($null -ne $gridRow.PSObject.Properties['BaselineSubtreeLogicalBytes']) { $baselineBytes = [long]$gridRow.BaselineSubtreeLogicalBytes }
                if ($null -ne $gridRow.PSObject.Properties['CurrentSubtreeLogicalBytes']) { $currentBytes = [long]$gridRow.CurrentSubtreeLogicalBytes }
                if ($null -ne $gridRow.PSObject.Properties['DeltaSubtreeLogicalBytes']) { $deltaBytes = [long]$gridRow.DeltaSubtreeLogicalBytes }
                if ($null -ne $gridRow.PSObject.Properties['BaselineSubtreeFileCount']) { $baselineFiles = [long]$gridRow.BaselineSubtreeFileCount }
                if ($null -ne $gridRow.PSObject.Properties['CurrentSubtreeFileCount']) { $currentFiles = [long]$gridRow.CurrentSubtreeFileCount }
                if ($null -ne $gridRow.PSObject.Properties['DeltaSubtreeFileCount']) { $deltaFiles = [long]$gridRow.DeltaSubtreeFileCount }
            }

            $null = $rows.Add(@(
                    $path,
                    $change,
                    [string]$baselineBytes,
                    [string]$currentBytes,
                    [string]$deltaBytes,
                    [string]$baselineFiles,
                    [string]$currentFiles,
                    [string]$deltaFiles
                ))
        }
    }

    $null = $rows.Add(@(''))

    $null = $rows.Add(@(
            'Extension', 'BaselineLogicalBytes', 'CurrentLogicalBytes', 'DeltaLogicalBytes'
        ))

    $extensionRows = $Snapshot['CompareExtensionExportRows']
    if ($null -ne $extensionRows) {
        foreach ($gridRow in @($extensionRows)) {
            if ($null -eq $gridRow) {
                continue
            }

            $extension = ''
            [long] $baselineBytes = 0
            [long] $currentBytes = 0
            [long] $deltaBytes = 0
            if ($gridRow -is [System.Collections.IDictionary]) {
                if ($gridRow.Contains('Extension')) { $extension = [string]$gridRow['Extension'] }
                if ($gridRow.Contains('BaselineExtensionLogicalBytes')) { $baselineBytes = [long]$gridRow['BaselineExtensionLogicalBytes'] }
                if ($gridRow.Contains('CurrentExtensionLogicalBytes')) { $currentBytes = [long]$gridRow['CurrentExtensionLogicalBytes'] }
                if ($gridRow.Contains('DeltaExtensionLogicalBytes')) { $deltaBytes = [long]$gridRow['DeltaExtensionLogicalBytes'] }
            }
            else {
                if ($null -ne $gridRow.PSObject.Properties['Extension']) { $extension = [string]$gridRow.Extension }
                if ($null -ne $gridRow.PSObject.Properties['BaselineExtensionLogicalBytes']) { $baselineBytes = [long]$gridRow.BaselineExtensionLogicalBytes }
                if ($null -ne $gridRow.PSObject.Properties['CurrentExtensionLogicalBytes']) { $currentBytes = [long]$gridRow.CurrentExtensionLogicalBytes }
                if ($null -ne $gridRow.PSObject.Properties['DeltaExtensionLogicalBytes']) { $deltaBytes = [long]$gridRow.DeltaExtensionLogicalBytes }
            }

            $null = $rows.Add(@(
                    $extension,
                    [string]$baselineBytes,
                    [string]$currentBytes,
                    [string]$deltaBytes
                ))
        }
    }

    return @($rows)
}

function Get-SapwoodCsvExportTopFoldersRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @(
        'Path', 'OwnLogicalBytes', 'OwnFiles', 'SubtreeLogicalBytes', 'Subfolders', 'Modified', 'Status'
    )
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $topFoldersRows = $Snapshot['TopFoldersResultRows']
    if ($null -eq $topFoldersRows) {
        return @($rows)
    }

    foreach ($gridRow in @($topFoldersRows)) {
        if ($null -eq $gridRow) {
            continue
        }

        $path = ''
        [long] $ownLogicalBytes = 0
        [int] $ownFiles = 0
        [long] $subtreeLogicalBytes = 0
        [int] $subfolders = 0
        [long] $activityTicks = 0
        $status = ''
        if ($gridRow -is [System.Collections.IDictionary]) {
            if ($gridRow.Contains('Path')) { $path = [string]$gridRow['Path'] }
            if ($gridRow.Contains('OwnLogicalBytes')) { $ownLogicalBytes = [long]$gridRow['OwnLogicalBytes'] }
            if ($gridRow.Contains('OwnFiles')) { $ownFiles = [int]$gridRow['OwnFiles'] }
            if ($gridRow.Contains('SubtreeLogicalBytes')) { $subtreeLogicalBytes = [long]$gridRow['SubtreeLogicalBytes'] }
            if ($gridRow.Contains('Subfolders')) { $subfolders = [int]$gridRow['Subfolders'] }
            if ($gridRow.Contains('ActivityUtcTicks')) { $activityTicks = [long]$gridRow['ActivityUtcTicks'] }
            if ($gridRow.Contains('Status')) { $status = [string]$gridRow['Status'] }
        }

        $modifiedCell = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $activityTicks
        $null = $rows.Add(@(
                $path,
                [string]$ownLogicalBytes,
                [string]$ownFiles,
                [string]$subtreeLogicalBytes,
                [string]$subfolders,
                $modifiedCell,
                $status
            ))
    }

    return @($rows)
}

function Get-SapwoodCsvExportFindRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @('Name', 'Kind', 'Path', 'LogicalBytes', 'Modified')
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $findRows = $Snapshot['FindResultRows']
    if ($null -eq $findRows) {
        return @($rows)
    }

    foreach ($gridRow in @($findRows)) {
        if ($null -eq $gridRow) {
            continue
        }

        $name = ''
        $kind = ''
        $path = ''
        [long] $logicalBytes = 0
        [long] $activityTicks = 0
        if ($gridRow -is [System.Collections.IDictionary]) {
            if ($gridRow.Contains('Name')) { $name = [string]$gridRow['Name'] }
            if ($gridRow.Contains('Kind')) { $kind = [string]$gridRow['Kind'] }
            if ($gridRow.Contains('Path')) { $path = [string]$gridRow['Path'] }
            if ($gridRow.Contains('LogicalBytes')) { $logicalBytes = [long]$gridRow['LogicalBytes'] }
            if ($gridRow.Contains('ActivityUtcTicks')) { $activityTicks = [long]$gridRow['ActivityUtcTicks'] }
        }

        $modifiedCell = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $activityTicks
        $null = $rows.Add(@(
                $name,
                $kind,
                $path,
                [string]$logicalBytes,
                $modifiedCell
            ))
    }

    return @($rows)
}

function Copy-SapwoodKeywordExportRow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Row
    )

    $copy = @{}
    foreach ($key in @('Kind', 'Keyword', 'Name', 'Keywords', 'Path', 'LogicalBytes', 'ActivityUtcTicks', 'FolderHits', 'FileHits', 'OwnHits', 'SubtreeHits')) {
        if ($Row -is [System.Collections.IDictionary]) {
            if ($Row.Contains($key)) {
                $copy[$key] = $Row[$key]
            }
        }
        elseif ($null -ne $Row.PSObject.Properties[$key]) {
            $copy[$key] = $Row.$key
        }
    }

    return $copy
}

function Get-SapwoodCsvExportKeywordsRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @('Kind', 'Name', 'Keywords', 'Path', 'LogicalBytes', 'Modified', 'FolderHits', 'FileHits', 'OwnHits', 'SubtreeHits')
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $readText = {
        param($Row, [string] $Key)
        if ($Row -is [System.Collections.IDictionary]) {
            if ($Row.Contains($Key) -and $null -ne $Row[$Key]) {
                return [string]$Row[$Key]
            }

            return ''
        }

        return ''
    }

    foreach ($gridRow in @($Snapshot['KeywordsSummaryRows'])) {
        if ($null -eq $gridRow) {
            continue
        }

        $null = $rows.Add(@(
                'Keyword',
                (& $readText $gridRow 'Keyword'),
                '',
                '',
                (& $readText $gridRow 'LogicalBytes'),
                '',
                (& $readText $gridRow 'FolderHits'),
                (& $readText $gridRow 'FileHits'),
                '',
                ''
            ))
    }

    foreach ($gridRow in @($Snapshot['KeywordsFolderRows'])) {
        if ($null -eq $gridRow) {
            continue
        }

        [long] $activityTicks = 0
        $ticksText = & $readText $gridRow 'ActivityUtcTicks'
        if (-not [string]::IsNullOrEmpty($ticksText)) {
            $activityTicks = [long]$ticksText
        }

        $null = $rows.Add(@(
                (& $readText $gridRow 'Kind'),
                (& $readText $gridRow 'Name'),
                (& $readText $gridRow 'Keywords'),
                (& $readText $gridRow 'Path'),
                (& $readText $gridRow 'LogicalBytes'),
                (Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $activityTicks),
                '',
                '',
                (& $readText $gridRow 'OwnHits'),
                (& $readText $gridRow 'SubtreeHits')
            ))
    }

    foreach ($gridRow in @($Snapshot['KeywordsFileRows'])) {
        if ($null -eq $gridRow) {
            continue
        }

        [long] $activityTicks = 0
        $ticksText = & $readText $gridRow 'ActivityUtcTicks'
        if (-not [string]::IsNullOrEmpty($ticksText)) {
            $activityTicks = [long]$ticksText
        }

        $null = $rows.Add(@(
                'File',
                (& $readText $gridRow 'Name'),
                (& $readText $gridRow 'Keywords'),
                (& $readText $gridRow 'Path'),
                (& $readText $gridRow 'LogicalBytes'),
                (Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $activityTicks),
                '',
                '',
                '',
                ''
            ))
    }

    return @($rows)
}

function Get-SapwoodCsvExportExtensionsRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @('Extension', 'LogicalBytes', 'Files', 'RootPercent')
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    [string] $scope = $script:SapwoodExtensionScope_WholeScan
    if ($Snapshot.ContainsKey('ExtensionsScope') -and -not [string]::IsNullOrWhiteSpace([string]$Snapshot['ExtensionsScope'])) {
        $scope = [string]$Snapshot['ExtensionsScope']
    }

    [int] $folderIndex = [int]$Snapshot['SelectedFolderIndex']
    [byte] $scanState = [byte]$Snapshot['ScanState']
    [bool] $allowLarge = $false
    if ($Snapshot.ContainsKey('ExtensionsAllowLargeAggregate')) {
        $allowLarge = [bool]$Snapshot['ExtensionsAllowLargeAggregate']
    }

    $rollupBytes = $Snapshot['UiExtensionRollupBytes']
    $rollupCounts = $Snapshot['UiExtensionRollupCounts']
    [bool] $rollupTruncated = $false
    if ($Snapshot.ContainsKey('UiExtensionRollupTruncated')) {
        $rollupTruncated = [bool]$Snapshot['UiExtensionRollupTruncated']
    }

    $view = Get-SapwoodExtensionScopeView `
        -Scope $scope `
        -ModelLists $Snapshot['UiModelLists'] `
        -FolderIndex $folderIndex `
        -RollupBytes $rollupBytes `
        -RollupCounts $rollupCounts `
        -RollupTruncated $rollupTruncated `
        -ScanState $scanState `
        -AllowLargeAggregate:$allowLarge

    [long] $rootLogical = 0
    $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $Snapshot['UiModelLists'] -Name 'FolderSubtreeLogicalBytes'
    if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
        $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
    }

    foreach ($gridRow in @($view.Rows)) {
        if ($null -eq $gridRow) {
            continue
        }

        [long] $logicalBytes = [long]$gridRow.LogicalBytes
        $null = $rows.Add(@(
                [string]$gridRow.Extension,
                [string]$logicalBytes,
                [string]$gridRow.Files,
                (Format-SapwoodCsvRootPercentValue -LogicalBytes $logicalBytes -RootLogicalBytes $rootLogical)
            ))
    }

    return @($rows)
}

function Get-SapwoodCsvExportFolderDetailsRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @(
        'EntryType', 'Path', 'LogicalBytes', 'AllocatedBytes', 'RootPercent', 'Modified',
        'Files', 'Subfolders', 'CompressedSparseCount', 'Flags', 'Status'
    )
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $modelLists = $Snapshot['UiModelLists']
    [int] $selectedFolder = [int]$Snapshot['SelectedFolderIndex']
    $gridRows = Get-SapwoodFolderDetailsGridRows `
        -ModelLists $modelLists `
        -SelectedFolderIndex $selectedFolder

    foreach ($gridRow in $gridRows) {
        $pathTarget = Get-SapwoodPathActionTargetFromFolderDetailsRow `
            -Row $gridRow `
            -ModelLists $modelLists
        $path = ''
        if ($null -ne $pathTarget) {
            $path = [string]$pathTarget.Path
        }

        [long] $logicalBytes = [long]$gridRow.LogicalBytes
        $allocatedCell = ''
        if (-not [bool]$gridRow.IsFolder) {
            $allocatedCell = Get-SapwoodCsvExportAllocatedBytesCell `
                -ModelLists $modelLists `
                -FileIndex ([int]$gridRow.FileIndex)
        }

        [long] $rootLogical = 0
        $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeLogicalBytes'
        if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
            $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
        }

        $modifiedCell = ''
        if (-not [bool]$gridRow.IsFolder) {
            $modifiedCell = Get-SapwoodCsvExportFileModifiedCell `
                -ModelLists $modelLists `
                -FileIndex ([int]$gridRow.FileIndex)
        }

        $entryType = if ([bool]$gridRow.IsFolder) { 'Folder' } else { 'File' }
        $null = $rows.Add(@(
                $entryType,
                $path,
                [string]$logicalBytes,
                $allocatedCell,
                (Format-SapwoodCsvRootPercentValue -LogicalBytes $logicalBytes -RootLogicalBytes $rootLogical),
                $modifiedCell,
                [string]$gridRow.Files,
                [string]$gridRow.Subfolders,
                [string]$gridRow.CompressedSparseCount,
                [string]$gridRow.Flags,
                [string]$gridRow.Status
            ))
    }

    return @($rows)
}

function Get-SapwoodCsvExportLargestFilesRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @('Path', 'LogicalBytes', 'AllocatedBytes', 'RootPercent', 'Modified', 'Flags')
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $modelLists = $Snapshot['UiModelLists']
    $heapIndices = @()
    if ($Snapshot.ContainsKey('HeapFileIndices') -and $null -ne $Snapshot['HeapFileIndices']) {
        $heapIndices = @($Snapshot['HeapFileIndices'])
    }

    if ($heapIndices.Count -eq 0) {
        return @($rows)
    }

    $model = Get-SapwoodCompactModelFromLists -ModelLists $modelLists
    [long] $rootLogical = 0
    $rootBytesList = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeLogicalBytes'
    if ($null -ne $rootBytesList -and $rootBytesList.Count -gt 0) {
        $rootLogical = [long]$rootBytesList[$script:SapwoodCompactRootFolderIndex]
    }

    $fileLogicalBytes = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FileLogicalBytes'
    $fileFlagsBytes = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FileFlagsBytes'
    [int] $cap = $script:SapwoodTopFilesCap
    [int] $limit = [Math]::Min($heapIndices.Count, $cap)

    for ($i = 0; $i -lt $limit; $i++) {
        [int] $fileIndex = [int]$heapIndices[$i]
        if ($null -eq $fileLogicalBytes -or $fileIndex -lt 0 -or $fileIndex -ge $fileLogicalBytes.Count) {
            continue
        }

        [long] $logicalBytes = [long]$fileLogicalBytes[$fileIndex]
        [byte] $flags = 0
        if ($null -ne $fileFlagsBytes -and $fileIndex -lt $fileFlagsBytes.Count) {
            $flags = [byte]$fileFlagsBytes[$fileIndex]
        }

        $path = ''
        try {
            $path = Get-FilePath -Model $model -FileIndex $fileIndex
        }
        catch {
            $path = ''
        }

        $allocatedCell = Get-SapwoodCsvExportAllocatedBytesCell `
            -ModelLists $modelLists `
            -FileIndex $fileIndex

        $modifiedCell = Get-SapwoodCsvExportFileModifiedCell `
            -ModelLists $modelLists `
            -FileIndex $fileIndex

        $null = $rows.Add(@(
                $path,
                [string]$logicalBytes,
                $allocatedCell,
                (Format-SapwoodCsvRootPercentValue -LogicalBytes $logicalBytes -RootLogicalBytes $rootLogical),
                $modifiedCell,
                (Format-SapwoodFileFlagsDisplay -Flags $flags)
            ))
    }

    return @($rows)
}

function Get-SapwoodCsvExportIssuesRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @('Timestamp', 'Category', 'Operation', 'Path', 'Message')
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $samples = $Snapshot['UiIssueSamples']
    if ($null -eq $samples) {
        return @($rows)
    }

    foreach ($sample in $samples) {
        if ($null -eq $sample) {
            continue
        }

        $timestamp = Format-SapwoodCsvTimestampFromUtcTicks `
            -TimestampUtcTicks ([long]$sample['TimestampUtcTicks'])
        $null = $rows.Add(@(
                $timestamp,
                (Get-SapwoodIssueCategoryDisplayName -Category ([byte]$sample['Category'])),
                [string]$sample['Operation'],
                [string]$sample['Path'],
                [string]$sample['Message']
            ))
    }

    return @($rows)
}

function Get-SapwoodCsvExportFolderTotalsRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @(
        'FolderPath', 'SubtreeLogicalBytes', 'SubtreeFileCount', 'SubtreeFolderCount',
        'CompressedSparseCount', 'Status', 'LastActivity',
        'Age0Bytes', 'Age1Bytes', 'Age2Bytes', 'Age3Bytes', 'AgeUnknownBytes'
    )
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $modelLists = $Snapshot['UiModelLists']
    [int] $folderIndex = [int]$Snapshot['SelectedFolderIndex']
    $folderPath = [string]$Snapshot['SelectedFolderPath']

    [long] $logicalBytes = 0
    [int] $fileCount = 0
    [int] $folderCount = 0
    [int] $compressedSparse = 0
    [byte] $status = 0
    [long] $newestUtcTicks = 0
    [long] $ageBytes0 = 0
    [long] $ageBytes1 = 0
    [long] $ageBytes2 = 0
    [long] $ageBytes3 = 0
    [long] $ageBytesUnknown = 0

    $folderSubtreeBytes = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeLogicalBytes'
    $folderSubtreeFileCounts = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeFileCounts'
    $folderSubtreeFolderCounts = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeFolderCounts'
    $folderCompressedSparseCounts = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderCompressedSparseCounts'
    $folderStatusBytes = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderStatusBytes'
    $folderNewestUtcTicks = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeNewestUtcTicks'
    $folderAgeBytes0 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes0'
    $folderAgeBytes1 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes1'
    $folderAgeBytes2 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes2'
    $folderAgeBytes3 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes3'
    $folderAgeBytesUnknown = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytesUnknown'

    if ($null -ne $folderSubtreeBytes -and $folderIndex -ge 0 -and $folderIndex -lt $folderSubtreeBytes.Count) {
        $logicalBytes = [long]$folderSubtreeBytes[$folderIndex]
    }

    if ($null -ne $folderSubtreeFileCounts -and $folderIndex -ge 0 -and $folderIndex -lt $folderSubtreeFileCounts.Count) {
        $fileCount = [int]$folderSubtreeFileCounts[$folderIndex]
    }

    if ($null -ne $folderSubtreeFolderCounts -and $folderIndex -ge 0 -and $folderIndex -lt $folderSubtreeFolderCounts.Count) {
        $folderCount = [int]$folderSubtreeFolderCounts[$folderIndex]
    }

    if ($null -ne $folderCompressedSparseCounts -and $folderIndex -ge 0 -and $folderIndex -lt $folderCompressedSparseCounts.Count) {
        $compressedSparse = [int]$folderCompressedSparseCounts[$folderIndex]
    }

    if ($null -ne $folderStatusBytes -and $folderIndex -ge 0 -and $folderIndex -lt $folderStatusBytes.Count) {
        $status = [byte]$folderStatusBytes[$folderIndex]
    }

    if ($null -ne $folderNewestUtcTicks -and $folderIndex -ge 0 -and $folderIndex -lt $folderNewestUtcTicks.Count) {
        $newestUtcTicks = [long]$folderNewestUtcTicks[$folderIndex]
    }

    if ($null -ne $folderAgeBytes0 -and $folderIndex -ge 0 -and $folderIndex -lt $folderAgeBytes0.Count) {
        $ageBytes0 = [long]$folderAgeBytes0[$folderIndex]
    }

    if ($null -ne $folderAgeBytes1 -and $folderIndex -ge 0 -and $folderIndex -lt $folderAgeBytes1.Count) {
        $ageBytes1 = [long]$folderAgeBytes1[$folderIndex]
    }

    if ($null -ne $folderAgeBytes2 -and $folderIndex -ge 0 -and $folderIndex -lt $folderAgeBytes2.Count) {
        $ageBytes2 = [long]$folderAgeBytes2[$folderIndex]
    }

    if ($null -ne $folderAgeBytes3 -and $folderIndex -ge 0 -and $folderIndex -lt $folderAgeBytes3.Count) {
        $ageBytes3 = [long]$folderAgeBytes3[$folderIndex]
    }

    if ($null -ne $folderAgeBytesUnknown -and $folderIndex -ge 0 -and $folderIndex -lt $folderAgeBytesUnknown.Count) {
        $ageBytesUnknown = [long]$folderAgeBytesUnknown[$folderIndex]
    }

    $lastActivityCell = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $newestUtcTicks

    $null = $rows.Add(@(
            $folderPath,
            [string]$logicalBytes,
            [string]$fileCount,
            [string]$folderCount,
            [string]$compressedSparse,
            (Format-SapwoodFolderStatusDisplay -Status $status),
            $lastActivityCell,
            [string]$ageBytes0,
            [string]$ageBytes1,
            [string]$ageBytes2,
            [string]$ageBytes3,
            [string]$ageBytesUnknown
        ))

    return @($rows)
}

function Get-SapwoodSelectedSubtreeLongCell {
    param(
        $List,
        [int] $Index
    )

    if ($null -eq $List -or $Index -lt 0 -or $Index -ge $List.Count) {
        return [long]0
    }

    return [long]$List[$Index]
}

function Get-SapwoodSelectedSubtreeIntCell {
    param(
        $List,
        [int] $Index
    )

    if ($null -eq $List -or $Index -lt 0 -or $Index -ge $List.Count) {
        return 0
    }

    return [int]$List[$Index]
}

function Get-SapwoodCsvExportSelectedSubtreeRowsFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $header = @(
        'FolderPath', 'SubtreeLogicalBytes', 'SubtreeFileCount', 'SubtreeFolderCount',
        'OwnLogicalBytes', 'OwnFileCount', 'CompressedSparseCount', 'Status', 'LastActivity',
        'Age0Bytes', 'Age1Bytes', 'Age2Bytes', 'Age3Bytes', 'AgeUnknownBytes'
    )
    $rows = [System.Collections.Generic.List[object[]]]::new()
    $null = $rows.Add($header)

    $modelLists = $Snapshot['UiModelLists']
    [int] $rootIndex = [int]$Snapshot['SelectedFolderIndex']
    $rootPath = [string]$Snapshot['SelectedFolderPath']
    $folderNames = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderNames'
    if ($null -eq $folderNames -or $rootIndex -lt 0 -or $rootIndex -ge $folderNames.Count) {
        $Snapshot['SubtreeFolderCount'] = '0'
        return @($rows)
    }

    $subtreeLogical = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeLogicalBytes'
    $subtreeFiles = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeFileCounts'
    $subtreeFolders = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeFolderCounts'
    $ownLogical = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderOwnLogicalBytes'
    $ownFiles = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderOwnFileCounts'
    $compressedSparse = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderCompressedSparseCounts'
    $statusBytes = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderStatusBytes'
    $newestTicks = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeNewestUtcTicks'
    $age0 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes0'
    $age1 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes1'
    $age2 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes2'
    $age3 = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytes3'
    $ageUnknown = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderAgeSubtreeBytesUnknown'

    $pending = [System.Collections.Generic.Stack[object]]::new()
    $pending.Push([pscustomobject]@{
            Index = $rootIndex
            Path  = $rootPath
        })

    [int] $folderCount = 0
    while ($pending.Count -gt 0) {
        $node = $pending.Pop()
        [int] $folderIndex = [int]$node.Index
        [string] $folderPath = [string]$node.Path
        $folderCount++

        [byte] $status = 0
        if ($null -ne $statusBytes -and $folderIndex -ge 0 -and $folderIndex -lt $statusBytes.Count) {
            $status = [byte]$statusBytes[$folderIndex]
        }

        [long] $activityTicks = Get-SapwoodSelectedSubtreeLongCell -List $newestTicks -Index $folderIndex
        $null = $rows.Add(@(
                $folderPath,
                [string](Get-SapwoodSelectedSubtreeLongCell -List $subtreeLogical -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeIntCell -List $subtreeFiles -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeIntCell -List $subtreeFolders -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeLongCell -List $ownLogical -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeIntCell -List $ownFiles -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeIntCell -List $compressedSparse -Index $folderIndex),
                (Format-SapwoodFolderStatusDisplay -Status $status),
                (Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $activityTicks),
                [string](Get-SapwoodSelectedSubtreeLongCell -List $age0 -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeLongCell -List $age1 -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeLongCell -List $age2 -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeLongCell -List $age3 -Index $folderIndex),
                [string](Get-SapwoodSelectedSubtreeLongCell -List $ageUnknown -Index $folderIndex)
            ))

        $childRange = Get-SapwoodChildFolderRange -ModelLists $modelLists -FolderIndex $folderIndex
        [int] $childStart = [int]$childRange[0]
        [int] $childLength = [int]$childRange[1]
        for ([int] $childOffset = $childLength - 1; $childOffset -ge 0; $childOffset--) {
            [int] $childIndex = $childStart + $childOffset
            $segment = ''
            if ($childIndex -lt $folderNames.Count) {
                $segment = [string]$folderNames[$childIndex]
            }

            $childPath = Join-SapwoodReconstructedPathSegment -ParentPath $folderPath -Segment $segment
            $pending.Push([pscustomobject]@{
                    Index = $childIndex
                    Path  = $childPath
                })
        }
    }

    $Snapshot['SubtreeFolderCount'] = [string]$folderCount
    return @($rows)
}

function Export-SapwoodCsvFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [hashtable] $Snapshot
    )

    $rows = Get-SapwoodCsvExportDataRowsFromSnapshot -Snapshot $Snapshot
    $metadata = Get-SapwoodCsvExportMetadataFromSnapshot -Snapshot $Snapshot
    Write-CsvFile -Path $Path -Rows $rows -Metadata $metadata
}

function Invoke-SapwoodUiPromptCsvOverwrite {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('CsvOverwriteConfirmed')) {
        return [bool]$TestOverride['CsvOverwriteConfirmed']
    }

    $message = ('The file already exists:{0}{1}{0}{0}Replace it?' -f [Environment]::NewLine, $Path)
    $result = [System.Windows.MessageBox]::Show(
        $message,
        'Sapwood',
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )

    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Invoke-SapwoodCsvSaveFileDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('ExportCsvPath')) {
        return [string]$TestOverride['ExportCsvPath']
    }

    if ($TestOverride.ContainsKey('SaveFileDialogResultPath')) {
        return [string]$TestOverride['SaveFileDialogResultPath']
    }

    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'CSV files (*.csv)|*.csv|All files (*.*)|*.*'
    $dialog.DefaultExt = 'csv'
    $dialog.FileName = 'SapwoodExport.csv'
    $dialog.OverwritePrompt = $false

    $accepted = $dialog.ShowDialog($Window)
    if ($accepted -ne $true) {
        return $null
    }

    return [string]$dialog.FileName
}

function Invoke-SapwoodUiHandleExportCsv {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodUiCsvExportAvailable -Window $Window)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'No scan results are available to export.'
        }
    }

    $snapshot = New-SapwoodCsvExportUiSnapshot -Window $Window
    if ($null -eq $snapshot) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'Could not capture an export snapshot.'
        }
    }

    if ($TestOverride.ContainsKey('ExportSnapshot')) {
        $snapshot = @{}
        foreach ($entry in $TestOverride['ExportSnapshot'].GetEnumerator()) {
            $snapshot[$entry.Key] = $entry.Value
        }
    }

    $path = Invoke-SapwoodCsvSaveFileDialog -Window $Window -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $true
            Message   = $null
        }
    }

    if (Test-Path -LiteralPath $path) {
        $confirmed = Invoke-SapwoodUiPromptCsvOverwrite -Path $path -TestOverride $TestOverride
        if (-not $confirmed) {
            return [pscustomobject]@{
                Exported  = $false
                Path      = $path
                Cancelled = $true
                Message   = $null
            }
        }
    }

    Export-SapwoodCsvFromSnapshot -Path $path -Snapshot $snapshot

    return [pscustomobject]@{
        Exported  = $true
        Path      = $path
        Cancelled = $false
        Message   = $null
    }
}

function Invoke-SapwoodUiHandleExportSubtree {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodUiExportSubtreeAvailable -Window $Window)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'No selected folder subtree is available to export.'
        }
    }

    [int] $folderIndex = Get-SapwoodExportSubtreeFolderIndex -Window $Window
    $snapshot = New-SapwoodCsvExportUiSnapshot `
        -Window $Window `
        -ForcedScopeKind 'SelectedSubtree' `
        -FolderIndex $folderIndex `
        -UseExplicitFolderIndex
    if ($null -eq $snapshot) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'Could not capture an export snapshot.'
        }
    }

    if ($TestOverride.ContainsKey('ExportSnapshot')) {
        $snapshot = @{}
        foreach ($entry in $TestOverride['ExportSnapshot'].GetEnumerator()) {
            $snapshot[$entry.Key] = $entry.Value
        }
    }

    $path = Invoke-SapwoodCsvSaveFileDialog -Window $Window -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $true
            Message   = $null
        }
    }

    if (Test-Path -LiteralPath $path) {
        $confirmed = Invoke-SapwoodUiPromptCsvOverwrite -Path $path -TestOverride $TestOverride
        if (-not $confirmed) {
            return [pscustomobject]@{
                Exported  = $false
                Path      = $path
                Cancelled = $true
                Message   = $null
            }
        }
    }

    Export-SapwoodCsvFromSnapshot -Path $path -Snapshot $snapshot

    return [pscustomobject]@{
        Exported  = $true
        Path      = $path
        Cancelled = $false
        Message   = $null
    }
}

function Get-SapwoodTreeChildCapHitFolderCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists
    )

    $childCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderChildFolderCounts'
    if ($null -eq $childCounts) {
        return 0
    }

    [int] $cap = $script:SapwoodTreeMaxChildrenPerNode
    [int] $hits = 0
    for ($folderIndex = 0; $folderIndex -lt $childCounts.Count; $folderIndex++) {
        if ([int]$childCounts[$folderIndex] -gt $cap) {
            $hits++
        }
    }

    return $hits
}

function Get-SapwoodDiagnosticsScanResultsLines {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $RuntimeOverride = @{}
    )

    $scanState = $script:SapwoodScanState_Idle
    $scanStartedUtcTicks = $null
    $scanFinishedUtcTicks = $null
    $modelLists = $null
    $extensionTruncated = $false
    $findHasRun = $false
    $findIsCapped = $false
    $topFoldersScope = $script:SapwoodTopFoldersScope_LargestOwnSize
    $topFoldersOpenFolderIndex = -1

    if ($null -ne $Window) {
        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        $scanState = [byte]$ctx.ScanState
        $scanStartedUtcTicks = $ctx.ScanStartedUtcTicks
        $scanFinishedUtcTicks = $ctx.ScanFinishedUtcTicks
        $modelLists = $ctx.UiModelLists
        $extensionTruncated = [bool]$ctx.UiExtensionRollupTruncated
        $findHasRun = [bool]$ctx.FindHasRun
        $findIsCapped = [bool]$ctx.FindIsCapped
        $topFoldersScope = [string]$ctx.TopFoldersScope
        $topFoldersOpenFolderIndex = [int]$ctx.TopFoldersOpenFolderIndex
    }

    if ($RuntimeOverride.ContainsKey('ScanState')) {
        $scanState = [byte]$RuntimeOverride['ScanState']
    }
    if ($RuntimeOverride.ContainsKey('ScanStartedUtcTicks')) {
        $scanStartedUtcTicks = $RuntimeOverride['ScanStartedUtcTicks']
    }
    if ($RuntimeOverride.ContainsKey('ScanFinishedUtcTicks')) {
        $scanFinishedUtcTicks = $RuntimeOverride['ScanFinishedUtcTicks']
    }
    if ($RuntimeOverride.ContainsKey('UiModelLists')) {
        $modelLists = $RuntimeOverride['UiModelLists']
    }
    if ($RuntimeOverride.ContainsKey('UiExtensionRollupTruncated')) {
        $extensionTruncated = [bool]$RuntimeOverride['UiExtensionRollupTruncated']
    }
    if ($RuntimeOverride.ContainsKey('FindHasRun')) {
        $findHasRun = [bool]$RuntimeOverride['FindHasRun']
    }
    if ($RuntimeOverride.ContainsKey('FindIsCapped')) {
        $findIsCapped = [bool]$RuntimeOverride['FindIsCapped']
    }
    if ($RuntimeOverride.ContainsKey('TopFoldersScope')) {
        $topFoldersScope = [string]$RuntimeOverride['TopFoldersScope']
    }
    if ($RuntimeOverride.ContainsKey('TopFoldersOpenFolderIndex')) {
        $topFoldersOpenFolderIndex = [int]$RuntimeOverride['TopFoldersOpenFolderIndex']
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    $null = $lines.Add('Scan results snapshot (root totals; no paths)')

    if ($null -ne $scanStartedUtcTicks) {
        $null = $lines.Add(('Scan started (UTC): {0}' -f (Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks ([long]$scanStartedUtcTicks))))
    }
    else {
        $null = $lines.Add('Scan started (UTC):')
    }

    if ($null -ne $scanFinishedUtcTicks) {
        $null = $lines.Add(('Scan finished (UTC): {0}' -f (Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks ([long]$scanFinishedUtcTicks))))
    }
    else {
        $null = $lines.Add('Scan finished (UTC):')
    }

    [long] $rateFileCount = 0
    $hasRateFileCount = $false
    if ($null -ne $modelLists) {
        $subtreeFileCounts = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeFileCounts'
        if ($null -ne $subtreeFileCounts -and $subtreeFileCounts.Count -gt $script:SapwoodCompactRootFolderIndex) {
            $rateFileCount = [long]$subtreeFileCounts[$script:SapwoodCompactRootFolderIndex]
            $hasRateFileCount = $true
        }
    }

    if ($null -ne $scanStartedUtcTicks -and $hasRateFileCount) {
        [datetime] $elapsedEndUtc = [datetime]::UtcNow
        if ($null -ne $scanFinishedUtcTicks) {
            $elapsedEndUtc = [datetime]::new([long]$scanFinishedUtcTicks, 'Utc')
        }

        [timespan] $elapsed = $elapsedEndUtc - [datetime]::new([long]$scanStartedUtcTicks, 'Utc')
        $null = $lines.Add(('Files per second: {0}' -f (Format-SapwoodSummaryFilesPerSecondText `
                -FileCount $rateFileCount `
                -Elapsed $elapsed `
                -ScanState $scanState)))
    }
    else {
        $null = $lines.Add('Files per second: —')
    }

    $null = $lines.Add(('Extension rollup truncated: {0}' -f $extensionTruncated))

    if ($null -ne $modelLists) {
        [int] $rootIndex = $script:SapwoodCompactRootFolderIndex
        [long] $newestTicks = 0
        $newestList = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name 'FolderSubtreeNewestUtcTicks'
        if ($null -ne $newestList -and $rootIndex -lt $newestList.Count) {
            $newestTicks = [long]$newestList[$rootIndex]
        }

        if ($newestTicks -le 0) {
            $null = $lines.Add('Root last activity (local):')
        }
        else {
            $null = $lines.Add(('Root last activity (local): {0}' -f (Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $newestTicks)))
        }

        $null = $lines.Add('Root subtree age bucket totals')
        for ($bucketIndex = 0; $bucketIndex -lt $script:SapwoodFolderTreeAgeBucketLabels.Count; $bucketIndex++) {
            [string] $label = [string]$script:SapwoodFolderTreeAgeBucketLabels[$bucketIndex]
            [string] $listName = [string]$script:SapwoodFolderTreeAgeBucketListNames[$bucketIndex]
            [long] $bucketBytes = 0
            $ageList = Get-SapwoodUiOwnedList -ModelLists $modelLists -Name $listName
            if ($null -ne $ageList -and $rootIndex -lt $ageList.Count) {
                $bucketBytes = [long]$ageList[$rootIndex]
            }

            $null = $lines.Add(('{0}: {1}' -f $label, (Format-SapwoodBinarySize -ByteCount $bucketBytes)))
        }

        [int] $treeCapHits = Get-SapwoodTreeChildCapHitFolderCount -ModelLists $modelLists
        $null = $lines.Add(('Tree child cap ({0} per node): {1} folders exceed cap' -f $script:SapwoodTreeMaxChildrenPerNode, $treeCapHits))
    }
    else {
        $null = $lines.Add('Root last activity (local):')
        $null = $lines.Add('Root subtree age bucket totals')
        $null = $lines.Add('Tree child cap: no scan model loaded')
    }

    [bool] $topFoldersIsCapped = $false
    if ($RuntimeOverride.ContainsKey('TopFoldersIsCapped')) {
        $topFoldersIsCapped = [bool]$RuntimeOverride['TopFoldersIsCapped']
    }
    elseif ($null -ne $modelLists) {
        $topFoldersView = Get-SapwoodTopFoldersView `
            -ModelLists $modelLists `
            -Scope $topFoldersScope `
            -ScanState $scanState `
            -OpenFolderIndex $topFoldersOpenFolderIndex
        $topFoldersIsCapped = [bool]$topFoldersView.IsCapped
    }

    $null = $lines.Add(('Find results capped: {0}' -f ($(if ($findHasRun -and $findIsCapped) { 'True' } else { 'False' }))))
    $null = $lines.Add(('Top Folders results capped: {0}' -f $topFoldersIsCapped))

    return @($lines)
}

function Get-SapwoodEnvironmentPreflightDiagnosticsLines {
    [CmdletBinding()]
    param()

    $requiredPsVersion = [version]'7.4'
    $psVersion = [version]$PSVersionTable.PSVersion
    $languageMode = [string]$ExecutionContext.SessionState.LanguageMode
    $apartmentState = [Threading.Thread]::CurrentThread.GetApartmentState()

    $wpfStatus = 'loaded'
    foreach ($assemblyName in $script:SapwoodPreflightWpfAssemblies) {
        try {
            $null = [System.Reflection.Assembly]::Load($assemblyName)
        }
        catch {
            $wpfStatus = "missing or unloadable ($assemblyName)"
            break
        }
    }

    $longPathNote = $script:SapwoodLongPathPolicyHint
    if ([string]::IsNullOrWhiteSpace($longPathNote)) {
        $longPathNote = Get-SapwoodLongPathPolicyHint
    }

    $preflightMet = ($psVersion -ge $requiredPsVersion) -and ($languageMode -eq 'FullLanguage')
    if ($apartmentState -ne [Threading.ApartmentState]::STA) {
        $preflightMet = $false
    }
    if ($wpfStatus -ne 'loaded') {
        $preflightMet = $false
    }

    return @(
        'Environment / preflight'
        ('PowerShell version: {0}' -f $psVersion)
        ('Required PowerShell version: {0} or later' -f $requiredPsVersion)
        ('Language mode: {0}' -f $languageMode)
        ('UI thread apartment state: {0}' -f $apartmentState)
        ('WPF assemblies: {0}' -f $wpfStatus)
        ('Preflight requirements met at dump time: {0}' -f $preflightMet)
        ('Long-path policy hint: {0}' -f $longPathNote)
        ('Release-tested PowerShell: {0}' -f $script:SapwoodTestedPowerShellVersion)
        ('Release-tested operating system: {0}' -f $script:SapwoodTestedOperatingSystem)
    )
}

function Get-SapwoodScanResultQueueDiagnosticsLines {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Queue
    )

    if ($null -eq $Queue) {
        return @(
            'Scan result queue'
            'Queue active: False'
        )
    }

    [int] $collectionCount = $Queue.Collection.Count
    [long] $queuedEntries = $Queue.QueuedEntryCount
    [long] $queuedPayloadBytes = $Queue.QueuedPayloadBytes
    [System.Threading.Monitor]::Enter($Queue.SyncRoot)
    try {
        $collectionCount = $Queue.Collection.Count
        $queuedEntries = $Queue.QueuedEntryCount
        $queuedPayloadBytes = $Queue.QueuedPayloadBytes
    }
    finally {
        [System.Threading.Monitor]::Exit($Queue.SyncRoot)
    }

    return @(
        'Scan result queue'
        'Queue active: True'
        ('Bounded capacity: {0}' -f $Queue.BoundedCapacity)
        ('Collection count: {0}' -f $collectionCount)
        ('Queued entry count (reserved): {0}' -f $queuedEntries)
        ('Queued payload bytes (reserved): {0}' -f $queuedPayloadBytes)
        ('Max queued entries: {0}' -f $Queue.MaxQueuedEntries)
        ('Max queued payload bytes: {0}' -f $Queue.MaxQueuedPayloadBytes)
    )
}

function Get-SapwoodMemoryDiagnosticsLines {
    [CmdletBinding()]
    param()

    $process = [System.Diagnostics.Process]::GetCurrentProcess()
    $lines = [System.Collections.Generic.List[string]]::new()
    $null = $lines.Add('Memory')
    $null = $lines.Add(('Process working set: {0}' -f (Format-SapwoodBinarySize -ByteCount ([long]$process.WorkingSet64))))
    $null = $lines.Add(('Process private bytes: {0}' -f (Format-SapwoodBinarySize -ByteCount ([long]$process.PrivateMemorySize64))))
    $null = $lines.Add(('Configured MaxWorkingSetMiB: {0}' -f $MaxWorkingSetMiB))
    $null = $lines.Add(('Configured MaxFileRecords: {0}' -f $MaxFileRecords))

    if ($null -ne $script:SapwoodActiveWorkerState -and $null -ne $script:SapwoodActiveWorkerState.Guard) {
        $guard = $script:SapwoodActiveWorkerState.Guard
        $null = $lines.Add(('Active worker memory guard tripped: {0}' -f $guard.Tripped))
        $null = $lines.Add(('Active worker memory guard max working set bytes: {0}' -f $guard.MaxWorkingSetBytes))
        $null = $lines.Add(('Active worker memory guard max file records: {0}' -f $guard.MaxFileRecords))
    }

    return @($lines)
}

function Get-SapwoodUiRuntimeDiagnosticsSnapshot {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $RuntimeOverride = @{}
    )

    $scanState = $script:SapwoodScanState_Idle
    $workerActive = $false
    $scanId = $null
    $scanIdentity = ''
    $resultQueue = $null
    $issueSampleCount = 0
    $issueTotalCount = 0

    if ($null -ne $Window) {
        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        $scanState = [byte]$ctx.ScanState
        $workerActive = [bool]$ctx.WorkerActive
        $scanId = $ctx.ScanId
        $scanIdentity = [string]$ctx.ScanIdentity
        $resultQueue = $ctx.ResultQueue
        if ($null -ne $ctx.UiIssueSamples) {
            $issueSampleCount = $ctx.UiIssueSamples.Count
        }
        $issueTotalCount = [int]$ctx.UiIssueTotalCount
    }

    if ($RuntimeOverride.ContainsKey('ScanState')) {
        $scanState = [byte]$RuntimeOverride['ScanState']
    }
    if ($RuntimeOverride.ContainsKey('WorkerActive')) {
        $workerActive = [bool]$RuntimeOverride['WorkerActive']
    }
    if ($RuntimeOverride.ContainsKey('ScanId')) {
        $scanId = $RuntimeOverride['ScanId']
    }
    if ($RuntimeOverride.ContainsKey('ScanIdentity')) {
        $scanIdentity = [string]$RuntimeOverride['ScanIdentity']
    }
    if ($RuntimeOverride.ContainsKey('ResultQueue')) {
        $resultQueue = $RuntimeOverride['ResultQueue']
    }
    if ($RuntimeOverride.ContainsKey('IssueSampleCount')) {
        $issueSampleCount = [int]$RuntimeOverride['IssueSampleCount']
    }
    if ($RuntimeOverride.ContainsKey('IssueTotalCount')) {
        $issueTotalCount = [int]$RuntimeOverride['IssueTotalCount']
    }

    return [pscustomobject]@{
        ScanState         = $scanState
        WorkerActive      = $workerActive
        ScanId            = $scanId
        ScanIdentity      = $scanIdentity
        ResultQueue       = $resultQueue
        IssueSampleCount  = $issueSampleCount
        IssueTotalCount   = $issueTotalCount
    }
}

function New-SapwoodDiagnosticsDumpText {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $RuntimeOverride = @{}
    )

    $runtime = Get-SapwoodUiRuntimeDiagnosticsSnapshot -Window $Window -RuntimeOverride $RuntimeOverride
    $capability = Get-AllocationCapability
    $nl = [Environment]::NewLine
    $sections = [System.Collections.Generic.List[string]]::new()

    $null = $sections.Add('Sapwood diagnostics dump')
    $null = $sections.Add(('Generated (local): {0}' -f ([DateTime]::Now.ToString('yyyy-MM-ddTHH:mm:ss.fffffffzzz'))))
    $null = $sections.Add('')
    $null = $sections.Add(((Get-SapwoodEnvironmentPreflightDiagnosticsLines) -join $nl))
    $null = $sections.Add('')
    $null = $sections.Add('Allocation capability')
    $null = $sections.Add(('Allocation capability status: {0}' -f $capability.Status))
    $null = $sections.Add(('Allocation capability available: {0}' -f $capability.IsAvailable))
    $null = $sections.Add('')
    $null = $sections.Add('UI scan runtime')
    $null = $sections.Add(('Scan state: {0}' -f (Format-SapwoodScanStateExportLabel -ScanState $runtime.ScanState)))
    $null = $sections.Add(('Worker active: {0}' -f $runtime.WorkerActive))
    if ($null -ne $runtime.ScanId) {
        $null = $sections.Add(('Scan ID: {0}' -f $runtime.ScanId))
    }
    if (-not [string]::IsNullOrWhiteSpace([string]$runtime.ScanIdentity)) {
        $null = $sections.Add(('Scan identity: {0}' -f [string]$runtime.ScanIdentity))
    }
    $null = $sections.Add(('UI issue sample count: {0}' -f $runtime.IssueSampleCount))
    $null = $sections.Add(('UI issue total count: {0}' -f $runtime.IssueTotalCount))
    $null = $sections.Add('Scanned paths are omitted from this dump; use Export CSV for path-level output.')
    $null = $sections.Add('')
    $null = $sections.Add(((Get-SapwoodDiagnosticsScanResultsLines -Window $Window -RuntimeOverride $RuntimeOverride) -join $nl))
    $null = $sections.Add('')
    $null = $sections.Add(((Get-SapwoodScanResultQueueDiagnosticsLines -Queue $runtime.ResultQueue) -join $nl))
    $null = $sections.Add('')
    $null = $sections.Add(((Get-SapwoodMemoryDiagnosticsLines) -join $nl))

    return ($sections -join $nl)
}

function Write-SapwoodDiagnosticsDumpToPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter()]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $RuntimeOverride = @{}
    )

    $text = New-SapwoodDiagnosticsDumpText -Window $Window -RuntimeOverride $RuntimeOverride
    $encoding = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($Path, $text, $encoding)
}

function Invoke-SapwoodDiagnosticsSaveFileDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('DiagnosticsDumpPath')) {
        return [string]$TestOverride['DiagnosticsDumpPath']
    }

    if ($TestOverride.ContainsKey('SaveFileDialogResultPath')) {
        return [string]$TestOverride['SaveFileDialogResultPath']
    }

    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'Text files (*.txt)|*.txt|All files (*.*)|*.*'
    $dialog.DefaultExt = 'txt'
    $dialog.FileName = 'SapwoodDiagnostics.txt'
    $dialog.OverwritePrompt = $false

    $accepted = $dialog.ShowDialog($Window)
    if ($accepted -ne $true) {
        return $null
    }

    return [string]$dialog.FileName
}

function Invoke-SapwoodUiHandleSaveDiagnosticsDump {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $path = Invoke-SapwoodDiagnosticsSaveFileDialog -Window $Window -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $true
            Message   = $null
        }
    }

    if (Test-Path -LiteralPath $path) {
        $confirmed = $false
        if ($TestOverride.ContainsKey('DiagnosticsOverwriteConfirmed')) {
            $confirmed = [bool]$TestOverride['DiagnosticsOverwriteConfirmed']
        }
        else {
            $message = ('The file already exists:{0}{1}{0}{0}Replace it?' -f [Environment]::NewLine, $path)
            $result = [System.Windows.MessageBox]::Show(
                $message,
                'Sapwood',
                [System.Windows.MessageBoxButton]::YesNo,
                [System.Windows.MessageBoxImage]::Question
            )
            $confirmed = $result -eq [System.Windows.MessageBoxResult]::Yes
        }

        if (-not $confirmed) {
            return [pscustomobject]@{
                Exported  = $false
                Path      = $path
                Cancelled = $true
                Message   = $null
            }
        }
    }

    Write-SapwoodDiagnosticsDumpToPath -Path $path -Window $Window
    return [pscustomobject]@{
        Exported  = $true
        Path      = $path
        Cancelled = $false
        Message   = $null
    }
}

function Invoke-SapwoodSnapshotSaveFileDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [string] $RootPath = '',

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($TestOverride.ContainsKey('SnapshotSavePath')) {
        return [string]$TestOverride['SnapshotSavePath']
    }

    if ($TestOverride.ContainsKey('SaveFileDialogResultPath')) {
        return [string]$TestOverride['SaveFileDialogResultPath']
    }

    $dialog = [Microsoft.Win32.SaveFileDialog]::new()
    $dialog.Filter = 'Sapwood snapshots (*.fsnap)|*.fsnap|All files (*.*)|*.*'
    $dialog.DefaultExt = 'fsnap'
    $dialog.FileName = Get-SapwoodSuggestedSnapshotFileName -RootPath $RootPath
    $dialog.OverwritePrompt = $false

    $accepted = $dialog.ShowDialog($Window)
    if ($accepted -ne $true) {
        return $null
    }

    return [string]$dialog.FileName
}

function Invoke-SapwoodUiHandleSaveSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodUiSnapshotSaveAvailable -Window $Window)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'No scan results are available to save as a snapshot.'
        }
    }

    $capture = New-SapwoodSnapshotSaveUiCapture -Window $Window
    if ($TestOverride.ContainsKey('SnapshotCapture')) {
        $capture = @{}
        foreach ($entry in $TestOverride['SnapshotCapture'].GetEnumerator()) {
            $capture[$entry.Key] = $entry.Value
        }
    }

    if ($null -eq $capture) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'Could not capture a snapshot of the current scan.'
        }
    }

    $path = Invoke-SapwoodSnapshotSaveFileDialog `
        -Window $Window `
        -RootPath ([string]$capture['RootPath']) `
        -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $true
            Message   = $null
        }
    }

    if (Test-Path -LiteralPath $path) {
        $confirmed = Invoke-SapwoodUiPromptCsvOverwrite -Path $path -TestOverride $TestOverride
        if (-not $confirmed) {
            return [pscustomobject]@{
                Exported  = $false
                Path      = $path
                Cancelled = $true
                Message   = $null
            }
        }
    }

    Write-SapwoodSnapshotFile -Path $path -Model $capture['UiModelLists'] -ExtensionRollup @{
        Bytes     = $capture['ExtensionRollupBytes']
        Counts    = $capture['ExtensionRollupCounts']
        Truncated = [bool]$capture['ExtensionRollupTruncated']
    } -Metadata @{
        ScanId                     = [string]$capture['ScanId']
        RootPath                   = [string]$capture['RootPath']
        ScanState                  = [byte]$capture['ScanState']
        PartialResults             = [bool]$capture['IsPartialResults']
        ScanStartedUtcTicks        = $capture['ScanStartedUtcTicks']
        ScanFinishedUtcTicks       = $capture['ScanFinishedUtcTicks']
        SavedUtcTicks              = [long]$capture['SavedUtcTicks']
        ScanIdentity               = [string]$capture['ScanIdentity']
        AllocationCapabilityStatus = [string]$capture['AllocationCapabilityStatus']
        ExtensionTruncated         = [bool]$capture['ExtensionRollupTruncated']
    }

    return [pscustomobject]@{
        Exported  = $true
        Path      = $path
        Cancelled = $false
        Message   = $null
    }
}

function Format-SapwoodSnapshotCell {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        $Value
    )

    if ($null -eq $Value) {
        $Value = ''
    }
    else {
        $Value = [string]$Value
    }

    $needsQuote = (
        $Value.Contains(',') -or
        $Value.Contains('"') -or
        $Value.Contains("`r") -or
        $Value.Contains("`n")
    )
    if (-not $needsQuote) {
        return $Value
    }

    return '"' + $Value.Replace('"', '""') + '"'
}

function Format-SapwoodSnapshotRowLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object[]] $Cells
    )

    $formatted = [string[]]::new($Cells.Count)
    for ($i = 0; $i -lt $Cells.Count; $i++) {
        $formatted[$i] = Format-SapwoodSnapshotCell -Value $Cells[$i]
    }

    return (($formatted -join ',') + "`r`n")
}

function Format-SapwoodSnapshotInvariantInteger {
    [CmdletBinding()]
    param(
        [Parameter()]
        $Value
    )

    if ($null -eq $Value) {
        return '0'
    }

    return ([long]$Value).ToString([System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-SapwoodSnapshotListCount {
    param(
        $List
    )

    if ($null -eq $List) {
        return 0
    }

    return [int]$List.Count
}

function Get-SapwoodSnapshotListItem {
    param(
        $List,
        [int] $Index
    )

    if ($null -eq $List -or $Index -lt 0 -or $Index -ge $List.Count) {
        return $null
    }

    return $List[$Index]
}

function Get-SapwoodSnapshotRelativePaths {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists
    )

    $names = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderNames'
    $parents = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderParentIndices'
    [int] $count = Get-SapwoodSnapshotListCount -List $names
    $paths = [string[]]::new($count)
    if ($count -le 0) {
        return ,$paths
    }

    $paths[0] = '.'
    for ([int] $index = 1; $index -lt $count; $index++) {
        $name = [string](Get-SapwoodSnapshotListItem -List $names -Index $index)
        [int] $parentIndex = -1
        $parentRaw = Get-SapwoodSnapshotListItem -List $parents -Index $index
        if ($null -ne $parentRaw) {
            $parentIndex = [int]$parentRaw
        }

        if ($parentIndex -ge 0 -and $parentIndex -lt $index) {
            $parentPath = $paths[$parentIndex]
            if ($parentPath -eq '.') {
                $paths[$index] = $name
            }
            else {
                $paths[$index] = $parentPath + '\' + $name
            }
        }
        else {
            $paths[$index] = $name
        }
    }

    return ,$paths
}

function Resolve-SapwoodSnapshotExtensionRollup {
    [CmdletBinding()]
    param(
        $ExtensionRollup
    )

    $bytes = $null
    $counts = $null
    $truncated = $false

    if ($null -ne $ExtensionRollup -and $ExtensionRollup -is [System.Collections.IDictionary]) {
        if ($ExtensionRollup.Contains('ExtensionRollupBytes')) {
            $bytes = $ExtensionRollup['ExtensionRollupBytes']
        }
        elseif ($ExtensionRollup.Contains('Bytes')) {
            $bytes = $ExtensionRollup['Bytes']
        }

        if ($ExtensionRollup.Contains('ExtensionRollupCounts')) {
            $counts = $ExtensionRollup['ExtensionRollupCounts']
        }
        elseif ($ExtensionRollup.Contains('Counts')) {
            $counts = $ExtensionRollup['Counts']
        }

        if ($ExtensionRollup.Contains('ExtensionRollupTruncated')) {
            $truncated = [bool]$ExtensionRollup['ExtensionRollupTruncated']
        }
        elseif ($ExtensionRollup.Contains('Truncated')) {
            $truncated = [bool]$ExtensionRollup['Truncated']
        }
    }
    elseif ($null -ne $ExtensionRollup) {
        $bytesProperty = $ExtensionRollup.PSObject.Properties['ExtensionRollupBytes']
        if ($null -eq $bytesProperty) {
            $bytesProperty = $ExtensionRollup.PSObject.Properties['Bytes']
        }
        if ($null -ne $bytesProperty) {
            $bytes = $bytesProperty.Value
        }

        $countsProperty = $ExtensionRollup.PSObject.Properties['ExtensionRollupCounts']
        if ($null -eq $countsProperty) {
            $countsProperty = $ExtensionRollup.PSObject.Properties['Counts']
        }
        if ($null -ne $countsProperty) {
            $counts = $countsProperty.Value
        }

        $truncatedProperty = $ExtensionRollup.PSObject.Properties['ExtensionRollupTruncated']
        if ($null -eq $truncatedProperty) {
            $truncatedProperty = $ExtensionRollup.PSObject.Properties['Truncated']
        }
        if ($null -ne $truncatedProperty -and $null -ne $truncatedProperty.Value) {
            $truncated = [bool]$truncatedProperty.Value
        }
    }

    return [pscustomobject]@{
        Bytes     = $bytes
        Counts    = $counts
        Truncated = $truncated
    }
}

function Get-SapwoodSnapshotExtensionKeys {
    param(
        $Bytes,
        $Counts
    )

    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($source in @($Bytes, $Counts)) {
        if ($null -eq $source) {
            continue
        }

        foreach ($key in @($source.Keys)) {
            $text = [string]$key
            if ($seen.Add($text)) {
                $keys.Add($text)
            }
        }
    }

    $keys.Sort([StringComparer]::Ordinal)
    return ,$keys
}

function Get-SapwoodSnapshotDictionaryLong {
    param(
        $Dictionary,
        [string] $Key
    )

    if ($null -eq $Dictionary) {
        return [long]0
    }

    if ($Dictionary.PSObject.Methods.Name -contains 'ContainsKey') {
        if ($Dictionary.ContainsKey($Key)) {
            return [long]$Dictionary[$Key]
        }

        return [long]0
    }

    if ($Dictionary -is [System.Collections.IDictionary] -and $Dictionary.Contains($Key)) {
        return [long]$Dictionary[$Key]
    }

    return [long]0
}

function Get-SapwoodSnapshotRootLeaf {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string] $RootPath
    )

    if ([string]::IsNullOrWhiteSpace($RootPath)) {
        return 'scan'
    }

    $trimmed = $RootPath.Trim()
    if ($trimmed.StartsWith('\\') -or $trimmed.StartsWith('//')) {
        $body = $trimmed.TrimStart([char[]]@('\', '/'))
        $parts = @($body -split '[\\/]+' | Where-Object { -not [string]::IsNullOrEmpty($_) })
        if ($parts.Count -ge 2) {
            return ('{0}-{1}' -f [string]$parts[0], [string]$parts[1])
        }

        if ($parts.Count -eq 1) {
            return [string]$parts[0]
        }

        return 'unc'
    }

    if ($trimmed -match '^(?<letter>[A-Za-z]):\\?$') {
        return $Matches['letter'].ToUpperInvariant()
    }

    $withoutTrailing = $trimmed.TrimEnd([char[]]@('\', '/'))
    $leaf = [System.IO.Path]::GetFileName($withoutTrailing)
    if ([string]::IsNullOrEmpty($leaf)) {
        return 'scan'
    }

    return $leaf
}

function ConvertTo-SapwoodSnapshotFileNameToken {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Value
    )

    $invalid = [System.IO.Path]::GetInvalidFileNameChars()
    $builder = [System.Text.StringBuilder]::new($Value.Length)
    foreach ($char in $Value.ToCharArray()) {
        if ([Array]::IndexOf($invalid, $char) -ge 0) {
            [void] $builder.Append('_')
        }
        else {
            [void] $builder.Append($char)
        }
    }

    $token = $builder.ToString()
    if ([string]::IsNullOrEmpty($token)) {
        return 'scan'
    }

    return $token
}

function Get-SapwoodSuggestedSnapshotFileName {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string] $RootPath,

        [Parameter()]
        [datetime] $Timestamp
    )

    if (-not $PSBoundParameters.ContainsKey('Timestamp')) {
        $Timestamp = [DateTime]::Now
    }

    $leaf = ConvertTo-SapwoodSnapshotFileNameToken -Value (Get-SapwoodSnapshotRootLeaf -RootPath $RootPath)
    $stamp = $Timestamp.ToString('yyyyMMdd-HHmm')
    return ('Sapwood_{0}_{1}.fsnap' -f $leaf, $stamp)
}

function Write-SapwoodSnapshotFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        $Model,

        [Parameter()]
        $ExtensionRollup,

        [Parameter()]
        [hashtable] $Metadata = @{}
    )

    $rollup = Resolve-SapwoodSnapshotExtensionRollup -ExtensionRollup $ExtensionRollup
    $relativePaths = Get-SapwoodSnapshotRelativePaths -ModelLists $Model
    $names = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderNames'
    [int] $folderCount = Get-SapwoodSnapshotListCount -List $names

    $subtreeLogical = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderSubtreeLogicalBytes'
    $subtreeFiles = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderSubtreeFileCounts'
    $subtreeFolders = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderSubtreeFolderCounts'
    $ownLogical = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderOwnLogicalBytes'
    $ownFiles = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderOwnFileCounts'
    $age0 = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderAgeSubtreeBytes0'
    $age1 = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderAgeSubtreeBytes1'
    $age2 = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderAgeSubtreeBytes2'
    $age3 = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderAgeSubtreeBytes3'
    $ageUnknown = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderAgeSubtreeBytesUnknown'
    $newest = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderSubtreeNewestUtcTicks'
    $statusBytes = Get-SapwoodUiOwnedList -ModelLists $Model -Name 'FolderStatusBytes'

    $scanId = ''
    if ($Metadata.ContainsKey('ScanId') -and $null -ne $Metadata['ScanId']) {
        $scanId = [string]$Metadata['ScanId']
    }

    $rootPath = ''
    if ($Metadata.ContainsKey('RootPath') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['RootPath'])) {
        $rootPath = [string]$Metadata['RootPath']
    }
    elseif ($folderCount -gt 0) {
        $rootPath = [string](Get-SapwoodSnapshotListItem -List $names -Index 0)
    }

    $scanStateLabel = ''
    [byte] $scanState = 0
    $hasScanState = $false
    if ($Metadata.ContainsKey('ScanState') -and $null -ne $Metadata['ScanState']) {
        $rawState = $Metadata['ScanState']
        if ($rawState -is [string] -and -not ($rawState -match '^\d+$')) {
            $scanStateLabel = [string]$rawState
        }
        else {
            $scanState = [byte]$rawState
            $hasScanState = $true
            $scanStateLabel = Format-SapwoodScanStateExportLabel -ScanState $scanState
        }
    }

    $partial = $false
    if ($Metadata.ContainsKey('PartialResults')) {
        $partial = [bool]$Metadata['PartialResults']
    }
    elseif ($Metadata.ContainsKey('IsPartialResults')) {
        $partial = [bool]$Metadata['IsPartialResults']
    }
    elseif ($hasScanState) {
        $partial = (
            $scanState -eq $script:SapwoodScanState_Scanning -or
            (Test-SapwoodScanStateIndicatesPartialResults -ScanState $scanState)
        )
    }

    [long] $startedTicks = 0
    if ($Metadata.ContainsKey('ScanStartedUtcTicks') -and $null -ne $Metadata['ScanStartedUtcTicks']) {
        $startedTicks = [long]$Metadata['ScanStartedUtcTicks']
    }
    $startedText = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $startedTicks

    $finishedText = ''
    if ($Metadata.ContainsKey('ScanFinishedUtcTicks') -and $null -ne $Metadata['ScanFinishedUtcTicks']) {
        $finishedText = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks ([long]$Metadata['ScanFinishedUtcTicks'])
    }

    [long] $savedTicks = [DateTime]::UtcNow.Ticks
    if ($Metadata.ContainsKey('SavedUtcTicks') -and $null -ne $Metadata['SavedUtcTicks']) {
        $savedTicks = [long]$Metadata['SavedUtcTicks']
    }
    $savedText = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $savedTicks

    $identity = ''
    if ($Metadata.ContainsKey('ScanIdentity') -and $null -ne $Metadata['ScanIdentity']) {
        $identity = [string]$Metadata['ScanIdentity']
    }

    $allocation = ''
    if ($Metadata.ContainsKey('AllocationCapability') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['AllocationCapability'])) {
        $allocation = [string]$Metadata['AllocationCapability']
    }
    elseif ($Metadata.ContainsKey('AllocationCapabilityStatus') -and -not [string]::IsNullOrWhiteSpace([string]$Metadata['AllocationCapabilityStatus'])) {
        $allocation = [string]$Metadata['AllocationCapabilityStatus']
    }
    else {
        $allocation = [string](Get-AllocationCapability).Status
    }

    $extensionTruncated = [bool]$rollup.Truncated
    if ($Metadata.ContainsKey('ExtensionTruncated')) {
        $extensionTruncated = [bool]$Metadata['ExtensionTruncated']
    }

    $sb = [System.Text.StringBuilder]::new()
    $header = [ordered]@{
        SapwoodSnapshot   = '1'
        ScanId                = $scanId
        RootPath              = $rootPath
        ScanState             = $scanStateLabel
        PartialResults        = $(if ($partial) { 'true' } else { 'false' })
        ScanStartedUtc        = $startedText
        ScanFinishedUtc       = $finishedText
        SavedUtc              = $savedText
        ScanIdentity          = $identity
        AllocationCapability  = $allocation
        AgeReferenceUtc       = $startedText
        AgeBucketDays         = '30,365,1095'
        AgeFutureToleranceDays = '1'
        ExtensionTruncated    = $(if ($extensionTruncated) { 'true' } else { 'false' })
    }
    foreach ($entry in $header.GetEnumerator()) {
        [void] $sb.Append('# ')
        [void] $sb.Append([string]$entry.Key)
        [void] $sb.Append(': ')
        [void] $sb.Append([string]$entry.Value)
        [void] $sb.Append("`r`n")
    }

    [void] $sb.Append("# Folders`r`n")
    for ([int] $index = 0; $index -lt $folderCount; $index++) {
        [byte] $status = 0
        $statusRaw = Get-SapwoodSnapshotListItem -List $statusBytes -Index $index
        if ($null -ne $statusRaw) {
            $status = [byte]$statusRaw
        }

        $line = Format-SapwoodSnapshotRowLine -Cells @(
            $relativePaths[$index]
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $subtreeLogical -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $subtreeFiles -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $subtreeFolders -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $ownLogical -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $ownFiles -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $age0 -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $age1 -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $age2 -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $age3 -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $ageUnknown -Index $index))
            (Format-SapwoodSnapshotInvariantInteger -Value (Get-SapwoodSnapshotListItem -List $newest -Index $index))
            (Format-SapwoodFolderStatusDisplay -Status $status)
        )
        [void] $sb.Append($line)
    }

    [void] $sb.Append("# Extensions`r`n")
    $extensionKeys = Get-SapwoodSnapshotExtensionKeys -Bytes $rollup.Bytes -Counts $rollup.Counts
    foreach ($key in @($extensionKeys)) {
        [long] $logical = Get-SapwoodSnapshotDictionaryLong -Dictionary $rollup.Bytes -Key $key
        [long] $fileCount = Get-SapwoodSnapshotDictionaryLong -Dictionary $rollup.Counts -Key $key
        $line = Format-SapwoodSnapshotRowLine -Cells @(
            $key
            (Format-SapwoodSnapshotInvariantInteger -Value $logical)
            (Format-SapwoodSnapshotInvariantInteger -Value $fileCount)
        )
        [void] $sb.Append($line)
    }

    $encoding = [System.Text.UTF8Encoding]::new($true)
    [System.IO.File]::WriteAllText($Path, $sb.ToString(), $encoding)
}

function Read-SapwoodSnapshotCsvRecord {
    param(
        [Parameter(Mandatory)]
        [string] $Text,

        [Parameter(Mandatory)]
        [int] $Index,

        [Parameter(Mandatory)]
        [int] $Line
    )

    $length = $Text.Length
    if ($Index -ge $length) {
        return $null
    }

    $cells = [System.Collections.Generic.List[string]]::new()
    $field = [System.Text.StringBuilder]::new()
    $inQuotes = $false
    [int] $recordLine = $Line
    [int] $quoteLine = 0
    [int] $i = $Index

    while ($i -lt $length) {
        $ch = $Text[$i]
        if ($inQuotes) {
            if ($ch -eq [char]'"') {
                if ((($i + 1) -lt $length) -and ($Text[$i + 1] -eq [char]'"')) {
                    [void] $field.Append('"')
                    $i += 2
                    continue
                }

                $inQuotes = $false
                $i++
                continue
            }

            [void] $field.Append($ch)
            if ($ch -eq [char]10) {
                $Line++
            }

            $i++
            continue
        }

        if ($ch -eq [char]'"') {
            if ($field.Length -ne 0) {
                throw "Unexpected quote on line $Line."
            }

            $inQuotes = $true
            $quoteLine = $Line
            $i++
            continue
        }

        if ($ch -eq [char]',') {
            $cells.Add($field.ToString())
            $field.Clear() | Out-Null
            $i++
            continue
        }

        if ($ch -eq [char]13 -or $ch -eq [char]10) {
            $cells.Add($field.ToString())
            if ($ch -eq [char]13 -and (($i + 1) -lt $length) -and ($Text[$i + 1] -eq [char]10)) {
                $i += 2
            }
            else {
                $i++
            }

            $Line++
            return [pscustomobject]@{
                Cells      = $cells.ToArray()
                Index      = $i
                Line       = $Line
                RecordLine = $recordLine
            }
        }

        [void] $field.Append($ch)
        $i++
    }

    if ($inQuotes) {
        throw "Unterminated quote on line $quoteLine."
    }

    $cells.Add($field.ToString())
    return [pscustomobject]@{
        Cells      = $cells.ToArray()
        Index      = $i
        Line       = $Line
        RecordLine = $recordLine
    }
}

function ConvertTo-SapwoodSnapshotInt64Cell {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value,

        [Parameter(Mandatory)]
        [string] $Column,

        [Parameter(Mandatory)]
        [int] $Line,

        [Parameter(Mandatory)]
        [string] $Table
    )

    $parsed = [long]0
    $ok = [long]::TryParse(
        $Value,
        [System.Globalization.NumberStyles]::Integer,
        [System.Globalization.CultureInfo]::InvariantCulture,
        [ref] $parsed
    )
    if (-not $ok) {
        throw "$Table row on line $Line has an invalid integer in $Column."
    }

    return $parsed
}

function ConvertTo-SapwoodSnapshotHeaderBoolean {
    param(
        [Parameter()]
        [AllowNull()]
        [string] $Value,

        [Parameter(Mandatory)]
        [string] $Key
    )

    if ($Value -eq 'true') {
        return $true
    }

    if ($Value -eq 'false') {
        return $false
    }

    throw "Snapshot header $Key must be true or false."
}

function Read-SapwoodSnapshotFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    $text = [System.IO.File]::ReadAllText($Path)
    $header = [ordered]@{}
    [int] $line = 1
    [int] $index = 0
    $length = $text.Length
    $sawFolders = $false

    while ($index -lt $length) {
        [int] $lineEnd = $index
        while ($lineEnd -lt $length -and $text[$lineEnd] -ne [char]10 -and $text[$lineEnd] -ne [char]13) {
            $lineEnd++
        }

        $lineText = $text.Substring($index, $lineEnd - $index)
        [int] $nextIndex = $lineEnd
        if ($nextIndex -lt $length -and $text[$nextIndex] -eq [char]13) {
            $nextIndex++
        }
        if ($nextIndex -lt $length -and $text[$nextIndex] -eq [char]10) {
            $nextIndex++
        }

        if ($lineText -eq '# Folders') {
            $sawFolders = $true
            $index = $nextIndex
            $line++
            break
        }

        if ($lineText.Length -eq 0) {
            $index = $nextIndex
            $line++
            continue
        }

        if (-not $lineText.StartsWith('# ')) {
            throw "Invalid snapshot header on line $line."
        }

        $body = $lineText.Substring(2)
        [int] $sep = $body.IndexOf(': ')
        if ($sep -lt 0) {
            throw "Invalid snapshot header on line $line."
        }

        $key = $body.Substring(0, $sep)
        $value = $body.Substring($sep + 2)
        $header[$key] = $value
        $index = $nextIndex
        $line++
    }

    if (-not $header.Contains('SapwoodSnapshot')) {
        throw 'Snapshot is missing SapwoodSnapshot version.'
    }

    $version = [string]$header['SapwoodSnapshot']
    if ($version -ne '1') {
        throw "Unsupported SapwoodSnapshot version '$version'. Expected version 1."
    }

    if (-not $sawFolders) {
        throw 'Snapshot is missing the Folders table.'
    }

    $folderColumnNames = @(
        'RelativePath'
        'SubtreeLogicalBytes'
        'SubtreeFileCount'
        'SubtreeFolderCount'
        'OwnLogicalBytes'
        'OwnFileCount'
        'Age0Bytes'
        'Age1Bytes'
        'Age2Bytes'
        'Age3Bytes'
        'AgeUnknownBytes'
        'NewestWriteUtcTicks'
        'Status'
    )
    $extensionColumnNames = @(
        'Extension'
        'LogicalBytes'
        'FileCount'
    )

    $folders = [System.Collections.Generic.List[object]]::new()
    $extensions = [System.Collections.Generic.List[object]]::new()
    $section = 'Folders'
    $sawExtensions = $false

    while ($true) {
        $record = Read-SapwoodSnapshotCsvRecord -Text $text -Index $index -Line $line
        if ($null -eq $record) {
            break
        }

        $index = [int]$record.Index
        $line = [int]$record.Line
        $cells = @($record.Cells)
        if ($cells.Count -eq 1 -and [string]::IsNullOrEmpty([string]$cells[0])) {
            continue
        }

        if ($cells.Count -eq 1 -and [string]$cells[0] -eq '# Extensions') {
            if ($section -eq 'Extensions') {
                throw "Unexpected Extensions marker on line $($record.RecordLine)."
            }

            $section = 'Extensions'
            $sawExtensions = $true
            continue
        }

        if ($section -eq 'Folders') {
            if ($cells.Count -ne $folderColumnNames.Count) {
                throw "Folder row on line $($record.RecordLine) has $($cells.Count) columns; expected $($folderColumnNames.Count)."
            }

            $folders.Add([pscustomobject]@{
                RelativePath         = [string]$cells[0]
                SubtreeLogicalBytes  = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[1]) -Column $folderColumnNames[1] -Line ([int]$record.RecordLine) -Table 'Folder')
                SubtreeFileCount     = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[2]) -Column $folderColumnNames[2] -Line ([int]$record.RecordLine) -Table 'Folder')
                SubtreeFolderCount   = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[3]) -Column $folderColumnNames[3] -Line ([int]$record.RecordLine) -Table 'Folder')
                OwnLogicalBytes      = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[4]) -Column $folderColumnNames[4] -Line ([int]$record.RecordLine) -Table 'Folder')
                OwnFileCount         = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[5]) -Column $folderColumnNames[5] -Line ([int]$record.RecordLine) -Table 'Folder')
                Age0Bytes            = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[6]) -Column $folderColumnNames[6] -Line ([int]$record.RecordLine) -Table 'Folder')
                Age1Bytes            = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[7]) -Column $folderColumnNames[7] -Line ([int]$record.RecordLine) -Table 'Folder')
                Age2Bytes            = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[8]) -Column $folderColumnNames[8] -Line ([int]$record.RecordLine) -Table 'Folder')
                Age3Bytes            = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[9]) -Column $folderColumnNames[9] -Line ([int]$record.RecordLine) -Table 'Folder')
                AgeUnknownBytes      = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[10]) -Column $folderColumnNames[10] -Line ([int]$record.RecordLine) -Table 'Folder')
                NewestWriteUtcTicks  = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[11]) -Column $folderColumnNames[11] -Line ([int]$record.RecordLine) -Table 'Folder')
                Status               = [string]$cells[12]
            })
            continue
        }

        if ($cells.Count -ne $extensionColumnNames.Count) {
            throw "Extension row on line $($record.RecordLine) has $($cells.Count) columns; expected $($extensionColumnNames.Count)."
        }

        $extensions.Add([pscustomobject]@{
            Extension    = [string]$cells[0]
            LogicalBytes = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[1]) -Column $extensionColumnNames[1] -Line ([int]$record.RecordLine) -Table 'Extension')
            FileCount    = (ConvertTo-SapwoodSnapshotInt64Cell -Value ([string]$cells[2]) -Column $extensionColumnNames[2] -Line ([int]$record.RecordLine) -Table 'Extension')
        })
    }

    if (-not $sawExtensions) {
        throw 'Snapshot is missing the Extensions table.'
    }

    $partial = $false
    if ($header.Contains('PartialResults')) {
        $partial = ConvertTo-SapwoodSnapshotHeaderBoolean -Value ([string]$header['PartialResults']) -Key 'PartialResults'
    }

    $extensionTruncated = $false
    if ($header.Contains('ExtensionTruncated')) {
        $extensionTruncated = ConvertTo-SapwoodSnapshotHeaderBoolean -Value ([string]$header['ExtensionTruncated']) -Key 'ExtensionTruncated'
    }

    $headerValue = {
        param([string] $Name)
        if ($header.Contains($Name)) {
            return [string]$header[$Name]
        }
        return ''
    }

    return [pscustomobject]@{
        SapwoodSnapshot    = $version
        ScanId                 = (& $headerValue 'ScanId')
        RootPath               = (& $headerValue 'RootPath')
        ScanState              = (& $headerValue 'ScanState')
        PartialResults         = $partial
        ScanStartedUtc         = (& $headerValue 'ScanStartedUtc')
        ScanFinishedUtc        = (& $headerValue 'ScanFinishedUtc')
        SavedUtc               = (& $headerValue 'SavedUtc')
        ScanIdentity           = (& $headerValue 'ScanIdentity')
        AllocationCapability   = (& $headerValue 'AllocationCapability')
        AgeReferenceUtc        = (& $headerValue 'AgeReferenceUtc')
        AgeBucketDays          = (& $headerValue 'AgeBucketDays')
        AgeFutureToleranceDays = (& $headerValue 'AgeFutureToleranceDays')
        ExtensionTruncated     = $extensionTruncated
        Folders                = $folders.ToArray()
        Extensions             = $extensions.ToArray()
    }
}

function Get-SapwoodCompareRelativePathKey {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string] $RelativePath
    )

    if ([string]::IsNullOrWhiteSpace($RelativePath)) {
        return '.'
    }

    $text = $RelativePath.Trim().Replace('/', '\')
    while ($text.StartsWith('.\')) {
        $text = $text.Substring(2)
    }

    $text = $text.Trim('\')
    if ([string]::IsNullOrEmpty($text) -or $text -eq '.') {
        return '.'
    }

    return $text
}

function Get-SapwoodCompareRootKey {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string] $RootPath
    )

    if ([string]::IsNullOrWhiteSpace($RootPath)) {
        return ''
    }

    $text = $RootPath.Trim().Replace('/', '\')
    if ($text.Length -ge 2 -and $text[1] -eq ':') {
        $text = $text.TrimEnd('\')
        if ($text.Length -eq 2) {
            return $text + '\'
        }

        return $text
    }

    return $text.TrimEnd('\')
}

function Test-SapwoodCompareRootsMatch {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string] $BaselineRoot,

        [Parameter()]
        [AllowNull()]
        [string] $CurrentRoot
    )

    $left = Get-SapwoodCompareRootKey -RootPath $BaselineRoot
    $right = Get-SapwoodCompareRootKey -RootPath $CurrentRoot
    return [StringComparer]::OrdinalIgnoreCase.Equals($left, $right)
}

function Get-SapwoodCompareRowLong {
    param(
        $Row,
        [string] $Name
    )

    if ($null -eq $Row) {
        return [long]0
    }

    $value = $null
    if ($Row -is [System.Collections.IDictionary]) {
        if ($Row.Contains($Name)) {
            $value = $Row[$Name]
        }
    }
    else {
        $property = $Row.PSObject.Properties[$Name]
        if ($null -ne $property) {
            $value = $property.Value
        }
    }

    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) {
        return [long]0
    }

    return [long]$value
}

function Format-SapwoodCompareSignedSize {
    param(
        [long] $Delta
    )

    if ($Delta -eq 0) {
        return '0 B'
    }

    [long] $magnitude = [Math]::Abs($Delta)
    $text = Format-SapwoodBinarySize -ByteCount $magnitude
    if ($Delta -gt 0) {
        return '+' + $text
    }

    return '-' + $text
}

function Get-SapwoodCompareChangeType {
    param(
        [bool] $InBaseline,
        [bool] $InCurrent,
        [long] $DeltaLogicalBytes
    )

    if ($InCurrent -and -not $InBaseline) {
        return $script:SapwoodCompareChange_Added
    }

    if ($InBaseline -and -not $InCurrent) {
        return $script:SapwoodCompareChange_Removed
    }

    if ($DeltaLogicalBytes -gt 0) {
        return $script:SapwoodCompareChange_Grew
    }

    if ($DeltaLogicalBytes -lt 0) {
        return $script:SapwoodCompareChange_Shrank
    }

    return $script:SapwoodCompareChange_Unchanged
}

function New-SapwoodCompareFolderRow {
    param(
        [string] $RelativePath,
        [string] $Change,
        [long] $BaselineLogicalBytes,
        [long] $CurrentLogicalBytes,
        [long] $BaselineFileCount,
        [long] $CurrentFileCount
    )

    [long] $deltaBytes = $CurrentLogicalBytes - $BaselineLogicalBytes
    [long] $deltaFiles = $CurrentFileCount - $BaselineFileCount
    return [pscustomobject]@{
        RelativePath                 = $RelativePath
        Change                       = $Change
        BaselineLogical              = (Format-SapwoodBinarySize -ByteCount $BaselineLogicalBytes)
        CurrentLogical               = (Format-SapwoodBinarySize -ByteCount $CurrentLogicalBytes)
        DeltaLogical                 = (Format-SapwoodCompareSignedSize -Delta $deltaBytes)
        BaselineFiles                = ([string]$BaselineFileCount)
        CurrentFiles                 = ([string]$CurrentFileCount)
        DeltaFiles                   = ([string]$deltaFiles)
        BaselineSubtreeLogicalBytes  = $BaselineLogicalBytes
        CurrentSubtreeLogicalBytes   = $CurrentLogicalBytes
        DeltaSubtreeLogicalBytes     = $deltaBytes
        BaselineSubtreeFileCount     = $BaselineFileCount
        CurrentSubtreeFileCount      = $CurrentFileCount
        DeltaSubtreeFileCount        = $deltaFiles
    }
}

function Get-SapwoodCompareFolderRows {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        $BaselineFolders,

        [Parameter()]
        [AllowNull()]
        $CurrentFolders
    )

    $baselineByKey = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $baselineOrder = [System.Collections.Generic.List[string]]::new()
    foreach ($row in @($BaselineFolders)) {
        if ($null -eq $row) {
            continue
        }

        $path = ''
        if ($row -is [System.Collections.IDictionary] -and $row.Contains('RelativePath')) {
            $path = [string]$row['RelativePath']
        }
        elseif ($null -ne $row.PSObject.Properties['RelativePath']) {
            $path = [string]$row.RelativePath
        }

        $key = Get-SapwoodCompareRelativePathKey -RelativePath $path
        if ($baselineByKey.ContainsKey($key)) {
            continue
        }

        $baselineByKey[$key] = $row
        $baselineOrder.Add($key)
    }

    $currentByKey = [System.Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    $currentOnly = [System.Collections.Generic.List[string]]::new()
    foreach ($row in @($CurrentFolders)) {
        if ($null -eq $row) {
            continue
        }

        $path = ''
        if ($row -is [System.Collections.IDictionary] -and $row.Contains('RelativePath')) {
            $path = [string]$row['RelativePath']
        }
        elseif ($null -ne $row.PSObject.Properties['RelativePath']) {
            $path = [string]$row.RelativePath
        }

        $key = Get-SapwoodCompareRelativePathKey -RelativePath $path
        if ($currentByKey.ContainsKey($key)) {
            continue
        }

        $currentByKey[$key] = $row
        if (-not $baselineByKey.ContainsKey($key)) {
            $currentOnly.Add($key)
        }
    }

    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($key in $baselineOrder) {
        $baseline = $baselineByKey[$key]
        $inCurrent = $currentByKey.ContainsKey($key)
        $current = $null
        if ($inCurrent) {
            $current = $currentByKey[$key]
        }

        [long] $baselineBytes = Get-SapwoodCompareRowLong -Row $baseline -Name 'SubtreeLogicalBytes'
        [long] $currentBytes = 0
        [long] $baselineFiles = Get-SapwoodCompareRowLong -Row $baseline -Name 'SubtreeFileCount'
        [long] $currentFiles = 0
        if ($inCurrent) {
            $currentBytes = Get-SapwoodCompareRowLong -Row $current -Name 'SubtreeLogicalBytes'
            $currentFiles = Get-SapwoodCompareRowLong -Row $current -Name 'SubtreeFileCount'
        }

        [long] $deltaBytes = $currentBytes - $baselineBytes
        $change = Get-SapwoodCompareChangeType -InBaseline $true -InCurrent $inCurrent -DeltaLogicalBytes $deltaBytes
        $displayPath = $key
        $rows.Add((New-SapwoodCompareFolderRow `
            -RelativePath $displayPath `
            -Change $change `
            -BaselineLogicalBytes $baselineBytes `
            -CurrentLogicalBytes $currentBytes `
            -BaselineFileCount $baselineFiles `
            -CurrentFileCount $currentFiles))
    }

    foreach ($key in $currentOnly) {
        $current = $currentByKey[$key]
        [long] $currentBytes = Get-SapwoodCompareRowLong -Row $current -Name 'SubtreeLogicalBytes'
        [long] $currentFiles = Get-SapwoodCompareRowLong -Row $current -Name 'SubtreeFileCount'
        $rows.Add((New-SapwoodCompareFolderRow `
            -RelativePath $key `
            -Change $script:SapwoodCompareChange_Added `
            -BaselineLogicalBytes 0 `
            -CurrentLogicalBytes $currentBytes `
            -BaselineFileCount 0 `
            -CurrentFileCount $currentFiles))
    }

    return ,$rows
}

function Select-SapwoodCompareFolderRows {
    [CmdletBinding()]
    param(
        $Rows,

        [Parameter()]
        [bool] $IncludeUnchanged = $false
    )

    $visible = [System.Collections.Generic.List[object]]::new()
    foreach ($row in @($Rows)) {
        if ($null -eq $row) {
            continue
        }

        $change = [string](Get-SapwoodGridRowSortValue -Row $row -Key 'Change')
        if (-not $IncludeUnchanged -and $change -eq $script:SapwoodCompareChange_Unchanged) {
            continue
        }

        $visible.Add($row)
    }

    return ,$visible
}

function Get-SapwoodCompareFolderSummary {
    [CmdletBinding()]
    param(
        $Rows
    )

    [int] $added = 0
    [int] $removed = 0
    [int] $grew = 0
    [int] $shrank = 0
    [int] $unchanged = 0
    foreach ($row in @($Rows)) {
        if ($null -eq $row) {
            continue
        }

        switch ([string](Get-SapwoodGridRowSortValue -Row $row -Key 'Change')) {
            $script:SapwoodCompareChange_Added { $added++ }
            $script:SapwoodCompareChange_Removed { $removed++ }
            $script:SapwoodCompareChange_Grew { $grew++ }
            $script:SapwoodCompareChange_Shrank { $shrank++ }
            $script:SapwoodCompareChange_Unchanged { $unchanged++ }
        }
    }

    return [pscustomobject]@{
        Added     = $added
        Removed   = $removed
        Grew      = $grew
        Shrank    = $shrank
        Unchanged = $unchanged
        Text      = ('Added {0}, Removed {1}, Grew {2}, Shrank {3}, Unchanged {4}' -f $added, $removed, $grew, $shrank, $unchanged)
    }
}

function Get-SapwoodCompareFoldersFromModelLists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists
    )

    $paths = Get-SapwoodSnapshotRelativePaths -ModelLists $ModelLists
    $logical = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeLogicalBytes'
    $files = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFileCounts'
    $folderCounts = Get-SapwoodUiOwnedList -ModelLists $ModelLists -Name 'FolderSubtreeFolderCounts'
    $rows = [System.Collections.Generic.List[object]]::new()
    [int] $count = @($paths).Count
    for ([int] $index = 0; $index -lt $count; $index++) {
        [long] $logicalBytes = 0
        [long] $fileCount = 0
        [long] $folderCount = 0
        if ($null -ne $logical -and $index -lt $logical.Count) {
            $logicalBytes = [long]$logical[$index]
        }

        if ($null -ne $files -and $index -lt $files.Count) {
            $fileCount = [long]$files[$index]
        }

        if ($null -ne $folderCounts -and $index -lt $folderCounts.Count) {
            $folderCount = [long]$folderCounts[$index]
        }

        $rows.Add([pscustomobject]@{
            RelativePath        = [string]$paths[$index]
            SubtreeLogicalBytes = $logicalBytes
            SubtreeFileCount    = $fileCount
            SubtreeFolderCount  = $folderCount
        })
    }

    return ,$rows
}

function Get-SapwoodCompareExtensionRollupFromExtensions {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        $Extensions
    )

    $bytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
    $counts = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
    foreach ($row in @($Extensions)) {
        if ($null -eq $row) {
            continue
        }

        $key = ''
        [long] $logical = 0
        [long] $files = 0
        if ($row -is [System.Collections.IDictionary]) {
            if ($row.Contains('Extension')) { $key = [string]$row['Extension'] }
            if ($row.Contains('LogicalBytes')) { $logical = [long]$row['LogicalBytes'] }
            if ($row.Contains('FileCount')) { $files = [long]$row['FileCount'] }
        }
        else {
            if ($null -ne $row.PSObject.Properties['Extension']) { $key = [string]$row.Extension }
            if ($null -ne $row.PSObject.Properties['LogicalBytes']) { $logical = [long]$row.LogicalBytes }
            if ($null -ne $row.PSObject.Properties['FileCount']) { $files = [long]$row.FileCount }
        }

        if ([string]::IsNullOrEmpty($key)) {
            continue
        }

        $bytes[$key] = $logical
        $counts[$key] = [int]$files
    }

    return @{
        Bytes  = $bytes
        Counts = $counts
    }
}

function New-SapwoodCompareSide {
    param(
        [string] $RootPath,
        $Folders,
        [string] $Label,
        $ExtensionBytes = $null,
        $ExtensionCounts = $null
    )

    return @{
        RootPath         = [string]$RootPath
        Folders          = $Folders
        Label            = [string]$Label
        ExtensionBytes   = $ExtensionBytes
        ExtensionCounts  = $ExtensionCounts
    }
}

function Get-SapwoodCompareSideFromSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $Snapshot,

        [Parameter(Mandatory)]
        [string] $Label
    )

    $rollup = Get-SapwoodCompareExtensionRollupFromExtensions -Extensions $Snapshot.Extensions
    return (New-SapwoodCompareSide `
        -RootPath ([string]$Snapshot.RootPath) `
        -Folders $Snapshot.Folders `
        -Label $Label `
        -ExtensionBytes $rollup.Bytes `
        -ExtensionCounts $rollup.Counts)
}

function Get-SapwoodCompareSideFromModelLists {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        $ModelLists,

        [Parameter()]
        [AllowNull()]
        [string] $RootPath,

        [Parameter()]
        [string] $Label = $script:SapwoodCompareCurrentScanLabel,

        [Parameter()]
        $ExtensionBytes = $null,

        [Parameter()]
        $ExtensionCounts = $null
    )

    $folders = Get-SapwoodCompareFoldersFromModelLists -ModelLists $ModelLists
    return (New-SapwoodCompareSide `
        -RootPath $RootPath `
        -Folders $folders `
        -Label $Label `
        -ExtensionBytes $ExtensionBytes `
        -ExtensionCounts $ExtensionCounts)
}

function New-SapwoodCompareExtensionRow {
    param(
        [string] $Extension,
        [string] $Change,
        [long] $BaselineLogicalBytes,
        [long] $CurrentLogicalBytes
    )

    [long] $deltaBytes = $CurrentLogicalBytes - $BaselineLogicalBytes
    return [pscustomobject]@{
        Extension                      = $Extension
        Change                         = $Change
        BaselineLogical                = (Format-SapwoodBinarySize -ByteCount $BaselineLogicalBytes)
        CurrentLogical                 = (Format-SapwoodBinarySize -ByteCount $CurrentLogicalBytes)
        DeltaLogical                   = (Format-SapwoodCompareSignedSize -Delta $deltaBytes)
        BaselineExtensionLogicalBytes  = $BaselineLogicalBytes
        CurrentExtensionLogicalBytes   = $CurrentLogicalBytes
        DeltaExtensionLogicalBytes     = $deltaBytes
    }
}

function Get-SapwoodCompareExtensionRows {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        $BaselineExtensionBytes,

        [Parameter()]
        [AllowNull()]
        $CurrentExtensionBytes
    )

    $keySet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($key in @(Get-SapwoodSnapshotExtensionKeys -Bytes $BaselineExtensionBytes -Counts $null)) {
        $null = $keySet.Add([string]$key)
    }

    foreach ($key in @(Get-SapwoodSnapshotExtensionKeys -Bytes $CurrentExtensionBytes -Counts $null)) {
        $null = $keySet.Add([string]$key)
    }

    $ordered = [System.Collections.Generic.List[string]]::new()
    foreach ($key in $keySet) {
        $ordered.Add([string]$key)
    }

    $ordered.Sort([StringComparer]::Ordinal)

    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($key in $ordered) {
        [long] $baselineBytes = Get-SapwoodSnapshotDictionaryLong -Dictionary $BaselineExtensionBytes -Key $key
        [long] $currentBytes = Get-SapwoodSnapshotDictionaryLong -Dictionary $CurrentExtensionBytes -Key $key
        [long] $deltaBytes = $currentBytes - $baselineBytes
        $inBaseline = $null -ne $BaselineExtensionBytes -and $BaselineExtensionBytes.ContainsKey($key)
        $inCurrent = $null -ne $CurrentExtensionBytes -and $CurrentExtensionBytes.ContainsKey($key)
        $change = Get-SapwoodCompareChangeType -InBaseline $inBaseline -InCurrent $inCurrent -DeltaLogicalBytes $deltaBytes
        $rows.Add((New-SapwoodCompareExtensionRow `
            -Extension $key `
            -Change $change `
            -BaselineLogicalBytes $baselineBytes `
            -CurrentLogicalBytes $currentBytes))
    }

    return ,$rows
}

function Test-SapwoodConfirmCompareRootMismatch {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [string] $BaselineRoot,

        [Parameter()]
        [AllowNull()]
        [string] $CurrentRoot,

        [Parameter()]
        [System.Windows.Window] $Owner,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($null -ne $TestOverride -and $TestOverride.ContainsKey('ConfirmRootMismatch')) {
        return [bool]$TestOverride['ConfirmRootMismatch']
    }

    $message = "Baseline root '$BaselineRoot' does not match current root '$CurrentRoot'. Compare anyway?"
    $result = [System.Windows.MessageBox]::Show(
        $Owner,
        $message,
        'Sapwood',
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )
    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Initialize-SapwoodCompareFolderGridBindings {
    param(
        [System.Windows.Controls.DataGrid] $Grid
    )

    $bindings = @(
        @{ Index = 0; Path = 'RelativePath'; SortMemberPath = 'RelativePath' },
        @{ Index = 1; Path = 'Change'; SortMemberPath = 'Change' },
        @{ Index = 2; Path = 'BaselineLogical'; SortMemberPath = 'BaselineSubtreeLogicalBytes' },
        @{ Index = 3; Path = 'CurrentLogical'; SortMemberPath = 'CurrentSubtreeLogicalBytes' },
        @{ Index = 4; Path = 'DeltaLogical'; SortMemberPath = 'DeltaSubtreeLogicalBytes' },
        @{ Index = 5; Path = 'BaselineFiles'; SortMemberPath = 'BaselineSubtreeFileCount' },
        @{ Index = 6; Path = 'CurrentFiles'; SortMemberPath = 'CurrentSubtreeFileCount' },
        @{ Index = 7; Path = 'DeltaFiles'; SortMemberPath = 'DeltaSubtreeFileCount' }
    )
    foreach ($entry in $bindings) {
        $column = $Grid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath
        }
    }
}

function Initialize-SapwoodCompareExtensionGridBindings {
    param(
        [System.Windows.Controls.DataGrid] $Grid
    )

    $bindings = @(
        @{ Index = 0; Path = 'Extension'; SortMemberPath = 'Extension' },
        @{ Index = 1; Path = 'BaselineLogical'; SortMemberPath = 'BaselineExtensionLogicalBytes' },
        @{ Index = 2; Path = 'CurrentLogical'; SortMemberPath = 'CurrentExtensionLogicalBytes' },
        @{ Index = 3; Path = 'DeltaLogical'; SortMemberPath = 'DeltaExtensionLogicalBytes' }
    )
    foreach ($entry in $bindings) {
        $column = $Grid.Columns[$entry.Index]
        if ($column -is [System.Windows.Controls.DataGridTextColumn]) {
            Set-SapwoodDataGridTextColumnBinding -Column $column -Path $entry.Path -SortMemberPath $entry.SortMemberPath
        }
    }
}

function Test-SapwoodCompareUiCsvExportAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.CompareBaseline -or $null -eq $ctx.CompareCurrent) {
        return $false
    }

    if ($null -eq $ctx.CompareFolderRows) {
        return $false
    }

    return $true
}

function Update-SapwoodCompareExportCsvButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $button = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareExportCsvButton'
    if ($null -eq $button) {
        return
    }

    $button.IsEnabled = Test-SapwoodCompareUiCsvExportAvailable -Window $Window
}

function New-SapwoodCompareCsvExportSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    if (-not (Test-SapwoodCompareUiCsvExportAvailable -Window $Window)) {
        return $null
    }

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $includeUnchanged = $false
    $check = $Window.FindName('CompareShowUnchangedCheckBox')
    if ($null -ne $check) {
        $includeUnchanged = [bool]$check.IsChecked
    }

    $folderGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareFolderGrid'
    $extensionGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareExtensionGrid'
    $folderExportRows = @($folderGrid.ItemsSource)
    $extensionExportRows = @($extensionGrid.ItemsSource)

    $capability = Get-AllocationCapability
    $baselineRoot = [string]$ctx.CompareBaseline.RootPath
    $currentRoot = [string]$ctx.CompareCurrent.RootPath
    $rootPath = $baselineRoot
    if ([string]::IsNullOrWhiteSpace($rootPath)) {
        $rootPath = $currentRoot
    }

    $snapshot = @{
        ScopeKind                   = 'Compare'
        ExportScope                 = (Get-SapwoodCsvExportScopeLabel -ScopeKind 'Compare')
        ScanState                   = $script:SapwoodScanState_Completed
        ScanId                      = ''
        RootPath                    = $rootPath
        ExportTimestampUtcTicks     = [DateTime]::UtcNow.Ticks
        AllocationCapabilityStatus  = [string]$capability.Status
        IsPartialResults            = $false
        CompareIncludeUnchanged     = $includeUnchanged
        CompareBaselineRoot         = $baselineRoot
        CompareCurrentRoot          = $currentRoot
        CompareBaselineLabel        = [string]$ctx.CompareBaseline.Label
        CompareCurrentLabel         = [string]$ctx.CompareCurrent.Label
        CompareFolderExportRows     = $folderExportRows
        CompareExtensionExportRows  = $extensionExportRows
    }

    $owner = $ctx.CompareOwnerWindow
    if ($null -ne $owner) {
        $snapshot = Add-SapwoodCsvExportScanSessionFieldsFromWindow -Snapshot $snapshot -Window $owner
    }

    return $snapshot
}

function Invoke-SapwoodCompareUiHandleExportCsv {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if (-not (Test-SapwoodCompareUiCsvExportAvailable -Window $Window)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'Load a baseline and current snapshot before exporting.'
        }
    }

    $snapshot = New-SapwoodCompareCsvExportSnapshot -Window $Window
    if ($null -eq $snapshot) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $false
            Message   = 'Could not capture compare export data.'
        }
    }

    if ($TestOverride.ContainsKey('ExportSnapshot')) {
        $snapshot = @{}
        foreach ($entry in $TestOverride['ExportSnapshot'].GetEnumerator()) {
            $snapshot[$entry.Key] = $entry.Value
        }
    }

    $path = Invoke-SapwoodCsvSaveFileDialog -Window $Window -TestOverride $TestOverride
    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Exported  = $false
            Path      = $null
            Cancelled = $true
            Message   = $null
        }
    }

    if (Test-Path -LiteralPath $path) {
        $confirmed = Invoke-SapwoodUiPromptCsvOverwrite -Path $path -TestOverride $TestOverride
        if (-not $confirmed) {
            return [pscustomobject]@{
                Exported  = $false
                Path      = $path
                Cancelled = $true
                Message   = $null
            }
        }
    }

    Export-SapwoodCsvFromSnapshot -Path $path -Snapshot $snapshot

    return [pscustomobject]@{
        Exported  = $true
        Path      = $path
        Cancelled = $false
        Message   = $null
    }
}

function Update-SapwoodCompareFolderGridPresentation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $includeUnchanged = $false
    $check = $Window.FindName('CompareShowUnchangedCheckBox')
    if ($null -ne $check) {
        $includeUnchanged = [bool]$check.IsChecked
    }

    $visible = Select-SapwoodCompareFolderRows -Rows $ctx.CompareFolderRows -IncludeUnchanged $includeUnchanged
    $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareFolderGrid'
    $sorted = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $grid -Rows $visible
    $grid.ItemsSource = $sorted
    Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $grid

    $extensionVisible = Select-SapwoodCompareFolderRows -Rows $ctx.CompareExtensionRows -IncludeUnchanged $includeUnchanged
    $extensionGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareExtensionGrid'
    $extensionSorted = Invoke-SapwoodApplyPersistedDataGridSort -Window $Window -Grid $extensionGrid -Rows $extensionVisible
    $extensionGrid.ItemsSource = $extensionSorted
    Update-SapwoodDataGridSortGlyphFromState -Window $Window -Grid $extensionGrid

    Update-SapwoodCompareExportCsvButton -Window $Window

    $summary = Get-SapwoodCompareFolderSummary -Rows $ctx.CompareFolderRows
    $summaryText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareSummaryText'
    if ($null -eq $ctx.CompareBaseline -or $null -eq $ctx.CompareCurrent) {
        $summaryText.Text = 'Choose a baseline and a current snapshot.'
        return
    }

    $summaryText.Text = [string]$summary.Text
}

function Test-SapwoodCompareUseCurrentScanEnabled {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $OwnerWindow
    )

    if ($null -eq $OwnerWindow) {
        return $false
    }

    $ownerCtx = Get-SapwoodWindowUiScanContext -Window $OwnerWindow
    if ([byte]$ownerCtx.ScanState -eq $script:SapwoodScanState_Scanning) {
        return $false
    }

    if ($null -eq $ownerCtx.UiModelLists) {
        return $false
    }

    if ([byte]$ownerCtx.ScanState -eq $script:SapwoodScanState_Idle -or
        [byte]$ownerCtx.ScanState -eq $script:SapwoodScanState_FailedBeforeStart) {
        return $false
    }

    return $true
}

function Update-SapwoodCompareUseCurrentScanButton {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $OwnerWindow,

        [Parameter()]
        [System.Windows.Window] $CompareWindow
    )

    $window = $CompareWindow
    if ($null -eq $window -and $null -ne $OwnerWindow) {
        $ownerCtx = Get-SapwoodWindowUiScanContext -Window $OwnerWindow
        if ($ownerCtx.ContainsKey('CompareWindow')) {
            $window = $ownerCtx.CompareWindow
        }
    }

    if ($null -eq $window) {
        return
    }

    $button = $window.FindName('CompareUseCurrentScanButton')
    if ($null -eq $button) {
        return
    }

    $owner = $OwnerWindow
    if ($null -eq $owner) {
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $owner = $ctx.CompareOwnerWindow
    }

    $button.IsEnabled = Test-SapwoodCompareUseCurrentScanEnabled -OwnerWindow $owner
}

function Invoke-SapwoodApplyCompareSides {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($null -eq $ctx.CompareBaseline -or $null -eq $ctx.CompareCurrent) {
        $ctx.CompareFolderRows = [System.Collections.Generic.List[object]]::new()
        $ctx.CompareExtensionRows = [System.Collections.Generic.List[object]]::new()
        Update-SapwoodCompareFolderGridPresentation -Window $Window
        return [pscustomobject]@{
            Compared     = $false
            RootMismatch = $false
        }
    }

    $baselineRoot = [string]$ctx.CompareBaseline.RootPath
    $currentRoot = [string]$ctx.CompareCurrent.RootPath
    if (-not (Test-SapwoodCompareRootsMatch -BaselineRoot $baselineRoot -CurrentRoot $currentRoot)) {
        $confirmed = Test-SapwoodConfirmCompareRootMismatch `
            -BaselineRoot $baselineRoot `
            -CurrentRoot $currentRoot `
            -Owner $Window `
            -TestOverride $TestOverride
        if (-not $confirmed) {
            $ctx.CompareFolderRows = [System.Collections.Generic.List[object]]::new()
            $ctx.CompareExtensionRows = [System.Collections.Generic.List[object]]::new()
            $summaryText = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareSummaryText'
            $summaryText.Text = 'Compare cancelled because the snapshot roots differ.'
            $grid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareFolderGrid'
            $grid.ItemsSource = [System.Collections.Generic.List[object]]::new()
            $extensionGrid = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareExtensionGrid'
            $extensionGrid.ItemsSource = [System.Collections.Generic.List[object]]::new()
            Update-SapwoodCompareExportCsvButton -Window $Window
            return [pscustomobject]@{
                Compared     = $false
                RootMismatch = $true
            }
        }
    }

    $rows = Get-SapwoodCompareFolderRows `
        -BaselineFolders $ctx.CompareBaseline.Folders `
        -CurrentFolders $ctx.CompareCurrent.Folders
    $ctx.CompareFolderRows = $rows
    $extensionRows = Get-SapwoodCompareExtensionRows `
        -BaselineExtensionBytes $ctx.CompareBaseline.ExtensionBytes `
        -CurrentExtensionBytes $ctx.CompareCurrent.ExtensionBytes
    $ctx.CompareExtensionRows = $extensionRows
    Update-SapwoodCompareFolderGridPresentation -Window $Window
    return [pscustomobject]@{
        Compared     = $true
        RootMismatch = -not (Test-SapwoodCompareRootsMatch -BaselineRoot $baselineRoot -CurrentRoot $currentRoot)
        Rows         = $rows
    }
}

function Import-SapwoodCompareSnapshotPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [ValidateSet('Baseline', 'Current')]
        [string] $Side,

        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $snapshot = Read-SapwoodSnapshotFile -Path $Path
    $sideObject = Get-SapwoodCompareSideFromSnapshot -Snapshot $snapshot -Label $Path
    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if ($Side -eq 'Baseline') {
        $ctx.CompareBaseline = $sideObject
        $box = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareBaselinePathTextBox'
        $box.Text = $Path
    }
    else {
        $ctx.CompareCurrent = $sideObject
        $box = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareCurrentPathTextBox'
        $box.Text = $Path
    }

    return (Invoke-SapwoodApplyCompareSides -Window $Window -TestOverride $TestOverride)
}

function Invoke-SapwoodCompareUseCurrentScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    $owner = $ctx.CompareOwnerWindow
    if (-not (Test-SapwoodCompareUseCurrentScanEnabled -OwnerWindow $owner)) {
        return [pscustomobject]@{
            Compared     = $false
            RootMismatch = $false
            UsedCurrent  = $false
        }
    }

    $ownerCtx = Get-SapwoodWindowUiScanContext -Window $owner
    $rootPath = ''
    if (-not [string]::IsNullOrWhiteSpace([string]$ownerCtx.ActiveScanRootPath)) {
        $rootPath = [string]$ownerCtx.ActiveScanRootPath
    }
    else {
        try {
            $rootPath = Get-FolderPath -Model $ownerCtx.UiModelLists -Index 0
        }
        catch {
            $rootPath = ''
        }
    }

    $extensionBytes = $null
    $extensionCounts = $null
    if ($null -ne $ownerCtx.UiExtensionRollupBytes) {
        $extensionBytes = [System.Collections.Generic.Dictionary[string, long]]::new($ownerCtx.UiExtensionRollupBytes)
    }

    if ($null -ne $ownerCtx.UiExtensionRollupCounts) {
        $extensionCounts = [System.Collections.Generic.Dictionary[string, int]]::new($ownerCtx.UiExtensionRollupCounts)
    }

    $ctx.CompareCurrent = Get-SapwoodCompareSideFromModelLists `
        -ModelLists $ownerCtx.UiModelLists `
        -RootPath $rootPath `
        -Label $script:SapwoodCompareCurrentScanLabel `
        -ExtensionBytes $extensionBytes `
        -ExtensionCounts $extensionCounts
    $box = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'CompareCurrentPathTextBox'
    $box.Text = $script:SapwoodCompareCurrentScanLabel
    $applied = Invoke-SapwoodApplyCompareSides -Window $Window -TestOverride $TestOverride
    return [pscustomobject]@{
        Compared     = [bool]$applied.Compared
        RootMismatch = [bool]$applied.RootMismatch
        UsedCurrent  = $true
        Rows         = $applied.Rows
    }
}

function Invoke-SapwoodCompareBrowseSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter(Mandatory)]
        [ValidateSet('Baseline', 'Current')]
        [string] $Side,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $overrideKey = 'CompareBaselinePath'
    $title = 'Baseline snapshot'
    if ($Side -eq 'Current') {
        $overrideKey = 'CompareCurrentPath'
        $title = 'Current snapshot'
    }

    $path = $null
    if ($null -ne $TestOverride -and $TestOverride.ContainsKey($overrideKey)) {
        $path = [string]$TestOverride[$overrideKey]
    }
    else {
        $dialog = New-Object Microsoft.Win32.OpenFileDialog
        $dialog.Filter = 'Sapwood snapshots (*.fsnap)|*.fsnap|All files (*.*)|*.*'
        $dialog.Title = $title
        $accepted = $false
        try {
            $accepted = [bool]$dialog.ShowDialog($Window)
        }
        catch {
            $accepted = [bool]$dialog.ShowDialog()
        }

        if ($accepted) {
            $path = [string]$dialog.FileName
        }
    }

    if ([string]::IsNullOrWhiteSpace($path)) {
        return [pscustomobject]@{
            Compared     = $false
            RootMismatch = $false
        }
    }

    return (Import-SapwoodCompareSnapshotPath -Window $Window -Side $Side -Path $path -TestOverride $TestOverride)
}

function New-SapwoodCompareWindow {
    [CmdletBinding()]
    param(
        [Parameter()]
        [System.Windows.Window] $OwnerWindow,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $xaml = Get-SapwoodCompareWindowXaml
    $window = [System.Windows.Markup.XamlReader]::Parse($xaml)
    if ($null -ne $OwnerWindow) {
        try {
            if ($OwnerWindow.IsVisible) {
                $window.Owner = $OwnerWindow
            }
        }
        catch {
            # Ownership is cosmetic: a compare window with no owner is still usable.
        }
    }

    $window.Tag = @{
        DataGridSortStates = @{}
        CompareOwnerWindow = $OwnerWindow
        CompareBaseline    = $null
        CompareCurrent     = $null
        CompareFolderRows    = [System.Collections.Generic.List[object]]::new()
        CompareExtensionRows = [System.Collections.Generic.List[object]]::new()
    }

    $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareFolderGrid'
    Initialize-SapwoodCompareFolderGridBindings -Grid $grid
    Register-SapwoodDataGridSortingHandler -Window $window -Grid $grid

    $extensionGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareExtensionGrid'
    Initialize-SapwoodCompareExtensionGridBindings -Grid $extensionGrid
    Register-SapwoodDataGridSortingHandler -Window $window -Grid $extensionGrid

    $browseBaseline = ${function:Invoke-SapwoodCompareBrowseSnapshot}
    $browseCurrent = ${function:Invoke-SapwoodCompareBrowseSnapshot}
    $useCurrent = ${function:Invoke-SapwoodCompareUseCurrentScan}
    $refresh = ${function:Update-SapwoodCompareFolderGridPresentation}
    $exportCsv = ${function:Invoke-SapwoodCompareUiHandleExportCsv}

    $baselineButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareBrowseBaselineButton'
    $baselineHandler = {
        param($Sender, $EventArgs)
        & $browseBaseline -Window $window -Side 'Baseline' -TestOverride $TestOverride
    }.GetNewClosure()
    $baselineButton.Add_Click($baselineHandler)

    $currentButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareBrowseCurrentButton'
    $currentHandler = {
        param($Sender, $EventArgs)
        & $browseCurrent -Window $window -Side 'Current' -TestOverride $TestOverride
    }.GetNewClosure()
    $currentButton.Add_Click($currentHandler)

    $useButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareUseCurrentScanButton'
    $useHandler = {
        param($Sender, $EventArgs)
        & $useCurrent -Window $window -TestOverride $TestOverride
    }.GetNewClosure()
    $useButton.Add_Click($useHandler)

    $unchanged = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareShowUnchangedCheckBox'
    $unchangedHandler = {
        param($Sender, $EventArgs)
        & $refresh -Window $window
    }.GetNewClosure()
    $unchanged.Add_Checked($unchangedHandler)
    $unchanged.Add_Unchecked($unchangedHandler)

    $exportButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareExportCsvButton'
    $exportHandler = {
        param($Sender, $EventArgs)
        & $exportCsv -Window $window -TestOverride $TestOverride
    }.GetNewClosure()
    $exportButton.Add_Click($exportHandler)

    Update-SapwoodCompareUseCurrentScanButton -OwnerWindow $OwnerWindow -CompareWindow $window
    Update-SapwoodCompareExportCsvButton -Window $window
    return [System.Windows.Window]$window
}

function Show-SapwoodCompareWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $OwnerWindow,

        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    $ownerCtx = Get-SapwoodWindowUiScanContext -Window $OwnerWindow
    $existing = $null
    if ($ownerCtx.ContainsKey('CompareWindow')) {
        $existing = $ownerCtx.CompareWindow
    }

    if ($null -ne $existing) {
        try {
            if ($existing.IsVisible) {
                $existing.Activate() | Out-Null
                Update-SapwoodCompareUseCurrentScanButton -OwnerWindow $OwnerWindow -CompareWindow $existing
                return $existing
            }
        }
        catch {
            # If the existing window cannot be activated, the code below creates a new one instead.
        }
    }

    $window = New-SapwoodCompareWindow -OwnerWindow $OwnerWindow -TestOverride $TestOverride
    if ($OwnerWindow.IsVisible) {
        $window.Owner = $OwnerWindow
    }

    $ownerCtx.CompareWindow = $window
    $closed = {
        param($Sender, $EventArgs)
        try {
            $ctx = Get-SapwoodWindowUiScanContext -Window $OwnerWindow
            $ctx.CompareWindow = $null
        }
        catch {
            # The window has already closed; clearing the reference is best effort.
        }
    }.GetNewClosure()
    $window.Add_Closed($closed)
    $window.Show()
    return $window
}

# =============================================================================
# Section: shutdown
# =============================================================================

function Test-SapwoodUiScanStateRequiresCloseConfirm {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [byte] $ScanState
    )

    return (
        $ScanState -eq $script:SapwoodScanState_Scanning -or
        $ScanState -eq $script:SapwoodScanState_Cancelling
    )
}

function Invoke-SapwoodUiPromptCloseWhileScanning {
    [CmdletBinding()]
    param(
        [Parameter()]
        [hashtable] $TestOverride = @{}
    )

    if ($null -ne $TestOverride -and $TestOverride.ContainsKey('CloseWhileScanningConfirmed')) {
        $TestOverride['CloseWhileScanningPromptRequested'] = $true
        return [bool]$TestOverride['CloseWhileScanningConfirmed']
    }

    # Pester hosts have no interactive message loop; confirm so window-close tests cannot hang on MessageBox.
    if ($null -ne (Get-Module -Name Pester -ErrorAction SilentlyContinue)) {
        return $true
    }

    $result = [System.Windows.MessageBox]::Show(
        'A scan is still running. Cancel it and close Sapwood?',
        'Sapwood',
        [System.Windows.MessageBoxButton]::YesNo,
        [System.Windows.MessageBoxImage]::Question
    )

    return $result -eq [System.Windows.MessageBoxResult]::Yes
}

function Invoke-SapwoodDisposeUiShutdownResources {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    Stop-SapwoodUiQueueDrainTimer -Window $Window

    foreach ($bag in @($ctx.UiModelLists, $ctx.WorkerModelLists)) {
        if ($null -eq $bag) {
            continue
        }

        foreach ($value in @($bag.Values)) {
            if ($value -is [System.Collections.IList]) {
                try {
                    $value.Clear()
                }
                catch {
                    # Shutdown: a collection that refuses to clear is discarded with the window on the next lines.
                }
            }
        }
    }

    if ($null -ne $ctx.UiIssueSamples) {
        try {
            $ctx.UiIssueSamples.Clear()
        }
        catch {
            # Shutdown: the samples are discarded with the context, so a clear failure changes nothing.
        }
    }

    if ($null -ne $ctx.FolderTreeItems) {
        try {
            $ctx.FolderTreeItems.Clear()
        }
        catch {
            # Shutdown: the tree items are discarded with the window.
        }
    }

    if ($null -ne $ctx.FolderTreeMaterialized) {
        try {
            $ctx.FolderTreeMaterialized.Clear()
        }
        catch {
            # Shutdown: the materialized set is discarded with the window.
        }
    }

    if ($null -ne $ctx.ResultQueue -and $null -ne $ctx.ResultQueue.PSObject.Properties['Collection']) {
        try {
            if (-not $ctx.ResultQueue.Collection.IsAddingCompleted) {
                $ctx.ResultQueue.Collection.CompleteAdding()
            }
        }
        catch {
            # Shutdown: the queue may already be completed or faulted, and nothing waits on it after this.
        }
    }

    $ctx.UiModelLists = $null
    $ctx.WorkerModelLists = $null
    $ctx.ResultQueue = $null
    $ctx.DrainStash = $null
    $ctx.LastHeapSnapshot = $null
    $ctx.UiExtensionRollupBytes = $null
    $ctx.UiExtensionRollupCounts = $null
    $ctx.UiExtensionRollupTruncated = $false
    $ctx.UiIssueSamples = $null
    $ctx.ShutdownResourcesDisposed = $true
}

function Invoke-SapwoodWindowClosing {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [System.Windows.Window] $Window,

        [Parameter()]
        $CancelEventArgs = $null,

        [Parameter()]
        [hashtable] $TestOverride = @{},

        [Parameter()]
        [int] $TimeoutMilliseconds = $script:SapwoodUiWorkerCloseWaitMilliseconds
    )

    $ctx = Get-SapwoodWindowUiScanContext -Window $Window
    if (Test-SapwoodUiScanStateRequiresCloseConfirm -ScanState ([byte]$ctx.ScanState)) {
        $confirmed = Invoke-SapwoodUiPromptCloseWhileScanning -TestOverride $TestOverride
        if (-not $confirmed) {
            if ($null -ne $CancelEventArgs -and $null -ne $CancelEventArgs.PSObject.Properties['Cancel']) {
                $CancelEventArgs.Cancel = $true
            }

            return [pscustomobject]@{
                Closed          = $false
                Disposed        = $false
                BeginStopIssued = [bool]$ctx.BeginStopIssued
            }
        }
    }

    $close = Close-SapwoodUiHostedScan -Window $Window -TimeoutMilliseconds $TimeoutMilliseconds
    Invoke-SapwoodDisposeUiShutdownResources -Window $Window

    return [pscustomobject]@{
        Closed          = $true
        Disposed        = [bool](Get-SapwoodWindowUiScanContext -Window $Window).ShutdownResourcesDisposed
        BeginStopIssued = [bool]$close.BeginStopIssued
        WorkerDisposed  = [bool]$close.Disposed
    }
}

# =============================================================================
# Section: entry point
# =============================================================================

function Invoke-SapwoodEntryPoint {
    [CmdletBinding()]
    param()

    $headless = [bool]$Headless -or $env:SAPWOOD_TEST -eq '1'
    if ($headless) {
        Invoke-SapwoodHeadlessEntryPoint
        return
    }

    Invoke-SapwoodPreflight
    Invoke-SapwoodGuiEntryPoint
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-SapwoodEntryPoint
}
