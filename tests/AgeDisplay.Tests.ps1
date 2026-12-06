BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Add-SapwoodAgeBucketFile {
        param(
            $Model,
            [int] $FolderIndex,
            [long] $ScanStart,
            [long] $FileUtcTicks,
            [long] $LogicalBytes
        )

        Add-SapwoodFolderOwnFileAggregate -Model $Model -FolderIndex $FolderIndex `
            -LogicalBytes $LogicalBytes -Flags 0x00 `
            -ScanStartedUtcTicks $ScanStart -FileUtcTicks $FileUtcTicks
    }
}

Describe 'Age display helpers' {
    It 'sums age buckets 2 and 3 for Stale folder column' {
        $scanStart = [datetime]::UtcNow.Ticks
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $child = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $model.FolderChildFolderStartIndices[0] = $child
        $model.FolderChildFolderCounts[0] = 1

        $bucket2Age = $script:SapwoodAgeBucket365DaysTicks + 1000L
        $bucket3Age = $script:SapwoodAgeBucket1095DaysTicks + 1000L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - $bucket2Age) -LogicalBytes 24L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - $bucket3Age) -LogicalBytes 8L

        $lists = Copy-SapwoodCompactModelLists -Source $model
        Get-SapwoodFolderStaleSubtreeBytesFromLists -ModelLists $lists -FolderIndex $child | Should -Be 32L

        $rows = Get-SapwoodFolderDetailsGridRows -ModelLists $lists -SelectedFolderIndex 0
        $childRow = $rows | Where-Object { $_.Name -eq 'child' } | Select-Object -First 1
        $childRow.Stale | Should -Be (Format-SapwoodBinarySize -ByteCount 32L)
    }

    It 'formats Last activity in local time and leaves ticks 0 blank' {
        $scanStart = [datetime]::UtcNow.Ticks
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $child = AddFolder -Model $model -Name 'active' -ParentIndex 0
        $model.FolderChildFolderStartIndices[0] = $child
        $model.FolderChildFolderCounts[0] = 1

        $knownTicks = [datetime]::new(2024, 6, 15, 12, 30, 0, [System.DateTimeKind]::Utc).Ticks
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks $knownTicks -LogicalBytes 1L

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $rows = Get-SapwoodFolderDetailsGridRows -ModelLists $lists -SelectedFolderIndex 0
        $activeRow = $rows | Where-Object { $_.Name -eq 'active' } | Select-Object -First 1
        $activeRow.LastActivity | Should -Be (Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $knownTicks)
        $activeRow.LastActivity | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2} [+-]\d{2}:\d{2}$'

        $emptyChild = AddFolder -Model $model -Name 'empty' -ParentIndex 0
        $lists2 = Copy-SapwoodCompactModelLists -Source $model
        $rows2 = Get-SapwoodFolderDetailsGridRows -ModelLists $lists2 -SelectedFolderIndex 0
        $emptyRow = $rows2 | Where-Object { $_.Name -eq 'empty' } | Select-Object -First 1
        $emptyRow.LastActivity | Should -Be ''
        $emptyRow.Stale | Should -Be ''
    }

    It 'formats summary Older than 1y with percent and provisional suffix while scanning' {
        $scanStart = [datetime]::UtcNow.Ticks
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $model.FolderSubtreeLogicalBytes[0] = [long]100

        $bucket2Age = $script:SapwoodAgeBucket365DaysTicks + 1000L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - $bucket2Age) -LogicalBytes 40L

        Format-SapwoodSummaryOlderThanOneYearText `
            -StaleSubtreeBytes 40L `
            -RootLogicalBytes 100L `
            -ScanState $script:SapwoodScanState_Scanning | Should -Be '40 B (40.0%) (provisional)'

        Format-SapwoodSummaryOlderThanOneYearText `
            -StaleSubtreeBytes 40L `
            -RootLogicalBytes 100L `
            -ScanState $script:SapwoodScanState_Completed | Should -Be '40 B (40.0%)'
    }
}

Describe 'Summary and copy-summary age bindings' {
    It 'updates SummaryOlderThanOneYearText on drain from root age buckets' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists
        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 32 -MaxQueuedEntries 10000 -MaxQueuedPayloadBytes 16777216
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted

        $scanStart = [datetime]::UtcNow.Ticks
        $ctx.UiModelLists.FolderSubtreeLogicalBytes[0] = [long]200
        $ctx.UiModelLists.FolderAgeSubtreeBytes2[0] = [long]50
        $ctx.UiModelLists.FolderAgeSubtreeBytes3[0] = [long]30

        $batch = New-SapwoodScanBatch `
            -Counts @{
                RootSubtreeLogicalBytes = [long]200
                FileCount               = 1
                FolderCount             = 1
                ScanStartedUtcTicks     = $scanStart
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window

        $olderText = (Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryOlderThanOneYearText').Text
        $olderText | Should -Be '80 B (40.0%) (provisional)'

        Get-SapwoodCopySummaryOlderThanOneYearLine -Window $window | Should -Be 'Older than 1y:   80 B (40.0%) (provisional)'
    }

    It 'includes root last activity in copy summary when newest ticks are set' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $knownTicks = [datetime]::new(2024, 1, 10, 8, 0, 0, [System.DateTimeKind]::Utc).Ticks
        $ctx.UiModelLists.FolderSubtreeNewestUtcTicks[0] = [long]$knownTicks

        $line = Get-SapwoodCopySummaryLastActivityLine -Window $window
        $expected = Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $knownTicks
        $line | Should -Be ('Last activity:   {0}' -f $expected)
    }
}
