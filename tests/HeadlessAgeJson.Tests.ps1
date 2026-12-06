BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-SapwoodHeadlessAgeFixtureRoot {
        param(
            [Parameter(Mandatory)]
            [string] $RootPath
        )

        $null = New-Item -ItemType Directory -Path $RootPath -Force
        $ticksPerDay = $script:SapwoodTicksPerDay
        [long] $scanReference = [DateTime]::UtcNow.Ticks

        $specs = @(
            @{ Name = 'bucket0-a.txt'; DaysAgo = 1; Bytes = 10L }
            @{ Name = 'bucket0-b.txt'; DaysAgo = 2; Bytes = 20L }
            @{ Name = 'bucket1.txt'; DaysAgo = 60; Bytes = 100L }
            @{ Name = 'bucket2.txt'; DaysAgo = 400; Bytes = 1000L }
            @{ Name = 'bucket3.txt'; DaysAgo = 1200; Bytes = 10000L }
        )

        foreach ($spec in $specs) {
            $filePath = Join-Path $RootPath $spec.Name
            [int] $byteCount = [int]$spec.Bytes
            if ($byteCount -lt 1) {
                $byteCount = 1
            }

            [System.IO.File]::WriteAllBytes($filePath, [byte[]]::new($byteCount))
            [long] $utcTicks = $scanReference - ([long]$spec.DaysAgo * $ticksPerDay)
            $writeUtc = [DateTime]::new($utcTicks, [DateTimeKind]::Utc)
            (Get-Item -LiteralPath $filePath).LastWriteTimeUtc = $writeUtc
        }

        return $RootPath
    }

    function Get-SapwoodHeadlessRootAgeFieldsFromModel {
        param(
            [Parameter(Mandatory)]
            $Model
        )

        [int] $rootIndex = $script:SapwoodCompactRootFolderIndex
        return @{
            rootAge0Bytes          = [long]$Model.FolderAgeSubtreeBytes0[$rootIndex]
            rootAge1Bytes          = [long]$Model.FolderAgeSubtreeBytes1[$rootIndex]
            rootAge2Bytes          = [long]$Model.FolderAgeSubtreeBytes2[$rootIndex]
            rootAge3Bytes          = [long]$Model.FolderAgeSubtreeBytes3[$rootIndex]
            rootAgeUnknownBytes    = [long]$Model.FolderAgeSubtreeBytesUnknown[$rootIndex]
            rootNewestWriteUtcTicks = [long]$Model.FolderSubtreeNewestUtcTicks[$rootIndex]
        }
    }
}

Describe 'Headless JSON root age and clock fields' {
    It 'includes root age bucket totals and rootNewestWriteUtcTicks matching the compact model at root index' {
        $fixtureRoot = Join-Path $TestDrive 'headless-age-json'
        if (Test-Path -LiteralPath $fixtureRoot) {
            Remove-Item -LiteralPath $fixtureRoot -Recurse -Force
        }

        New-SapwoodHeadlessAgeFixtureRoot -RootPath $fixtureRoot | Out-Null

        $scanResult = Invoke-SapwoodHeadlessScan -RootPath $fixtureRoot
        $scanResult.ScanState | Should -Be $script:SapwoodScanState_Completed

        $expected = Get-SapwoodHeadlessRootAgeFieldsFromModel -Model $scanResult.Model
        $expected.rootAge0Bytes | Should -Be 30L
        $expected.rootAge1Bytes | Should -Be 100L
        $expected.rootAge2Bytes | Should -Be 1000L
        $expected.rootAge3Bytes | Should -Be 10000L
        $expected.rootAgeUnknownBytes | Should -Be 0L
        $expected.rootNewestWriteUtcTicks | Should -BeGreaterThan 0

        $summary = New-SapwoodHeadlessScanResultSummary -ScanResult $scanResult -ScanGuid ([guid]::NewGuid().ToString())
        [long]$summary['rootAge0Bytes'] | Should -Be $expected.rootAge0Bytes
        [long]$summary['rootAge1Bytes'] | Should -Be $expected.rootAge1Bytes
        [long]$summary['rootAge2Bytes'] | Should -Be $expected.rootAge2Bytes
        [long]$summary['rootAge3Bytes'] | Should -Be $expected.rootAge3Bytes
        [long]$summary['rootAgeUnknownBytes'] | Should -Be $expected.rootAgeUnknownBytes
        [long]$summary['rootNewestWriteUtcTicks'] | Should -Be $expected.rootNewestWriteUtcTicks

        $summary.ContainsKey('scanStartedUtcTicks') | Should -Be $true
        $summary.ContainsKey('scanFinishedUtcTicks') | Should -Be $true
        ([long]$summary['scanFinishedUtcTicks'] -ge [long]$summary['scanStartedUtcTicks']) | Should -Be $true

        $parsed = $summary | ConvertTo-Json -Compress | ConvertFrom-Json
        [long]$parsed.rootAge0Bytes | Should -Be $expected.rootAge0Bytes
        [long]$parsed.rootAge1Bytes | Should -Be $expected.rootAge1Bytes
        [long]$parsed.rootAge2Bytes | Should -Be $expected.rootAge2Bytes
        [long]$parsed.rootAge3Bytes | Should -Be $expected.rootAge3Bytes
        [long]$parsed.rootAgeUnknownBytes | Should -Be $expected.rootAgeUnknownBytes
        [long]$parsed.rootNewestWriteUtcTicks | Should -Be $expected.rootNewestWriteUtcTicks
    }
}
