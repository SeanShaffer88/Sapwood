BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-TreeHeaderDrainBatchTestWindow {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $mid = AddFolder -Model $model -Name 'mid' -ParentIndex 0
        $leaf = AddFolder -Model $model -Name 'leaf' -ParentIndex $mid
        $model.FolderSubtreeLogicalBytes[0] = [long]1000
        $model.FolderSubtreeLogicalBytes[$mid] = [long]500
        $model.FolderSubtreeLogicalBytes[$leaf] = [long]500
        $model.FolderChildFolderStartIndices[0] = $mid
        $model.FolderChildFolderCounts[0] = 1
        $model.FolderChildFolderStartIndices[$mid] = $leaf
        $model.FolderChildFolderCounts[$mid] = 1
        $model.FolderAgeSubtreeBytes0[$mid] = [long]128

        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists -Source $model
        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 128 -MaxQueuedEntries 100000 -MaxQueuedPayloadBytes 16777216
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted

        return @{
            Window = $window
            Mid    = $mid
            Leaf   = $leaf
        }
    }
}

Describe 'Folder tree header drain batch updates' {
    It 'updates materialized nodes in the batch set in place and leaves others unchanged' {
        $setup = New-TreeHeaderDrainBatchTestWindow
        $window = $setup.Window
        $mid = $setup.Mid
        $leaf = $setup.Leaf
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $root = $tree.Items[0]
        $root.IsExpanded = $true
        $midItem = $root.Items[0]
        $midItem.IsExpanded = $true
        $leafItem = $midItem.Items[0]

        [double] $midWidthBefore = $midItem.Tag.Elements.FillBorder.Width
        [double] $leafWidthBefore = $leafItem.Tag.Elements.FillBorder.Width
        $midFillRef = $midItem.Tag.Elements.FillBorder
        $leafFillRef = $leafItem.Tag.Elements.FillBorder

        $ctx.WorkerModelLists.FolderSubtreeLogicalBytes[$mid] = [long]900
        $ctx.WorkerModelLists.FolderAgeSubtreeBytes1[$mid] = [long]64
        $batch = New-SapwoodScanBatch -FolderIndexUpdates @($mid)
        $added = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $added | Should -Be $true

        $null = Invoke-SapwoodUiDrainQueueTick -Window $window

        [object]::ReferenceEquals($leafFillRef, $leafItem.Tag.Elements.FillBorder) | Should -Be $true
        $leafItem.Tag.Elements.FillBorder.Width | Should -Be $leafWidthBefore
        [object]::ReferenceEquals($midFillRef, $midItem.Tag.Elements.FillBorder) | Should -Be $true
        $midItem.Tag.Elements.FillBorder.Width | Should -BeGreaterThan $midWidthBefore
        $midItem.Tag.Elements.SizeText.Text | Should -Be (Format-SapwoodBinarySize -ByteCount 900L)

        [string] $tooltip = [string]$midItem.ToolTip
        $tooltip | Should -Match 'Provisional'
        foreach ($label in $script:SapwoodFolderTreeAgeBucketLabels) {
            $tooltip | Should -Match ([regex]::Escape($label))
        }
    }
}
