BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Get-SapwoodExplorerArgumentList {
        param(
            [System.Diagnostics.ProcessStartInfo] $ProcessStartInfo
        )

        $collected = @()
        foreach ($entry in $ProcessStartInfo.ArgumentList) {
            $collected += [string]$entry
        }

        return $collected
    }

    function New-FindScanModel {
        param(
            [int] $MatchingFileCount = 2
        )

        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $model.FolderOwnFileStartIndices[0] = 0
        $model.FolderChildFolderStartIndices[0] = 1

        $null = AddFile -Model $model -Name 'report.log' -ParentFolderIndex 0 `
            -LogicalBytes 50L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'repor' -ParentFolderIndex 0 `
            -LogicalBytes 80L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'REPORTS' -ParentFolderIndex 0 `
            -LogicalBytes 10L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)

        for ($i = 0; $i -lt $MatchingFileCount; $i++) {
            $null = AddFile -Model $model -Name ('hit-{0:d4}' -f $i) -ParentFolderIndex 0 `
                -LogicalBytes ([long]($i + 1)) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
                -UtcTicks 0L -Flags ([byte]0)
        }

        return $model
    }

    function Get-FindGridNames {
        param($Grid)

        $names = [System.Collections.Generic.List[string]]::new()
        foreach ($row in @($Grid.ItemsSource)) {
            if ($null -eq $row) {
                continue
            }

            if ($row -is [System.Collections.IDictionary]) {
                $null = $names.Add([string]$row['Name'])
            }
            else {
                $null = $names.Add([string]$row.Name)
            }
        }

        return $names
    }

    function New-FindRowActionsTestModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $dataIndex = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $model.FolderChildFolderStartIndices[0] = $dataIndex
        $model.FolderOwnFileStartIndices[$dataIndex] = 0
        $model.FolderSubtreeLogicalBytes[0] = [long]500
        $model.FolderSubtreeLogicalBytes[$dataIndex] = [long]500

        $null = AddFile -Model $model -Name 'needle.txt' -ParentFolderIndex $dataIndex `
            -LogicalBytes ([long]500) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]1) -Flags ([byte]0)

        return $model
    }
}

Describe 'Find tab substring search' {
    It 'matches Report against report.log and REPORTS but not repor' {
        $model = New-FindScanModel -MatchingFileCount 0
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $findBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindTextBox'
        $findBox.Text = 'R'
        Invoke-SapwoodUiRunFind -Window $window

        $ctx.FindHasRun | Should -Be $false
        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindGrid'
        @(Get-FindGridNames -Grid $grid).Count | Should -Be 0
        $status = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $status.Text | Should -Be $script:SapwoodFindMinLengthStatus

        $findBox.Text = 'Report'
        Invoke-SapwoodUiRunFind -Window $window

        $names = @(Get-FindGridNames -Grid $grid)
        $names.Count | Should -Be 2
        $names[0] | Should -Be 'report.log'
        $names | Should -Be @('report.log', 'REPORTS')
        $names -contains 'repor' | Should -Be $false
        $ctx.FindIsCapped | Should -Be $false

        $ctx.ScanState = $script:SapwoodScanState_Scanning
        Update-SapwoodFindTabPresentation -Window $window
        $tab = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindTabItem'
        $tab.Header | Should -Be 'Find (provisional)'
        $banner = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindResultsBannerText'
        $banner.Text | Should -Match 'running scan'
    }

    It 'returns 1000 rows and the cap banner for 1200 matching names' {
        $model = New-FindScanModel -MatchingFileCount 1200
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $findBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindTextBox'
        $findBox.Text = 'hit-'
        Invoke-SapwoodUiRunFind -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindGrid'
        @(Get-FindGridNames -Grid $grid).Count | Should -Be $script:SapwoodFindMaxResults
        $ctx.FindIsCapped | Should -Be $true
        $banner = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindResultsBannerText'
        $banner.Text | Should -Be $script:SapwoodFindCapBanner

        $null = $ctx.UiModelLists.FileNames.Add('hit-extra.log')
        $null = $ctx.UiModelLists.FileLogicalBytes.Add(1L)
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        @(Get-FindGridNames -Grid $grid).Count | Should -Be $script:SapwoodFindMaxResults
        (@(Get-FindGridNames -Grid $grid) -contains 'hit-extra.log') | Should -Be $false
    }
}

Describe 'Find row actions and export' {
    It 'Show in tree selects the folder for a folder row and the parent for a file row' {
        $window = New-SapwoodMainWindow
        $model = New-FindRowActionsTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $findBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindTextBox'
        $findBox.Text = 'data'
        Invoke-SapwoodUiRunFind -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindGrid'
        $folderRow = @($grid.ItemsSource | Where-Object { [string]$_.Kind -eq 'Folder' })[0]
        $grid.SelectedItem = $folderRow
        Update-SapwoodUiPathActionFromFindSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true
        $result.FileRowSelected | Should -Be $false
        Get-SapwoodTreeItemFolderIndex -Item (Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree').SelectedItem | Should -Be 1

        $findBox.Text = 'needle'
        Invoke-SapwoodUiRunFind -Window $window
        $fileRow = @($grid.ItemsSource | Where-Object { [string]$_.Kind -eq 'File' })[0]
        $fileRow | Should -Not -BeNullOrEmpty
        $grid.SelectedItem = $fileRow
        Update-SapwoodUiPathActionFromFindSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true
        $result.FileRowSelected | Should -Be $true
        Get-SapwoodTreeItemFolderIndex -Item (Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree').SelectedItem | Should -Be 1
    }

    It 'double-click/Enter on a folder row selects it in the tree and on a file row opens Explorer' {
        $window = New-SapwoodMainWindow
        $model = New-FindRowActionsTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $findBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindTextBox'
        $findBox.Text = 'data'
        Invoke-SapwoodUiRunFind -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindGrid'
        $folderRow = @($grid.ItemsSource | Where-Object { [string]$_.Kind -eq 'Folder' })[0]
        $grid.SelectedItem = $folderRow

        $script:SelectFolderInTreeCalls = @()
        $folderActivate = Invoke-SapwoodUiHandleFindGridActivate -Window $window -TestOverride @{
            SelectFolderInTree = {
                param($Window, $FolderIndex, $FileIndex)
                $script:SelectFolderInTreeCalls += @{
                    FolderIndex = [int]$FolderIndex
                    FileIndex   = [int]$FileIndex
                }
            }
        }
        $folderActivate.Handled | Should -Be $true
        $folderActivate.Action | Should -Be 'SelectInTree'
        $script:SelectFolderInTreeCalls.Count | Should -Be 1
        $script:SelectFolderInTreeCalls[0].FolderIndex | Should -Be 1
        $script:SelectFolderInTreeCalls[0].FileIndex | Should -Be -1

        $findBox.Text = 'needle'
        Invoke-SapwoodUiRunFind -Window $window
        $fileRow = @($grid.ItemsSource | Where-Object { [string]$_.Kind -eq 'File' })[0]
        $grid.SelectedItem = $fileRow

        $expectedPath = 'C:\ScanRoot\data\needle.txt'
        $script:CapturedProcessStartInfo = $null
        $fileActivate = Invoke-SapwoodUiHandleFindGridActivate -Window $window -TestOverride @{
            SkipProcessStart         = $true
            SuppressExplorerMessages = $true
            ProcessStartCallback     = { param($Psi) $script:CapturedProcessStartInfo = $Psi }
        }
        $fileActivate.Handled | Should -Be $true
        $fileActivate.Action | Should -Be 'OpenInExplorer'
        $fileActivate.OpenResult.Invoked | Should -Be $true
        $fileActivate.OpenResult.Result.Success | Should -Be $true
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $script:CapturedProcessStartInfo | Should -Be @('/select,', $expectedPath)
    }

    It 'CSV export preamble includes the find term and cap metadata' {
        $window = New-SapwoodMainWindow
        $model = New-FindScanModel -MatchingFileCount 0
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $findBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FindTextBox'
        $findBox.Text = 'Report'
        Invoke-SapwoodUiRunFind -Window $window

        $snapshot = New-SapwoodCsvExportUiSnapshot -Window $window
        $snapshot.ScopeKind | Should -Be 'Find'
        $snapshot.ExportScope | Should -Be 'CurrentView:Find'

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodFindCsv_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'find.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot
            $text = [System.IO.File]::ReadAllText($exportPath)
            $text | Should -Match '# FindTerm: Report'
            $text | Should -Match '# FindResultsCapped: false'
            $text | Should -Match '# ExportScope: CurrentView:Find'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
