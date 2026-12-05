BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }

    function Get-SapwoodCsvFileBytes {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        return [System.IO.File]::ReadAllBytes($Path)
    }

    function New-CsvExportIntegrationFixtureSnapshot {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\ExportFixture'
        $model.FolderSubtreeLogicalBytes[0] = [long]2048
        $model.FolderSubtreeFileCounts[0] = 1
        $model.FolderSubtreeFolderCounts[0] = 0
        $model.FolderCompressedSparseCounts[0] = 0
        $model.FolderStatusBytes[0] = [byte]0

        $null = AddFile -Model $model -Name 'sample.txt' -ParentFolderIndex 0 `
            -LogicalBytes ([long]2048) -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks ([long]0) -Flags ([byte]0)

        $lists = Copy-SapwoodCompactModelLists -Source $model

        return @{
            ScopeKind                  = 'FolderDetails'
            ExportScope                = 'CurrentView:FolderDetails;Folder=C:\ExportFixture'
            ScanState                  = $script:SapwoodScanState_Completed
            ScanId                     = '11111111-1111-1111-1111-111111111111'
            RootPath                   = 'C:\ExportFixture'
            SelectedFolderIndex        = 0
            SelectedFolderPath         = 'C:\ExportFixture'
            UiModelLists               = $lists
            HeapFileIndices            = @()
            UiIssueSamples             = [System.Collections.Generic.List[hashtable]]::new()
            IsIssuesSampleTruncated    = $false
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults           = $false
        }
    }
}

Describe 'Export-SapwoodCsvFromSnapshot' {
    It 'writes bytes matching the golden fixture export' {
        $snapshot = New-CsvExportIntegrationFixtureSnapshot
        $goldenPath = Join-Path $PSScriptRoot 'fixtures\csv-export-integration.golden.csv'
        $goldenPath | Should -Exist

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvExport_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'export.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot

            $actual = Get-SapwoodCsvFileBytes -Path $exportPath
            $expected = Get-SapwoodCsvFileBytes -Path $goldenPath
            $actual.Count | Should -Be $expected.Count
            for ($i = 0; $i -lt $expected.Count; $i++) {
                $actual[$i] | Should -Be $expected[$i]
            }
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Invoke-SapwoodUiHandleExportCsv' {
    It 'confirms overwrite before replacing an existing export file' {
        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.ScanState = $script:SapwoodScanState_Completed
        $ctx.ScanId = '22222222-2222-2222-2222-222222222222'
        $fixture = New-CsvExportIntegrationFixtureSnapshot
        $ctx.UiModelLists = $fixture.UiModelLists

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvOverwrite_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $targetPath = Join-Path $tempDir 'existing.csv'
            [System.IO.File]::WriteAllText($targetPath, 'placeholder')

            $declined = Invoke-SapwoodUiHandleExportCsv -Window $window -TestOverride @{
                ExportCsvPath          = $targetPath
                CsvOverwriteConfirmed  = $false
                ExportSnapshot         = $fixture
            }
            $declined.Exported | Should -Be $false
            $declined.Cancelled | Should -Be $true
            (Get-Content -LiteralPath $targetPath -Raw) | Should -Be 'placeholder'

            $accepted = Invoke-SapwoodUiHandleExportCsv -Window $window -TestOverride @{
                ExportCsvPath          = $targetPath
                CsvOverwriteConfirmed  = $true
                ExportSnapshot         = $fixture
            }
            $accepted.Exported | Should -Be $true
            $accepted.Cancelled | Should -Be $false

            $bytes = Get-SapwoodCsvFileBytes -Path $targetPath
            $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
