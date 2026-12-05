BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-IssuesViewTestStore {
        param(
            [Parameter()]
            [int] $IssueCount = 10,

            [Parameter()]
            [int] $MaxSampleSize = 5000
        )

        $store = New-SapwoodIssueStore -MaxSampleSize $MaxSampleSize
        for ($i = 0; $i -lt $IssueCount; $i++) {
            $category = if (($i % 2) -eq 0) {
                $script:SapwoodIssueCategory_AccessDenied
            }
            else {
                $script:SapwoodIssueCategory_MetadataFailed
            }

            Add-SapwoodIssue -Store $store `
                -Category $category `
                -Operation 'Enumerate' `
                -Path ("C:\scan\path{0}.txt" -f $i) `
                -Message ("issue {0}" -f $i) `
                -TimestampUtcTicks ([long](100 + $i))
        }

        return $store
    }
}

Describe 'Get-SapwoodIssuesUiModel' {
    It 'materializes one grid row per retained issue sample' {
        $store = New-IssuesViewTestStore -IssueCount 10
        $model = Get-SapwoodIssuesUiModel -IssueStore $store

        $model.RowCount | Should -Be 10
        @($model.Rows).Count | Should -Be 10
        $model.Rows[0].Path | Should -Be 'C:\scan\path0.txt'
        $model.Rows[9].Path | Should -Be 'C:\scan\path9.txt'
        $model.CategorySummary | Should -Match '^10 \('
        $model.CategorySummary | Should -Match 'AccessDenied: 5'
        $model.CategorySummary | Should -Match 'MetadataFailed: 5'
        $model.IsTruncated | Should -Be $false
        [string]$model.TruncationBanner | Should -Be ''
    }

    It 'shows truncation banner text when the sample is capped' {
        $store = New-IssuesViewTestStore -IssueCount 8 -MaxSampleSize 5
        $model = Get-SapwoodIssuesUiModel -IssueStore $store

        $model.RowCount | Should -Be 5
        $model.IsTruncated | Should -Be $true
        [string]$model.TruncationBanner | Should -Match 'truncated'
        [string]$model.TruncationBanner | Should -Match '5'
        [string]$model.TruncationBanner | Should -Match '8'
    }
}

Describe 'Update-SapwoodIssuesPathDetail' {
    It 'updates the detail TextBlock from the selected grid row' {
        Invoke-SapwoodPreflight -TestOverride @{
            SkipStaCheck = $true
        }

        $window = New-SapwoodMainWindow
        $ctx = Get-SapwoodWindowUiScanContext -Window $window
        $ctx.UiModelLists = Copy-SapwoodCompactModelLists
        $issuesGrid = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesGrid'
        $detailText = Get-SapwoodMainWindowNamedElement -Window $window -Name 'IssuesPathDetailText'
        $store = New-IssuesViewTestStore -IssueCount 1
        $issuesGrid.ItemsSource = Get-SapwoodIssuesGridRowsFromStore -Store $store
        $issuesGrid.SelectedIndex = 0

        Update-SapwoodIssuesPathDetail -Window $window
        $detailText.Text | Should -Be 'C:\scan\path0.txt'
    }
}
