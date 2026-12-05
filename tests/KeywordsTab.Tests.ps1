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

    # C:\ScanRoot
    #   HR Salaries\            (folder 1; name matches "salar")
    #     salary-2024.xlsx      (file: salar)
    #     bonus-plan.docx       (file: bonus)
    #     notes.txt
    #   Projects\               (folder 2)
    #     Alpha\                (folder 3)
    #       contract-bonus.pdf  (file: contract, bonus)
    #   readme.md
    function New-KeywordsScanModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $hr = AddFolder -Model $model -Name 'HR Salaries' -ParentIndex 0
        $projects = AddFolder -Model $model -Name 'Projects' -ParentIndex 0
        $alpha = AddFolder -Model $model -Name 'Alpha' -ParentIndex $projects
        $model.FolderChildFolderStartIndices[0] = $hr
        $model.FolderChildFolderStartIndices[$projects] = $alpha

        $model.FolderOwnFileStartIndices[$hr] = 0
        $null = AddFile -Model $model -Name 'salary-2024.xlsx' -ParentFolderIndex $hr `
            -LogicalBytes 300L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown -UtcTicks 10L -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'bonus-plan.docx' -ParentFolderIndex $hr `
            -LogicalBytes 200L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown -UtcTicks 20L -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'notes.txt' -ParentFolderIndex $hr `
            -LogicalBytes 10L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown -UtcTicks 30L -Flags ([byte]0)

        $model.FolderOwnFileStartIndices[$alpha] = 3
        $null = AddFile -Model $model -Name 'contract-bonus.pdf' -ParentFolderIndex $alpha `
            -LogicalBytes 500L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown -UtcTicks 40L -Flags ([byte]0)

        $model.FolderOwnFileStartIndices[0] = 4
        $null = AddFile -Model $model -Name 'readme.md' -ParentFolderIndex 0 `
            -LogicalBytes 5L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown -UtcTicks 50L -Flags ([byte]0)

        $model.FolderSubtreeLogicalBytes[0] = 1015L
        $model.FolderSubtreeLogicalBytes[$hr] = 510L
        $model.FolderSubtreeLogicalBytes[$projects] = 500L
        $model.FolderSubtreeLogicalBytes[$alpha] = 500L

        return $model
    }

    function Get-RowValues {
        param($Rows, [string] $Key)

        $values = [System.Collections.Generic.List[object]]::new()
        foreach ($row in @($Rows)) {
            if ($null -eq $row) {
                continue
            }

            if ($row -is [System.Collections.IDictionary]) {
                $null = $values.Add($row[$Key])
            }
            else {
                $null = $values.Add($row.$Key)
            }
        }

        return $values
    }

    function New-KeywordsWindow {
        param($Model)

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $Model
        $ctx.ScanState = $script:SapwoodScanState_Completed
        return $window
    }
}

Describe 'Keyword list parsing' {
    It 'trims, drops short and duplicate lines, ignores comments, and keeps order' {
        $parsed = Get-SapwoodKeywordListFromText -Text "  Salary `r`nbonus`n# comment`nx`n`nSALARY`ncontract"
        $parsed.Keywords | Should -Be @('Salary', 'bonus', 'contract')
        $parsed.SkippedShort | Should -Be 1
        $parsed.SkippedDuplicate | Should -Be 1
        $parsed.Truncated | Should -Be $false
    }

    It 'returns no keywords for empty text and truncates past the keyword cap' {
        (Get-SapwoodKeywordListFromText -Text '').Keywords.Length | Should -Be 0
        $many = (1..12 | ForEach-Object { 'kw{0:d3}' -f $_ }) -join "`n"
        $parsed = Get-SapwoodKeywordListFromText -Text $many -MaxKeywords 10
        $parsed.Keywords.Length | Should -Be 10
        $parsed.Truncated | Should -Be $true
    }
}

Describe 'Keyword search over the compact model' {
    It 'counts folder and file hits per keyword with ordinal ignore-case substring matching' {
        $model = New-KeywordsScanModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $search = Invoke-SapwoodKeywordSearch -ModelLists $lists -Keywords @('salar', 'BONUS', 'contract', 'zzz')

        ($search.KeywordFolderHits -join ',') | Should -Be '1,0,0,0'
        ($search.KeywordFileHits -join ',') | Should -Be '1,2,1,0'
        ($search.KeywordFileBytes -join ',') | Should -Be '300,700,500,0'
        $search.FolderHitIndices.Count | Should -Be 1
        $search.FolderHitIndices[0] | Should -Be 1
        $search.FileHitIndices.Count | Should -Be 3
    }

    It 'ranks folders by own hits then subtree hits and marks name matches' {
        $model = New-KeywordsScanModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $search = Invoke-SapwoodKeywordSearch -ModelLists $lists -Keywords @('salar', 'bonus', 'contract')
        $view = Get-SapwoodKeywordFolderRows -Search $search -ModelLists $lists

        $view.IsCapped | Should -Be $false
        $names = @(Get-RowValues -Rows $view.Rows -Key 'Name')
        $names[0] | Should -Be 'HR Salaries'
        $kinds = @(Get-RowValues -Rows $view.Rows -Key 'Kind')
        $kinds[0] | Should -Be $script:SapwoodKeywordsFolderKind_NameMatch
        (Get-RowValues -Rows $view.Rows -Key 'Keywords')[0] | Should -Be 'salar'
        (Get-RowValues -Rows $view.Rows -Key 'OwnHits')[0] | Should -Be 2
        (Get-RowValues -Rows $view.Rows -Key 'SubtreeHits')[0] | Should -Be 2

        $root = @($view.Rows | Where-Object { [int]$_['FolderIndex'] -eq 0 })[0]
        $root.Kind | Should -Be $script:SapwoodKeywordsFolderKind_Hotspot
        $root.OwnHits | Should -Be 1
        $root.SubtreeHits | Should -Be 4

        $alpha = @($view.Rows | Where-Object { [string]$_['Name'] -eq 'Alpha' })[0]
        $alpha.OwnHits | Should -Be 1
        $alpha.SubtreeHits | Should -Be 1
        $alpha.Path | Should -Be 'C:\ScanRoot\Projects\Alpha'
    }

    It 'filters file rows to one keyword, joins keyword names, and sorts by logical bytes' {
        $model = New-KeywordsScanModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $search = Invoke-SapwoodKeywordSearch -ModelLists $lists -Keywords @('salar', 'bonus', 'contract')

        $all = Get-SapwoodKeywordFileRows -Search $search -ModelLists $lists
        @(Get-RowValues -Rows $all.Rows -Key 'Name') | Should -Be @('contract-bonus.pdf', 'salary-2024.xlsx', 'bonus-plan.docx')
        (Get-RowValues -Rows $all.Rows -Key 'Keywords')[0] | Should -Be 'bonus; contract'
        (Get-RowValues -Rows $all.Rows -Key 'Path')[0] | Should -Be 'C:\ScanRoot\Projects\Alpha\contract-bonus.pdf'

        $bonusOnly = Get-SapwoodKeywordFileRows -Search $search -ModelLists $lists -KeywordIndex 1
        $bonusOnly.TotalCount | Should -Be 2
        @(Get-RowValues -Rows $bonusOnly.Rows -Key 'Name') | Should -Be @('contract-bonus.pdf', 'bonus-plan.docx')

        $folderBonus = Get-SapwoodKeywordFolderRows -Search $search -ModelLists $lists -KeywordIndex 1
        $hr = @($folderBonus.Rows | Where-Object { [string]$_['Name'] -eq 'HR Salaries' })[0]
        $hr.Kind | Should -Be $script:SapwoodKeywordsFolderKind_Hotspot
        $hr.OwnHits | Should -Be 1
    }

    It 'caps folder and file rows while keeping exact totals' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $model.FolderOwnFileStartIndices[0] = 0
        for ($i = 0; $i -lt 1200; $i++) {
            $null = AddFile -Model $model -Name ('hit-{0:d4}.txt' -f $i) -ParentFolderIndex 0 `
                -LogicalBytes ([long]($i + 1)) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown -UtcTicks 0L -Flags ([byte]0)
        }

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $report = Get-SapwoodKeywordReport -ModelLists $lists -Keywords @('hit-')
        $report.FileRows.Count | Should -Be $script:SapwoodKeywordsMaxRows
        $report.FileTotal | Should -Be 1200
        $report.IsCapped | Should -Be $true
        $report.SummaryRows[0]['FileHits'] | Should -Be 1200
        (Get-RowValues -Rows $report.FileRows -Key 'Name')[0] | Should -Be 'hit-1199.txt'
    }
}

Describe 'Keywords tab UI' {
    It 'rejects an empty list, fills all three grids on Match, and selects the tab' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = "x`n "
        Invoke-SapwoodUiRunKeywords -Window $window
        $ctx.KeywordsHasRun | Should -Be $false
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock').Text | Should -Be $script:SapwoodKeywordsEmptyStatus

        $box.Text = "salar`nbonus`ncontract"
        Invoke-SapwoodUiRunKeywords -Window $window
        $ctx.KeywordsHasRun | Should -Be $true
        $ctx.KeywordsList | Should -Be @('salar', 'bonus', 'contract')
        (Test-SapwoodUiKeywordsTabIsSelected -Window $window) | Should -Be $true

        $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsSummaryGrid'
        @(Get-RowValues -Rows $summaryGrid.ItemsSource -Key 'Keyword') | Should -Be @('salar', 'bonus', 'contract')
        $foldersGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFoldersGrid'
        (Get-RowValues -Rows $foldersGrid.ItemsSource -Key 'Name')[0] | Should -Be 'HR Salaries'
        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesGrid'
        @($filesGrid.ItemsSource).Count | Should -Be 3
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesHeaderText').Text | Should -Match '3 shown of 3'
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsShowAllButton').IsEnabled | Should -Be $false
    }

    It 'filters detail grids from the summary selection and clears with All keywords' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = "salar`nbonus`ncontract"
        Invoke-SapwoodUiRunKeywords -Window $window

        $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsSummaryGrid'
        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesGrid'
        $bonusRow = @($summaryGrid.ItemsSource | Where-Object { [string]$_['Keyword'] -eq 'bonus' })[0]
        $summaryGrid.SelectedItem = $bonusRow
        Invoke-SapwoodUiHandleKeywordsSummarySelection -Window $window

        $ctx.KeywordsSelectedIndex | Should -Be 1
        @($filesGrid.ItemsSource).Count | Should -Be 2
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesHeaderText').Text | Should -Match 'for "bonus"'
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsShowAllButton').IsEnabled | Should -Be $true

        Invoke-SapwoodUiHandleKeywordsShowAll -Window $window
        $ctx.KeywordsSelectedIndex | Should -Be -1
        @($filesGrid.ItemsSource).Count | Should -Be 3
    }

    It 'shows provisional header and banner and keeps results across a drain tick' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists -Source $model
        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = 'bonus'
        Invoke-SapwoodUiRunKeywords -Window $window

        $ctx.ScanState = $script:SapwoodScanState_Scanning
        Update-SapwoodKeywordsTabPresentation -Window $window
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTabItem').Header | Should -Be 'Keywords (provisional)'
        (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsBannerText').Text | Should -Match 'running scan'

        $null = $ctx.UiModelLists.FileNames.Add('bonus-extra.txt')
        $null = $ctx.UiModelLists.FileLogicalBytes.Add(1L)
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesGrid'
        (@(Get-RowValues -Rows $filesGrid.ItemsSource -Key 'Name') -contains 'bonus-extra.txt') | Should -Be $false
    }

    It 'clears results but keeps the keyword text when scan results are cleared' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = 'bonus'
        Invoke-SapwoodUiRunKeywords -Window $window

        Clear-SapwoodUiKeywordsResults -Window $window
        $ctx.KeywordsHasRun | Should -Be $false
        $ctx.KeywordsSearch | Should -Be $null
        @((Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsSummaryGrid').ItemsSource).Count | Should -Be 0
        @((Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesGrid').ItemsSource).Count | Should -Be 0
        $box.Text | Should -Be 'bonus'
    }

    It 'loads a keyword file into the box and runs the match' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodKeywords_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $listPath = Join-Path $tempDir 'keywords.txt'
            [System.IO.File]::WriteAllText($listPath, "# sensitive`r`nsalar`r`n`r`nbonus`r`n")
            $result = Invoke-SapwoodUiHandleKeywordsLoad -Window $window -TestOverride @{ OpenKeywordFileDialogResult = $listPath }
            $result.Loaded | Should -Be $true
            $result.KeywordCount | Should -Be 2
            (Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox').Text | Should -Be ("salar" + [Environment]::NewLine + "bonus")
            $ctx.KeywordsHasRun | Should -Be $true
            $ctx.KeywordsList | Should -Be @('salar', 'bonus')

            $cancelled = Invoke-SapwoodUiHandleKeywordsLoad -Window $window -TestOverride @{ OpenKeywordFileDialogResult = $null }
            $cancelled.Loaded | Should -Be $false

            $missing = Invoke-SapwoodUiHandleKeywordsLoad -Window $window -TestOverride @{ OpenKeywordFileDialogResult = (Join-Path $tempDir 'missing.txt') }
            $missing.Loaded | Should -Be $false
            (Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock').Text | Should -Match 'Could not read the keyword file'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Keywords row actions and export' {
    It 'drives Show in tree from folder and file rows and tracks the active grid' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = "salar`nbonus`ncontract"
        Invoke-SapwoodUiRunKeywords -Window $window

        $foldersGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFoldersGrid'
        $alphaRow = @($foldersGrid.ItemsSource | Where-Object { [string]$_['Name'] -eq 'Alpha' })[0]
        $foldersGrid.SelectedItem = $alphaRow
        Set-SapwoodUiKeywordsActiveGrid -Window $window -GridName 'KeywordsFoldersGrid'
        Update-SapwoodUiPathActionFromKeywordsSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true
        $result.FileRowSelected | Should -Be $false
        Get-SapwoodTreeItemFolderIndex -Item (Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree').SelectedItem | Should -Be 3

        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesGrid'
        $fileRow = @($filesGrid.ItemsSource | Where-Object { [string]$_['Name'] -eq 'salary-2024.xlsx' })[0]
        $filesGrid.SelectedItem = $fileRow
        Set-SapwoodUiKeywordsActiveGrid -Window $window -GridName 'KeywordsFilesGrid'
        $foldersGrid.SelectedItem | Should -Be $null
        (Get-SapwoodUiActivePathListGrid -Window $window).Name | Should -Be 'KeywordsFilesGrid'
        Update-SapwoodUiPathActionFromKeywordsSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true
        $result.FileRowSelected | Should -Be $true
        Get-SapwoodTreeItemFolderIndex -Item (Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree').SelectedItem | Should -Be 1

        $script:KeywordsClipboardText = $null
        $copy = Invoke-SapwoodUiHandleCopyList -Window $window -TestOverride @{
            SetClipboardText = { param($Text) $script:KeywordsClipboardText = [string]$Text }
        }
        $copy.Copied | Should -Be $true
        $copy.LineCount | Should -Be 1
        $script:KeywordsClipboardText.Trim() | Should -Be 'C:\ScanRoot\HR Salaries\salary-2024.xlsx'
    }

    It 'activates a folder row into the tree and a file row into Explorer' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = "salar`nbonus"
        Invoke-SapwoodUiRunKeywords -Window $window

        $foldersGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFoldersGrid'
        $hrRow = @($foldersGrid.ItemsSource | Where-Object { [string]$_['Name'] -eq 'HR Salaries' })[0]
        $foldersGrid.SelectedItem = $hrRow
        Set-SapwoodUiKeywordsActiveGrid -Window $window -GridName 'KeywordsFoldersGrid'

        $script:KeywordSelectCalls = @()
        $folderActivate = Invoke-SapwoodUiHandleKeywordsGridActivate -Window $window -TestOverride @{
            SelectFolderInTree = {
                param($Window, $FolderIndex, $FileIndex)
                $script:KeywordSelectCalls += @{ FolderIndex = [int]$FolderIndex; FileIndex = [int]$FileIndex }
            }
        }
        $folderActivate.Handled | Should -Be $true
        $folderActivate.Action | Should -Be 'SelectInTree'
        $script:KeywordSelectCalls.Count | Should -Be 1
        $script:KeywordSelectCalls[0].FolderIndex | Should -Be 1

        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsFilesGrid'
        $fileRow = @($filesGrid.ItemsSource | Where-Object { [string]$_['Name'] -eq 'bonus-plan.docx' })[0]
        $filesGrid.SelectedItem = $fileRow
        Set-SapwoodUiKeywordsActiveGrid -Window $window -GridName 'KeywordsFilesGrid'

        $script:CapturedProcessStartInfo = $null
        $fileActivate = Invoke-SapwoodUiHandleKeywordsGridActivate -Window $window -TestOverride @{
            SkipProcessStart         = $true
            SuppressExplorerMessages = $true
            ProcessStartCallback     = { param($Psi) $script:CapturedProcessStartInfo = $Psi }
        }
        $fileActivate.Handled | Should -Be $true
        $fileActivate.Action | Should -Be 'OpenInExplorer'
        $fileActivate.OpenResult.Result.Success | Should -Be $true
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $script:CapturedProcessStartInfo | Should -Be @('/select,', 'C:\ScanRoot\HR Salaries\bonus-plan.docx')
    }

    It 'exports CurrentView:Keywords CSV with keyword preamble and Kind rows' {
        $model = New-KeywordsScanModel
        $window = New-KeywordsWindow -Model $model
        $box = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsTextBox'
        $box.Text = "salar`nbonus"
        Invoke-SapwoodUiRunKeywords -Window $window

        $summaryGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'KeywordsSummaryGrid'
        $summaryGrid.SelectedItem = @($summaryGrid.ItemsSource | Where-Object { [string]$_['Keyword'] -eq 'bonus' })[0]
        Invoke-SapwoodUiHandleKeywordsSummarySelection -Window $window

        $snapshot = New-SapwoodCsvExportUiSnapshot -Window $window
        $snapshot.ScopeKind | Should -Be 'Keywords'
        $snapshot.ExportScope | Should -Be 'CurrentView:Keywords'
        $snapshot.KeywordsSelected | Should -Be 'bonus'

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodKeywordsCsv_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'keywords.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot
            $text = [System.IO.File]::ReadAllText($exportPath)
            $text | Should -Match '# ExportScope: CurrentView:Keywords'
            $text | Should -Match '# Keywords: salar; bonus'
            $text | Should -Match '# KeywordsSelected: bonus'
            $text | Should -Match '# KeywordsResultsCapped: false'
            $text | Should -Match 'Kind,Name,Keywords,Path,LogicalBytes,Modified,FolderHits,FileHits,OwnHits,SubtreeHits'
            $text | Should -Match 'Keyword,salar,,,300,,1,1,,'
            $text | Should -Match 'Keyword,bonus,,,700,,0,2,,'
            $text | Should -Match 'Hotspot,HR Salaries,,C:\\ScanRoot\\HR Salaries,510,'
            $text | Should -Match 'File,bonus-plan.docx,bonus,C:\\ScanRoot\\HR Salaries\\bonus-plan.docx,200,'
            $text | Should -Not -Match 'salary-2024.xlsx'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Headless keyword report' {
    It 'adds a keywords block to the headless JSON for a fixture scan' {
        $fixtureRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $repoRoot 'tests\fixtures\standard-tree')
        $scanResult = Invoke-SapwoodHeadlessScan -RootPath $fixtureRoot

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodKeywordsHeadless_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $listPath = Join-Path $tempDir 'keywords.txt'
            $firstFile = [string]$scanResult.Model.FileNames[0]
            $probe = $firstFile.Substring(0, [Math]::Min(3, $firstFile.Length))
            [System.IO.File]::WriteAllText($listPath, ($probe + "`r`nno-such-keyword-xyz`r`n"))

            $outcome = Get-SapwoodHeadlessKeywordReport -ScanResult $scanResult -KeywordFile $listPath
            $outcome.ContainsKey('keywords') | Should -Be $true
            $block = $outcome['keywords']
            $block.keywordFile | Should -Be ([System.IO.Path]::GetFullPath($listPath))
            $block.keywords | Should -Be @($probe, 'no-such-keyword-xyz')
            $block.perKeyword.Count | Should -Be 2
            $block.perKeyword[1].fileHits | Should -Be 0
            ($block.fileMatchCount -ge 1) | Should -Be $true
            ($block.files.Count -ge 1) | Should -Be $true

            $missing = Get-SapwoodHeadlessKeywordReport -ScanResult $scanResult -KeywordFile (Join-Path $tempDir 'missing.txt')
            $missing.ContainsKey('keywordsError') | Should -Be $true
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
