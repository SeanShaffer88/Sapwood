BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    $setupScript = Join-Path $PSScriptRoot 'fixtures/reparse-policy/Setup-ReparsePolicyFixtures.ps1'
    $fixtureInfo = & $setupScript

    function New-SapwoodMockFileSystemEntry {
        param(
            [string] $Name = 'mock-entry',
            [bool] $IsDirectory = $false,
            [IO.FileAttributes] $Attributes = [IO.FileAttributes]::Normal,
            [long] $Length = 0L,
            [scriptblock] $LinkTargetScript = $null
        )

        $entry = [pscustomobject]@{
            Name          = $Name
            PSIsContainer = $IsDirectory
            Attributes    = $Attributes
            Length        = $Length
            FullName      = "C:\mock\$Name"
        }

        if ($null -ne $LinkTargetScript) {
            $null = $entry | Add-Member -MemberType ScriptMethod -Name LinkTarget -Value $LinkTargetScript
        }
        elseif ($Attributes -band [IO.FileAttributes]::ReparsePoint) {
            $null = $entry | Add-Member -MemberType ScriptMethod -Name LinkTarget -Value { return $null }
        }

        return $entry
    }
}

Describe 'Process-ReparseMetadata normal entries' {
    It 'counts logical length for a normal file and sets compressed/sparse flags' {
        $attrs = [IO.FileAttributes]::Archive -bor `
            [IO.FileAttributes]::Compressed -bor `
            [IO.FileAttributes]::SparseFile
        $entry = New-SapwoodMockFileSystemEntry -Name 'data.bin' -Length 4096 -Attributes $attrs

        $result = Process-ReparseMetadata -Entry $entry

        $result.SkipEntry | Should -Be $false
        $result.ShouldTraverse | Should -Be $false
        $result.LogicalLength | Should -Be 4096
        $expectedFlags = $script:SapwoodFileFlag_Compressed -bor $script:SapwoodFileFlag_Sparse
        $result.RecordFlags | Should -Be $expectedFlags
    }

    It 'traverses a normal directory without counting length' {
        $entry = New-SapwoodMockFileSystemEntry -Name 'folder' -IsDirectory $true `
            -Attributes ([IO.FileAttributes]::Directory)

        $result = Process-ReparseMetadata -Entry $entry

        $result.SkipEntry | Should -Be $false
        $result.ShouldTraverse | Should -Be $true
        $result.LogicalLength | Should -Be 0
        $result.RecordFlags | Should -Be 0
    }

    It 'reads a normal file fixture from disk' {
        $entry = [System.IO.FileInfo]::new($fixtureInfo.NormalFile)
        $result = Process-ReparseMetadata -Entry $entry

        $result.SkipEntry | Should -Be $false
        $result.ShouldTraverse | Should -Be $false
        $result.LogicalLength | Should -BeGreaterThan 0
    }
}

Describe 'Process-ReparseMetadata link reparse fixtures' {
    It 'skips a junction directory and records ReparseSkipped' {
        $store = New-SapwoodIssueStore
        $entry = [System.IO.DirectoryInfo]::new($fixtureInfo.JunctionRoot)
        $testOverride = @{}
        if ([string]::IsNullOrEmpty($entry.LinkTarget)) {
            $testOverride['LinkTarget'] = $fixtureInfo.ValidRoot
        }

        $result = Process-ReparseMetadata -Entry $entry -IssueStore $store `
            -EntryPath $fixtureInfo.JunctionRoot -TestOverride $testOverride

        $result.SkipEntry | Should -Be $true
        $result.ShouldTraverse | Should -Be $false
        $result.LogicalLength | Should -Be 0
        $store.CategoryCounts[$script:SapwoodIssueCategory_ReparseSkipped] | Should -Be 1
        $store.CategoryCounts[$script:SapwoodIssueCategory_MetadataFailed] | Should -Be 0
    }

    It 'skips a symlink file when the fixture was created' -Skip:(-not $fixtureInfo.SymlinkFileCreated) {
        $store = New-SapwoodIssueStore
        $entry = [System.IO.FileInfo]::new($fixtureInfo.SymlinkFile)

        $result = Process-ReparseMetadata -Entry $entry -IssueStore $store `
            -EntryPath $fixtureInfo.SymlinkFile

        $result.SkipEntry | Should -Be $true
        $result.LogicalLength | Should -Be 0
        $store.CategoryCounts[$script:SapwoodIssueCategory_ReparseSkipped] | Should -Be 1
    }
}

Describe 'Process-ReparseMetadata non-link reparse' {
    It 'counts length, sets NonLinkReparse, and traverses a directory' {
        $attrs = [IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint
        $entry = New-SapwoodMockFileSystemEntry -Name 'dedup-dir' -IsDirectory $true `
            -Attributes $attrs -Length 0L

        $result = Process-ReparseMetadata -Entry $entry -TestOverride @{ LinkTarget = $null }

        $result.SkipEntry | Should -Be $false
        $result.ShouldTraverse | Should -Be $true
        $result.RecordFlags | Should -Be $script:SapwoodFileFlag_NonLinkReparse
    }

    It 'counts length and flags a non-link reparse file' {
        $attrs = [IO.FileAttributes]::Archive -bor [IO.FileAttributes]::ReparsePoint
        $entry = New-SapwoodMockFileSystemEntry -Name 'cloud.txt' -Length 8192 -Attributes $attrs

        $result = Process-ReparseMetadata -Entry $entry -TestOverride @{ LinkTarget = $null }

        $result.SkipEntry | Should -Be $false
        $result.ShouldTraverse | Should -Be $false
        $result.LogicalLength | Should -Be 8192
        ($result.RecordFlags -band $script:SapwoodFileFlag_NonLinkReparse) | Should -Be $script:SapwoodFileFlag_NonLinkReparse
    }
}

Describe 'Process-ReparseMetadata metadata failures' {
    It 'skips and increments MetadataFailed when LinkTarget throws' {
        $store = New-SapwoodIssueStore
        $attrs = [IO.FileAttributes]::ReparsePoint
        $entry = New-SapwoodMockFileSystemEntry -Name 'bad-link' -Attributes $attrs `
            -LinkTargetScript { throw (New-Object System.IO.IOException 'access denied') }

        $result = Process-ReparseMetadata -Entry $entry -IssueStore $store -EntryPath 'C:\bad-link'

        $result.SkipEntry | Should -Be $true
        $result.ShouldTraverse | Should -Be $false
        $store.CategoryCounts[$script:SapwoodIssueCategory_MetadataFailed] | Should -Be 1
        $store.CategoryCounts[$script:SapwoodIssueCategory_ReparseSkipped] | Should -Be 0
    }

    It 'honors TestOverride LinkTarget Throw without calling the entry' {
        $store = New-SapwoodIssueStore
        $attrs = [IO.FileAttributes]::ReparsePoint
        $entry = New-SapwoodMockFileSystemEntry -Name 'override' -Attributes $attrs

        $result = Process-ReparseMetadata -Entry $entry -IssueStore $store `
            -TestOverride @{ LinkTarget = 'Throw' }

        $result.SkipEntry | Should -Be $true
        $store.CategoryCounts[$script:SapwoodIssueCategory_MetadataFailed] | Should -Be 1
    }
}
