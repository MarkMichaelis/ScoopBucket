#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    The 'Az PowerShell module' companion of PowerShellCore and
    PowerShellCorePreview (#582).

.DESCRIPTION
    Az installs for all users into every PowerShell host on the machine:
    PowerShell 7 (7 and 7-preview share $env:ProgramFiles\PowerShell\Modules)
    and Windows PowerShell 5.1 ($env:ProgramFiles\WindowsPowerShell\Modules).

    Light tests check the declaration and run VerifyScript with ProgramFiles
    redirected to TestDrive. The Install test runs the real install twice on
    this machine (elevated, local only): the second run must download nothing.
#>

BeforeDiscovery {
    $script:Elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

BeforeAll {
    $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }
    $script:M = Get-Module MarkMichaelis.ScoopBucket
    $script:Package = & $script:M {
        param($bundle) Get-BundlePackageObjects -BundlePath $bundle | Where-Object Name -EQ 'Az PowerShell module'
    } (Join-Path $PSScriptRoot 'PowerShell.ps1')
}

Describe 'PowerShell bundle: Az PowerShell module declaration (#582)' -Tag 'Light', 'Bundle' {

    It 'is declared once, as a machine-wide custom install that is on by default' {
        @($script:Package).Count | Should -Be 1
        $script:Package.Installer | Should -Be 'custom'
        $script:Package.Scope | Should -Not -Be 'user' -Because 'Az installs for all users'
        $script:Package.Default | Should -BeTrue -Because 'owner''s call (#582): on by default, as it was inside PowerShellSetup.ps1'
        $script:Package.VerifyScript | Should -Not -BeNullOrEmpty
    }

    It 'installs with -Scope AllUsers and refuses to run unelevated' {
        $text = $script:Package.CustomInstallScript.ToString()
        $text | Should -Match '-Scope\s+AllUsers'
        $text | Should -Match 'Test-IsElevated'
    }

    It 'targets both PowerShell 7 and Windows PowerShell 5.1' {
        $text = $script:Package.CustomInstallScript.ToString()
        $text | Should -Match 'PowerShell\\7\\pwsh\.exe'
        $text | Should -Match 'WindowsPowerShell\\v1\.0\\powershell\.exe'
    }
}

Describe 'PowerShell bundle: Az PowerShell module VerifyScript (#582)' -Tag 'Light', 'Bundle' {

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'is false when Az is in neither all-users module folder' {
        & $script:Package.VerifyScript $script:Package | Should -BeFalse
    }

    It 'is false when Az is only in the PowerShell 7 folder' {
        New-Item -ItemType Directory -Path (Join-Path $env:ProgramFiles 'PowerShell\Modules\Az\14.0.0') -Force | Out-Null
        & $script:Package.VerifyScript $script:Package | Should -BeFalse -Because 'Windows PowerShell 5.1 ships with Windows and must get Az too'
    }

    It 'is true when Az is in both all-users module folders' {
        foreach ($f in 'PowerShell\Modules\Az\14.0.0', 'WindowsPowerShell\Modules\Az\14.0.0') {
            New-Item -ItemType Directory -Path (Join-Path $env:ProgramFiles $f) -Force | Out-Null
        }
        & $script:Package.VerifyScript $script:Package | Should -BeTrue
    }
}

Describe 'PowerShell bundle: Az PowerShell module real install (#582)' -Tag 'Install' {

    It 'installs Az for every host, and a second run changes nothing' -Skip:(-not $script:Elevated) {
        & $script:Package.CustomInstallScript $script:Package
        & $script:Package.VerifyScript $script:Package | Should -BeTrue

        $folders = 'PowerShell\Modules\Az', 'WindowsPowerShell\Modules\Az' | ForEach-Object { Join-Path $env:ProgramFiles $_ }
        $before = $folders | ForEach-Object { @(Get-ChildItem $_ -Directory).Name -join ',' }
        & $script:Package.CustomInstallScript $script:Package
        $after = $folders | ForEach-Object { @(Get-ChildItem $_ -Directory).Name -join ',' }
        $after | Should -Be $before -Because 'a re-run installs nothing when Az is current'
    }
}
