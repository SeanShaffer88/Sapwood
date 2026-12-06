# Creates enumeration fixtures: hidden/system entries and a denied-access subdirectory.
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

function Restore-SapwoodEnumerationFixtureTreeAccess {
    param(
        [Parameter(Mandatory)]
        [string] $TreeRootPath
    )

    if (-not (Test-Path -LiteralPath $TreeRootPath)) {
        return
    }

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $icacls = Join-Path $env:SystemRoot 'System32\icacls.exe'
    if (-not (Test-Path -LiteralPath $icacls)) {
        return
    }

    & $icacls $TreeRootPath /grant "${identity}:(OI)(CI)F" /T /C /Q | Out-Null
}

$treeRoot = Join-Path $FixtureRoot 'enumeration/tree'
if (Test-Path -LiteralPath $treeRoot) {
    Restore-SapwoodEnumerationFixtureTreeAccess -TreeRootPath $treeRoot
    Remove-Item -LiteralPath $treeRoot -Recurse -Force
}

$null = New-Item -ItemType Directory -Path $treeRoot -Force
Write-SapwoodFixtureText -LiteralPath (Join-Path $treeRoot 'visible.txt') -Text 'visible'
$hiddenFile = Join-Path $treeRoot 'hidden.dat'
Write-SapwoodFixtureText -LiteralPath $hiddenFile -Text 'hidden'
$hiddenItem = Get-Item -LiteralPath $hiddenFile
$hiddenItem.Attributes = $hiddenItem.Attributes -bor [IO.FileAttributes]::Hidden

$systemDir = Join-Path $treeRoot 'systemdir'
$null = New-Item -ItemType Directory -Path $systemDir -Force
$systemItem = Get-Item -LiteralPath $systemDir
$systemItem.Attributes = $systemItem.Attributes -bor `
    [IO.FileAttributes]::System -bor `
    [IO.FileAttributes]::Hidden

$subDir = Join-Path $treeRoot 'sub'
$null = New-Item -ItemType Directory -Path $subDir -Force
Write-SapwoodFixtureText -LiteralPath (Join-Path $subDir 'nested.txt') -Text 'nested'
$deniedDir = Join-Path $treeRoot 'denied'
$null = New-Item -ItemType Directory -Path $deniedDir -Force
Write-SapwoodFixtureText -LiteralPath (Join-Path $deniedDir 'secret.txt') -Text 'secret'
$identity = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
$acl = Get-Acl -LiteralPath $deniedDir
$inheritanceFlags = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor `
    [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
$denyRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
    $identity,
    [System.Security.AccessControl.FileSystemRights]::ListDirectory -bor `
        [System.Security.AccessControl.FileSystemRights]::Read -bor `
        [System.Security.AccessControl.FileSystemRights]::ReadAttributes,
    $inheritanceFlags,
    [System.Security.AccessControl.PropagationFlags]::None,
    [System.Security.AccessControl.AccessControlType]::Deny)
$null = $acl.AddAccessRule($denyRule)
Set-Acl -LiteralPath $deniedDir -AclObject $acl

[pscustomobject]@{
    TreeRoot     = $treeRoot
    DeniedDir    = $deniedDir
    ExpectedNames = @(
        'visible.txt'
        'hidden.dat'
        'systemdir'
        'sub'
        'nested.txt'
        'denied'
    )
}
