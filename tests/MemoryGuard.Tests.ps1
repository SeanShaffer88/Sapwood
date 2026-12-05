BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-SapwoodMemoryGuardFlatFixture {
        param(
            [Parameter()]
            [int] $FileCount = 150
        )

        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('sapwood-memory-guard-' + [guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $root -Force
        for ($i = 0; $i -lt $FileCount; $i++) {
            $path = Join-Path $root ('file-{0:D4}.bin' -f $i)
            [System.IO.File]::WriteAllBytes($path, [byte[]]@(1, 2, 3))
        }

        return $root
    }
}

Describe 'Invoke-SapwoodHeadlessScan memory guard' {
    It 'ends FailedPartial with ResourceLimit when MaxFileRecords is exceeded' {
        $fixtureRoot = New-SapwoodMemoryGuardFlatFixture -FileCount 150
        try {
            $result = Invoke-SapwoodHeadlessScan -RootPath $fixtureRoot -MaxFileRecords 100

            $result.ScanState | Should -Be $script:SapwoodScanState_FailedPartial
            (GetFileCount -Model $result.Model) | Should -BeLessThan 101
            $result.IssueStore.CategoryCounts[$script:SapwoodIssueCategory_ResourceLimit] | Should -Be 1
            (Get-SapwoodIssueTotalCount -Store $result.IssueStore) | Should -Be 1
            $result.Model.FolderSubtreeFileCounts[0] | Should -Be (GetFileCount -Model $result.Model)
        }
        finally {
            Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Test-SapwoodMemoryGuardAfterBatch' {
    It 'trips on file record count without silently dropping records' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan'
        $store = New-SapwoodIssueStore
        $guard = New-SapwoodMemoryGuardState -MaxFileRecords 2 -MaxWorkingSetMiB 1536

        for ($i = 0; $i -lt 2; $i++) {
            $null = AddFile -Model $model -Name ("f{0}.txt" -f $i) -ParentFolderIndex 0 `
                -LogicalBytes 1L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
                -UtcTicks 1L -Flags 0
        }

        $tripped = Test-SapwoodMemoryGuardAfterBatch -Guard $guard -Model $model `
            -IssueStore $store -RootPath 'C:\scan'
        $tripped | Should -Be $true
        $guard.Tripped | Should -Be $true
        (GetFileCount -Model $model) | Should -Be 2
        $store.CategoryCounts[$script:SapwoodIssueCategory_ResourceLimit] | Should -Be 1
    }
}
