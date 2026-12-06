BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-TerminalResultsWindow {
        param(
            [byte] $ScanState = $script:SapwoodScanState_Completed
        )

        $window = New-SapwoodMainWindow
        $model = New-SapwoodCompactModel -RootFolderName 'root'
        $null = AddFile -Model $model -Name 'data.bin' -ParentFolderIndex 0 `
            -LogicalBytes ([long]1024) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)
        $model.FolderSubtreeLogicalBytes[0] = [long]1024

        Set-SapwoodFolderTreeSnapshot -Window $window -Model $model

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.ScanState = $ScanState
        $ctx.LastHeapSnapshot = @(0)
        Update-SapwoodUiScanStatePresentation -Window $window

        return $window
    }

    function Get-NewScanConfirmValidationOverride {
        param(
            [bool] $DiscardScanResultsConfirmed
        )

        return @{
            DiscardScanResultsConfirmed = $DiscardScanResultsConfirmed
            ValidateScanRoot            = @{
                DirectoryInfo = [pscustomobject]@{
                    PSIsContainer = $true
                    Attributes    = [IO.FileAttributes]::Directory
                    FullName      = 'C:\SapwoodNewScanConfirm'
                }
            }
        }
    }
}

Describe 'New scan confirmation and in-memory discard' {
    It 'requests discard confirm when terminal results are loaded and Scan validates again' {
        $window = New-TerminalResultsWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.ScanState | Should -Be $script:SapwoodScanState_Completed
        $ctx.UiModelLists | Should -Not -Be $null

        $override = Get-NewScanConfirmValidationOverride -DiscardScanResultsConfirmed $false
        $validation = Invoke-SapwoodUiHandleScanRootValidation `
            -Window $window `
            -RootPath 'C:\SapwoodNewScanConfirm' `
            -TestOverride $override

        $override['DiscardConfirmPromptRequested'] | Should -Be $true
        $validation | Should -Be $null
        $ctx.ScanState | Should -Be $script:SapwoodScanState_Completed
        $ctx.UiModelLists | Should -Not -Be $null
        $ctx.LastHeapSnapshot | Should -Not -Be $null
    }

    It 'clears snapshot references and moves to Idle when discard is confirmed' {
        $window = New-TerminalResultsWindow -ScanState $script:SapwoodScanState_CompletedWithIssues
        $ctx = Get-SapwoodWindowUiScanContext -Window $window

        $override = Get-NewScanConfirmValidationOverride -DiscardScanResultsConfirmed $true
        $validation = Invoke-SapwoodUiHandleScanRootValidation `
            -Window $window `
            -RootPath 'C:\SapwoodNewScanConfirm' `
            -TestOverride $override

        $override['DiscardConfirmPromptRequested'] | Should -Be $true
        $validation.IsValid | Should -Be $true
        $ctx.ScanState | Should -Be $script:SapwoodScanState_Idle
        $ctx.UiModelLists | Should -Be $null
        $ctx.WorkerModelLists | Should -Be $null
        $ctx.LastHeapSnapshot | Should -Be $null
        $ctx['LastFilesSignature'] | Should -Be $null
        $ctx['LastIssuesSignature'] | Should -Be $null
        $ctx['LastFolderDetailsSignature'] | Should -Be $null

        $tree = Get-SapwoodMainWindowNamedElement -Window $window -Name 'FolderTree'
        $tree.Items.Count | Should -Be 0
    }
}
