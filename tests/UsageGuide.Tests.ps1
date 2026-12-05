BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $docPath = Join-Path $repoRoot 'docs/usage-guide.md'
}

Describe 'Usage guide documentation' {
    It 'exists at docs/usage-guide.md' {
        Test-Path -LiteralPath $docPath | Should -Be $true
    }

    It 'documents the STA launch command' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text.Contains('pwsh.exe -NoProfile -STA -File .\Sapwood.ps1') | Should -Be $true
    }

    It 'documents offline pwsh environment variables' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'POWERSHELL_UPDATECHECK=Off'
        $text | Should -Match 'POWERSHELL_TELEMETRY_OPTOUT=1'
    }

    It 'points operators to the signing procedure doc' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'docs/signing\.md'
    }

    It 'states the read-only policy' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)read-only'
        $text | Should -Match '(?i)never deletes'
    }

    It 'documents unelevated default and UNC usage' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)unelevated'
        $text | Should -Match 'UNC'
    }

    It 'documents cooperative cancellation caveats' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)cancell'
        $text | Should -Match '(?i)cooperative'
    }
}
