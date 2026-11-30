#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    The 'Az PowerShell module' companion of PowerShellCore and
    PowerShellCorePreview (#582).

.DESCRIPTION
    Az installs for all users into PowerShell 7's all-users module folder,
    $env:ProgramFiles\PowerShell\Modules, which 7 and 7-preview share. Windows
    PowerShell 5.1 is deliberately not a target (owner's call, #582).

    Light tests run the package's own scripts with ProgramFiles redirected to
    TestDrive and the gallery mocked, so nothing is downloaded or installed.
    The Install test runs the real install twice on this machine (elevated,
    local only): the second run must rewrite nothing.
#>

BeforeDiscovery {
    $script:Elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

BeforeAll {
    $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    # Unload any other copy (a profile or another clone may have loaded one),
    # so this file's copy is the only one and Mock -ModuleName resolves to it.
    Get-Module MarkMichaelis.ScoopBucket | Remove-Module -Force
    $imported = if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force -PassThru } else { Import-Module MarkMichaelis.ScoopBucket -Force -PassThru }
    # -PassThru also returns the nested class modules; keep the module itself.
    $script:M = @($imported | Where-Object Name -EQ 'MarkMichaelis.ScoopBucket')[0]
    $script:Package = & $script:M {
        param($bundle) Get-BundlePackageObjects -BundlePath $bundle | Where-Object Name -EQ 'Az PowerShell module'
    } (Join-Path $PSScriptRoot 'PowerShell.ps1')

    # A complete install has Az.psd1 in its version folder; -Partial leaves it
    # out, as an interrupted install would.
    function script:Add-Az([string]$Version, [string]$Root = 'PowerShell\Modules', [switch]$Partial) {
        $dir = Join-Path $env:ProgramFiles "$Root\Az\$Version"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        if (-not $Partial) { Set-Content -LiteralPath (Join-Path $dir 'Az.psd1') -Value '@{}' }
    }
}

Describe 'PowerShell bundle: Az PowerShell module declaration (#582)' -Tag 'Light', 'Bundle' {

    It 'is declared once, as a machine-wide custom install that is on by default' {
        @($script:Package).Count | Should -Be 1
        $script:Package.Installer | Should -Be 'custom'
        $script:Package.Scope | Should -Not -Be 'user' -Because 'Az installs for all users'
        $script:Package.Default | Should -BeTrue -Because 'owner''s call (#582): on by default, as it was inside PowerShellSetup.ps1'
        $script:Package.VerifyScript | Should -Not -BeNullOrEmpty
        $script:Package.PostUpdateScript | Should -Not -BeNullOrEmpty
    }
}

Describe 'PowerShell bundle: Az PowerShell module install (#582)' -Tag 'Light', 'Bundle' {

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-Module { [pscustomobject]@{ Name = 'Az'; Version = '17.0.0' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-Module { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Host { }
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'refuses to install unelevated when Az is missing, naming the fix' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $false }
        { & $script:Package.CustomInstallScript $script:Package } | Should -Throw '*elevated*'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 0 -Exactly
    }

    It 'succeeds unelevated when Az is already current: nothing to do is not a failure' {
        # Az is on by default under PowerShellCore, so a normal-window
        # Install-Package must not mark a current Az Failed.
        Add-Az '17.0.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $false }
        { & $script:Package.CustomInstallScript $script:Package } | Should -Not -Throw
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 0 -Exactly
    }

    It 'keeps an installed Az and warns when the gallery cannot be reached' {
        Add-Az '17.0.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-Module { throw 'offline' }
        { & $script:Package.CustomInstallScript $script:Package 3>$null } | Should -Not -Throw
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 0 -Exactly
    }

    It 'fails when the gallery cannot be reached and Az is missing' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-Module { throw 'offline' }
        { & $script:Package.CustomInstallScript $script:Package } | Should -Throw '*offline*'
    }

    It 'fails when Install-Module fails' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-Module { throw 'gallery refused' }
        { & $script:Package.CustomInstallScript $script:Package } | Should -Throw '*gallery refused*'
    }

    It 'repairs a partial install: a version folder without Az.psd1 does not count' {
        Add-Az '17.0.0' -Partial
        & $script:Package.CustomInstallScript $script:Package
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 1 -Exactly
    }

    It 'installs the gallery''s Az for all users when none is installed' {
        & $script:Package.CustomInstallScript $script:Package
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Az' -and $Scope -eq 'AllUsers' -and $RequiredVersion -eq '17.0.0' -and $Repository -eq 'PSGallery'
        }
    }

    It 'installs when the gallery has a newer Az than the newest installed' {
        Add-Az '16.1.0'
        & $script:Package.CustomInstallScript $script:Package
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 1 -Exactly
    }

    It 'installs nothing when the newest installed Az is current (twice-runnable)' {
        # 9.0.0 sorts after 17.0.0 as a string, so this fails if the gate stops comparing versions.
        Add-Az '17.0.0'; Add-Az '9.0.0'
        & $script:Package.CustomInstallScript $script:Package
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 0 -Exactly
    }

    It 'ignores Windows PowerShell 5.1''s folder: Az there does not count as installed' {
        Add-Az '17.0.0' 'WindowsPowerShell\Modules'
        & $script:Package.CustomInstallScript $script:Package
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-Module -Times 1 -Exactly
    }
}

Describe 'PowerShell bundle: Az PowerShell module VerifyScript (#582)' -Tag 'Light', 'Bundle' {

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'is false when Az is not in PowerShell 7''s all-users folder' {
        & $script:Package.VerifyScript $script:Package | Should -BeFalse
    }

    It 'is false when Az is only in Windows PowerShell 5.1''s folder' {
        Add-Az '17.0.0' 'WindowsPowerShell\Modules'
        & $script:Package.VerifyScript $script:Package | Should -BeFalse
    }

    It 'is false when PowerShell 7''s Az folder holds only a partial install' {
        Add-Az '17.0.0' -Partial
        & $script:Package.VerifyScript $script:Package | Should -BeFalse
    }

    It 'is true when Az is in PowerShell 7''s all-users folder' {
        Add-Az '17.0.0'
        & $script:Package.VerifyScript $script:Package | Should -BeTrue
    }
}

Describe 'PowerShell bundle: Az PowerShell module update gates (#582)' -Tag 'Light', 'Bundle' {

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        # Stand-in package: records whether the update reran the install.
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $calls = $script:Calls
        $script:Fake = [pscustomobject]@{ Name = 'Az PowerShell module'; CustomInstallScript = { $calls.Add('install') }.GetNewClosure() }
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'updates nothing when Az is not installed (deselected or never installed)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        & $script:Package.PostUpdateScript $script:Fake
        $script:Calls | Should -HaveCount 0 -Because 'Update-Package must not install Az on a machine that does not have it'
    }

    It 'warns instead of failing when an update runs unelevated' {
        Add-Az '17.0.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $false }
        { & $script:Package.PostUpdateScript $script:Fake 3>$null } | Should -Not -Throw
        $script:Calls | Should -HaveCount 0
    }

    It 'reruns the install when Az is installed and the session is elevated' {
        Add-Az '17.0.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        & $script:Package.PostUpdateScript $script:Fake
        $script:Calls | Should -Be @('install')
    }
}

Describe 'PowerShell bundle: Az PowerShell module real install (#582)' -Tag 'Install' {

    It 'installs Az for PowerShell 7, and a second run rewrites nothing' -Skip:(-not $script:Elevated) {
        & $script:Package.CustomInstallScript $script:Package
        & $script:Package.VerifyScript $script:Package | Should -BeTrue

        # Install-Module -Force over the same version rewrites the files, so a
        # missing version gate shows up as new timestamps, not new folders.
        $manifests = Get-ChildItem (Join-Path $env:ProgramFiles 'PowerShell\Modules\Az') -Recurse -Filter 'Az.psd1'
        $before = $manifests | ForEach-Object { "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)" }
        & $script:Package.CustomInstallScript $script:Package
        $after = $manifests | ForEach-Object { $_.Refresh(); "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)" }
        $after | Should -Be $before -Because 'a re-run installs nothing when Az is current'
    }
}
