BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $script:BlockedAfterCancelWorkerScript = @'
param($RootPath, $CancellationToken, $ResultQueue, $ModelLists, $AllocationCapability, $MaxFileRecords, $MaxWorkingSetMiB)
while (-not $CancellationToken.IsCancellationRequested) {
    Start-Sleep -Milliseconds 40
}
Start-Sleep -Seconds 120
'@
}

Describe 'Cancel scan UX' {
    It 'transitions to Cancelling immediately while a blocked worker is still running' {
        $window = New-SapwoodMainWindow
        try {
            $started = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodCancelUx' -TestOverride @{
                WorkerPipelineScript = $script:BlockedAfterCancelWorkerScript
            }
            $started.Started | Should -Be $true

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.ScanState | Should -Be $script:SapwoodScanState_Scanning
            $ctx.DrainTimer | Should -Not -Be $null
            $ctx.DrainTimer.IsEnabled | Should -Be $true

            Invoke-SapwoodUiHandleCancelScan -Window $window

            $ctx.ScanState | Should -Be $script:SapwoodScanState_Cancelling
            $ctx.CancellationSource.IsCancellationRequested | Should -Be $true
            $ctx.WorkerActive | Should -Be $true

            $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'
            $statusText.Text | Should -Be 'Cancelling — waiting for filesystem operation'

            $summaryScanStateText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SummaryScanStateText'
            $summaryScanStateText.Text | Should -Match 'Cancelling'

            $scanButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ScanButton'
            $cancelButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CancelButton'
            $scanButton.IsEnabled | Should -Be $false
            $cancelButton.IsEnabled | Should -Be $false

            $tick = Invoke-SapwoodUiDrainQueueTick -Window $window
            $tick.BatchesProcessed | Should -Be 0

            $ctx.ScanState | Should -Be $script:SapwoodScanState_Cancelling
            $ctx.DrainTimer.IsEnabled | Should -Be $true
            $ctx.WorkerSession | Should -Not -Be $null
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.WorkerSession) {
                Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000 | Out-Null
            }
        }
    }
}
