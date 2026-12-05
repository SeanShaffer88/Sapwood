BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $scriptPath = Join-Path $repoRoot 'Sapwood.ps1'
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . $scriptPath

    $standardTreeSetup = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'

    function Get-SapwoodHeadlessSnapshotRootFolderRow {
        param(
            [Parameter(Mandatory)]
            $Snapshot
        )

        foreach ($row in @($Snapshot.Folders)) {
            if ([string]$row.RelativePath -eq '.') {
                return $row
            }
        }

        throw 'Snapshot is missing the root folder row (RelativePath ".").'
    }

    function Invoke-SapwoodHeadlessCliJson {
        param(
            [Parameter(Mandatory)]
            [string] $RootPath,

            [Parameter()]
            [string] $SnapshotPath
        )

        $argumentList = @(
            '-NoProfile'
            '-File'
            $scriptPath
            '-Headless'
            '-RootPath'
            $RootPath
        )

        if (-not [string]::IsNullOrWhiteSpace($SnapshotPath)) {
            $argumentList += @('-SnapshotPath', $SnapshotPath)
        }

        $stdoutPath = Join-Path $TestDrive ('headless-out-' + [Guid]::NewGuid().ToString('N') + '.txt')
        $stderrPath = Join-Path $TestDrive ('headless-err-' + [Guid]::NewGuid().ToString('N') + '.txt')

        $process = Start-Process `
            -FilePath (Get-Command pwsh).Source `
            -ArgumentList $argumentList `
            -Wait `
            -PassThru `
            -NoNewWindow `
            -RedirectStandardOutput $stdoutPath `
            -RedirectStandardError $stderrPath

        $stdout = Get-Content -LiteralPath $stdoutPath -Raw -Encoding UTF8
        if ([string]::IsNullOrWhiteSpace($stdout)) {
            $stderr = Get-Content -LiteralPath $stderrPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            throw ("Headless CLI produced no stdout. ExitCode=$($process.ExitCode) stderr=$stderr")
        }

        $jsonLine = ($stdout -split "`n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Last 1)
        return @{
            ExitCode = [int]$process.ExitCode
            Summary  = ($jsonLine | ConvertFrom-Json)
        }
    }
}

Describe 'Headless -SnapshotPath' {
    It 'writes a parseable snapshot whose root totals match the JSON summary' {
        $info = & $standardTreeSetup
        $snapDir = Join-Path $TestDrive 'snapshot-success'
        New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
        $snapPath = Join-Path $snapDir 'baseline.fsnap'

        $packagePath = Split-Path -Parent $info.TreeRoot
        $cli = Invoke-SapwoodHeadlessCliJson -RootPath $packagePath -SnapshotPath $snapPath
        $cli.ExitCode | Should -Be 0
        [string]$cli.Summary.snapshotPath | Should -Be ([System.IO.Path]::GetFullPath($snapPath))
        $cli.Summary.PSObject.Properties.Name | Should -Not -Contain 'snapshotError'
        Test-Path -LiteralPath $snapPath | Should -Be $true

        $parsed = Read-SapwoodSnapshotFile -Path $snapPath
        $rootRow = Get-SapwoodHeadlessSnapshotRootFolderRow -Snapshot $parsed
        [long]$rootRow.SubtreeLogicalBytes | Should -Be ([long]$cli.Summary.LogicalTotal)
        [long]$rootRow.SubtreeFileCount | Should -Be ([long]$cli.Summary.FileCount)
        [string]$parsed.ScanIdentity | Should -Be ''
    }

    It 'reports snapshotError and leaves scan state unchanged when the parent directory is missing' {
        $info = & $standardTreeSetup
        $missingParent = Join-Path $TestDrive ('missing-parent-' + [Guid]::NewGuid().ToString('N'))
        $snapPath = Join-Path $missingParent 'baseline.fsnap'

        $scanBefore = Invoke-SapwoodHeadlessScan -RootPath $info.TreeRoot
        $packagePath = Split-Path -Parent $info.TreeRoot
        $cli = Invoke-SapwoodHeadlessCliJson -RootPath $packagePath -SnapshotPath $snapPath

        $cli.ExitCode | Should -Be 0
        [byte]$cli.Summary.ScanState | Should -Be ([byte]$scanBefore.ScanState)
        [string]$cli.Summary.snapshotError | Should -Not -BeNullOrEmpty
        $cli.Summary.PSObject.Properties.Name | Should -Not -Contain 'snapshotPath'
        Test-Path -LiteralPath $snapPath | Should -Be $false
    }

    It 'does not require -SnapshotPath and omits snapshot fields from JSON when absent' {
        $info = & $standardTreeSetup
        $packagePath = Split-Path -Parent $info.TreeRoot
        $cli = Invoke-SapwoodHeadlessCliJson -RootPath $packagePath

        $cli.ExitCode | Should -Be 0
        $cli.Summary.PSObject.Properties.Name | Should -Not -Contain 'snapshotPath'
        $cli.Summary.PSObject.Properties.Name | Should -Not -Contain 'snapshotError'
    }

    It 'overwrites an existing snapshot file without error' {
        $info = & $standardTreeSetup
        $snapDir = Join-Path $TestDrive 'snapshot-overwrite'
        New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
        $snapPath = Join-Path $snapDir 'baseline.fsnap'
        Set-Content -LiteralPath $snapPath -Value 'stale' -Encoding UTF8

        $packagePath = Split-Path -Parent $info.TreeRoot
        $cli = Invoke-SapwoodHeadlessCliJson -RootPath $packagePath -SnapshotPath $snapPath
        $cli.ExitCode | Should -Be 0
        [string]$cli.Summary.snapshotPath | Should -Not -BeNullOrEmpty
        $cli.Summary.PSObject.Properties.Name | Should -Not -Contain 'snapshotError'

        $parsed = Read-SapwoodSnapshotFile -Path $snapPath
        $parsed.Folders.Count | Should -BeGreaterThan 0
    }
}
