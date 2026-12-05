BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')
    . (Join-Path $fixturesRoot 'Common-SliceInvariantHelpers.ps1')
    . (Join-Path $fixturesRoot 'Common-WorkerRequeueHelpers.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    class SapwoodAcceptanceIndexedListProbe {
        [object] $Inner
        [int] $ReadCount

        SapwoodAcceptanceIndexedListProbe([object] $inner) {
            $this.Inner = $inner
            $this.ReadCount = 0
        }

        [int] get_Count() {
            return $this.Inner.Count
        }

        [object] get_Item([int] $index) {
            $this.ReadCount++
            return $this.Inner[$index]
        }
    }

    function Get-SapwoodFolderIndexByName {
        param(
            $ModelLists,
            [string] $Name
        )

        for ($i = 0; $i -lt $ModelLists.FolderNames.Count; $i++) {
            if ([string]$ModelLists.FolderNames[$i] -eq $Name) {
                return $i
            }
        }

        return -1
    }

    function New-SapwoodCancelMidDirectoryRunspaceWorker {
        param(
            [Parameter(Mandatory)]
            [string] $RepoRoot,

            [Parameter(Mandatory)]
            [string] $TreeRoot,

            [Parameter(Mandatory)]
            [System.Threading.CancellationToken] $CancellationToken,

            [Parameter(Mandatory)]
            [System.Threading.ManualResetEventSlim] $ReachedTriggerEvent,

            [Parameter(Mandatory)]
            [System.Threading.ManualResetEventSlim] $CancelIssuedEvent,

            [Parameter(Mandatory)]
            [int] $TriggerEntry
        )

        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
        $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
        $runspace.Open()

        # Handshake: at TriggerEntry the worker signals the test and pauses until the test has issued
        # the cancel, so the request lands while a-big is still enumerating regardless of scan speed.
        $workerScript = @'
param($RepoRoot, $TreeRoot, $CancellationToken, $ReachedTriggerEvent, $CancelIssuedEvent, $TriggerEntry)
. (Join-Path $RepoRoot 'Sapwood.ps1')
$onEntryProcessed = {
    param([int] $EntriesProcessed, [string] $EntryPath)
    if ($EntriesProcessed -eq $TriggerEntry) {
        $ReachedTriggerEvent.Set()
        $null = $CancelIssuedEvent.Wait(5000)
    }
}
Invoke-SapwoodHeadlessScan -RootPath $TreeRoot -CancellationToken $CancellationToken -OnEntryProcessed $onEntryProcessed
'@

        $powershell = [powershell]::Create()
        $powershell.Runspace = $runspace
        $null = $powershell.AddScript($workerScript)
        $null = $powershell.AddArgument($RepoRoot)
        $null = $powershell.AddArgument($TreeRoot)
        $null = $powershell.AddArgument($CancellationToken)
        $null = $powershell.AddArgument($ReachedTriggerEvent)
        $null = $powershell.AddArgument($CancelIssuedEvent)
        $null = $powershell.AddArgument($TriggerEntry)

        $handle = $powershell.BeginInvoke()
        return [pscustomobject]@{
            Runspace   = $runspace
            PowerShell = $powershell
            Handle     = $handle
        }
    }

    function Complete-SapwoodCancelMidDirectoryRunspaceWorker {
        param(
            [Parameter(Mandatory)]
            $Worker,

            [Parameter(Mandatory)]
            [int] $TimeoutMilliseconds
        )

        $finished = $Worker.Handle.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)
        if (-not $finished) {
            $Worker.PowerShell.Stop()
            throw "Headless scan worker did not exit within $TimeoutMilliseconds ms."
        }

        $output = @($Worker.PowerShell.EndInvoke($Worker.Handle))
        $Worker.PowerShell.Dispose()
        $Worker.Runspace.Dispose()
        return $output
    }
}

Describe 'PRD section 15 slices and requeue acceptance' {
    BeforeAll {
        $scriptPath = Join-Path $repoRoot 'Sapwood.ps1'
        $script:ProductionScriptText = Get-Content -LiteralPath $scriptPath -Raw -Encoding utf8
    }

    It 'interleaved section-4 fixture satisfies slice invariants for parent, child, and grandchild' {
        $fixture = New-SapwoodInterleavedSliceFixture
        try {
            $result = Invoke-SapwoodHeadlessScan -RootPath $fixture.RootPath
            $model = $result.Model
            Assert-SapwoodReaderRangesMatchContiguousSlices -ScanModel $model

            $parentIndex = 0
            $childIndex = Get-SapwoodFolderIndexByName -ModelLists $model -Name $fixture.ChildDirName
            $grandchildIndex = Get-SapwoodFolderIndexByName -ModelLists $model -Name $fixture.GrandchildName

            $childIndex | Should -BeGreaterThan 0
            $grandchildIndex | Should -BeGreaterThan 0
            [int]$model.FolderParentIndices[$childIndex] | Should -Be $parentIndex
            [int]$model.FolderParentIndices[$grandchildIndex] | Should -Be $childIndex

            [int]$model.FolderOwnFileCounts[$parentIndex] | Should -Be 2
            [int]$model.FolderChildFolderCounts[$parentIndex] | Should -Be 1
            [int]$model.FolderOwnFileCounts[$childIndex] | Should -Be 1
            [int]$model.FolderChildFolderCounts[$childIndex] | Should -Be 1
            [int]$model.FolderOwnFileCounts[$grandchildIndex] | Should -Be 0
            [int]$model.FolderChildFolderCounts[$grandchildIndex] | Should -Be 0
        }
        finally {
            Remove-SapwoodInterleavedSliceFixture -RootPath $fixture.RootPath
        }
    }

    It 'empty folder has zero own and child counts and Folder Details does not walk parent-index lists' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFile -Model $model -Name 'only-root.dat' -ParentFolderIndex 0 `
            -LogicalBytes ([long]100) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)
        $emptyChild = AddFolder -Model $model -Name 'leaf' -ParentIndex 0
        $model.FolderOwnFileStartIndices[0] = 0
        $model.FolderOwnFileCounts[0] = 1
        $model.FolderChildFolderStartIndices[0] = $emptyChild
        $model.FolderChildFolderCounts[0] = 1
        $model.FolderOwnFileStartIndices[$emptyChild] = 1
        $model.FolderOwnFileCounts[$emptyChild] = 0
        $model.FolderChildFolderStartIndices[$emptyChild] = $model.FolderNames.Count
        $model.FolderChildFolderCounts[$emptyChild] = 0

        [int]$model.FolderOwnFileCounts[$emptyChild] | Should -Be 0
        [int]$model.FolderChildFolderCounts[$emptyChild] | Should -Be 0

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $fileParentProbe = [SapwoodAcceptanceIndexedListProbe]::new($lists.FileParentFolderIndices)
        $folderParentProbe = [SapwoodAcceptanceIndexedListProbe]::new($lists.FolderParentIndices)
        $lists.FileParentFolderIndices = $fileParentProbe
        $lists.FolderParentIndices = $folderParentProbe

        $rows = Get-SapwoodFolderDetailsGridRows -ModelLists $lists -SelectedFolderIndex $emptyChild
        $rows.Count | Should -Be 0
        $fileParentProbe.ReadCount | Should -BeLessThan 5
        $folderParentProbe.ReadCount | Should -BeLessThan 5
    }

    It 'cancel mid-directory keeps partial slices aligned with records and closed siblings still satisfy invariants' {
        $fixture = New-SapwoodCancelMidDirectorySliceFixture -BigChildFileCount 4000
        $cts = $null
        $maxWallMs = 8000
        # Root yields 2 directories, z-sibling-done is traversed first (1 file), so entry 1000 is deep inside a-big.
        $triggerEntry = 1000
        $reachedTrigger = [System.Threading.ManualResetEventSlim]::new($false)
        $cancelIssued = [System.Threading.ManualResetEventSlim]::new($false)

        try {
            $cts = [System.Threading.CancellationTokenSource]::new()
            $worker = New-SapwoodCancelMidDirectoryRunspaceWorker -RepoRoot $repoRoot `
                -TreeRoot $fixture.RootPath -CancellationToken $cts.Token `
                -ReachedTriggerEvent $reachedTrigger -CancelIssuedEvent $cancelIssued -TriggerEntry $triggerEntry

            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $reachedTrigger.Wait($maxWallMs) | Should -Be $true
            $worker.Handle.IsCompleted | Should -Be $false

            $cts.Cancel()
            $cancelIssued.Set()
            $remainingMs = [Math]::Max(1, $maxWallMs - [int]$stopwatch.ElapsedMilliseconds)
            $scanOutput = Complete-SapwoodCancelMidDirectoryRunspaceWorker -Worker $worker -TimeoutMilliseconds $remainingMs
            $stopwatch.Stop()

            $result = $scanOutput | Select-Object -Last 1
            $result.ScanState | Should -Be $script:SapwoodScanState_CancelledPartial
            $result.EntriesProcessed | Should -BeGreaterThan 0
            $result.EntriesProcessed | Should -BeLessThan ($fixture.BigChildFileCount + 2)

            $model = $result.Model
            Assert-SapwoodReaderRangesMatchContiguousSlices -ScanModel $model

            $siblingIndex = Get-SapwoodFolderIndexByName -ModelLists $model -Name $fixture.SiblingFolderName
            $siblingIndex | Should -BeGreaterThan 0
            [int]$model.FolderOwnFileCounts[$siblingIndex] | Should -Be 1
            [int]$model.FolderChildFolderCounts[$siblingIndex] | Should -Be 0

            $bigIndex = Get-SapwoodFolderIndexByName -ModelLists $model -Name $fixture.BigChildFolderName
            $bigIndex | Should -BeGreaterThan 0
            [int]$model.FolderOwnFileCounts[$bigIndex] | Should -BeGreaterThan 0
            [int]$model.FolderOwnFileCounts[$bigIndex] | Should -BeLessThan $fixture.BigChildFileCount
        }
        finally {
            $cancelIssued.Set()
            if ($null -ne $cts) {
                $cts.Dispose()
            }

            $reachedTrigger.Dispose()
            $cancelIssued.Dispose()

            Remove-SapwoodCancelMidDirectorySliceFixture -RootPath $fixture.RootPath
        }
    }

    It 'reader rule returns only the synced own-file run when UI file lists lag worker counts' {
        $worker = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFile -Model $worker -Name 'a-file' -ParentFolderIndex 0 -LogicalBytes 1 -UtcTicks 1 -Flags 0
        $null = AddFile -Model $worker -Name 'z-file' -ParentFolderIndex 0 -LogicalBytes 2 -UtcTicks 2 -Flags 0
        $worker.FolderOwnFileStartIndices[0] = 0
        $worker.FolderOwnFileCounts[0] = 2

        $ui = Copy-SapwoodCompactModelLists -Source $worker
        $ui.FileNames.RemoveAt(1)
        $ui.FileParentFolderIndices.RemoveAt(1)
        $ui.FileLogicalBytes.RemoveAt(1)
        $ui.FileAllocatedBytes.RemoveAt(1)
        $ui.FileUtcTicks.RemoveAt(1)
        $ui.FileFlagsBytes.RemoveAt(1)

        $range = Get-SapwoodOwnFileRange -ModelLists $ui -FolderIndex 0
        [int]$range[0] | Should -Be 0
        [int]$range[1] | Should -Be 1
    }

    It 'Get-SapwoodImmediateChildFolderIndices matches legacy fixture order and does not use Sort-Object' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $null = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')
        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $lists = Copy-SapwoodCompactModelLists -Source $result.Model

        $childText = Get-SapwoodScriptFunctionText -FunctionName 'Get-SapwoodImmediateChildFolderIndices' `
            -ScriptText $script:ProductionScriptText
        $childText | Should -Not -Match '(?i)\bSort-Object\b'

        for ($parentIndex = 0; $parentIndex -lt $lists.FolderNames.Count; $parentIndex++) {
            $childRange = Get-SapwoodChildFolderRange -ModelLists $lists -FolderIndex $parentIndex
            [int] $childStart = $childRange[0]
            [int] $childLength = $childRange[1]
            if ($childLength -le 0) {
                continue
            }

            $expected = [System.Collections.Generic.List[int]]::new()
            for ($offset = 0; $offset -lt $childLength; $offset++) {
                $null = $expected.Add($childStart + $offset)
            }

            $names = $lists.FolderNames
            $bytes = $lists.FolderSubtreeLogicalBytes
            $comparison = [System.Comparison[int]] {
                param([int] $leftIndex, [int] $rightIndex)

                [long] $leftBytes = [long]$bytes[$leftIndex]
                [long] $rightBytes = [long]$bytes[$rightIndex]
                if ($leftBytes -gt $rightBytes) { return -1 }
                if ($leftBytes -lt $rightBytes) { return 1 }
                return [System.StringComparer]::Ordinal.Compare([string]$names[$leftIndex], [string]$names[$rightIndex])
            }

            $sorted = $expected.ToArray()
            [System.Array]::Sort($sorted, $comparison)
            $actual = @(Get-SapwoodImmediateChildFolderIndices -ModelLists $lists -ParentIndex $parentIndex)
            $actual | Should -Be $sorted
        }
    }
}

Describe 'PRD section 15 worker requeue batch acceptance' {
    $fixture = $null

    AfterEach {
        if ($null -ne $fixture) {
            Remove-SapwoodRequeueBatchFixture -RootPath $fixture.RootPath
            $fixture = $null
        }
    }

    It 'batch emitted while a directory is open includes that directory index in FolderIndexUpdates' {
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
                    $childFolderIndex = Get-SapwoodFolderIndexByName -ModelLists $modelLists -Name $fixture.ChildFolderName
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

    It 'batch emitted after a child directory closes includes closed child and parent indices in FolderIndexUpdates' {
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

            $childFolderIndex = Get-SapwoodFolderIndexByName -ModelLists $modelLists -Name $fixture.ChildFolderName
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
