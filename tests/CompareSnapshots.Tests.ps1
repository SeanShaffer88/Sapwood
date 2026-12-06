BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-CompareSnapshotModel {
        param(
            [string] $RootName = 'D:\compare',
            [long] $ChildLogical = 100,
            [string] $ChildName = 'docs'
        )

        $model = New-SapwoodCompactModel -RootFolderName $RootName
        $child = AddFolder -Model $model -Name $ChildName -ParentIndex 0
        $model.FolderSubtreeLogicalBytes[0] = $ChildLogical
        $model.FolderSubtreeLogicalBytes[$child] = $ChildLogical
        $model.FolderSubtreeFileCounts[0] = 1
        $model.FolderSubtreeFileCounts[$child] = 1
        return $model
    }

    function New-CompareExtensionRollup {
        param(
            [hashtable[]] $Entries
        )

        $bytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $counts = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        foreach ($entry in $Entries) {
            $bytes[[string]$entry.Key] = [long]$entry.Bytes
            $counts[[string]$entry.Key] = [int]$entry.Count
        }

        return @{
            Bytes  = $bytes
            Counts = $counts
        }
    }

    function Write-CompareTestSnapshot {
        param(
            $Model,
            [string] $Path,
            [string] $RootPath,
            [hashtable[]] $ExtensionEntries = @()
        )

        $rollup = New-CompareExtensionRollup -Entries $ExtensionEntries
        $bytes = $rollup.Bytes
        $counts = $rollup.Counts
        $started = [DateTime]::new(2024, 6, 1, 12, 0, 0, [DateTimeKind]::Utc)
        Write-SapwoodSnapshotFile -Path $Path -Model $Model -ExtensionRollup @{
            Bytes     = $bytes
            Counts    = $counts
            Truncated = $false
        } -Metadata @{
            ScanId               = 'compare-1'
            RootPath             = $RootPath
            ScanState            = $script:SapwoodScanState_Completed
            ScanStartedUtcTicks  = $started.Ticks
            ScanFinishedUtcTicks = $started.Ticks
            SavedUtcTicks        = $started.Ticks
            ScanIdentity         = 'TEST\user'
            AllocationCapability = 'Unavailable'
        }
    }

    function Get-SapwoodCsvExportCommentLines {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($true))
        return @($text -split "`r`n" | Where-Object { $_ -and $_.StartsWith('#') })
    }
}

Describe 'Get-SapwoodCompareFolderRows' {
    It 'classifies Added, Removed, Grew, and Shrank by subtree logical delta' {
        $baseline = @(
            [pscustomobject]@{ RelativePath = '.'; SubtreeLogicalBytes = [long]300; SubtreeFileCount = [long]3 },
            [pscustomobject]@{ RelativePath = 'kept'; SubtreeLogicalBytes = [long]100; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'grew'; SubtreeLogicalBytes = [long]50; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'shrank'; SubtreeLogicalBytes = [long]80; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'gone'; SubtreeLogicalBytes = [long]70; SubtreeFileCount = [long]1 }
        )
        $current = @(
            [pscustomobject]@{ RelativePath = '.'; SubtreeLogicalBytes = [long]300; SubtreeFileCount = [long]3 },
            [pscustomobject]@{ RelativePath = 'KEPT'; SubtreeLogicalBytes = [long]100; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'grew'; SubtreeLogicalBytes = [long]90; SubtreeFileCount = [long]2 },
            [pscustomobject]@{ RelativePath = 'shrank'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'new'; SubtreeLogicalBytes = [long]40; SubtreeFileCount = [long]1 }
        )

        $rows = Get-SapwoodCompareFolderRows -BaselineFolders $baseline -CurrentFolders $current
        $byPath = @{}
        foreach ($row in $rows) {
            $byPath[$row.RelativePath] = $row
        }

        $byPath['kept'].Change | Should -Be 'Unchanged'
        $byPath['grew'].Change | Should -Be 'Grew'
        $byPath['grew'].DeltaSubtreeLogicalBytes | Should -Be ([long]40)
        $byPath['shrank'].Change | Should -Be 'Shrank'
        $byPath['shrank'].DeltaSubtreeLogicalBytes | Should -Be ([long]-70)
        $byPath['gone'].Change | Should -Be 'Removed'
        $byPath['new'].Change | Should -Be 'Added'
        $byPath['new'].DeltaSubtreeLogicalBytes | Should -Be ([long]40)

        $summary = Get-SapwoodCompareFolderSummary -Rows $rows
        $summary.Added | Should -Be 1
        $summary.Removed | Should -Be 1
        $summary.Grew | Should -Be 1
        $summary.Shrank | Should -Be 1
        $summary.Unchanged | Should -Be 2
        $summary.Text | Should -Be 'Added 1, Removed 1, Grew 1, Shrank 1, Unchanged 2'
    }

    It 'hides Unchanged rows until IncludeUnchanged is set' {
        $baseline = @(
            [pscustomobject]@{ RelativePath = 'same'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'grew'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 }
        )
        $current = @(
            [pscustomobject]@{ RelativePath = 'same'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'grew'; SubtreeLogicalBytes = [long]11; SubtreeFileCount = [long]1 }
        )
        $rows = Get-SapwoodCompareFolderRows -BaselineFolders $baseline -CurrentFolders $current
        (Select-SapwoodCompareFolderRows -Rows $rows -IncludeUnchanged $false).Count | Should -Be 1
        (Select-SapwoodCompareFolderRows -Rows $rows -IncludeUnchanged $true).Count | Should -Be 2
    }
}

Describe 'Get-SapwoodCompareExtensionRows' {
    It 'uses zero on the missing side for keys present on only one side' {
        $baselineBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $baselineBytes['.txt'] = [long]100
        $currentBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $currentBytes['.bin'] = [long]40

        $rows = Get-SapwoodCompareExtensionRows `
            -BaselineExtensionBytes $baselineBytes `
            -CurrentExtensionBytes $currentBytes
        $byKey = @{}
        foreach ($row in $rows) {
            $byKey[$row.Extension] = $row
        }

        $byKey['.txt'].BaselineExtensionLogicalBytes | Should -Be ([long]100)
        $byKey['.txt'].CurrentExtensionLogicalBytes | Should -Be ([long]0)
        $byKey['.txt'].DeltaExtensionLogicalBytes | Should -Be ([long]-100)
        $byKey['.txt'].Change | Should -Be 'Removed'

        $byKey['.bin'].BaselineExtensionLogicalBytes | Should -Be ([long]0)
        $byKey['.bin'].CurrentExtensionLogicalBytes | Should -Be ([long]40)
        $byKey['.bin'].DeltaExtensionLogicalBytes | Should -Be ([long]40)
        $byKey['.bin'].Change | Should -Be 'Added'
    }
}

Describe 'Compare CSV export' {
    It 'includes CompareIncludeUnchanged metadata for the visible filter' {
        $baselineBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $baselineBytes['.txt'] = [long]10
        $currentBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $currentBytes['.txt'] = [long]10

        $folderRows = Get-SapwoodCompareFolderRows -BaselineFolders @(
            [pscustomobject]@{ RelativePath = 'same'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 }
        ) -CurrentFolders @(
            [pscustomobject]@{ RelativePath = 'same'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 }
        )
        $extensionRows = Get-SapwoodCompareExtensionRows `
            -BaselineExtensionBytes $baselineBytes `
            -CurrentExtensionBytes $currentBytes
        $visibleFolders = Select-SapwoodCompareFolderRows -Rows $folderRows -IncludeUnchanged $false
        $visibleExtensions = Select-SapwoodCompareFolderRows -Rows $extensionRows -IncludeUnchanged $false

        $snapshot = @{
            ScopeKind                  = 'Compare'
            ExportScope                = 'CurrentView:Compare'
            ScanState                  = $script:SapwoodScanState_Completed
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults           = $false
            CompareIncludeUnchanged    = $false
            CompareFolderExportRows    = $visibleFolders
            CompareExtensionExportRows = $visibleExtensions
            ExportTimestampUtcTicks    = ([DateTime]::UtcNow).Ticks
        }

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCompareExport_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'compare.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot
            $comments = Get-SapwoodCsvExportCommentLines -Path $exportPath
            ($comments | Where-Object { $_ -like '# ExportScope: CurrentView:Compare' }).Count | Should -Be 1
            ($comments | Where-Object { $_ -like '# CompareIncludeUnchanged: false' }).Count | Should -Be 1
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Compare snapshots window' {
    It 'shows zero folder delta for the current scan against its saved snapshot until unchanged is shown' {
        $model = New-CompareSnapshotModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCompare_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $snapPath = Join-Path $tempDir 'same.fsnap'
            Write-CompareTestSnapshot -Model $model -Path $snapPath -RootPath 'D:\compare'

            $owner = New-SapwoodMainWindow
            $ownerCtx = Get-SapwoodWindowUiScanContext -Window $owner
            $ownerCtx.ScanState = $script:SapwoodScanState_Completed
            $ownerCtx.UiModelLists = $lists
            $ownerCtx.ActiveScanRootPath = 'D:\compare'

            $window = New-SapwoodCompareWindow -OwnerWindow $owner
            $imported = Import-SapwoodCompareSnapshotPath -Window $window -Side 'Baseline' -Path $snapPath
            $imported.Compared | Should -Be $false

            $used = Invoke-SapwoodCompareUseCurrentScan -Window $window
            $used.Compared | Should -Be $true
            $used.RootMismatch | Should -Be $false

            $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareFolderGrid'
            @($grid.Items).Count | Should -Be 0

            $check = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareShowUnchangedCheckBox'
            $check.IsChecked = $true
            @($grid.Items).Count | Should -Be 2
            @($grid.Items | ForEach-Object { $_.Change } | Select-Object -Unique) | Should -Be @('Unchanged')

            $summary = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareSummaryText'
            $summary.Text | Should -Be 'Added 0, Removed 0, Grew 0, Shrank 0, Unchanged 2'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'disables Use current scan while the owner scan state is Scanning' {
        $model = New-CompareSnapshotModel
        $owner = New-SapwoodMainWindow
        $ownerCtx = Get-SapwoodWindowUiScanContext -Window $owner
        $ownerCtx.ScanState = $script:SapwoodScanState_Scanning
        $ownerCtx.UiModelLists = (Copy-SapwoodCompactModelLists -Source $model)
        $ownerCtx.ActiveScanRootPath = 'D:\compare'

        $window = New-SapwoodCompareWindow -OwnerWindow $owner
        $button = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareUseCurrentScanButton'
        $button.IsEnabled | Should -Be $false

        $blocked = Invoke-SapwoodCompareUseCurrentScan -Window $window
        $blocked.UsedCurrent | Should -Be $false

        $ownerCtx.ScanState = $script:SapwoodScanState_Completed
        Update-SapwoodCompareUseCurrentScanButton -OwnerWindow $owner -CompareWindow $window
        $button.IsEnabled | Should -Be $true
    }

    It 'requires an explicit confirm override before comparing different roots' {
        $owner = New-SapwoodMainWindow
        $window = New-SapwoodCompareWindow -OwnerWindow $owner
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.CompareBaseline = New-SapwoodCompareSide -RootPath 'D:\one' -Label 'a.fsnap' -Folders @(
            [pscustomobject]@{ RelativePath = '.'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 }
        )
        $ctx.CompareCurrent = New-SapwoodCompareSide -RootPath 'E:\two' -Label 'b.fsnap' -Folders @(
            [pscustomobject]@{ RelativePath = '.'; SubtreeLogicalBytes = [long]20; SubtreeFileCount = [long]1 }
        )

        $declined = Invoke-SapwoodApplyCompareSides -Window $window -TestOverride @{
            ConfirmRootMismatch = $false
        }
        $declined.Compared | Should -Be $false
        $declined.RootMismatch | Should -Be $true
        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareFolderGrid'
        @($grid.Items).Count | Should -Be 0

        $accepted = Invoke-SapwoodApplyCompareSides -Window $window -TestOverride @{
            ConfirmRootMismatch = $true
        }
        $accepted.Compared | Should -Be $true
        $accepted.RootMismatch | Should -Be $true
        $check = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareShowUnchangedCheckBox'
        $check.IsChecked = $true
        @($grid.Items)[0].Change | Should -Be 'Grew'
        @($grid.Items)[0].DeltaSubtreeLogicalBytes | Should -Be ([long]10)
    }

    It 'sorts the compare grid from the header click handler' {
        $owner = New-SapwoodMainWindow
        $window = New-SapwoodCompareWindow -OwnerWindow $owner
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.CompareBaseline = New-SapwoodCompareSide -RootPath 'D:\compare' -Label 'a' -Folders @(
            [pscustomobject]@{ RelativePath = 'small'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'big'; SubtreeLogicalBytes = [long]10; SubtreeFileCount = [long]1 }
        )
        $ctx.CompareCurrent = New-SapwoodCompareSide -RootPath 'D:\compare' -Label 'b' -Folders @(
            [pscustomobject]@{ RelativePath = 'small'; SubtreeLogicalBytes = [long]12; SubtreeFileCount = [long]1 },
            [pscustomobject]@{ RelativePath = 'big'; SubtreeLogicalBytes = [long]40; SubtreeFileCount = [long]1 }
        )
        Invoke-SapwoodApplyCompareSides -Window $window | Out-Null

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CompareFolderGrid'
        $deltaColumn = @($grid.Columns | Where-Object { [string]$_.Header -eq 'Delta logical' })[0]
        $eventArgs = [System.Windows.Controls.DataGridSortingEventArgs]::new($deltaColumn)
        $onSorting = [System.Windows.Controls.DataGrid].GetMethod(
            'OnSorting',
            [System.Reflection.BindingFlags]'Instance, NonPublic')
        $null = $onSorting.Invoke($grid, @($eventArgs))

        $eventArgs.Handled | Should -Be $true
        $grid.Items.SortDescriptions.Count | Should -Be 0
        @($grid.Items | ForEach-Object { $_.RelativePath }) | Should -Be @('big', 'small')
    }
}
