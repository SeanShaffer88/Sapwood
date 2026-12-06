BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $script:ShortWorkerScript = @'
param($RootPath, $CancellationToken, $ResultQueue, $ModelLists, $AllocationCapability, $MaxFileRecords, $MaxWorkingSetMiB)
Start-Sleep -Milliseconds 150
'@
}

Describe 'Sapwood window shutdown' {
    It 'documents the blocked SMB caveat in Help' {
        $resource = Get-SapwoodHelpAboutTextResource
        $resource | Should -Match 'SMB'
        $resource | Should -Match 'BeginStop'
        $resource | Should -Match '5 seconds'
    }

    It 'closes a short headless worker, disposes resources, and returns within 10 seconds' {
        $window = New-SapwoodMainWindow -TestOverride @{
            CloseWhileScanningConfirmed = $true
        }
        $started = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodShutdown' -TestOverride @{
            WorkerPipelineScript = $script:ShortWorkerScript
        }
        $started.Started | Should -Be $true

        $elapsed = $null
        $errorRecord = $null
        try {
            $elapsed = Measure-Command {
                $window.Close()
            }
        }
        catch {
            $errorRecord = $_
        }

        $null -eq $errorRecord | Should -Be $true
        $elapsed.TotalMilliseconds | Should -BeLessThan 10000

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.ShutdownResourcesDisposed | Should -Be $true
        $ctx.DrainTimer | Should -Be $null
        $ctx.UiModelLists | Should -Be $null
        $ctx.WorkerSession | Should -Be $null
    }
}
