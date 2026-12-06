BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }
}

Describe 'Folder tree percent bar fill width' {
    It 'scales child bytes against parent subtree on the track width' {
        [double] $width = Get-SapwoodFolderTreePercentBarFillWidth `
            -ChildSubtreeLogicalBytes 25 `
            -ParentSubtreeLogicalBytes 100 `
            -TrackWidth 72
        $width | Should -Be 18.0
    }

    It 'uses full track width when child subtree exceeds parent' {
        [double] $width = Get-SapwoodFolderTreePercentBarFillWidth `
            -ChildSubtreeLogicalBytes 150 `
            -ParentSubtreeLogicalBytes 100 `
            -TrackWidth 72
        $width | Should -Be 72.0
    }
}

Describe 'Folder tree header visual lazy materialization' {
    It 'creates header visuals only for expanded direct children' {
        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $mid = AddFolder -Model $model -Name 'mid' -ParentIndex 0
        $leaf = AddFolder -Model $model -Name 'leaf' -ParentIndex $mid
        $model.FolderSubtreeLogicalBytes[0] = [long]3000
        $model.FolderSubtreeLogicalBytes[$mid] = [long]2000
        $model.FolderSubtreeLogicalBytes[$leaf] = [long]2000
        $model.FolderChildFolderStartIndices[0] = $mid
        $model.FolderChildFolderStartIndices[$mid] = $leaf
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $root = $tree.Items[0]
        $root.Tag.Elements.NameText.Text | Should -Be 'root'
        $root.Tag.Elements.FillBorder.Width | Should -Be 72.0

        $root.IsExpanded = $true
        $midItem = $root.Items[0]
        $midItem.Tag.Elements.NameText.Text | Should -Be 'mid'
        $midItem.Tag.Elements.FillBorder.Width | Should -Be 48.0
        $midItem.Items[0].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
        $ctx.FolderTreeItems.ContainsKey($leaf) | Should -Be $false
    }
}
