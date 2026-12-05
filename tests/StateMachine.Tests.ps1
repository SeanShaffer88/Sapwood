BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }
}

Describe 'Get-NextScanState transitions' {
    It 'accepts Idle to Scanning to Cancelling to CancelledPartial' {
        $idle = $script:SapwoodScanState_Idle
        $scanning = $script:SapwoodScanState_Scanning
        $cancelling = $script:SapwoodScanState_Cancelling
        $cancelledPartial = $script:SapwoodScanState_CancelledPartial

        $step1 = Get-NextScanState -CurrentState $idle -Event $script:SapwoodScanStateEvent_ScanStarted
        $step1.IsAccepted | Should -Be $true
        $step1.NextState | Should -Be $scanning

        $step2 = Get-NextScanState -CurrentState $step1.NextState -Event $script:SapwoodScanStateEvent_CancelRequested
        $step2.IsAccepted | Should -Be $true
        $step2.NextState | Should -Be $cancelling

        $step3 = Get-NextScanState -CurrentState $step2.NextState -Event $script:SapwoodScanStateEvent_WorkerCancelled
        $step3.IsAccepted | Should -Be $true
        $step3.NextState | Should -Be $cancelledPartial
    }

    It 'rejects illegal transitions' {
        $idle = $script:SapwoodScanState_Idle
        $completed = $script:SapwoodScanState_Completed

        $illegal = Get-NextScanState -CurrentState $idle -Event $script:SapwoodScanStateEvent_CancelRequested
        $illegal.IsAccepted | Should -Be $false
        $illegal.NextState | Should -Be $idle

        $skipConfirm = Get-NextScanState -CurrentState $completed -Event $script:SapwoodScanStateEvent_ScanStarted
        $skipConfirm.IsAccepted | Should -Be $false
        $skipConfirm.NextState | Should -Be $completed
    }

    It 'maps Idle validation failure to FailedBeforeStart without results path' {
        $idle = $script:SapwoodScanState_Idle
        $failedBeforeStart = $script:SapwoodScanState_FailedBeforeStart

        $failed = Get-NextScanState -CurrentState $idle -Event $script:SapwoodScanStateEvent_RootValidationFailed
        $failed.IsAccepted | Should -Be $true
        $failed.NextState | Should -Be $failedBeforeStart

        $recovered = Get-NextScanState -CurrentState $failedBeforeStart -Event $script:SapwoodScanStateEvent_ValidationSucceeded
        $recovered.IsAccepted | Should -Be $true
        $recovered.NextState | Should -Be $idle
    }

    It 'requires ConfirmDiscardResults before leaving a terminal state with results' {
        $completed = $script:SapwoodScanState_Completed
        $idle = $script:SapwoodScanState_Idle

        $discarded = Get-NextScanState -CurrentState $completed -Event $script:SapwoodScanStateEvent_ConfirmDiscardResults
        $discarded.IsAccepted | Should -Be $true
        $discarded.NextState | Should -Be $idle
    }
}

Describe 'UI scan control enablement and presentation' {
    It 'disables Scan and enables Cancel only while Scanning' {
        $enablement = Get-SapwoodUiScanControlEnablement -ScanState $script:SapwoodScanState_Scanning
        $enablement.ScanButtonEnabled | Should -Be $false
        $enablement.CancelButtonEnabled | Should -Be $true
        $enablement.RootPathInputEnabled | Should -Be $false
    }

    It 'shows provisional root coverage label during Scanning' {
        $presentation = Get-SapwoodUiScanStatePresentation `
            -ScanState $script:SapwoodScanState_Scanning `
            -ProvisionalRootPercent 42.5
        $presentation.SummaryProvisionalPercentText | Should -Be '42.5% of root (provisional)'
        $presentation.SummaryScanStateText | Should -Match 'provisional'
    }

    It 'labels partial terminal states in summary status' {
        $partial = Get-SapwoodUiScanStatePresentation -ScanState $script:SapwoodScanState_CancelledPartial
        $partial.SummaryScanStateText | Should -Match 'partial'
    }

    It 'applies Cancelling status text on the UI thread context' {
        $window = New-SapwoodMainWindow
        $cancelButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CancelButton'
        $statusText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'StatusTextBlock'

        $cancelButton.IsEnabled | Should -Be $false

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        $cancelButton.IsEnabled | Should -Be $true

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_CancelRequested
        $statusText.Text | Should -Match 'Cancelling'
        $cancelButton.IsEnabled | Should -Be $false
    }
}

Describe 'Scan progress bar indeterminate behavior' {
    It 'is idle with Value 0 before scan starts' {
        $window = New-SapwoodMainWindow
        $scanProgressBar = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ScanProgressBar'

        $scanProgressBar.IsIndeterminate | Should -Be $false
        $scanProgressBar.Value | Should -Be 0
    }

    It 'is indeterminate while Scanning and after drain with provisional coverage' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $scanProgressBar = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ScanProgressBar'

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        $scanProgressBar.IsIndeterminate | Should -Be $true

        $ctx.ResultQueue = New-SapwoodScanResultQueue -BoundedCapacity 32 -MaxQueuedEntries 10000 -MaxQueuedPayloadBytes 16777216
        $batch = New-SapwoodScanBatch `
            -ProgressPath 'C:\data\partial' `
            -Counts @{
                ProvisionalRootPercent = 55.5
            }
        $null = Add-SapwoodScanResultBatch -Queue $ctx.ResultQueue -Batch $batch -TimeoutMilliseconds 1000
        $null = Invoke-SapwoodUiDrainQueueTick -Window $window

        $scanProgressBar.IsIndeterminate | Should -Be $true
        $scanProgressBar.Value | Should -Be 0
    }

    It 'is indeterminate while Cancelling' {
        $window = New-SapwoodMainWindow
        $scanProgressBar = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ScanProgressBar'

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_CancelRequested

        $scanProgressBar.IsIndeterminate | Should -Be $true
    }

    It 'resets to determinate Value 0 after Completed' {
        $window = New-SapwoodMainWindow
        $scanProgressBar = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ScanProgressBar'

        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_ScanStarted
        $null = Invoke-SapwoodUiTransitionScanState `
            -Window $window `
            -Event $script:SapwoodScanStateEvent_WorkerCompletedClean

        $scanProgressBar.IsIndeterminate | Should -Be $false
        $scanProgressBar.Value | Should -Be 0
    }
}
