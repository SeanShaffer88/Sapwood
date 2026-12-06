BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')

    function New-ScanQueueRunspaceWorker {
        param(
            [Parameter(Mandatory)]
            [scriptblock] $Worker,

            [Parameter(Mandatory)]
            [object[]] $Arguments
        )

        $runspace = [runspacefactory]::CreateRunspace()
        $runspace.ApartmentState = [System.Threading.ApartmentState]::MTA
        $runspace.ThreadOptions = [System.Management.Automation.Runspaces.PSThreadOptions]::UseNewThread
        $runspace.Open()

        $powershell = [powershell]::Create()
        $powershell.Runspace = $runspace
        $null = $powershell.AddScript($Worker)
        foreach ($argument in $Arguments) {
            $null = $powershell.AddArgument($argument)
        }

        $handle = $powershell.BeginInvoke()
        return [pscustomobject]@{
            Runspace   = $runspace
            PowerShell = $powershell
            Handle     = $handle
        }
    }

    function Wait-ScanQueueWorker {
        param(
            [Parameter(Mandatory)]
            $Worker,

            [Parameter(Mandatory)]
            [int] $TimeoutMilliseconds
        )

        $finished = $Worker.Handle.AsyncWaitHandle.WaitOne($TimeoutMilliseconds)
        if (-not $finished) {
            $Worker.PowerShell.Stop()
            throw "Scan queue worker did not exit within $TimeoutMilliseconds ms."
        }

        $output = @($Worker.PowerShell.EndInvoke($Worker.Handle))
        $Worker.PowerShell.Dispose()
        $Worker.Runspace.Dispose()
        return $output
    }
}

Describe 'New-SapwoodScanBatch' {
    It 'copies deltas and omits the heap snapshot unless requested' {
        $throttle = New-SapwoodHeapSnapshotThrottle -IntervalBatches 2
        $includeFirst = Update-SapwoodHeapSnapshotThrottle -Throttle $throttle
        $batch = New-SapwoodScanBatch `
            -FolderIndexUpdates @(1, 4) `
            -NewFileIndexStart 10 `
            -NewFileIndexCount 3 `
            -IssueSamples @(@{
                Category          = $script:SapwoodIssueCategory_AccessDenied
                Operation         = 'ListDirectory'
                Path              = 'C:\secret'
                Message           = 'denied'
                TimestampUtcTicks = 9L
            }) `
            -ProgressPath 'C:\data' `
            -Counts @{ Files = 3; Folders = 2 } `
            -HeapSnapshot @(8, 2) `
            -IncludeHeapSnapshot $includeFirst

        $includeFirst | Should -Be $false
        $batch.FolderIndexUpdates.Count | Should -Be 2
        $batch.NewFileIndexStart | Should -Be 10
        $batch.NewFileIndexCount | Should -Be 3
        $batch.IssueSamples.Count | Should -Be 1
        $batch.IssueSamples[0]['Path'] | Should -Be 'C:\secret'
        $batch.ProgressPath | Should -Be 'C:\data'
        $batch.Counts['Files'] | Should -Be 3
        $null -eq $batch.HeapSnapshot | Should -Be $true
        $batch.EntryCount | Should -Be 7
        $batch.PayloadBytes | Should -BeGreaterThan 0

        $includeSecond = Update-SapwoodHeapSnapshotThrottle -Throttle $throttle
        $withHeap = New-SapwoodScanBatch -HeapSnapshot @(8, 2) -IncludeHeapSnapshot $includeSecond
        $includeSecond | Should -Be $true
        @($withHeap.HeapSnapshot) | Should -Be @(8, 2)
    }
}

Describe 'Sapwood scan result queue backpressure' {
    It 'blocks the producer when the bounded capacity is full until a consumer takes a batch' {
        $scriptPath = Join-Path $repoRoot 'Sapwood.ps1'
        $queue = New-SapwoodScanResultQueue -BoundedCapacity 1 -MaxQueuedEntries 1000 -MaxQueuedPayloadBytes 1048576
        $seed = New-SapwoodScanBatch -ProgressPath 'seed' -NewFileIndexCount 1
        $seeded = Add-SapwoodScanResultBatch -Queue $queue -Batch $seed -TimeoutMilliseconds 1000
        $seeded | Should -Be $true
        $queue.Collection.Count | Should -Be 1

        $started = [System.Threading.ManualResetEventSlim]::new($false)
        $worker = New-ScanQueueRunspaceWorker -Arguments @($scriptPath, $queue, $started) -Worker {
            param($ScriptPath, $Queue, $Started)
            . $ScriptPath
            $batch = New-SapwoodScanBatch -ProgressPath 'blocked' -NewFileIndexCount 2
            $Started.Set()
            $ok = Add-SapwoodScanResultBatch -Queue $Queue -Batch $batch -TimeoutMilliseconds 20000
            [pscustomobject]@{ Ok = $ok }
        }

        $started.Wait(5000) | Should -Be $true
        Start-Sleep -Milliseconds 200
        $worker.Handle.IsCompleted | Should -Be $false

        $first = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 2000
        $first.ProgressPath | Should -Be 'seed'

        $produced = Wait-ScanQueueWorker -Worker $worker -TimeoutMilliseconds 5000
        $produced[0].Ok | Should -Be $true

        $second = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 2000
        $second.ProgressPath | Should -Be 'blocked'
        $second.NewFileIndexCount | Should -Be 2
        $started.Dispose()
    }

    It 'returns from TryAdd without deadlock when the token is cancelled while the queue is full' {
        $scriptPath = Join-Path $repoRoot 'Sapwood.ps1'
        $queue = New-SapwoodScanResultQueue -BoundedCapacity 1 -MaxQueuedEntries 1000 -MaxQueuedPayloadBytes 1048576
        $seed = New-SapwoodScanBatch -ProgressPath 'full'
        $seeded = Add-SapwoodScanResultBatch -Queue $queue -Batch $seed -TimeoutMilliseconds 1000
        $seeded | Should -Be $true

        $cts = [System.Threading.CancellationTokenSource]::new()
        $started = [System.Threading.ManualResetEventSlim]::new($false)
        $worker = New-ScanQueueRunspaceWorker -Arguments @($scriptPath, $queue, $cts, $started) -Worker {
            param($ScriptPath, $Queue, $CancellationSource, $Started)
            . $ScriptPath
            $batch = New-SapwoodScanBatch -ProgressPath 'cancel-me' -NewFileIndexCount 1
            $watch = [System.Diagnostics.Stopwatch]::StartNew()
            $Started.Set()
            $ok = Add-SapwoodScanResultBatch -Queue $Queue -Batch $batch -TimeoutMilliseconds 30000 -CancellationToken $CancellationSource.Token
            $watch.Stop()
            [pscustomobject]@{
                Ok        = $ok
                ElapsedMs = $watch.ElapsedMilliseconds
            }
        }

        $started.Wait(5000) | Should -Be $true
        Start-Sleep -Milliseconds 200
        $worker.Handle.IsCompleted | Should -Be $false
        $cts.Cancel()

        $produced = Wait-ScanQueueWorker -Worker $worker -TimeoutMilliseconds 5000
        $produced[0].Ok | Should -Be $false
        $produced[0].ElapsedMs | Should -BeLessThan 5000
        $queue.Collection.Count | Should -Be 1

        $remaining = Receive-SapwoodScanResultBatch -Queue $queue -TimeoutMilliseconds 1000
        $remaining.ProgressPath | Should -Be 'full'
        $cts.Dispose()
        $started.Dispose()
    }
}
