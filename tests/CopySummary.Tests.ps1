BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Initialize-CopySummaryTestWindow {
        param(
            [string] $ScanRoot = '\\fileserver\projects\demo',
            [byte] $ScanState = $script:SapwoodScanState_CompletedWithIssues
        )

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.WorkerModelLists = Copy-SapwoodCompactModelLists
        $ctx.ActiveScanRootPath = $ScanRoot
        $ctx.ScanIdentity = 'CONTOSO\scanuser'
        $ctx.ScanState = $ScanState
        $ctx.UiIssueTotalCount = 3
        $ctx.UiIssueCategoryCounts = @{
            ([byte]$script:SapwoodIssueCategory_AccessDenied)   = 2
            ([byte]$script:SapwoodIssueCategory_ReparseSkipped) = 1
        }
        $null = $ctx.UiIssueSamples.Add(@{
                Category          = $script:SapwoodIssueCategory_AccessDenied
                Operation         = 'Enumerate'
                Path              = '\\fileserver\projects\demo\secret'
                Message           = 'denied'
                TimestampUtcTicks = [long]1
            })

        $startUtc = [datetime]::new(2026, 10, 21, 16, 2, 11, [DateTimeKind]::Utc)
        $finishUtc = [datetime]::new(2026, 10, 21, 16, 9, 40, [DateTimeKind]::Utc)
        $ctx.ScanStartedUtcTicks = $startUtc.Ticks
        $ctx.ScanFinishedUtcTicks = $finishUtc.Ticks

        $ctx.UiModelLists.FolderSubtreeLogicalBytes[0] = [long]2000
        $ctx.UiModelLists.FolderSubtreeFileCounts[0] = 41200
        $null = $ctx.UiModelLists.FolderNames.Add('child')
        $ctx.UiModelLists.FolderAgeSubtreeBytes2[0] = [long]500
        $ctx.UiModelLists.FolderAgeSubtreeBytes3[0] = [long]700
        $knownTicks = [datetime]::new(2026, 10, 19, 5, 14, 0, [DateTimeKind]::Utc).Ticks
        $ctx.UiModelLists.FolderSubtreeNewestUtcTicks[0] = [long]$knownTicks

        Update-SapwoodCopySummaryButton -Window $window
        Update-SapwoodExportCsvButton -Window $window

        return $window
    }

    function Get-CopySummaryNonRootPathViolations {
        param(
            [Parameter(Mandatory)]
            [string[]] $Lines
        )

        $violations = [System.Collections.Generic.List[string]]::new()
        foreach ($line in $Lines) {
            if ($line -match '^Root:\s') {
                continue
            }

            if ($line -match '\\\\\\\\' -or $line -match '[A-Za-z]:\\') {
                $null = $violations.Add($line)
            }
        }

        return @($violations.ToArray())
    }
}

Describe 'Build-SapwoodCopySummaryText' {
    It 'includes required ticket labels and root path only on the Root line' {
        $window = Initialize-CopySummaryTestWindow
        $text = Build-SapwoodCopySummaryText -Window $window
        $lines = @($text -split "`r`n|`n")

        $text | Should -Match 'Sapwood summary'
        $text | Should -Match 'Root:\s+\\\\fileserver\\projects\\demo'
        $text | Should -Match 'State:\s+CompletedWithIssues \(partial: no\)'
        $text | Should -Match 'Scanned as:\s+CONTOSO\\scanuser'
        $text | Should -Match 'Started:'
        $text | Should -Match 'Finished:'
        $text | Should -Match 'Logical total:'
        $text | Should -Match 'Folders / files:'
        $text | Should -Match 'Older than 1y:'
        $text | Should -Match 'Last activity:'
        $text | Should -Match 'Issues:'
        $text | Should -Match 'Allocated size:'

        $violations = Get-CopySummaryNonRootPathViolations -Lines $lines
        $violations.Count | Should -Be 0
    }

    It 'formats issue breakdown counts without colons between category and count' {
        $window = Initialize-CopySummaryTestWindow
        $text = Build-SapwoodCopySummaryText -Window $window

        $text | Should -Match 'Issues:\s+3 \(AccessDenied 2, ReparseSkipped 1\)'
        $text | Should -Not -Match 'AccessDenied: 2'
    }

    It 'enables Copy summary when CSV export is enabled and copies built text' {
        $window = Initialize-CopySummaryTestWindow
        $exportButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExportCsvButton'
        $copySummaryButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CopySummaryButton'

        $exportButton.IsEnabled | Should -Be $true
        $copySummaryButton.IsEnabled | Should -Be $true

        $script:CapturedClipboardText = $null
        $result = Invoke-SapwoodUiHandleCopySummary -Window $window -TestOverride @{
            SetClipboardText = { param($Text) $script:CapturedClipboardText = [string]$Text }
        }

        $result.Copied | Should -Be $true
        $script:CapturedClipboardText | Should -Be (Build-SapwoodCopySummaryText -Window $window)
    }

    It 'disables Copy summary when scan results are not available' {
        $window = New-SapwoodMainWindow
        Update-SapwoodCopySummaryButton -Window $window
        $copySummaryButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'CopySummaryButton'
        $copySummaryButton.IsEnabled | Should -Be $false
    }
}
