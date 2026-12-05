BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Get-SapwoodExplorerArgumentList {
        param(
            [Parameter(Mandatory)]
            [System.Diagnostics.ProcessStartInfo] $ProcessStartInfo
        )

        return @($ProcessStartInfo.ArgumentList | ForEach-Object { [string]$_ })
    }
}

Describe 'New-SapwoodExplorerProcessStartInfo' {
    It 'uses ArgumentList with /select, for a simple file path' {
        $path = 'C:\Sapwood\sample.txt'
        $psi = New-SapwoodExplorerProcessStartInfo -Path $path -IsFile $true

        $psi.FileName | Should -Be 'explorer.exe'
        $psi.UseShellExecute | Should -Be $false
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $psi | Should -Be @('/select,', $path)
    }

    It 'uses a single ArgumentList entry for a folder path' {
        $path = 'C:\Sapwood\data'
        $psi = New-SapwoodExplorerProcessStartInfo -Path $path -IsFile $false

        Get-SapwoodExplorerArgumentList -ProcessStartInfo $psi | Should -Be @($path)
    }
}

Describe 'Start-ExplorerReveal' {
    It 'reveals a simple file via ArgumentList without starting when SkipProcessStart is set' {
        $path = 'C:\Sapwood\simple.txt'

        $result = Start-ExplorerReveal -Path $path -IsFile $true -TestOverride @{
            SkipProcessStart = $true
        }

        $result.Success | Should -Be $true
        $result.ProcessStarted | Should -Be $false
        $result.UsedParentFallback | Should -Be $false
        $result.ErrorMessage | Should -BeNullOrEmpty
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $result.ProcessStartInfo | Should -Be @('/select,', $path)
    }

    It 'falls back to the parent folder for a comma file path with a user notice' {
        $path = 'C:\Sapwood\my,file.txt'
        $expectedParent = [System.IO.Path]::GetDirectoryName($path)

        $result = Start-ExplorerReveal -Path $path -IsFile $true -TestOverride @{
            SkipProcessStart = $true
        }

        $result.Success | Should -Be $true
        $result.ProcessStarted | Should -Be $false
        $result.UsedParentFallback | Should -Be $true
        $result.UserNotice | Should -Be $script:SapwoodExplorerRevealFallbackNotice
        Get-SapwoodExplorerArgumentList -ProcessStartInfo $result.ProcessStartInfo | Should -Be @($expectedParent)
    }

    It 'returns an error object without starting for a MAX_PATH-exceeding path' {
        $longPath = ('C:\' + ('x' * 260))
        $longPath.Length | Should -Be 263

        $script:SapwoodExplorerLaunchCallbackInvoked = $false
        $result = Start-ExplorerReveal -Path $longPath -IsFile $false -TestOverride @{
            SkipProcessStart     = $true
            ProcessStartCallback = { $script:SapwoodExplorerLaunchCallbackInvoked = $true }
        }

        $result.Success | Should -Be $false
        $result.ProcessStarted | Should -Be $false
        $result.ProcessStartInfo | Should -BeNullOrEmpty
        $result.ErrorMessage | Should -Match 'Copy Path'
        $script:SapwoodExplorerLaunchCallbackInvoked | Should -Be $false
    }
}
