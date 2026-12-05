BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-TopFilesTestModel {
        param(
            [Parameter(Mandatory)]
            [long[]] $LogicalSizes,

            [string[]] $Names
        )

        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $ticks = 1L
        $indices = [System.Collections.Generic.List[int]]::new()

        for ($i = 0; $i -lt $LogicalSizes.Count; $i++) {
            $name = if ($null -ne $Names -and $i -lt $Names.Count) {
                $Names[$i]
            }
            else {
                ('file{0}.bin' -f $i)
            }

            $fileIndex = AddFile -Model $model -Name $name -ParentFolderIndex 0 `
                -LogicalBytes $LogicalSizes[$i] -UtcTicks $ticks -Flags ([byte]0)
            $null = $indices.Add($fileIndex)
            $ticks++
        }

        return [pscustomobject]@{
            Model   = $model
            Indices = $indices
        }
    }
}

Describe 'New-SapwoodTopFilesHeap' {
    It 'starts empty with default capacity and no admission threshold' {
        $heap = New-SapwoodTopFilesHeap
        Get-SapwoodTopFilesHeapCount -Heap $heap | Should -Be 0
        $heap.Capacity | Should -Be $script:SapwoodTopFilesCap
        $heap.AdmissionLogicalBytes | Should -BeExactly ([long]::MinValue)
        $heap.AdmissionWorstFileIndex | Should -Be -1
    }
}

Describe 'Add-SapwoodTopFilesCandidate retention' {
    It 'does not retain the 1001st smallest file when cap is 1000' {
        $sizes = [long[]](1..1001)
        $fixture = New-TopFilesTestModel -LogicalSizes $sizes
        $heap = New-SapwoodTopFilesHeap -Capacity 1000

        foreach ($fileIndex in $fixture.Indices) {
            Add-SapwoodTopFilesCandidate -Heap $heap -Model $fixture.Model -FileIndex $fileIndex
        }

        Get-SapwoodTopFilesHeapCount -Heap $heap | Should -Be 1000
        $heap.AdmissionLogicalBytes | Should -Be 2

        $snapshot = Get-SapwoodTopFilesSnapshot -Heap $heap -Model $fixture.Model
        $snapshot.Count | Should -Be 1000
        $snapshot -contains 0 | Should -Be $false

        for ($expectedSize = 1001; $expectedSize -ge 2; $expectedSize--) {
            $fileIndex = $expectedSize - 1
            ($snapshot -contains $fileIndex) | Should -Be $true
        }
    }

    It 'breaks size ties by keeping lower file indices' {
        $fixture = New-TopFilesTestModel -LogicalSizes @(
            500L, 500L, 500L
        ) -Names @('a.bin', 'b.bin', 'c.bin')
        $heap = New-SapwoodTopFilesHeap -Capacity 2

        foreach ($fileIndex in $fixture.Indices) {
            Add-SapwoodTopFilesCandidate -Heap $heap -Model $fixture.Model -FileIndex $fileIndex
        }

        $snapshot = @(Get-SapwoodTopFilesSnapshot -Heap $heap -Model $fixture.Model)
        $snapshot.Count | Should -Be 2
        $snapshot[0] | Should -Be 0
        $snapshot[1] | Should -Be 1
    }

    It 'orders snapshot descending by size then index then name' {
        $fixture = New-TopFilesTestModel -LogicalSizes @(
            100L, 100L, 50L, 200L
        ) -Names @('z.bin', 'a.bin', 'mid.bin', 'big.bin')
        $heap = New-SapwoodTopFilesHeap -Capacity 4

        foreach ($fileIndex in $fixture.Indices) {
            Add-SapwoodTopFilesCandidate -Heap $heap -Model $fixture.Model -FileIndex $fileIndex
        }

        $snapshot = @(Get-SapwoodTopFilesSnapshot -Heap $heap -Model $fixture.Model)
        $snapshot.Count | Should -Be 4
        $snapshot[0] | Should -Be 3
        $snapshot[1] | Should -Be 1
        $snapshot[2] | Should -Be 0
        $snapshot[3] | Should -Be 2
    }
}

Describe 'Add-SapwoodTopFilesCandidate performance smoke' {
    It 'retains top 1000 in a single pass without sorting all candidates (n=5000)' {
        $sizes = [long[]](1..5000)
        $fixture = New-TopFilesTestModel -LogicalSizes $sizes
        $heap = New-SapwoodTopFilesHeap -Capacity 1000

        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        foreach ($fileIndex in $fixture.Indices) {
            Add-SapwoodTopFilesCandidate -Heap $heap -Model $fixture.Model -FileIndex $fileIndex
        }
        $stopwatch.Stop()

        Get-SapwoodTopFilesHeapCount -Heap $heap | Should -Be 1000
        $stopwatch.ElapsedMilliseconds | Should -BeLessThan 5000

        $snapshot = Get-SapwoodTopFilesSnapshot -Heap $heap -Model $fixture.Model
        $snapshot.Count | Should -Be 1000
        $snapshot[0] | Should -Be 4999
        $snapshot[-1] | Should -Be 4000
    }
}
