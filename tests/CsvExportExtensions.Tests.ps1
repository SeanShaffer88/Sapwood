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

    function Get-SapwoodCsvExportCommentLines {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        $text = [System.IO.File]::ReadAllText($Path, [System.Text.UTF8Encoding]::new($true))
        return @($text -split "`r`n" | Where-Object { $_ -and $_.StartsWith('#') })
    }

    function New-ExtensionsCsvRollupDictionaries {
        param(
            [Parameter(Mandatory)]
            [hashtable[]] $Entries
        )

        $rollupBytes = [System.Collections.Generic.Dictionary[string, long]]::new([StringComparer]::Ordinal)
        $rollupCounts = [System.Collections.Generic.Dictionary[string, int]]::new([StringComparer]::Ordinal)
        foreach ($entry in $Entries) {
            [string] $key = [string]$entry.Key
            $rollupBytes[$key] = [long]$entry.Bytes
            $rollupCounts[$key] = [int]$entry.Count
        }

        return @{
            Bytes  = $rollupBytes
            Counts = $rollupCounts
        }
    }

    function New-ExtensionsCsvExportFixtureSnapshot {
        param(
            [Parameter(Mandatory)]
            [hashtable[]] $RollupEntries,
            [string] $ExtensionsScope = $script:SapwoodExtensionScope_WholeScan
        )

        $model = New-SapwoodCompactModel -RootFolderName 'C:\ExportFixture'
        $model.FolderSubtreeLogicalBytes[0] = 130L
        $lists = Copy-SapwoodCompactModelLists -Source $model
        $rollup = New-ExtensionsCsvRollupDictionaries -Entries $RollupEntries

        return @{
            ScopeKind                   = 'Extensions'
            ExportScope                 = 'CurrentView:Extensions'
            ScanState                   = $script:SapwoodScanState_Completed
            ScanId                      = '44444444-4444-4444-4444-444444444444'
            RootPath                    = 'C:\ExportFixture'
            SelectedFolderIndex         = 0
            SelectedFolderPath          = 'C:\ExportFixture'
            ExportTimestampUtcTicks     = ([DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T12:00:00'), [DateTimeKind]::Utc)).Ticks
            UiModelLists                = $lists
            HeapFileIndices             = @()
            UiIssueSamples              = [System.Collections.Generic.List[hashtable]]::new()
            IsIssuesSampleTruncated     = $false
            AllocationCapabilityStatus  = 'Unavailable'
            IsPartialResults            = $false
            ExtensionsScope             = $ExtensionsScope
            ExtensionsAllowLargeAggregate = $false
            UiExtensionRollupBytes      = $rollup.Bytes
            UiExtensionRollupCounts     = $rollup.Counts
            UiExtensionRollupTruncated  = $false
        }
    }
}

Describe 'Get-SapwoodCsvExportExtensionsRowsFromSnapshot' {
    It 'exports raw logical byte values without size formatting' {
        $snapshot = New-ExtensionsCsvExportFixtureSnapshot -RollupEntries @(
            @{ Key = 'txt'; Bytes = 10L; Count = 1 }
            @{ Key = 'log'; Bytes = 120L; Count = 2 }
        )
        $exportRows = @(Get-SapwoodCsvExportExtensionsRowsFromSnapshot -Snapshot $snapshot)
        $exportRows[0][1] | Should -Be 'LogicalBytes'

        $logRow = @($exportRows | Where-Object { $_[0] -eq 'log' })[0]
        $logRow[1] | Should -Be '120'
        $logRow[1] | Should -Not -Match '[KMG]iB'
    }
}

Describe 'Export-SapwoodCsvFromSnapshot Extensions scope' {
    It 'includes ExtensionsScope in the metadata preamble and formula-prefixes = keys' {
        $formulaKey = '=(none)'
        $snapshot = New-ExtensionsCsvExportFixtureSnapshot -RollupEntries @(
            @{ Key = $formulaKey; Bytes = 42L; Count = 1 }
            @{ Key = 'txt'; Bytes = 10L; Count = 1 }
        )

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvExtensions_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $exportPath = Join-Path $tempDir 'extensions.csv'
            Export-SapwoodCsvFromSnapshot -Path $exportPath -Snapshot $snapshot

            $comments = Get-SapwoodCsvExportCommentLines -Path $exportPath
            ($comments | Where-Object { $_ -like '# ExportScope: CurrentView:Extensions' }).Count | Should -Be 1
            ($comments | Where-Object { $_ -like '# ExtensionsScope: Whole scan' }).Count | Should -Be 1

            $dataLines = Get-SapwoodCsvExportDataLines -Path $exportPath
            $formulaLine = @($dataLines | Where-Object { $_ -like "*$formulaKey*" })[0]
            $formulaLine | Should -Match "^'=\(none\),"
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
