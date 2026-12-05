BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    $setupScript = Join-Path $PSScriptRoot 'fixtures/enumeration/Setup-EnumerationFixtures.ps1'
    $fixtureInfo = & $setupScript
    $secretPath = Join-Path $fixtureInfo.DeniedDir 'secret.txt'
}

Describe 'New-SapwoodDiagnosticsDumpText' {
    It 'includes scan identity and root age bucket totals without scanned paths' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $ctx.ScanIdentity = 'TEST\diagnostics-user'
        $ctx.ScanState = $script:SapwoodScanState_Completed
        $startUtc = [datetime]::new(2026, 10, 21, 16, 0, 0, [DateTimeKind]::Utc)
        $finishUtc = [datetime]::new(2026, 10, 21, 16, 5, 0, [DateTimeKind]::Utc)
        $ctx.ScanStartedUtcTicks = $startUtc.Ticks
        $ctx.ScanFinishedUtcTicks = $finishUtc.Ticks
        $ctx.UiModelLists.FolderSubtreeFileCounts[0] = 5000
        $ctx.UiModelLists.FolderAgeSubtreeBytes0[0] = [long]100
        $ctx.UiModelLists.FolderAgeSubtreeBytes1[0] = [long]200
        $ctx.UiExtensionRollupTruncated = $true

        $dump = New-SapwoodDiagnosticsDumpText -Window $window
        $dump | Should -Match ([regex]::Escape('Scan identity: TEST\diagnostics-user'))
        $dump | Should -Match 'Root subtree age bucket totals'
        $dump | Should -Match '< 30d:'
        $dump | Should -Match 'Extension rollup truncated: True'
        $dump | Should -Match 'Files per second:'
        $dump | Should -Match 'Find results capped:'
        $dump | Should -Match 'Top Folders results capped:'
        $dump | Should -Not -Match '\\\\secret'
        $dump | Should -Not -Match '\\projects\\'
    }

    It 'includes PowerShell version and allocation capability without scan paths when idle' {
        $window = New-SapwoodMainWindow
        $rootPathTextBox = Get-SapwoodMainWindowNamedElement -Window $window -Name 'RootPathTextBox'
        $rootPathTextBox.Text = $fixtureInfo.TreeRoot

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodDiagnostics_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $dumpPath = Join-Path $tempDir 'diagnostics.txt'
            Write-SapwoodDiagnosticsDumpToPath -Path $dumpPath -Window $window
            $content = [System.IO.File]::ReadAllText($dumpPath)

            $content | Should -Match 'PowerShell version:'
            $cap = Get-AllocationCapability
            $content | Should -Match ([regex]::Escape($cap.Status))
            $content | Should -Match 'Allocation capability status:'
            $content | Should -Match 'Scan state: Idle'
            $content | Should -Not -Match ([regex]::Escape($secretPath))
            $content | Should -Not -Match ([regex]::Escape($fixtureInfo.DeniedDir))
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Invoke-SapwoodUiHandleSaveDiagnosticsDump' {
    It 'writes diagnostics through the Help/About save handler hook' {
        $window = New-SapwoodMainWindow
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodDiagnosticsUi_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $dumpPath = Join-Path $tempDir 'diagnostics-ui.txt'
            $result = Invoke-SapwoodUiHandleSaveDiagnosticsDump -Window $window -TestOverride @{
                DiagnosticsDumpPath = $dumpPath
            }

            $result.Exported | Should -Be $true
            $result.Path | Should -Be $dumpPath
            Test-Path -LiteralPath $dumpPath | Should -Be $true
            $content = [System.IO.File]::ReadAllText($dumpPath)
            $content | Should -Match 'Environment / preflight'
            $content | Should -Match 'Memory'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
