# Shared slice invariant assertions and interleaved fixture for headless acceptance tests.

function New-SapwoodInterleavedSliceFixture {
    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('sapwood-interleaved-' + [Guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $root -Force
    $midDir = Join-Path $root 'm-dir'
    $grandchildDir = Join-Path $midDir 'grandchild-dir'
    $null = New-Item -ItemType Directory -Path $grandchildDir -Force

    $aFile = Join-Path $root 'a-file'
    $zFile = Join-Path $root 'z-file'
    $childFile = Join-Path $midDir 'child-file'
    [System.IO.File]::WriteAllBytes($aFile, [byte[]]@(1))
    [System.IO.File]::WriteAllBytes($zFile, [byte[]]@(2))
    [System.IO.File]::WriteAllBytes($childFile, [byte[]]@(3))

    return [pscustomobject]@{
        RootPath       = $root
        ChildDirName   = 'm-dir'
        GrandchildName = 'grandchild-dir'
    }
}

function Remove-SapwoodInterleavedSliceFixture {
    param(
        [Parameter(Mandatory)]
        [string] $RootPath
    )

    if (Test-Path -LiteralPath $RootPath) {
        Remove-Item -LiteralPath $RootPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Assert-SapwoodReaderRangesMatchContiguousSlices {
    param(
        [Parameter(Mandatory)]
        $ScanModel
    )

    [int] $folderCount = $ScanModel.FolderNames.Count
    for ($folderIndex = 0; $folderIndex -lt $folderCount; $folderIndex++) {
        $ownRange = Get-SapwoodOwnFileRange -ModelLists $ScanModel -FolderIndex $folderIndex
        [int] $ownStart = $ownRange[0]
        [int] $ownLength = $ownRange[1]

        for ($fileIndex = $ownStart; $fileIndex -lt ($ownStart + $ownLength); $fileIndex++) {
            [int]$ScanModel.FileParentFolderIndices[$fileIndex] | Should -Be $folderIndex
        }

        for ($fileIndex = 0; $fileIndex -lt $ScanModel.FileNames.Count; $fileIndex++) {
            if ([int]$ScanModel.FileParentFolderIndices[$fileIndex] -eq $folderIndex) {
                ($fileIndex -ge $ownStart -and $fileIndex -lt ($ownStart + $ownLength)) | Should -Be $true
            }
        }

        [int] $ownCount = [int]$ScanModel.FolderOwnFileCounts[$folderIndex]
        if ($ownCount -gt 0) {
            $ownLength | Should -Be $ownCount
            [int]$ScanModel.FolderOwnFileStartIndices[$folderIndex] | Should -Be $ownStart
        }

        $childRange = Get-SapwoodChildFolderRange -ModelLists $ScanModel -FolderIndex $folderIndex
        [int] $childStart = $childRange[0]
        [int] $childLength = $childRange[1]

        for ($childIndex = $childStart; $childIndex -lt ($childStart + $childLength); $childIndex++) {
            [int]$ScanModel.FolderParentIndices[$childIndex] | Should -Be $folderIndex
        }

        for ($candidate = 0; $candidate -lt $folderCount; $candidate++) {
            if ([int]$ScanModel.FolderParentIndices[$candidate] -eq $folderIndex) {
                ($candidate -ge $childStart -and $candidate -lt ($childStart + $childLength)) | Should -Be $true
            }
        }

        [int] $childCount = [int]$ScanModel.FolderChildFolderCounts[$folderIndex]
        if ($childCount -gt 0) {
            $childLength | Should -Be $childCount
            [int]$ScanModel.FolderChildFolderStartIndices[$folderIndex] | Should -Be $childStart
        }
    }
}

function Get-SapwoodScriptFunctionText {
    param(
        [Parameter(Mandatory)]
        [string] $FunctionName,

        [Parameter(Mandatory)]
        [string] $ScriptText
    )

    $pattern = "(?ms)(?<body>function\s+$FunctionName\s*\{.*?\r?\n\})"
    if ($ScriptText -notmatch $pattern) {
        throw "Function $FunctionName not found in Sapwood.ps1"
    }

    return $Matches['body']
}

function New-SapwoodCancelMidDirectorySliceFixture {
    param(
        [int] $BigChildFileCount = 4000
    )

    $root = Join-Path ([System.IO.Path]::GetTempPath()) ('sapwood-cancel-mid-' + [Guid]::NewGuid().ToString('N'))
    # Enumeration pushes each child on a stack; the last sibling in directory order is traversed first.
    $bigDir = Join-Path $root 'a-big'
    $siblingDir = Join-Path $root 'z-sibling-done'
    $null = New-Item -ItemType Directory -Path $bigDir -Force
    $null = New-Item -ItemType Directory -Path $siblingDir -Force
    [System.IO.File]::WriteAllBytes((Join-Path $siblingDir 'done.dat'), [byte[]]@(4))

    for ($i = 0; $i -lt $BigChildFileCount; $i++) {
        $filePath = Join-Path $bigDir ('file-{0:D4}.bin' -f $i)
        [System.IO.File]::WriteAllBytes($filePath, [byte[]]@(1))
    }

    return [pscustomobject]@{
        RootPath           = $root
        SiblingFolderName  = 'z-sibling-done'
        BigChildFolderName = 'a-big'
        BigChildFileCount  = $BigChildFileCount
    }
}

function Remove-SapwoodCancelMidDirectorySliceFixture {
    param(
        [Parameter(Mandatory)]
        [string] $RootPath
    )

    if (Test-Path -LiteralPath $RootPath) {
        Remove-Item -LiteralPath $RootPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}
