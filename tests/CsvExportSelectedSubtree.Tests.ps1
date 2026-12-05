BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-SelectedSubtreeExportModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\Scan'
        $owned = AddFolder -Model $model -Name 'owned' -ParentIndex 0
        $sibling = AddFolder -Model $model -Name 'sibling' -ParentIndex 0
        $nested = AddFolder -Model $model -Name 'nested' -ParentIndex $owned
        $model.FolderChildFolderStartIndices[0] = $owned
        $model.FolderChildFolderStartIndices[$owned] = $nested
        $model.FolderSubtreeLogicalBytes[$owned] = [long]40
        $model.FolderSubtreeLogicalBytes[$nested] = [long]15
        $model.FolderSubtreeLogicalBytes[$sibling] = [long]9
        $model.FolderOwnLogicalBytes[$owned] = [long]25
        $model.FolderOwnFileCounts[$owned] = 2
        $model.FolderSubtreeFileCounts[$owned] = 3
        $model.FolderSubtreeFolderCounts[$owned] = 1
        $model.FolderSubtreeFileCounts[$nested] = 1
        $model.FolderAgeSubtreeBytes0[$nested] = [long]15
        return @{
            Model   = $model
            Owned   = $owned
            Sibling = $sibling
            Nested  = $nested
        }
    }

    function Get-SelectedSubtreeDataLines {
        param(
            [Parameter(Mandatory)]
            [hashtable] $Snapshot
        )

        $rows = @(Get-SapwoodCsvExportSelectedSubtreeRowsFromSnapshot -Snapshot $Snapshot)
        $lines = [System.Collections.Generic.List[string]]::new()
        foreach ($row in $rows) {
            $null = $lines.Add((($row | ForEach-Object { [string]$_ }) -join ','))
        }

        return @($lines)
    }
}

Describe 'Selected subtree CSV export' {
    It 'exports the selected child and its descendants and omits siblings' {
        $fixture = New-SelectedSubtreeExportModel
        $model = $fixture.Model
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $ownedPath = Get-FolderPath -Model $model -Index $fixture.Owned
        $snapshot = @{
            ScopeKind           = 'SelectedSubtree'
            UiModelLists        = $lists
            SelectedFolderIndex = $fixture.Owned
            SelectedFolderPath  = $ownedPath
            ExportScope         = ('SelectedSubtree;Folder={0}' -f $ownedPath)
            ScanState           = $script:SapwoodScanState_Completed
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults    = $false
        }

        $lines = @(Get-SelectedSubtreeDataLines -Snapshot $snapshot)
        $lines.Count | Should -Be 3
        $lines[0] | Should -Be 'FolderPath,SubtreeLogicalBytes,SubtreeFileCount,SubtreeFolderCount,OwnLogicalBytes,OwnFileCount,CompressedSparseCount,Status,LastActivity,Age0Bytes,Age1Bytes,Age2Bytes,Age3Bytes,AgeUnknownBytes'
        $lines[1] | Should -Be 'C:\Scan\owned,40,3,1,25,2,0,,,0,0,0,0,0'
        $lines[2] | Should -Be 'C:\Scan\owned\nested,15,1,0,0,0,0,,,15,0,0,0,0'
        ($lines | Where-Object { $_ -like '*sibling*' }).Count | Should -Be 0
        $snapshot.SubtreeFolderCount | Should -Be '2'
    }

    It 'builds full paths in one forward pass and prefixes formula-like cells' {
        $model = New-SapwoodCompactModel -RootFolderName '=Scan'
        $child = AddFolder -Model $model -Name 'owned' -ParentIndex 0
        $model.FolderChildFolderStartIndices[0] = $child
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $selectedPath = Get-FolderPath -Model $model -Index 0
        $snapshot = @{
            ScopeKind                  = 'SelectedSubtree'
            ExportScope                = ('SelectedSubtree;Folder={0}' -f $selectedPath)
            UiModelLists               = $lists
            SelectedFolderIndex        = 0
            SelectedFolderPath         = $selectedPath
            ScanState                  = $script:SapwoodScanState_Completed
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults           = $false
            ScanIdentity               = 'TEST\subtree'
            ScanStartedUtcTicks        = [DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T12:00:00'), [DateTimeKind]::Utc).Ticks
            ScanFinishedUtcTicks       = [DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T12:07:00'), [DateTimeKind]::Utc).Ticks
        }

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSubtree_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'subtree.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot
            $text = [System.IO.File]::ReadAllText($exportPath, [System.Text.UTF8Encoding]::new($true))
            $text | Should -Match '# SelectedFolderPath: =Scan'
            $text | Should -Match '# SubtreeFolderCount: 2'
            $text | Should -Match "# ExportScope: SelectedSubtree;Folder==Scan"
            $text | Should -Match "'=Scan,"
            $text | Should -Match "'=Scan\\owned,"
            $text | Should -Not -Match '(?<=^|,)=Scan\\owned,'
        }
        finally {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'enables Export subtree when results are loaded and a folder is selected in the tree or Folder Details' {
        $window = New-SapwoodMainWindow
        $button = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExportSubtreeButton'
        $button.IsEnabled | Should -Be $false

        $fixture = New-SelectedSubtreeExportModel
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.ScanState = $script:SapwoodScanState_Completed
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $fixture.Model
        Update-SapwoodExportSubtreeButton -Window $window
        $button.IsEnabled | Should -Be $true

        $ctx.ScanState = $script:SapwoodScanState_Idle
        $ctx.UiModelLists = $null
        Update-SapwoodExportSubtreeButton -Window $window
        $button.IsEnabled | Should -Be $false

        $ctx.ScanState = $script:SapwoodScanState_Completed
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $fixture.Model
        $null = Update-SapwoodFolderDetailsGrid -Window $window
        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $folderRow = @($grid.Items | Where-Object { [bool]$_['IsFolder'] -and [int]$_['FolderIndex'] -eq $fixture.Owned })[0]
        $grid.SelectedItem = $folderRow
        (Get-SapwoodExportSubtreeFolderIndex -Window $window) | Should -Be $fixture.Owned
        (Test-SapwoodUiExportSubtreeAvailable -Window $window) | Should -Be $true
    }
}
