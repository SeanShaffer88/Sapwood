# Pester 5 evaluates a block's -Skip: during Discovery, before any BeforeAll has
# run, so the It below cannot call a function defined in one. The predicate is
# therefore computed here for Discovery and re-implemented by
# Test-SapwoodSigningIntegrationHostReady inside BeforeAll for the Run-phase call
# sites. Both copies check the same three conditions; the gate
# test_discovery_phase_calls_are_satisfiable keeps them from drifting.
$script:SapwoodSigningIntegrationHostReady = $IsWindows -and
    ([version]$PSVersionTable.PSVersion -ge [version]'7.4') -and
    [bool](Get-Command -Name New-SelfSignedCertificate -ErrorAction SilentlyContinue) -and
    ($env:GITHUB_ACTIONS -ne 'true')

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    $docPath = Join-Path $repoRoot 'docs/signing.md'

    $script:SapwoodSigningTestCertSubjectPrefix = 'CN=Sapwood-Pester-Test-'

    function Test-SapwoodSigningIntegrationHostReady {
        if (-not $IsWindows) {
            return $false
        }

        if ([version]$PSVersionTable.PSVersion -lt [version]'7.4') {
            return $false
        }

        if (-not (Get-Command -Name New-SelfSignedCertificate -ErrorAction SilentlyContinue)) {
            return $false
        }

        # Publishing to the Root store goes through certutil -addstore Root, which
        # raises a Windows security dialog. A hosted runner has nobody to click it
        # and the call hung until its timeout: CI reported "certutil -f -user
        # -addstore Root ...cer did not exit within 30 seconds". Skipped on GitHub
        # Actions, run everywhere else. See AUDIT.md finding F18.
        if ($env:GITHUB_ACTIONS -eq 'true') {
            return $false
        }

        return $true
    }

    function Get-SapwoodSigningTestPwshPath {
        $currentPwsh = Join-Path $PSHOME 'pwsh.exe'
        if ($PSVersionTable.PSEdition -eq 'Core' -and (Test-Path -LiteralPath $currentPwsh)) {
            return $currentPwsh
        }

        $programFilesPwsh = Join-Path ${env:ProgramFiles} 'PowerShell\7\pwsh.exe'
        if (Test-Path -LiteralPath $programFilesPwsh) {
            return $programFilesPwsh
        }

        return $null
    }

    function New-SapwoodSigningTestCodeSigningCertificate {
        $subject = "$script:SapwoodSigningTestCertSubjectPrefix$([guid]::NewGuid())"
        return New-SelfSignedCertificate `
            -Type CodeSigningCert `
            -Subject $subject `
            -CertStoreLocation Cert:\CurrentUser\My `
            -HashAlgorithm SHA256 `
            -KeyExportPolicy Exportable `
            -NotAfter (Get-Date).AddHours(2)
    }

    function Invoke-SapwoodSigningTestCertutil {
        param(
            [Parameter(Mandatory)]
            [string[]] $ArgumentList
        )

        $certutil = Join-Path $env:SystemRoot 'System32\certutil.exe'
        if (-not (Test-Path -LiteralPath $certutil)) {
            throw "certutil.exe was not found at $certutil"
        }

        # certutil inherits the caller console. On the orchestrator's console that
        # opens the root-install consent dialog. A windowless process still updates
        # the user root store and returns immediately.
        $quoted = foreach ($argument in $ArgumentList) {
            if ($argument -match '[\s"]') {
                '"' + ($argument -replace '"', '\"') + '"'
            }
            else {
                $argument
            }
        }
        $startInfo = New-Object System.Diagnostics.ProcessStartInfo
        $startInfo.FileName = $certutil
        $startInfo.Arguments = ($quoted -join ' ')
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        $process = [System.Diagnostics.Process]::Start($startInfo)
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(30000)) {
            try { $process.Kill() } catch { }
            throw "certutil $($ArgumentList -join ' ') did not exit within 30 seconds."
        }
        $process.WaitForExit()
        $output = $stdout.GetAwaiter().GetResult() + $stderr.GetAwaiter().GetResult()
        if ($process.ExitCode -ne 0) {
            throw "certutil $($ArgumentList -join ' ') exited $($process.ExitCode). $output"
        }
    }

    function Add-SapwoodSigningTestRootCertificate {
        param(
            [Parameter(Mandatory)]
            [System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate
        )

        # X509Store.Add on CurrentUser\Root opens a modal consent dialog. certutil
        # does too when it inherits a console. Invoke-SapwoodSigningTestCertutil
        # runs it windowless, which updates the protected-root list without prompting.
        $cerPath = Join-Path ([System.IO.Path]::GetTempPath()) ("Sapwood-SigningTest-{0}.cer" -f $Certificate.Thumbprint)
        try {
            [System.IO.File]::WriteAllBytes($cerPath, $Certificate.RawData)
            Invoke-SapwoodSigningTestCertutil -ArgumentList @('-f', '-user', '-addstore', 'Root', $cerPath)
        }
        finally {
            if (Test-Path -LiteralPath $cerPath) {
                Remove-Item -LiteralPath $cerPath -Force -ErrorAction SilentlyContinue
            }
        }
    }

    function Remove-SapwoodSigningTestRootCertificate {
        param(
            [Parameter(Mandatory)]
            [string] $Thumbprint
        )

        $normalized = ($Thumbprint -replace '\s', '').ToUpperInvariant()
        # certutil -delstore and X509Store.Remove both ask "Do you want to DELETE"
        # on an interactive desktop and block until someone clicks. The user root
        # store is this registry key; removing it drops the cert with no dialog.
        $regPath = "HKCU:\Software\Microsoft\SystemCertificates\Root\Certificates\$normalized"
        if (Test-Path -LiteralPath $regPath) {
            Remove-Item -LiteralPath $regPath -Force
        }
    }

    function Add-SapwoodSigningTestCertificateTrust {
        param(
            [Parameter(Mandatory)]
            [System.Security.Cryptography.X509Certificates.X509Certificate2] $Certificate
        )

        $store = New-Object System.Security.Cryptography.X509Certificates.X509Store(
            'TrustedPublisher',
            [System.Security.Cryptography.X509Certificates.StoreLocation]::CurrentUser
        )
        try {
            $store.Open([System.Security.Cryptography.X509Certificates.OpenFlags]::ReadWrite)
            $store.Add($Certificate)
        }
        finally {
            $store.Close()
        }

        Add-SapwoodSigningTestRootCertificate -Certificate $Certificate
    }

    function Remove-SapwoodSigningTestCertificateByThumbprint {
        param(
            [Parameter(Mandatory)]
            [string] $Thumbprint
        )

        foreach ($location in @('My', 'TrustedPublisher', 'Root')) {
            $path = "Cert:\CurrentUser\$location\$Thumbprint"
            if (-not (Test-Path -LiteralPath $path)) {
                continue
            }

            if ($location -eq 'Root') {
                Remove-SapwoodSigningTestRootCertificate -Thumbprint $Thumbprint
                continue
            }

            Remove-Item -LiteralPath $path -Force
        }
    }

    function Remove-SapwoodSigningTestCertificates {
        foreach ($location in @('My', 'TrustedPublisher', 'Root')) {
            $searchPath = "Cert:\CurrentUser\$location"
            Get-ChildItem -Path $searchPath -ErrorAction SilentlyContinue |
                Where-Object { $_.Subject -like "$script:SapwoodSigningTestCertSubjectPrefix*" } |
                ForEach-Object {
                    Remove-SapwoodSigningTestCertificateByThumbprint -Thumbprint $_.Thumbprint
                }
        }
    }
}

Describe 'Signing documentation' {
    It 'exists at docs/signing.md' {
        Test-Path -LiteralPath $docPath | Should -Be $true
    }

    It 'includes Sign section' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?m)^##\s+Sign\s*$'
    }

    It 'includes Verify section' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?m)^##\s+Verify\s*$'
    }

    It 'includes AllSigned section' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?m)^##\s+AllSigned\s*$'
    }

    It 'documents Set-AuthenticodeSignature' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'Set-AuthenticodeSignature'
    }

    It 'documents Get-AuthenticodeSignature verification' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match 'Get-AuthenticodeSignature'
    }

    It 'documents thumbprint publication' {
        $text = Get-Content -LiteralPath $docPath -Raw
        $text | Should -Match '(?i)thumbprint'
    }

    It 'states the script does not self-modify at runtime' {
        $plain = (Get-Content -LiteralPath $docPath -Raw) -replace '\*', ''
        $plain | Should -Match '(?i)does not sign itself'
        $plain | Should -Match '(?i)does not write to its own path'
    }
}

# AllSigned integration (Windows only):
# 1. Create a short-lived self-signed code-signing cert in CurrentUser\My.
# 2. Copy Sapwood.ps1 to a temp file and sign with Set-AuthenticodeSignature (SHA-256).
# 3. Trust the test publisher in CurrentUser\TrustedPublisher and CurrentUser\Root (self-signed chain).
#    Root is added with certutil -f (no install dialog). Cleanup deletes the root registry key (no delete dialog).
# 4. Run pwsh -ExecutionPolicy AllSigned -File on the signed copy (headless smoke; no GUI).
# 5. Remove only certs whose subject matches Sapwood-Pester-Test-* from My, TrustedPublisher, and Root.

Describe 'AllSigned execution policy with test code-signing certificate' {
    BeforeAll {
        if (-not (Test-SapwoodSigningIntegrationHostReady)) {
            return
        }

        Remove-SapwoodSigningTestCertificates
    }

    AfterAll {
        if (-not (Test-SapwoodSigningIntegrationHostReady)) {
            return
        }

        Remove-SapwoodSigningTestCertificates
    }

    It 'runs a signed Sapwood.ps1 copy under AllSigned without breaking the signature' -Skip:(-not $script:SapwoodSigningIntegrationHostReady) {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $sourceScript = Join-Path $repoRoot 'Sapwood.ps1'
        $scanRoot = Join-Path $PSScriptRoot 'fixtures\standard-tree\tree'
        $pwshPath = Get-SapwoodSigningTestPwshPath

        Test-Path -LiteralPath $sourceScript | Should -Be $true
        Test-Path -LiteralPath $scanRoot | Should -Be $true
        $pwshPath | Should -Not -BeNullOrEmpty

        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("Sapwood-SigningTest-{0}" -f [guid]::NewGuid())
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        $signedScript = Join-Path $tempDir 'Sapwood.ps1'

        $cert = $null
        try {
            Copy-Item -LiteralPath $sourceScript -Destination $signedScript -Force

            $cert = New-SapwoodSigningTestCodeSigningCertificate
            Add-SapwoodSigningTestCertificateTrust -Certificate $cert

            $signature = Set-AuthenticodeSignature `
                -FilePath $signedScript `
                -Certificate $cert `
                -HashAlgorithm SHA256
            $signature.Status | Should -Be 'Valid'

            $verify = Get-AuthenticodeSignature -FilePath $signedScript
            $verify.Status | Should -Be 'Valid'

            $argumentList = @(
                '-NoProfile'
                '-ExecutionPolicy'
                'AllSigned'
                '-File'
                $signedScript
                '-Headless'
                '-RootPath'
                $scanRoot
            )

            $process = Start-Process `
                -FilePath $pwshPath `
                -ArgumentList $argumentList `
                -Wait `
                -PassThru `
                -NoNewWindow

            $process.ExitCode | Should -Be 0
        }
        finally {
            try {
                if ($null -ne $cert -and -not [string]::IsNullOrWhiteSpace($cert.Thumbprint)) {
                    Remove-SapwoodSigningTestCertificateByThumbprint -Thumbprint $cert.Thumbprint
                }
            }
            finally {
                if (Test-Path -LiteralPath $tempDir) {
                    Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}
