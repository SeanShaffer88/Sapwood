BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function New-SnapshotSaveGuiFixtureCapture {
        param(
            [byte] $ScanState = $script:SapwoodScanState_Completed,
            [bool] $PartialResults = $false,
            [bool] $ExtensionTruncated = $false
        )

        $model = New-SapwoodCompactModel -RootFolderName 'D:\snap-gui'
        $childIndex = AddFolder -Model $model -Name 'docs' -ParentIndex 0
        $model.FolderSubtreeLogicalBytes[$childIndex] = [long]100
        $model.FolderOwnFileCounts[$childIndex] = 2
        $model.FolderSubtreeNewestUtcTicks[$childIndex] = [long]42

        $lists = Copy-SapwoodCompactModelLists -Source $model
        $bytes = [System.Collections.Generic.Dictionary[string, long]]::new()
        $bytes['.md'] = [long]100
        $counts = [System.Collections.Generic.Dictionary[string, int]]::new()
        $counts['.md'] = 2

        $started = [DateTime]::new(2024, 6, 1, 12, 0, 0, [DateTimeKind]::Utc)

        return @{
            UiModelLists               = $lists
            RootPath                   = 'D:\snap-gui'
            ScanState                  = $ScanState
            ScanId                     = '33333333-3333-3333-3333-333333333333'
            ScanIdentity               = 'TEST\user'
            ScanStartedUtcTicks        = $started.Ticks
            ScanFinishedUtcTicks       = $started.Ticks
            SavedUtcTicks              = $started.Ticks
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults           = $PartialResults
            ExtensionRollupBytes       = $bytes
            ExtensionRollupCounts      = $counts
            ExtensionRollupTruncated   = $ExtensionTruncated
        }
    }
}

Describe 'New-SapwoodSnapshotSaveUiCapture' {
    It 'copies extension rollup from window context on the UI thread' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $fixture = New-SnapshotSaveGuiFixtureCapture
        $ctx.ScanState = $script:SapwoodScanState_Scanning
        $ctx.UiModelLists = $fixture.UiModelLists
        $ctx.UiExtensionRollupBytes = $fixture.ExtensionRollupBytes
        $ctx.UiExtensionRollupCounts = $fixture.ExtensionRollupCounts
        $ctx.UiExtensionRollupTruncated = $true

        $capture = New-SapwoodSnapshotSaveUiCapture -Window $window
        $capture.ExtensionRollupBytes['.md'] | Should -Be ([long]100)
        $capture.ExtensionRollupCounts['.md'] | Should -Be 2
        $capture.ExtensionRollupTruncated | Should -Be $true
        $capture.IsPartialResults | Should -Be $true
    }
}

Describe 'Invoke-SapwoodUiHandleSaveSnapshot' {
    It 'round-trips a UI capture through Write-SapwoodSnapshotFile and Read-SapwoodSnapshotFile' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $fixture = New-SnapshotSaveGuiFixtureCapture -ExtensionTruncated $true
        $ctx.ScanState = $script:SapwoodScanState_Completed
        $ctx.UiModelLists = $fixture.UiModelLists
        $ctx.UiExtensionRollupBytes = $fixture.ExtensionRollupBytes
        $ctx.UiExtensionRollupCounts = $fixture.ExtensionRollupCounts
        $ctx.UiExtensionRollupTruncated = $true
        $ctx.ScanId = $fixture.ScanId
        $ctx.ScanIdentity = $fixture.ScanIdentity
        $ctx.ScanStartedUtcTicks = $fixture.ScanStartedUtcTicks
        $ctx.ScanFinishedUtcTicks = $fixture.ScanFinishedUtcTicks

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapGui_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $snapPath = Join-Path $tempDir 'capture.fsnap'
            $result = Invoke-SapwoodUiHandleSaveSnapshot -Window $window -TestOverride @{
                SnapshotSavePath = $snapPath
            }

            $result.Exported | Should -Be $true
            $result.Path | Should -Be $snapPath

            $snapshot = Read-SapwoodSnapshotFile -Path $snapPath
            $snapshot.ScanId | Should -Be $fixture.ScanId
            $snapshot.ScanIdentity | Should -Be 'TEST\user'
            $snapshot.ExtensionTruncated | Should -Be $true
            @($snapshot.Folders).Count | Should -Be 2
            @($snapshot.Extensions)[0].Extension | Should -Be '.md'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'marks partial results when scan state is still scanning' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $fixture = New-SnapshotSaveGuiFixtureCapture -ScanState $script:SapwoodScanState_Scanning -PartialResults $true
        $ctx.ScanState = $script:SapwoodScanState_Scanning
        $ctx.UiModelLists = $fixture.UiModelLists

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapPartial_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $snapPath = Join-Path $tempDir 'partial.fsnap'
            $result = Invoke-SapwoodUiHandleSaveSnapshot -Window $window -TestOverride @{
                SnapshotSavePath = $snapPath
                SnapshotCapture  = $fixture
            }

            $result.Exported | Should -Be $true
            $snapshot = Read-SapwoodSnapshotFile -Path $snapPath
            $snapshot.PartialResults | Should -Be $true
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'enables Save snapshot like CSV export when scan results exist' {
        $window = New-SapwoodMainWindow
        $saveButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'SaveSnapshotButton'
        $exportButton = Get-SapwoodMainWindowNamedElement -Window $window -Name 'ExportCsvButton'

        $saveButton.IsEnabled | Should -Be $false
        $exportButton.IsEnabled | Should -Be $false

        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $fixture = New-SnapshotSaveGuiFixtureCapture
        $ctx.ScanState = $script:SapwoodScanState_Completed
        $ctx.UiModelLists = $fixture.UiModelLists

        Update-SapwoodSaveSnapshotButton -Window $window
        Update-SapwoodExportCsvButton -Window $window

        $saveButton.IsEnabled | Should -Be $true
        $exportButton.IsEnabled | Should -Be $true
    }
}
