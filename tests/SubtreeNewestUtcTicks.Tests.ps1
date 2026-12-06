BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot

    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Add-SapwoodAgeBucketFile {
        param(
            $Model,
            [int] $FolderIndex,
            [long] $ScanStart,
            [long] $FileUtcTicks,
            [long] $LogicalBytes
        )

        Add-SapwoodFolderOwnFileAggregate -Model $Model -FolderIndex $FolderIndex `
            -LogicalBytes $LogicalBytes -Flags 0x00 `
            -ScanStartedUtcTicks $ScanStart -FileUtcTicks $FileUtcTicks
    }
}

Describe 'FolderSubtreeNewestUtcTicks' {
    # Pester 5 runs statements placed directly in a Describe during
    # Discovery, before any BeforeAll has run, so this setup belongs here.
    BeforeAll {
        [long] $scanStart = 630822816000000000L
    }

    It 'initializes newest ticks on New-SapwoodCompactModel and AddFolder' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        [long]$model.FolderSubtreeNewestUtcTicks[0] | Should -Be 0L
        $model.FolderSubtreeNewestUtcTicks.Count | Should -Be 1

        $null = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $model.FolderSubtreeNewestUtcTicks.Count | Should -Be 2
        [long]$model.FolderSubtreeNewestUtcTicks[1] | Should -Be 0L
    }

    It 'clones FolderSubtreeNewestUtcTicks via Copy-SapwoodCompactModelLists' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $model.FolderSubtreeNewestUtcTicks[1] = [long]42

        $lists = Copy-SapwoodCompactModelLists -Source $model
        [long]$lists.FolderSubtreeNewestUtcTicks[1] | Should -Be 42L

        $model.FolderSubtreeNewestUtcTicks[1] = [long]99
        [long]$lists.FolderSubtreeNewestUtcTicks[1] | Should -Be 42L
    }

    It 'tracks max file ticks for buckets 0 through 3 and ignores Unknown' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $day = $script:SapwoodTicksPerDay
        [long] $newestTick = $scanStart - $day
        [long] $olderTick = $scanStart - (31L * $day)
        [long] $oldestTick = $scanStart - (1095L * $day)

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $newestTick -LogicalBytes 1L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $olderTick -LogicalBytes 1L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $oldestTick -LogicalBytes 1L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks 0L -LogicalBytes 1L
        [long] $futureUnknown = $scanStart + (3L * $day)
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $futureUnknown -LogicalBytes 1L

        [long]$model.FolderSubtreeNewestUtcTicks[0] | Should -Be $newestTick
    }

    It 'leaves newest at 0 when the subtree has only Unknown-age files' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        [long] $threeDays = 3L * $script:SapwoodTicksPerDay

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks 0L -LogicalBytes 10L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart + $threeDays) -LogicalBytes 20L

        [long]$model.FolderSubtreeNewestUtcTicks[0] | Should -Be 0L
    }

    It 'rollup parent newest equals max of own and closed child valid ticks' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $child = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $day = $script:SapwoodTicksPerDay
        [long] $parentNewer = $scanStart - $day
        [long] $childOlder = $scanStart - (40L * $day)

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $parentNewer -LogicalBytes 1L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks $childOlder -LogicalBytes 1L

        [long]$model.FolderSubtreeNewestUtcTicks[0] | Should -Be $parentNewer
        [long]$model.FolderSubtreeNewestUtcTicks[$child] | Should -Be $childOlder

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child

        [long]$model.FolderSubtreeNewestUtcTicks[0] | Should -Be $parentNewer
    }

    It 'rollup parent newest picks the child when the child owns the newest valid tick' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $child = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $day = $script:SapwoodTicksPerDay
        [long] $parentOlder = $scanStart - (40L * $day)
        [long] $childNewer = $scanStart - $day

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $parentOlder -LogicalBytes 1L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks $childNewer -LogicalBytes 1L

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child

        [long]$model.FolderSubtreeNewestUtcTicks[0] | Should -Be $childNewer
    }
}
