BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-ShowInTreeTestModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $data = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $null = AddFile -Model $model -Name 'big.bin' -ParentFolderIndex $data `
            -LogicalBytes ([long]900) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]1) -Flags ([byte]0)
        $model.FolderSubtreeLogicalBytes[0] = [long]900
        $model.FolderSubtreeLogicalBytes[$data] = [long]900
        $model.FolderChildFolderStartIndices[0] = $data
        $model.FolderOwnFileStartIndices[$data] = 0
        return $model
    }
}

Describe 'Show in tree' {
    It 'selects the parent folder from a Largest Files row and the file in Folder Details' {
        $window = New-SapwoodMainWindow
        $model = New-ShowInTreeTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.LastHeapSnapshot = @(0)
        $null = Update-SapwoodLargestFilesGrid -Window $window -ForceRefresh

        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FilesGrid'
        $fileRow = @($filesGrid.Items)[0]
        $filesGrid.SelectedItem = $fileRow
        Update-SapwoodUiPathActionFromLargestFilesSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $showButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ShowInTreeButton'
        $showButton.IsEnabled | Should -Be $true

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true
        $result.FileRowSelected | Should -Be $true

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem | Should -Be 1
        $ctx.SelectedFolderIndex | Should -Be 1
        $tree.Items[0].IsExpanded | Should -Be $true

        $details = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $details.SelectedItem.Name | Should -Be 'big.bin'
        $details.SelectedItem.FileIndex | Should -Be 0
    }

    It 'leaves the tree selection unchanged when the path is not in the scan' {
        $window = New-SapwoodMainWindow
        $model = New-ShowInTreeTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.IsSelected = $true
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.SelectedFolderIndex | Should -Be 0

        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FilesGrid'
        $unresolved = @{ Path = 'D:\outside\missing.bin' }
        $filesGrid.ItemsSource = @($unresolved)
        $filesGrid.SelectedItem = $unresolved
        Update-SapwoodUiPathActionFromLargestFilesSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $showButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ShowInTreeButton'
        $showButton.IsEnabled | Should -Be $false

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $false
        $result.StatusMessage | Should -Be $script:SapwoodStatusPathNotInScanResults
        Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem | Should -Be 0
        $ctx.SelectedFolderIndex | Should -Be 0

        $status = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $status.Text | Should -Be $script:SapwoodStatusPathNotInScanResults
    }
}
