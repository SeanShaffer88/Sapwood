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

    function Register-SapwoodTestFindTextBox {
        param(
            [Parameter(Mandatory)]
            [System.Windows.Window] $Window
        )

        $existing = $Window.FindName('FindTextBox')
        if ($null -ne $existing) {
            $existing.Text = 'sample find query'
            return $existing
        }

        $findBox = New-Object System.Windows.Controls.TextBox
        $findBox.Name = 'FindTextBox'
        $findBox.Text = 'sample find query'
        $findBox.Width = 120
        $findBox.Height = 24
        $null = $Window.RegisterName('FindTextBox', $findBox)

        $rootContent = $Window.Content
        if ($rootContent -is [System.Windows.Controls.Panel]) {
            [void]$rootContent.Children.Add($findBox)
        }

        return $findBox
    }
}

Describe 'Main window keyboard shortcuts' {
    It 'starts a scan on F5 when Scan is enabled' {
        $validRoot = $fixtureInfo.ValidRoot
        $window = New-SapwoodMainWindow
        try {
            $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RootPathTextBox'
            $rootPathTextBox.Text = $validRoot
            $scanButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ScanButton'
            $scanButton.IsEnabled | Should -Be $true

            $handled = Invoke-SapwoodUiHandleMainWindowPreviewKeyDown `
                -Window $window `
                -Key ([System.Windows.Input.Key]::F5) `
                -TestOverride @{
                    WorkerPipelineScript = $script:HoldWorkerScript
                }
            $handled | Should -Be $true

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.ScanState | Should -Be $script:SapwoodScanState_Scanning
            $ctx.WorkerSession | Should -Not -Be $null
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.WorkerSession) {
                Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000 | Out-Null
            }
        }
    }

    It 'cancels on Esc while Scanning and does nothing on Esc while Idle' {
        $window = New-SapwoodMainWindow
        try {
            $idleHandled = Invoke-SapwoodUiHandleMainWindowPreviewKeyDown `
                -Window $window `
                -Key ([System.Windows.Input.Key]::Escape)
            $idleHandled | Should -Be $false

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.ScanState | Should -Be $script:SapwoodScanState_Idle

            $started = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodKeyboardEsc' -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $started.Started | Should -Be $true
            $ctx.ScanState | Should -Be $script:SapwoodScanState_Scanning

            $cancelHandled = Invoke-SapwoodUiHandleMainWindowPreviewKeyDown `
                -Window $window `
                -Key ([System.Windows.Input.Key]::Escape)
            $cancelHandled | Should -Be $true
            $ctx.ScanState | Should -Be $script:SapwoodScanState_Cancelling
            $ctx.CancellationSource.IsCancellationRequested | Should -Be $true
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.WorkerSession) {
                Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000 | Out-Null
            }
        }
    }

    It 'focuses FindTextBox and selects its text on Ctrl+F when the control exists' {
        $window = New-SapwoodMainWindow
        try {
            $null = $window.Show()
            $findBox = Register-SapwoodTestFindTextBox -Window $window

            $handled = Invoke-SapwoodUiHandleMainWindowPreviewKeyDown `
                -Window $window `
                -Key ([System.Windows.Input.Key]::F) `
                -KeyboardModifiers ([System.Windows.Input.ModifierKeys]::Control)
            $handled | Should -Be $true

            [System.Windows.Input.Keyboard]::FocusedElement | Should -Be $findBox
            $findBox.SelectionLength | Should -Be $findBox.Text.Length
        }
        finally {
            $window.Close()
        }
    }

    It 'accepts a live KeyEventArgs with no modifiers without leaving the dispatcher' {
        $window = New-SapwoodMainWindow
        try {
            $null = $window.Show()
            $null = $window.UpdateLayout()
            $source = [System.Windows.PresentationSource]::FromVisual($window)
            $source | Should -Not -Be $null
            $keyEvent = [System.Windows.Input.KeyEventArgs]::new(
                [System.Windows.Input.Keyboard]::PrimaryDevice,
                $source,
                0,
                [System.Windows.Input.Key]::A)

            $handled = Invoke-SapwoodUiHandleMainWindowPreviewKeyDown `
                -Window $window `
                -KeyEventArgs $keyEvent
            $handled | Should -Be $false
        }
        finally {
            $window.Close()
        }
    }
}
