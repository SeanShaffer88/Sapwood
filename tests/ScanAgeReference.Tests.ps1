BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $setupScript = Join-Path $PSScriptRoot 'fixtures/standard-tree/Setup-StandardTreeFixture.ps1'
    $fixtureInfo = & $setupScript
}

Describe 'Scan age reference on worker batches' {
    It 'builds batch Counts ScanStartedUtcTicks from the traversal ScanClock local' {
        $clock = @{}
        $scanResult = Invoke-SapwoodScanTraversal -RootPath $fixtureInfo.TreeRoot -ScanClock $clock
        [long] $startTicks = [long]$scanResult.ScanStartedUtcTicks
        $startTicks | Should -BeGreaterThan 0
        [long]$clock['ScanStartedUtcTicks'] | Should -Be $startTicks

        $counts = Get-SapwoodIssueStoreCountsForBatch `
            -Store $scanResult.IssueStore `
            -FileCount (GetFileCount -Model $scanResult.Model) `
            -FolderCount (GetFolderCount -Model $scanResult.Model) `
            -ScanStartedUtcTicks ([long]$clock['ScanStartedUtcTicks'])
        [long]$counts['ScanStartedUtcTicks'] | Should -Be $startTicks
    }

    It 'MTA worker progress batches carry ScanStartedUtcTicks matching traversal output' {
        $queue = New-SapwoodScanResultQueue
        $cts = [System.Threading.CancellationTokenSource]::new()
        $modelLists = @{}
        $session = $null
        try {
            $session = Start-SapwoodScanWorker -RootPath $fixtureInfo.TreeRoot `
                -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

            $batchStartTicks = [System.Collections.Generic.List[long]]::new()
            $deadline = [DateTime]::UtcNow.AddSeconds(30)
            while ([DateTime]::UtcNow -lt $deadline) {
                $item = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 250
                if ($null -eq $item) {
                    continue
                }

                if ($null -ne $item.PSObject.Properties['Kind'] -and $item.Kind -eq 'Terminal') {
                    break
                }

                if ($null -ne $item.Counts -and $item.Counts.ContainsKey('ScanStartedUtcTicks')) {
                    [long] $batchStart = [long]$item.Counts['ScanStartedUtcTicks']
                    if ($batchStart -gt 0) {
                        $null = $batchStartTicks.Add($batchStart)
                    }
                }
            }

            $batchStartTicks.Count | Should -BeGreaterThan 0
            ($batchStartTicks | Select-Object -Unique).Count | Should -Be 1
            $output = Wait-SapwoodScanWorker -Session $session -TimeoutMilliseconds 15000
            $session = $null
            [long] $finishTicks = [long]$output[-1].ScanFinishedUtcTicks
            $finishTicks | Should -BeGreaterThan 0
            [long]$batchStartTicks[0] | Should -BeLessThan ($finishTicks + 1)
        }
        finally {
            if ($null -ne $session) {
                try {
                    Wait-SapwoodScanWorker -Session $session -TimeoutMilliseconds 15000
                }
                catch {
                    if ($null -ne $session.PowerShell) {
                        $session.PowerShell.Dispose()
                    }

                    if ($null -ne $session.Runspace) {
                        $session.Runspace.Dispose()
                    }
                }
            }

            $cts.Dispose()
        }
    }
}

Describe 'UI window context age reference from batches' {
    It 'stores ScanStartedUtcTicks from the first batch Counts on drain' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists
        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 32 -MaxQueuedEntries 10000 -MaxQueuedPayloadBytes 16777216
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted

        [long] $startTicks = [datetime]::UtcNow.AddMinutes(-2).Ticks
        $batch = New-SapwoodScanBatch `
            -ProgressPath $fixtureInfo.TreeRoot `
            -Counts @{
                FileCount               = 10
                FolderCount             = 1
                RootSubtreeLogicalBytes = [long]100
                ScanStartedUtcTicks     = $startTicks
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window

        [long]$ctx.ScanStartedUtcTicks | Should -Be $startTicks
    }
}

Describe 'Add-SapwoodFolderOwnFileAggregate age reference input' {
    It 'accepts scan-start and file UTC ticks from traversal wiring' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        [long] $scanStart = [datetime]::UtcNow.Ticks
        [long] $fileTicks = [datetime]::UtcNow.AddDays(-10).Ticks

        {
            Add-SapwoodFolderOwnFileAggregate -Model $model -FolderIndex 0 `
                -LogicalBytes 512L -Flags 0x00 `
                -ScanStartedUtcTicks $scanStart -FileUtcTicks $fileTicks
        } | Should -Not -Throw

        [long]$model.FolderOwnLogicalBytes[0] | Should -Be 512L
    }
}
