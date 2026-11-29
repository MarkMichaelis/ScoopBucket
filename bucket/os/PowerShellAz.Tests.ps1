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
    # Unload any other copy (a profile or another clone may have loaded one),
    # so this file's copy is the only one and Mock -ModuleName resolves to it.
    Get-Module MarkMichaelis.ScoopBucket | Remove-Module -Force
    $imported = if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force -PassThru } else { Import-Module MarkMichaelis.ScoopBucket -Force -PassThru }
    # -PassThru also returns the nested class modules; keep the module itself.
    $script:M = @($imported | Where-Object Name -EQ 'MarkMichaelis.ScoopBucket')[0]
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

    It 'calls every command in the per-host script by its module-qualified name' {
        # Windows PowerShell 5.1 started -NoProfile autoloads even Join-Path,
        # and a module on the machine path that also exports one (IntelliTect.File
        # on GlobetrotterX1) won the lookup, failed to load, and failed the
        # install. A qualified name loads only the named module.
        $perHost = $script:Package.CustomInstallScript.Ast.FindAll({
            param($n)
            $n -is [System.Management.Automation.Language.AssignmentStatementAst] -and
            $n.Left.Extent.Text -eq '$perHost'
        }, $true) | Select-Object -First 1
        $perHost | Should -Not -BeNullOrEmpty -Because 'the install runs a $perHost scriptblock inside each host'
        $names = @($perHost.Right.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) |
            ForEach-Object { $_.GetCommandName() } | Where-Object { $_ })
        $names | Should -Not -BeNullOrEmpty
        @($names | Where-Object { $_ -notmatch '\\' }) | Should -BeNullOrEmpty -Because 'an unqualified name can resolve to another module''s command'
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
        function script:Add-Folder([string]$Relative) { New-Item -ItemType Directory -Path (Join-Path $env:ProgramFiles $Relative) -Force | Out-Null }
        function script:Add-Pwsh { Add-Folder 'PowerShell\7'; Set-Content -LiteralPath (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe') -Value '' }
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'is false when PowerShell 7 is present and Az is in neither all-users module folder' {
        Add-Pwsh
        & $script:Package.VerifyScript $script:Package | Should -BeFalse
    }

    It 'is false when Az is only in the PowerShell 7 folder' {
        Add-Pwsh; Add-Folder 'PowerShell\Modules\Az\14.0.0'
        & $script:Package.VerifyScript $script:Package | Should -BeFalse -Because 'Windows PowerShell 5.1 ships with Windows and must get Az too'
    }

    It 'is true when Az is in both all-users module folders' {
        Add-Pwsh; Add-Folder 'PowerShell\Modules\Az\14.0.0'; Add-Folder 'WindowsPowerShell\Modules\Az\14.0.0'
        & $script:Package.VerifyScript $script:Package | Should -BeTrue
    }

    It 'does not ask for the PowerShell 7 folder when no PowerShell 7 is installed' {
        Add-Folder 'WindowsPowerShell\Modules\Az\14.0.0'
        & $script:Package.VerifyScript $script:Package | Should -BeTrue -Because 'the install only targets hosts that exist'
    }
}

Describe 'PowerShell bundle: Az PowerShell module install and update gates (#582)' -Tag 'Light', 'Bundle' {

    BeforeEach {
        $script:SavedProgramFiles = $env:ProgramFiles
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        # Stand-in package: records whether the update reran the install.
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $calls = $script:Calls
        $script:Fake = [pscustomobject]@{ Name = 'Az PowerShell module'; CustomInstallScript = { $calls.Add('install') }.GetNewClosure() }
    }
    AfterEach { $env:ProgramFiles = $script:SavedProgramFiles }

    It 'refuses to install unelevated, naming the fix' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $false }
        { & $script:Package.CustomInstallScript $script:Package } | Should -Throw '*elevated*'
    }

    It 'updates nothing when Az is in no host (deselected or never installed)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        & $script:Package.PostUpdateScript $script:Fake
        $script:Calls | Should -HaveCount 0 -Because 'Update-Package must not install Az on a machine that does not have it'
    }

    It 'warns instead of failing when an update runs unelevated' {
        New-Item -ItemType Directory -Path (Join-Path $env:ProgramFiles 'PowerShell\Modules\Az\14.0.0') -Force | Out-Null
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $false }
        { & $script:Package.PostUpdateScript $script:Fake 3>$null } | Should -Not -Throw
        $script:Calls | Should -HaveCount 0
    }

    It 'reruns the install when Az is present and the session is elevated' {
        New-Item -ItemType Directory -Path (Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules\Az\14.0.0') -Force | Out-Null
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        & $script:Package.PostUpdateScript $script:Fake
        $script:Calls | Should -Be @('install')
    }
}

Describe 'PowerShell bundle: Az PowerShell module real install (#582)' -Tag 'Install' {

    It 'installs Az for every host, and a second run changes nothing' -Skip:(-not $script:Elevated) {
        & $script:Package.CustomInstallScript $script:Package
        & $script:Package.VerifyScript $script:Package | Should -BeTrue

        # Install-Module -Force over the same version rewrites the files, so a
        # missing version gate shows up as new timestamps, not new folders.
        $manifests = 'PowerShell\Modules\Az', 'WindowsPowerShell\Modules\Az' |
            ForEach-Object { Get-ChildItem (Join-Path $env:ProgramFiles $_) -Recurse -Filter 'Az.psd1' -ErrorAction SilentlyContinue }
        $before = $manifests | ForEach-Object { "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)" }
        & $script:Package.CustomInstallScript $script:Package
        $after = $manifests | ForEach-Object { $_.Refresh(); "$($_.FullName)|$($_.LastWriteTimeUtc.Ticks)" }
        $after | Should -Be $before -Because 'a re-run installs nothing when Az is current'
    }
}