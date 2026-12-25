<#
.SYNOPSIS
    Light-suite Pester coverage for Uninstall-Package and the per-engine
    uninstall dispatch (Invoke-PackageUninstall + Uninstall-*Package).
#>

BeforeAll {
    $script:moduleManifest = Resolve-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1')
    Import-Module $script:moduleManifest -Force
}

Describe 'Uninstall engine dispatchers' -Tag 'Light','Module' {

    Context 'Uninstall-WingetPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Uninstall-WingetPackage }
        }

        It 'returns NotInstalled when winget list returns non-zero' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                $global:LASTEXITCODE = 1
                return ''
            }
            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'NotInstalled'
        }

        It 'invokes winget uninstall --id <Id> --silent and adds --scope machine for global' {
            $script:captured = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 0; return 'row' }
                $script:captured = $args
                $global:LASTEXITCODE = 0
                return ''
            }
            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id'; Scope='global' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Uninstalled'
            $script:captured[0] | Should -Be 'uninstall'
            ($script:captured -contains '--id')     | Should -BeTrue
            ($script:captured -contains 'Test.Id')  | Should -BeTrue
            ($script:captured -contains '--silent') | Should -BeTrue
            $hasScope = $false
            for ($i=0; $i -lt $script:captured.Count; $i++) {
                if ($script:captured[$i] -eq '--scope' -and $script:captured[$i+1] -eq 'machine') { $hasScope = $true }
            }
            $hasScope | Should -BeTrue
        }

        It 'omits --scope machine for user-scoped packages' {
            $script:captured = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 0; return 'row' }
                $script:captured = $args
                $global:LASTEXITCODE = 0
                return ''
            }
            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id'; Scope='user' }
            $null = & $script:Engine -Package $pkg
            ($script:captured -contains '--scope') | Should -BeFalse
        }

        It 'returns Failed when winget exits non-zero' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 0; return 'row' }
                $global:LASTEXITCODE = 5
                return 'error'
            }
            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id' }
            $r = & $script:Engine -Package $pkg
            $r.State  | Should -Be 'Failed'
            $r.Reason | Should -Match '5'
        }
    }

    Context 'Uninstall-ScoopPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Uninstall-ScoopPackage }
        }

        It 'strips the bucket prefix and calls scoop uninstall -g with the bare app name' {
            $script:captured = $null
            # The read-only presence probe still goes through the in-process
            # `scoop` wrapper; the mutating `scoop uninstall` goes out of
            # process via Invoke-ScoopCommand (#451).
            Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
                if ($args[0] -eq 'list' -and -not $script:captured) { return [pscustomobject]@{ Name = 'ripgrep'; Version = '13.0.0' } }
                $global:LASTEXITCODE = 0
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand {
                $script:captured = $ArgumentList
                $global:LASTEXITCODE = 0
                return ''
            }
            $pkg = [Package]@{ Name='ripgrep'; Installer='scoop'; Id='main/ripgrep' }
            $r = & $script:Engine -Package $pkg
            $r.State           | Should -Be 'Uninstalled'
            $script:captured[0] | Should -Be 'uninstall'
            # Scope mirrors Install-ScoopPackage: 'global' is the [Package]
            # default, and `scoop uninstall <app>` without -g cannot remove a
            # global install at all -- it exits non-zero having done nothing
            # (#464). The bucket prefix is still stripped.
            $script:captured[1] | Should -Be '-g'
            $script:captured[2] | Should -Be 'ripgrep'
        }

        It 'returns Failed when scoop refuses, with exit code 0, to remove a global app without admin rights (#520)' {
            Mock -ModuleName MarkMichaelis.ScoopBucket scoop { [pscustomobject]@{ Name = '7zip'; Version = '24.0' } }
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand {
                $global:LASTEXITCODE = 0
                'ERROR You need admin rights to uninstall global apps.'
            }
            $r = & $script:Engine -Package ([Package]@{ Name = '7-Zip'; Installer = 'scoop'; Id = 'main/7zip' })
            $r.State  | Should -Be 'Failed'
            $r.Reason | Should -Match 'admin rights'
        }

        It 'returns Failed when scoop exits 0 but the app is still installed (#520)' {
            Mock -ModuleName MarkMichaelis.ScoopBucket scoop { [pscustomobject]@{ Name = '7zip'; Version = '24.0' } }
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand {
                $global:LASTEXITCODE = 0
                'ERROR The following instances of "7zip" are still running. Close them and try again.'
            }
            $r = & $script:Engine -Package ([Package]@{ Name = '7-Zip'; Installer = 'scoop'; Id = 'main/7zip' }) -InformationVariable shown 6>$null
            @($r)     | Should -HaveCount 1 -Because 'the output of scoop is shown, not returned'
            "$shown"  | Should -Match 'still running'
            $r.State  | Should -Be 'Failed'
            $r.Reason | Should -Match 'still installed'
        }

        It 'returns Uninstalled when only the copy in the other scope is left' {
            $script:copies = 2
            Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
                1..$script:copies | ForEach-Object { [pscustomobject]@{ Name = '7zip'; Version = '24.0' } }
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand { $script:copies = 1; $global:LASTEXITCODE = 0 }
            $r = & $script:Engine -Package ([Package]@{ Name = '7-Zip'; Installer = 'scoop'; Id = 'main/7zip' })
            $r.State | Should -Be 'Uninstalled'
        }

        It 'returns NotInstalled when scoop list has no row' {
            Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 0
                return ''
            }
            $pkg = [Package]@{ Name='ripgrep'; Installer='scoop'; Id='main/ripgrep' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'NotInstalled'
        }
    }

    Context 'Uninstall-ChocoPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Uninstall-ChocoPackage }
        }
        # Chocolatey is present unless a test says otherwise (#624).
        BeforeEach { Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $true } }

        It 'returns NotInstalled without calling choco when Chocolatey is absent (#624)' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $false }
            Mock -ModuleName MarkMichaelis.ScoopBucket choco { throw 'choco must not run' }
            $r = & $script:Engine -Package ([Package]@{ Name='geo'; Installer='choco'; Id='geosetter' })
            $r.State | Should -Be 'NotInstalled'
        }

        It 'calls choco uninstall with -y flag when installed' {
            $script:captured = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return 'nodejs 18.0.0' }
                $script:captured = $args
                $global:LASTEXITCODE = 0
                return ''
            }
            $pkg = [Package]@{ Name='nodejs'; Installer='choco'; Id='nodejs' }
            $r = & $script:Engine -Package $pkg
            $r.State           | Should -Be 'Uninstalled'
            $script:captured[0] | Should -Be 'uninstall'
            $script:captured[1] | Should -Be 'nodejs'
            ($script:captured -contains '-y') | Should -BeTrue
        }

        It 'returns NotInstalled when choco list has no row' {
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 0
                return ''
            }
            $pkg = [Package]@{ Name='nodejs'; Installer='choco'; Id='nodejs' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'NotInstalled'
        }

        It 'maps choco exit 1605 to NotInstalled' {
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return 'nodejs 18.0.0' }
                $global:LASTEXITCODE = 1605
                return ''
            }
            $pkg = [Package]@{ Name='nodejs'; Installer='choco'; Id='nodejs' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'NotInstalled'
        }
    }

    Context 'Uninstall-NpmGlobalPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Uninstall-NpmGlobalPackage }
        }

        It 'returns Failed when npm not on PATH' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { return $null } -ParameterFilter { $Name -in @('npm','npm.cmd') }
            $pkg = [Package]@{ Name='claude-code'; Installer='npmGlobal'; Id='@anthropic-ai/claude-code' }
            $r = & $script:Engine -Package $pkg
            $r.State  | Should -Be 'Failed'
            $r.Reason | Should -Match 'npm'
        }
    }

    Context 'Uninstall engines: the command each one runs' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $true }
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-WingetPackageInstalled { @{ Installed = $true; Id = 'Test.Id'; Reason = '' } }
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { [pscustomobject]@{ Name = $Name } } -ParameterFilter { $Name -in 'npm', 'npm.cmd', 'dotnet' }
            $tool = {
                $global:LASTEXITCODE = 0
                if ($args -contains 'list') { 'test-id 1.0.0'; '+-- test-id@1.0.0'; return }
                $script:toolArgs = @($args)
                'Removing test-id...'
                'Done.'
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket winget $tool
            Mock -ModuleName MarkMichaelis.ScoopBucket choco $tool
            Mock -ModuleName MarkMichaelis.ScoopBucket npm.cmd $tool
            Mock -ModuleName MarkMichaelis.ScoopBucket dotnet $tool
        }

        It '<Installer> runs: <Expected>' -ForEach @(
            @{ Installer = 'winget'; Engine = 'Uninstall-WingetPackage'; Expected = 'uninstall --id Test.Id --exact --silent --accept-source-agreements --scope machine' }
            @{ Installer = 'choco'; Engine = 'Uninstall-ChocoPackage'; Expected = 'uninstall test-id -y' }
            @{ Installer = 'npmGlobal'; Engine = 'Uninstall-NpmGlobalPackage'; Expected = 'uninstall -g test-id' }
            @{ Installer = 'dotnetTool'; Engine = 'Uninstall-DotnetToolPackage'; Expected = 'tool uninstall --global test-id' }
        ) {
            $package = [Package]@{ Name = 'Test'; Installer = $Installer; Id = 'test-id' }
            $r = & (Get-Module MarkMichaelis.ScoopBucket) { param($n, $p) & $n -Package $p } $Engine $package
            $r.State | Should -Be 'Uninstalled'
            $script:toolArgs -join ' ' | Should -Be $Expected
        }
    }

    Context 'Uninstall-DotnetToolPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Uninstall-DotnetToolPackage }
        }

        It 'returns Failed when dotnet not on PATH' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { return $null } -ParameterFilter { $Name -eq 'dotnet' }
            $pkg = [Package]@{ Name='poshmcp'; Installer='dotnetTool'; Id='poshmcp' }
            $r = & $script:Engine -Package $pkg
            $r.State  | Should -Be 'Failed'
            $r.Reason | Should -Match 'dotnet'
        }
    }
}

Describe 'Invoke-PackageUninstall pipeline' -Tag 'Light','Module' {

    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-WingetPackage     { return @{ State='Uninstalled'; Reason=$null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-ScoopPackage      { return @{ State='Uninstalled'; Reason=$null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-ChocoPackage      { return @{ State='Uninstalled'; Reason=$null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-NpmGlobalPackage  { return @{ State='Uninstalled'; Reason=$null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-DotnetToolPackage { return @{ State='Uninstalled'; Reason=$null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Remove-PackageCompletionBlock { return [pscustomobject]@{ Cli=$Cli; Action='Removed' } }
    }

    It 'dispatches packages to the correct per-installer uninstall' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A' }
            [Package]@{ Name='B'; Installer='choco';  Id='b' }
            [Package]@{ Name='C'; Installer='scoop';  Id='main/c' }
        )
        $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $r.Count | Should -Be 3
        ($r | ForEach-Object Status) -join ',' | Should -Be 'Uninstalled,Uninstalled,Uninstalled'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Uninstall-WingetPackage -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Uninstall-ChocoPackage  -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Uninstall-ScoopPackage  -Times 1 -Exactly
    }

    It 'records NotInstalled when the engine reports NotInstalled' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Uninstall-WingetPackage {
            return @{ State='NotInstalled'; Reason='probe said no' }
        }
        $pkgs = [Package[]]@([Package]@{ Name='A'; Installer='winget'; Id='Foo.A' })
        $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $r[0].Status | Should -Be 'NotInstalled'
        $r[0].Reason | Should -Match 'probe said no'
    }

    It 'invokes CustomUninstallScript for Installer=custom' {
        $script:customRan = $false
        $pkgs = [Package[]]@(
            [Package]@{
                Name='Readwise'; Installer='custom'
                CustomInstallScript   = { }
                CustomUninstallScript = { $script:customRan = $true }
            }
        )
        $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $script:customRan | Should -BeTrue
        $r[0].Status | Should -Be 'Uninstalled'
    }

    It 'returns only PackageResult rows when a custom uninstall script writes output' {
        $pkgs = [Package[]]@(
            [Package]@{ Name = 'Chatty'; Installer = 'custom'; CustomInstallScript = { }; CustomUninstallScript = { 'removed a file'; 42 } }
        )
        $r = @(Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion 6>$null)
        $r.Count     | Should -Be 1
        $r[0].Status | Should -Be 'Uninstalled'
    }

    It 'a custom uninstall script that throws becomes a Failed row, and the next package still goes' {
        $pkgs = [Package[]]@(
            [Package]@{ Name = 'Broken'; Installer = 'custom'; CustomInstallScript = { }; CustomUninstallScript = { throw 'locked file' } }
            [Package]@{ Name = 'Other'; Installer = 'winget'; Id = 'Foo.Other' }
        )
        $r = @(Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion -ErrorAction SilentlyContinue)
        ($r | Where-Object Name -EQ 'Broken').Status | Should -Be 'Failed'
        ($r | Where-Object Name -EQ 'Broken').Reason | Should -Match 'locked file'
        ($r | Where-Object Name -EQ 'Other').Status  | Should -Be 'Uninstalled'
    }

    It 'records Skipped when Installer=custom has no CustomUninstallScript' {
        $pkgs = [Package[]]@(
            [Package]@{
                Name='Readwise'; Installer='custom'
                CustomInstallScript = { }
            }
        )
        $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $r[0].Status | Should -Be 'Skipped'
        $r[0].Reason | Should -Match 'no CustomUninstallScript'
    }

    It 'honors -DryRun: engines receive -WhatIf and presence probe is skipped' {
        $pkgs = [Package[]]@([Package]@{ Name='A'; Installer='winget'; Id='Foo.A' })
        $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion -DryRun
        $r[0].Status | Should -Be 'Uninstalled'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Uninstall-WingetPackage -Times 1 -Exactly -ParameterFilter { $WhatIf -eq $true }
    }

    It '-DryRun does not strip completion blocks' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'; CliCommands=@('gh'); Completion='pscompletions'; ExpectedCompletions=@{ gh = @('auth','repo','pr') } }
        )
        $null = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -DryRun
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Remove-PackageCompletionBlock -Times 0
    }

    It '-KeepCompletion skips Remove-PackageCompletionBlock' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'; CliCommands=@('gh'); Completion='pscompletions'; ExpectedCompletions=@{ gh = @('auth','repo','pr') } }
        )
        $null = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -KeepCompletion
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Remove-PackageCompletionBlock -Times 0
    }

    It 'removes completion blocks for every CliCommand by default' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'; CliCommands=@('foo','bar'); Completion='pscompletions'; ExpectedCompletions=@{ foo = @('a','b','c'); bar = @('a','b','c') } }
        )
        $null = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Remove-PackageCompletionBlock -Times 2
    }

    It 'skips CISkip packages when $env:CI is truthy' {
        $oldCi = $env:CI
        $env:CI = 'true'
        try {
            $pkgs = [Package[]]@(
                [Package]@{ Name='Pushbullet'; Installer='winget'; Id='Foo.PB'; CISkip='no machine-scope installer' }
                [Package]@{ Name='Other';      Installer='winget'; Id='Foo.X' }
            )
            $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
            ($r | Where-Object Name -eq 'Pushbullet').Status | Should -Be 'Skipped'
            ($r | Where-Object Name -eq 'Other').Status      | Should -Be 'Uninstalled'
        } finally {
            if ($null -eq $oldCi) { Remove-Item Env:\CI -ErrorAction Ignore }
            else { $env:CI = $oldCi }
        }
    }

    It 'emits PackageResult objects tagged with Operation=Uninstall' {
        $pkgs = [Package[]]@([Package]@{ Name='A'; Installer='winget'; Id='Foo.A' })
        $r = Invoke-PackageUninstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $r | Should -Not -BeNullOrEmpty
        $r[0] | Should -BeOfType ([PackageResult])
        $r[0].Operation | Should -Be 'Uninstall'
        $r[0].Bundle    | Should -Be 'Test'
    }
}

Describe 'Remove-PackageCompletionBlock' -Tag 'Light','Module' {

    BeforeAll {
        $script:Register   = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Register-PackageCompletion }
        $script:RemoveFn   = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Remove-PackageCompletionBlock }
        $script:profileDir = Join-Path $TestDrive 'uninstall-profile-dir'
        New-Item -ItemType Directory -Path $script:profileDir -Force | Out-Null
    }

    BeforeEach {
        $script:profilePath = Join-Path $script:profileDir "profile-$([guid]::NewGuid()).ps1"
    }

    It 'strips a previously registered sentinel block' {
        $null = & $script:Register -Cli 'rmcli' `
            -NativeCommand { 'Register-ArgumentCompleter -CommandName rmcli -ScriptBlock { ''hi'' }' } `
            -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        (Get-Content $script:profilePath -Raw) | Should -Match 'ScoopBucket:CliCompletion:rmcli:BEGIN'

        $r = & $script:RemoveFn -Cli 'rmcli' -ProfilePath $script:profilePath -Confirm:$false
        $r.Action | Should -Be 'Removed'
        (Get-Content $script:profilePath -Raw) | Should -Not -Match 'ScoopBucket:CliCompletion:rmcli:BEGIN'
    }

    It 'returns NotPresent when the profile has no matching block' {
        Set-Content -Path $script:profilePath -Value '# nothing here' -Encoding UTF8
        $r = & $script:RemoveFn -Cli 'nope' -ProfilePath $script:profilePath -Confirm:$false
        $r.Action | Should -Be 'NotPresent'
    }

    It 'returns NotPresent when the profile file does not exist' {
        $r = & $script:RemoveFn -Cli 'nope' -ProfilePath (Join-Path $TestDrive 'absent.ps1') -Confirm:$false
        $r.Action | Should -Be 'NotPresent'
    }

    It 'leaves blocks for other CLIs untouched' {
        $null = & $script:Register -Cli 'keepme' -NativeCommand { 'Register-ArgumentCompleter -CommandName keepme -ScriptBlock { } ' } `
            -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        $null = & $script:Register -Cli 'goaway' -NativeCommand { 'Register-ArgumentCompleter -CommandName goaway -ScriptBlock { } ' } `
            -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false

        $null = & $script:RemoveFn -Cli 'goaway' -ProfilePath $script:profilePath -Confirm:$false

        $after = Get-Content $script:profilePath -Raw
        $after | Should -Match 'ScoopBucket:CliCompletion:keepme:BEGIN'
        $after | Should -Not -Match 'ScoopBucket:CliCompletion:goaway:BEGIN'
    }
}

Describe 'Uninstall-Package dispatch (bundle + name)' -Tag 'Light','Module' {

    BeforeAll {
        $script:repoRoot   = Split-Path -Parent $PSScriptRoot
        $script:psd1       = Join-Path $script:repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'

        $script:tmpBucket = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-uninstall-test-$([guid]::NewGuid().ToString('N'))")
        New-Item -ItemType Directory -Path $script:tmpBucket | Out-Null

        $bundleText = @"
`$scoopBucketPsd1 = '$($script:psd1 -replace "'","''")'
if (Test-Path `$scoopBucketPsd1) { Import-Module `$scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }

`$Packages = [Package[]]@(
    [Package]@{ Name = 'alpha'; Installer = 'winget'; Id = 'Test.Alpha' }
    [Package]@{ Name = 'bravo'; Installer = 'winget'; Id = 'Test.Bravo' }
    [Package]@{ Name = 'charlie'; Installer = 'choco'; Id = 'charlie' }
)

Invoke-PackageInstall -Packages `$Packages -Bundle 'UninstTestBundle'
"@
        Set-Content -Path (Join-Path $script:tmpBucket 'UninstTestBundle.ps1') -Value $bundleText -Encoding UTF8

        $bundleManifest = @{
            '$schema'  = 'https://raw.githubusercontent.com/lukesampson/scoop/master/schema.json'
            version   = '1.00.000'
            url       = @('https://example.invalid/test-bundle')
            installer = @{ script = @('& "$dir\\UninstTestBundle.ps1"') }
        }
        Set-Content -LiteralPath (Join-Path $script:tmpBucket 'UninstTestBundle.json') `
            -Value ($bundleManifest | ConvertTo-Json -Depth 4) -Encoding UTF8
    }

    AfterAll {
        if ($script:tmpBucket -and (Test-Path $script:tmpBucket)) {
            Remove-Item -LiteralPath $script:tmpBucket -Recurse -Force -ErrorAction Ignore
        }
    }

    It 'dispatches a single package by Name (DryRun plans without invoking engines)' {
        $output = Uninstall-Package -Name 'alpha' -DryRun -SkipCompletion -BucketPath $script:tmpBucket -Verbose *>&1 | Out-String
        $output | Should -Match "dispatching alpha via UninstTestBundle"
        $output | Should -Match "Invoke-PackageUninstall: UninstTestBundle \(1 packages\)"
        $output | Should -Match "\[uninstall\] \[winget\] alpha"
        $output | Should -Not -Match "\[uninstall\] \[winget\] bravo"
    }

    It 'dispatches every package when given the bundle name' {
        $output = Uninstall-Package -Name 'UninstTestBundle' -DryRun -SkipCompletion -BucketPath $script:tmpBucket -Verbose *>&1 | Out-String
        $output | Should -Match "dispatching bundle 'UninstTestBundle' \(all packages\)"
        $output | Should -Match "\[uninstall\] \[winget\] alpha"
        $output | Should -Match "\[uninstall\] \[winget\] bravo"
        $output | Should -Match "\[uninstall\] \[choco\] charlie"
    }

    It 'throws a helpful error when neither package, bundle, nor manifest matches' {
        { Uninstall-Package -Name 'NoSuchPkg' -DryRun -SkipCompletion -BucketPath $script:tmpBucket } |
            Should -Throw -ExpectedMessage "*no bundle declares a package named 'NoSuchPkg'*"
    }
}

Describe 'Uninstall-Package -- Companions cascade' -Tag 'Light','Module' {

    BeforeAll {
        $script:repoRoot2 = Split-Path -Parent $PSScriptRoot
        $script:psd1b     = Join-Path $script:repoRoot2 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'

        $script:tmpBucket2 = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-uninstall-comp-$([guid]::NewGuid().ToString('N'))")
        New-Item -ItemType Directory -Path $script:tmpBucket2 | Out-Null

        $bundleText = @"
`$scoopBucketPsd1 = '$($script:psd1b -replace "'","''")'
if (Test-Path `$scoopBucketPsd1) { Import-Module `$scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }

`$Packages = [Package[]]@(
    [Package]@{ Name = 'Owner'; Installer = 'winget'; Id = 'Test.Owner'; Companions = @('OwnerCli') }
    [Package]@{
        Name        = 'OwnerCli'
        Installer   = 'winget'
        Id          = 'Test.OwnerCli'
        CliCommands = @('ownercli')
        Completion  = 'native'
        DependsOn   = @('Owner')
        NativeCommandScript = { 'noop' }
        ExpectedCompletions = @{ ownercli = @('--help') }
    }
    [Package]@{ Name = 'Unrelated'; Installer = 'winget'; Id = 'Test.Unrelated' }
)

Invoke-PackageInstall -Packages `$Packages -Bundle 'CompTestBundle'
"@
        Set-Content -Path (Join-Path $script:tmpBucket2 'CompTestBundle.ps1') -Value $bundleText -Encoding UTF8

        $bundleManifest = @{
            '$schema'  = 'https://raw.githubusercontent.com/lukesampson/scoop/master/schema.json'
            version   = '1.00.000'
            url       = @('https://example.invalid/test-bundle')
            installer = @{ script = @('& "$dir\\CompTestBundle.ps1"') }
        }
        Set-Content -LiteralPath (Join-Path $script:tmpBucket2 'CompTestBundle.json') `
            -Value ($bundleManifest | ConvertTo-Json -Depth 4) -Encoding UTF8
    }

    AfterAll {
        if ($script:tmpBucket2 -and (Test-Path $script:tmpBucket2)) {
            Remove-Item -LiteralPath $script:tmpBucket2 -Recurse -Force -ErrorAction Ignore
        }
    }

    It 'uninstalling the owner cascades to its Companions (CLI removed before owner)' {
        $output = Uninstall-Package -Name 'Owner' -DryRun -SkipCompletion -BucketPath $script:tmpBucket2 -Verbose *>&1 | Out-String
        # Both must appear in the plan
        $output | Should -Match '\[uninstall\] \[winget\] Owner \(Test\.Owner\)'
        $output | Should -Match '\[uninstall\] \[winget\] OwnerCli \(Test\.OwnerCli\)'
        # And the CLI must precede the desktop owner (reverse of install order)
        $cliIdx   = $output.IndexOf('[uninstall] [winget] OwnerCli (Test.OwnerCli)')
        $ownerIdx = $output.IndexOf('[uninstall] [winget] Owner (Test.Owner)')
        $cliIdx | Should -BeGreaterThan -1
        $cliIdx | Should -BeLessThan $ownerIdx
        # And we should not pull in unrelated packages
        $output | Should -Not -Match '\[uninstall\] \[winget\] Unrelated'
    }

    It 'uninstalling the CLI directly does NOT pull in the owner (cascade is owner -> companion only)' {
        $output = Uninstall-Package -Name 'OwnerCli' -DryRun -SkipCompletion -BucketPath $script:tmpBucket2 -Verbose *>&1 | Out-String
        $output | Should -Match '\[uninstall\] \[winget\] OwnerCli \(Test\.OwnerCli\)'
        $output | Should -Not -Match '\[uninstall\] \[winget\] Owner \(Test\.Owner\)'
    }
}

Describe 'Uninstall-Package -Confirm (#737)' -Tag 'Light', 'Module' {
    BeforeAll {
        # The question needs a host that can ask, so a child process runs the
        # command and reads the answers from its standard input.
        $script:bucket = Join-Path $TestDrive 'bucket'
        $null = New-Item $script:bucket -ItemType Directory
        Set-Content (Join-Path $script:bucket 'ConfirmBundle.ps1') @"
Import-Module '$($script:moduleManifest -replace "'", "''")'
`$Packages = [Package[]]@(
    [Package]@{ Name = 'alpha'; Installer = 'custom'; CustomInstallScript = { }; CustomUninstallScript = { Set-Content (Join-Path '$TestDrive' 'alpha.removed') 'x' } }
    [Package]@{ Name = 'bravo'; Installer = 'custom'; CustomInstallScript = { }; CustomUninstallScript = { Set-Content (Join-Path '$TestDrive' 'bravo.removed') 'x' } }
)
Invoke-PackageInstall -Packages `$Packages -Bundle 'ConfirmBundle'
"@
        Set-Content (Join-Path $script:bucket 'ConfirmBundle.json') '{ "version": "1.0", "url": "https://example.invalid/x", "installer": { "script": "ConfirmBundle.ps1" } }'
        $script:child = Join-Path $TestDrive 'child.ps1'
        Set-Content $script:child @"
param([string]`$Confirm)
Import-Module '$($script:moduleManifest -replace "'", "''")' -Force
`$extra = @{}
if (`$Confirm -eq 'preference') { `$global:ConfirmPreference = 'Low' } elseif (`$Confirm) { `$extra.Confirm = `$Confirm -eq 'yes' }
Uninstall-Package ConfirmBundle -BucketPath '$($script:bucket)' -SkipCompletion @extra |
    ForEach-Object { "ROW `$(`$_.Name) `$(`$_.Status) `$(`$_.Reason)" }
"UNREAD `$([Console]::In.ReadLine())"
"@
        $script:uninstall = {
            param([string]$Confirm, [string[]]$Answers)
            Remove-Item (Join-Path $TestDrive '*.removed')
            # Windows does not write the questions to redirected output. So the
            # line after the answers tells how many were asked: one question too
            # many reads it.
            $pwsh = (Get-Process -Id $PID).Path
            $output = $Answers + 'end of answers' | & $pwsh -NoProfile -File $script:child -Confirm $Confirm 2>&1 | Out-String
            [pscustomobject]@{
                Output  = $output
                Rows    = @([regex]::Matches($output, '(?m)^ROW (.*?)\s*$') | ForEach-Object { $_.Groups[1].Value } | Sort-Object)
                Removed = @((Get-ChildItem $TestDrive -Filter '*.removed').BaseName | Sort-Object)
            }
        }
    }

    It 'asks once for each package, and leaves the one that is declined (<Confirm>)' -ForEach @(
        @{ Confirm = 'yes' }
        @{ Confirm = 'preference' }
    ) {
        # The last package goes first.
        $r = & $script:uninstall -Confirm $Confirm -Answers 'N', 'Y'
        $r.Rows | Should -Be 'alpha Uninstalled', 'bravo Skipped Not confirmed.' -Because $r.Output
        $r.Removed | Should -Be 'alpha'
        $r.Output | Should -Match '(?m)^UNREAD end of answers' -Because 'the steps inside an uninstall must not ask again'
    }

    It 'does not ask without -Confirm, or with -Confirm:$false' -ForEach @(
        @{ Confirm = '' }
        @{ Confirm = 'no' }
    ) {
        $r = & $script:uninstall -Confirm $Confirm -Answers @()
        $r.Removed | Should -Be 'alpha', 'bravo' -Because $r.Output
        $r.Output | Should -Match '(?m)^UNREAD end of answers' -Because 'nothing may be asked'
    }
}
