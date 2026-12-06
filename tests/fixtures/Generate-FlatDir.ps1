# Generates a single-directory fixture with many sibling files and expected-logical.json.
# Default 5000 files for CI; use -FileCount 200000 for manual throughput verification.
[CmdletBinding()]
param(
    [Parameter()]
    [string] $OutputDirectory = (Join-Path $PSScriptRoot 'flat-dir-scratch'),

    [Parameter()]
    [ValidateRange(1, 2000000)]
    [int] $FileCount = 5000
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

$fixtureDir = $OutputDirectory
$treeRoot = Join-Path $fixtureDir 'tree'

if (Test-Path -LiteralPath $treeRoot) {
    Remove-Item -LiteralPath $treeRoot -Recurse -Force
}

$null = New-Item -ItemType Directory -Path $treeRoot -Force

[long] $logicalTotal = 0
for ($fileIndex = 0; $fileIndex -lt $FileCount; $fileIndex++) {
    $fileName = 'file-{0:D6}.bin' -f $fileIndex
    $fullPath = Join-Path $treeRoot $fileName
    $size = Get-SapwoodFixtureLogicalByteSize -FileIndex $fileIndex
    Write-SapwoodFixtureBytes -Path $fullPath -Size $size
    $logicalTotal += [long]$size
}

$manifest = [ordered]@{
    logicalTotal      = $logicalTotal
    fileCount         = $FileCount
    generator         = 'Generate-FlatDir.ps1'
    logicalVerificationRoot = '.'
}

$manifestPath = Join-Path $fixtureDir 'expected-logical.json'
Write-SapwoodFixtureText -LiteralPath $manifestPath -Text ($manifest | ConvertTo-Json -Depth 3)
[pscustomobject]@{
    TreeRoot     = $treeRoot
    ManifestPath = $manifestPath
    LogicalTotal = $logicalTotal
    FileCount    = $FileCount
}
