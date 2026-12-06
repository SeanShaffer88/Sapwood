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

    function New-PathActionTestModel {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ScanRoot'
        $null = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $null = AddFile -Model $model -Name 'target.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]900) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]1) -Flags ([byte]0)
        $model.FolderSubtreeLogicalBytes[0] = [long]900
        $model.FolderOwnFileStartIndices[0] = 0
        $model.FolderChildFolderStartIndices[0] = 1
        $model.FolderChildFolderCounts[0] = 1
        return $model
    }
}

Describe 'Path action toolbar' {
    It 'disables Open and Copy Path until a reconstructable path is selected' {
        $window = New-SapwoodMainWindow
        $openButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'OpenInExplorerButton'
        $copyButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CopyPathButton'
        $openButton.IsEnabled | Should -Be $false
        $copyButton.IsEnabled | Should -Be $false
    }

    It 'copies reconstructed file path from folder details grid selection' {
        $window = New-SapwoodMainWindow
        $model = New-PathActionTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        Update-SapwoodFolderDetailsGrid -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $fileRow = @($grid.Items | Where-Object { -not $_.IsFolder -and $_.Name -eq 'target.bin' })[0]
        $grid.SelectedItem = $fileRow
        Update-SapwoodUiPathActionFromFolderDetailsSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $script:CapturedClipboardText = $null
        $copyResult = Invoke-SapwoodUiHandleCopyPath -Window $window -TestOverride @{
            SetClipboardText = { param($Text) $script:CapturedClipboardText = [string]$Text }
        }

        $copyResult.Copied | Should -Be $true
        $script:CapturedClipboardText | Should -Be 'C:\ScanRoot\target.bin'

        for ($attempt = 0; $attempt -lt 5; $attempt++) {
            try {
                [System.Windows.Clipboard]::GetText() | Should -Be 'C:\ScanRoot\target.bin'
                break
            }
            catch {
                if ($attempt -ge 4) {
                    throw
                }

                Start-Sleep -Milliseconds 40
            }
        }
    }

    It 'invokes Explorer reveal for selected file with expected ArgumentList' {
        $window = New-SapwoodMainWindow
        $model = New-PathActionTestModel
        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model
        Update-SapwoodFolderDetailsGrid -Window $window

        $grid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderDetailsGrid'
        $fileRow = @($grid.Items | Where-Object { -not $_.IsFolder -and $_.Name -eq 'target.bin' })[0]
        $grid.SelectedItem = $fileRow
        Update-SapwoodUiPathActionFromFolderDetailsSelection -Window $window
        Update-SapwoodPathActionButtons -Window $window

        $expectedPath = 'C:\ScanRoot\target.bin'
        $script:CapturedProcessStartInfo = $null
        $openResult = Invoke-SapwoodUiHandleOpenInExplorer -Window $window -TestOverride @{
            SkipProcessStart         = $true
            SuppressExplorerMessages = $true
            ProcessStartCallback     = { param($Psi) $script:CapturedProcessStartInfo = $Psi }
        }

        $openResult.Invoked | Should -Be $true
        $openResult.Result.Success | Should -Be $true
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $script:CapturedProcessStartInfo | Should -Be @('/select,', $expectedPath)
    }
}
