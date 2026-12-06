BeforeAll {
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')

    function Invoke-SapwoodFixtureSetup {
        param(
            [Parameter(Mandatory)]
            [string] $SetupScriptPath
        )

        if (-not (Test-Path -LiteralPath $SetupScriptPath)) {
            throw "Missing setup script: $SetupScriptPath"
        }

        return & $SetupScriptPath
    }
}

Describe 'Fixture expected-logical manifests' {
    It 'standard-tree manifest sums match logicalTotal and on-disk .NET total' {
        $info = Invoke-SapwoodFixtureSetup -SetupScriptPath (
            Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        )
        Test-Path -LiteralPath $info.ManifestPath | Should -Be $true
        $verified = Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot
        $verified.LogicalTotal | Should -Be 397
        $verified.FileCount | Should -Be 4
    }

    It 'hidden-system manifest sums match logicalTotal and on-disk .NET total' {
        $info = Invoke-SapwoodFixtureSetup -SetupScriptPath (
            Join-Path $fixturesRoot 'hidden-system/Setup-HiddenSystemFixture.ps1'
        )
        Test-Path -LiteralPath $info.ManifestPath | Should -Be $true
        $verified = Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot
        $verified.LogicalTotal | Should -Be 118
        $verified.FileCount | Should -Be 4
    }

    It 'reparse-cases manifest sums match logicalTotal and on-disk .NET total' {
        $info = Invoke-SapwoodFixtureSetup -SetupScriptPath (
            Join-Path $fixturesRoot 'reparse-cases/Setup-ReparseCasesFixture.ps1'
        )
        Test-Path -LiteralPath $info.ManifestPath | Should -Be $true
        $verified = Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot
        $verified.LogicalTotal | Should -Be 205
        $verified.FileCount | Should -Be 3
    }
}

Describe 'Generate-LargeTree.ps1' {
    It 'writes a manifest whose file sum and .NET tree total match logicalTotal' {
        $generator = Join-Path $fixturesRoot 'Generate-LargeTree.ps1'
        $outputDir = Join-Path $fixturesRoot 'large-tree-ci-scratch'
        if (Test-Path -LiteralPath $outputDir) {
            Remove-Item -LiteralPath $outputDir -Recurse -Force
        }

        $fileCount = 2500
        $info = & $generator -OutputDirectory $outputDir -FileCount $fileCount -FilesPerDirectory 500
        Test-Path -LiteralPath $info.ManifestPath | Should -Be $true
        Test-Path -LiteralPath $info.TreeRoot -PathType Container | Should -Be $true

        $verified = Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot
        $verified.FileCount | Should -Be $fileCount
        $verified.LogicalTotal | Should -Be (Get-SapwoodFixtureLogicalTotalForCount -FileCount $fileCount)

        Remove-Item -LiteralPath $outputDir -Recurse -Force
    }

    It 'precomputed 100k manifest logicalTotal matches the generator formula' {
        $precomputedPath = Join-Path $fixturesRoot 'large-tree/expected-logical.json'
        Test-Path -LiteralPath $precomputedPath | Should -Be $true
        $manifest = Get-Content -LiteralPath $precomputedPath -Raw -Encoding UTF8 | ConvertFrom-Json
        [int]$manifest.fileCount | Should -Be 100000
        [long]$manifest.logicalTotal | Should -Be (Get-SapwoodFixtureLogicalTotalForCount -FileCount 100000)
    }
}
