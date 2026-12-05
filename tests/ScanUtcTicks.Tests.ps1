BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    $setupScript = Join-Path $PSScriptRoot 'fixtures/standard-tree/Setup-StandardTreeFixture.ps1'
    $fixtureInfo = & $setupScript
}

Describe 'Headless scan UTC tick fields' {
    It 'includes scanStartedUtcTicks and scanFinishedUtcTicks in JSON summary after a complete scan' {
        $scanResult = Invoke-SapwoodHeadlessScan -RootPath $fixtureInfo.TreeRoot
        $scanResult.ScanState | Should -Be $script:SapwoodScanState_Completed

        [long] $startTicks = [long]$scanResult.ScanStartedUtcTicks
        [long] $finishTicks = [long]$scanResult.ScanFinishedUtcTicks
        $startTicks | Should -BeGreaterThan 0
        $finishTicks | Should -BeGreaterThan 0
        ($finishTicks -ge $startTicks) | Should -Be $true

        $summary = New-SapwoodHeadlessScanResultSummary -ScanResult $scanResult -ScanGuid ([guid]::NewGuid().ToString())
        $summary.ContainsKey('scanStartedUtcTicks') | Should -Be $true
        $summary.ContainsKey('scanFinishedUtcTicks') | Should -Be $true
        [long]$summary['scanStartedUtcTicks'] | Should -Be $startTicks
        [long]$summary['scanFinishedUtcTicks'] | Should -Be $finishTicks

        $json = $summary | ConvertTo-Json -Compress
        $json | Should -Match 'scanStartedUtcTicks'
        $json | Should -Match 'scanFinishedUtcTicks'
    }
}

Describe 'MTA worker terminal UTC finish tick' {
    It 'carries ScanFinishedUtcTicks on the terminal batch' {
        $queue = New-SapwoodScanResultQueue
        $cts = [System.Threading.CancellationTokenSource]::new()
        $modelLists = @{}
        $session = $null
        try {
            $session = Start-SapwoodScanWorker -RootPath $fixtureInfo.TreeRoot `
                -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

            $terminal = $null
            $deadline = [DateTime]::UtcNow.AddSeconds(30)
            while ([DateTime]::UtcNow -lt $deadline) {
                $item = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 250
                if ($null -eq $item) {
                    continue
                }

                if ($null -ne $item.PSObject.Properties['Kind'] -and $item.Kind -eq 'Terminal') {
                    $terminal = $item
                    break
                }
            }

            $null -eq $terminal | Should -Be $false
            [long] $finishTicks = [long]$terminal.ScanFinishedUtcTicks
            $finishTicks | Should -BeGreaterThan 0

            $output = Wait-SapwoodScanWorker -Session $session -TimeoutMilliseconds 15000
            $session = $null
            [long]$output[-1].ScanFinishedUtcTicks | Should -Be $finishTicks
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
