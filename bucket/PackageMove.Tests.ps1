#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The package list moves an app that something else installed to the installer
# the bucket declares, and shows real updates only (#727). Nothing here
# installs or uninstalls anything: every engine is mocked. The real move is in
# PackageMoveReal.Tests.ps1.

BeforeAll {
    $psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $psd1 -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket
    # Pester can only mock a command that exists.
    $script:stubs = @('winget', 'choco' | Where-Object { -not (Get-Command $_ -ErrorAction Ignore) })
    foreach ($name in $script:stubs) { Set-Item "function:global:$name" { } }

    $script:Roots = @{ scoop = @('C:\ProgramData\scoop'); winget = @('C:\Program Files\WinGet'); choco = @('C:\ProgramData\chocolatey') }
    $script:Zoom = [Package]@{ Name = 'Zoom'; Installer = 'scoop'; Id = 'extras/zoom' }
    $script:Foxit = [Package]@{ Name = 'Foxit PDF Reader'; Installer = 'winget'; Id = 'Foxit.FoxitReader' }
    $script:Adb = [Package]@{ Name = 'Android Platform Tools'; Installer = 'winget'; Id = 'Google.PlatformTools'; CliCommands = @('adb', 'fastboot') }
    function script:New-Entry {
        param([string]$Name, [string]$Key, [string]$Version = '1.0', [string]$Root = 'ARP\Machine\X64')
        @{ Name = $Name; Id = "$Root\$Key"; ProductCode = $Key; Installed = $Version }
    }
    $script:Source = {
        param($Pkg, $App, $Choco = @{})
        & $script:M { param($p, $a, $r, $c) Get-PackageMoveSource -Package $p -App $a -EngineRoot $r -ChocoRecord $c } $Pkg $App $script:Roots $Choco
    }
}

AfterAll { foreach ($name in $script:stubs) { Remove-Item "function:global:$name" -ErrorAction Ignore } }

Describe 'Where an app the bucket''s installer does not have came from (#727)' -Tag 'Light', 'Module' {
    BeforeAll { Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null } }

    It 'names the app''s own installer, and uninstalls by its Windows entry' {
        $s = & $script:Source $script:Foxit @((New-Entry 'Foxit PDF Reader' '{F0}' '2025.1'), @{ Name = 'Foxit PDF Reader'; Id = 'ARP\Machine\X64\{F0}' })
        $s.CanMove | Should -BeTrue
        $s.From | Should -Be 'its own installer'
        $s.Kind | Should -Be 'program'
        $s.Id | Should -Be '{F0}'
        $s.Machine | Should -BeTrue
    }

    It 'names Chocolatey only while the version it recorded is the one here (<Recorded>)' -ForEach @(
        @{ Recorded = '6.4.1.2'; From = 'Chocolatey' }
        @{ Recorded = '5.17.0'; From = 'its own installer' }
    ) {
        $s = & $script:Source $script:Zoom @(New-Entry 'Zoom Workplace (64-bit)' '{Z}' '6.4.99') @{ zoom = @{ Installed = $Recorded }; zoomit = @{ Installed = '6.4' } }
        $s.From | Should -Be $From
        $s.ChocoId | Should -Be 'zoom'
    }

    It 'follows a Scoop command to the app that owns it' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { "C:\ProgramData\scoop\shims\$Cli.exe" }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ScoopShimTarget { 'C:\ProgramData\scoop\apps\adb\current\x.exe' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ScoopScopeRoot { @{ Global = @('C:\ProgramData\scoop'); User = @('C:\Users\u\scoop') } }
        $s = & $script:Source $script:Adb @()
        $s.From | Should -Be 'Scoop'
        $s.Id | Should -Be 'adb'
        $s.Machine | Should -BeTrue
        $s.CanMove | Should -BeTrue
    }

    It 'uninstalls a Chocolatey app through Chocolatey, the package that only points at it first' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { "C:\ProgramData\chocolatey\bin\$Cli.exe" }
        $pkg = [Package]@{ Name = 'jq'; Installer = 'winget'; Id = 'jqlang.jq'; CliCommands = @('jq') }
        $s = & $script:Source $pkg @() @{ 'jq.install' = @{ Installed = '1.7' }; jq = @{ Installed = '1.7' } }
        $s.Kind | Should -Be 'choco'
        $s.ChocoId | Should -Be 'jq', 'jq.install'
    }

    It 'needs no admin for an app of this account only' {
        (& $script:Source $script:Foxit @(New-Entry 'Foxit PDF Reader' 'F' -Root 'ARP\User\X64')).Machine | Should -BeFalse
    }

    It 'does not move an app that is here twice' {
        $s = & $script:Source $script:Foxit @((New-Entry 'Foxit PDF Reader' '{A}'), (New-Entry 'Foxit PDF Reader' '{B}'))
        $s.CanMove | Should -BeFalse
        $s.From | Should -Be 'more than one installer'
    }

    It 'does not move a copy no installer has a record of' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { "C:\Tools\$Cli.exe" }
        $s = & $script:Source $script:Adb @()
        $s.CanMove | Should -BeFalse
        $s.Why | Should -Match 'cannot tell how to uninstall it'
    }

    It 'never moves <_>' -ForEach 'Microsoft 365 Apps for Enterprise', 'PowerShellCore', 'Windows Terminal' {
        $pkg = [Package]@{ Name = $_; Installer = 'choco'; Id = 'x' }
        (& $script:Source $pkg @(New-Entry $_ 'k')).CanMove | Should -BeFalse
    }
}

Describe 'Moving an app (#727)' -Tag 'Light', 'Module' {
    BeforeEach {
        # The PC: which copies are here. Each mocked engine changes it.
        $global:moveTest = @{ Old = $true; New = $false; Log = [System.Collections.Generic.List[string]]::new(); InstallFails = $false; UninstallFails = $false; Beside = $false; Folder = 'C:\New'; Target = ''; Seen = $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-EngineRootMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{ winget = @{} } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoRecordMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Update-PathFromRegistry { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Start-Sleep { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-MoveTargetAvailable { $global:moveTest.Target }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-UninstallEntryRow {
            foreach ($name in 'Foxit PDF Reader', 'Zoom') {
                if ($global:moveTest.Old) { @{ Name = $name; Id = "ARP\Machine\X64\old-$name"; ProductCode = "old-$name"; Installed = '1.0'; Folder = 'C:\App\' } }
                if ($global:moveTest.Beside) { @{ Name = $name; Id = "ARP\Machine\X64\new-$name"; ProductCode = "new-$name"; Installed = '2.0'; Folder = $global:moveTest.Folder } }
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $global:moveTest.New; Reason = '' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-WindowsProgram {
            $global:moveTest.Log.Add("uninstall $($Source.Id)")
            if ($global:moveTest.UninstallFails) { return 'its uninstaller ended with exit code 5' }
            $global:moveTest.Old = $false
            ''
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            $global:moveTest.Log.Add("install $Name")
            $global:moveTest.Seen = & (Get-Module MarkMichaelis.ScoopBucket) { $script:MovingPackage }
            if ($global:moveTest.InstallFails) { return [PackageResult]@{ Operation = 'Install'; Status = 'Failed'; Name = $Name[0]; Reason = 'exit 1' } }
            $global:moveTest.New = $true
            [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $Name[0] }
        }
        $script:move = {
            param($Pkg, [switch]$DryRun)
            @(& $script:M { param($p, $d) Invoke-PackageMove -Packages @($p) -Bundle 'B' -Name $p.Name -DryRun:$d } $Pkg $DryRun)
        }
    }
    AfterAll { Remove-Variable moveTest -Scope Global -ErrorAction Ignore }

    It 'installs over a program the bucket gets from winget, and uninstalls nothing' {
        $row = & $script:move $script:Foxit
        $row.Status | Should -Be 'Installed'
        $row.Reason | Should -Match '^Moved from its own installer \(1\.0\)'
        $global:moveTest.Log | Should -Be 'install Foxit PDF Reader'
        $global:moveTest.Seen | Should -Be 'Foxit PDF Reader' -Because 'only that install may pass the check for a second copy'
        & $script:M { $script:MovingPackage } | Should -BeNullOrEmpty
    }

    It 'uninstalls the old copy afterwards when the installer put a second one beside it' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            $global:moveTest.Log.Add("install $Name"); $global:moveTest.New = $true; $global:moveTest.Beside = $true
            [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $Name[0] }
        }
        (& $script:move $script:Foxit).Status | Should -Be 'Installed'
        $global:moveTest.Log | Should -Be 'install Foxit PDF Reader', 'uninstall old-Foxit PDF Reader'
    }

    It 'leaves both entries, and says so, when they may share a folder (<Folder>)' -ForEach @{ Folder = 'c:\app' }, @{ Folder = 'C:\App\bin' }, @{ Folder = '' } {
        $global:moveTest.Folder = $Folder
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            $global:moveTest.New = $true; $global:moveTest.Beside = $true
            [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $Name[0] }
        }
        $row = & $script:move $script:Foxit
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'may share a folder'
        $global:moveTest.Old | Should -BeTrue
    }

    It 'does not put the old copy back when the new one may be there (<Status>, <Present>)' -ForEach @(
        @{ Status = 'Installed'; Present = $false; Says = 'reported that it installed Zoom, but does not list it' }
        @{ Status = 'Failed'; Present = $null; Says = 'the old one was not put back' }
    ) {
        $global:moveTest.Row = $Status; $global:moveTest.New = $false
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoRecordMap { @{ zoom = @{ Installed = '1.0' } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage { throw 'a second copy' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $global:moveTest.New } }
        $global:moveTest.After = $Present
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            $global:moveTest.New = $global:moveTest.After
            [PackageResult]@{ Operation = 'Install'; Status = $global:moveTest.Row; Name = $Name[0]; Reason = 'x' }
        }
        $row = & $script:move $script:Zoom
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match $Says
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage -Times 0 -Exactly
    }

    It 'installs what the app needs before it uninstalls the old copy, and stops when that fails (<Fails>)' -ForEach @{ Fails = $false }, @{ Fails = $true } {
        $global:moveTest.InstallFails = $Fails
        $zoom = [Package]@{ Name = 'Zoom'; Installer = 'scoop'; Id = 'extras/zoom'; DependsOn = @('runtime') }
        $runtime = [Package]@{ Name = 'runtime'; Installer = 'winget'; Id = 'T.Runtime' }
        $rows = @(& $script:M { param($p) Invoke-PackageMove -Packages $p -Bundle 'B' -Name 'Zoom' } @($zoom, $runtime))
        if ($Fails) {
            $global:moveTest.Log | Should -Be 'install runtime'
            $rows[-1].Reason | Should -Match 'needs runtime, which did not install'
        } else {
            $global:moveTest.Log | Should -Be 'install runtime', 'uninstall old-Zoom', 'install Zoom'
            $rows.Name | Should -Be 'runtime', 'Zoom'
        }
    }

    It 'still installs an app that is a companion of what it needs' {
        # Bitwarden CLI: it needs Bitwarden, which brings it along.
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            foreach ($n in @($Name) + $(if ($Name -contains 'desktop') { 'Zoom' })) {
                if ($Skip -contains $n) { continue }
                $global:moveTest.Log.Add("install $n")
                $there = $n -eq 'Zoom' -and $global:moveTest.Old
                if ($n -eq 'Zoom' -and -not $there) { $global:moveTest.New = $true }
                [PackageResult]@{ Operation = 'Install'; Status = $(if ($there) { 'AlreadyInstalled' } else { 'Installed' }); Name = $n }
            }
        }
        $zoom = [Package]@{ Name = 'Zoom'; Installer = 'scoop'; Id = 'extras/zoom'; DependsOn = @('desktop') }
        $desktop = [Package]@{ Name = 'desktop'; Installer = 'winget'; Id = 'T.Desktop'; Companions = @('Zoom') }
        $rows = @(& $script:M { param($p) Invoke-PackageMove -Packages $p -Bundle 'B' -Name 'Zoom' } @($zoom, $desktop))
        $global:moveTest.Log | Should -Be 'install desktop', 'uninstall old-Zoom', 'install Zoom'
        $rows.Name | Should -Be 'desktop', 'Zoom'
        $rows.Status | Should -Be 'Installed', 'Installed'
    }

    It 'installs a moved app that the list skips as a companion' {
        # Everything CLI: the list skips it for Everything, and moves it.
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            foreach ($n in $Name) {
                if ($Skip -contains $n) { continue }
                $global:moveTest.New = $true
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n }
            }
        }
        $rows = @(& $script:M { param($p) Invoke-PackageMove -Packages @($p) -Bundle 'B' -Name 'Zoom' -Skip 'Zoom', 'other' } $script:Zoom)
        $rows.Status | Should -Be 'Installed'
        $rows.Reason | Should -Match '^Moved from '
    }

    It 'says so when the new copy is beside an old one of the same key' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-UninstallEntryRow {
            @{ Name = 'Foxit PDF Reader'; Id = 'ARP\User\X64\F'; ProductCode = 'F'; Installed = '1.0'; Folder = 'C:\Users\me\F' }
            if ($global:moveTest.New) { @{ Name = 'Foxit PDF Reader'; Id = 'ARP\Machine\X64\F'; ProductCode = 'F'; Installed = '2.0'; Folder = 'C:\F' } }
        }
        $row = & $script:move $script:Foxit
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'still lists the old one too: .*cannot tell them apart'
        $global:moveTest.Log | Should -Be 'install Foxit PDF Reader' -Because 'that key names both copies'
    }

    It 'leaves the old copy when installing over it fails' {
        $global:moveTest.InstallFails = $true
        $row = & $script:move $script:Foxit
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'was not removed'
        $global:moveTest.Old | Should -BeTrue
    }

    It 'uninstalls first when Scoop will hold the app' {
        (& $script:move $script:Zoom).Status | Should -Be 'Installed'
        $global:moveTest.Log | Should -Be 'uninstall old-Zoom', 'install Zoom'
    }

    It 'uninstalls nothing when the new copy cannot be had' {
        $global:moveTest.Target = 'scoop cannot download extras/zoom'
        $row = & $script:move $script:Zoom
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'still there'
        $global:moveTest.Log | Should -BeNullOrEmpty
    }

    It 'installs nothing when the old copy does not go away' {
        $global:moveTest.UninstallFails = $true
        $row = & $script:move $script:Zoom
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'exit code 5.*Nothing was installed'
        $global:moveTest.Log | Should -Be 'uninstall old-Zoom'
    }

    It 'puts the Chocolatey copy back when the new install fails' {
        $global:moveTest.InstallFails = $true
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoRecordMap { @{ zoom = @{ Installed = '1.0' } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket choco { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage { $global:moveTest.Log.Add("restore $($Package.Id)"); $global:moveTest.Old = $true; @{ State = 'Installed' } }
        $row = & $script:move $script:Zoom
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'The Chocolatey copy was put back'
        $global:moveTest.Log | Should -Be 'uninstall old-Zoom', 'install Zoom', 'restore zoom'
    }

    It 'does not claim that the old copy is back when it is not' {
        $global:moveTest.InstallFails = $true
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoRecordMap { @{ zoom = @{ Installed = '1.0' }; 'zoom.install' = @{ Installed = '1.0' } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket choco { $global:moveTest.Log.Add("choco $($args[1])") }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage { @{ State = 'Installed' } }
        (& $script:move $script:Zoom).Reason | Should -Match 'putting it back failed: it was not found afterwards'
        $global:moveTest.Log | Should -Contain 'choco zoom.install' -Because 'a record left behind would make the install do nothing'
    }

    It 'says so when nothing could put the old copy back' {
        $global:moveTest.InstallFails = $true
        (& $script:move $script:Zoom).Reason | Should -Match 'is gone\. Run the list again to install Zoom'
    }

    It 'drops the Chocolatey record of a moved app, and only the record' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoRecordMap { @{ zoom = @{ Installed = '1.0' } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket choco { $global:moveTest.Log.Add("choco $args"); $global:LASTEXITCODE = 0 }
        $null = & $script:move $script:Zoom
        $global:moveTest.Log[-1] | Should -Be 'choco uninstall zoom -y -n --skip-autouninstaller'
    }

    It 'changes nothing when the other copy is not found' {
        $global:moveTest.Old = $false
        $row = & $script:move $script:Zoom
        $row.Status | Should -Be 'Failed'
        $row.Reason | Should -Match 'Nothing was changed'
        $global:moveTest.Log | Should -BeNullOrEmpty
    }

    It 'changes nothing in a dry run' {
        $row = & $script:move $script:Zoom -DryRun
        $row.Reason | Should -Match '^\(WhatIf\) moved from'
        $global:moveTest.Log | Should -BeNullOrEmpty
    }

    It 'needs admin when either end is machine-wide' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackageObjects {
            [Package]@{ Name = 'mine'; Installer = 'winget'; Id = 'a'; Scope = 'user' }
            [Package]@{ Name = 'all'; Installer = 'winget'; Id = 'b' }
        }
        $entry = { param($n, $m) [pscustomobject]@{ BundlePath = 'x'; Bundle = 'B'; Name = $n; Skip = @($n); Machine = $m } }
        $split = & $script:M { param($e) Split-MovePlanByElevation -Entry $e } @((& $entry 'mine' $false), (& $entry 'all' $false), (& $entry 'mine' $true))
        $split.User.Labels | Should -Be 'mine'
        $split.Admin.Labels | Should -Be 'all', 'mine'
        $split.Total | Should -Be 3
    }
}

Describe 'Uninstalling the old copy through winget (#727)' -Tag 'Light', 'Module' {
    BeforeEach {
        $global:wingetCalls = [System.Collections.Generic.List[string]]::new()
        $global:wingetRows = 1
        Mock -ModuleName MarkMichaelis.ScoopBucket winget {
            $global:LASTEXITCODE = 0
            $global:wingetCalls.Add("$args")
            # As winget v1.30 does.
            if ($args[0] -eq 'list' -and $args -contains '--product-code') { $global:LASTEXITCODE = -1978335230; return "Argument name was not recognized for the current command: '--product-code'" }
            if ($args[0] -eq 'list') {
                'Name  Id              Version'
                '-----------------------------'
                for ($i = 0; $i -lt $global:wingetRows; $i++) { "Zoom  Zoom.Zoom$i      1.0" }
            }
        }
        $script:run = { param($Kind) & $script:M { param($k) Uninstall-WindowsProgram -Source ([pscustomobject]@{ Kind = $k; Id = '{Z}' }) } $Kind }
    }
    AfterAll { Remove-Variable wingetCalls, wingetRows -Scope Global -ErrorAction Ignore }

    It 'names the program by its product code, silently' {
        & $script:run 'program' | Should -Be ''
        $global:wingetCalls[-1] | Should -Match '^uninstall --product-code \{Z\} --exact --silent'
    }

    It 'uninstalls no Store app when winget lists <_> apps for it' -ForEach 0, 2 {
        $global:wingetRows = $_
        & $script:run 'store' | Should -Match 'does not list it as one app'
        $global:wingetCalls | Where-Object { $_ -like 'uninstall*' } | Should -BeNullOrEmpty
    }
}

Describe 'Updates and moves in the package list (#727)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:bucket = Join-Path ([System.IO.Path]::GetTempPath()) "ScoopBucket-move-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:bucket -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:bucket 'Main.ps1') -Encoding UTF8 -Value @"
Import-Module '$($psd1 -replace "'", "''")' -Force
`$Packages = [Package[]]@(
    [Package]@{ Name = 'old';     Installer = 'winget'; Id = 'T.Old' }
    [Package]@{ Name = 'current'; Installer = 'winget'; Id = 'T.Current' }
    [Package]@{ Name = 'silent';  Installer = 'winget'; Id = 'T.Silent' }
    [Package]@{ Name = 'foreign'; Installer = 'scoop';  Id = 'extras/foreign'; DependsOn = @('helper') }
    [Package]@{ Name = 'stuck';   Installer = 'winget'; Id = 'T.Stuck' }
    [Package]@{ Name = 'helper';  Installer = 'winget'; Id = 'T.Helper' }
)
Invoke-PackageInstall -Packages `$Packages -Bundle 'Main'
"@
        '{ "version": "1.0", "url": ["https://example.invalid/x"], "installer": { "script": ["x"] } }' | Set-Content -LiteralPath (Join-Path $script:bucket 'Main.json') -Encoding UTF8
        $script:catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $script:bucket
        $script:installed = @{ 'winget|T.Old' = $true; 'winget|T.Current' = $true; 'winget|T.Silent' = $true; 'scoop|extras/foreign' = 'Elsewhere'; 'winget|T.Stuck' = 'Elsewhere' }
        $script:detail = @{
            'winget|T.Old'         = @{ UpdateAvailable = $true; Installed = '1.0'; Available = '1.1' }
            'winget|T.Current'     = @{ UpdateAvailable = $false; Installed = '2.0'; Available = '' }
            'winget|T.Silent'      = @{ UpdateAvailable = $null; Installed = '3.0'; Available = '' }
            'scoop|extras/foreign' = @{ Move = [pscustomobject]@{ CanMove = $true; Why = ''; From = 'Chocolatey'; Kind = 'program'; Id = 'F'; Name = 'foreign'; Version = '1'; Machine = $true; ChocoId = @('foreign') } }
            'winget|T.Stuck'       = @{ Move = [pscustomobject]@{ CanMove = $false; Why = 'There is more than one copy.'; From = 'more than one installer'; Machine = $true } }
        }
        function script:Get-Line { param($Name) @(Get-Screen | Where-Object { $_ -match "(\[.\]|   ) $Name\b" })[0].TrimEnd() }
        function script:Get-Screen { (& $script:M { param($s) Format-PickerScreen -State $s -Width 79 -Height 30 } $script:state).Text }
        function script:Send-Key {
            param([ConsoleKey]$Key, [char]$Char = [char]0, [string]$On)
            if ($On) {
                $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
                $script:state.Cursor = [array]::IndexOf(@($rows.Node.Name), $On)
            }
            & $script:M { param($s, $k) Invoke-PickerKey -State $s -Key $k } $script:state ([ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false))
        }
    }
    AfterAll { Remove-Item -LiteralPath $script:bucket -Recurse -Force -ErrorAction Ignore }
    BeforeEach {
        $script:state = & $script:M { param($c, $i, $d) New-PickerState -Catalog $c -Installed $i -Detail $d -Rerun $true } $script:catalog $script:installed $script:detail
    }

    It 'shows [*] only where there is a newer version, and "latest" where there is none' {
        Get-Line 'old' | Should -Match '\[\*\] old$'
        Get-Line 'current' | Should -Match '\[x\] current  \(latest\)$'
        Get-Line 'silent' | Should -Match '\[x\] silent$' -Because 'nothing can say whether it is the latest'
    }

    It 'still says that an unchecked app has an update' {
        $null = Send-Key Spacebar -On 'old'
        Get-Line 'old' | Should -Match '\[=\] old  \(update available\)$'
        (Get-Screen | Select-Object -Last 2) -join ' ' | Should -Match 'Update: 1\.0 -> 1\.1\.'
    }

    It 'counts and reviews real updates only' {
        (Get-Screen) -join "`n" | Should -Match '0 new   1 upgrades   0 needed'
        $null = Send-Key Enter
        $review = (Get-Screen) -join "`n"
        $review | Should -Match 'Press Enter to install or update 1 item '
        $review | Should -Match 'Checked again \(installed, no newer version known\) \(2\)'
    }

    It 'asks every engine what is outdated, and passes on what it cannot say' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-UninstallEntryRow { @{ Name = 'foreign'; Id = 'ARP\Machine\X64\F'; ProductCode = 'F'; Installed = '1.0' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoRecordMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackagePresence { @{ Present = $false } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex {
            @{ Unsure = $global:unsure; winget = @{ 't.old' = @{ Name = 'x'; Id = 'T.Old'; Installed = '1.0'; Available = '1.1' }; 't.current' = @{ Name = 'y'; Id = 'T.Current'; Installed = '2.0'; Available = '' } } }
        }
        $global:unsure = @{ winget = $true }
        $detail = @{}
        $null = & $script:M { param($c, $d) Get-InstalledPackageMap -Catalog $c -Detail $d } $script:catalog $detail
        $detail['winget|T.Old'].UpdateAvailable | Should -BeTrue
        $detail['winget|T.Current'].UpdateAvailable | Should -BeNullOrEmpty -Because 'an engine that is offline cannot call it the latest'
        Remove-Variable unsure -Scope Global
        $detail = @{}
        $map = & $script:M { param($c, $d) Get-InstalledPackageMap -Catalog $c -Detail $d } $script:catalog $detail
        $map['winget|T.Old'] | Should -BeTrue
        $detail['winget|T.Old'].UpdateAvailable | Should -BeTrue
        $detail['winget|T.Old'].Available | Should -Be '1.1'
        $detail['winget|T.Current'].UpdateAvailable | Should -BeFalse
        $detail.ContainsKey('winget|T.Helper') | Should -BeFalse -Because 'it is not installed'
        $map['scoop|extras/foreign'] | Should -Be 'Elsewhere'
        $detail['scoop|extras/foreign'].Move.CanMove | Should -BeTrue
    }

    It 'can still confirm a run that only checks apps again' {
        $null = Send-Key Spacebar -On 'old'
        $null = Send-Key Enter
        (Get-Screen)[0] | Should -Match 'Press Enter to check 2 items again'
        Send-Key Y -Char 'y' | Should -Be 'Confirm'
    }

    It 'names who installed an app, and gives no box to one it cannot change' {
        Get-Line 'foreign' | Should -Match '\[=\] foreign  \(from Chocolatey\)$'
        Get-Line 'stuck' | Should -Match '[^\]]    stuck  \(from more than one installer\)$'
        $null = Send-Key Spacebar -On 'stuck'
        $script:state.Message | Should -Be 'stuck: There is more than one copy.'
        $script:state.Moved.Count | Should -Be 0
    }

    It 'fits 80 columns with everything marked, whatever it says' {
        $script:state.Detail['scoop|extras/foreign'].Move.From = 'its own installer'
        $null = Send-Key Spacebar -On 'foreign'
        $null = Send-Key R -Char 'r' -On 'silent'
        foreach ($on in 'Main', 'foreign', 'silent', 'old') {
            $null = Send-Key Home -On $on
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
            $script:state.Cursor = [array]::IndexOf(@($rows.Node.Name), $on)
            @(Get-Screen | Where-Object { $_ -match ' new   ' })[0] | Should -Not -Match '~\s*$' -Because $on
        }
        # Every step of a group's Space, not only the first (#727).
        $script:state.Cursor = 0
        foreach ($step in 1..4) {
            & $script:M { param($s) Invoke-PickerKey -State $s -Key ([ConsoleKeyInfo]::new(' ', 'Spacebar', $false, $false, $false)) } $script:state | Out-Null
            @(Get-Screen | Where-Object { $_ -match ' new   ' })[0] | Should -Not -Match '~\s*$' -Because "step $step"
        }
        $notes = & $script:M { param($s) $m = $s.Detail['scoop|extras/foreign'].Move; foreach ($i in 'winget', 'scoop') { $s.Leaves['scoop|extras/foreign'].Package.Installer = $i; Get-PickerMoveNote -State $s -Identity 'scoop|extras/foreign' } } $script:state
        & $script:M { param($s) $s.Leaves['scoop|extras/foreign'].Package.Installer = 'scoop' } $script:state
        $script:state.Detail['scoop|extras/foreign'].Move.From = 'Chocolatey'
        $notes | Should -HaveCount 4
        # 6 + 2 per level: room for an item five levels down.
        $notes | ForEach-Object { $_.Length | Should -BeLessThan 63 }
    }

    It 'marks an app to be moved with Space, and takes the mark off again' {
        $null = Send-Key Spacebar -On 'foreign'
        Get-Line 'foreign' | Should -Match '\[>\] foreign'
        (Get-Screen) -join "`n" | Should -Match '1 needed   1 to move' -Because 'what the moved app needs comes with it'
        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $script:state
        $plan.Moves.Name | Should -Be 'foreign'
        $plan.Moves.Machine | Should -BeTrue
        @($plan.ByBundle.Values.Names) | Should -Not -Contain 'foreign'
        $plan.Kept | Should -Not -Contain 'foreign'
        $null = Send-Key Enter
        $review = (Get-Screen) -join "`n"
        $review | Should -Match 'Press Enter to .*MOVE 1 item'
        $review | Should -Match 'From Chocolatey to Scoop\.(?s:.*)The old copy is uninstalled first; its settings may go\.'
        $null = Send-Key Escape
        $null = Send-Key Spacebar -On 'foreign'
        Get-Line 'foreign' | Should -Match '\[=\] foreign'
    }

    It 'never marks a move with <Key> or a group' -ForEach @(@{ Key = 'A'; Char = 'a' }, @{ Key = 'D'; Char = 'd' }, @{ Key = 'N'; Char = 'n' }) {
        $null = Send-Key Spacebar -On 'foreign'
        $null = Send-Key $Key -Char $Char
        $script:state.Moved.Count | Should -Be 0
        1..3 | ForEach-Object { $null = Send-Key Spacebar -On 'Main'; $script:state.Moved.Count | Should -Be 0 }
    }

    It 'moves what the owner marked, and nothing else (Install-Package)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext { [pscustomobject]@{ Elevated = $true } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { foreach ($k in $script:detail.Keys) { $Detail[$k] = $script:detail[$k] }; $script:installed }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            & (Get-Module MarkMichaelis.ScoopBucket) {
                param($c, $i, $d)
                $state = New-PickerState -Catalog $c -Installed $i -Detail $d
                Set-PickerSelection -State $state -Mode None
                Switch-PickerNode -State $state -Node ($c.Roots[0].Children | Where-Object Name -EQ 'foreign')
                Get-PickerPlan -State $state
            } $Catalog $Installed $Detail
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageMove { [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $Name; Bundle = $Bundle } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall { }
        $rows = @(Install-Package -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket 6>$null)
        $rows.Name | Should -Be 'foreign'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageMove -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall -Times 0 -Exactly
    }

    It 'hands the admin moves to the elevated window (<Choice>)' -ForEach @(@{ Choice = 'Elevate' }, @{ Choice = 'Skip' }) {
        $global:elevatedMoves = $null
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext { [pscustomobject]@{ Elevated = $false; Interactive = $true } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Read-ElevationChoice { $global:elevationLabels = $Label; $Choice }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedInstallBatch { $global:elevatedMoves = $Admin.Moves; [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = 'foreign' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            [pscustomobject]@{ ByBundle = @{}; Manifests = @(); First = @(); RemoveByBundle = @(); RemoveManifests = @()
                Moves = @([pscustomobject]@{ BundlePath = (Join-Path $script:bucket 'Main.ps1'); Bundle = 'Main'; Name = 'foreign'; Skip = @(); Machine = $true }) }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageMove { throw 'not in this window' }
        $rows = @(Install-Package -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket 6>$null)
        $global:elevationLabels | Should -Be 'foreign (move)'
        if ($Choice -eq 'Elevate') { $global:elevatedMoves.Labels | Should -Be 'foreign' } else { $rows.Reason | Should -Match 'not moved' }
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageMove -Times 0 -Exactly
        Remove-Variable elevatedMoves, elevationLabels -Scope Global -ErrorAction Ignore
    }
}
