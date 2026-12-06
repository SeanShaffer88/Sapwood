BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    Invoke-SapwoodPreflight -TestOverride @{
        SkipStaCheck = $true
    }
}

Describe 'Help/About text resource' {
    It 'contains required policy and limitation phrases' {
        $resource = Get-SapwoodHelpAboutTextResource
        $resource | Should -Match 'logical'
        $resource | Should -Match 'allocated'
        $resource | Should -Match 'Reparse'
        $resource | Should -Match 'does not delete'
    }

    It 'includes release-tested host version placeholders' {
        $resource = Get-SapwoodHelpAboutTextResource
        $resource | Should -Match '\{0\}'
        $resource | Should -Match '\{1\}'
        $resource | Should -Match '\{2\}'
    }
}

Describe 'Get-SapwoodHelpAboutText' {
    AfterEach {
        $script:SapwoodAllocationCapability = $false
    }

    It 'embeds the runtime allocation capability status from Get-AllocationCapability' {
        $script:SapwoodAllocationCapability = $false
        $text = Get-SapwoodHelpAboutText
        $cap = Get-AllocationCapability
        $text | Should -Match ([regex]::Escape($cap.Status))
        $text | Should -Match 'Long-path policy awareness'
    }

    It 'reflects Available when the gate flag is true' {
        $script:SapwoodAllocationCapability = $true
        $text = Get-SapwoodHelpAboutText
        $text | Should -Match ([regex]::Escape($script:SapwoodAllocationCapabilityStatus_Available))
        $script:SapwoodAllocationCapability = $false
    }

    It 'includes phase 2 Help topics for views, snapshots, and Find' {
        $text = Get-SapwoodHelpAboutText
        $text | Should -Match 'Top Folders'
        $text | Should -Match '-SnapshotPath'
        $text | Should -Match 'Find matches'
        $text | Should -Match 'Save snapshot'
    }
}

Describe 'Help/About tab presentation' {
    It 'binds HelpAboutTextBlock to composed help text on window construction' {
        $window = New-SapwoodMainWindow
        $helpText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'HelpAboutTextBlock'
        $helpText.Text | Should -Be (Get-SapwoodHelpAboutText -Window $window)
    }
}
