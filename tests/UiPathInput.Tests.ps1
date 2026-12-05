BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $setupScript = Join-Path $PSScriptRoot 'fixtures/path-validation/Setup-PathValidationFixtures.ps1'
    $fixtureInfo = & $setupScript
}

Describe 'Sapwood UI path input and validation' {
    It 'accepts a valid fixture path and leaves status Ready without starting a worker' {
        $validRoot = $fixtureInfo.ValidRoot
        $window = New-SapwoodMainWindow
        $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RootPathTextBox'
        $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
        $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesGrid'

        $rootPathTextBox.Text = $validRoot
        $validation = Invoke-SapwoodUiHandleScanRootValidation -Window $window -RootPath $validRoot

        $validation.IsValid | Should -Be $true
        $statusText.Text | Should -Be 'Ready'
        @($issuesGrid.ItemsSource).Count | Should -Be 0
        $script:SapwoodActiveWorkerState | Should -Be $null
    }

    It 'surfaces FailedBeforeStart for a missing path in status and leaves worker unset' {
        $missing = Join-Path $fixtureInfo.ValidRoot 'does-not-exist-sapwood'
        $window = New-SapwoodMainWindow
        $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'

        $validation = Invoke-SapwoodUiHandleScanRootValidation -Window $window -RootPath $missing

        $validation.IsValid | Should -Be $false
        $validation.ScanState | Should -Be $script:SapwoodScanState_FailedBeforeStart
        $statusText.Text | Should -Match 'not found|not accessible'
        $script:SapwoodActiveWorkerState | Should -Be $null
    }

    It 'sets root text when OpenFolderDialog mock returns a folder path' {
        $mockPath = $fixtureInfo.ValidRoot
        $window = New-SapwoodMainWindow -TestOverride @{
            OpenFolderDialogResult = @{
                Accepted   = $true
                FolderPath = $mockPath
            }
        }
        $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RootPathTextBox'

        Invoke-SapwoodUiHandleBrowseForScanRoot -Window $window -TestOverride @{
            OpenFolderDialogResult = @{
                Accepted   = $true
                FolderPath = $mockPath
            }
        }

        $rootPathTextBox.Text | Should -Be $mockPath
    }
}
