BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Get-SapwoodCsvExportCommentLines {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($true))
        return @($text -split "`r`n" | Where-Object { $_ -and $_.StartsWith('#') })
    }

    function Get-SapwoodCsvExportDataLines {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($true))
        return @($text -split "`r`n" | Where-Object { $_ -and -not $_.StartsWith('#') })
    }

    function New-CsvExportScanClockFixtureTicks {
        $started = [DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T12:00:00'), [DateTimeKind]::Utc)
        return @{
            Started  = $started
            Finished = $started.AddMinutes(7)
        }
    }

    function New-CsvExportScanSessionSnapshotFields {
        $ticks = New-CsvExportScanClockFixtureTicks
        return @{
            ScanIdentity         = 'TEST\csv-export'
            ScanStartedUtcTicks  = [long]$ticks.Started.Ticks
            ScanFinishedUtcTicks = [long]$ticks.Finished.Ticks
        }
    }

    function New-CsvExportScanMetadataCompactLists {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ExportFixture'
        $model.FolderSubtreeLogicalBytes[0] = [long]4096
        $model.FolderSubtreeFileCounts[0] = 2
        $model.FolderSubtreeFolderCounts[0] = 0
        $model.FolderCompressedSparseCounts[0] = 0
        $model.FolderStatusBytes[0] = [byte]0
        return Copy-SapwoodCompactModelLists -Source $model
    }

    function Assert-CsvExportScanClockPreamble {
        param(
            [Parameter(Mandatory)]
            [string[]] $CommentLines,

            [Parameter(Mandatory)]
            [string] $ScanIdentity
        )

        ($CommentLines | Where-Object { $_ -eq ("# ScanIdentity: {0}" -f $ScanIdentity) }).Count | Should -Be 1
        ($CommentLines | Where-Object { $_ -like '# ScanStartedUtc:*' }).Count | Should -Be 1
        ($CommentLines | Where-Object { $_ -like '# ScanFinishedUtc:*' }).Count | Should -Be 1
    }

    function Export-CsvExportScanMetadataSmoke {
        param(
            [Parameter(Mandatory)]
            [hashtable] $Snapshot
        )

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvScanMeta_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'export.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $Snapshot
            return (Get-SapwoodCsvExportCommentLines -Path $exportPath)
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'CSV export scan identity and UTC clock preamble' {
    # Pester 5 runs statements placed directly in a Describe during
    # Discovery, before any BeforeAll has run, so this setup belongs here.
    BeforeAll {
        $session = New-CsvExportScanSessionSnapshotFields
        $lists = New-CsvExportScanMetadataCompactLists
        $common = @{
            ScanState                  = $script:SapwoodScanState_Completed
            ScanId                     = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'
            RootPath                   = 'C:\ExportFixture'
            SelectedFolderIndex        = 0
            SelectedFolderPath         = 'C:\ExportFixture'
            UiModelLists               = $lists
            HeapFileIndices            = @()
            UiIssueSamples             = [System.Collections.Generic.List[hashtable]]::new()
            IsIssuesSampleTruncated    = $false
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults           = $false
            ExportTimestampUtcTicks    = $session.ScanStartedUtcTicks
        } + $session
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:FolderDetails' {
        $snapshot = $common + @{
            ScopeKind   = 'FolderDetails'
            ExportScope = 'CurrentView:FolderDetails;Folder=C:\ExportFixture'
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:LargestFiles' {
        $snapshot = $common + @{
            ScopeKind   = 'LargestFiles'
            ExportScope = 'CurrentView:LargestFiles'
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:Issues' {
        $snapshot = $common + @{
            ScopeKind   = 'Issues'
            ExportScope = 'CurrentView:Issues'
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:Extensions' {
        $rollupBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $rollupCounts = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        $rollupBytes['txt'] = 10L
        $rollupCounts['txt'] = 1
        $snapshot = $common + @{
            ScopeKind                   = 'Extensions'
            ExportScope                 = 'CurrentView:Extensions'
            ExtensionsScope             = $script:SapwoodExtensionScope_WholeScan
            ExtensionsAllowLargeAggregate = $false
            UiExtensionRollupBytes      = $rollupBytes
            UiExtensionRollupCounts     = $rollupCounts
            UiExtensionRollupTruncated  = $false
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:Find' {
        $snapshot = $common + @{
            ScopeKind        = 'Find'
            ExportScope      = 'CurrentView:Find'
            FindTerm         = 'needle'
            FindIsCapped     = $false
            FindResultRows   = [System.Collections.Generic.List[hashtable]]::new()
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:TopFolders' {
        $snapshot = $common + @{
            ScopeKind                = 'TopFolders'
            ExportScope              = 'CurrentView:TopFolders'
            TopFoldersScope          = $script:SapwoodTopFoldersScope_LargestOwnSize
            TopFoldersQualifiedCount = 0
            TopFoldersShownCount     = 0
            TopFoldersIsCapped       = $false
            TopFoldersResultRows     = [System.Collections.Generic.List[hashtable]]::new()
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for FolderTotals' {
        $snapshot = $common + @{
            ScopeKind   = 'FolderTotals'
            ExportScope = 'FolderTotals;Folder=C:\ExportFixture'
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'includes ScanIdentity and UTC clocks for CurrentView:Compare' {
        $snapshot = $common + @{
            ScopeKind                  = 'Compare'
            ExportScope                = 'CurrentView:Compare'
            CompareIncludeUnchanged    = $false
            CompareFolderExportRows    = @(
                [pscustomobject]@{
                    RelativePath                 = 'child'
                    Change                       = 'Added'
                    BaselineSubtreeLogicalBytes  = [long]0
                    CurrentSubtreeLogicalBytes   = [long]10
                    DeltaSubtreeLogicalBytes     = [long]10
                    BaselineSubtreeFileCount     = [long]0
                    CurrentSubtreeFileCount      = [long]1
                    DeltaSubtreeFileCount        = [long]1
                }
            )
            CompareExtensionExportRows = @()
        }
        $comments = Export-CsvExportScanMetadataSmoke -Snapshot $snapshot
        Assert-CsvExportScanClockPreamble -CommentLines $comments -ScanIdentity 'TEST\csv-export'
    }

    It 'copies scan session fields from the compare owner window into the export snapshot' {
        $ticks = New-CsvExportScanClockFixtureTicks
        $owner = New-SapwoodMainWindow
        $ownerCtx = Get-SapwoodWindowUiScanContext -Window $owner
        $ownerCtx.ScanIdentity = 'TEST\compare-owner'
        $ownerCtx.ScanStartedUtcTicks = [long]$ticks.Started.Ticks
        $ownerCtx.ScanFinishedUtcTicks = [long]$ticks.Finished.Ticks
        $ownerCtx.ScanId = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'

        $compareWindow = New-SapwoodCompareWindow -OwnerWindow $owner
        $compareCtx = Get-SapwoodWindowUiScanContext -Window $compareWindow
        $folderRow = [pscustomobject]@{
            RelativePath        = '.'
            SubtreeLogicalBytes = [long]100
            SubtreeFileCount    = [long]1
            SubtreeFolderCount  = [long]0
        }
        $compareCtx.CompareBaseline = New-SapwoodCompareSide -RootPath 'C:\Base' -Folders @($folderRow) -Label 'baseline'
        $compareCtx.CompareCurrent = New-SapwoodCompareSide -RootPath 'C:\Base' -Folders @($folderRow) -Label 'current'
        $null = Invoke-SapwoodApplyCompareSides -Window $compareWindow

        $snapshot = New-SapwoodCompareCsvExportSnapshot -Window $compareWindow
        $snapshot.ScanIdentity | Should -Be 'TEST\compare-owner'
        [long]$snapshot.ScanStartedUtcTicks | Should -Be ([long]$ticks.Started.Ticks)
        [long]$snapshot.ScanFinishedUtcTicks | Should -Be ([long]$ticks.Finished.Ticks)
        $snapshot.ScanId | Should -Be 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'
    }
}

Describe 'FolderTotals CSV age and last activity columns' {
    It 'exports LastActivity as ISO8601 when newest ticks are positive and empty when zero' {
        $knownTicks = ([DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T08:30:00'), [DateTimeKind]::Utc)).Ticks
        $model = New-SapwoodCompactModel -RootFolderName 'C:\TotalsFixture'
        $model.FolderSubtreeLogicalBytes[0] = [long]500
        $model.FolderSubtreeFileCounts[0] = 1
        $model.FolderSubtreeFolderCounts[0] = 0
        $model.FolderCompressedSparseCounts[0] = 0
        $model.FolderStatusBytes[0] = [byte]0
        $model.FolderSubtreeNewestUtcTicks[0] = $knownTicks
        $model.FolderAgeSubtreeBytes0[0] = [long]100
        $model.FolderAgeSubtreeBytes1[0] = [long]200
        $model.FolderAgeSubtreeBytes2[0] = [long]300
        $model.FolderAgeSubtreeBytes3[0] = [long]400
        $model.FolderAgeSubtreeBytesUnknown[0] = [long]50

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $snapshot = @{
            UiModelLists        = $lists
            SelectedFolderIndex = 0
            SelectedFolderPath  = 'C:\TotalsFixture'
        }

        $exportRows = @(Get-SapwoodCsvExportFolderTotalsRowsFromSnapshot -Snapshot $snapshot)
        $exportRows[0][6] | Should -Be 'LastActivity'
        $exportRows[0][7] | Should -Be 'Age0Bytes'
        $exportRows[0][11] | Should -Be 'AgeUnknownBytes'

        $dataRow = $exportRows[1]
        $dataRow[6] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+[+-]\d{2}:\d{2}$'
        ([DateTimeOffset]::Parse([string]$dataRow[6])).UtcTicks | Should -Be $knownTicks
        $dataRow[7] | Should -Be '100'
        $dataRow[8] | Should -Be '200'
        $dataRow[9] | Should -Be '300'
        $dataRow[10] | Should -Be '400'
        $dataRow[11] | Should -Be '50'

        $model.FolderSubtreeNewestUtcTicks[0] = [long]0
        $zeroLists = Copy-SapwoodCompactModelLists -Source $model
        $zeroSnapshot = @{
            UiModelLists        = $zeroLists
            SelectedFolderIndex = 0
            SelectedFolderPath  = 'C:\TotalsFixture'
        }
        $zeroRow = @(Get-SapwoodCsvExportFolderTotalsRowsFromSnapshot -Snapshot $zeroSnapshot)[1]
        $zeroRow[6] | Should -Be ''
    }

    It 'writes age and last activity columns through the FolderTotals export scope' {
        $session = New-CsvExportScanSessionSnapshotFields
        $knownTicks = ([DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T08:30:00'), [DateTimeKind]::Utc)).Ticks
        $model = New-SapwoodCompactModel -RootFolderName 'C:\TotalsFixture'
        $model.FolderSubtreeLogicalBytes[0] = [long]500
        $model.FolderSubtreeNewestUtcTicks[0] = $knownTicks
        $model.FolderAgeSubtreeBytes0[0] = [long]77
        $lists = Copy-SapwoodCompactModelLists -Source $model

        $snapshot = @{
            ScopeKind                  = 'FolderTotals'
            ExportScope                = 'FolderTotals;Folder=C:\TotalsFixture'
            ScanState                  = $script:SapwoodScanState_Completed
            RootPath                   = 'C:\TotalsFixture'
            SelectedFolderIndex        = 0
            SelectedFolderPath         = 'C:\TotalsFixture'
            UiModelLists               = $lists
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults           = $false
        } + $session

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodFolderTotalsCsv_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'totals.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot
            $dataLines = Get-SapwoodCsvExportDataLines -Path $exportPath
            $dataLines[0] | Should -Match 'LastActivity'
            $dataLines[0] | Should -Match 'Age0Bytes'
            $dataLines[1] | Should -Match ',77,'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
