# Creates local path-validation fixtures (valid directory, junction, optional directory symlink).
# Run from repo root or any location; paths are resolved relative to this script.

[CmdletBinding()]
param(
    [Parameter()]
    [string] $FixtureRoot = (Split-Path -Parent $PSScriptRoot)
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

$validRoot = Join-Path $FixtureRoot 'path-validation/valid-root'
$junctionRoot = Join-Path $FixtureRoot 'path-validation/junction-root'
$symlinkRoot = Join-Path $FixtureRoot 'path-validation/symlink-root'

if (-not (Test-Path -LiteralPath $validRoot)) {
    $null = New-Item -ItemType Directory -Path $validRoot -Force
    Write-SapwoodFixtureText -LiteralPath (Join-Path $validRoot 'marker.txt') -Text 'path-validation-fixture'
}

if (Test-Path -LiteralPath $junctionRoot) {
    Remove-Item -LiteralPath $junctionRoot -Force -Recurse -ErrorAction SilentlyContinue
}

$null = New-Item -ItemType Junction -Path $junctionRoot -Target $validRoot

$script:SapwoodPathValidationSymlinkCreated = $false
if (Test-Path -LiteralPath $symlinkRoot) {
    Remove-Item -LiteralPath $symlinkRoot -Force -Recurse -ErrorAction SilentlyContinue
}

try {
    $null = New-Item -ItemType SymbolicLink -Path $symlinkRoot -Target $validRoot -ErrorAction Stop
    $script:SapwoodPathValidationSymlinkCreated = $true
}
catch {
    Write-Verbose "Directory symlink fixture not created (elevation or Developer Mode may be required): $($_.Exception.Message)"
}

[pscustomobject]@{
    ValidRoot       = $validRoot
    JunctionRoot    = $junctionRoot
    SymlinkRoot     = $symlinkRoot
    SymlinkCreated  = $script:SapwoodPathValidationSymlinkCreated
}
