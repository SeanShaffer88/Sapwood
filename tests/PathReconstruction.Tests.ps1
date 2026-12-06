BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    . (Join-Path $repoRoot 'Sapwood.ps1')
}

Describe 'Get-FolderPath local drive paths' {
    It 'returns the scan root path for folder index 0' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\Projects\ScanRoot'
        Get-FolderPath -Model $model -Index 0 | Should -Be 'C:\Projects\ScanRoot'
    }

    It 'reconstructs nested folder paths under a drive root' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\Scan'
        $docs = AddFolder -Model $model -Name 'docs' -ParentIndex 0
        $nested = AddFolder -Model $model -Name 'api' -ParentIndex $docs

        Get-FolderPath -Model $model -Index $docs | Should -Be 'C:\Scan\docs'
        Get-FolderPath -Model $model -Index $nested | Should -Be 'C:\Scan\docs\api'
    }

    It 'joins correctly when the scan root ends with a backslash' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\Scan\'
        $child = AddFolder -Model $model -Name 'data' -ParentIndex 0

        Get-FolderPath -Model $model -Index $child | Should -Be 'C:\Scan\data'
    }

    It 'joins correctly when the scan root is a drive root path' {
        $model = New-SapwoodCompactModel -RootFolderName 'D:\'
        $child = AddFolder -Model $model -Name 'logs' -ParentIndex 0

        Get-FolderPath -Model $model -Index $child | Should -Be 'D:\logs'
    }
}

Describe 'Get-FolderPath UNC paths' {
    It 'reconstructs paths under a UNC scan root' {
        $model = New-SapwoodCompactModel -RootFolderName '\\fileserver\share\root'
        $child = AddFolder -Model $model -Name 'incoming' -ParentIndex 0
        $nested = AddFolder -Model $model -Name '2026' -ParentIndex $child

        Get-FolderPath -Model $model -Index $child | Should -Be '\\fileserver\share\root\incoming'
        Get-FolderPath -Model $model -Index $nested | Should -Be '\\fileserver\share\root\incoming\2026'
    }

    It 'reconstructs paths under an extended UNC scan root' {
        $model = New-SapwoodCompactModel -RootFolderName '\\?\UNC\server\share\data'
        $child = AddFolder -Model $model -Name 'exports' -ParentIndex 0

        Get-FolderPath -Model $model -Index $child | Should -Be '\\?\UNC\server\share\data\exports'
    }
}

Describe 'Get-FolderPath Unicode segments' {
    It 'preserves Unicode folder names in reconstructed paths' {
        $unicodeSegment = [char]0x6D66 + [char]0x6751
        $model = New-SapwoodCompactModel -RootFolderName 'C:\Data'
        $child = AddFolder -Model $model -Name $unicodeSegment -ParentIndex 0

        Get-FolderPath -Model $model -Index $child | Should -Be ('C:\Data\' + $unicodeSegment)
    }
}

Describe 'Get-FilePath' {
    It 'reconstructs file paths from parent folder indices' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\Repo'
        $src = AddFolder -Model $model -Name 'src' -ParentIndex 0
        $ticks = 1L
        $fileIndex = AddFile -Model $model -Name 'app.ps1' -ParentFolderIndex $src `
            -LogicalBytes 10L -UtcTicks $ticks -Flags 0

        Get-FilePath -Model $model -FileIndex $fileIndex | Should -Be 'C:\Repo\src\app.ps1'
    }

    It 'includes Unicode file names' {
        $fileName = 'readme-' + [char]0x00E9 + '.txt'
        $model = New-SapwoodCompactModel -RootFolderName '\\server\share\docs'
        $ticks = 1L
        $fileIndex = AddFile -Model $model -Name $fileName -ParentFolderIndex 0 `
            -LogicalBytes 1L -UtcTicks $ticks -Flags 0

        Get-FilePath -Model $model -FileIndex $fileIndex | Should -Be ('\\server\share\docs\' + $fileName)
    }

    It 'rejects invalid folder and file indices' {
        $model = New-SapwoodCompactModel -RootFolderName 'C:\x'
        { Get-FolderPath -Model $model -Index 3 } | Should -Throw '*out of range*'
        { Get-FilePath -Model $model -FileIndex 0 } | Should -Throw '*out of range*'
    }
}
