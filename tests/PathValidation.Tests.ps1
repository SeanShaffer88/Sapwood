BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    $setupScript = Join-Path $PSScriptRoot 'fixtures/path-validation/Setup-PathValidationFixtures.ps1'
    $fixtureInfo = & $setupScript
}

Describe 'Test-SapwoodUncPath' {
    It 'returns true for server\share UNC paths' {
        Test-SapwoodUncPath -Path '\\server\share' | Should -Be $true
        Test-SapwoodUncPath -Path '\\server\share\folder' | Should -Be $true
    }

    It 'returns true for extended UNC paths' {
        Test-SapwoodUncPath -Path '\\?\UNC\server\share\data' | Should -Be $true
    }

    It 'returns false for incomplete or local paths' {
        Test-SapwoodUncPath -Path '\\serveronly' | Should -Be $false
        Test-SapwoodUncPath -Path 'C:\Windows' | Should -Be $false
        Test-SapwoodUncPath -Path '' | Should -Be $false
    }
}

Describe 'ConvertTo-SapwoodAbsoluteScanRootPath' {
    It 'normalizes a valid local absolute path' {
        $result = ConvertTo-SapwoodAbsoluteScanRootPath -RootPath $fixtureInfo.ValidRoot
        $result.Success | Should -Be $true
        $result.Path | Should -Be ([System.IO.Path]::GetFullPath($fixtureInfo.ValidRoot))
    }

    It 'rejects relative paths' {
        $result = ConvertTo-SapwoodAbsoluteScanRootPath -RootPath 'relative\folder'
        $result.Success | Should -Be $false
        $result.Message | Should -Match 'absolute'
    }

    It 'rejects device paths as PathUnsupported' {
        $result = ConvertTo-SapwoodAbsoluteScanRootPath -RootPath '\\.\C:\'
        $result.Success | Should -Be $false
        $result.IssueCategory | Should -Be $script:SapwoodIssueCategory_PathUnsupported
    }
}

Describe 'Invoke-SapwoodValidateScanRoot local fixtures' {
    It 'accepts an existing local directory' {
        $result = Invoke-SapwoodValidateScanRoot -RootPath $fixtureInfo.ValidRoot
        $result.IsValid | Should -Be $true
        $result.ScanState | Should -Be $script:SapwoodScanState_Idle
        $result.IsUnc | Should -Be $false
        $result.NormalizedPath | Should -Be ([System.IO.Path]::GetFullPath($fixtureInfo.ValidRoot))
    }

    It 'fails when the path does not exist' {
        $missing = Join-Path $fixtureInfo.ValidRoot 'missing-subfolder-12345'
        $result = Invoke-SapwoodValidateScanRoot -RootPath $missing
        $result.IsValid | Should -Be $false
        $result.ScanState | Should -Be $script:SapwoodScanState_FailedBeforeStart
        $result.Message | Should -Match 'not found|not accessible'
    }

    It 'rejects a junction root without following it' {
        $result = Invoke-SapwoodValidateScanRoot -RootPath $fixtureInfo.JunctionRoot
        $result.IsValid | Should -Be $false
        $result.ScanState | Should -Be $script:SapwoodScanState_FailedBeforeStart
        $result.IssueCategory | Should -Be $script:SapwoodIssueCategory_ReparseSkipped
        $result.Message | Should -Match 'link reparse|junction|symbolic link'
    }

    It 'rejects a directory symlink root when the fixture was created' -Skip:(-not $fixtureInfo.SymlinkCreated) {
        $result = Invoke-SapwoodValidateScanRoot -RootPath $fixtureInfo.SymlinkRoot
        $result.IsValid | Should -Be $false
        $result.ScanState | Should -Be $script:SapwoodScanState_FailedBeforeStart
        $result.Message | Should -Match 'link reparse|junction|symbolic link'
    }
}

Describe 'Invoke-SapwoodValidateScanRoot UNC' {
    It 'accepts well-formed UNC with test override (no network probe)' {
        $mockDir = [pscustomobject]@{
            PSIsContainer = $true
            Attributes    = [IO.FileAttributes]::Directory
            LinkTarget    = $null
        }

        $result = Invoke-SapwoodValidateScanRoot `
            -RootPath '\\fileserver\share\scans' `
            -TestOverride @{ DirectoryInfo = $mockDir }

        $result.IsValid | Should -Be $true
        $result.IsUnc | Should -Be $true
        $result.NormalizedPath | Should -Be '\\fileserver\share\scans'
    }

    # This test needs a value in both Pester 5 phases. -Skip: is evaluated during
    # Discovery, so the reachability probe has to stay at block level with the path
    # written out; the It body runs later, where only BeforeAll has executed.
    $uncReachable = Test-Path -LiteralPath '\\localhost\C$\Windows'

    BeforeAll {
        $uncLocalAdmin = '\\localhost\C$\Windows'
    }

    It 'accepts a reachable localhost admin UNC when available' -Skip:(-not $uncReachable) {
        $result = Invoke-SapwoodValidateScanRoot -RootPath $uncLocalAdmin
        $result.IsValid | Should -Be $true
        $result.IsUnc | Should -Be $true
    }

    # Live \\localhost\C$\ checks are optional on CI (see -Skip on the test above).
}
