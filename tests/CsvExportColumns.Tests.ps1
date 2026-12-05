BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Get-SapwoodCsvExportDataLines {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($true))
        $lines = @($text -split "`r`n" | Where-Object { $_ -and -not $_.StartsWith('#') })
        return $lines
    }

    function New-CsvExportColumnsFixtureModel {
        param(
            [string] $RootPath = 'C:\ExportFixture',
            [string] $FileName = 'sample.txt',
            [long] $UtcTicks = 0,
            [long] $LogicalBytes = 2048
        )

        $model = New-SapwoodCompactModel -RootFolderName $RootPath
        $model.FolderSubtreeLogicalBytes[0] = $LogicalBytes
        $model.FolderSubtreeFileCounts[0] = 1
        $model.FolderSubtreeFolderCounts[0] = 0
        $model.FolderCompressedSparseCounts[0] = 0
        $model.FolderStatusBytes[0] = [byte]0

        $null = AddFile -Model $model -Name $FileName -ParentFolderIndex 0 `
            -LogicalBytes $LogicalBytes -AllocatedBytes $script:SapwoodAllocatedBytesUnknown `
            -UtcTicks $UtcTicks -Flags ([byte]0)

        return $model
    }
}

Describe 'Get-SapwoodCsvExportFolderDetailsRowsFromSnapshot' {
    It 'exports ISO8601 Modified for non-zero ticks and empty Modified for ticks 0' {
        $knownTicks = ([DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T12:00:00'), [DateTimeKind]::Utc)).Ticks
        $lists = Copy-SapwoodCompactModelLists -Source (New-CsvExportColumnsFixtureModel -UtcTicks $knownTicks)
        $snapshot = @{
            UiModelLists        = $lists
            SelectedFolderIndex   = 0
            SelectedFolderPath    = 'C:\ExportFixture'
        }

        $exportRows = @(Get-SapwoodCsvExportFolderDetailsRowsFromSnapshot -Snapshot $snapshot)
        $exportRows[0][5] | Should -Be 'Modified'
        $dataRow = $exportRows[1]
        $dataRow[5] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+[+-]\d{2}:\d{2}$'
        ([DateTimeOffset]::Parse([string]$dataRow[5])).UtcTicks | Should -Be $knownTicks

        $zeroLists = Copy-SapwoodCompactModelLists -Source (New-CsvExportColumnsFixtureModel -UtcTicks 0)
        $zeroSnapshot = @{
            UiModelLists        = $zeroLists
            SelectedFolderIndex   = 0
            SelectedFolderPath    = 'C:\ExportFixture'
        }
        $zeroRow = @(Get-SapwoodCsvExportFolderDetailsRowsFromSnapshot -Snapshot $zeroSnapshot)[1]
        $zeroRow[5] | Should -Be ''
    }

    It 'prefixes formula injection in exported Path cells only in the written file' {
        $rootPath = '=C:\Inject'
        $lists = Copy-SapwoodCompactModelLists -Source (New-CsvExportColumnsFixtureModel -RootPath $rootPath -UtcTicks 0)
        $snapshot = @{
            ScopeKind             = 'FolderDetails'
            ExportScope           = ('CurrentView:FolderDetails;Folder={0}' -f $rootPath)
            ScanState             = $script:SapwoodScanState_Completed
            ScanId                = '33333333-3333-3333-3333-333333333333'
            RootPath              = $rootPath
            SelectedFolderIndex   = 0
            SelectedFolderPath    = $rootPath
            UiModelLists          = $lists
            HeapFileIndices       = @()
            UiIssueSamples        = [System.Collections.Generic.List[hashtable]]::new()
            IsIssuesSampleTruncated = $false
            AllocationCapabilityStatus = 'Unavailable'
            IsPartialResults      = $false
        }

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvColumns_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'export.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot
            $dataLine = (Get-SapwoodCsvExportDataLines -Path $exportPath)[1]
            $dataLine | Should -Match "^File,'=C:\\Inject\\sample\.txt,"
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Get-SapwoodCsvExportLargestFilesRowsFromSnapshot' {
    It 'includes Modified column with ISO8601 or empty for ticks 0' {
        $knownTicks = ([DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T08:30:00'), [DateTimeKind]::Utc)).Ticks
        $model = New-CsvExportColumnsFixtureModel -UtcTicks $knownTicks
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $snapshot = @{
            UiModelLists      = $lists
            HeapFileIndices   = @(0)
        }

        $exportRows = @(Get-SapwoodCsvExportLargestFilesRowsFromSnapshot -Snapshot $snapshot)
        $exportRows[0][4] | Should -Be 'Modified'
        $dataRow = $exportRows[1]
        $dataRow[4] | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+[+-]\d{2}:\d{2}$'

        $zeroModel = New-CsvExportColumnsFixtureModel -UtcTicks 0
        $zeroSnapshot = @{
            UiModelLists    = (Copy-SapwoodCompactModelLists -Source $zeroModel)
            HeapFileIndices = @(0)
        }
        $zeroData = @(Get-SapwoodCsvExportLargestFilesRowsFromSnapshot -Snapshot $zeroSnapshot)[1]
        $zeroData[4] | Should -Be ''
    }
}
