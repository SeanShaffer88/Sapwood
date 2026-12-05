# Builds tests/fixtures/standard-tree/tree and expected-logical.json (exact byte lengths).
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

$fixtureDir = $PSScriptRoot
$treeRoot = Join-Path $fixtureDir 'tree'

if (Test-Path -LiteralPath $treeRoot) {
    Remove-Item -LiteralPath $treeRoot -Recurse -Force
}

$null = New-Item -ItemType Directory -Path $treeRoot -Force

function Write-SapwoodFixtureBytes {
    param(
        [Parameter(Mandatory)]
        [string] $Path,

        [Parameter(Mandatory)]
        [int] $Size
    )

    $bytes = [byte[]]::new($Size)
    for ($i = 0; $i -lt $Size; $i++) {
        $bytes[$i] = [byte](($i * 17 + 3) % 251)
    }

    [System.IO.File]::WriteAllBytes($Path, $bytes)
}

$files = @(
    @{ RelativePath = 'a.txt'; LogicalBytes = 100 }
    @{ RelativePath = 'hidden.txt'; LogicalBytes = 40 }
    @{ RelativePath = 'sub\b.txt'; LogicalBytes = 250 }
    @{ RelativePath = 'sub\nested\c.txt'; LogicalBytes = 7 }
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

$hiddenPath = Join-Path $treeRoot 'hidden.txt'
$hiddenItem = Get-Item -LiteralPath $hiddenPath
$hiddenItem.Attributes = $hiddenItem.Attributes -bor [System.IO.FileAttributes]::Hidden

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
