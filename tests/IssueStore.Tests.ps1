BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')
}

Describe 'New-SapwoodIssueStore' {
    It 'starts empty with zero category counts and no truncation' {
        $store = New-SapwoodIssueStore
        Get-SapwoodIssueSampleCount -Store $store | Should -Be 0
        Get-SapwoodIssueTotalCount -Store $store | Should -Be 0
        $store.IsTruncated | Should -Be $false
        $store.MaxSampleSize | Should -Be $script:SapwoodIssueSampleCap

        foreach ($category in Get-SapwoodIssueCategoryValues) {
            $store.CategoryCounts[$category] | Should -Be 0
        }
    }
}

Describe 'Add-SapwoodIssue category counts' {
    It 'increments the matching category without affecting others' {
        $store = New-SapwoodIssueStore -MaxSampleSize 100
        $ticks = 42L

        Add-SapwoodIssue -Store $store `
            -Category $script:SapwoodIssueCategory_AccessDenied `
            -Operation 'ListDirectory' -Path 'C:\secret' -Message 'denied' `
            -TimestampUtcTicks $ticks
        Add-SapwoodIssue -Store $store `
            -Category $script:SapwoodIssueCategory_AccessDenied `
            -Operation 'GetMetadata' -Path 'C:\other' -Message 'denied again' `
            -TimestampUtcTicks $ticks
        Add-SapwoodIssue -Store $store `
            -Category $script:SapwoodIssueCategory_PathUnsupported `
            -Operation 'ListDirectory' -Path '\\?\UNC' -Message 'unsupported' `
            -TimestampUtcTicks $ticks

        $store.CategoryCounts[$script:SapwoodIssueCategory_AccessDenied] | Should -Be 2
        $store.CategoryCounts[$script:SapwoodIssueCategory_PathUnsupported] | Should -Be 1
        $store.CategoryCounts[$script:SapwoodIssueCategory_EnumerationFailed] | Should -Be 0
        Get-SapwoodIssueTotalCount -Store $store | Should -Be 3
        Get-SapwoodIssueSampleCount -Store $store | Should -Be 3
        $store.IsTruncated | Should -Be $false
    }
}

Describe 'Add-SapwoodIssue sample cap' {
    It 'keeps exact category totals while bounding the detailed sample' {
        $cap = 5
        $store = New-SapwoodIssueStore -MaxSampleSize $cap
        $ticks = 100L
        $totalIssues = $cap + 3

        for ($i = 0; $i -lt $totalIssues; $i++) {
            $category = if (($i % 2) -eq 0) {
                $script:SapwoodIssueCategory_MetadataFailed
            }
            else {
                $script:SapwoodIssueCategory_NotFoundDuringScan
            }

            Add-SapwoodIssue -Store $store `
                -Category $category `
                -Operation 'ReadMetadata' `
                -Path ("C:\data\file{0}.txt" -f $i) `
                -Message 'issue' `
                -TimestampUtcTicks ($ticks + $i)
        }

        Get-SapwoodIssueSampleCount -Store $store | Should -Be $cap
        (Get-SapwoodIssueSampleCount -Store $store) -le $cap | Should -Be $true
        $store.IsTruncated | Should -Be $true
        Get-SapwoodIssueTotalCount -Store $store | Should -Be $totalIssues

        $expectedMetadata = [math]::Ceiling($totalIssues / 2.0)
        $expectedNotFound = $totalIssues - $expectedMetadata
        $store.CategoryCounts[$script:SapwoodIssueCategory_MetadataFailed] | Should -Be $expectedMetadata
        $store.CategoryCounts[$script:SapwoodIssueCategory_NotFoundDuringScan] | Should -Be $expectedNotFound
    }

    It 'records parallel sample fields for retained rows' {
        $store = New-SapwoodIssueStore -MaxSampleSize 2
        Add-SapwoodIssue -Store $store `
            -Category $script:SapwoodIssueCategory_ResourceLimit `
            -Operation 'EnqueueFile' -Path 'C:\big' -Message 'cap hit' -TimestampUtcTicks 1L

        $store.SampleCategoryBytes[0] | Should -Be $script:SapwoodIssueCategory_ResourceLimit
        $store.SampleOperations[0] | Should -Be 'EnqueueFile'
        $store.SamplePaths[0] | Should -Be 'C:\big'
        $store.SampleMessages[0] | Should -Be 'cap hit'
        $store.SampleTimestampUtcTicks[0] | Should -Be 1L
    }
}
