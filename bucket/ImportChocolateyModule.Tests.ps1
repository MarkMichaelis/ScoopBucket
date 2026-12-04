#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Regression test for #593: Import-ChocolateyModule must work on
    PowerShell 7, which has no PackageManagement "Chocolatey" provider.

.DESCRIPTION
    It used to finish with `Set-PackageSource -ProviderName Chocolatey`,
    which throws "Unable to find package providers (Chocolatey)" there, so
    `scoop install MarkMichaelis/Chocolatey` was recorded as failed after
    Chocolatey itself had installed. Nothing uses that package source.

    A fake $env:ChocolateyInstall with an empty chocolateyInstaller.psm1
    stands in for a real install.
#>

BeforeAll {
    $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $scoopBucketPsd1 -Force
}

Describe 'Import-ChocolateyModule (#593)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:savedInstall = $env:ChocolateyInstall
        $script:chocoRoot = Join-Path $TestDrive 'chocolatey'
        New-Item -ItemType Directory -Path (Join-Path $script:chocoRoot 'helpers') -Force | Out-Null
        Set-Content -Path (Join-Path $script:chocoRoot 'helpers\chocolateyInstaller.psm1') -Value 'function Get-FakeChocolateyMarker { 1 }'
        $env:ChocolateyInstall = $script:chocoRoot
    }

    AfterEach {
        $env:ChocolateyInstall = $script:savedInstall
        Remove-Module chocolateyInstaller -ErrorAction SilentlyContinue
    }

    It 'imports Chocolatey''s installer module without a Chocolatey package provider' {
        Get-PackageProvider -ListAvailable -ErrorAction SilentlyContinue |
            Where-Object Name -eq 'Chocolatey' | Should -BeNullOrEmpty -Because 'this test needs a machine without the OneGet Chocolatey provider, like any PowerShell 7 host'

        # The module imports into the caller's (module) scope, so look there.
        $imported = InModuleScope MarkMichaelis.ScoopBucket {
            Import-ChocolateyModule
            [bool](Get-Command Get-FakeChocolateyMarker -ErrorAction SilentlyContinue)
        }

        $imported | Should -BeTrue
    }
}
