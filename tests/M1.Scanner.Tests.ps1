BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')

    function Get-SapwoodFixturePackagePath {
        param(
            [Parameter(Mandatory)]
            [string] $PackageName
        )

        return (Join-Path $fixturesRoot $PackageName)
    }

    function Initialize-SapwoodM1FixturePackage {
        param(
            [Parameter(Mandatory)]
            [string] $PackageName,

            [Parameter(Mandatory)]
            [string] $SetupScriptName
        )

        $setupScript = Join-Path (Get-SapwoodFixturePackagePath -PackageName $PackageName) $SetupScriptName
        if (-not (Test-Path -LiteralPath $setupScript)) {
            throw "Missing setup script: $setupScript"
        }

        return & $setupScript
    }

    function Get-SapwoodExpectedLogicalManifestFromPackage {
        param(
            [Parameter(Mandatory)]
            [string] $PackageName
        )

        $manifestPath = Join-Path (Get-SapwoodFixturePackagePath -PackageName $PackageName) 'expected-logical.json'
        if (-not (Test-Path -LiteralPath $manifestPath)) {
            throw "Missing manifest: $manifestPath"
        }

        return Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
    }

    function Assert-SapwoodHeadlessScanMatchesManifest {
        param(
            [Parameter(Mandatory)]
            $Manifest,

            [Parameter(Mandatory)]
            $ScanResult,

            [Parameter()]
            [byte] $ExpectedScanState = $script:SapwoodScanState_Completed
        )

        $ScanResult.ScanState | Should -Be $ExpectedScanState
        $ScanResult.Model | Should -Not -Be $null

        [long] $expectedLogical = [long]$Manifest.logicalTotal
        [int] $expectedFiles = [int]$Manifest.fileCount

        [long] $rootLogical = [long]$ScanResult.Model.FolderSubtreeLogicalBytes[$script:SapwoodCompactRootFolderIndex]
        [int] $rootFiles = [int]$ScanResult.Model.FolderSubtreeFileCounts[$script:SapwoodCompactRootFolderIndex]

        $rootLogical.GetType().FullName | Should -Be 'System.Int64'
        $rootLogical | Should -Be $expectedLogical
        $rootFiles | Should -Be $expectedFiles
        (GetFileCount -Model $ScanResult.Model) | Should -Be $expectedFiles

        $summary = New-SapwoodHeadlessScanResultSummary -ScanResult $ScanResult -ScanGuid ([guid]::NewGuid().ToString())
        [long]$summary.LogicalTotal | Should -Be $expectedLogical
        [int]$summary.FileCount | Should -Be $expectedFiles
    }
}

Describe 'Invoke-SapwoodHeadlessScan M1 fixture manifests' {
    It 'standard-tree totals match expected-logical.json via Resolve-SapwoodHeadlessRootPath' {
        $info = Initialize-SapwoodM1FixturePackage -PackageName 'standard-tree' `
            -SetupScriptName 'Setup-StandardTreeFixture.ps1'
        $manifest = Get-SapwoodExpectedLogicalManifestFromPackage -PackageName 'standard-tree'
        Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot | Out-Null

        $packagePath = Get-SapwoodFixturePackagePath -PackageName 'standard-tree'
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath $packagePath
        $scanRoot | Should -Be $info.TreeRoot

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        Assert-SapwoodHeadlessScanMatchesManifest -Manifest $manifest -ScanResult $result
    }

    It 'hidden-system includes hidden and system files in logical totals' {
        $info = Initialize-SapwoodM1FixturePackage -PackageName 'hidden-system' `
            -SetupScriptName 'Setup-HiddenSystemFixture.ps1'
        $manifest = Get-SapwoodExpectedLogicalManifestFromPackage -PackageName 'hidden-system'
        Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot | Out-Null

        $packagePath = Get-SapwoodFixturePackagePath -PackageName 'hidden-system'
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath $packagePath
        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot

        Assert-SapwoodHeadlessScanMatchesManifest -Manifest $manifest -ScanResult $result

        $fileNames = [string[]]$result.Model.FileNames.ToArray()
        ($fileNames -contains 'hidden.dat') | Should -Be $true
        ($fileNames -contains 'inside.sys') | Should -Be $true
        ($fileNames -contains 'leaf.bin') | Should -Be $true
    }

    It 'reparse-cases skip junction traversal and match counted manifest totals' {
        $info = Initialize-SapwoodM1FixturePackage -PackageName 'reparse-cases' `
            -SetupScriptName 'Setup-ReparseCasesFixture.ps1'
        $manifest = Get-SapwoodExpectedLogicalManifestFromPackage -PackageName 'reparse-cases'
        Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot | Out-Null

        $packagePath = Get-SapwoodFixturePackagePath -PackageName 'reparse-cases'
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath $packagePath
        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot

        Assert-SapwoodHeadlessScanMatchesManifest -Manifest $manifest -ScanResult $result `
            -ExpectedScanState $script:SapwoodScanState_CompletedWithIssues

        $fileNames = [string[]]$result.Model.FileNames.ToArray()
        ($fileNames -contains 'alpha.bin') | Should -Be $true
        ($fileNames -contains 'marker.txt') | Should -Be $false

        $reparseSkipped = $result.IssueStore.CategoryCounts[$script:SapwoodIssueCategory_ReparseSkipped]
        $reparseSkipped | Should -BeGreaterThan 0
    }
}

Describe 'Invoke-SapwoodHeadlessScan enumeration access policy' {
    It 'records access denied for a denied subdirectory and does not treat it as an empty success' {
        $setupScript = Join-Path $fixturesRoot 'enumeration/Setup-EnumerationFixtures.ps1'
        $fixtureInfo = & $setupScript

        $countedRelativePaths = @(
            'visible.txt'
            'hidden.dat'
            'sub\nested.txt'
        )
        [long] $expectedLogical = 0
        foreach ($relativePath in $countedRelativePaths) {
            $path = Join-Path $fixtureInfo.TreeRoot $relativePath
            $expectedLogical += [long](Get-Item -LiteralPath $path -Force).Length
        }

        $expectedLogical | Should -BeGreaterThan 0

        $result = Invoke-SapwoodHeadlessScan -RootPath $fixtureInfo.TreeRoot

        $result.ScanState | Should -Be $script:SapwoodScanState_CompletedWithIssues
        [long]$result.Model.FolderSubtreeLogicalBytes[0] | Should -Be $expectedLogical
        (GetFileCount -Model $result.Model) | Should -BeGreaterThan 0

        $deniedCount = $result.IssueStore.CategoryCounts[$script:SapwoodIssueCategory_AccessDenied]
        $enumFailedCount = $result.IssueStore.CategoryCounts[$script:SapwoodIssueCategory_EnumerationFailed]
        ($deniedCount + $enumFailedCount) | Should -BeGreaterThan 0
        (Get-SapwoodIssueTotalCount -Store $result.IssueStore) | Should -BeGreaterThan 0

        $fileNames = [string[]]$result.Model.FileNames.ToArray()
        ($fileNames -contains 'secret.txt') | Should -Be $false
        ($fileNames -contains 'visible.txt') | Should -Be $true
        ($fileNames -contains 'hidden.dat') | Should -Be $true
        ($fileNames -contains 'nested.txt') | Should -Be $true
    }
}

Describe 'Invoke-SapwoodHeadlessScan large generated tree' -Tag 'Slow' {
    It 'matches precomputed logicalTotal for a generated multi-thousand file tree' {
        $outputDir = Join-Path $fixturesRoot 'large-tree-m1-scratch'
        if (Test-Path -LiteralPath $outputDir) {
            Remove-Item -LiteralPath $outputDir -Recurse -Force
        }

        $generator = Join-Path $fixturesRoot 'Generate-LargeTree.ps1'
        $fileCount = 2500
        $info = & $generator -OutputDirectory $outputDir -FileCount $fileCount -FilesPerDirectory 500
        Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot | Out-Null

        $manifest = Get-Content -LiteralPath $info.ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath $outputDir
        $scanRoot | Should -Be $info.TreeRoot

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        Assert-SapwoodHeadlessScanMatchesManifest -Manifest $manifest -ScanResult $result

        Remove-Item -LiteralPath $outputDir -Recurse -Force
    }
}
