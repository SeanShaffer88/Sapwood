BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Get-SapwoodCsvFileBytes {
        param(
            [Parameter(Mandatory)]
            [string] $Path
        )

        return [System.IO.File]::ReadAllBytes($Path)
    }
}

Describe 'Format-CsvCell' {
    It 'prefixes spreadsheet formula injection characters' {
        Format-CsvCell -Value '=cmd' | Should -Be "'=cmd"
        Format-CsvCell -Value '+1' | Should -Be "'+1"
        Format-CsvCell -Value '-100' | Should -Be "'-100"
        Format-CsvCell -Value '@SUM(A1)' | Should -Be "'@SUM(A1)"
    }

    It 'escapes commas and quotes RFC-style' {
        Format-CsvCell -Value 'a,b' | Should -Be '"a,b"'
        Format-CsvCell -Value 'say "hi"' | Should -Be '"say ""hi"""'
    }

    It 'leaves plain text unchanged' {
        Format-CsvCell -Value 'plain.txt' | Should -Be 'plain.txt'
        Format-CsvCell -Value '100' | Should -Be '100'
    }
}

Describe 'Format-SapwoodCsvTimestampFromUtcTicks' {
    It 'formats UTC ticks as ISO8601 with local offset' {
        $utc = [DateTime]::SpecifyKind([DateTime]::Parse('2024-06-01T12:00:00'), [DateTimeKind]::Utc)
        $formatted = Format-SapwoodCsvTimestampFromUtcTicks -TimestampUtcTicks $utc.Ticks
        $formatted | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+[+-]\d{2}:\d{2}$'
        ([DateTimeOffset]::Parse($formatted)).UtcTicks | Should -Be $utc.Ticks
    }
}

Describe 'Write-CsvFile' {
    It 'writes UTF-8 BOM, CRLF, Unicode round-trip, and formula-safe cells' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvTest_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'export.csv'
            $unicodeName = 'café-文件.txt'
            $rows = @(
                @('Path', 'Note')
                @($unicodeName, '=cmd')
                @('comma,field', 'say "hi"')
            )

            Write-CsvFile -Path $path -Rows $rows

            $bytes = Get-SapwoodCsvFileBytes -Path $path
            $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)

            $text = [System.IO.File]::ReadAllText($path, [System.Text.UTF8Encoding]::new($true))
            $text -match "`r`n" | Should -Be $true
            $text -notmatch "(?<!\r)`n" | Should -Be $true

            $text | Should -Match ([regex]::Escape($unicodeName))
            $text | Should -Match "'=cmd"
            $text | Should -Match '"comma,field"'
            $text | Should -Match '""hi""'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'includes allocation capability and partial flags in metadata comment lines' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodCsvMeta_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'meta.csv'
            Write-CsvFile -Path $path -Rows @(@('A')) -Metadata @{
                AllocationCapabilityStatus = 'Unavailable'
                IsPartialResults           = $true
            }

            $text = [System.IO.File]::ReadAllText($path, [System.Text.UTF8Encoding]::new($true))
            $text | Should -Match '# AllocationCapability: Unavailable'
            $text | Should -Match '# PartialResults: true'
            $text | Should -Match '# AccountingPolicy:'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
