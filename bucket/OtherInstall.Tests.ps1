#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# An app that is on the PC, whoever installed it, is never installed a second
# time (#699). Nothing here installs anything: every engine is mocked.

BeforeAll {
    $psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $psd1 -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket
    $script:Roots = @{
        scoop      = @('C:\ProgramData\scoop')
        winget     = @('C:\Program Files\WinGet')
        choco      = @('C:\ProgramData\chocolatey')
        npmGlobal  = @('C:\Users\u\AppData\Roaming\npm')
        dotnetTool = @('C:\Users\u\.dotnet\tools')
    }
    $script:Match = {
        param($Pkg, $App)
        & $script:M { param($p, $a, $r) Get-OtherInstall -Package $p -App $a -EngineRoot $r } $Pkg $App $script:Roots
    }
}

Describe 'Get-OtherInstall (#699)' -Tag 'Light', 'Module' {
    BeforeAll { Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null } }

    It 'finds <Package> under the name "<Listed>"' -ForEach @(
        @{ Package = 'Spotify'; Installer = 'scoop'; Id = 'extras/spotify'; Listed = 'Spotify' }
        @{ Package = 'Spotify'; Installer = 'scoop'; Id = 'extras/spotify'; Listed = 'SPOTIFY 1.2.50.335' }
        @{ Package = 'Zoom'; Installer = 'scoop'; Id = 'extras/zoom'; Listed = 'Zoom Workplace (64-bit)' }
        @{ Package = 'Spotify'; Installer = 'scoop'; Id = 'extras/spotify'; Listed = 'Spotify - Music and Podcasts' }
        @{ Package = 'TotalCommander'; Installer = 'winget'; Id = 'Ghisler.TotalCommander'; Listed = 'Total Commander 64+32-bit (Remove or Repair)' }
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft 365 Apps para Grandes Empresas - pt-pt' }
        @{ Package = '7-Zip'; Installer = 'winget'; Id = '7Zip.7Zip'; Listed = '7-Zip 24.08 (x64)' }
        @{ Package = 'Beyond Compare'; Installer = 'scoop'; Id = 'extras/beyondcompare'; Listed = 'Beyond Compare 5.1.2' }
        @{ Package = 'calibre'; Installer = 'winget'; Id = 'calibre.calibre'; Listed = 'calibre 64bit' }
        @{ Package = 'TotalCommander'; Installer = 'winget'; Id = 'Ghisler.TotalCommander'; Listed = 'Total Commander 64-bit (Remove or Repair)' }
        @{ Package = 'Snagit'; Installer = 'winget'; Id = 'XPDNSF6TXN2R6Z'; Listed = 'Snagit 2025' }
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft 365 Apps for enterprise - en-us' }
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft 365 - en-us' }
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft Office LTSC Professional Plus 2024 - en-us' }
        @{ Package = 'GeoSetter'; Installer = 'scoop'; Id = 'MarkMichaelis/GeoSetter'; Listed = 'GeoSetter 3.5.3' }
    ) {
        $pkg = [Package]@{ Name = $Package; Installer = $Installer; Id = $Id }
        & $script:Match $pkg @(@{ Name = $Listed; Id = 'ARP\Machine\X64\Whatever' }) | Should -Be "'$Listed' is already on this PC"
    }

    It 'does not take "<Listed>" for <Package>' -ForEach @(
        @{ Package = 'Notion'; Installer = 'winget'; Id = 'Notion.Notion'; Listed = 'Notion Calendar'; ListedId = 'X' }
        @{ Package = 'Everything'; Installer = 'winget'; Id = 'voidtools.Everything'; Listed = 'Everything CLI'; ListedId = 'X' }
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft Visio Professional 2024 - en-us'; ListedId = 'X' }
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft 365 Copilot'; ListedId = 'X' }
        # Launchers that come with Windows.
        @{ Package = 'Microsoft 365 Apps for Enterprise'; Installer = 'choco'; Id = 'Office365ProPlus'; Listed = 'Microsoft 365 (Office)'; ListedId = 'MSIX\Microsoft.MicrosoftOfficeHub_18.2.1_x64__8wekyb3d8bbwe' }
        @{ Package = 'Microsoft Teams'; Installer = 'winget'; Id = 'Microsoft.Teams'; Listed = 'Microsoft Teams'; ListedId = 'MSIX\MicrosoftTeams_23.1_x64__8wekyb3d8bbwe' }
        # Website shortcuts from a browser.
        @{ Package = 'Notion'; Installer = 'winget'; Id = 'Notion.Notion'; Listed = 'Notion'; ListedId = 'MSIX\www.notion.so-6F2A1B3C_1.0.0.0_neutral__abc' }
        @{ Package = 'Zoom'; Installer = 'scoop'; Id = 'extras/zoom'; Listed = 'Zoom'; ListedId = 'MSIX\app.zoom.us-6F2A1B3C_1.0.0.0_neutral__abc' }
        @{ Package = 'Spotify'; Installer = 'scoop'; Id = 'extras/spotify'; Listed = 'Spotify'; ListedId = 'ARP\User\X64\5e8d0ca0bbd1cbbaa6e3bd24f19c07aa' }
        @{ Package = 'Aspire'; Installer = 'scoop'; Id = 'MarkMichaelis/Aspire'; Listed = 'Aspire'; ListedId = 'X' }
        # Another version line is another app.
        @{ Package = 'Python'; Installer = 'winget'; Id = 'Python.Python.3.14'; Listed = 'Python 3.12.4 (64-bit)'; ListedId = 'X' }
        # A link to a bundle of settings and other packages.
        @{ Package = 'PowerShell'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShell'; Listed = 'PowerShell 7.6.0.0-x64'; ListedId = 'X' }
    ) {
        $pkg = [Package]@{ Name = $Package; Installer = $Installer; Id = $Id }
        & $script:Match $pkg @(@{ Name = $Listed; Id = $ListedId }) | Should -BeNullOrEmpty
    }

    It 'finds a copy on PATH that no engine lists' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { "C:\Program Files\nodejs\$Cli.exe" }
        $pkg = [Package]@{ Name = 'Node.js'; Installer = 'winget'; Id = 'OpenJS.NodeJS.LTS'; CliCommands = @('node', 'npm') }
        & $script:Match $pkg @() | Should -Be 'node already runs from C:\Program Files\nodejs\node.exe'
    }

    It 'ignores a command that <Why>' -ForEach @(
        @{ Why = 'is a Store alias stub'; Path = 'C:\Users\u\AppData\Local\Microsoft\WindowsApps\tool.exe' }
        @{ Why = 'comes with Windows'; Path = 'C:\Windows\System32\tool.exe' }
        @{ Why = 'is a leftover of the declared engine'; Path = 'C:\Program Files\WinGet\Links\tool.exe' }
    ) {
        $script:toolPath = $Path
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $script:toolPath }
        & $script:Match ([Package]@{ Name = 'Tool'; Installer = 'winget'; Id = 'V.Tool'; CliCommands = @('tool') }) @() | Should -BeNullOrEmpty
    }

    It 'needs every command of a suite, not one' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { if ($Cli -eq 'procexp') { 'C:\Tools\procexp.exe' } }
        & $script:Match ([Package]@{ Name = 'Suite'; Installer = 'scoop'; Id = 'extras/s'; CliCommands = @('procexp', 'handle') }) @() | Should -BeNullOrEmpty
    }

    It 'leaves the copy a declared migration replaces to the migration' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { 'C:\ProgramData\scoop\shims\rg.exe' }
        $pkg = [Package]@{ Name = 'rg'; Installer = 'winget'; Id = 'V.rg'; CliCommands = @('rg'); PreviousInstaller = 'scoop'; PreviousId = 'main/rg' }
        & $script:Match $pkg @(@{ Name = 'rg'; Id = 'X' }) | Should -BeNullOrEmpty
    }
}

Describe 'No route installs a second copy (#699)' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-UninstallEntryRow { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-EngineRootMap { $script:Roots }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $false; Reason = '' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{ winget = @{ x = @{ Name = 'Spotify'; Id = 'Spotify.Spotify'; Installed = '1.2' } } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage { @{ State = 'Installed'; Reason = $null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage { @{ State = 'Installed'; Reason = $null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-EngineUpdate { @{ State = 'NotInstalled'; Reason = $null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Update-PathFromRegistry { }
        $script:gh = [Package]@{ Name = 'GitHub CLI'; Installer = 'winget'; Id = 'GitHub.cli'; CliCommands = @('gh')
            Completion = 'native'; ExpectedCompletions = @{ gh = @('pr') }; NativeCommandScript = { '' } }
        $script:spotify = [Package]@{ Name = 'Spotify'; Installer = 'scoop'; Id = 'extras/spotify' }
    }

    It 'the install driver leaves it alone, and applies its settings' {
        $global:otherInstallConfigured = $false
        $script:spotify.ConfigScript = { $global:otherInstallConfigured = $true }
        $r = Invoke-PackageInstall -Packages $script:spotify -Bundle 'T' 6>$null
        $r.Status | Should -Be 'AlreadyInstalled'
        $r.Reason | Should -Match "^Installed another way: 'Spotify' is already on this PC\. .*uninstall that one first"
        $r.Details() | Should -Be $r.Reason
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage -Times 0 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-EngineUpdate -Times 0 -Exactly
        $global:otherInstallConfigured | Should -BeTrue
        Remove-Variable otherInstallConfigured -Scope Global
    }

    It 'a dry run says the same' {
        (Invoke-PackageInstall -Packages $script:spotify -Bundle 'T' -DryRun 6>$null).Status | Should -Be 'AlreadyInstalled'
    }

    It 'still installs or upgrades what the declared engine has' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $true; Reason = '' } }
        $null = Invoke-PackageInstall -Packages $script:spotify -Bundle 'T' 6>$null
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage -Times 1 -Exactly
    }

    It 'still installs an app that is not here' {
        $r = Invoke-PackageInstall -Packages ([Package]@{ Name = 'Notion'; Installer = 'winget'; Id = 'Notion.Notion' }) -Bundle 'T' 6>$null
        $r.Status | Should -Be 'Installed'
    }

    It 'installs nothing when the declared engine cannot say' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $null; Reason = 'probe failed' } }
        (Invoke-PackageInstall -Packages $script:spotify -Bundle 'T' 6>$null).Status | Should -Be 'AlreadyInstalled'
    }

    It 'takes a copy from another engine as installed, instead of failing' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { 'C:\ProgramData\chocolatey\bin\gh.exe' }
        $r = Invoke-PackageInstall -Packages $script:gh -Bundle 'T' -SkipCompletion 6>$null
        $r.Status | Should -Be 'AlreadyInstalled'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage -Times 0 -Exactly
    }

    It 'still fails when both copies are here already' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { 'C:\ProgramData\chocolatey\bin\gh.exe' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $true; Reason = '' } }
        $r = Invoke-PackageInstall -Packages $script:gh -Bundle 'T' -SkipCompletion -ErrorAction SilentlyContinue 6>$null
        $r.Status | Should -Be 'Failed'
        $r.Reason | Should -Match 'Remove the choco copy first'
    }

    It 'the update driver does not call it missing, so Update-Package does not offer to install it' {
        $r = Invoke-PackageUpdate -Packages $script:spotify -Bundle 'T' 6>$null
        $r.Status | Should -Be 'AlreadyInstalled'
        $r.Reason | Should -Match '^Installed another way'
    }

    It 'the update driver does not fail for a lone copy from another engine' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { 'C:\ProgramData\chocolatey\bin\gh.exe' }
        (Invoke-PackageUpdate -Packages $script:gh -Bundle 'T' -SkipCompletion 6>$null).Status | Should -Be 'AlreadyInstalled'
    }

    It 'does not ask for admin to install nothing' {
        $split = & $script:M { param($p, $r) Split-InstallPlanByElevation -EngineRoot $r -App @(@{ Name = 'Spotify'; Id = 'X' }) -Entry @(
                [pscustomobject]@{ BundlePath = 'T.ps1'; Bundle = 'T'; Names = $p.Name; Skip = @(); Packages = $p }) } @(
            $script:spotify, [Package]@{ Name = 'Notion'; Installer = 'winget'; Id = 'Notion.Notion' }) $script:Roots
        $split.Admin.Labels | Should -Be 'Notion'
        $split.User.Entries.Names | Should -Be 'Spotify'
    }

    It 'keeps an app that is already here out of the admin batch when an admin package needs it' {
        $split = & $script:M { param($p, $r) Split-InstallPlanByElevation -EngineRoot $r -App @(@{ Name = 'Spotify'; Id = 'X' }) -Entry @(
                [pscustomobject]@{ BundlePath = 'T.ps1'; Bundle = 'T'; Names = @('Notion'); Skip = @(); Packages = $p }) } @(
            $script:spotify, [Package]@{ Name = 'Notion'; Installer = 'winget'; Id = 'Notion.Notion'; DependsOn = @('Spotify') }) $script:Roots
        $split.Admin.Labels | Should -Be 'Notion'
        $split.Admin.Entries.Skip | Should -Be 'Spotify'
    }

    It 'keeps a bare manifest that is already here out of the admin batch' {
        $split = & $script:M { Split-InstallPlanByElevation -Manifest 'GeoSetter', 'Other' -InstalledManifest 'GeoSetter' }
        $split.Admin.Labels | Should -Be 'Other'
        $split.User.Manifests | Should -Be 'GeoSetter'
    }

    It 'asks Chocolatey <Version> in the words it accepts' -ForEach @(
        @{ Version = '2.2.2'; Expected = $null }
        @{ Version = '1.4.0'; Expected = '--local-only' }
    ) {
        Mock -ModuleName MarkMichaelis.ScoopBucket choco { $Version }
        & $script:M { $script:ChocoVersion = $null; Get-ChocoLocalOnlyArgument; $script:ChocoVersion = $null } | Should -Be $Expected
    }

    It 'asks Chocolatey for its version once per window' {
        Mock -ModuleName MarkMichaelis.ScoopBucket choco { '2.2.2' }
        & $script:M { $script:ChocoVersion = $null; Get-ChocoLocalOnlyArgument; Get-ChocoLocalOnlyArgument; $script:ChocoVersion = $null }
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket choco -Times 1 -Exactly
    }

    It 'previews an update of an app its engine does not have as installed another way' {
        (Invoke-PackageUpdate -Packages $script:spotify -Bundle 'T' -SkipCompletion -DryRun 6>$null).Status | Should -Be 'AlreadyInstalled'
    }

    It 'the list asks the declared engine before it locks a row' {
        $catalog = @{ Roots = @([pscustomobject]@{ Kind = 'Package'; Name = 'Spotify'; Key = 'k'; Identity = 'scoop|extras/spotify'; Package = $script:spotify; Bundle = 'T' }); Bundles = @{}; Order = @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PickerSubItems { @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop { '' }
        $get = { & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } $catalog }
        (& $get)['scoop|extras/spotify'] | Should -BeExactly 'Elsewhere'
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $true; Reason = '' } }
        (& $get)['scoop|extras/spotify'] | Should -BeOfType [bool]
    }

    It 'the summary names it, so a run that installs nothing says why' {
        $row = [PackageResult]@{ Status = 'AlreadyInstalled'; Name = 'Spotify'; Reason = 'Installed another way: evidence.' }
        $text = & $script:M { param($r) Select-PackageResultSummary -Result $r } @($row) 6>&1 | Out-String
        $text | Should -Match 'Spotify: Installed another way: evidence\.'
        $text | Should -Match '1 installed another way'
    }
}

Describe 'A preview sees what scoop has (#699)' -Tag 'Light', 'Module' {
    It 'reads scoop list, scoop status and the list''s own inventory for real' {
        # Stands in for scoop, which prints blocks instead of a table when its
        # layout is only previewed.
        $seen = & $script:M {
            function scoop {
                if ($WhatIfPreference) { throw 'previewed' }
                elseif ($args[0] -eq 'status') { [pscustomobject]@{ Name = 'spotify'; 'Installed Version' = '1.0'; 'Latest Version' = '1.1'; Info = '' } }
                else { [pscustomobject]@{ Name = 'spotify'; Version = '1.0' } }
            }
            $spotify = [Package]@{ Name = 'Spotify'; Installer = 'scoop'; Id = 'extras/spotify' }
            function Get-PickerSubItems { @() }
            function Get-InstalledAppRow { }
            function Get-EngineRootMap { $null }
            $WhatIfPreference = $true
            (Get-PackagePresence -Package $spotify).Present
            (Get-PackageUpdateIndex -Installers 'scoop')['scoop'].ContainsKey('spotify')
            $node = [pscustomobject]@{ Kind = 'Package'; Name = 'Spotify'; Key = 'k'; Identity = 'scoop|extras/spotify'; Package = $spotify; Bundle = 'T' }
            (Get-InstalledPackageMap -Catalog @{ Roots = @($node); Bundles = @{}; Order = @() })['scoop|extras/spotify']
        }
        $seen | Should -Be @($true, $true, $true)
    }
}

Describe 'A bare manifest is not a way around it (#699)' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext { [pscustomobject]@{ Elevated = $true; Interactive = $false; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $false; Reason = '' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{ winget = @{ x = @{ Name = 'GeoSetter 3.5.3'; Id = 'X'; Installed = '3.5.3' } } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-UninstallEntryRow { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand { $global:LASTEXITCODE = 0 }
        $bucket = Join-Path $TestDrive 'bucket'
        $null = New-Item -ItemType Directory -Path $bucket -Force
        '{ "version": "1.0" }' | Set-Content -LiteralPath (Join-Path $bucket 'GeoSetterApp.json')
        '{ "version": "1.0" }' | Set-Content -LiteralPath (Join-Path $bucket 'Other.json')
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages {
            [pscustomobject]@{ Bundle = 'Apps'; BundlePath = (Join-Path $TestDrive 'bucket\Apps.ps1')
                Packages = @([pscustomobject]@{ Name = 'GeoSetter'; Installer = 'scoop'; Id = 'MarkMichaelis/GeoSetterApp'; CliCommands = @(); Completion = 'none'; PreviousId = ''; PreviousInstaller = '' }) }
        }
        $script:Bucket = $bucket
    }

    It 'does not run scoop install for an app that is here' {
        $r = Install-Package -Name 'GeoSetterApp' -BucketPath $script:Bucket -SkipCompletion -IncludeUnchanged 6>$null
        $r.Status | Should -Be 'AlreadyInstalled'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand -Times 0 -Exactly
    }

    It 'asks for admin only for the manifest that is not here' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext { [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Read-ElevationChoice { 'Skip' }
        $r = Install-Package -Name 'GeoSetterApp', 'Other' -BucketPath $script:Bucket -SkipCompletion -IncludeUnchanged 6>$null
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-ElevationChoice -Times 1 -Exactly -ParameterFilter { "$Label" -eq 'Other' }
        ($r | Where-Object Name -EQ 'GeoSetter').Status | Should -Be 'AlreadyInstalled'
        ($r | Where-Object Name -EQ 'Other').Status | Should -Be 'Skipped'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand -Times 0 -Exactly
    }
}
