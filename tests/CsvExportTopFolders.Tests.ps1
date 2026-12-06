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

    function Select-TopFoldersScope {
        param(
            $Window,
            [int] $SelectedIndex
        )

        $combo = Get-SapwoodMainWindowNamedElement -Window $Window -Name 'TopFoldersScopeComboBox'
        $combo.SelectedIndex = $SelectedIndex
    }
}

Describe 'Export-SapwoodCsvFromSnapshot TopFolders scope' {
    It 'includes scope name and row count metadata for a capped empty-folder fixture' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        for ($i = 0; $i -lt 1500; $i++) {
            $null = AddFolder -Model $model -Name ('e{0:d4}' -f $i) -ParentIndex 0
        }

        $model.FolderSubtreeFolderCounts[0] = 1500
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $tabControl = Get-SapwoodMainWindowNamedElement -Window $window -Name 'DetailViewsTabControl'
        $tab = Get-SapwoodMainWindowNamedElement -Window $window -Name 'TopFoldersTabItem'
        $tabControl.SelectedItem = $tab
        Select-TopFoldersScope -Window $window -SelectedIndex 2
        $null = Update-SapwoodTopFoldersGrid -Window $window -ForceRefresh

        $snapshot = New-SapwoodCsvExportUiSnapshot -Window $window
        $snapshot.ScopeKind | Should -Be 'TopFolders'
        $snapshot.ExportScope | Should -Be 'CurrentView:TopFolders'
        $snapshot.TopFoldersQualifiedCount | Should -Be 1500
        $snapshot.TopFoldersShownCount | Should -Be $script:SapwoodTopFoldersMaxRows
        $snapshot.TopFoldersIsCapped | Should -Be $true

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodTopFoldersCsv_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'top-folders.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot

            $comments = Get-SapwoodCsvExportCommentLines -Path $exportPath
            ($comments | Where-Object { $_ -like '# ExportScope: CurrentView:TopFolders' }).Count | Should -Be 1
            ($comments | Where-Object { $_ -like '# TopFoldersScope: Empty' }).Count | Should -Be 1
            ($comments | Where-Object { $_ -like '# TopFoldersQualifiedCount: 1500' }).Count | Should -Be 1
            ($comments | Where-Object { $_ -like '# TopFoldersShownCount: 1000' }).Count | Should -Be 1
            ($comments | Where-Object { $_ -like '# TopFoldersResultsCapped: true' }).Count | Should -Be 1
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
