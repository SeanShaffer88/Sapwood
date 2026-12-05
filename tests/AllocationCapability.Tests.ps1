BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')
}

Describe 'Get-AllocationCapability' {
    It 'reports Unavailable when the M0 gate flag is false' {
        $script:SapwoodAllocationCapability = $false
        $cap = Get-AllocationCapability
        $cap.Status | Should -Be $script:SapwoodAllocationCapabilityStatus_Unavailable
        $cap.IsAvailable | Should -Be $false
    }

    It 'reports Available when the gate flag is true' {
        $script:SapwoodAllocationCapability = $true
        $cap = Get-AllocationCapability
        $cap.Status | Should -Be $script:SapwoodAllocationCapabilityStatus_Available
        $cap.IsAvailable | Should -Be $true
        $script:SapwoodAllocationCapability = $false
    }
}

Describe 'Unavailable capability path' {
    BeforeEach {
        $script:SapwoodAllocationCapability = $false
    }

    It 'returns null from the file allocated accessor even when storage holds a numeric value' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $folder = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $ticks = 1L
        $null = AddFile -Model $model -Name 'a.bin' -ParentFolderIndex $folder `
            -LogicalBytes 100L -AllocatedBytes 64L -UtcTicks $ticks -Flags 0

        Get-SapwoodFileAllocatedBytes -Model $model -FileIndex 0 | Should -Be $null
    }

    It 'does not emit AllocationUnavailable issues per file when capability is globally absent' {
        $store = New-SapwoodIssueStore
        for ($i = 0; $i -lt 5; $i++) {
            Add-SapwoodAllocationUnavailableIssueForFile -Store $store `
                -Operation 'ReadAllocation' `
                -Path ("C:\scan\file{0}.txt" -f $i) `
                -Message 'allocation missing' `
                -ProviderReportedFailure
        }

        $store.CategoryCounts[$script:SapwoodIssueCategory_AllocationUnavailable] | Should -Be 0
        Get-SapwoodIssueTotalCount -Store $store | Should -Be 0
    }

    It 'leaves scan summary allocation fields empty while exposing global Unavailable status' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $folder = AddFolder -Model $model -Name 'docs' -ParentIndex 0
        $null = AddFile -Model $model -Name 'x.txt' -ParentFolderIndex $folder `
            -LogicalBytes 50L -AllocatedBytes 40L -UtcTicks 1L -Flags 0

        $summary = New-SapwoodScanSummaryDto
        $null = Update-SapwoodScanSummaryAllocation -Summary $summary -Model $model

        $summary.AllocationCapabilityStatus | Should -Be $script:SapwoodAllocationCapabilityStatus_Unavailable
        $summary.KnownAllocatedFileCount | Should -Be 0
        $summary.KnownAllocatedBytesTotal | Should -Be 0L
        $summary.IsAllocatedBytesTotalPartial | Should -Be $false
    }
}

Describe 'Available capability with test provider stub' {
    BeforeEach {
        $script:SapwoodAllocationCapability = $true
        $script:SapwoodPerFileAllocationProvider = {
            param(
                [long] $LogicalBytes,
                [string] $FileName,
                [string] $FullPath
            )

            if ($LogicalBytes -eq 100L) {
                return 64L
            }

            return $null
        }.GetNewClosure()
    }

    AfterEach {
        $script:SapwoodAllocationCapability = $false
        $script:SapwoodPerFileAllocationProvider = {
            param([long] $LogicalBytes, [string] $FileName = '', [string] $FullPath = '')
            return $null
        }
    }

    It 'stores provider values and exposes null for unknown without coercing logical size' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $folder = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $ticks = 2L

        $knownIndex = AddFileWithResolvedAllocation -Model $model -Name 'known.bin' `
            -ParentFolderIndex $folder -LogicalBytes 100L -UtcTicks $ticks -Flags 0
        $unknownIndex = AddFileWithResolvedAllocation -Model $model -Name 'unknown.bin' `
            -ParentFolderIndex $folder -LogicalBytes 200L -UtcTicks $ticks -Flags 0

        Get-SapwoodFileAllocatedBytes -Model $model -FileIndex $knownIndex | Should -Be 64L
        Get-SapwoodFileAllocatedBytes -Model $model -FileIndex $unknownIndex | Should -Be $null
        $model.FileLogicalBytes[$unknownIndex] | Should -Be 200L
        $model.FileAllocatedBytes[$unknownIndex] | Should -Be $script:SapwoodAllocatedBytesUnknown
        ($model.FileAllocatedBytes[$unknownIndex] -eq $model.FileLogicalBytes[$unknownIndex]) | Should -Be $false
    }

    It 'sums only known allocated bytes with coverage counts in the scan summary DTO' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $folder = AddFolder -Model $model -Name 'pkg' -ParentIndex 0
        $ticks = 3L

        $null = AddFileWithResolvedAllocation -Model $model -Name 'a.dat' `
            -ParentFolderIndex $folder -LogicalBytes 100L -UtcTicks $ticks -Flags 0
        $null = AddFileWithResolvedAllocation -Model $model -Name 'b.dat' `
            -ParentFolderIndex $folder -LogicalBytes 300L -UtcTicks $ticks -Flags 0

        $summary = New-SapwoodScanSummaryDto
        $null = Update-SapwoodScanSummaryAllocation -Summary $summary -Model $model

        $summary.KnownAllocatedFileCount | Should -Be 1
        $summary.TotalFileCount | Should -Be 2
        $summary.KnownAllocatedBytesTotal | Should -Be 64L
        $summary.IsAllocatedBytesTotalPartial | Should -Be $true
        $folderTotals = Get-SapwoodFolderOwnAllocatedTotals -Model $model -FolderIndex $folder
        $folderTotals.KnownAllocatedFileCount | Should -Be 1
        $folderTotals.TotalFileCount | Should -Be 2
        $folderTotals.KnownAllocatedBytesTotal | Should -Be 64L
        $folderTotals.IsAllocatedTotalPartial | Should -Be $true
    }
}
