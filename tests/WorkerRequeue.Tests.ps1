BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-WorkerRequeueHelpers.ps1')
}

Describe 'worker folder requeue batches' {
    $fixture = $null

    AfterEach {
        if ($null -ne $fixture) {
            Remove-SapwoodRequeueBatchFixture -RootPath $fixture.RootPath
            $fixture = $null
        }
    }

    It 'includes the open folder index while a child directory is still enumerating' {
        $fixture = New-SapwoodRequeueBatchFixture -ChildFileCount 400
        $queue = New-SapwoodScanResultQueue
        $modelLists = @{}
        $cts = [System.Threading.CancellationTokenSource]::new()
        $session = $null
        $childFolderIndex = -1
        $sawOpenChildDuringEnumerate = $false

        try {
            $session = Start-SapwoodScanWorker -RootPath $fixture.RootPath `
                -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

            $deadline = [DateTime]::UtcNow.AddSeconds(45)
            while ([DateTime]::UtcNow -lt $deadline) {
                $item = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 250
                if ($null -eq $item) {
                    continue
                }

                if ($item.PSObject.Properties['Kind'] -and $item.Kind -eq 'Terminal') {
                    break
                }

                if ($null -eq $item.FolderIndexUpdates -or $item.FolderIndexUpdates.Count -lt 1) {
                    continue
                }

                if ($childFolderIndex -lt 0 -and $modelLists.ContainsKey('FolderNames')) {
                    for ($f = 0; $f -lt $modelLists.FolderNames.Count; $f++) {
                        if ($modelLists.FolderNames[$f] -eq $fixture.ChildFolderName) {
                            $childFolderIndex = $f
                            break
                        }
                    }
                }

                if ($childFolderIndex -gt 0 -and $item.FolderIndexUpdates -contains $childFolderIndex) {
                    if ($item.NewFileIndexCount -lt $fixture.ChildFileCount) {
                        $sawOpenChildDuringEnumerate = $true
                        break
                    }
                }
            }

            $sawOpenChildDuringEnumerate | Should -Be $true
            Wait-SapwoodScanWorker -Session $session -TimeoutMilliseconds 15000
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
    }

    It 'requeues closed child and parent folder indices after the child directory closes' {
        $fixture = New-SapwoodRequeueBatchFixture -ChildFileCount 12
        $queue = New-SapwoodScanResultQueue
        $modelLists = @{}
        $cts = [System.Threading.CancellationTokenSource]::new()
        $session = $null

        try {
            $session = Start-SapwoodScanWorker -RootPath $fixture.RootPath `
                -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

            $batches = Receive-SapwoodScanBatchesUntilTerminal -Queue $queue -Session $session
            $session = $null

            $childFolderIndex = -1
            for ($f = 0; $f -lt $modelLists.FolderNames.Count; $f++) {
                if ($modelLists.FolderNames[$f] -eq $fixture.ChildFolderName) {
                    $childFolderIndex = $f
                    break
                }
            }

            $childFolderIndex | Should -BeGreaterThan 0
            $sawParentAndChildTogether = $false
            foreach ($batch in $batches) {
                if ($null -eq $batch.FolderIndexUpdates) {
                    continue
                }

                $updates = @($batch.FolderIndexUpdates)
                if ($updates -contains $childFolderIndex -and $updates -contains 0) {
                    $sawParentAndChildTogether = $true
                    break
                }
            }

            $sawParentAndChildTogether | Should -Be $true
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
