#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The Send to Kindle package asks Amazon for a new download link on each run
# (#732). The real script blocks run here, with the web, the registry and the
# installer mocked.

Describe 'Send to Kindle package' -Tag 'Light', 'Bundle' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
        $package = & (Get-Module MarkMichaelis.ScoopBucket) { param($p) Get-BundlePackageObjects -BundlePath $p } (Join-Path $PSScriptRoot 'ClientBasePackages.ps1') |
            Where-Object Name -EQ 'Send to Kindle'
        # Rebuilt here, so that they see this file's mocks.
        $script:install = [scriptblock]::Create([string]$package.CustomInstallScript)
        $script:uninstall = [scriptblock]::Create([string]$package.CustomUninstallScript)
        $script:verify = [scriptblock]::Create([string]$package.VerifyScript)
        $script:updateMode = $package.UpdateMode
        # Only Windows has this command.
        if (-not (Get-Command Get-AuthenticodeSignature -ErrorAction Ignore)) { function Get-AuthenticodeSignature { param($LiteralPath) } }
        $script:savedTemp = $env:TEMP
    }
    AfterAll { $env:TEMP = $script:savedTemp }
    BeforeEach {
        $env:TEMP = Join-Path $TestDrive ([guid]::NewGuid())
        $null = New-Item -ItemType Directory $env:TEMP
        $script:installed = $null
        $script:newest = '1.1.1.260'
        $script:exitCode = 0
        $script:works = $true
        $script:signer = 'CN=Amazon.com Services LLC, OU=Amazon Books, O=Amazon.com Services LLC, L=Seattle, S=Washington, C=US'
        $script:signature = 'Valid'
        $script:link = 'https://files.example/SendToKindle.exe?X-Amz-Signature=secret'

        Mock Get-ItemProperty {
            if ($script:installed) {
                [pscustomobject]@{ DisplayVersion = $script:installed; UninstallString = '"C:\Program Files (x86)\Amazon\SendToKindle\uninstall.exe"' }
            }
        }
        Mock Get-Process { }
        Mock Start-Sleep { }
        Mock Invoke-WebRequest { if ($OutFile) { Set-Content -LiteralPath $OutFile 'installer' } }
        Mock Invoke-RestMethod { [pscustomobject]@{ downloadUrl = $script:link } }
        Mock Get-AuthenticodeSignature {
            [pscustomobject]@{ Status = $script:signature; SignerCertificate = [pscustomobject]@{ Subject = $script:signer } }
        }
        Mock Get-Item { [pscustomobject]@{ VersionInfo = [pscustomobject]@{ FileVersion = $script:newest } } }
        Mock Start-Process {
            if ($FilePath -like '*uninstall.exe') { $script:installed = $null } elseif ($script:works) { $script:installed = $script:newest }
            [pscustomobject]@{ ExitCode = $script:exitCode }
        }
    }

    It 'asks Amazon for the link, installs silently, verifies, and deletes the download' {
        & $script:verify | Should -BeFalse
        & $script:install
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { "$Uri" -eq 'https://www.amazon.com/sendtokindle/download/pc' }
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly -ParameterFilter { $OutFile -and "$Uri" -eq $script:link }
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $ArgumentList -eq '/S' -and $Wait }
        & $script:verify | Should -BeTrue
        Get-ChildItem -LiteralPath $env:TEMP | Should -BeNullOrEmpty
    }

    It 'updates by running the same steps again' {
        $script:updateMode | Should -Be 'Reinstall'
    }

    It 'installs a newer version over an older one' {
        $script:installed = '1.1.1.250'
        & $script:install
        $script:installed | Should -Be '1.1.1.260'
    }

    It 'runs no installer when the newest version is already here' {
        $script:installed = '1.1.1.260'
        & $script:install
        Should -Invoke Start-Process -Times 0 -Exactly
        Get-ChildItem -LiteralPath $env:TEMP | Should -BeNullOrEmpty
    }

    It 'does not replace a Send to Kindle that is running' {
        $script:installed = '1.1.1.250'
        Mock Get-Process { [pscustomobject]@{ Name = 'SendToKindle' } }
        { & $script:install } | Should -Throw '*is running*'
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'fails when Amazon gives no link' {
        $script:link = $null
        { & $script:install } | Should -Throw '*gave no download link*'
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'never runs a file that Amazon did not sign (<Status>, <Signer>)' -ForEach @(
        @{ Status = 'NotSigned'; Signer = $null }
        @{ Status = 'HashMismatch'; Signer = 'CN=Amazon.com Services LLC, O=Amazon.com Services LLC, C=US' }
        @{ Status = 'Valid'; Signer = 'CN=Someone Else, O=Someone Else, C=US' }
        @{ Status = 'Valid'; Signer = 'CN="Amazon.com Services LLC, O=Amazon.com Services LLC, C=US", O=Someone Else, C=US' }
    ) {
        $script:signature = $Status
        $script:signer = $Signer
        { & $script:install } | Should -Throw '*not signed by Amazon*'
        Should -Invoke Start-Process -Times 0 -Exactly
        Get-ChildItem -LiteralPath $env:TEMP | Should -BeNullOrEmpty
    }

    It 'accepts exit code 1223 when the new version is there' {
        $script:exitCode = 1223
        & $script:install
        $script:installed | Should -Be '1.1.1.260'
    }

    It 'fails when the new version is not there after exit code <_>' -ForEach 0, 2, 1223 {
        $script:installed = '1.1.1.250'
        $script:works = $false
        $script:exitCode = $_
        { & $script:install } | Should -Throw "*was not installed*exited with code $_*"
        Get-ChildItem -LiteralPath $env:TEMP | Should -BeNullOrEmpty
    }

    It 'uninstalls silently with the program''s own uninstaller' {
        $script:installed = '1.1.1.260'
        & $script:uninstall
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'C:\Program Files (x86)\Amazon\SendToKindle\uninstall.exe' -and $ArgumentList -eq '/S' -and $Wait
        }
        & $script:verify | Should -BeFalse
    }

    It 'uninstalls nothing when it is not installed' {
        & $script:uninstall
        Should -Invoke Start-Process -Times 0 -Exactly
    }

    It 'waits for an uninstaller that continues in the background' {
        $script:installed = '1.1.1.260'
        Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        Mock Start-Sleep { $script:installed = $null }
        & $script:uninstall
        Should -Invoke Start-Sleep -Times 1 -Exactly
    }

    It 'fails when the uninstaller leaves the program' {
        $script:installed = '1.1.1.260'
        Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        { & $script:uninstall } | Should -Throw '*still installed*'
    }
}
