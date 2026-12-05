# Pester 5 evaluates a block's -Skip: during Discovery, before any BeforeAll has
# run. This value feeds one, so it is computed here rather than in BeforeAll --
# where it silently evaluated to $null and skipped the test it was guarding.
$script:PreflightMeetsHostVersion = [version]$PSVersionTable.PSVersion -ge [version]'7.4'

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Assert-SapwoodPreflightThrowsMatching {
        param(
            [Parameter(Mandatory)]
            [scriptblock] $ScriptBlock,

            [Parameter(Mandatory)]
            [string] $ExpectedFragment
        )

        $threw = $false
        try {
            & $ScriptBlock
        }
        catch {
            $threw = $true
            $_.Exception.Message | Should -Match $ExpectedFragment
        }
        $threw | Should -Be $true
    }
}

Describe 'Invoke-SapwoodPreflight success' {
    It 'passes in the current full-language STA session' -Skip:(-not $script:PreflightMeetsHostVersion) {
        { Invoke-SapwoodPreflight -TestOverride @{ SuppressExit = $true } } | Should -Not -Throw
    }

    It 'records a long-path policy awareness hint' {
        Invoke-SapwoodPreflight -TestOverride @{
            SuppressExit = $true
            PSVersion    = '7.4.0'
            SkipWpfLoad  = $true
        }
        $script:SapwoodLongPathPolicyHint | Should -Match 'LongPathsEnabled'
        $script:SapwoodLongPathPolicyHint | Should -Match 'does not change system policy'
    }
}

Describe 'Invoke-SapwoodPreflight simulated failures' {
    It 'reports 7.4 when PowerShell version is too old' {
        Assert-SapwoodPreflightThrowsMatching -ExpectedFragment '7\.4' -ScriptBlock {
            Invoke-SapwoodPreflight -TestOverride @{
                SuppressExit = $true
                PSVersion    = '7.3.0'
                SkipWpfLoad  = $true
            }
        }
    }

    It 'reports ConstrainedLanguage when language mode is restricted' {
        Assert-SapwoodPreflightThrowsMatching -ExpectedFragment 'ConstrainedLanguage' -ScriptBlock {
            Invoke-SapwoodPreflight -TestOverride @{
                SuppressExit = $true
                PSVersion    = '7.4.0'
                LanguageMode = 'ConstrainedLanguage'
                SkipWpfLoad  = $true
            }
        }
    }

    It 'reports STA when apartment state is not STA' {
        Assert-SapwoodPreflightThrowsMatching -ExpectedFragment 'STA' -ScriptBlock {
            Invoke-SapwoodPreflight -TestOverride @{
                SuppressExit   = $true
                PSVersion      = '7.4.0'
                ApartmentState = [Threading.ApartmentState]::MTA
                SkipWpfLoad    = $true
            }
        }
    }
}
