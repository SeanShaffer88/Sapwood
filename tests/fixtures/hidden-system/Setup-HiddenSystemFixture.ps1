# Builds tests/fixtures/hidden-system/tree and expected-logical.json (hidden/system entries included).
[CmdletBinding()]
param()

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

. (Join-Path $PSScriptRoot '..\Common-FixtureHelpers.ps1')

$fixtureDir = $PSScriptRoot
$treeRoot = Join-Path $fixtureDir 'tree'

if (Test-Path -LiteralPath $treeRoot) {
    Remove-Item -LiteralPath $treeRoot -Recurse -Force
}

$null = New-Item -ItemType Directory -Path $treeRoot -Force

$files = @(
    @{ RelativePath = 'visible.txt'; LogicalBytes = 12 }
    @{ RelativePath = 'hidden.dat'; LogicalBytes = 33 }
    @{ RelativePath = 'systemdir\inside.sys'; LogicalBytes = 64 }
    @{ RelativePath = 'nested\deep\leaf.bin'; LogicalBytes = 9 }
)

[long] $logicalTotal = 0
foreach ($file in $files) {
    $fullPath = Join-Path $treeRoot $file.RelativePath
    $parent = Split-Path -Parent $fullPath
    if (-not (Test-Path -LiteralPath $parent)) {
        $null = New-Item -ItemType Directory -Path $parent -Force
    }

    Write-SapwoodFixtureBytes -Path $fullPath -Size $file.LogicalBytes
    $logicalTotal += [long]$file.LogicalBytes
}

$hiddenPath = Join-Path $treeRoot 'hidden.dat'
$hiddenItem = Get-Item -LiteralPath $hiddenPath
$hiddenItem.Attributes = $hiddenItem.Attributes -bor [System.IO.FileAttributes]::Hidden

$systemDir = Join-Path $treeRoot 'systemdir'
$systemDirItem = Get-Item -LiteralPath $systemDir
$systemDirItem.Attributes = $systemDirItem.Attributes -bor `
    [System.IO.FileAttributes]::System -bor `
    [System.IO.FileAttributes]::Hidden

$insidePath = Join-Path $systemDir 'inside.sys'
$insideItem = Get-Item -LiteralPath $insidePath
$insideItem.Attributes = $insideItem.Attributes -bor [System.IO.FileAttributes]::System

$manifestFiles = foreach ($file in $files) {
    [ordered]@{
        relativePath = ($file.RelativePath -replace '\\', '/')
        logicalBytes = $file.LogicalBytes
    }
}

$manifest = [ordered]@{
    logicalTotal = $logicalTotal
    fileCount    = @($files).Count
    files        = @($manifestFiles)
}

$manifestPath = Join-Path $fixtureDir 'expected-logical.json'
Write-SapwoodFixtureText -LiteralPath $manifestPath -Text ($manifest | ConvertTo-Json -Depth 5)
[pscustomobject]@{
    TreeRoot     = $treeRoot
    ManifestPath = $manifestPath
    LogicalTotal = $logicalTotal
    FileCount    = @($files).Count
}
