BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Get-TopFolderPaths {
        param($Grid)

        $paths = [System.Collections.Generic.List[string]]::new()
        foreach ($row in @($Grid.ItemsSource)) {
            if ($null -eq $row) {
                continue
            }

            if ($row -is [System.Collections.IDictionary]) {
                $null = $paths.Add([string]$row['Path'])
            }
            else {
                $null = $paths.Add([string]$row.Path)
            }
        }

        return $paths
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

Describe 'Top Folders scopes' {
    It 'ranks a folder with direct own bytes above a folder whose bytes are only in a child' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $direct = AddFolder -Model $model -Name 'direct' -ParentIndex 0
        $holder = AddFolder -Model $model -Name 'holder' -ParentIndex 0
        $child = AddFolder -Model $model -Name 'child' -ParentIndex $holder
        [long] $oneMib = 1024L * 1024L
        for ($i = 0; $i -lt 10; $i++) {
            $null = AddFile -Model $model -Name ('f{0}.bin' -f $i) -ParentFolderIndex $direct `
                -LogicalBytes $oneMib -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
                -UtcTicks 0L -Flags ([byte]0)
            Add-SapwoodFolderOwnFileAggregate -Model $model -FolderIndex $direct `
                -LogicalBytes $oneMib -Flags ([byte]0) -ScanStartedUtcTicks 0L -FileUtcTicks 0L
        }

        $null = AddFile -Model $model -Name 'nested.bin' -ParentFolderIndex $child `
            -LogicalBytes ($oneMib * 20) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks 0L -Flags ([byte]0)
        Add-SapwoodFolderOwnFileAggregate -Model $model -FolderIndex $child `
            -LogicalBytes ($oneMib * 20) -Flags ([byte]0) -ScanStartedUtcTicks 0L -FileUtcTicks 0L
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $holder

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $view = Get-SapwoodTopFoldersView `
            -ModelLists $lists `
            -Scope $script:SapwoodTopFoldersScope_LargestOwnSize `
            -ScanState $script:SapwoodScanState_Completed

        $directPath = Get-FolderPath -Model $model -Index $direct
        $holderPath = Get-FolderPath -Model $model -Index $holder
        $paths = @($view.Rows | ForEach-Object { [string]$_['Path'] })
        ([array]::IndexOf($paths, $directPath) -lt [array]::IndexOf($paths, $holderPath)) | Should -Be $true
        $view.Rows[0]['OwnLogicalBytes'] | Should -Be ($oneMib * 20)
    }

    It 'ranks 50000 zero-byte own files ahead of a folder with fewer larger files' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $many = AddFolder -Model $model -Name 'many' -ParentIndex 0
        $few = AddFolder -Model $model -Name 'few' -ParentIndex 0
        $model.FolderOwnFileCounts[$many] = 50000
        $model.FolderOwnLogicalBytes[$many] = [long]0
        $model.FolderOwnFileCounts[$few] = 4
        $model.FolderOwnLogicalBytes[$few] = 104857600L

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $view = Get-SapwoodTopFoldersView `
            -ModelLists $lists `
            -Scope $script:SapwoodTopFoldersScope_MostOwnFiles `
            -ScanState $script:SapwoodScanState_Completed

        $view.Rows[0]['FolderIndex'] | Should -Be $many
        $view.Rows[0]['OwnFiles'] | Should -Be 50000
        $view.Rows[0]['OwnLogicalBytes'] | Should -Be 0L
    }

    It 'excludes an access-denied folder and the open folder ancestors while scanning' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $openParent = AddFolder -Model $model -Name 'open-parent' -ParentIndex 0
        $openChild = AddFolder -Model $model -Name 'open-child' -ParentIndex $openParent
        $closedLeaf = AddFolder -Model $model -Name 'closed-leaf' -ParentIndex 0
        $denied = AddFolder -Model $model -Name 'denied' -ParentIndex 0
        $model.FolderStatusBytes[$denied] = [byte]1

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $view = Get-SapwoodTopFoldersView `
            -ModelLists $lists `
            -Scope $script:SapwoodTopFoldersScope_Empty `
            -ScanState $script:SapwoodScanState_Scanning `
            -OpenFolderIndex $openChild

        $paths = @($view.Rows | ForEach-Object { [string]$_['Path'] })
        $paths.Count | Should -Be 1
        $paths[0] | Should -Be (Get-FolderPath -Model $model -Index $closedLeaf)
        $view.BannerText | Should -Match 'open folder'
        $view.QualifiedCount | Should -Be 1
    }

    It 'shows 1000 rows and a banner of 1500 empty folders' {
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

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'TopFoldersGrid'
        @(Get-TopFolderPaths -Grid $grid).Count | Should -Be $script:SapwoodTopFoldersMaxRows
        $banner = Get-SapwoodMainWindowNamedElement -Window $window -Name 'TopFoldersBannerText'
        $banner.Text | Should -Match '1,500 empty folders \(showing 1,000\)'
        (@(Get-TopFolderPaths -Grid $grid))[0] | Should -Be 'C:\ScanRoot\e0000'

        $ctx.ScanState = $script:SapwoodScanState_Scanning
        Update-SapwoodTopFoldersTabPresentation -Window $window
        $tab.Header | Should -Be 'Top Folders (provisional)'
    }

    It 'does not recompute on a scanning state refresh until Refresh is clicked' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $first = AddFolder -Model $model -Name 'first' -ParentIndex 0
        $second = AddFolder -Model $model -Name 'second' -ParentIndex 0
        $model.FolderOwnLogicalBytes[$first] = 10L
        $model.FolderOwnLogicalBytes[$second] = 20L

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.ScanState = $script:SapwoodScanState_Scanning
        $ctx.TopFoldersOpenFolderIndex = -1

        $tabControl = Get-SapwoodMainWindowNamedElement -Window $window -Name 'DetailViewsTabControl'
        $tab = Get-SapwoodMainWindowNamedElement -Window $window -Name 'TopFoldersTabItem'
        $tabControl.SelectedItem = $tab

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'TopFoldersGrid'
        (@(Get-TopFolderPaths -Grid $grid))[0] | Should -Be 'C:\ScanRoot\second'

        $ctx.UiModelLists.FolderOwnLogicalBytes[$first] = 100L
        Update-SapwoodUiScanStatePresentation -Window $window
        (@(Get-TopFolderPaths -Grid $grid))[0] | Should -Be 'C:\ScanRoot\second'

        Invoke-SapwoodUiRefreshTopFolders -Window $window
        (@(Get-TopFolderPaths -Grid $grid))[0] | Should -Be 'C:\ScanRoot\first'
    }
}
