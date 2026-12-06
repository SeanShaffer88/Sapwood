BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $fixturesRoot = Join-Path $PSScriptRoot 'fixtures'

    . (Join-Path $repoRoot 'Sapwood.ps1')
    . (Join-Path $fixturesRoot 'Common-FixtureHelpers.ps1')

    function Get-SapwoodModelLogicalTotal {
        param($Model)

        [long] $sum = 0
        $fileCount = GetFileCount -Model $Model
        for ($i = 0; $i -lt $fileCount; $i++) {
            $sum += [long]$Model.FileLogicalBytes[$i]
        }

        return $sum
    }

    function Get-SapwoodModelOwnLogicalTotal {
        param($Model)

        [long] $sum = 0
        $folderCount = GetFolderCount -Model $Model
        for ($i = 0; $i -lt $folderCount; $i++) {
            $sum += [long]$Model.FolderOwnLogicalBytes[$i]
        }

        return $sum
    }

    function New-SapwoodCancelThroughputRunspaceWorker {
        param(
            [Parameter(Mandatory)]
            [string] $RepoRoot,

            [Parameter(Mandatory)]
            [string] $TreeRoot,

            [Parameter(Mandatory)]
            [System.Threading.CancellationToken] $CancellationToken,

            [Parameter(Mandatory)]
            [System.Threading.ManualResetEventSlim] $ReachedTriggerEvent,

            [Parameter(Mandatory)]
            [System.Threading.ManualResetEventSlim] $CancelIssuedEvent,

            [Parameter(Mandatory)]
            [int] $TriggerEntry
        )

        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
        $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
        $runspace.Open()

        # Handshake: at TriggerEntry the worker signals the test and pauses until the test has issued
        # the cancel, so the request is guaranteed to land while this directory is still enumerating,
        # independent of how fast the scan runs on the host.
        $workerScript = @'
param($RepoRoot, $TreeRoot, $CancellationToken, $ReachedTriggerEvent, $CancelIssuedEvent, $TriggerEntry)
. (Join-Path $RepoRoot 'Sapwood.ps1')
$onEntryProcessed = {
    param([int] $EntriesProcessed, [string] $EntryPath)
    if ($EntriesProcessed -eq $TriggerEntry) {
        $ReachedTriggerEvent.Set()
        $null = $CancelIssuedEvent.Wait(5000)
    }
}
Invoke-SapwoodHeadlessScan -RootPath $TreeRoot -CancellationToken $CancellationToken -OnEntryProcessed $onEntryProcessed
'@

        $powershell = [powershell]::Create()
        $powershell.Runspace = $runspace
        $null = $powershell.AddScript($workerScript)
        $null = $powershell.AddArgument($RepoRoot)
        $null = $powershell.AddArgument($TreeRoot)
        $null = $powershell.AddArgument($CancellationToken)
        $null = $powershell.AddArgument($ReachedTriggerEvent)
        $null = $powershell.AddArgument($CancelIssuedEvent)
        $null = $powershell.AddArgument($TriggerEntry)

        $handle = $powershell.BeginInvoke()
        return [pscustomobject]@{
            Runspace   = $runspace
            PowerShell = $powershell
            Handle     = $handle
        }
    }

    function Complete-SapwoodCancelThroughputRunspaceWorker {
        param(
            [Parameter(Mandatory)]
            $Worker,

            [Parameter(Mandatory)]
            [int] $TimeoutMilliseconds
        )

        $finished = $Worker.Handle.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)
        if (-not $finished) {
            $Worker.PowerShell.Stop()
            throw "Headless scan worker did not exit within $TimeoutMilliseconds ms."
        }

        $output = @($Worker.PowerShell.EndInvoke($Worker.Handle))
        $Worker.PowerShell.Dispose()
        $Worker.Runspace.Dispose()
        return $output
    }
}

Describe 'Invoke-SapwoodHeadlessScan flat directory cancellation throughput' {
    It 'cancels mid-directory within 5s wall time and keeps partial totals consistent' {
        $scratchDir = Join-Path $fixturesRoot ('flat-dir-throughput-' + [guid]::NewGuid().ToString('N'))
        $generator = Join-Path $fixturesRoot 'Generate-FlatDir.ps1'
        $fileCount = 5000
        $triggerEntry = 1000
        $maxWallMs = 5000

        $cts = $null
        $reachedTrigger = [System.Threading.ManualResetEventSlim]::new($false)
        $cancelIssued = [System.Threading.ManualResetEventSlim]::new($false)
        try {
            $info = & $generator -OutputDirectory $scratchDir -FileCount $fileCount
            Test-SapwoodExpectedLogicalManifest -ManifestPath $info.ManifestPath -TreeRoot $info.TreeRoot | Out-Null

            $manifest = Get-Content -LiteralPath $info.ManifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
            [long] $fullLogical = [long]$manifest.logicalTotal
            [int] $fullFiles = [int]$manifest.fileCount

            $cts = [System.Threading.CancellationTokenSource]::new()
            $worker = New-SapwoodCancelThroughputRunspaceWorker -RepoRoot $repoRoot `
                -TreeRoot $info.TreeRoot -CancellationToken $cts.Token `
                -ReachedTriggerEvent $reachedTrigger -CancelIssuedEvent $cancelIssued -TriggerEntry $triggerEntry

            $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
            $reachedTrigger.Wait($maxWallMs) | Should -Be $true
            $worker.Handle.IsCompleted | Should -Be $false

            $cts.Cancel()
            $cancelIssued.Set()

            $remainingMs = [Math]::Max(1, $maxWallMs - [int]$stopwatch.ElapsedMilliseconds)
            $scanOutput = Complete-SapwoodCancelThroughputRunspaceWorker -Worker $worker -TimeoutMilliseconds $remainingMs

            $stopwatch.Stop()
            $stopwatch.Elapsed.TotalMilliseconds | Should -BeLessThan $maxWallMs

            $result = $scanOutput | Select-Object -Last 1
            $result | Should -Not -Be $null
            $result.ScanState | Should -Be $script:SapwoodScanState_CancelledPartial
            $cts.IsCancellationRequested | Should -Be $true
            $result.EntriesProcessed | Should -BeGreaterThan 0
            $result.EntriesProcessed | Should -BeLessThan $fullFiles
            # Cancellation is honoured within one check interval of the request (PRD §7).
            $result.EntriesProcessed | Should -BeLessThan ($triggerEntry + $script:SapwoodCancellationCheckIntervalDefault + 1)

            $recordedLogical = Get-SapwoodModelLogicalTotal -Model $result.Model
            $recordedFiles = GetFileCount -Model $result.Model
            $result.Model.FolderSubtreeLogicalBytes[0] | Should -Be $recordedLogical
            $result.Model.FolderSubtreeFileCounts[0] | Should -Be $recordedFiles
            (Get-SapwoodModelOwnLogicalTotal -Model $result.Model) | Should -Be $recordedLogical
            $recordedLogical | Should -BeLessThan $fullLogical
            $recordedFiles | Should -BeLessThan $fullFiles
        }
        finally {
            $cancelIssued.Set()
            if ($null -ne $cts) {
                $cts.Dispose()
            }

            $reachedTrigger.Dispose()
            $cancelIssued.Dispose()

            if (Test-Path -LiteralPath $scratchDir) {
                Remove-Item -LiteralPath $scratchDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
