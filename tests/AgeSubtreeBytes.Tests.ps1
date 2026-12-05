BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')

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

Describe 'compact model age subtree byte lists' {
    It 'declares age bucket tick constants from PRD day lengths' {
        $script:SapwoodTicksPerDay | Should -Be 864000000000L
        $script:SapwoodAgeFutureToleranceTicks | Should -Be $script:SapwoodTicksPerDay
        $script:SapwoodAgeBucket30DaysTicks | Should -Be (30L * $script:SapwoodTicksPerDay)
        $script:SapwoodAgeBucket365DaysTicks | Should -Be (365L * $script:SapwoodTicksPerDay)
        $script:SapwoodAgeBucket1095DaysTicks | Should -Be (1095L * $script:SapwoodTicksPerDay)
    }

    It 'initializes five parallel age subtree lists on New-SapwoodCompactModel and AddFolder' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $model.FolderAgeSubtreeBytes0.Count | Should -Be 1
        $model.FolderAgeSubtreeBytes1.Count | Should -Be 1
        $model.FolderAgeSubtreeBytes2.Count | Should -Be 1
        $model.FolderAgeSubtreeBytes3.Count | Should -Be 1
        $model.FolderAgeSubtreeBytesUnknown.Count | Should -Be 1

        $null = AddFolder -Model $model -Name 'child' -ParentIndex 0
        GetFolderCount -Model $model | Should -Be 2
        $model.FolderAgeSubtreeBytes0.Count | Should -Be 2
        $model.FolderAgeSubtreeBytes1.Count | Should -Be 2
        $model.FolderAgeSubtreeBytes2.Count | Should -Be 2
        $model.FolderAgeSubtreeBytes3.Count | Should -Be 2
        $model.FolderAgeSubtreeBytesUnknown.Count | Should -Be 2
    }

    It 'clones all five age subtree lists independently via Copy-SapwoodCompactModelLists' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $model.FolderAgeSubtreeBytes0[1] = [long]10
        $model.FolderAgeSubtreeBytes1[1] = [long]20
        $model.FolderAgeSubtreeBytes2[1] = [long]30
        $model.FolderAgeSubtreeBytes3[1] = [long]40
        $model.FolderAgeSubtreeBytesUnknown[1] = [long]50

        $lists = Copy-SapwoodCompactModelLists -Source $model

        foreach ($name in @(
                'FolderAgeSubtreeBytes0'
                'FolderAgeSubtreeBytes1'
                'FolderAgeSubtreeBytes2'
                'FolderAgeSubtreeBytes3'
                'FolderAgeSubtreeBytesUnknown'
            )) {
            [object]::ReferenceEquals($lists.$name, $model.$name) | Should -Be $false
        }

        [long]$lists.FolderAgeSubtreeBytes0[1] | Should -Be 10L
        [long]$lists.FolderAgeSubtreeBytes1[1] | Should -Be 20L
        [long]$lists.FolderAgeSubtreeBytes2[1] | Should -Be 30L
        [long]$lists.FolderAgeSubtreeBytes3[1] | Should -Be 40L
        [long]$lists.FolderAgeSubtreeBytesUnknown[1] | Should -Be 50L

        $model.FolderAgeSubtreeBytes0[1] = [long]99
        [long]$lists.FolderAgeSubtreeBytes0[1] | Should -Be 10L
    }

    It 'after a tiny headless scan, age subtree list lengths match folder count' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $null = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $model = $result.Model
        $model | Should -Not -Be $null

        [int] $folderCount = $model.FolderNames.Count
        $model.FolderAgeSubtreeBytes0.Count | Should -Be $folderCount
        $model.FolderAgeSubtreeBytes1.Count | Should -Be $folderCount
        $model.FolderAgeSubtreeBytes2.Count | Should -Be $folderCount
        $model.FolderAgeSubtreeBytes3.Count | Should -Be $folderCount
        $model.FolderAgeSubtreeBytesUnknown.Count | Should -Be $folderCount
    }
}

Describe 'age bucket classification and provisional subtree rollup' {
    # Pester 5 runs statements placed directly in a Describe during
    # Discovery, before any BeforeAll has run, so this setup belongs here.
    BeforeAll {
        [long] $scanStart = 630822816000000000L
    }

    It 'places boundary ages in buckets 0 through 3 and ticks 0 in Unknown' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $day = $script:SapwoodTicksPerDay

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - (30L * $day) + 1L) -LogicalBytes 1L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - (30L * $day)) -LogicalBytes 2L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - (365L * $day) + 1L) -LogicalBytes 4L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - (365L * $day)) -LogicalBytes 8L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - (1095L * $day) + 1L) -LogicalBytes 16L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart - (1095L * $day)) -LogicalBytes 32L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks 0L -LogicalBytes 64L

        [long]$model.FolderAgeSubtreeBytes0[0] | Should -Be 1L
        [long]$model.FolderAgeSubtreeBytes1[0] | Should -Be 6L
        [long]$model.FolderAgeSubtreeBytes2[0] | Should -Be 24L
        [long]$model.FolderAgeSubtreeBytes3[0] | Should -Be 32L
        [long]$model.FolderAgeSubtreeBytesUnknown[0] | Should -Be 64L
        [long]$model.FolderSubtreeLogicalBytes[0] | Should -Be 127L
        $model.FolderSubtreeFileCounts[0] | Should -Be 7
    }

    It 'treats a file six hours after scan start as bucket 0 and three days ahead as Unknown' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        [long] $sixHours = 6L * 3600L * 10000000L
        [long] $threeDays = 3L * $script:SapwoodTicksPerDay

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart + $sixHours) -LogicalBytes 10L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart + $threeDays) -LogicalBytes 20L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks ($scanStart + $script:SapwoodAgeFutureToleranceTicks) -LogicalBytes 1L

        [long]$model.FolderAgeSubtreeBytes0[0] | Should -Be 11L
        [long]$model.FolderAgeSubtreeBytesUnknown[0] | Should -Be 20L
        [long]$model.FolderAgeSubtreeBytes1[0] | Should -Be 0L
    }

    It 'includes a parent''s own files in subtree buckets while the parent is still open' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $child = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $recent = $scanStart - $script:SapwoodTicksPerDay

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex 0 -ScanStart $scanStart `
            -FileUtcTicks $recent -LogicalBytes 100L
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks $recent -LogicalBytes 40L

        [long]$model.FolderAgeSubtreeBytes0[0] | Should -Be 100L
        [long]$model.FolderAgeSubtreeBytes0[$child] | Should -Be 40L
        [long]$model.FolderSubtreeLogicalBytes[0] | Should -Be 100L
        [long]$model.FolderSubtreeLogicalBytes[$child] | Should -Be 40L
        $model.FolderSubtreeFileCounts[0] | Should -Be 1

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child

        [long]$model.FolderAgeSubtreeBytes0[0] | Should -Be 140L
        [long]$model.FolderSubtreeLogicalBytes[0] | Should -Be 140L
        $model.FolderSubtreeFileCounts[0] | Should -Be 2
        [long]$model.FolderSubtreeLogicalBytes[$child] | Should -Be 40L
    }

    It 'keeps an age bucket sum above 2 GiB as [long] through parent propagation' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $child = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $half = [long]2147483648
        $recent = $scanStart - $script:SapwoodTicksPerDay

        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks $recent -LogicalBytes $half
        Add-SapwoodAgeBucketFile -Model $model -FolderIndex $child -ScanStart $scanStart `
            -FileUtcTicks $recent -LogicalBytes $half

        $model.FolderAgeSubtreeBytes0[$child].GetType().FullName | Should -Be 'System.Int64'
        [long]$model.FolderAgeSubtreeBytes0[$child] | Should -Be 4294967296L

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex 0

        $model.FolderAgeSubtreeBytes0[0].GetType().FullName | Should -Be 'System.Int64'
        [long]$model.FolderAgeSubtreeBytes0[0] | Should -Be 4294967296L
        [long]$model.FolderSubtreeLogicalBytes[0] | Should -Be 4294967296L
    }

    It 'leaves phase 1 fixture subtree logical totals unchanged' {
        $packages = @(
            @{ Name = 'standard-tree'; Setup = 'Setup-StandardTreeFixture.ps1'; State = $script:SapwoodScanState_Completed }
            @{ Name = 'hidden-system'; Setup = 'Setup-HiddenSystemFixture.ps1'; State = $script:SapwoodScanState_Completed }
            @{ Name = 'reparse-cases'; Setup = 'Setup-ReparseCasesFixture.ps1'; State = $script:SapwoodScanState_CompletedWithIssues }
        )

        foreach ($package in $packages) {
            $packageRoot = Join-Path $fixturesRoot $package.Name
            $setupScript = Join-Path $packageRoot $package.Setup
            $info = & $setupScript
            $manifest = Get-Content -LiteralPath $info.ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
            $result = Invoke-SapwoodHeadlessScan -RootPath $info.TreeRoot

            $result.ScanState | Should -Be $package.State
            [long]$result.Model.FolderSubtreeLogicalBytes[0] | Should -Be ([long]$manifest.logicalTotal)
            $result.Model.FolderSubtreeFileCounts[0] | Should -Be ([int]$manifest.fileCount)
        }
    }
}
