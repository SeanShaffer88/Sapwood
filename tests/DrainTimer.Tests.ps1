BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-DrainTimerTestWindow {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists
        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 128 -MaxQueuedEntries 100000 -MaxQueuedPayloadBytes 16777216
        $ctx.ScanStartedUtcTicks = [datetime]::UtcNow.AddSeconds(-5).Ticks
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        return $window
    }

    function Add-DrainTimerWorkerFile {
        param(
            $WorkerLists,
            [int] $Index,
            [string] $Name
        )

        while ($WorkerLists['FileNames'].Count -le $Index) {
            $null = $WorkerLists['FileNames'].Add($Name)
            $null = $WorkerLists['FileParentFolderIndices'].Add(0)
            $null = $WorkerLists['FileLogicalBytes'].Add([long]10)
            $null = $WorkerLists['FileAllocatedBytes'].Add($script:SapwoodAllocatedBytesUnknown)
            $null = $WorkerLists['FileUtcTicks'].Add([long]0)
            $null = $WorkerLists['FileFlagsBytes'].Add([byte]0)
        }
    }
}

Describe 'Queue drain tick budget' {
    It 'stops at the entry budget and continues on the next tick' {
        $window = New-DrainTimerTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        for ($i = 0; $i -lt 100; $i++) {
            Add-DrainTimerWorkerFile -WorkerLists $ctx.WorkerModelLists -Index $i -Name ("file{0}" -f $i)
            $batch = New-SapwoodScanBatch `
                -NewFileIndexStart $i `
                -NewFileIndexCount 1 `
                -ProgressPath ("C:\data\file{0}" -f $i) `
                -Counts @{
                    FileCount               = ($i + 1)
                    FolderCount             = 1
                    RootSubtreeLogicalBytes = [long](($i + 1) * 10)
                }
            $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
            $added | Should -Be $true
        }

        $first = Invoke-SapwoodUiDrainQueueTick -Window $window -MaxEntriesPerTick 40 -MaxPayloadBytesPerTick 1048576
        $first.BatchesProcessed | Should -Be 20
        $first.StoppedForBudget | Should -Be $true
        $first.QueueRemaining | Should -Be 80
        $ctx.UiModelLists['FileNames'].Count | Should -Be 20

        $currentDirectory = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryCurrentDirectoryText'
        $currentDirectory.Text | Should -Be 'C:\data\file19'
        $fileCountText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryFileCountText'
        $fileCountText.Text | Should -Be '20'
        $elapsedText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryElapsedText'
        $elapsedText.Text | Should -Match '^\d{2}:\d{2}:\d{2}$'

        $second = Invoke-SapwoodUiDrainQueueTick -Window $window -MaxEntriesPerTick 40 -MaxPayloadBytesPerTick 1048576
        $second.BatchesProcessed | Should -Be 20
        $second.QueueRemaining | Should -Be 60
        $ctx.UiModelLists['FileNames'].Count | Should -Be 40
        $ctx.UiModelLists['FileNames'][20] | Should -Be 'file20'
    }

    It 'stops when the next batch would exceed the byte budget' {
        $window = New-DrainTimerTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        for ($i = 0; $i -lt 10; $i++) {
            $batch = New-SapwoodScanBatch -ProgressPath ("C:\byte\{0}" -f $i) -NewFileIndexCount 0
            $batch.PayloadBytes = [long]1000
            $batch.EntryCount = 1
            $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
            $added | Should -Be $true
        }

        $tick = Invoke-SapwoodUiDrainQueueTick -Window $window -MaxEntriesPerTick 1000 -MaxPayloadBytesPerTick 2500
        $tick.BatchesProcessed | Should -Be 2
        $tick.StoppedForBudget | Should -Be $true
        $tick.QueueRemaining | Should -Be 8
    }

    It 'does not reassign a grid ItemsSource when that view did not change' {
        $window = New-DrainTimerTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $withIssue = New-SapwoodScanBatch `
            -IssueSamples @(@{
                    Category          = $script:SapwoodIssueCategory_AccessDenied
                    Operation         = 'Enumerate'
                    Path              = 'C:\secret'
                    Message           = 'denied'
                    TimestampUtcTicks = [long]1
                }) `
            -ProgressPath 'C:\secret'
        $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $withIssue -TimeoutMilliseconds 1000
        $added | Should -Be $true

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window -MaxEntriesPerTick 10 -MaxPayloadBytesPerTick 1048576
        $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesGrid'
        $firstSource = $issuesGrid.ItemsSource
        @($firstSource).Count | Should -Be 1

        $progressOnly = New-SapwoodScanBatch -ProgressPath 'C:\secret\later' -NewFileIndexCount 0
        $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $progressOnly -TimeoutMilliseconds 1000
        $added | Should -Be $true
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window -MaxEntriesPerTick 10 -MaxPayloadBytesPerTick 1048576
        [object]::ReferenceEquals($issuesGrid.ItemsSource, $firstSource) | Should -Be $true
    }

    It 'sets Cancelling UI text when the shared cancellation token is signalled' {
        $window = New-DrainTimerTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.CancellationSource = [System.Threading.CancellationTokenSource]::new()
        $ctx.CancellationSource.Cancel()

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window

        $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $summary = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryScanStateText'
        $statusText.Text | Should -Be 'Cancelling — waiting for filesystem operation'
        $summary.Text | Should -Match 'Cancelling'
    }

    It 'uses a DispatcherTimer interval inside 150-250 ms' {
        $window = New-SapwoodMainWindow
        $timer = Start-SapwoodUiQueueDrainTimer -Window $window
        $timer.Interval.TotalMilliseconds | Should -Be $script:SapwoodQueueDrainIntervalDefaultMs
        ($timer.Interval.TotalMilliseconds -ge $script:SapwoodQueueDrainIntervalMinMs) | Should -Be $true
        ($timer.Interval.TotalMilliseconds -le $script:SapwoodQueueDrainIntervalMaxMs) | Should -Be $true
        Stop-SapwoodUiQueueDrainTimer -Window $window
    }
}
