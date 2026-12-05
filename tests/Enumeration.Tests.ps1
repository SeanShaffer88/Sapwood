BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    $setupScript = Join-Path $PSScriptRoot 'fixtures/enumeration/Setup-EnumerationFixtures.ps1'
    $fixtureInfo = & $setupScript
}

Describe 'Enumerate-DirectoryStack fixture tree' {
    It 'returns hidden, system, and normal entry names' {
        $collected = @(
            Enumerate-DirectoryStack -Root $fixtureInfo.TreeRoot | ForEach-Object { $_.Name }
        )

        foreach ($expectedName in $fixtureInfo.ExpectedNames) {
            ($collected -contains $expectedName) | Should -Be $true
        }

        ($collected -contains 'secret.txt') | Should -Be $false
    }

    It 'reads metadata fields from each enumerated entry without cmdlet per file' {
        $sample = Enumerate-DirectoryStack -Root $fixtureInfo.TreeRoot | Select-Object -First 1

        $sample.Name | Should -Not -BeNullOrEmpty
        $sample.Attributes | Should -Not -Be $null
        $sample.LastWriteTimeUtc | Should -BeOfType [datetime]
        $sample.Entry | Should -Not -Be $null
    }
}

Describe 'Enumerate-DirectoryStack inaccessible directory' {
    It 'invokes the error handler and does not treat a denied folder as empty' {
        $handlerPaths = [System.Collections.Generic.List[string]]::new()
        $handlerErrors = [System.Collections.Generic.List[System.Management.Automation.ErrorRecord]]::new()
        $errorHandler = {
            param([string] $Path, [System.Management.Automation.ErrorRecord] $ErrorRecord)
            $null = $handlerPaths.Add($Path)
            $null = $handlerErrors.Add($ErrorRecord)
        }

        $collected = [System.Collections.Generic.List[string]]::new()
        Enumerate-DirectoryStack -Root $fixtureInfo.TreeRoot -ErrorHandler $errorHandler | ForEach-Object {
            $null = $collected.Add($_.Name)
        }

        $handlerPaths.Count | Should -BeGreaterThan 0
        (@($handlerPaths) -contains $fixtureInfo.DeniedDir) | Should -Be $true
        (@($collected) -contains 'secret.txt') | Should -Be $false
        ((@($collected) | Where-Object { $_ -eq 'denied' }).Count -le 1) | Should -Be $true
    }
}
