BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $setupScript = Join-Path $PSScriptRoot 'fixtures/path-validation/Setup-PathValidationFixtures.ps1'
    $fixtureInfo = & $setupScript

    $script:HoldWorkerScript = @'
param($RootPath, $CancellationToken, $ResultQueue, $ModelLists, $AllocationCapability, $MaxFileRecords, $MaxWorkingSetMiB)
while (-not $CancellationToken.IsCancellationRequested) {
    Start-Sleep -Milliseconds 40
}
'@

    function Get-SapwoodTempProfileFileSnapshot {
        $paths = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($root in @($env:TEMP, $env:TMP, $env:LOCALAPPDATA)) {
            if ([string]::IsNullOrWhiteSpace($root)) {
                continue
            }

            if (-not (Test-Path -LiteralPath $root)) {
                continue
            }

            try {
                foreach ($item in Get-ChildItem -LiteralPath $root -File -ErrorAction SilentlyContinue) {
                    $null = $paths.Add($item.FullName)
                }
            }
            catch {
            }
        }

        return $paths
    }

    function Complete-SapwoodUiHostedScanForRecentPathsTest {
        param(
            [Parameter(Mandatory)]
            [System.Windows.Window] $Window,

            [Parameter()]
            [switch] $ReturnToIdle
        )

        $ctx = Get-SapwoodWindowUiScanContext -Window $Window
        if ($null -ne $ctx.WorkerSession) {
            Close-SapwoodUiHostedScan -Window $Window -TimeoutMilliseconds 5000 | Out-Null
        }

        if ($ReturnToIdle) {
            $ctx = Get-SapwoodWindowUiScanContext -Window $Window
            if (Test-SapwoodUiScanStateRequiresDiscardConfirm -ScanState ([byte]$ctx.ScanState)) {
                $null = Invoke-SapwoodUiTransitionScanState `
                    -Window $Window `
                    -Event $script:SapwoodScanStateEvent_ConfirmDiscardResults
            }
        }
    }
}

Describe 'Sapwood Recent scan root paths dropdown' {
    It 'records two successful scan starts newest-first and does not write recent list files under temp profile' {
        $firstRoot = $fixtureInfo.ValidRoot
        $secondRoot = Join-Path $fixtureInfo.ValidRoot 'child-folder'
        if (-not (Test-Path -LiteralPath $secondRoot)) {
            New-Item -ItemType Directory -Path $secondRoot -Force | Out-Null
        }

        $snapshotBefore = Get-SapwoodTempProfileFileSnapshot
        $window = New-SapwoodMainWindow
        try {
            $startedFirst = Start-SapwoodUiHostedScan -Window $window -RootPath $firstRoot -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $startedFirst.Started | Should -Be $true

            Complete-SapwoodUiHostedScanForRecentPathsTest -Window $window -ReturnToIdle

            $startedSecond = Start-SapwoodUiHostedScan -Window $window -RootPath $secondRoot -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $startedSecond.Started | Should -Be $true

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            @($ctx.RecentScanRootPaths).Count | Should -Be 2
            $ctx.RecentScanRootPaths[0] | Should -Be $secondRoot
            $ctx.RecentScanRootPaths[1] | Should -Be $firstRoot

            $combo = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RecentPathsComboBox'
            @($combo.ItemsSource).Count | Should -Be 2
            $combo.ItemsSource[0] | Should -Be $secondRoot
            $combo.ItemsSource[1] | Should -Be $firstRoot
        }
        finally {
            Complete-SapwoodUiHostedScanForRecentPathsTest -Window $window
        }

        $snapshotAfter = Get-SapwoodTempProfileFileSnapshot
        foreach ($path in $snapshotAfter) {
            if (-not $snapshotBefore.Contains($path)) {
                $path | Should -Not -Match 'Sapwood|RecentPaths|RecentScan'
            }
        }
    }

    It 'fills RootPathTextBox when a recent item is chosen without starting a worker' {
        $firstRoot = $fixtureInfo.ValidRoot
        $secondRoot = Join-Path $fixtureInfo.ValidRoot 'child-folder'
        if (-not (Test-Path -LiteralPath $secondRoot)) {
            New-Item -ItemType Directory -Path $secondRoot -Force | Out-Null
        }

        $window = New-SapwoodMainWindow
        try {
            $null = Start-SapwoodUiHostedScan -Window $window -RootPath $firstRoot -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            Complete-SapwoodUiHostedScanForRecentPathsTest -Window $window -ReturnToIdle

            $null = Start-SapwoodUiHostedScan -Window $window -RootPath $secondRoot -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            Complete-SapwoodUiHostedScanForRecentPathsTest -Window $window -ReturnToIdle

            $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RootPathTextBox'
            $combo = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RecentPathsComboBox'
            @($combo.ItemsSource).Count | Should -BeGreaterThan 1

            $rootPathTextBox.Text = 'pending-selection'
            $combo.SelectedIndex = 1
            Invoke-SapwoodUiHandleRecentScanRootSelection -Window $window
            $rootPathTextBox.Text | Should -Be $firstRoot
            $script:SapwoodActiveWorkerState | Should -Be $null
        }
        finally {
            Complete-SapwoodUiHostedScanForRecentPathsTest -Window $window
        }
    }

    It 'does not add paths when root validation fails before start' {
        $missing = Join-Path $fixtureInfo.ValidRoot 'sapwood-recent-missing'
        $window = New-SapwoodMainWindow

        $validation = Invoke-SapwoodUiHandleScanRootValidation -Window $window -RootPath $missing
        $validation.IsValid | Should -Be $false

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        @($ctx.RecentScanRootPaths).Count | Should -Be 0
    }

    It 'dedupes paths with ordinal ignore case and keeps the most recent occurrence first' {
        $window = New-SapwoodMainWindow
        $upper = $fixtureInfo.ValidRoot.ToUpperInvariant()
        $lower = $fixtureInfo.ValidRoot.ToLowerInvariant()

        Add-SapwoodRecentScanRootPath -Window $window -RootPath $upper
        Add-SapwoodRecentScanRootPath -Window $window -RootPath 'C:\SapwoodRecentOther'
        Add-SapwoodRecentScanRootPath -Window $window -RootPath $lower

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        @($ctx.RecentScanRootPaths) | Should -Be @($lower, 'C:\SapwoodRecentOther')
    }
}
