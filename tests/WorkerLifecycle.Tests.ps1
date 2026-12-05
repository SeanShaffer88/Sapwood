BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Get-SapwoodWorkerRunspaceCount {
        @(Get-Runspace | Where-Object { $_.Name -eq 'SapwoodScanWorker' }).Count
    }

    $script:HoldWorkerScript = @'
param($RootPath, $CancellationToken, $ResultQueue, $ModelLists, $AllocationCapability, $MaxFileRecords, $MaxWorkingSetMiB)
while (-not $CancellationToken.IsCancellationRequested) {
    Start-Sleep -Milliseconds 40
}
'@

    $script:IgnoreCancelWorkerScript = @'
param($RootPath, $CancellationToken, $ResultQueue, $ModelLists, $AllocationCapability, $MaxFileRecords, $MaxWorkingSetMiB)
Start-Sleep -Seconds 120
'@
}

Describe 'Sapwood UI worker runspace lifecycle' {
    It 'blocks a second start until the first runspace is disposed on close' {
        $window = New-SapwoodMainWindow
        $runspacesBefore = @(Get-Runspace).Count
        try {
            $first = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodHold' -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $first.Started | Should -Be $true
            $first.Blocked | Should -Be $false
            [string]::IsNullOrWhiteSpace($first.ScanId) | Should -Be $false

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.ScanState | Should -Be $script:SapwoodScanState_Scanning
            $ctx.WorkerSession.Runspace.Name | Should -Be 'SapwoodScanWorker'
            $ctx.WorkerSession.Runspace.ApartmentState | Should -Be ([System.Threading.ApartmentState]::MTA)
            [object]::ReferenceEquals($ctx.UiModelLists['FolderNames'], $ctx.WorkerModelLists['FolderNames']) | Should -Be $false
            $ctx.UiModelLists['FolderNames'].Count | Should -Be $ctx.WorkerModelLists['FolderNames'].Count
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 1

            $second = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodHold' -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $second.Started | Should -Be $false
            $second.Blocked | Should -Be $true
            $second.ScanId | Should -Be $first.ScanId
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 1

            $close = Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000
            $close.Disposed | Should -Be $true
            $close.BeginStopIssued | Should -Be $false
            $ctx.WorkerSession | Should -Be $null
            $ctx.ScanState | Should -Be $script:SapwoodScanState_CancelledPartial
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 0

            $third = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodHold' -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $third.Started | Should -Be $true
            ($third.ScanId -eq $first.ScanId) | Should -Be $false
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 1

            $after = Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000
            $after.Disposed | Should -Be $true
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
            @(Get-Runspace).Count | Should -Be $runspacesBefore
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.WorkerSession) {
                Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000 | Out-Null
            }

            if ($null -ne $ctx.CancellationSource) {
                $ctx.CancellationSource.Dispose()
            }
        }
    }

    It 'signals cancel on window close and calls BeginStop once when the worker does not exit' {
        $script:SapwoodUiWorkerCloseWaitMilliseconds | Should -Be 5000

        $window = New-SapwoodMainWindow
        try {
            $started = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodBlocked' -TestOverride @{
                WorkerPipelineScript = $script:IgnoreCancelWorkerScript
            }
            $started.Started | Should -Be $true

            $window.Close()

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.BeginStopIssued | Should -Be $true
            $ctx.WorkerSession | Should -Be $null
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.WorkerSession) {
                if ($null -ne $ctx.CancellationSource -and -not $ctx.CancellationSource.IsCancellationRequested) {
                    $ctx.CancellationSource.Cancel()
                }

                try {
                    $null = $ctx.WorkerSession.PowerShell.BeginStop($null, $null)
                }
                catch {
                }

                $null = $ctx.WorkerSession.Handle.AsyncWaitHandle.WaitOne(5000)
                Complete-SapwoodUiHostedScan -Window $window
            }
        }
    }
}
