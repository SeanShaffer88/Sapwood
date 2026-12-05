BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-IssuesShowInTreeTestModel {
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

Describe 'Issue path Show in tree resolution' {
    It 'resolves an access-denied folder issue path to a Show in tree target' {
        $model = New-IssuesShowInTreeTestModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $issueRow = [pscustomobject]@{
            Path = 'C:\ScanRoot\denied'
        }

        $target = Get-SapwoodShowInTreeTargetFromIssuesRow -Row $issueRow -ModelLists $lists

        $target | Should -Not -Be $null
        $target.FolderIndex | Should -Be 1
        $target.FileIndex | Should -Be -1
    }

    It 'returns null when the issue path was never added to the scan model' {
        $model = New-IssuesShowInTreeTestModel
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $issueRow = [pscustomobject]@{
            Path = 'C:\ScanRoot\missing\never-scanned'
        }

        $target = Get-SapwoodShowInTreeTargetFromIssuesRow -Row $issueRow -ModelLists $lists

        $target | Should -Be $null
    }
}

Describe 'Issues selection Show in tree' {
    It 'enables Show in tree and navigates for an access-denied folder issue row' {
        $window = New-SapwoodMainWindow
        $model = New-IssuesShowInTreeTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesGrid'
        $issueRow = [pscustomobject]@{
            Timestamp = '2020-01-01 00:00:00'
            Category  = 'AccessDenied'
            Operation = 'Enumerate'
            Path      = 'C:\ScanRoot\denied'
            Message   = 'access denied'
        }
        $issuesGrid.ItemsSource = @($issueRow)
        $issuesGrid.SelectedItem = $issueRow
        Update-SapwoodUiPathActionFromIssuesSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $showButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ShowInTreeButton'
        $showButton.IsEnabled | Should -Be $true

        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem | Should -Be 1
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.SelectedFolderIndex | Should -Be 1
        $tree.Items[0].IsExpanded | Should -Be $true
    }

    It 'leaves the tree unchanged when Show in tree is invoked for an unresolved issue path' {
        $window = New-SapwoodMainWindow
        $model = New-IssuesShowInTreeTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.IsSelected = $true
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.SelectedFolderIndex | Should -Be 0

        $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesGrid'
        $issueRow = [pscustomobject]@{
            Timestamp = '2020-01-01 00:00:00'
            Category  = 'EnumerationFailed'
            Operation = 'Enumerate'
            Path      = 'C:\ScanRoot\missing\never-scanned'
            Message   = 'not in model'
        }
        $issuesGrid.ItemsSource = @($issueRow)
        $issuesGrid.SelectedItem = $issueRow
        Update-SapwoodUiPathActionFromIssuesSelection -Window $window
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
