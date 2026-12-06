BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Get-SapwoodGridAllocatedColumnVisibilityName {
        param(
            [System.Windows.Controls.DataGrid] $Grid
        )

        $column = Get-SapwoodMainWindowDataGridAllocatedColumn -Grid $Grid
        return [string]$column.Visibility
    }
}

Describe 'Allocated grid column presentation' {
    AfterEach {
        $script:SapwoodAllocationCapability = $false
    }

    It 'collapses Allocated columns on both grids when capability is Unavailable' {
        $script:SapwoodAllocationCapability = $false
        $window = New-SapwoodMainWindow

        $folderGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FilesGrid'

        Get-SapwoodGridAllocatedColumnVisibilityName -Grid $folderGrid | Should -Be 'Collapsed'
        Get-SapwoodGridAllocatedColumnVisibilityName -Grid $filesGrid | Should -Be 'Collapsed'
    }

    It 'shows the global Unavailable capability line and tooltip in the summary strip' {
        $script:SapwoodAllocationCapability = $false
        $window = New-SapwoodMainWindow
        $allocatedText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryTotalAllocatedText'

        Update-SapwoodUiDrainSummary -Window $window -Counts @{} -ProgressPath ''

        $allocatedText.Text | Should -Be $script:SapwoodAllocationCapabilityStatus_Unavailable
        [string]$allocatedText.ToolTip | Should -Be (Get-SapwoodAllocationColumnUnavailableToolTip)
    }

    It 'shows visible Allocated columns when capability is Available' {
        $script:SapwoodAllocationCapability = $true
        $window = New-SapwoodMainWindow

        $folderGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $filesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FilesGrid'

        Get-SapwoodGridAllocatedColumnVisibilityName -Grid $folderGrid | Should -Be 'Visible'
        Get-SapwoodGridAllocatedColumnVisibilityName -Grid $filesGrid | Should -Be 'Visible'
    }
}

Describe 'Allocated display values when capability is Available' {
    BeforeEach {
        $script:SapwoodAllocationCapability = $true
    }

    AfterEach {
        $script:SapwoodAllocationCapability = $false
    }

    It 'formats known allocated bytes and leaves unknown storage blank in grid rows' {
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFile -Model $model -Name 'known.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]100) -AllocatedBytes ([long]64) `
            -UtcTicks ([long]1) -Flags ([byte]0)
        $null = AddFile -Model $model -Name 'unknown.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]200) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]2) -Flags ([byte]0)
        $model.FolderOwnFileStartIndices[0] = 0

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $rows = Get-SapwoodFolderDetailsGridRows -ModelLists $lists -SelectedFolderIndex 0

        $knownRow = $rows | Where-Object { $_.Name -eq 'known.bin' } | Select-Object -First 1
        $unknownRow = $rows | Where-Object { $_.Name -eq 'unknown.bin' } | Select-Object -First 1

        $knownRow.Allocated | Should -Be (Format-SapwoodBinarySize -ByteCount 64)
        $unknownRow.Allocated | Should -Be ''
    }
}
