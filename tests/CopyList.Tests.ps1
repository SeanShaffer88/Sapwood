BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-CopyListFolderDetailsFixture {
        param(
            [Parameter(Mandatory)]
            [int] $FileCount
        )

        $model = New-SapwoodCompactModel -RootFolderName 'C:\CopyListRoot'
        $model.FolderSubtreeLogicalBytes[0] = [long]$FileCount
        $model.FolderSubtreeFileCounts[0] = $FileCount

        for ($i = 0; $i -lt $FileCount; $i++) {
            $null = AddFile -Model $model -Name ('file{0:D3}.bin' -f $i) -ParentFolderIndex 0 `
                -LogicalBytes ([long]($FileCount - $i)) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
                -UtcTicks ([long]$i) -Flags ([byte]0)
        }

        return $model
    }

    function Initialize-CopyListTestWindow {
        param(
            [Parameter(Mandatory)]
            [System.Windows.Window] $Window,

            [Parameter(Mandatory)]
            $Model
        )

        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        $ctx.ScanState = $script:SapwoodScanState_Completed
        Set-SapwoodFolderTreeSnapshot -Window $Window -Model $Model
        Update-SapwoodFolderDetailsGrid -Window $Window
        Update-SapwoodCopyListButton -Window $Window
    }

    function Get-CopyListClipboardLines {
        param(
            [Parameter(Mandatory)]
            [string] $Text
        )

        if ([string]::IsNullOrEmpty($Text)) {
            return @()
        }

        return @($Text -split "`r`n|`n")
    }
}

Describe 'Copy list action' {
    It 'disables Copy list on Help/About' {
        $window = New-SapwoodMainWindow
        $model = New-CopyListFolderDetailsFixture -FileCount 1
        Initialize-CopyListTestWindow -Window $window -Model $model

        $tabControl = Get-SapwoodMainWindowNamedElement -Window $window -Name 'DetailViewsTabControl'
        $helpTab = @($tabControl.Items | Where-Object { [string]$_.Header -like 'Help*' })[0]
        $tabControl.SelectedItem = $helpTab

        Update-SapwoodCopyListButton -Window $window
        $copyListButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CopyListButton'
        $copyListButton.IsEnabled | Should -Be $false
    }

    It 'copies 80 grid paths with no selection when the grid has 80 rows' {
        $window = New-SapwoodMainWindow
        $model = New-CopyListFolderDetailsFixture -FileCount 80
        Initialize-CopyListTestWindow -Window $window -Model $model

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $grid.SelectedItems.Count | Should -Be 0

        $script:CapturedClipboardText = $null
        $result = Invoke-SapwoodUiHandleCopyList -Window $window -TestOverride @{
            SetClipboardText = { param($Text) $script:CapturedClipboardText = [string]$Text }
        }

        $result.Copied | Should -Be $true
        $result.LineCount | Should -Be 80
        $result.Truncated | Should -Be $false

        $lines = Get-CopyListClipboardLines -Text $script:CapturedClipboardText
        $lines.Count | Should -Be 80
        $lines[0] | Should -Be 'C:\CopyListRoot\file000.bin'
        $lines[79] | Should -Be 'C:\CopyListRoot\file079.bin'
    }

    It 'copies 100 paths and sets status when the grid has 150 rows and nothing selected' {
        $window = New-SapwoodMainWindow
        $model = New-CopyListFolderDetailsFixture -FileCount 150
        Initialize-CopyListTestWindow -Window $window -Model $model

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $grid.SelectedItems.Count | Should -Be 0

        $script:CapturedClipboardText = $null
        $result = Invoke-SapwoodUiHandleCopyList -Window $window -TestOverride @{
            SetClipboardText = { param($Text) $script:CapturedClipboardText = [string]$Text }
        }

        $result.Copied | Should -Be $true
        $result.LineCount | Should -Be 100
        $result.Truncated | Should -Be $true
        $result.TotalCount | Should -Be 150

        $lines = Get-CopyListClipboardLines -Text $script:CapturedClipboardText
        $lines.Count | Should -Be 100

        $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $statusText.Text | Should -Be ($script:SapwoodCopyListCapStatusMessage -f 100, 150)
    }

    It 'copies 100 paths and sets status when 150 rows are selected' {
        $window = New-SapwoodMainWindow
        $model = New-CopyListFolderDetailsFixture -FileCount 150
        Initialize-CopyListTestWindow -Window $window -Model $model

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $grid.SelectedItems.Clear()
        foreach ($row in $grid.Items) {
            $null = $grid.SelectedItems.Add($row)
        }

        $script:CapturedClipboardText = $null
        $result = Invoke-SapwoodUiHandleCopyList -Window $window -TestOverride @{
            SetClipboardText = { param($Text) $script:CapturedClipboardText = [string]$Text }
        }

        $result.Copied | Should -Be $true
        $result.LineCount | Should -Be 100
        $result.Truncated | Should -Be $true
        $result.TotalCount | Should -Be 150

        $lines = Get-CopyListClipboardLines -Text $script:CapturedClipboardText
        $lines.Count | Should -Be 100

        $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $statusText.Text | Should -Be ($script:SapwoodCopyListCapStatusMessage -f 100, 150)
    }
}
