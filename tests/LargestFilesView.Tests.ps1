BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-LargestFilesViewTestFixture {
        param(
            [Parameter(Mandatory)]
            [long[]] $LogicalSizes,

            [string[]] $Names
        )

        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $sub = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $model.FolderSubtreeLogicalBytes[0] = [long]($LogicalSizes | Measure-Object -Maximum).Maximum
        $model.FolderSubtreeLogicalBytes[$sub] = [long]($LogicalSizes | Measure-Object -Maximum).Maximum

        $ticks = 1L
        $indices = [System.Collections.Generic.List[int]]::new()

        for ($i = 0; $i -lt $LogicalSizes.Count; $i++) {
            $name = if ($null -ne $Names -and $i -lt $Names.Count) {
                $Names[$i]
            }
            else {
                ('file{0}.bin' -f $i)
            }

            $fileIndex = AddFile -Model $model -Name $name -ParentFolderIndex $sub `
                -LogicalBytes $LogicalSizes[$i] -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
                -UtcTicks $ticks -Flags ([byte]0)
            $null = $indices.Add($fileIndex)
            $ticks++
        }

        $heap = New-SapwoodTopFilesHeap -Capacity $script:SapwoodTopFilesCap
        foreach ($fileIndex in $indices) {
            Add-SapwoodTopFilesCandidate -Heap $heap -Model $model -FileIndex $fileIndex
        }

        $snapshot = @(Get-SapwoodTopFilesSnapshot -Heap $heap -Model $model)
        $lists = Copy-SapwoodCompactModelLists -Source $model

        return [pscustomobject]@{
            ModelLists = $lists
            Snapshot   = $snapshot
        }
    }
}

Describe 'Get-SapwoodLargestFilesGridRows' {
    It 'materializes at most 1000 rows in descending logical size order' {
        $sizes = [long[]](1..1005)
        $fixture = New-LargestFilesViewTestFixture -LogicalSizes $sizes
        $rows = Get-SapwoodLargestFilesGridRows `
            -ModelLists $fixture.ModelLists `
            -HeapFileIndices $fixture.Snapshot

        $rows.Count | Should -Be 1000
        for ($i = 0; $i -lt ($rows.Count - 1); $i++) {
            ([long]$rows[$i].LogicalBytes -ge [long]$rows[$i + 1].LogicalBytes) | Should -Be $true
        }

        [long]$rows[0].LogicalBytes | Should -Be 1005
        [long]$rows[999].LogicalBytes | Should -Be 6
    }

    It 'reconstructs full paths and percent columns from heap indices' {
        $fixture = New-LargestFilesViewTestFixture `
            -LogicalSizes @([long]500, [long]900) `
            -Names @('small.bin', 'large.bin')
        $rows = Get-SapwoodLargestFilesGridRows `
            -ModelLists $fixture.ModelLists `
            -HeapFileIndices $fixture.Snapshot

        $rows.Count | Should -Be 2
        $rows[0].Path | Should -Be 'C:\ScanRoot\data\large.bin'
        $rows[1].Path | Should -Be 'C:\ScanRoot\data\small.bin'
        $rows[0].RootPercent | Should -Be '100.0%'
        $rows[1].RootPercent | Should -Be '55.6%'
        $rows[0].Modified | Should -Match '^\d{4}-\d{2}-\d{2} \d{2}:\d{2} [+-]\d{2}:\d{2}$'
    }

    It 'formats Modified from heap snapshot file UTC ticks and leaves ticks 0 blank' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $model.FolderSubtreeLogicalBytes[0] = [long]900
        $knownTicks = [datetime]::new(2024, 1, 2, 3, 4, 5, [System.DateTimeKind]::Utc).Ticks
        $dated = AddFile -Model $model -Name 'dated.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]900) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks $knownTicks -Flags ([byte]0)
        $blank = AddFile -Model $model -Name 'blank.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]100) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $rows = Get-SapwoodLargestFilesGridRows `
            -ModelLists $lists `
            -HeapFileIndices @($dated, $blank)

        $rows.Count | Should -Be 2
        $rows[0].Modified | Should -Be (Format-SapwoodLocalTimeFromUtcTicks -UtcTicks $knownTicks)
        $rows[1].Modified | Should -Be ''
    }

    It 'labels root percent provisional while scanning' {
        $fixture = New-LargestFilesViewTestFixture -LogicalSizes @([long]100)
        $rows = Get-SapwoodLargestFilesGridRows `
            -ModelLists $fixture.ModelLists `
            -HeapFileIndices $fixture.Snapshot `
            -ScanState $script:SapwoodScanState_Scanning

        $rows.Count | Should -Be 1
        [string]$rows[0].RootPercent | Should -Be '100.0% (provisional)'
    }
}
