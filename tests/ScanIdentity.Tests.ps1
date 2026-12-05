BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $script:HoldWorkerScript = @'
param($RootPath, $CancellationToken, $ResultQueue, $ModelLists, $AllocationCapability, $MaxFileRecords, $MaxWorkingSetMiB)
while (-not $CancellationToken.IsCancellationRequested) {
    Start-Sleep -Milliseconds 40
}
'@
}

Describe 'Scan identity capture at scan start' {
    It 'stores WindowsIdentity.Name on window context and summary when a hosted scan starts' {
        $expectedIdentity = Get-SapwoodProcessScanIdentityName
        $expectedIdentity | Should -Not -BeNullOrEmpty

        $window = New-SapwoodMainWindow
        try {
            $started = Start-SapwoodUiHostedScan -Window $window -RootPath 'C:\SapwoodIdentity' -TestOverride @{
                WorkerPipelineScript = $script:HoldWorkerScript
            }
            $started.Started | Should -Be $true

            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            $ctx.ScanIdentity | Should -Be $expectedIdentity

            $model = Get-SapwoodSummaryPanelModel -Window $window
            $model.ScanIdentity | Should -Be (Format-SapwoodSummaryScanIdentityText -ScanIdentity $expectedIdentity)
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.CancellationSource) {
                $ctx.CancellationSource.Cancel()
            }

            Complete-SapwoodUiHostedScan -Window $window
        }
    }

    It 'includes scan identity in Help/About runtime lines and diagnostics after capture' {
        $expectedIdentity = Get-SapwoodProcessScanIdentityName
        $window = New-SapwoodMainWindow
        Invoke-SapwoodUiCaptureScanIdentityForScanStart -Window $window

        $helpText = Get-SapwoodHelpAboutText -Window $window
        $helpText | Should -Match ([regex]::Escape($expectedIdentity))
        $helpText | Should -Match 'Runtime \(this session\)'

        $dump = New-SapwoodDiagnosticsDumpText -Window $window
        $dump | Should -Match ([regex]::Escape(('Scan identity: {0}' -f $expectedIdentity)))

        $copyLine = Get-SapwoodCopySummaryScanIdentityLine -Window $window
        $copyLine | Should -Be (Format-SapwoodSummaryScanIdentityText -ScanIdentity $expectedIdentity)

        Get-SapwoodSnapshotHeaderScanIdentityValue -Window $window | Should -Be $expectedIdentity
    }
}

Describe 'Headless scan identity metadata' {
    It 'omits scanIdentity from JSON summary' {
        $info = & (Join-Path $PSScriptRoot 'fixtures/enumeration/Setup-EnumerationFixtures.ps1')
        $result = Invoke-SapwoodHeadlessScan -RootPath $info.TreeRoot
        $summary = New-SapwoodHeadlessScanResultSummary -ScanResult $result -ScanGuid ([guid]::NewGuid().ToString())
        $summary.ContainsKey('scanIdentity') | Should -Be $false
        $summary.ContainsKey('ScanIdentity') | Should -Be $false
    }
}

Describe 'CSV export scan identity preamble' {
    It 'includes ScanIdentity and ScanStartedUtc comment lines when present on snapshot' {
        $identity = Get-SapwoodProcessScanIdentityName
        $startTicks = [DateTime]::UtcNow.AddMinutes(-1).Ticks
        $lines = New-SapwoodCsvExportMetadataCommentLines -Metadata @{
            ScanIdentity        = $identity
            ScanStartedUtcTicks = $startTicks
            AllocationCapabilityStatus = (Get-AllocationCapability).Status
            IsPartialResults    = $true
        }

        ($lines -join "`n") | Should -Match ([regex]::Escape(('# ScanIdentity: {0}' -f $identity)))
        ($lines -join "`n") | Should -Match '# ScanStartedUtc:'
    }
}
