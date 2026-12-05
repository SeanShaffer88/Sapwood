BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-ThreeLevelFolderSnapshot {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $mid = AddFolder -Model $model -Name 'mid' -ParentIndex 0
        $small = AddFolder -Model $model -Name 'small' -ParentIndex 0
        $leaf = AddFolder -Model $model -Name 'leaf' -ParentIndex $mid
        $model.FolderSubtreeLogicalBytes[0] = [long]3000
        $model.FolderSubtreeLogicalBytes[$mid] = [long]2000
        $model.FolderSubtreeLogicalBytes[$small] = [long]500
        $model.FolderSubtreeLogicalBytes[$leaf] = [long]2000
        $model.FolderChildFolderStartIndices[0] = $mid
        $model.FolderChildFolderStartIndices[$mid] = $leaf
        return $model
    }

    function Add-FolderTreeUiFolder {
        param(
            $ModelLists,
            [string] $Name,
            [int] $ParentIndex
        )

        $index = $ModelLists.FolderNames.Count
        $null = $ModelLists.FolderNames.Add($Name)
        $null = $ModelLists.FolderParentIndices.Add($ParentIndex)
        $null = $ModelLists.FolderOwnLogicalBytes.Add([long]0)
        $null = $ModelLists.FolderSubtreeLogicalBytes.Add([long]0)
        $null = $ModelLists.FolderOwnFileCounts.Add(0)
        $null = $ModelLists.FolderOwnFileStartIndices.Add(0)
        $null = $ModelLists.FolderChildFolderStartIndices.Add(0)
        $null = $ModelLists.FolderChildFolderCounts.Add(0)
        $null = $ModelLists.FolderSubtreeFileCounts.Add(0)
        $null = $ModelLists.FolderSubtreeFolderCounts.Add(0)
        $null = $ModelLists.FolderCompressedSparseCounts.Add(0)
        $null = $ModelLists.FolderStatusBytes.Add([byte]0)
        $null = $ModelLists.FolderAgeSubtreeBytes0.Add([long]0)
        $null = $ModelLists.FolderAgeSubtreeBytes1.Add([long]0)
        $null = $ModelLists.FolderAgeSubtreeBytes2.Add([long]0)
        $null = $ModelLists.FolderAgeSubtreeBytes3.Add([long]0)
        $null = $ModelLists.FolderAgeSubtreeBytesUnknown.Add([long]0)
        $null = $ModelLists.FolderSubtreeNewestUtcTicks.Add([long]0)
        if ([int]$ModelLists.FolderChildFolderCounts[$ParentIndex] -eq 0) {
            $ModelLists.FolderChildFolderStartIndices[$ParentIndex] = $index
        }

        $ModelLists.FolderChildFolderCounts[$ParentIndex] = [int]$ModelLists.FolderChildFolderCounts[$ParentIndex] + 1
        return $index
    }
}

Describe 'Folder tree lazy expansion' {
    It 'creates only direct children on expand and shows formatted subtree bytes' {
        $window = New-SapwoodMainWindow
        $model = New-ThreeLevelFolderSnapshot
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $tree.Items.Count | Should -Be 1
        $ctx.FolderTreeItems.Count | Should -Be 1

        $root = $tree.Items[0]
        Get-SapwoodTreeItemFolderIndex -Item $root | Should -Be 0
        $root.Tag.Elements.NameText.Text | Should -Be 'root'
        $root.Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 3000)
        $root.Items.Count | Should -Be 1
        $root.Items[0].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $null

        $root.IsExpanded = $true

        $ctx.FolderTreeItems.Count | Should -Be 3
        $ctx.FolderTreeItems.ContainsKey(3) | Should -Be $false
        $root.Items.Count | Should -Be 2
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be 1
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[1] | Should -Be 2
        $root.Items[0].Tag.Elements.NameText.Text | Should -Be 'mid'
        $root.Items[0].Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 2000)
        $root.Items[1].Tag.Elements.NameText.Text | Should -Be 'small'
        $root.Items[1].Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 500)
        $root.Items[0].Items.Count | Should -Be 1
        $root.Items[0].Items[0].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag

        $ctx.UiModelLists['FolderSubtreeLogicalBytes'][1] = [long]4096
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window
        $root.Items[0].Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 2000)
        $ctx.FolderTreeItems.Count | Should -Be 3
    }

    It 'caps materialized children at 2000 plus a placeholder and inserts one Show in tree target' {
        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        [int] $childCount = 2500
        for ($i = 1; $i -le $childCount; $i++) {
            $null = AddFolder -Model $model -Name ('f{0:d4}' -f $i) -ParentIndex 0
        }

        $model.FolderChildFolderStartIndices[0] = 1
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.IsExpanded = $true

        [int] $cap = $script:SapwoodTreeMaxChildrenPerNode
        $root.Items.Count | Should -Be ($cap + 1)
        $placeholder = $root.Items[$cap]
        $placeholder.Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
        $placeholder.Items.Count | Should -Be 0
        $placeholder.Header | Should -Be ('… {0} more folders — use Find or Folder Details' -f ($childCount - $cap))
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be 1
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[$cap - 1] | Should -Be $cap

        $null = Update-SapwoodFolderDetailsGrid -Window $window
        $details = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        @($details.Items).Count | Should -Be $childCount

        [int] $targetIndex = 2300
        Set-SapwoodUiShowInTreeTarget -Window $window -FolderIndex $targetIndex
        $result = Invoke-SapwoodUiHandleShowInTree -Window $window
        $result.Navigated | Should -Be $true

        $root.Items.Count | Should -Be ($cap + 2)
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[$cap] | Should -Be $targetIndex
        $root.Items[$cap + 1].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
        $root.Items[$cap + 1].Header | Should -Be $placeholder.Header
        Get-SapwoodTreeItemFolderIndex -Item $tree.SelectedItem | Should -Be $targetIndex

        [int] $realChildren = 0
        foreach ($childItem in $root.Items) {
            if ($childItem.Tag -ne $script:SapwoodFolderTreePlaceholderTag) {
                $realChildren++
            }
        }

        $realChildren | Should -Be ($cap + 1)
    }
}

Describe 'Folder tree live refresh during a scan' {
    It 'reorders by subtree size and adds an expander when children arrive after expand' {
        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $spill = AddFolder -Model $model -Name 'Spill' -ParentIndex 0
        $ai = AddFolder -Model $model -Name 'AI' -ParentIndex 0
        $steam = AddFolder -Model $model -Name 'Steam' -ParentIndex 0
        $steamChild = AddFolder -Model $model -Name 'common' -ParentIndex $steam
        $model.FolderChildFolderStartIndices[0] = $spill
        $model.FolderChildFolderStartIndices[$steam] = $steamChild
        $model.FolderSubtreeLogicalBytes[$spill] = [long]100
        $model.FolderSubtreeLogicalBytes[$ai] = [long]10
        $model.FolderSubtreeLogicalBytes[$steam] = [long]50
        $model.FolderSubtreeLogicalBytes[$steamChild] = [long]50
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.IsExpanded = $true
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $spill
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[1] | Should -Be $steam
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[2] | Should -Be $ai
        $root.Items[2].Items.Count | Should -Be 0

        $steamItem = $root.Items[1]
        $steamItem.IsExpanded = $true
        $steamItem.IsSelected = $true
        $steamChildItem = $steamItem.Items[0]

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $lists = $ctx.UiModelLists
        $lists.FolderSubtreeLogicalBytes[$spill] = [long]5
        $lists.FolderSubtreeLogicalBytes[$ai] = [long]5000
        $aiChild = Add-FolderTreeUiFolder -ModelLists $lists -Name 'models' -ParentIndex $ai
        $lists.FolderSubtreeLogicalBytes[$aiChild] = [long]5000

        Update-SapwoodFolderTreeHeaders -Window $window -UpdatedFolderIndices @($spill, $ai, $aiChild)

        $root.Items.Count | Should -Be 3
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $ai
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[1] | Should -Be $steam
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[2] | Should -Be $spill
        $root.Items[0].Items.Count | Should -Be 1
        $root.Items[0].Items[0].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
        $root.Items[0].IsExpanded | Should -Be $false
        $steamItem.IsExpanded | Should -Be $true
        $steamItem.Items[0] | Should -Be $steamChildItem
        $steamItem.IsSelected | Should -Be $true
        $root.Items[0].Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 5000)
        $root.Items[2].Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 5)
    }

    It 'inserts a sibling that arrives after the parent was expanded' {
        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $ai = AddFolder -Model $model -Name 'AI' -ParentIndex 0
        $model.FolderChildFolderStartIndices[0] = $ai
        $model.FolderSubtreeLogicalBytes[$ai] = [long]10
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.IsExpanded = $true
        $root.Items.Count | Should -Be 1

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $spill = Add-FolderTreeUiFolder -ModelLists $ctx.UiModelLists -Name 'Spill' -ParentIndex 0
        $ctx.UiModelLists.FolderSubtreeLogicalBytes[$spill] = [long]1000
        Update-SapwoodFolderTreeHeaders -Window $window -UpdatedFolderIndices @($spill)

        $root.Items.Count | Should -Be 2
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $spill
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[1] | Should -Be $ai
    }

    It 'adds an expander placeholder when a collapsed node gains a child folder' {
        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.Items.Count | Should -Be 0

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ai = Add-FolderTreeUiFolder -ModelLists $ctx.UiModelLists -Name 'AI' -ParentIndex 0
        Update-SapwoodFolderTreeHeaders -Window $window -UpdatedFolderIndices @($ai)

        $root.Items.Count | Should -Be 1
        $root.Items[0].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
        $root.IsExpanded | Should -Be $false

        $root.IsExpanded = $true
        $root.Items.Count | Should -Be 1
        Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $ai
    }

    It 'keeps a capped-out shown child and reorders by the new sizes' {
        $previousCap = $script:SapwoodTreeMaxChildrenPerNode
        try {
            $script:SapwoodTreeMaxChildrenPerNode = 2
            $window = New-SapwoodMainWindow
            $model = New-SapwoodCompactModel -RootFolderName 'root'
            $a = AddFolder -Model $model -Name 'A' -ParentIndex 0
            $b = AddFolder -Model $model -Name 'B' -ParentIndex 0
            $c = AddFolder -Model $model -Name 'C' -ParentIndex 0
            $d = AddFolder -Model $model -Name 'D' -ParentIndex 0
            $model.FolderChildFolderStartIndices[0] = $a
            $model.FolderSubtreeLogicalBytes[$a] = [long]40
            $model.FolderSubtreeLogicalBytes[$b] = [long]30
            $model.FolderSubtreeLogicalBytes[$c] = [long]20
            $model.FolderSubtreeLogicalBytes[$d] = [long]10
            Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

            $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
            $root = $tree.Items[0]
            $root.IsExpanded = $true
            $root.Items.Count | Should -Be 3
            Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $a
            Get-SapwoodTreeItemFolderIndex -Item $root.Items[1] | Should -Be $b
            $overflowHeader = [string]$root.Items[2].Header

            $inserted = Add-SapwoodFolderTreeCappedOutChild -Window $window -ParentItem $root -ChildIndex $d
            $null -ne $inserted | Should -Be $true

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.UiModelLists.FolderSubtreeLogicalBytes[$d] = [long]100
            Update-SapwoodFolderTreeHeaders -Window $window -UpdatedFolderIndices @($d)

            $root.Items.Count | Should -Be 4
            Get-SapwoodTreeItemFolderIndex -Item $root.Items[0] | Should -Be $d
            Get-SapwoodTreeItemFolderIndex -Item $root.Items[1] | Should -Be $a
            Get-SapwoodTreeItemFolderIndex -Item $root.Items[2] | Should -Be $b
            $root.Items[3].Tag | Should -Be $script:SapwoodFolderTreePlaceholderTag
            [string]$root.Items[3].Header | Should -Be $overflowHeader
            $root.Items[0].Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 100)
        }
        finally {
            $script:SapwoodTreeMaxChildrenPerNode = $previousCap
        }
    }
}
