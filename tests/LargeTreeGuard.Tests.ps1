BeforeAll {
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')

    $generator = Join-Path $fixturesRoot 'Generate-LargeTree.ps1'
    $goldenManifest = Join-Path $fixturesRoot 'large-tree/expected-logical.json'
    $canonicalDir = Join-Path $fixturesRoot 'large-tree'
    $canonicalTree = Join-Path $canonicalDir 'tree'
    $scratchDir = Join-Path $fixturesRoot 'large-tree-guard-scratch'

    function Remove-SapwoodGuardScratch {
        if (Test-Path -LiteralPath $scratchDir) {
            Remove-Item -LiteralPath $scratchDir -Recurse -Force
        }
    }
}

Describe 'Generate-LargeTree.ps1 committed-manifest guard' {
    BeforeAll {
        Remove-SapwoodGuardScratch
    }

    AfterAll {
        Remove-SapwoodGuardScratch
    }

    It 'refuses a non-default FileCount against the canonical directory' {
        { & $generator -OutputDirectory $canonicalDir -FileCount 40 -FilesPerDirectory 20 } |
            Should -Throw '*committed golden manifest*'
    }

    It 'refuses a non-default FilesPerDirectory against the canonical directory' {
        { & $generator -FileCount 40 -FilesPerDirectory 20 } |
            Should -Throw '*committed golden manifest*'
    }

    It 'refuses the same parameters when the canonical directory is given explicitly' {
        { & $generator -OutputDirectory (Join-Path $fixturesRoot 'large-tree/') -FileCount 40 } |
            Should -Throw '*committed golden manifest*'
    }

    It 'leaves the committed manifest bytes untouched after a refused run' {
        Test-Path -LiteralPath $goldenManifest | Should -Be $true
        $before = (Get-FileHash -LiteralPath $goldenManifest -Algorithm SHA256).Hash

        try {
            & $generator -FileCount 40
        }
        catch {
            $null = $_
        }

        (Get-FileHash -LiteralPath $goldenManifest -Algorithm SHA256).Hash | Should -Be $before
    }

    It 'changes nothing on disk when the guard refuses' {
        # The guard runs before the destructive Remove-Item and New-Item work, so
        # whether or not a locally generated tree already exists, it is unchanged.
        $treeExistedBefore = Test-Path -LiteralPath $canonicalTree

        try {
            & $generator -FileCount 40
        }
        catch {
            $null = $_
        }

        (Test-Path -LiteralPath $canonicalTree) | Should -Be $treeExistedBefore
    }

    It 'still allows non-default parameters for a scratch output directory' {
        $info = & $generator -OutputDirectory $scratchDir -FileCount 40 -FilesPerDirectory 20

        $info.FileCount | Should -Be 40
        Test-Path -LiteralPath $info.TreeRoot -PathType Container | Should -Be $true
        Test-Path -LiteralPath $info.ManifestPath | Should -Be $true

        $manifest = Get-Content -LiteralPath $info.ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        [int]$manifest.fileCount | Should -Be 40
        [long]$manifest.logicalTotal | Should -Be (Get-SapwoodFixtureLogicalTotalForCount -FileCount 40)
    }

    It 'exposes -Force as the deliberate override' {
        (Get-Content -LiteralPath $generator -Raw) | Should -Match '\[switch\]\s*\$Force'
    }

    It 'keeps the committed defaults documented in the guard' {
        $text = Get-Content -LiteralPath $generator -Raw
        $text | Should -Match '\$committedFileCount\s*=\s*100000'
        $text | Should -Match '\$committedFilesPerDirectory\s*=\s*500'
    }
}
