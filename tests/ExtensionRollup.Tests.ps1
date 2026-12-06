BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot

    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-SapwoodExtensionRollupTestState {
        $state = @{}
        Initialize-SapwoodWorkerExtensionRollup -WorkerState $state
        return $state
    }
}

Describe 'Get-SapwoodFileExtensionKey' {
    It 'maps report.log and REPORT.LOG to log' {
        Get-SapwoodFileExtensionKey -FileName 'report.log' | Should -Be 'log'
        Get-SapwoodFileExtensionKey -FileName 'REPORT.LOG' | Should -Be 'log'
    }

    It 'maps .gitignore and README to (none)' {
        Get-SapwoodFileExtensionKey -FileName '.gitignore' | Should -Be $script:SapwoodExtensionKey_None
        Get-SapwoodFileExtensionKey -FileName 'README' | Should -Be $script:SapwoodExtensionKey_None
    }
}

Describe 'Add-SapwoodExtensionRollupFile' {
    It 'keeps the first 512 distinct keys exact and routes the 513th to (other) with truncated set' {
        $state = New-SapwoodExtensionRollupTestState
        $bytes = $state.ExtensionRollupBytes
        $counts = $state.ExtensionRollupCounts

        for ([int] $i = 0; $i -lt 512; $i++) {
            [string] $name = ('file-{0:D3}.ext{1}' -f $i, $i)
            Add-SapwoodExtensionRollupFile -WorkerState $state -FileName $name -LogicalBytes ([long]($i + 1))
        }

        $bytes.Count | Should -Be 512
        $state.ExtensionRollupTruncated | Should -Be $false
        for ([int] $i = 0; $i -lt 512; $i++) {
            [string] $key = ('ext{0}' -f $i)
            [long]$bytes[$key] | Should -Be ([long]($i + 1))
            [int]$counts[$key] | Should -Be 1
        }

        Add-SapwoodExtensionRollupFile -WorkerState $state -FileName 'overflow.ext512' -LogicalBytes 999L
        $state.ExtensionRollupTruncated | Should -Be $true
        [long]$bytes['ext512'] | Should -Be 0L
        [long]$bytes[$script:SapwoodExtensionKey_Other] | Should -Be 999L
        [int]$counts[$script:SapwoodExtensionKey_Other] | Should -Be 1
        $bytes.Count | Should -Be 513

        Add-SapwoodExtensionRollupFile -WorkerState $state -FileName 'file-000.ext0' -LogicalBytes 50L
        [long]$bytes['ext0'] | Should -Be ([long](0 + 1 + 50))
        [int]$counts['ext0'] | Should -Be 2
    }
}
