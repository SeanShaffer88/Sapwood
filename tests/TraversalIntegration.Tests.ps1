BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    $setupScript = Join-Path $PSScriptRoot 'fixtures/standard-tree/Setup-StandardTreeFixture.ps1'
    $fixtureInfo = & $setupScript

    function Get-SapwoodModelLogicalTotal {
        param($Model)

        [long] $sum = 0
        $fileCount = GetFileCount -Model $Model
        for ($i = 0; $i -lt $fileCount; $i++) {
            $sum += [long]$Model.FileLogicalBytes[$i]
        }

        return $sum
    }

    function Get-SapwoodModelOwnLogicalTotal {
        param($Model)

        [long] $sum = 0
        $folderCount = GetFolderCount -Model $Model
        for ($i = 0; $i -lt $folderCount; $i++) {
            $sum += [long]$Model.FolderOwnLogicalBytes[$i]
        }

        return $sum
    }
}

Describe 'Invoke-SapwoodScanTraversal standard tree' {
    It 'matches the manifest logical total and stores LastWriteTimeUtc ticks' {
        $manifest = Get-Content -LiteralPath $fixtureInfo.ManifestPath -Raw | ConvertFrom-Json
        $result = Invoke-SapwoodScanTraversal -RootPath $fixtureInfo.TreeRoot

        $result.ScanState | Should -Be $script:SapwoodScanState_Completed
        $result.Model.FolderSubtreeLogicalBytes[0] | Should -Be ([long]$manifest.logicalTotal)
        $result.Model.FolderSubtreeFileCounts[0] | Should -Be ([int]$manifest.fileCount)
        (Get-SapwoodModelLogicalTotal -Model $result.Model) | Should -Be ([long]$manifest.logicalTotal)

        $hidden = Get-Item -LiteralPath (Join-Path $fixtureInfo.TreeRoot 'hidden.txt') -Force
        $namesForIndex = [string[]]$result.Model.FileNames.ToArray()
        $hiddenIndex = [array]::IndexOf($namesForIndex, 'hidden.txt')
        $hiddenIndex | Should -BeGreaterThan -1
        $result.Model.FileUtcTicks[$hiddenIndex] | Should -Be $hidden.LastWriteTimeUtc.Ticks
        $names = [string[]]$result.Model.FileNames.ToArray()
        ($names -contains 'a.txt') | Should -Be $true
        ($names -contains 'c.txt') | Should -Be $true
    }
}

Describe 'Invoke-SapwoodScanTraversal cancellation' {
    It 'sets CancelledPartial and keeps totals consistent with the processed prefix' {
        $full = Invoke-SapwoodScanTraversal -RootPath $fixtureInfo.TreeRoot
        $cts = [System.Threading.CancellationTokenSource]::new()
        $cancelAfter = 1

        $partial = Invoke-SapwoodScanTraversal -RootPath $fixtureInfo.TreeRoot `
            -CancellationToken $cts.Token -CancellationCheckInterval 1 -OnEntryProcessed {
                param([int] $ProcessedCount)
                if ($ProcessedCount -ge $cancelAfter) {
                    $cts.Cancel()
                }
            }

        $partial.ScanState | Should -Be $script:SapwoodScanState_CancelledPartial
        $partial.EntriesProcessed | Should -BeGreaterThan 0
        $partial.EntriesProcessed | Should -BeLessThan $full.EntriesProcessed

        $recordedLogical = Get-SapwoodModelLogicalTotal -Model $partial.Model
        $recordedFiles = GetFileCount -Model $partial.Model
        $partial.Model.FolderSubtreeLogicalBytes[0] | Should -Be $recordedLogical
        $partial.Model.FolderSubtreeFileCounts[0] | Should -Be $recordedFiles
        (Get-SapwoodModelOwnLogicalTotal -Model $partial.Model) | Should -Be $recordedLogical
        $recordedLogical | Should -BeLessThan ([long]$full.Model.FolderSubtreeLogicalBytes[0])
        $recordedFiles | Should -BeLessThan (GetFileCount -Model $full.Model)
    }
}

Describe 'Invoke-SapwoodScanTraversal directory access errors' {
    It 'emits an enumeration issue and does not treat a failed directory open as an empty success' {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ('sapwood-traverse-' + [guid]::NewGuid().ToString('N'))
        $empty = Join-Path $root 'empty'
        $notADirectory = Join-Path $root 'not-a-directory.txt'
        $null = New-Item -ItemType Directory -Path $empty -Force
        [System.IO.File]::WriteAllBytes($notADirectory, [byte[]]@(1, 2, 3))
        try {
            $emptyResult = Invoke-SapwoodScanTraversal -RootPath $empty
            $failedResult = Invoke-SapwoodScanTraversal -RootPath $notADirectory

            $emptyResult.ScanState | Should -Be $script:SapwoodScanState_Completed
            (Get-SapwoodIssueTotalCount -Store $emptyResult.IssueStore) | Should -Be 0

            $failedResult.ScanState | Should -Be $script:SapwoodScanState_CompletedWithIssues
            $deniedCount = $failedResult.IssueStore.CategoryCounts[$script:SapwoodIssueCategory_AccessDenied]
            $enumFailedCount = $failedResult.IssueStore.CategoryCounts[$script:SapwoodIssueCategory_EnumerationFailed]
            ($deniedCount + $enumFailedCount) | Should -BeGreaterThan 0
            (GetFileCount -Model $failedResult.Model) | Should -Be 0
            $failedResult.Model.FolderSubtreeLogicalBytes[0] | Should -Be ([long]0)
            $failedResult.Model.FolderSubtreeFileCounts[0] | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
