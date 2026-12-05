BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')
}

Describe 'Get-SapwoodSuggestedSnapshotFileName' {
    It 'uses server-share for a UNC root and the drive letter for a drive root' {
        $unc = Get-SapwoodSuggestedSnapshotFileName -RootPath '\\srv\share\proj' -Timestamp ([datetime]'2026-10-22T21:18:00')
        $unc | Should -Be 'Sapwood_srv-share_20261022-2118.fsnap'
        $unc | Should -Match '^Sapwood_srv-share_'

        $drive = Get-SapwoodSuggestedSnapshotFileName -RootPath 'D:\' -Timestamp ([datetime]'2026-10-22T21:18:00')
        $drive | Should -Be 'Sapwood_D_20261022-2118.fsnap'
        $drive | Should -Match '^Sapwood_D_'
    }

    It 'replaces invalid file name characters in the leaf' {
        $name = Get-SapwoodSuggestedSnapshotFileName -RootPath 'D:\proj:name' -Timestamp ([datetime]'2026-10-22T01:02:00')
        $name | Should -Be 'Sapwood_proj_name_20261022-0102.fsnap'
    }
}

Describe 'Write-SapwoodSnapshotFile' {
    It 'writes UTF-8 BOM CRLF snapshot rows without a formula prefix' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnap_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $model = New-SapwoodCompactModel -RootFolderName 'D:\data'
            $oldIndex = AddFolder -Model $model -Name '-old' -ParentIndex 0
            $quotedIndex = AddFolder -Model $model -Name 'a,b"c' -ParentIndex 0
            $nestedIndex = AddFolder -Model $model -Name 'leaf' -ParentIndex $oldIndex
            $model.FolderSubtreeLogicalBytes[$oldIndex] = [long]42
            $model.FolderOwnFileCounts[$oldIndex] = 3
            $model.FolderStatusBytes[$quotedIndex] = [byte]1
            $model.FolderSubtreeNewestUtcTicks[$nestedIndex] = [long]7

            $bytes = [System.Collections.Generic.Dictionary[string, long]]::new()
            $bytes['.txt'] = [long]10
            $bytes['(none)'] = [long]1
            $counts = [System.Collections.Generic.Dictionary[string, int]]::new()
            $counts['.txt'] = 2
            $counts['(none)'] = 1

            $started = [DateTime]::new(2024, 6, 1, 12, 0, 0, [DateTimeKind]::Utc)
            $path = Join-Path $tempDir 'sample.fsnap'
            Write-SapwoodSnapshotFile -Path $path -Model $model -ExtensionRollup @{
                Bytes     = $bytes
                Counts    = $counts
                Truncated = $false
            } -Metadata @{
                ScanId               = 'scan-1'
                RootPath             = 'D:\data'
                ScanState            = $script:SapwoodScanState_Completed
                ScanStartedUtcTicks  = $started.Ticks
                ScanFinishedUtcTicks = $started.Ticks
                SavedUtcTicks        = $started.Ticks
                ScanIdentity         = 'host'
                AllocationCapability = 'Unavailable'
            }

            $fileBytes = [System.IO.File]::ReadAllBytes($path)
            $fileBytes[0] | Should -Be 0xEF
            $fileBytes[1] | Should -Be 0xBB
            $fileBytes[2] | Should -Be 0xBF

            $text = [System.IO.File]::ReadAllText($path, [System.Text.UTF8Encoding]::new($true))
            $text.Contains("`n") | Should -Be $true
            $text -notmatch "(?<!\r)`n" | Should -Be $true
            $text.Contains("'-old") | Should -Be $false
            $text.Contains('-old,42,') | Should -Be $true
            $text.Contains('-old\leaf,') | Should -Be $true
            $text.Contains('"a,b""c"') | Should -Be $true
            $text.Contains('# SapwoodSnapshot: 1') | Should -Be $true
            $text.Contains('# Folders') | Should -Be $true
            $text.Contains('# Extensions') | Should -Be $true
            $text.Contains('# AgeBucketDays: 30,365,1095') | Should -Be $true
            $text.Contains('# AgeFutureToleranceDays: 1') | Should -Be $true
            $text.Contains('(none),1,1') | Should -Be $true
            $text.Contains('.txt,10,2') | Should -Be $true
            $text.Contains('.,') | Should -Be $true
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Read-SapwoodSnapshotFile' {
    It 'round-trips a snapshot written by Write-SapwoodSnapshotFile' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapRead_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $model = New-SapwoodCompactModel -RootFolderName 'D:\data'
            $oldIndex = AddFolder -Model $model -Name '-old' -ParentIndex 0
            $quotedIndex = AddFolder -Model $model -Name 'a,b"c' -ParentIndex 0
            $nestedIndex = AddFolder -Model $model -Name 'leaf' -ParentIndex $oldIndex
            $model.FolderSubtreeLogicalBytes[$oldIndex] = [long]42
            $model.FolderOwnLogicalBytes[$oldIndex] = [long]9
            $model.FolderOwnFileCounts[$oldIndex] = 3
            $model.FolderSubtreeFolderCounts[$oldIndex] = 1
            $model.FolderAgeSubtreeBytes0[$oldIndex] = [long]1
            $model.FolderAgeSubtreeBytes1[$oldIndex] = [long]2
            $model.FolderAgeSubtreeBytes2[$oldIndex] = [long]3
            $model.FolderAgeSubtreeBytes3[$oldIndex] = [long]4
            $model.FolderAgeSubtreeBytesUnknown[$oldIndex] = [long]5
            $model.FolderStatusBytes[$quotedIndex] = [byte]1
            $model.FolderSubtreeNewestUtcTicks[$nestedIndex] = [long]7

            $bytes = [System.Collections.Generic.Dictionary[string, long]]::new()
            $bytes['.txt'] = [long]10
            $bytes['(none)'] = [long]1
            $counts = [System.Collections.Generic.Dictionary[string, int]]::new()
            $counts['.txt'] = 2
            $counts['(none)'] = 1

            $started = [DateTime]::new(2024, 6, 1, 12, 0, 0, [DateTimeKind]::Utc)
            $path = Join-Path $tempDir 'sample.fsnap'
            Write-SapwoodSnapshotFile -Path $path -Model $model -ExtensionRollup @{
                Bytes     = $bytes
                Counts    = $counts
                Truncated = $true
            } -Metadata @{
                ScanId               = 'scan-1'
                RootPath             = 'D:\data'
                ScanState            = $script:SapwoodScanState_Completed
                PartialResults       = $false
                ScanStartedUtcTicks  = $started.Ticks
                ScanFinishedUtcTicks = $started.Ticks
                SavedUtcTicks        = $started.Ticks
                ScanIdentity         = 'host'
                AllocationCapability = 'Unavailable'
                ExtensionTruncated   = $true
            }

            $snapshot = Read-SapwoodSnapshotFile -Path $path
            $snapshot.SapwoodSnapshot | Should -Be '1'
            $snapshot.RootPath | Should -Be 'D:\data'
            $snapshot.PartialResults | Should -Be $false
            $snapshot.ExtensionTruncated | Should -Be $true
            $snapshot.ScanId | Should -Be 'scan-1'
            $snapshot.ScanIdentity | Should -Be 'host'
            $snapshot.AllocationCapability | Should -Be 'Unavailable'

            $folders = @($snapshot.Folders)
            $folders.Count | Should -Be 4
            $folders[0].RelativePath | Should -Be '.'
            $folders[1].RelativePath | Should -Be '-old'
            $folders[1].SubtreeLogicalBytes | Should -Be ([long]42)
            $folders[1].SubtreeFolderCount | Should -Be ([long]1)
            $folders[1].OwnLogicalBytes | Should -Be ([long]9)
            $folders[1].OwnFileCount | Should -Be ([long]3)
            $folders[1].Age0Bytes | Should -Be ([long]1)
            $folders[1].Age1Bytes | Should -Be ([long]2)
            $folders[1].Age2Bytes | Should -Be ([long]3)
            $folders[1].Age3Bytes | Should -Be ([long]4)
            $folders[1].AgeUnknownBytes | Should -Be ([long]5)
            $folders[1].Status | Should -Be ''
            $folders[2].RelativePath | Should -Be 'a,b"c'
            $folders[2].Status | Should -Be '0x01'
            $folders[3].RelativePath | Should -Be '-old\leaf'
            $folders[3].NewestWriteUtcTicks | Should -Be ([long]7)

            $extensions = @($snapshot.Extensions)
            $extensions.Count | Should -Be 2
            $extensions[0].Extension | Should -Be '(none)'
            $extensions[0].LogicalBytes | Should -Be ([long]1)
            $extensions[0].FileCount | Should -Be ([long]1)
            $extensions[1].Extension | Should -Be '.txt'
            $extensions[1].LogicalBytes | Should -Be ([long]10)
            $extensions[1].FileCount | Should -Be ([long]2)
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'keeps commas, doubled quotes, and CRLF inside a quoted cell' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapRfc_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'quoted.fsnap'
            $body = @(
                '# SapwoodSnapshot: 1'
                '# RootPath: D:\data'
                '# PartialResults: false'
                '# Folders'
            ) -join "`r`n"
            $body += "`r`n"
            $body += '"' + 'a,b""c' + "`r`n" + 'line",1,2,3,4,5,6,7,8,9,10,11,0x01' + "`r`n"
            $body += "# Extensions`r`n"
            $body += '"(none)",1,1' + "`r`n"
            [System.IO.File]::WriteAllText($path, $body, [System.Text.UTF8Encoding]::new($true))

            $snapshot = Read-SapwoodSnapshotFile -Path $path
            $folders = @($snapshot.Folders)
            $folders.Count | Should -Be 1
            $folders[0].RelativePath | Should -Be ("a,b`"c" + "`r`n" + 'line')
            $folders[0].SubtreeLogicalBytes | Should -Be ([long]1)
            $folders[0].Status | Should -Be '0x01'
            @($snapshot.Extensions)[0].Extension | Should -Be '(none)'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'rejects version 2' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapV2_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'v2.fsnap'
            $body = "# SapwoodSnapshot: 2`r`n# Folders`r`n.,0,0,0,0,0,0,0,0,0,0,0,`r`n# Extensions`r`n"
            [System.IO.File]::WriteAllText($path, $body, [System.Text.UTF8Encoding]::new($true))
            { Read-SapwoodSnapshotFile -Path $path } | Should -Throw "*Unsupported SapwoodSnapshot version '2'*"
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'rejects a missing SapwoodSnapshot version' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapNoVer_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'nover.fsnap'
            $body = "# ScanId: x`r`n# Folders`r`n.,0,0,0,0,0,0,0,0,0,0,0,`r`n# Extensions`r`n"
            [System.IO.File]::WriteAllText($path, $body, [System.Text.UTF8Encoding]::new($true))
            { Read-SapwoodSnapshotFile -Path $path } | Should -Throw '*missing SapwoodSnapshot version*'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'rejects a folder row with 12 columns and names the line' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapCols_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'cols.fsnap'
            $body = "# SapwoodSnapshot: 1`r`n# Folders`r`n.,0,0,0,0,0,0,0,0,0,0,0`r`n# Extensions`r`n"
            [System.IO.File]::WriteAllText($path, $body, [System.Text.UTF8Encoding]::new($true))
            { Read-SapwoodSnapshotFile -Path $path } | Should -Throw '*Folder row on line 3 has 12 columns*'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'rejects an unterminated quote with the line number' {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ('SapwoodSnapQuote_' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        try {
            $path = Join-Path $tempDir 'quote.fsnap'
            $body = "# SapwoodSnapshot: 1`r`n# Folders`r`n`"abc,0,0,0,0,0,0,0,0,0,0,0,`r`n# Extensions`r`n"
            [System.IO.File]::WriteAllText($path, $body, [System.Text.UTF8Encoding]::new($true))
            { Read-SapwoodSnapshotFile -Path $path } | Should -Throw '*Unterminated quote on line 3*'
        }
        finally {
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
