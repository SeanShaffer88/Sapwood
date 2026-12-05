BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $scriptPath = Join-Path $repoRoot 'Sapwood.ps1'
    $fixtureSetup = Join-Path $repoRoot 'tests\fixtures\standard-tree\Setup-StandardTreeFixture.ps1'
    $fixtureRoot = Join-Path $repoRoot 'tests\fixtures\standard-tree\tree'
}

Describe 'M2 UI scan-drain-complete smoke' {
    It 'launches with SAPWOOD_AUTO_SCAN, reaches Completed, and shows a logical total and tree root' {
        if (-not (Test-Path -LiteralPath $fixtureRoot)) {
            & $fixtureSetup | Out-Null
        }

        $fixtureRoot | Should -Not -BeNullOrEmpty
        Test-Path -LiteralPath $fixtureRoot | Should -Be $true

        $previousAutoScan = $env:SAPWOOD_AUTO_SCAN
        $previousUiSmoke = $env:SAPWOOD_UI_SMOKE
        $previousTest = $env:SAPWOOD_TEST
        try {
            $env:SAPWOOD_AUTO_SCAN = $fixtureRoot
            Remove-Item Env:SAPWOOD_UI_SMOKE -ErrorAction SilentlyContinue
            Remove-Item Env:SAPWOOD_TEST -ErrorAction SilentlyContinue

            $output = & pwsh.exe -NoProfile -STA -File $scriptPath 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0
            $output | Should -Match 'SAPWOOD_AUTO_SCAN_RESULT'

            $match = [regex]::Match(
                $output,
                'SAPWOOD_AUTO_SCAN_RESULT ScanState=(?<state>\S+) LogicalBytes=(?<logical>-?\d+) TreeRootCount=(?<tree>\d+) SummaryLogical=(?<summary>.+)')
            $match.Success | Should -Be $true
            $match.Groups['state'].Value | Should -Be 'Completed'
            [long]$match.Groups['logical'].Value | Should -BeGreaterThan 0
            [int]$match.Groups['tree'].Value | Should -BeGreaterThan 0
            $match.Groups['summary'].Value.Trim() | Should -Match '^[1-9]'
        }
        finally {
            if ($null -eq $previousAutoScan) {
                Remove-Item Env:SAPWOOD_AUTO_SCAN -ErrorAction SilentlyContinue
            }
            else {
                $env:SAPWOOD_AUTO_SCAN = $previousAutoScan
            }

            if ($null -eq $previousUiSmoke) {
                Remove-Item Env:SAPWOOD_UI_SMOKE -ErrorAction SilentlyContinue
            }
            else {
                $env:SAPWOOD_UI_SMOKE = $previousUiSmoke
            }

            if ($null -eq $previousTest) {
                Remove-Item Env:SAPWOOD_TEST -ErrorAction SilentlyContinue
            }
            else {
                $env:SAPWOOD_TEST = $previousTest
            }
        }
    }
}
