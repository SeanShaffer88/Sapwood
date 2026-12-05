BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    class SapwoodTestIndexedListProbe {
        [object] $Inner
        [int] $ReadCount

        SapwoodTestIndexedListProbe([object] $inner) {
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

    function New-SapwoodFolderDetailsChildFixtureLists {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $model.FolderSubtreeLogicalBytes[0] = [long](500 * 1024)

        for ($i = 0; $i -lt 500; $i++) {
            $null = AddFile -Model $model -Name ('root-file{0:D3}' -f $i) -ParentFolderIndex 0 `
                -LogicalBytes ([long](500 - $i)) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
                -UtcTicks ([long]0) -Flags ([byte]0)
        }

        $emptyChild = AddFolder -Model $model -Name 'empty-child' -ParentIndex 0
        $model.FolderOwnFileStartIndices[0] = 0
        $model.FolderOwnFileCounts[0] = 500
        $model.FolderChildFolderStartIndices[0] = $emptyChild
        $model.FolderChildFolderCounts[0] = 1
        $model.FolderOwnFileStartIndices[$emptyChild] = 500
        $model.FolderOwnFileCounts[$emptyChild] = 0
        $model.FolderChildFolderStartIndices[$emptyChild] = $model.FolderNames.Count
        $model.FolderChildFolderCounts[$emptyChild] = 0

        return @{
            Lists            = Copy-SapwoodCompactModelLists -Source $model
            EmptyChildIndex  = $emptyChild
        }
    }
}

Describe 'Folder details grid slice ranges' {
    It 'does not full-walk parent-index lists for an empty child folder selection' {
        $fixture = New-SapwoodFolderDetailsChildFixtureLists
        $lists = $fixture.Lists
        $emptyChildIndex = [int]$fixture.EmptyChildIndex

        $fileParentProbe = [SapwoodTestIndexedListProbe]::new($lists.FileParentFolderIndices)
        $folderParentProbe = [SapwoodTestIndexedListProbe]::new($lists.FolderParentIndices)
        $lists.FileParentFolderIndices = $fileParentProbe
        $lists.FolderParentIndices = $folderParentProbe

        $rows = Get-SapwoodFolderDetailsGridRows -ModelLists $lists -SelectedFolderIndex $emptyChildIndex
        $signature = Get-SapwoodFolderDetailsGridSignature -ModelLists $lists -SelectedFolderIndex $emptyChildIndex

        $rows.Count | Should -Be 0
        $signature | Should -Be ([string]$emptyChildIndex)
        $fileParentProbe.ReadCount | Should -BeLessThan 5
        $folderParentProbe.ReadCount | Should -BeLessThan 5
    }

    It 'does not read file or folder row index 0 when the selected folder has zero own files and children' {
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

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $fileNameProbe = [SapwoodTestIndexedListProbe]::new($lists.FileNames)
        $lists.FileNames = $fileNameProbe

        $null = Get-SapwoodFolderDetailsGridRows -ModelLists $lists -SelectedFolderIndex $emptyChild
        $null = Get-SapwoodFolderDetailsGridSignature -ModelLists $lists -SelectedFolderIndex $emptyChild

        $fileNameProbe.ReadCount | Should -Be 0
    }
}
