# Generates tests/fixtures/large-tree/tree and expected-logical.json (>=100k files by default).
# Keep this script outside Sapwood.ps1. Optional UNC fixture: see tests/fixtures/optional-unc/README.txt
# The committed expected-logical.json is protected: non-default parameters against the canonical
# directory throw unless -Force is passed. Use -OutputDirectory for scratch trees.
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string] $OutputDirectory = (Join-Path $PSScriptRoot 'large-tree'),

    [Parameter()]
    [ValidateRange(1, 2000000)]
    [int] $FileCount = 100000,

    [Parameter()]
    [ValidateRange(1, 10000)]
    [int] $FilesPerDirectory = 500,

    # Overwrite the committed golden manifest even when the parameters differ
    # from the committed defaults. See the guard below.
    [Parameter()]
    [switch] $Force
)

$ErrorActionPreference = 'Stop'

function Write-SapwoodFixtureText {
    # Fixture trees are committed with LF endings and UTF-8 without a BOM, which
    # is exactly what Set-Content -Encoding utf8 produces on Linux and macOS. On
    # Windows the same call emits CRLF, so a test run left tracked fixtures dirty
    # and the repository integrity gate judged the rewritten bytes instead of the
    # committed ones. Every fixture write goes through here so all platforms
    # produce byte-identical fixtures. See AUDIT.md finding F17.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string] $LiteralPath,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Text
    )

    $normalised = $Text -replace "`r`n", "`n"
    if (-not $normalised.EndsWith("`n")) {
        $normalised += "`n"
    }

    [System.IO.File]::WriteAllText($LiteralPath, $normalised, [System.Text.UTF8Encoding]::new($false))
}

. (Join-Path $PSScriptRoot 'Common-FixtureHelpers.ps1')

# tests/fixtures/large-tree/expected-logical.json is committed and is the golden
# total for M1.Scanner.Tests.ps1, RepeatScan.Memory.Tests.ps1,
# FixtureManifest.Tests.ps1 and Invoke-PerformanceBenchmark.ps1. Regenerating it
# with other parameters would silently replace that golden value and leave a
# dirty working tree, so the canonical directory accepts only the committed
# defaults unless -Force is given. This runs before anything is created or
# deleted, so a refused call changes nothing on disk.
$canonicalFixtureDir = Join-Path $PSScriptRoot 'large-tree'
[int] $committedFileCount = 100000
[int] $committedFilesPerDirectory = 500

# GetFullPath keeps an ending directory separator, so 'large-tree/' and
# 'large-tree' would compare unequal and this guard would be bypassed. That is
# not hypothetical: CI ran the generator with a trailing slash, the guard did not
# fire, and the committed golden manifest was rewritten with FileCount 40 --
# which then failed FixtureManifest.Tests.ps1 later in the same run. Trim the
# separator on both sides, except for a root path ('C:\' or '/'), whose only
# separator has to survive.
[string] $resolvedOutputDirectory = [System.IO.Path]::GetFullPath($OutputDirectory)
if ($resolvedOutputDirectory.Length -gt [System.IO.Path]::GetPathRoot($resolvedOutputDirectory).Length) {
    $resolvedOutputDirectory = $resolvedOutputDirectory.TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
}

[string] $resolvedCanonicalDirectory = [System.IO.Path]::GetFullPath($canonicalFixtureDir)
if ($resolvedCanonicalDirectory.Length -gt [System.IO.Path]::GetPathRoot($resolvedCanonicalDirectory).Length) {
    $resolvedCanonicalDirectory = $resolvedCanonicalDirectory.TrimEnd(
        [System.IO.Path]::DirectorySeparatorChar,
        [System.IO.Path]::AltDirectorySeparatorChar
    )
}

[bool] $isCanonicalDirectory = [string]::Equals(
    $resolvedOutputDirectory,
    $resolvedCanonicalDirectory,
    [System.StringComparison]::OrdinalIgnoreCase
)
[bool] $usesCommittedDefaults = ($FileCount -eq $committedFileCount) -and
    ($FilesPerDirectory -eq $committedFilesPerDirectory)

if ($isCanonicalDirectory -and -not $usesCommittedDefaults -and -not $Force) {
    $goldenManifestPath = Join-Path $canonicalFixtureDir 'expected-logical.json'
    throw (
        "Refusing to overwrite the committed golden manifest '$goldenManifestPath' with " +
        "non-default parameters (FileCount=$FileCount, FilesPerDirectory=$FilesPerDirectory; " +
        "the committed defaults are $committedFileCount and $committedFilesPerDirectory). " +
        'Pass -OutputDirectory to build a scratch tree instead, or -Force to overwrite the ' +
        'golden manifest deliberately.'
    )
}

if ($FileCount -lt 100000) {
    Write-Verbose "FileCount $FileCount is below 100k; generator supports up to large-scale verification when set to 100000+."
}

$fixtureDir = $OutputDirectory
$treeRoot = Join-Path $fixtureDir 'tree'

if (Test-Path -LiteralPath $treeRoot) {
    Remove-Item -LiteralPath $treeRoot -Recurse -Force
}

$null = New-Item -ItemType Directory -Path $treeRoot -Force

$directoryCount = [int][Math]::Ceiling($FileCount / [double]$FilesPerDirectory)
$fileManifestEntries = [System.Collections.Generic.List[object]]::new()
[long] $logicalTotal = 0

for ($fileIndex = 0; $fileIndex -lt $FileCount; $fileIndex++) {
    $dirIndex = [int]($fileIndex / $FilesPerDirectory)
    $dirName = 'bucket-{0:D3}' -f $dirIndex
    $dirPath = Join-Path $treeRoot $dirName
    if (-not (Test-Path -LiteralPath $dirPath)) {
        $null = New-Item -ItemType Directory -Path $dirPath -Force
    }

    $fileName = 'file-{0:D6}.bin' -f $fileIndex
    $fullPath = Join-Path $dirPath $fileName
    $size = Get-SapwoodFixtureLogicalByteSize -FileIndex $fileIndex
    Write-SapwoodFixtureBytes -Path $fullPath -Size $size
    $logicalTotal += [long]$size

    if ($FileCount -le 10000) {
        $relativePath = ($dirName + '/' + $fileName)
        $fileManifestEntries.Add([ordered]@{
                relativePath = $relativePath
                logicalBytes = $size
            })
    }
}

$manifest = [ordered]@{
    logicalTotal     = $logicalTotal
    fileCount        = $FileCount
    filesPerDirectory = $FilesPerDirectory
    generator        = 'Generate-LargeTree.ps1'
}

if ($fileManifestEntries.Count -gt 0) {
    $manifest['files'] = @($fileManifestEntries)
}

$manifestPath = Join-Path $fixtureDir 'expected-logical.json'
Write-SapwoodFixtureText -LiteralPath $manifestPath -Text ($manifest | ConvertTo-Json -Depth 5)
[pscustomobject]@{
    TreeRoot       = $treeRoot
    ManifestPath   = $manifestPath
    LogicalTotal   = $logicalTotal
    FileCount      = $FileCount
    DirectoryCount = $directoryCount
}
