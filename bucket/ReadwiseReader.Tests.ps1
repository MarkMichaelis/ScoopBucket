#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The Readwise Reader package downloads its own installer (#734). The real
# script blocks run here, with the download and the installer mocked.

Describe 'Readwise Reader package' -Tag 'Light', 'Bundle' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
        $package = & (Get-Module MarkMichaelis.ScoopBucket) { param($p) Get-BundlePackageObjects -BundlePath $p } (Join-Path $PSScriptRoot 'ClientBasePackages.ps1') |
            Where-Object Name -EQ 'Readwise Reader'
        # Rebuilt here, so that they see this file's mocks.
        $script:install = [scriptblock]::Create($package.CustomInstallScript.ToString())
        $script:verify = [scriptblock]::Create($package.VerifyScript.ToString())
        # Only Windows has this command.
        if (-not (Get-Command Get-AppxPackage -ErrorAction Ignore)) { function Get-AppxPackage { param($Name) } }
        $script:savedLocal = $env:LOCALAPPDATA
        $script:savedTemp = $env:TEMP
    }
    AfterAll {
        $env:LOCALAPPDATA = $script:savedLocal
        $env:TEMP = $script:savedTemp
    }
    BeforeEach {
        $env:LOCALAPPDATA = Join-Path $TestDrive ([guid]::NewGuid())
        $env:TEMP = $TestDrive
        $script:exitCode = 0
        Mock Get-AppxPackage { }
        Mock Get-Process { }
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile 'installer' }
        Mock Start-Process {
            $null = New-Item -ItemType Directory -Force (Join-Path $env:LOCALAPPDATA 'Reader')
            Set-Content (Join-Path $env:LOCALAPPDATA 'Reader\uninstall.exe') 'x'
            [pscustomobject]@{ ExitCode = $script:exitCode }
        }
    }

    It 'installs silently, verifies, and deletes the download' {
        & $script:verify | Should -BeFalse
        & $script:install
        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $ArgumentList -eq '/S' -and $Wait }
        & $script:verify | Should -BeTrue
        Join-Path $TestDrive 'ReadwiseReader.exe' | Should -Not -Exist
    }

    It 'fails when the installer fails' {
        $script:exitCode = 2
        { & $script:install } | Should -Throw '*exited with code 2*'
    }

    It 'installs no second copy beside the old MSIX, and says what to do' {
        Mock Get-AppxPackage { [pscustomobject]@{ Name = 'Readwise.Reader' } }
        & $script:install 3>&1 | Should -Match 'Uninstall it in Settings'
        Should -Invoke Invoke-WebRequest -Times 0 -Exactly
        & $script:verify | Should -BeTrue
    }

    It 'does not replace a Reader that is running' {
        Mock Get-Process { [pscustomobject]@{ Path = Join-Path $env:LOCALAPPDATA 'Reader\Reader.exe' } }
        & $script:install 3>&1 | Should -Match 'is running'
        Should -Invoke Start-Process -Times 0 -Exactly
    }
}
