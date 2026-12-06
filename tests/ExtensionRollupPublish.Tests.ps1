BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')
    . (Join-Path $fixturesRoot 'Common-WorkerRequeueHelpers.ps1')

    function Get-SapwoodFlatThroughput5000ScanRoot {
        $packagePath = Resolve-SapwoodFlatDir5000Package -FixturesRoot $fixturesRoot
        return Resolve-SapwoodHeadlessRootPath -RootPath $packagePath
    }

    function Test-SapwoodBatchCountsExtensionRollupIncluded {
        param($Batch)

        if ($null -eq $Batch -or $null -eq $Batch.Counts) {
            return $false
        }

        if (-not $Batch.Counts.ContainsKey('ExtensionRollupIncluded')) {
            return $false
        }

        return [bool]$Batch.Counts['ExtensionRollupIncluded']
    }
}

Describe 'Extension rollup batch publish cadence' {
    It 'includes rollup on heap throttle batches and final batch only (5000-file fixture)' {
        $scanRoot = Get-SapwoodFlatThroughput5000ScanRoot
        $queue = New-SapwoodScanResultQueue
        $modelLists = @{}
        $cts = [System.Threading.CancellationTokenSource]::new()
        $session = $null
        $progressBatches = [System.Collections.Generic.List[object]]::new()

        try {
            $session = Start-SapwoodScanWorker -RootPath $scanRoot `
                -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

            $deadline = [DateTime]::UtcNow.AddMinutes(3)
            while ([DateTime]::UtcNow -lt $deadline) {
                $item = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 250
                if ($null -eq $item) {
                    continue
                }

                if ($item.PSObject.Properties['Kind'] -and $item.Kind -eq 'Terminal') {
                    break
                }

                $null = $progressBatches.Add($item)
            }

            Wait-SapwoodScanWorker -Session $session -TimeoutMilliseconds 60000
            $session = $null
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

        $progressBatches.Count | Should -BeGreaterThan 0

        [int] $heapBatchCount = 0
        [int] $rollupIncludedCount = 0
        foreach ($batch in $progressBatches) {
            if ($null -ne $batch.HeapSnapshot) {
                $heapBatchCount++
            }

            if (Test-SapwoodBatchCountsExtensionRollupIncluded -Batch $batch) {
                $rollupIncludedCount++
                $batch.Counts['ExtensionRollupBytes'] | Should -Not -Be $null
                $batch.Counts['ExtensionRollupCounts'] | Should -Not -Be $null
                $batch.Counts.ContainsKey('ExtensionRollupTruncated') | Should -Be $true
            }
            else {
                $batch.Counts.ContainsKey('ExtensionRollupBytes') | Should -Be $false
            }
        }

        $rollupIncludedCount | Should -BeGreaterThan 0
        ($rollupIncludedCount -le ($heapBatchCount + 1)) | Should -Be $true

        $lastBatch = $progressBatches[$progressBatches.Count - 1]
        Test-SapwoodBatchCountsExtensionRollupIncluded -Batch $lastBatch | Should -Be $true
        [int]$lastBatch.Counts['ExtensionRollupCounts']['bin'] | Should -Be 5000
    }

    It 'clones rollup dictionaries into batch Counts (not live worker references)' {
        $state = @{}
        Initialize-SapwoodWorkerExtensionRollup -WorkerState $state
        Add-SapwoodExtensionRollupFile -WorkerState $state -FileName 'a.txt' -LogicalBytes 10L

        $counts = @{ FileCount = 1 }
        Add-SapwoodExtensionRollupToBatchCounts -Counts $counts -WorkerState $state -IncludeExtensionRollup $true
        $counts['ExtensionRollupIncluded'] | Should -Be $true
        [long]$counts['ExtensionRollupBytes']['txt'] | Should -Be 10L

        $state.ExtensionRollupBytes['txt'] = 99L
        [long]$counts['ExtensionRollupBytes']['txt'] | Should -Be 10L
    }
}

Describe 'Headless JSON extension rollup' {
    It 'includes extension rollup maps and flags in the summary' {
        $scanRoot = Get-SapwoodFlatThroughput5000ScanRoot
        $scanResult = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $scanResult.ExtensionRollupIncluded | Should -Be $true
        $scanResult.ExtensionRollupBytes | Should -Not -Be $null
        [int]$scanResult.ExtensionRollupCounts['bin'] | Should -Be 5000

        $summary = New-SapwoodHeadlessScanResultSummary -ScanResult $scanResult -ScanGuid ([guid]::NewGuid().ToString())
        $summary['extensionRollupIncluded'] | Should -Be $true
        $summary['extensionRollupCounts']['bin'] | Should -Be 5000
        $summary.ContainsKey('extensionRollupBytes') | Should -Be $true

        $json = $summary | ConvertTo-Json -Compress
        $json | Should -Match 'extensionRollupIncluded'
        $json | Should -Match 'extensionRollupCounts'
        $json | Should -Match 'extensionRollupBytes'
    }
}

Describe 'UI extension rollup model swap' {
    It 'replaces UiExtensionRollup only when ExtensionRollupIncluded is true' {
        Invoke-SapwoodPreflight -TestOverride @{
            SkipStaCheck = $true
            SkipWpfLoad  = $false
        }

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $seedBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $seedBytes['seed'] = 1L
        $seedCounts = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        $seedCounts['seed'] = 1
        $ctx.UiExtensionRollupBytes = $seedBytes
        $ctx.UiExtensionRollupCounts = $seedCounts
        $ctx.UiExtensionRollupTruncated = $false

        Update-SapwoodUiExtensionRollupFromCounts -Window $window -Counts @{
            ExtensionRollupIncluded = $false
        }
        [long]$ctx.UiExtensionRollupBytes['seed'] | Should -Be 1L

        $publishedBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $publishedBytes['bin'] = 5000L
        $publishedCounts = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        $publishedCounts['bin'] = 5000

        Update-SapwoodUiExtensionRollupFromCounts -Window $window -Counts @{
            ExtensionRollupIncluded  = $true
            ExtensionRollupTruncated = $false
            ExtensionRollupBytes     = $publishedBytes
            ExtensionRollupCounts    = $publishedCounts
        }

        $ctx.UiExtensionRollupBytes.ContainsKey('seed') | Should -Be $false
        [long]$ctx.UiExtensionRollupBytes['bin'] | Should -Be 5000L
        [int]$ctx.UiExtensionRollupCounts['bin'] | Should -Be 5000
    }
}
