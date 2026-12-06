BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')
}

Describe 'compact model slice lists' {
    It 'initializes parallel slice lists on New-SapwoodCompactModel and AddFolder' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $model.FolderOwnFileStartIndices.Count | Should -Be 1
        $model.FolderChildFolderStartIndices.Count | Should -Be 1
        $model.FolderChildFolderCounts.Count | Should -Be 1
        $model.FolderChildFolderCounts[0] | Should -Be 0

        $null = AddFolder -Model $model -Name 'a' -ParentIndex 0
        $null = AddFolder -Model $model -Name 'b' -ParentIndex 0
        $child = AddFolder -Model $model -Name 'c' -ParentIndex 1

        GetFolderCount -Model $model | Should -Be 4
        $model.FolderOwnFileStartIndices.Count | Should -Be 4
        $model.FolderChildFolderStartIndices.Count | Should -Be 4
        $model.FolderChildFolderCounts.Count | Should -Be 4
        $model.FolderChildFolderCounts[0] | Should -Be 2
        $model.FolderChildFolderCounts[1] | Should -Be 1
        $model.FolderChildFolderCounts[$child] | Should -Be 0
    }

    It 'clones slice lists via Copy-SapwoodCompactModelLists' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $lists = Copy-SapwoodCompactModelLists -Source $model

        $lists.FolderOwnFileStartIndices.Count | Should -Be 2
        $lists.FolderChildFolderStartIndices.Count | Should -Be 2
        $lists.FolderChildFolderCounts.Count | Should -Be 2
        [int]$lists.FolderChildFolderCounts[0] | Should -Be 1
        [object]::ReferenceEquals($lists.FolderChildFolderCounts, $model.FolderChildFolderCounts) | Should -Be $false
    }

    It 'after a tiny headless scan, slice list lengths match folder count and child counts match parent walk' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $info = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $model = $result.Model
        $model | Should -Not -Be $null

        function Assert-SapwoodSliceListsMatchBruteForceParentWalk {
            param(
                [Parameter(Mandatory)]
                $ScanModel
            )

            [int] $folderCount = $ScanModel.FolderNames.Count
            $ScanModel.FolderOwnFileStartIndices.Count | Should -Be $folderCount
            $ScanModel.FolderChildFolderStartIndices.Count | Should -Be $folderCount
            $ScanModel.FolderChildFolderCounts.Count | Should -Be $folderCount

            for ($folderIndex = 0; $folderIndex -lt $folderCount; $folderIndex++) {
                [int] $expectedChildren = 0
                for ($candidate = 0; $candidate -lt $folderCount; $candidate++) {
                    if ([int]$ScanModel.FolderParentIndices[$candidate] -eq $folderIndex) {
                        $expectedChildren++
                    }
                }

                [int]$ScanModel.FolderChildFolderCounts[$folderIndex] | Should -Be $expectedChildren
            }
        }

        Assert-SapwoodSliceListsMatchBruteForceParentWalk -ScanModel $model
    }
}
