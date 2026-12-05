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

    function New-GridNavigationTestModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $denied = AddFolder -Model $model -Name 'denied' -ParentIndex 0
        $null = AddFile -Model $model -Name 'target.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]900) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]1) -Flags ([byte]0)
        $model.FolderSubtreeLogicalBytes[0] = [long]900
        $model.FolderSubtreeLogicalBytes[$denied] = [long]0
        $model.FolderChildFolderStartIndices[0] = $denied
        $model.FolderChildFolderCounts[0] = 1
        $model.FolderOwnFileStartIndices[0] = 0
        return $model
    }
}

Describe 'Folder Details grid navigation' {
    It 'calls Select in tree for a folder row activate' {
        $window = New-SapwoodMainWindow
        $model = New-GridNavigationTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        Update-SapwoodFolderDetailsGrid -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $folderRow = @($grid.Items | Where-Object { $_.IsFolder -and $_.Name -eq 'denied' })[0]
        $grid.SelectedItem = $folderRow

        $script:SelectFolderInTreeCalls = @()
        $result = Invoke-SapwoodUiHandleFolderDetailsGridActivate -Window $window -TestOverride @{
            SelectFolderInTree = {
                param($Window, $FolderIndex, $FileIndex)
                $script:SelectFolderInTreeCalls += @{
                    FolderIndex = [int]$FolderIndex
                    FileIndex   = [int]$FileIndex
                }
            }
        }

        $result.Handled | Should -Be $true
        $result.Action | Should -Be 'SelectInTree'
        $script:SelectFolderInTreeCalls.Count | Should -Be 1
        $script:SelectFolderInTreeCalls[0].FolderIndex | Should -Be 1
        $script:SelectFolderInTreeCalls[0].FileIndex | Should -Be -1
    }

    It 'invokes Explorer reveal for a file row activate with expected ArgumentList' {
        $window = New-SapwoodMainWindow
        $model = New-GridNavigationTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        Update-SapwoodFolderDetailsGrid -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $fileRow = @($grid.Items | Where-Object { -not $_.IsFolder -and $_.Name -eq 'target.bin' })[0]
        $grid.SelectedItem = $fileRow

        $expectedPath = 'C:\ScanRoot\target.bin'
        $script:CapturedProcessStartInfo = $null
        $result = Invoke-SapwoodUiHandleFolderDetailsGridActivate -Window $window -TestOverride @{
            SkipProcessStart         = $true
            SuppressExplorerMessages = $true
            ProcessStartCallback     = { param($Psi) $script:CapturedProcessStartInfo = $Psi }
        }

        $result.Handled | Should -Be $true
        $result.Action | Should -Be 'OpenInExplorer'
        $result.OpenResult.Invoked | Should -Be $true
        $result.OpenResult.Result.Success | Should -Be $true
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $script:CapturedProcessStartInfo | Should -Be @('/select,', $expectedPath)
    }
}

Describe 'Largest Files grid navigation' {
    It 'opens Explorer for a file row activate without changing tree selection' {
        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $sub = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $null = AddFile -Model $model -Name 'large.bin' -ParentFolderIndex $sub `
            -LogicalBytes ([long]900) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]1) -Flags ([byte]0)
        $model.FolderSubtreeLogicalBytes[0] = [long]900
        $model.FolderSubtreeLogicalBytes[$sub] = [long]900
        $model.FolderChildFolderStartIndices[0] = $sub
        $model.FolderChildFolderCounts[0] = 1

        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $tree.Items[0].IsSelected = $true

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.LastHeapSnapshot = @([int]0)
        $ctx.ScanState = $script:SapwoodScanState_Completed

        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FilesGrid'
        $rows = Get-SapwoodLargestFilesGridRows `
            -ModelLists $ctx.UiModelLists `
            -HeapFileIndices $ctx.LastHeapSnapshot
        $filesGrid.ItemsSource = $rows
        $filesGrid.SelectedItem = $rows[0]

        $treeFolderBefore = Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem
        $ctxFolderBefore = (Get-SapwoodWindowUiScanContext -Window $window).SelectedFolderIndex

        $expectedPath = 'C:\ScanRoot\data\large.bin'
        $script:SelectFolderInTreeCalls = @()
        $script:CapturedProcessStartInfo = $null
        $result = Invoke-SapwoodUiHandleLargestFilesGridActivate -Window $window -TestOverride @{
            SkipProcessStart         = $true
            SuppressExplorerMessages = $true
            ProcessStartCallback     = { param($Psi) $script:CapturedProcessStartInfo = $Psi }
            SelectFolderInTree       = {
                param($Window, $FolderIndex, $FileIndex)
                $script:SelectFolderInTreeCalls += @{
                    FolderIndex = [int]$FolderIndex
                    FileIndex   = [int]$FileIndex
                }
            }
        }

        $result.Handled | Should -Be $true
        $result.Action | Should -Be 'OpenInExplorer'
        $result.OpenResult.Invoked | Should -Be $true
        $result.OpenResult.Result.Success | Should -Be $true
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $script:CapturedProcessStartInfo | Should -Be @('/select,', $expectedPath)
        $script:SelectFolderInTreeCalls.Count | Should -Be 0
        Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem | Should -Be $treeFolderBefore
        (Get-SapwoodWindowUiScanContext -Window $window).SelectedFolderIndex | Should -Be $ctxFolderBefore
    }
}

Describe 'Issues grid navigation' {
    It 'selects an access-denied folder in the tree when the issue path resolves' {
        $window = New-SapwoodMainWindow
        $model = New-GridNavigationTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesGrid'
        $issueRow = [pscustomobject]@{
            Timestamp = '2020-01-01 00:00:00'
            Category  = 'Access denied'
            Operation = 'Enumerate'
            Path      = 'C:\ScanRoot\denied'
            Message   = 'access denied'
        }
        $issuesGrid.ItemsSource = @($issueRow)
        $issuesGrid.SelectedItem = $issueRow

        $result = Invoke-SapwoodUiHandleIssuesGridActivate -Window $window
        $result.Handled | Should -Be $true
        $result.Navigated | Should -Be $true
        $result.FolderIndex | Should -Be 1

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem | Should -Be 1
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.SelectedFolderIndex | Should -Be 1
        $tree.Items[0].IsExpanded | Should -Be $true
    }
}
