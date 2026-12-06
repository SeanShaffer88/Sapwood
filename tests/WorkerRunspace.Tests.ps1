BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    $setupScript = Join-Path $PSScriptRoot 'fixtures/standard-tree/Setup-StandardTreeFixture.ps1'
    $fixtureInfo = & $setupScript

    function Get-SapwoodWorkerRunspaceCount {
        @(Get-Runspace | Where-Object { $_.Name -eq 'SapwoodScanWorker' }).Count
    }
}

Describe 'Sapwood MTA scan worker runspace' {
    It 'drains to Completed and leaves no worker runspaces after three runs' {
        $runspacesBefore = @(Get-Runspace).Count
        $workerScript = $script:SapwoodScanWorkerScript
        ($workerScript -match 'PresentationFramework|DispatcherTimer|System\.Windows') | Should -Be $false

        1..3 | ForEach-Object {
            $queue = New-SapwoodScanResultQueue
            $cts = [System.Threading.CancellationTokenSource]::new()
            $modelLists = @{}
            $session = $null
            try {
                $session = Start-SapwoodScanWorker -RootPath $fixtureInfo.TreeRoot `
                    -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                    -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

                $session.Runspace.ApartmentState | Should -Be ([System.Threading.ApartmentState]::MTA)
                $session.Runspace.ThreadOptions | Should -Be ([System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread)

                $terminal = $null
                $deadline = [DateTime]::UtcNow.AddSeconds(30)
                while ([DateTime]::UtcNow -lt $deadline) {
                    $item = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 250
                    if ($null -eq $item) {
                        continue
                    }

                    $kind = $item.PSObject.Properties['Kind']
                    if ($null -ne $kind -and $item.Kind -eq 'Terminal') {
                        $terminal = $item
                        break
                    }
                }

                $null -eq $terminal | Should -Be $false
                $terminal.ScanState | Should -Be $script:SapwoodScanState_Completed
                $modelLists['FileNames'].Count | Should -Be $fixtureInfo.FileCount

                $output = Wait-SapwoodScanWorker -Session $session -TimeoutMilliseconds 15000
                $session = $null
                $output[-1].ScanState | Should -Be $script:SapwoodScanState_Completed
                (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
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

        (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
        @(Get-Runspace).Count | Should -Be $runspacesBefore
    }
}
