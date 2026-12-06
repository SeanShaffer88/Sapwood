BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')
    . (Join-Path $fixturesRoot 'Common-SliceInvariantHelpers.ps1')
}

Describe 'slice range helpers (reader rule)' {
    It 'returns only the synced contiguous own-file run when UI lists lag worker counts' {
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

        $ui.FileNames.Count | Should -Be 1
        [int]$ui.FolderOwnFileCounts[0] | Should -Be 2

        $range = Get-SapwoodOwnFileRange -ModelLists $ui -FolderIndex 0
        [int]$range[0] | Should -Be 0
        [int]$range[1] | Should -Be 1
    }

    It 'returns only the synced contiguous child-folder run when UI folder lists lag worker counts' {
        $worker = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFolder -Model $worker -Name 'child-a' -ParentIndex 0
        $null = AddFolder -Model $worker -Name 'child-b' -ParentIndex 0
        $worker.FolderChildFolderStartIndices[0] = 1
        $worker.FolderChildFolderCounts[0] = 2

        $ui = Copy-SapwoodCompactModelLists -Source $worker
        $ui.FolderNames.RemoveAt(2)
        $ui.FolderParentIndices.RemoveAt(2)
        $ui.FolderOwnLogicalBytes.RemoveAt(2)
        $ui.FolderSubtreeLogicalBytes.RemoveAt(2)
        $ui.FolderOwnFileCounts.RemoveAt(2)
        $ui.FolderOwnFileStartIndices.RemoveAt(2)
        $ui.FolderChildFolderStartIndices.RemoveAt(2)
        $ui.FolderChildFolderCounts.RemoveAt(2)
        $ui.FolderSubtreeFileCounts.RemoveAt(2)
        $ui.FolderSubtreeFolderCounts.RemoveAt(2)
        $ui.FolderCompressedSparseCounts.RemoveAt(2)
        $ui.FolderStatusBytes.RemoveAt(2)

        $ui.FolderNames.Count | Should -Be 2
        [int]$ui.FolderChildFolderCounts[0] | Should -Be 2

        $range = Get-SapwoodChildFolderRange -ModelLists $ui -FolderIndex 0
        [int]$range[0] | Should -Be 1
        [int]$range[1] | Should -Be 1
    }

    It 'after a headless standard-tree scan, reader ranges match contiguous parent-index slices' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $null = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        Assert-SapwoodReaderRangesMatchContiguousSlices -ScanModel $result.Model
    }
}
