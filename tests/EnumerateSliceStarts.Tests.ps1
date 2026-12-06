BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')
    . (Join-Path $fixturesRoot 'Common-SliceInvariantHelpers.ps1')
}

Describe 'enumerate slice start indices' {
    $fixture = $null

    BeforeAll {
        $scriptPath = Join-Path $repoRoot 'Sapwood.ps1'
        $script:ProductionScriptText = Get-Content -LiteralPath $scriptPath -Raw -Encoding utf8
    }

    BeforeEach {
        $fixture = New-SapwoodInterleavedSliceFixture
    }

    AfterEach {
        if ($null -ne $fixture) {
            Remove-SapwoodInterleavedSliceFixture -RootPath $fixture.RootPath
            $fixture = $null
        }
    }

    It 'records parent slices at enumerate start for the interleaved fixture' {
        $capture = @{
            RootEnumerateStartObserved     = $false
            ChildFolderIndex               = -1
            ParentOwnStartWhenChildOpens   = -1
            ParentChildStartWhenChildOpens = -1
            ParentFileCountWhenChildOpens  = -1
        }
        $scanModel = New-SapwoodCompactModel -RootFolderName $fixture.RootPath

        $result = Invoke-SapwoodScanTraversal -RootPath $fixture.RootPath -Model $scanModel -OnFolderEnumerateStarted {
            param([int] $FolderIndex)
            if ($FolderIndex -eq 0) {
                [int]$scanModel.FolderOwnFileStartIndices[0] | Should -Be 0
                [int]$scanModel.FolderChildFolderStartIndices[0] | Should -Be 1
                $scanModel.FileNames.Count | Should -Be 0
                $capture.RootEnumerateStartObserved = $true
                return
            }

            if ($capture.ChildFolderIndex -lt 0) {
                $capture.ChildFolderIndex = $FolderIndex
                $capture.ParentOwnStartWhenChildOpens = [int]$scanModel.FolderOwnFileStartIndices[0]
                $capture.ParentChildStartWhenChildOpens = [int]$scanModel.FolderChildFolderStartIndices[0]
                $capture.ParentFileCountWhenChildOpens = $scanModel.FileNames.Count
            }
        }

        $model = $result.Model
        $capture.RootEnumerateStartObserved | Should -Be $true
        $childFolderIndex = [int]$capture.ChildFolderIndex
        $childFolderIndex | Should -BeGreaterThan 0
        [int]$capture.ParentOwnStartWhenChildOpens | Should -Be 0
        [int]$capture.ParentChildStartWhenChildOpens | Should -Be 1

        [int]$model.FolderOwnFileStartIndices[0] | Should -Be 0
        [int]$model.FolderOwnFileCounts[0] | Should -Be 2
        [int]$model.FolderChildFolderStartIndices[0] | Should -Be 1
        [int]$model.FolderChildFolderCounts[0] | Should -Be 1

        $ownStart = [int]$model.FolderOwnFileStartIndices[0]
        $ownCount = [int]$model.FolderOwnFileCounts[0]
        for ($i = $ownStart; $i -lt ($ownStart + $ownCount); $i++) {
            [int]$model.FileParentFolderIndices[$i] | Should -Be 0
            ($model.FileNames[$i] -eq 'a-file' -or $model.FileNames[$i] -eq 'z-file') | Should -Be $true
        }

        $childFileIndex = -1
        for ($i = 0; $i -lt $model.FileNames.Count; $i++) {
            if ($model.FileNames[$i] -eq 'child-file') {
                $childFileIndex = $i
                break
            }
        }

        $childFileIndex | Should -BeGreaterThan -1
        ($childFileIndex -ge $ownStart -and $childFileIndex -lt ($ownStart + $ownCount)) | Should -Be $false

        $childSliceStart = [int]$model.FolderChildFolderStartIndices[0]
        $childSliceCount = [int]$model.FolderChildFolderCounts[0]
        $grandchildIndex = -1
        for ($i = 0; $i -lt $model.FolderNames.Count; $i++) {
            if ($model.FolderNames[$i] -eq $fixture.GrandchildName) {
                $grandchildIndex = $i
                break
            }
        }

        $grandchildIndex | Should -BeGreaterThan 0
        ($grandchildIndex -ge $childSliceStart -and $grandchildIndex -lt ($childSliceStart + $childSliceCount)) | Should -Be $false
        [int]$model.FolderParentIndices[$grandchildIndex] | Should -Be $childFolderIndex
    }

    It 'does not use Sort-Object on the scan traversal hot path' {
        $traversalText = Get-SapwoodScriptFunctionText -FunctionName 'Invoke-SapwoodScanTraversal' `
            -ScriptText $script:ProductionScriptText
        $traversalText | Should -Not -Match '(?i)\bSort-Object\b'
    }

    It 'worker enumerate-start hook updates PendingFolders and OpenFolderIndex' {
        $queue = New-SapwoodScanResultQueue
        $modelLists = @{}
        $cts = [System.Threading.CancellationTokenSource]::new()
        $session = $null
        $sawRootEnumerateUpdate = $false

        try {
            $session = Start-SapwoodScanWorker -RootPath $fixture.RootPath `
                -ResultQueue $queue -CancellationToken $cts.Token -ModelLists $modelLists `
                -AllocationCapability $false -MaxFileRecords 2000000 -MaxWorkingSetMiB 1536

            $deadline = [DateTime]::UtcNow.AddSeconds(30)
            while ([DateTime]::UtcNow -lt $deadline) {
                $item = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 250
                if ($null -eq $item) {
                    continue
                }

                if ($item.PSObject.Properties['Kind'] -and $item.Kind -eq 'Terminal') {
                    break
                }

                if ($null -ne $item.FolderIndexUpdates -and $item.FolderIndexUpdates -contains 0) {
                    $sawRootEnumerateUpdate = $true
                    break
                }
            }

            $sawRootEnumerateUpdate | Should -Be $true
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
}
