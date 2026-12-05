BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-SummaryPanelTestWindow {
        param(
            [string] $ScanRoot = 'C:\scan-root'
        )

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists
        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 32 -MaxQueuedEntries 10000 -MaxQueuedPayloadBytes 16777216
        $ctx.ScanStartedUtcTicks = [datetime]::UtcNow.AddSeconds(-65).Ticks
        $ctx.ActiveScanRootPath = $ScanRoot
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        return $window
    }
}

Describe 'Summary panel drain bindings' {
    It 'updates logical total, scan state, root path, coverage, and current directory from batch sequence' {
        $window = New-SummaryPanelTestWindow -ScanRoot 'C:\projects\demo'
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $batch1 = New-SapwoodScanBatch `
            -ProgressPath 'C:\projects\demo\src' `
            -Counts @{
                FileCount               = 2
                FolderCount             = 3
                RootSubtreeLogicalBytes = [long]2048
                ProvisionalRootPercent  = 33.3
            }
        $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch1 -TimeoutMilliseconds 1000
        $added | Should -Be $true

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $model = Get-SapwoodSummaryPanelModel -Window $window

        $model.ScanRoot | Should -Be 'C:\projects\demo'
        $model.ScanState | Should -Match 'provisional totals'
        $model.RootCoverage | Should -Be '33.3% of root (provisional)'
        $model.TotalLogical | Should -Be '2 KiB (provisional)'
        $model.FileCount | Should -Be '2'
        $model.FolderCount | Should -Be '2'
        $model.CurrentDirectory | Should -Be 'C:\projects\demo\src'
        $model.Elapsed | Should -Match '^\d{2}:\d{2}:\d{2}$'

        $batch2 = New-SapwoodScanBatch `
            -ProgressPath 'C:\projects\demo\src\lib' `
            -Counts @{
                FileCount               = 5
                FolderCount             = 4
                RootSubtreeLogicalBytes = [long]4096
                ProvisionalRootPercent  = 66.7
            }
        $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch2 -TimeoutMilliseconds 1000
        $added | Should -Be $true

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $model = Get-SapwoodSummaryPanelModel -Window $window

        $model.TotalLogical | Should -Be '4 KiB (provisional)'
        $model.RootCoverage | Should -Be '66.7% of root (provisional)'
        $model.CurrentDirectory | Should -Be 'C:\projects\demo\src\lib'
    }

    It 'labels partial terminal summary state and logical total after cancellation' {
        $window = New-SummaryPanelTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $progress = New-SapwoodScanBatch `
            -ProgressPath 'C:\scan-root\partial' `
            -Counts @{
                FileCount               = 1
                FolderCount             = 1
                RootSubtreeLogicalBytes = [long]512
                ProvisionalRootPercent  = 10.0
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $progress -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_CancelRequested
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_WorkerCancelled

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $model = Get-SapwoodSummaryPanelModel -Window $window

        $model.ScanState | Should -Match 'partial'
        $model.TotalLogical | Should -Be '512 B (partial)'
    }

    It 'shows issue totals including skipped categories in the summary strip' {
        $window = New-SummaryPanelTestWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $batch = New-SapwoodScanBatch `
            -IssueSamples @(@{
                    Category          = $script:SapwoodIssueCategory_AccessDenied
                    Operation         = 'Enumerate'
                    Path              = 'C:\secret'
                    Message           = 'denied'
                    TimestampUtcTicks = [long]1
                }, @{
                    Category          = $script:SapwoodIssueCategory_ReparseSkipped
                    Operation         = 'Metadata'
                    Path              = 'C:\link'
                    Message           = 'skipped'
                    TimestampUtcTicks = [long]2
                }) `
            -Counts @{
                FileCount               = 0
                FolderCount             = 1
                RootSubtreeLogicalBytes = [long]0
                IssueCount              = 2
                IssueCategoryCounts     = @{
                    ([byte]$script:SapwoodIssueCategory_AccessDenied)   = 1
                    ([byte]$script:SapwoodIssueCategory_ReparseSkipped) = 1
                }
                IssuesIsTruncated       = $false
                IssuesMaxSampleSize     = $script:SapwoodIssueSampleCap
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $model = Get-SapwoodSummaryPanelModel -Window $window

        $model.Issues | Should -Match '^2 \('
        $model.Issues | Should -Match 'AccessDenied: 1'
        $model.Issues | Should -Match 'ReparseSkipped: 1'
    }
}
