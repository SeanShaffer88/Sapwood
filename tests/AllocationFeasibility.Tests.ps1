BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $docPath = Join-Path $repoRoot 'docs/allocation-feasibility.md'
}

Describe 'Allocation feasibility documentation (M0 gate)' {
    It 'exists at docs/allocation-feasibility.md' {
        Test-Path -LiteralPath $docPath | Should -Be $true
    }

    It 'contains required section headings' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'Approved APIs'
        $text | Should -Match 'Rejected approaches'
        $text | Should -Match 'Ship decision'
    }

    It 'records Unavailable or Supported in the ship decision' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?m)(?i)(Unavailable|Supported)'
    }
}

Describe 'Sapwood allocation capability constant' {
    BeforeAll {
        . (Join-Path $repoRoot 'Sapwood.ps1')
    }

    It 'is false when spike outcome is Unavailable' {
        $script:SapwoodAllocationCapability | Should -Be $false
    }
}
