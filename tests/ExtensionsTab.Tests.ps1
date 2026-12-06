BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-ExtensionsScopeModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $model.FolderOwnFileStartIndices[0] = 0
        $model.FolderChildFolderStartIndices[0] = 1

        $null = AddFile -Model $model -Name 'a.txt' -ParentFolderIndex 0 `
            -LogicalBytes 10L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'b.log' -ParentFolderIndex 0 `
            -LogicalBytes 20L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)

        $child = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $model.FolderOwnFileStartIndices[$child] = 2
        $model.FolderChildFolderStartIndices[$child] = 2
        $null = AddFile -Model $model -Name 'c.txt' -ParentFolderIndex $child `
            -LogicalBytes 100L -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)

        $model.FolderOwnFileCounts[0] = 2
        $model.FolderOwnFileCounts[$child] = 1
        $model.FolderSubtreeFileCounts[0] = 3
        $model.FolderSubtreeFileCounts[$child] = 1
        $model.FolderSubtreeLogicalBytes[0] = 130L
        $model.FolderSubtreeLogicalBytes[$child] = 100L
        return $model
    }

    function Get-ExtensionsRowBytes {
        param($Rows, [string] $Extension)
        foreach ($row in @($Rows)) {
            if ([string]$row.Extension -eq $Extension) {
                return [long]$row.LogicalBytes
            }
        }

        return $null
    }
}

Describe 'Extensions scope aggregation' {
    It 'sums This folder from the own-file range only' {
        $model = New-ExtensionsScopeModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $view = Get-SapwoodExtensionScopeView `
            -Scope $script:SapwoodExtensionScope_ThisFolder `
            -ModelLists $lists `
            -FolderIndex 0

        $view.ScopeLabel | Should -Be 'This folder'
        (Get-ExtensionsRowBytes -Rows $view.Rows -Extension 'txt') | Should -Be 10L
        (Get-ExtensionsRowBytes -Rows $view.Rows -Extension 'log') | Should -Be 20L
        (Get-ExtensionsRowBytes -Rows $view.Rows -Extension 'txt') + (Get-ExtensionsRowBytes -Rows $view.Rows -Extension 'log') | Should -Be 30L
        @($view.Rows).Count | Should -Be 2
    }

    It 'matches whole-scan rows to the worker rollup dictionaries' {
        $model = New-ExtensionsScopeModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $worker = @{}
        Initialize-SapwoodWorkerExtensionRollup -WorkerState $worker
        Add-SapwoodExtensionRollupFile -WorkerState $worker -FileName 'a.txt' -LogicalBytes 10L
        Add-SapwoodExtensionRollupFile -WorkerState $worker -FileName 'b.log' -LogicalBytes 20L
        Add-SapwoodExtensionRollupFile -WorkerState $worker -FileName 'c.txt' -LogicalBytes 100L

        $view = Get-SapwoodExtensionScopeView `
            -Scope $script:SapwoodExtensionScope_WholeScan `
            -ModelLists $lists `
            -RollupBytes $worker['ExtensionRollupBytes'] `
            -RollupCounts $worker['ExtensionRollupCounts'] `
            -RollupTruncated ([bool]$worker['ExtensionRollupTruncated'])

        $view.ScopeText | Should -Be 'Scope: Whole scan'
        (Get-ExtensionsRowBytes -Rows $view.Rows -Extension 'txt') | Should -Be ([long]$worker['ExtensionRollupBytes']['txt'])
        (Get-ExtensionsRowBytes -Rows $view.Rows -Extension 'log') | Should -Be ([long]$worker['ExtensionRollupBytes']['log'])
        foreach ($row in @($view.Rows)) {
            [int]$row.Files | Should -Be ([int]$worker['ExtensionRollupCounts'][[string]$row.Extension])
        }
    }

    It 'shows Summarize for a subtree over the file budget and refuses the click' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $model.FolderSubtreeFileCounts[0] = $script:SapwoodExtensionSubtreeFileBudget + 1
        $model.FolderOwnFileCounts[0] = 1
        $lists = Copy-SapwoodCompactModelLists -Source $model

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        $ctx.SelectedFolderIndex = 0
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $tabControl = Get-SapwoodMainWindowNamedElement -Window $window -Name 'DetailViewsTabControl'
        $tabControl.SelectedItem = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExtensionsTabItem'
        $combo = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExtensionsScopeComboBox'
        $combo.SelectedIndex = 2

        $button = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExtensionsSummarizeButton'
        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExtensionsGrid'
        $banner = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExtensionsScopeBannerText'
        $button.Visibility | Should -Be ([System.Windows.Visibility]::Visible)
        @($grid.Items).Count | Should -Be 0
        $banner.Text | Should -Match 'This folder and subfolders'

        Invoke-SapwoodUiHandleExtensionsSummarize -Window $window

        $status = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $status.Text | Should -Be $script:SapwoodExtensionSubtreeRefusalStatus
        @($grid.Items).Count | Should -Be 0
        $button.Visibility | Should -Be ([System.Windows.Visibility]::Visible)
        $banner.Text | Should -Match 'whole-scan rollup'
    }
}
