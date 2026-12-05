BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function Invoke-SapwoodMainWindowXamlParseInStaRunspace {
        param(
            [Parameter(Mandatory)]
            [string[]] $RequiredElementNames
        )

        $xaml = Get-SapwoodMainWindowXaml
        $rs = [System.Management.Automation.Runspaces.RunspaceFactory]::CreateRunspace()
        $rs.ApartmentState = [System.Threading.ApartmentState]::STA
        $rs.Open()
        $powershell = [powershell]::Create()
        $powershell.Runspace = $rs
        try {
            $parseScript = @'
param(
    [string] $Xaml,
    [string[]] $RequiredNames
)

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Xaml

$window = [System.Windows.Markup.XamlReader]::Parse($Xaml)
$missing = @()
foreach ($requiredName in $RequiredNames) {
    if ($null -eq $window.FindName($requiredName)) {
        $missing += $requiredName
    }
}

[pscustomobject]@{
    WindowTypeFullName = $window.GetType().FullName
    MissingElementNames = $missing
}
'@
            $result = $powershell.AddScript($parseScript).AddArgument($xaml).AddArgument($RequiredElementNames).Invoke()
            if ($powershell.HadErrors) {
                throw ($powershell.Streams.Error | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
            }

            return $result[0]
        }
        finally {
            $powershell.Dispose()
            $rs.Close()
            $rs.Dispose()
        }
    }
}

Describe 'Sapwood main window XAML' {
    It 'defines a non-empty embedded XAML document' {
        $xaml = Get-SapwoodMainWindowXaml
        $xaml | Should -Match 'RootPathTextBox'
        $xaml | Should -Match '<Window'
    }

    It 'parses in an STA runspace and exposes required named elements' {
        $required = @('RootPathTextBox', 'ScanButton', 'FolderTree', 'FilesGrid')
        $parseResult = Invoke-SapwoodMainWindowXamlParseInStaRunspace -RequiredElementNames $required
        $parseResult.WindowTypeFullName | Should -Be 'System.Windows.Window'
        @($parseResult.MissingElementNames).Count | Should -Be 0
    }
}
