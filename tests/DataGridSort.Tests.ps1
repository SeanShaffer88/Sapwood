BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-DataGridSortSnapshot {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $model.FolderSubtreeLogicalBytes[0] = [long]10000

        $big = AddFolder -Model $model -Name 'big' -ParentIndex 0
        $small = AddFolder -Model $model -Name 'small' -ParentIndex 0
        $model.FolderChildFolderStartIndices[0] = $big
        $model.FolderChildFolderCounts[0] = 2
        $model.FolderSubtreeLogicalBytes[$big] = [long]5000
        $model.FolderSubtreeLogicalBytes[$small] = [long]1000

        $null = AddFile -Model $model -Name 'zebra.dat' -ParentFolderIndex 0 `
            -LogicalBytes ([long]3000) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'alpha.dat' -ParentFolderIndex 0 `
            -LogicalBytes ([long]3000) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'tiny.dat' -ParentFolderIndex 0 `
            -LogicalBytes ([long]100) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)

        return Copy-SapwoodCompactModelLists -Source $model
    }

    function Invoke-DataGridColumnSortClick {
        param(
            [System.Windows.Controls.DataGrid] $Grid,
            [System.Windows.Controls.DataGridColumn] $Column
        )

        $eventArgs = [System.Windows.Controls.DataGridSortingEventArgs]::new($Column)
        $onSorting = [System.Windows.Controls.DataGrid].GetMethod(
            'OnSorting',
            [System.Reflection.BindingFlags]'Instance, NonPublic')
        $null = $onSorting.Invoke($Grid, @($eventArgs))
        return $eventArgs
    }
}

Describe 'DataGrid header-click sort' {
    It 'sorts Folder Details Logical ascending on the second click without SortDescriptions' {
        $window = New-SapwoodMainWindow
        $lists = New-DataGridSortSnapshot
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        Update-SapwoodFolderDetailsGrid -Window $window | Out-Null

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $logicalColumn = @($grid.Columns | Where-Object { [string]$_.Header -eq 'Logical' })[0]
        @($grid.Items | ForEach-Object { $_.Name })[0] | Should -Be 'big'

        $first = Invoke-DataGridColumnSortClick -Grid $grid -Column $logicalColumn
        $second = Invoke-DataGridColumnSortClick -Grid $grid -Column $logicalColumn

        $first.Handled | Should -Be $true
        $second.Handled | Should -Be $true
        $grid.Items.SortDescriptions.Count | Should -Be 0
        $logicalColumn.SortDirection | Should -Be ([System.ComponentModel.ListSortDirection]::Ascending)
        @($grid.Items | ForEach-Object { $_.Name }) | Should -Be @('tiny.dat', 'small', 'alpha.dat', 'zebra.dat', 'big')
    }

    It 'keeps the chosen Folder Details order when a drain rebuilds the rows' {
        $window = New-SapwoodMainWindow
        $lists = New-DataGridSortSnapshot
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        Update-SapwoodFolderDetailsGrid -Window $window | Out-Null

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $logicalColumn = @($grid.Columns | Where-Object { [string]$_.Header -eq 'Logical' })[0]
        Invoke-DataGridColumnSortClick -Grid $grid -Column $logicalColumn | Out-Null
        Invoke-DataGridColumnSortClick -Grid $grid -Column $logicalColumn | Out-Null

        $statusList = Get-SapwoodUiOwnedList -ModelLists $lists -Name 'FolderStatusBytes'
        $statusList[1] = [byte]1
        $ctx['LastFolderDetailsSignature'] = $null
        Update-SapwoodFolderDetailsGrid -Window $window | Out-Null

        @($grid.Items | ForEach-Object { $_.Name }) | Should -Be @('tiny.dat', 'small', 'alpha.dat', 'zebra.dat', 'big')
        $grid.Items.SortDescriptions.Count | Should -Be 0
    }

    It 'returns Folder Details to logical descending when a new scan starts' {
        $window = New-SapwoodMainWindow
        $lists = New-DataGridSortSnapshot
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = $lists
        Update-SapwoodFolderDetailsGrid -Window $window | Out-Null

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $logicalColumn = @($grid.Columns | Where-Object { [string]$_.Header -eq 'Logical' })[0]
        Invoke-DataGridColumnSortClick -Grid $grid -Column $logicalColumn | Out-Null
        Invoke-DataGridColumnSortClick -Grid $grid -Column $logicalColumn | Out-Null

        Reset-SapwoodDataGridSortState -Window $window

        @($grid.Items | ForEach-Object { $_.Name }) | Should -Be @('big', 'alpha.dat', 'zebra.dat', 'small', 'tiny.dat')
        $logicalColumn.SortDirection | Should -Be ([System.ComponentModel.ListSortDirection]::Descending)
        $null -eq (Get-SapwoodDataGridSortState -Window $window -GridName 'FolderDetailsGrid') | Should -Be $true
    }
}
