BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')
}

Describe 'Sapwood scan states' {
    It 'defines eight unique byte values' {
        $values = Get-SapwoodScanStateValues
        $values.Count | Should -Be 8
        ($values | Select-Object -Unique).Count | Should -Be 8
        foreach ($value in $values) {
            $value.GetType().FullName | Should -Be 'System.Byte'
        }
    }
}

Describe 'Sapwood issue categories' {
    It 'defines eight unique byte values' {
        $values = Get-SapwoodIssueCategoryValues
        $values.Count | Should -Be 8
        ($values | Select-Object -Unique).Count | Should -Be 8
        foreach ($value in $values) {
            $value.GetType().FullName | Should -Be 'System.Byte'
        }
    }
}

Describe 'Sapwood file flags' {
    It 'uses distinct combinable flag bits' {
        $script:SapwoodFileFlag_Compressed | Should -Be 0x01
        $script:SapwoodFileFlag_Sparse | Should -Be 0x02
        $script:SapwoodFileFlag_NonLinkReparse | Should -Be 0x04
        ($script:SapwoodFileFlag_Compressed -bor $script:SapwoodFileFlag_Sparse) | Should -Be 0x03
    }
}

Describe 'Sapwood queue and timing defaults' {
    It 'keeps drain interval within 150-250 ms' {
        $script:SapwoodQueueDrainIntervalMinMs | Should -Be 150
        $script:SapwoodQueueDrainIntervalMaxMs | Should -Be 250
        (150..250 -contains $script:SapwoodQueueDrainIntervalDefaultMs) | Should -Be $true
    }

    It 'caps cancellation check interval at 256' {
        $script:SapwoodCancellationCheckIntervalMax | Should -Be 256
        $script:SapwoodCancellationCheckIntervalDefault | Should -BeLessThan 257
    }

    It 'sets top-files cap to 1000' {
        $script:SapwoodTopFilesCap | Should -Be 1000
    }
}

Describe 'Format-SapwoodBinarySize' {
    It 'labels KiB for 1024 bytes' {
        Format-SapwoodBinarySize -ByteCount 1024 | Should -Match 'KiB'
    }

    It 'labels MiB for 1048576 bytes' {
        Format-SapwoodBinarySize -ByteCount 1048576 | Should -Match 'MiB'
    }

    It 'labels bytes below one KiB' {
        Format-SapwoodBinarySize -ByteCount 512 | Should -Be '512 B'
    }
}
