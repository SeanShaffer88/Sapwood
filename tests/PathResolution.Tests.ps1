BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')
}

Describe 'Resolve-SapwoodPathToFolderIndex' {
    It 'resolves the scan root path to folder index 0' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $null = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $resolved = Resolve-SapwoodPathToFolderIndex -ModelLists $result.Model -AbsolutePath $scanRoot

        $resolved.Success | Should -Be $true
        $resolved.FolderIndex | Should -Be 0
        $resolved.FileIndex | Should -Be -1
    }

    It 'resolves a nested file path to its parent folder index and file index' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $null = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $nestedFilePath = Join-Path $scanRoot 'sub\nested\c.txt'
        $expectedFileIndex = -1
        for ($fileIndex = 0; $fileIndex -lt $result.Model.FileNames.Count; $fileIndex++) {
            if ([string]$result.Model.FileNames[$fileIndex] -eq 'c.txt') {
                $expectedFileIndex = $fileIndex
                break
            }
        }

        $expectedFileIndex | Should -BeGreaterThan -1
        $expectedFolderIndex = [int]$result.Model.FileParentFolderIndices[$expectedFileIndex]

        $resolved = Resolve-SapwoodPathToFolderIndex -ModelLists $result.Model -AbsolutePath $nestedFilePath

        $resolved.Success | Should -Be $true
        $resolved.FolderIndex | Should -Be $expectedFolderIndex
        $resolved.FileIndex | Should -Be $expectedFileIndex
        Get-FilePath -Model $result.Model -FileIndex $resolved.FileIndex | Should -Be $nestedFilePath
    }

    It 'fails when the absolute path is outside the scanned tree' {
        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $null = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Join-Path $fixturesRoot 'standard-tree')

        $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
        $outsidePath = Join-Path (Split-Path -Parent $scanRoot) 'not-in-scan-tree.txt'

        $resolved = Resolve-SapwoodPathToFolderIndex -ModelLists $result.Model -AbsolutePath $outsidePath

        $resolved.Success | Should -Be $false
    }

    It 'resolves an access-denied folder path that is in the model' {
        $setupScript = Join-Path $fixturesRoot 'enumeration/Setup-EnumerationFixtures.ps1'
        $fixtureInfo = & $setupScript

        $result = Invoke-SapwoodHeadlessScan -RootPath $fixtureInfo.TreeRoot
        [int] $deniedFolderIndex = -1
        for ($folderIndex = 0; $folderIndex -lt $result.Model.FolderNames.Count; $folderIndex++) {
            if ([string]$result.Model.FolderNames[$folderIndex] -eq 'denied') {
                $deniedFolderIndex = $folderIndex
                break
            }
        }

        $deniedFolderIndex | Should -BeGreaterThan -1

        $resolved = Resolve-SapwoodPathToFolderIndex `
            -ModelLists $result.Model `
            -AbsolutePath $fixtureInfo.DeniedDir

        $resolved.Success | Should -Be $true
        $resolved.FolderIndex | Should -Be $deniedFolderIndex
        $resolved.FileIndex | Should -Be -1
    }

    It 'fails for a file inside an access-denied folder that was never ingested' {
        $setupScript = Join-Path $fixturesRoot 'enumeration/Setup-EnumerationFixtures.ps1'
        $fixtureInfo = & $setupScript

        $result = Invoke-SapwoodHeadlessScan -RootPath $fixtureInfo.TreeRoot
        $secretPath = Join-Path $fixtureInfo.DeniedDir 'secret.txt'

        $resolved = Resolve-SapwoodPathToFolderIndex -ModelLists $result.Model -AbsolutePath $secretPath

        $resolved.Success | Should -Be $false
    }
}
