BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')

    # Headless budget includes 18 parallel folder list columns (age subtree byte lists added in phase 2).
    $script:SapwoodRepeatScanMaxWorkingSetGrowthBytes = 60L * 1024L * 1024L
    # UI cycles retain WPF presentation caches across phase 2 tabs (Extensions, Find, Top Folders, etc.).
    $script:SapwoodRepeatScanUiMaxWorkingSetGrowthBytes = 64L * 1024L * 1024L
    $script:SapwoodRepeatScanIterationCount = 5

    function Get-SapwoodProcessWorkingSetBytes {
        # WorkingSet64 is noisy until ephemeral allocations from a scan cycle are collected.
        foreach ($null in 1..3) {
            [System.GC]::Collect()
            [System.GC]::WaitForPendingFinalizers()
        }

        try {
            [void][System.GC]::Collect(2, [System.GCCollectionMode]::Forced, $true, $true)
        }
        catch {
            [void][System.GC]::Collect()
        }

        [long][System.Diagnostics.Process]::GetCurrentProcess().WorkingSet64
    }

    function Get-SapwoodWorkerRunspaceCount {
        @(Get-Runspace | Where-Object { $_.Name -eq 'SapwoodScanWorker' }).Count
    }

    function Get-SapwoodMediumHeadlessFixtureScanRoot {
        $packagePath = Resolve-SapwoodFlatDir5000Package -FixturesRoot $fixturesRoot
        $treeRoot = Join-Path $packagePath 'tree'
        $manifestPath = Join-Path $packagePath 'expected-logical.json'
        Test-SapwoodExpectedLogicalManifest -ManifestPath $manifestPath -TreeRoot $treeRoot | Out-Null

        return Resolve-SapwoodHeadlessRootPath -RootPath $packagePath
    }

    function Assert-SapwoodRepeatScanWorkingSetSamples {
        param(
            [Parameter(Mandatory)]
            [long[]] $Samples,

            [Parameter()]
            [long] $MaxGrowthBytes = $script:SapwoodRepeatScanMaxWorkingSetGrowthBytes
        )

        $Samples.Count | Should -BeGreaterThan 1

        [long] $min = [long]::MaxValue
        [long] $max = [long]::MinValue
        foreach ($sample in $Samples) {
            if ($sample -lt $min) { $min = $sample }
            if ($sample -gt $max) { $max = $sample }
        }

        [long] $growth = $max - $min
        $growth | Should -BeLessThan $MaxGrowthBytes

        $increaseCount = 0
        for ($i = 0; $i -lt ($Samples.Count - 1); $i++) {
            if ($Samples[$i + 1] -gt $Samples[$i]) {
                $increaseCount++
            }
        }

        $monotonicEveryStep = ($increaseCount -eq ($Samples.Count - 1))
        if ($monotonicEveryStep -and ($growth -ge $MaxGrowthBytes)) {
            throw (
                'Working set increased on every iteration ({0} bytes) beyond tolerance ({1} bytes).' -f
                $growth, $MaxGrowthBytes
            )
        }
    }

    function Wait-SapwoodUiHostedScanTerminal {
        param(
            [Parameter(Mandatory)]
            [System.Windows.Window] $Window,

            [Parameter()]
            [int] $TimeoutMilliseconds = 120000
        )

        $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMilliseconds)
        while ([DateTime]::UtcNow -lt $deadline) {
            $null = Invoke-SapwoodUiDrainQueueTick -Window $Window `
                -MaxEntriesPerTick 5000 -MaxPayloadBytesPerTick 16777216

            $ctx = Get-SapwoodWindowUiScanContext -Window $Window
            if ($null -eq $ctx.WorkerSession -and (Test-SapwoodScanStateIsTerminalWithResults -State ([byte]$ctx.ScanState))) {
                return [byte]$ctx.ScanState
            }

            Start-Sleep -Milliseconds 15
        }

        throw "UI-hosted scan did not reach a terminal state within $TimeoutMilliseconds ms."
    }
}

Describe 'Repeated headless scan memory regression' {
    It 'keeps worker runspaces at zero and limits working set growth across five medium scans' {
        $scanRoot = Get-SapwoodMediumHeadlessFixtureScanRoot
        $samples = [System.Collections.Generic.List[long]]::new()
        $null = $samples.Add((Get-SapwoodProcessWorkingSetBytes))

        1..$script:SapwoodRepeatScanIterationCount | ForEach-Object {
            $result = Invoke-SapwoodHeadlessScan -RootPath $scanRoot
            $result.ScanState | Should -Be $script:SapwoodScanState_Completed
            $result = $null

            (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
            $null = $samples.Add((Get-SapwoodProcessWorkingSetBytes))
        }

        Assert-SapwoodRepeatScanWorkingSetSamples -Samples @($samples.ToArray())
        (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
    }
}

Describe 'Repeated UI window scan cycles memory regression' {
    It 'disposes worker runspaces and limits working set growth across five completed scans' {
        Invoke-SapwoodPreflight -TestOverride @{
            SkipStaCheck = $true
        }

        $setupScript = Join-Path $fixturesRoot 'standard-tree/Setup-StandardTreeFixture.ps1'
        $fixtureInfo = & $setupScript
        $scanRoot = Resolve-SapwoodHeadlessRootPath -RootPath (Split-Path -Parent $fixtureInfo.TreeRoot)

        $window = New-SapwoodMainWindow
        $runspacesBefore = @(Get-Runspace).Count
        $samples = [System.Collections.Generic.List[long]]::new()
        $null = $samples.Add((Get-SapwoodProcessWorkingSetBytes))

        try {
            1..$script:SapwoodRepeatScanIterationCount | ForEach-Object {
                $started = Start-SapwoodUiHostedScan -Window $window -RootPath $scanRoot
                $started.Started | Should -Be $true

                $terminal = Wait-SapwoodUiHostedScanTerminal -Window $window
                $terminal | Should -Be $script:SapwoodScanState_Completed

                $close = Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000
                $close.Disposed | Should -Be $true
                (Get-SapwoodWorkerRunspaceCount) | Should -Be 0

                $ctx = Get-SapwoodWindowUiScanContext -Window $window
                $ctx.WorkerSession | Should -Be $null

                $null = $samples.Add((Get-SapwoodProcessWorkingSetBytes))
            }

            Assert-SapwoodRepeatScanWorkingSetSamples -Samples @($samples.ToArray()) `
                -MaxGrowthBytes $script:SapwoodRepeatScanUiMaxWorkingSetGrowthBytes
            (Get-SapwoodWorkerRunspaceCount) | Should -Be 0
            @(Get-Runspace).Count | Should -Be $runspacesBefore
        }
        finally {
            $ctx = Get-SapwoodWindowUiScanContext -Window $window
            if ($null -ne $ctx.WorkerSession) {
                Close-SapwoodUiHostedScan -Window $window -TimeoutMilliseconds 5000 | Out-Null
            }

            if ($null -ne $ctx.CancellationSource) {
                $ctx.CancellationSource.Dispose()
            }
        }
    }
}
