BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Get-SapwoodTestLogicalByteSum {
        param(
            [Parameter(Mandatory)]
            [System.Collections.Generic.List[long]] $Values
        )

        [long] $sum = 0L
        for ($i = 0; $i -lt $Values.Count; $i++) {
            $sum += $Values[$i]
        }

        return $sum
    }
}

Describe 'New-SapwoodCompactModel' {
    It 'starts with root folder at index 0 and empty file store' {
        $model = New-SapwoodCompactModel -RootFolderName 'scan-root'
        GetFolderCount -Model $model | Should -Be 1
        GetFileCount -Model $model | Should -Be 0
        $model.FolderNames[0] | Should -Be 'scan-root'
        $model.FolderParentIndices[0] | Should -Be $script:SapwoodCompactRootParentIndex
        (Test-SapwoodFolderIndex -Model $model -Index 0) | Should -Be $true
    }
}

Describe 'AddFolder chain' {
    It 'assigns sequential indices and parent links' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $childA = AddFolder -Model $model -Name 'a' -ParentIndex 0
        $childB = AddFolder -Model $model -Name 'b' -ParentIndex $childA

        $childA | Should -Be 1
        $childB | Should -Be 2
        GetFolderCount -Model $model | Should -Be 3
        $model.FolderParentIndices[1] | Should -Be 0
        $model.FolderParentIndices[2] | Should -Be 1
        $model.FolderNames[2] | Should -Be 'b'
    }

    It 'rejects invalid parent index' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        { AddFolder -Model $model -Name 'orphan' -ParentIndex 5 } | Should -Throw
    }
}

Describe 'AddFile' {
    It 'records parent folder index and optional allocated bytes' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $folder = AddFolder -Model $model -Name 'docs' -ParentIndex 0
        $ticks = [DateTime]::UtcNow.Ticks

        $fileWithAlloc = AddFile -Model $model -Name 'a.txt' -ParentFolderIndex $folder `
            -LogicalBytes 100L -AllocatedBytes 64L -UtcTicks $ticks -Flags 0x01
        $fileNoAlloc = AddFile -Model $model -Name 'b.txt' -ParentFolderIndex $folder `
            -LogicalBytes 200L -UtcTicks $ticks -Flags 0x00

        $fileWithAlloc | Should -Be 0
        $fileNoAlloc | Should -Be 1
        $model.FileParentFolderIndices[0] | Should -Be $folder
        $model.FileLogicalBytes[0] | Should -Be 100L
        $model.FileAllocatedBytes[0] | Should -Be 64L
        $model.FileAllocatedBytes[1] | Should -Be $script:SapwoodAllocatedBytesUnknown
        (Test-SapwoodFileIndex -Model $model -Index 1) | Should -Be $true
        (Test-SapwoodFileIndex -Model $model -Index 2) | Should -Be $false
    }
}

Describe 'long field aggregation' {
    It 'keeps [long] when summing logical bytes in a test helper' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $folder = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $ticks = 1L

        $half = [long]2147483648
        $null = AddFile -Model $model -Name 'large.bin' -ParentFolderIndex $folder `
            -LogicalBytes $half -UtcTicks $ticks -Flags 0
        $null = AddFile -Model $model -Name 'tiny.bin' -ParentFolderIndex $folder `
            -LogicalBytes $half -UtcTicks $ticks -Flags 0

        $sum = Get-SapwoodTestLogicalByteSum -Values $model.FileLogicalBytes
        $sum.GetType().FullName | Should -Be 'System.Int64'
        $sum | Should -Be 4294967296L
    }
}
