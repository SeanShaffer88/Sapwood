BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-FilesPerSecondRateTestWindow {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists
        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 32 -MaxQueuedEntries 10000 -MaxQueuedPayloadBytes 16777216
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        return $window
    }
}

Describe 'Summary files per second from worker clock' {
    It 'shows an em dash before one second of elapsed time' {
        $window = New-FilesPerSecondRateTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        [long] $startTicks = [DateTime]::UtcNow.Ticks

        $batch = New-SapwoodScanBatch `
            -ProgressPath 'C:\data\early' `
            -Counts @{
                FileCount               = 100
                FolderCount             = 1
                RootSubtreeLogicalBytes = [long]1000
                ScanStartedUtcTicks     = $startTicks
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $model = Get-SapwoodSummaryPanelModel -Window $window

        $model.FilesPerSecond | Should -Be '—'
    }

    It 'freezes elapsed and files/s after terminal finish ticks across two drain ticks' {
        $window = New-FilesPerSecondRateTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        [datetime] $startUtc = [datetime]::UtcNow.AddSeconds(-10)
        [datetime] $finishUtc = [datetime]::UtcNow.AddSeconds(-5)
        [long] $startTicks = $startUtc.Ticks
        [long] $finishTicks = $finishUtc.Ticks

        $progress = New-SapwoodScanBatch `
            -ProgressPath 'C:\data\done' `
            -Counts @{
                FileCount               = 500
                FolderCount             = 1
                RootSubtreeLogicalBytes = [long]5000
                ScanStartedUtcTicks     = $startTicks
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $progress -TimeoutMilliseconds 1000

        $terminal = New-SapwoodScanWorkerTerminal `
            -ScanState $script:SapwoodScanState_Completed `
            -ScanFinishedUtcTicks $finishTicks
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $terminal -TimeoutMilliseconds 1000

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $first = Get-SapwoodSummaryPanelModel -Window $window

        $first.Elapsed | Should -Be '00:00:05'
        $first.FilesPerSecond | Should -Be '100'

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $second = Get-SapwoodSummaryPanelModel -Window $window

        $second.Elapsed | Should -Be $first.Elapsed
        $second.FilesPerSecond | Should -Be $first.FilesPerSecond
    }

    It 'labels files/s provisional while scanning after one second elapsed' {
        $window = New-FilesPerSecondRateTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        [long] $startTicks = [datetime]::UtcNow.AddSeconds(-3).Ticks

        $batch = New-SapwoodScanBatch `
            -ProgressPath 'C:\data\live' `
            -Counts @{
                FileCount               = 300
                FolderCount             = 1
                RootSubtreeLogicalBytes = [long]3000
                ScanStartedUtcTicks     = $startTicks
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $model = Get-SapwoodSummaryPanelModel -Window $window

        $model.FilesPerSecond | Should -Match ' \(provisional\)$'
    }
}
