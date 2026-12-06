BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Get-SapwoodFunctionLongAccumulatorVariableNames {
        param(
            [Parameter(Mandatory)]
            [string] $FunctionName
        )

        $command = Get-Command -Name $FunctionName -CommandType Function -ErrorAction Stop
        $text = $command.ScriptBlock.ToString()
        $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

        foreach ($match in [regex]::Matches($text, '\[long\]\s+\$(\w+)')) {
            $null = $names.Add($match.Groups[1].Value)
        }

        return @($names)
    }

    function New-SapwoodSyntheticRollupModel {
        param(
            [Parameter(Mandatory)]
            [hashtable] $Tree,

            [Parameter(Mandatory)]
            [hashtable] $FileContributions
        )

        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $indexByName = @{ root = 0 }

        $pendingFolderNames = [System.Collections.Generic.List[string]]::new()
        foreach ($folderName in $Tree.Keys) {
            $null = $pendingFolderNames.Add([string]$folderName)
        }

        while ($pendingFolderNames.Count -gt 0) {
            [bool] $addedAny = $false

            for ($i = $pendingFolderNames.Count - 1; $i -ge 0; $i--) {
                $folderName = $pendingFolderNames[$i]
                $parentName = $Tree[$folderName]

                if ($parentName -ne 'root' -and -not $indexByName.ContainsKey($parentName)) {
                    continue
                }

                $parentIndex = if ($parentName -eq 'root') { 0 } else { $indexByName[$parentName] }
                $indexByName[$folderName] = AddFolder -Model $model -Name $folderName -ParentIndex $parentIndex
                $pendingFolderNames.RemoveAt($i)
                $addedAny = $true
            }

            if (-not $addedAny) {
                throw 'Synthetic rollup tree has a cycle or references a missing parent folder.'
            }
        }

        foreach ($entry in $FileContributions.GetEnumerator()) {
            $folderIndex = $indexByName[$entry.Key]
            foreach ($file in $entry.Value) {
                Add-SapwoodFolderOwnFileAggregate -Model $model -FolderIndex $folderIndex `
                    -LogicalBytes $file.LogicalBytes -Flags $file.Flags
            }
        }

        return [pscustomobject]@{
            Model       = $model
            IndexByName = $indexByName
        }
    }
}

Describe 'Invoke-SapwoodCloseFolderRollup' {
    It 'propagates subtree totals through a three-level hierarchy' {
        $built = New-SapwoodSyntheticRollupModel -Tree @{
            alpha = 'root'
            beta  = 'alpha'
            gamma = 'root'
        } -FileContributions @{
            alpha = @(
                @{ LogicalBytes = 100L; Flags = 0x00 }
            )
            beta = @(
                @{ LogicalBytes = 50L; Flags = 0x01 }
            )
            gamma = @(
                @{ LogicalBytes = 25L; Flags = 0x02 }
            )
        }

        $model = $built.Model
        $idx = $built.IndexByName

        $model.FolderSubtreeLogicalBytes[$idx.alpha] | Should -Be 100L
        $model.FolderSubtreeFileCounts[$idx.alpha] | Should -Be 1
        $model.FolderSubtreeLogicalBytes[$idx.beta] | Should -Be 50L

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $idx.beta
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $idx.alpha
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $idx.gamma
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex 0

        $model.FolderSubtreeLogicalBytes[$idx.beta] | Should -Be 50L
        $model.FolderSubtreeFileCounts[$idx.beta] | Should -Be 1
        $model.FolderSubtreeFolderCounts[$idx.beta] | Should -Be 0

        $model.FolderSubtreeLogicalBytes[$idx.alpha] | Should -Be 150L
        $model.FolderSubtreeFileCounts[$idx.alpha] | Should -Be 2
        $model.FolderSubtreeFolderCounts[$idx.alpha] | Should -Be 1

        $model.FolderSubtreeLogicalBytes[$idx.gamma] | Should -Be 25L
        $model.FolderSubtreeFileCounts[$idx.gamma] | Should -Be 1

        $model.FolderSubtreeLogicalBytes[0] | Should -Be 175L
        $model.FolderSubtreeFileCounts[0] | Should -Be 3
        $model.FolderSubtreeFolderCounts[0] | Should -Be 3
        $model.FolderCompressedSparseCounts[0] | Should -Be 2
    }

    It 'keeps folder subtree counts excluding self on each node' {
        $built = New-SapwoodSyntheticRollupModel -Tree @{
            child = 'root'
        } -FileContributions @{
            child = @(
                @{ LogicalBytes = 10L; Flags = 0x00 }
            )
        }

        $model = $built.Model
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $built.IndexByName.child
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex 0

        $model.FolderSubtreeFolderCounts[$built.IndexByName.child] | Should -Be 0
        $model.FolderSubtreeFolderCounts[0] | Should -Be 1
    }

    It 'does not merge FolderStatusBytes into parent on rollup' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $child = AddFolder -Model $model -Name 'child' -ParentIndex 0
        $model.FolderStatusBytes[0] = [byte]0x01
        $model.FolderStatusBytes[$child] = [byte]0x02

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child

        $model.FolderStatusBytes[0] | Should -Be 0x01
        $model.FolderStatusBytes[$child] | Should -Be 0x02
    }
}

Describe 'rollup [long] accumulator typing' {
    It 'declares [long] accumulator variables in rollup helpers' {
        $rollupNames = Get-SapwoodFunctionLongAccumulatorVariableNames -FunctionName 'Invoke-SapwoodCloseFolderRollup'
        $rollupNames.Count | Should -BeGreaterThan 2
        ($rollupNames -contains 'ownLogicalBytes') | Should -Be $true
        ($rollupNames -contains 'finalSubtreeLogicalBytes') | Should -Be $true

        $ownNames = Get-SapwoodFunctionLongAccumulatorVariableNames -FunctionName 'Add-SapwoodFolderOwnFileAggregate'
        ($ownNames -contains 'updatedOwnLogical') | Should -Be $true
    }

    It 'preserves [long] when rolling up values above 32-bit range' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\scan-root'
        $child = AddFolder -Model $model -Name 'data' -ParentIndex 0
        $half = [long]2147483648

        Add-SapwoodFolderOwnFileAggregate -Model $model -FolderIndex $child `
            -LogicalBytes $half -Flags 0x00
        Add-SapwoodFolderOwnFileAggregate -Model $model -FolderIndex $child `
            -LogicalBytes $half -Flags 0x00

        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex $child
        Invoke-SapwoodCloseFolderRollup -Model $model -FolderIndex 0

        $model.FolderSubtreeLogicalBytes[0].GetType().FullName | Should -Be 'System.Int64'
        $model.FolderSubtreeLogicalBytes[0] | Should -Be 4294967296L
    }
}
