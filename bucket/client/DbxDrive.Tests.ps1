#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the owner's Dbx: drive set-up (#760).

.DESCRIPTION
    DbxDrive.ps1 runs in a child pwsh against a throwaway profile, a throwaway
    LOCALAPPDATA and a fake DbxProvider module, so nothing touches the real
    profile, the saved sign-ins or the network. The fake keeps its accounts in
    a JSON file and fails when asked to connect: an install must never sign in.
#>

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot 'DbxDrive.ps1'
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Owner = 'mark@intellitect.com'

    function Invoke-DbxDrive {
        param([string]$Data = 'data', [switch]$NoModule)
        $modules = if ($NoModule) { Join-Path $script:Root 'none' } else { Join-Path $script:Root 'modules' }
        $saved = @{ Data = $env:Data; LOCALAPPDATA = $env:LOCALAPPDATA; FAKE_DBX = $env:FAKE_DBX }
        $env:Data = $Data
        $env:LOCALAPPDATA = $script:Root
        $env:FAKE_DBX = $script:AccountPath
        try {
            # Set inside the child: pwsh adds the real user module folder to an
            # inherited PSModulePath, and the real DbxProvider may be there.
            $command = "`$env:PSModulePath = '$modules' + [IO.Path]::PathSeparator + (Join-Path `$PSHOME 'Modules'); " +
                "& '$($script:ScriptPath)' -ProfilePath '$($script:ProfilePath)'"
            $out = & $script:Pwsh -NoProfile -NonInteractive -Command $command *>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
        } finally {
            foreach ($name in $saved.Keys) { Set-Item -Path "env:$name" -Value $saved[$name] }
        }
    }
    function Set-FakeAccount([object[]]$Account) {
        foreach ($a in $Account) {
            if (-not $a.ContainsKey('RefreshToken')) { $a.RefreshToken = '****' }
            $a.AccountId = "dbid:$([array]::IndexOf($Account, $a))"
        }
        ConvertTo-Json @($Account) | Set-Content -LiteralPath $script:AccountPath
    }
    function Get-FakeDefault { (Get-Content -Raw $script:AccountPath | ConvertFrom-Json | Where-Object IsDefault).Email }
}

Describe 'Dbx drive set-up (#760)' -Tag 'Light' {

    BeforeEach {
        $script:Root = Join-Path $TestDrive ([guid]::NewGuid())
        $script:ProfilePath = Join-Path $script:Root 'profile.ps1'
        $script:AccountPath = Join-Path $script:Root 'accounts.json'
        $fake = Join-Path $script:Root 'modules/DbxProvider'
        New-Item -ItemType Directory -Path $fake, (Join-Path $script:Root 'none') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $fake 'DbxProvider.psm1') -Value @'
function Get-DropboxCredential { param([switch]$All) (Get-Content -Raw $env:FAKE_DBX | ConvertFrom-Json) | ForEach-Object { $_ } }
function Set-DropboxCredential {
    param([string]$Account, [switch]$SetDefault)
    $all = @(Get-DropboxCredential -All)
    $match = @($all | Where-Object { $_.AccountId -eq $Account -or $_.Email -eq $Account })
    if ($match.Count -ne 1) { Write-Error "'$Account' matches $($match.Count) stored accounts"; return }
    foreach ($a in $all) { $a.IsDefault = $a.AccountId -eq $match[0].AccountId }
    ConvertTo-Json $all | Set-Content $env:FAKE_DBX
}
function Connect-Dropbox { throw 'an install must not sign in' }
'@
        Set-FakeAccount @{ Email = $script:Owner; IsDefault = $true }
    }

    It 'leaves the profile and the accounts alone while $env:Data is not set' {
        Set-FakeAccount @{ Email = 'other@example.test'; IsDefault = $true }, @{ Email = $script:Owner; IsDefault = $false }

        $r = Invoke-DbxDrive -Data ''

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $script:ProfilePath | Should -Not -Exist
        Get-FakeDefault | Should -Be 'other@example.test'
    }

    It 'defines Dbx: in the profile, and a second run changes nothing' {
        $r = Invoke-DbxDrive
        $r.ExitCode | Should -Be 0 -Because $r.Output
        $first = Get-Content -Raw $script:ProfilePath
        $first | Should -Match 'function global:Dbx:'

        (Invoke-DbxDrive).ExitCode | Should -Be 0
        Get-Content -Raw $script:ProfilePath | Should -BeExactly $first
    }

    It 'makes the owner''s saved account the default' {
        Set-FakeAccount @{ Email = 'other@example.test'; IsDefault = $true }, @{ Email = $script:Owner; IsDefault = $false }

        $r = Invoke-DbxDrive

        $r.ExitCode | Should -Be 0 -Because $r.Output
        Get-FakeDefault | Should -Be $script:Owner
    }

    It 'makes one of them the default when the owner''s account is saved twice' {
        # The module keeps an account apart for each Dropbox app it signed in through.
        Set-FakeAccount @{ Email = 'other@example.test'; IsDefault = $true }, @{ Email = $script:Owner; IsDefault = $false }, @{ Email = $script:Owner; IsDefault = $false }

        $r = Invoke-DbxDrive

        $r.ExitCode | Should -Be 0 -Because $r.Output
        Get-FakeDefault | Should -Be $script:Owner
    }

    It 'keeps the default when the owner''s account is saved twice and one is the default' {
        Set-FakeAccount @{ Email = $script:Owner; IsDefault = $false }, @{ Email = $script:Owner; IsDefault = $true }
        $before = Get-Content -Raw $script:AccountPath

        (Invoke-DbxDrive).ExitCode | Should -Be 0

        Get-Content -Raw $script:AccountPath | Should -BeExactly $before
    }

    It 'does not write the accounts when the owner''s account is already the default' {
        $before = Get-Content -Raw $script:AccountPath

        $r = Invoke-DbxDrive

        $r.Output | Should -Not -Match 'now opens'
        Get-Content -Raw $script:AccountPath | Should -BeExactly $before
    }

    It 'says how to sign in, and keeps the other account, when the owner''s account is not saved' {
        Set-FakeAccount @{ Email = 'other@example.test'; IsDefault = $true }

        $r = Invoke-DbxDrive

        $r.ExitCode | Should -Be 0 -Because $r.Output
        ($r.Output -replace '\s+', ' ') | Should -Match "Connect-Dropbox -Account $([regex]::Escape($script:Owner))"
        Get-FakeDefault | Should -Be 'other@example.test'
    }

    It 'does not make an entry that never signed in the default' {
        Set-FakeAccount @{ Email = 'other@example.test'; IsDefault = $true }, @{ Email = $script:Owner; IsDefault = $false; RefreshToken = $null }

        $r = Invoke-DbxDrive

        $r.Output | Should -Match 'sign in once'
        Get-FakeDefault | Should -Be 'other@example.test'
    }

    It 'still writes the profile, and warns, when the module is missing' {
        $r = Invoke-DbxDrive -NoModule

        $r.ExitCode | Should -Be 0 -Because $r.Output
        $script:ProfilePath | Should -Exist
        ($r.Output -replace '\s+', ' ') | Should -Match 'Install-Package -Name DbxProvider'
    }
}

Describe 'Dbx drive in the bucket (#760)' -Tag 'Light', 'Bundle' {

    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '../../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
        $script:Packages = @(Get-Package -BucketPath (Split-Path $PSScriptRoot))
    }

    It 'is marked as the owner''s own item, and runs the script it ships' {
        $manifest = Get-Content -Raw (Join-Path $PSScriptRoot 'DbxDrive.json') | ConvertFrom-Json
        $manifest.'##' | Should -Match '^picker: personal'
        $manifest.installer.script | Should -Be '& "$dir\DbxDrive.ps1"'
        @($manifest.url) | Should -Match '/bucket/client/DbxDrive\.ps1$'
    }

    It 'comes with Dropbox, and DbxProvider no longer writes the profile itself' {
        ($script:Packages | Where-Object Name -EQ 'Dropbox').Companions | Should -Contain 'Dbx drive'
        ($script:Packages | Where-Object Name -EQ 'DbxProvider').ConfigScript | Should -BeNullOrEmpty
        ($script:Packages | Where-Object Name -EQ 'Dbx drive').Id | Should -Be 'MarkMichaelis/DbxDrive'
    }

    It 'installs the module first, and the module alone needs no admin' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ BundlePath = Join-Path (Split-Path $PSScriptRoot) 'ClientBasePackages.ps1' } {
            param($BundlePath)
            $packages = @(Get-BundlePackageObjects -BundlePath $BundlePath)
            $plan = {
                param($Name)
                Split-InstallPlanByElevation -App @() -Entry ([pscustomobject]@{
                    BundlePath = $BundlePath; Bundle = 'ClientBasePackages'; Names = @($Name); Skip = @(); Packages = $packages
                })
            }

            $drive = & $plan 'Dbx drive'
            @($drive.Admin.Labels) | Should -Be @('DbxProvider', 'Dbx drive')
            @($drive.User.Entries).Count | Should -Be 0

            $module = & $plan 'DbxProvider'
            @($module.Admin.Labels).Count | Should -Be 0
            @($module.User.Entries.Names) | Should -Be @('DbxProvider')
        }
    }
}
