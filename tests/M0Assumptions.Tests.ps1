BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $docPath = Join-Path $repoRoot 'docs/m0-assumptions.md'
}

Describe 'M0 environment assumptions documentation' {
    It 'exists at docs/m0-assumptions.md' {
        Test-Path -LiteralPath $docPath | Should -Be $true
    }

    It 'references the allocation feasibility document' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'allocation-feasibility\.md'
    }

    It 'records minimum PowerShell 7.4' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '7\.4'
    }

    It 'points to the signing procedure' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'signing\.md'
    }

    It 'states Desktop Experience or interactive desktop assumption' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)Desktop Experience'
    }

    It 'names primary server and secondary Win10/11 test tiers' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)primary'
        $text | Should -Match '(?i)secondary'
        $text | Should -Match 'Windows 10'
        $text | Should -Match 'Windows 11'
    }

    It 'includes ARM64 untested disclaimer' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)ARM64'
        $text | Should -Match '(?i)untested'
    }

    It 'records dedup and DFS assumptions' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)Deduplication'
        $text | Should -Match 'DFS'
    }
}
