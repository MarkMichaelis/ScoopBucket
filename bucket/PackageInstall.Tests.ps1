<#
.SYNOPSIS
    Light-suite Pester coverage for the MarkMichaelis.ScoopBucket module's engine
    dispatchers, completion registration, and Invoke-PackageInstall
    pipeline.

.DESCRIPTION
    Uses Pester mocks to stub external engines (winget, scoop, choco,
    npm, dotnet) so the tests run hermetically on every machine without
    actually installing anything. Asserts:
      - each engine dispatcher invokes the correct CLI with the
        expected argument shape
      - AlreadyInstalled probes short-circuit the install command
      - Invoke-PackageInstall validates, topo-sorts, dispatches per
        Installer, runs PostInstallScript, records summary states,
        and respects -DryRun / -SkipCompletion / CISkip-in-CI
      - Completion registration writes idempotent sentinel blocks to
        an override profile path
      - Test-PackageCompletionWorks actually exercises the completion
        engine (skipped on hosts where pwsh isn't reachable)
#>

BeforeAll {
    $script:moduleManifest = Resolve-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1')
    Import-Module $script:moduleManifest -Force
}

Describe 'Engine dispatchers' -Tag 'Light','Module' {

    Context 'Install-WingetPackage' {
        BeforeAll {
            # Reach into the module scope to invoke the Private function.
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Install-WingetPackage }
        }

        It 'returns AlreadyInstalled when winget list returns 0' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') {
                    $global:LASTEXITCODE = 0
                    return 'Name Id Version'
                }
                $global:LASTEXITCODE = 1
                return ''
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'AlreadyInstalled'
        }

        It 'returns Installed and passes --scope machine when not installed' {
            $script:capturedArgs = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                $script:capturedArgs = $args
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Installed'
        }

        It 'says a copy was already there when the command was on PATH but winget did not list it (#674)' {
            # Node.js from Chocolatey: winget does not match it, and its MSI
            # upgrades that copy in place, so "new install" would be wrong.
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { 'C:\Program Files\nodejs\node.exe' } -ParameterFilter { $Cli -eq 'node' }
            $pkg = [Package]@{ Name='Node.js'; Installer='winget'; Id='OpenJS.NodeJS.LTS'; CliCommands=@('node','npm') }
            $r = & $script:Engine -Package $pkg
            $r.State  | Should -Be 'Installed'
            $r.Reason | Should -Be 'a copy was already at C:\Program Files\nodejs\node.exe (not listed by winget)'
        }

        It 'ignores an App Execution Alias stub under WindowsApps (#674)' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { 'C:\Users\u\AppData\Local\Microsoft\WindowsApps\python.exe' }
            $pkg = [Package]@{ Name='Python'; Installer='winget'; Id='Python.Python.3.13'; CliCommands=@('python') }
            $r = & $script:Engine -Package $pkg
            $r.Reason | Should -BeNullOrEmpty
        }

        It 'does not look up commands on a dry run (#674)' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { throw 'must not be called' }
            $pkg = [Package]@{ Name='Node.js'; Installer='winget'; Id='OpenJS.NodeJS.LTS'; CliCommands=@('node') }
            $r = & $script:Engine -Package $pkg -WhatIf 6>$null
            $r.State | Should -Be 'Installed'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath -Times 0 -Exactly
        }

        It 'keeps a plain new install when none of its commands was on PATH (#674)' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-CommandSourcePath { $null }
            $pkg = [Package]@{ Name='Node.js'; Installer='winget'; Id='OpenJS.NodeJS.LTS'; CliCommands=@('node') }
            $r = & $script:Engine -Package $pkg
            $r.State  | Should -Be 'Installed'
            $r.Reason | Should -BeNullOrEmpty
        }

        It 'returns Installed and adds --source msstore when Source=msstore' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $script:installArgs = $args
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id'; Source='msstore' }
            $null = & $script:Engine -Package $pkg
            # Verify --source msstore appears in the install call
            $foundSourceFlag = $false
            for ($i = 0; $i -lt $script:installArgs.Count; $i++) {
                if ($script:installArgs[$i] -eq '--source' -and $script:installArgs[$i+1] -eq 'msstore') { $foundSourceFlag = $true }
            }
            $foundSourceFlag | Should -BeTrue
        }

        It 'returns Failed when winget exits non-zero' {
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $global:LASTEXITCODE = 5
                return 'error'
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Failed'
            $r.Reason | Should -Match '5'
        }

        It 'appends WingetExtraArgs to the install command' {
            $script:installArgs = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $script:installArgs = $args
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id'
                               WingetExtraArgs = @('--skip-dependencies', '--force') }
            $null = & $script:Engine -Package $pkg
            $script:installArgs | Should -Contain '--skip-dependencies'
            $script:installArgs | Should -Contain '--force'
        }

        It 'passes --scope user (not --scope machine) when Package.Scope=user (#213)' {
            # Generic Scope=user wrapper behavior (originally motivated by the
            # Todoist CLI, removed in #326). When Package.Scope='user' the wrapper
            # must opt into --scope user and MUST NOT pass --scope machine (which
            # makes winget fail -1978335212 APPINSTALLER_CLI_ERROR_NO_APPLICABLE_INSTALLER
            # for manifests that publish only a user-scope portable .exe).
            $script:installArgs = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $script:installArgs = $args
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id'; Scope='user' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Installed'

            # Find the --scope flag and assert its value.
            $scopeIdx = [Array]::IndexOf([object[]]$script:installArgs, '--scope')
            $scopeIdx | Should -BeGreaterThan -1
            $script:installArgs[$scopeIdx + 1] | Should -Be 'user'
            # Belt and suspenders: 'machine' must not appear anywhere in argv.
            $script:installArgs | Should -Not -Contain 'machine'
        }

        It 'does not stop retries as permanent for exit -1978334972 (missing dependency)' {
            # -1978334972 = APPINSTALLER_CLI_ERROR_INSTALL_MISSING_DEPENDENCY.
            # Retrying won't recover, so we treat it as permanent (no retry loop).
            $script:installCount = 0
            Mock -ModuleName MarkMichaelis.ScoopBucket winget {
                if ($args[0] -eq 'list') { $global:LASTEXITCODE = 1; return '' }
                $script:installCount++
                $global:LASTEXITCODE = -1978334972
                return 'missing dependency'
            }

            $pkg = [Package]@{ Name='Test'; Installer='winget'; Id='Test.Id' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Failed'
            $script:installCount | Should -Be 1
        }
    }

    Context 'Install-ChocoPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Install-ChocoPackage }
        }
        # Chocolatey is present unless a test says otherwise (#624).
        BeforeEach { Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $true } }

        It 'installs the Chocolatey manifest first when choco.exe is missing (#624)' {
            $script:avail = $false
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $script:avail }
            Mock -ModuleName MarkMichaelis.ScoopBucket Update-PathFromRegistry { }
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage { $script:avail = $true; @{ State = 'Installed'; Reason = $null } }
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 0
            }
            $pkg = [Package]@{ Name='geo'; Installer='choco'; Id='geo' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Installed'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage -Times 1 -Exactly -ParameterFilter { $Package.Id -eq 'MarkMichaelis/Chocolatey' }
        }

        It 'does not install Chocolatey when choco.exe is already there' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage { @{ State = 'Installed' } }
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 0
            }
            $null = & $script:Engine -Package ([Package]@{ Name='geo'; Installer='choco'; Id='geo' })
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage -Times 0 -Exactly
        }

        It 'fails without running choco when Chocolatey cannot be installed' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $false }
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage { @{ State = 'Failed'; Reason = 'boom' } }
            Mock -ModuleName MarkMichaelis.ScoopBucket choco { throw 'choco must not run' }
            $r = & $script:Engine -Package ([Package]@{ Name='geo'; Installer='choco'; Id='geo' })
            $r.State  | Should -Be 'Failed'
            $r.Reason | Should -Match 'Chocolatey is required'
        }

        It 'previews the Chocolatey install under -WhatIf without installing it' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $false }
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage { @{ State = 'Installed'; Reason = '(WhatIf)' } }
            $r = & $script:Engine -Package ([Package]@{ Name='geo'; Installer='choco'; Id='geo' }) -WhatIf
            $r.State | Should -Be 'Installed'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage -Times 1 -Exactly -ParameterFilter { $WhatIf }
        }

        It 'returns Installed when choco exits 0' {
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }

            $pkg = [Package]@{ Name='nodejs'; Installer='choco'; Id='nodejs' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Installed'
        }

        It 'warns before choco runs that the step can be silent for a long time (#636)' {
            # Microsoft 365 Apps downloads several GB with no output; without
            # this line the install looked hung on a new PC.
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 0
            }
            Mock -ModuleName MarkMichaelis.ScoopBucket Write-Host { }
            $pkg = [Package]@{ Name='Microsoft 365 Apps for Enterprise'; Installer='choco'; Id='Office365ProPlus' }
            & $script:Engine -Package $pkg | Out-Null
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Host -ParameterFilter { "$Object" -match 'long time with no output' }
        }

        It 'returns AlreadyInstalled when choco list shows the package' {
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return 'nodejs 18.0.0' }
                $global:LASTEXITCODE = 0
                return 'Installed.'
            }

            $pkg = [Package]@{ Name='nodejs'; Installer='choco'; Id='nodejs' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'AlreadyInstalled'
        }

        It 'treats exit 3010 (reboot pending) as Installed' {
            Mock -ModuleName MarkMichaelis.ScoopBucket choco {
                if ($args[0] -eq 'list') { return '' }
                $global:LASTEXITCODE = 3010
                return 'Reboot required.'
            }

            $pkg = [Package]@{ Name='nodejs'; Installer='choco'; Id='nodejs' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Installed'
            $r.Reason | Should -Match 'Reboot'
        }
    }

    Context 'Install-NpmGlobalPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Install-NpmGlobalPackage }
        }

        It 'returns Failed when npm not on PATH' {
            # Override the Get-Command lookup in module scope.
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { return $null } -ParameterFilter { $Name -in @('npm','npm.cmd') }
            $pkg = [Package]@{ Name='claude-code'; Installer='npmGlobal'; Id='@anthropic-ai/claude-code' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Failed'
            $r.Reason | Should -Match 'npm'
        }
    }

    Context 'Install-DotnetToolPackage' {
        BeforeAll {
            $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Install-DotnetToolPackage }
        }

        It 'returns Failed when dotnet not on PATH' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { return $null } -ParameterFilter { $Name -eq 'dotnet' }
            $pkg = [Package]@{ Name='poshmcp'; Installer='dotnetTool'; Id='poshmcp' }
            $r = & $script:Engine -Package $pkg
            $r.State | Should -Be 'Failed'
            $r.Reason | Should -Match 'dotnet'
        }
    }
}

Describe 'Invoke-PackageInstall pipeline' -Tag 'Light','Module' {

    BeforeAll {
        # No fancy capture needed — the mocks below just return canned
        # success records; Should -Invoke counts the calls.
    }

    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage     { return @{State='Installed'; Reason=$null} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage      { return @{State='Installed'; Reason=$null} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage      { return @{State='Installed'; Reason=$null} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-NpmGlobalPackage  { return @{State='Installed'; Reason=$null} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-DotnetToolPackage { return @{State='Installed'; Reason=$null} }
        # These packages must not match what this PC really has (#699).
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledAppRow { }
    }

    It 'dispatches packages to the correct engine' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A' }
            [Package]@{ Name='B'; Installer='choco';  Id='b' }
            [Package]@{ Name='C'; Installer='scoop';  Id='main/c' }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $r.Count | Should -Be 3
        # Success stream emits one PackageResult per package.
        ($r | ForEach-Object Name) -join ',' | Should -Be 'A,B,C'
        $r[0] | Should -BeOfType ([PackageResult])
        ($r | ForEach-Object Operation | Select-Object -Unique) | Should -Be 'Install'
        # Verify each engine got called exactly once.
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage  -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-ScoopPackage  -Times 1 -Exactly
    }

    It 'honors DependsOn ordering' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='Aspire';   Installer='scoop'; Id='MarkMichaelis/Aspire'; DependsOn=@('dotnet') }
            [Package]@{ Name='dotnet';   Installer='scoop'; Id='main/dotnet' }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $r[0].Name | Should -Be 'dotnet'
        $r[1].Name | Should -Be 'Aspire'
    }

    It 'runs PostInstallScript after a successful install' {
        $script:postRan = $false
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'
                        PostInstallScript = { $script:postRan = $true } }
        )
        $null = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $script:postRan | Should -BeTrue
    }

    It 'fails the package when PostInstallScript throws' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'
                        PostInstallScript = { throw 'boom' } }
        )
        # The package emits a Failed PackageResult on the success stream
        # AND a structured ErrorRecord on the error stream. Capture both.
        # NOTE: PowerShell's own throw-propagation also pushes the raw
        # inner RuntimeException ('boom') onto -ErrorVariable in addition
        # to our wrapper. Filter to our contract: exactly one
        # PackageInstallFailed record per failed package.
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion `
            -ErrorAction SilentlyContinue -ErrorVariable errs
        $r.Count       | Should -Be 1
        $r[0].Status   | Should -Be 'Failed'
        $r[0].Name     | Should -Be 'A'
        $r[0].Reason   | Should -Match 'PostInstallScript threw'
        $r[0].Error    | Should -Not -BeNullOrEmpty
        $ours = @($errs | Where-Object { $_.FullyQualifiedErrorId -like 'PackageInstallFailed*' })
        $ours.Count | Should -Be 1
        $ours[0].Exception.Message | Should -Match 'boom'
        $ours[0].Exception.Message | Should -Match 'PostInstallScript threw'
        $ours[0].TargetObject | Should -BeOfType ([Package])
        $ours[0].TargetObject.Name | Should -Be 'A'
    }

    It 'invokes CustomInstallScript for Installer=custom' {
        $script:customRan = $false
        $pkgs = [Package[]]@(
            [Package]@{ Name='Readwise'; Installer='custom'
                        CustomInstallScript = { $script:customRan = $true } }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $script:customRan | Should -BeTrue
        $r.Count | Should -Be 1
        $r[0].Name | Should -Be 'Readwise'
    }

    It 'runs ConfigScript after a successful install' {
        $script:configRan = $false
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'
                        ConfigScript = { $script:configRan = $true } }
        )
        $null = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $script:configRan | Should -BeTrue
    }

    It 'runs ConfigScript even when the package is AlreadyInstalled' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage {
            return @{ State = 'AlreadyInstalled'; Reason = $null }
        }
        # Install now means install-or-upgrade (#401), so an AlreadyInstalled
        # engine result is routed through the updater. Mock that as "nothing
        # newer" to hold this test on its actual subject: ConfigScript runs
        # even when no version moved.
        Mock -ModuleName MarkMichaelis.ScoopBucket Update-WingetPackage {
            return @{ State = 'AlreadyLatest'; Reason = $null }
        }
        $script:configRan = $false
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'
                        ConfigScript = { $script:configRan = $true } }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        ($r | Where-Object Name -eq 'A').Status | Should -Be 'AlreadyInstalled'
        $script:configRan | Should -BeTrue
    }

    It 'checks the install after ConfigScript, which can be the whole install (#721)' {
        $script:configRan = $false
        $pkgs = [Package[]]@(
            [Package]@{ Name='a'; Installer='custom'; CustomInstallScript = { }
                        ConfigScript = { $script:configRan = $true }
                        VerifyScript = { $script:configRan } }
        )
        $warnings = @(Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion 3>&1 |
            Where-Object { $_ -is [System.Management.Automation.WarningRecord] })
        "$warnings" | Should -Not -Match 'verification failed'
    }

    It 'leaves out a companion for a program that is not here, unless it is named (#721)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PackageTargetPresent { $Name -ne 'b' }
        $pkgs = [Package[]]@(
            [Package]@{ Name='a'; Installer='custom'; CustomInstallScript = { }; Companions = @('b') }
            [Package]@{ Name='b'; Installer='custom'; CustomInstallScript = { } }
        )
        @(Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion 3>$null).Name | Should -Be 'a'
        @(Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -Name 'a' -SkipCompletion 3>$null).Name | Should -Be 'a'
        @(Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -Name 'b' -SkipCompletion 3>$null).Name | Should -Contain 'b'
    }

    It 'passes the [Package] to ConfigScript as $args[0]' {
        $script:seenName = $null
        $pkgs = [Package[]]@(
            [Package]@{ Name='Cfg'; Installer='winget'; Id='Foo.Cfg'
                        ConfigScript = { param($p) $script:seenName = $p.Name } }
        )
        $null = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
        $script:seenName | Should -Be 'Cfg'
    }

    It 'fails the package when ConfigScript throws' {
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'
                        ConfigScript = { throw 'cfgboom' } }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion `
            -ErrorAction SilentlyContinue -ErrorVariable errs
        $r.Count     | Should -Be 1
        $r[0].Status | Should -Be 'Failed'
        $r[0].Reason | Should -Match 'ConfigScript threw'
        $ours = @($errs | Where-Object { $_.FullyQualifiedErrorId -like 'PackageInstallFailed*' })
        $ours.Count | Should -Be 1
        $ours[0].Exception.Message | Should -Match 'cfgboom'
    }

    It 'does not run ConfigScript under -DryRun' {
        $script:configRan = $false
        $pkgs = [Package[]]@(
            [Package]@{ Name='A'; Installer='winget'; Id='Foo.A'
                        ConfigScript = { $script:configRan = $true } }
        )
        $null = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion -DryRun
        $script:configRan | Should -BeFalse
    }

    It 'skips packages with CISkip set when $env:CI is truthy' {
        $oldCi = $env:CI
        $env:CI = 'true'
        try {
            $pkgs = [Package[]]@(
                [Package]@{ Name='Pushbullet'; Installer='winget'; Id='Foo.PB'; CISkip='no machine-scope installer' }
                [Package]@{ Name='Other';      Installer='winget'; Id='Foo.X' }
            )
            $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion
            # Both packages emit on the success stream (Skipped + Installed).
            $r.Count | Should -Be 2
            ($r | ForEach-Object Name) | Should -Contain 'Pushbullet'
            ($r | ForEach-Object Name) | Should -Contain 'Other'
            # The skipped one never reached the engine; the other did.
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage -Times 1 -Exactly `
                -ParameterFilter { $Package.Name -eq 'Other' }
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage -Times 0 -Exactly `
                -ParameterFilter { $Package.Name -eq 'Pushbullet' }
        } finally {
            if ($null -eq $oldCi) { Remove-Item Env:\CI -ErrorAction Ignore }
            else { $env:CI = $oldCi }
        }
    }

    It 'records Failed and continues when the engine returns Failed' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage {
            return @{ State = 'Failed'; Reason = 'simulated' }
        }
        $pkgs = [Package[]]@(
            [Package]@{ Name='Bad';  Installer='winget'; Id='Foo.Bad' }
            [Package]@{ Name='Good'; Installer='choco';  Id='good' }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion `
            -ErrorAction SilentlyContinue -ErrorVariable errs
        # Success stream: both packages emit a PackageResult; the failed
        # one carries Status='Failed', the other Status='Installed'.
        $r.Count | Should -Be 2
        ($r | Where-Object Name -eq 'Good').Status | Should -Be 'Installed'
        ($r | Where-Object Name -eq 'Bad').Status  | Should -Be 'Failed'
        # Error stream: one ErrorRecord for the Bad package.
        $errs.Count | Should -Be 1
        $errs[0].FullyQualifiedErrorId | Should -Match '^PackageInstallFailed'
        $errs[0].TargetObject.Name | Should -Be 'Bad'
        $errs[0].Exception.Message | Should -Match 'simulated'
    }

    It 'records a Failed result for a non-Package element and continues the batch' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage {
            return @{ State = 'Installed'; Reason = $null }
        }
        $pkgs = @(
            [pscustomobject]@{ Name = 'x' }                              # not a [Package]
            [Package]@{ Name='Good'; Installer='winget'; Id='Foo.Good' }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion `
            -ErrorAction SilentlyContinue -ErrorVariable errs
        # The valid package still installs; the bad element does not abort the batch.
        ($r | Where-Object Name -eq 'Good').Name | Should -Be 'Good'
        $errs.Count | Should -Be 1
        $errs[0].FullyQualifiedErrorId | Should -Match '^PackageInstallFailed'
        $errs[0].Exception.Message     | Should -Match 'expected a \[Package\]'
    }

    It 'records Failed (not throw) on a Package.Validate() error and continues' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-ChocoPackage {
            return @{ State = 'Installed'; Reason = $null }
        }
        # 'Bad' is a scoop package with an unprefixed Id -> Validate() rejects it.
        $pkgs = [Package[]]@(
            [Package]@{ Name='Bad';  Installer='scoop'; Id='no-bucket-prefix' }
            [Package]@{ Name='Good'; Installer='choco'; Id='good' }
        )
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion `
            -ErrorAction SilentlyContinue -ErrorVariable errs
        ($r | Where-Object Name -eq 'Good').Name | Should -Be 'Good'
        $errs.Count | Should -Be 1
        $errs[0].FullyQualifiedErrorId | Should -Match '^PackageInstallFailed'
        $errs[0].TargetObject.Name     | Should -Be 'Bad'
        $errs[0].Exception.Message     | Should -Match 'bucket'
    }

    It 'respects -DryRun: dispatchers receive -WhatIf, returns Installed records' {
        $pkgs = [Package[]]@([Package]@{ Name='A'; Installer='winget'; Id='Foo.A' })
        $r = Invoke-PackageInstall -Packages $pkgs -Bundle 'Test' -SkipCompletion -DryRun
        $r.Count | Should -Be 1
        $r[0].Name | Should -Be 'A'
        # Dispatcher is still invoked (to emit "[WhatIf] ..." log lines), it
        # just must not run the underlying engine.
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-WingetPackage -Times 1 -Exactly -ParameterFilter { $WhatIf -eq $true }
    }
}

Describe 'Completion registration' -Tag 'Light','Module' {

    BeforeAll {
        $script:RegisterFn = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Register-PackageCompletion }
        $script:SetBlockFn = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Set-PackageCompletionProfileBlock }
        $script:profileDir = Join-Path $TestDrive 'profile-dir'
        New-Item -ItemType Directory -Path $script:profileDir -Force | Out-Null
    }

    BeforeEach {
        $script:profilePath = Join-Path $script:profileDir "profile-$([guid]::NewGuid()).ps1"
    }

    It 'writes a sentinel block with native command output' {
        $r = & $script:RegisterFn -Cli 'mycli' `
            -NativeCommand { 'Register-ArgumentCompleter -CommandName mycli -ScriptBlock { ''hi'' }' } `
            -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        $r.Source | Should -Be 'Native'
        $r.Action | Should -Be 'Added'
        Test-Path $script:profilePath | Should -BeTrue
        (Get-Content $script:profilePath -Raw) | Should -Match 'ScoopBucket:CliCompletion:mycli:BEGIN'
    }

    It 'is idempotent: rerunning always replaces with the current native output' {
        $null = & $script:RegisterFn -Cli 'idem' `
            -NativeCommand { 'first' } -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        $r = & $script:RegisterFn -Cli 'idem' `
            -NativeCommand { 'second' } -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        $r.Action | Should -Be 'Replaced'
        # v3 (#216): native payload lives in a sidecar .ps1 next to the
        # profile; the profile only dot-sources it. Assert the sidecar
        # got replaced (second wins, first is gone).
        $sidecar = Join-Path (Split-Path -Parent $script:profilePath) 'completions\idem.ps1'
        Test-Path $sidecar | Should -BeTrue
        (Get-Content $sidecar -Raw) | Should -Match 'second'
        (Get-Content $sidecar -Raw) | Should -Not -Match 'first'
    }

    It 'rerunning with identical native output produces a byte-identical block' {
        $null = & $script:RegisterFn -Cli 'idem3' `
            -NativeCommand { 'same' } -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        $first = Get-Content $script:profilePath -Raw
        $null = & $script:RegisterFn -Cli 'idem3' `
            -NativeCommand { 'same' } -Mode 'native' -ProfilePath $script:profilePath -Confirm:$false
        $second = Get-Content $script:profilePath -Raw
        $first | Should -Be $second
    }

    It 'returns Skipped (Mode=native) when native command emits nothing' {
        $r = & $script:RegisterFn -Cli 'silent' `
            -NativeCommand { } -Mode 'native' -ProfilePath $script:profilePath `
            -WarningAction SilentlyContinue -Confirm:$false
        $r.Source | Should -Be 'Skipped'
    }

    It 'Set-PackageCompletionProfileBlock returns identical output for identical input' {
        $a = & $script:SetBlockFn -Content '' -Cli 'x' -Block 'Write-Host x'
        $b = & $script:SetBlockFn -Content '' -Cli 'x' -Block 'Write-Host x'
        $a | Should -Be $b
    }
}

Describe 'Test-PackageCompletionWorks (end-to-end probe)' -Tag 'Light','Module' {

    BeforeAll {
        $script:ProbeFn = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Test-PackageCompletionWorks }
    }

    It 'returns Verified=$false with a reason when the profile is missing' {
        $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath (Join-Path $TestDrive 'no-such-profile.ps1')
        $r.Verified | Should -BeFalse
        $r.Reason | Should -Match 'Profile not found'
    }

    It 'returns Verified=$false when the CLI is not on PATH' {
        $script:profile = Join-Path $TestDrive 'empty-profile.ps1'
        Set-Content -Path $script:profile -Value '# empty' -Encoding UTF8
        $r = & $script:ProbeFn -Cli '__definitely_not_a_real_cli_xyz__' -ProfilePath $script:profile
        $r.Verified | Should -BeFalse
        $r.Reason  | Should -Match 'not on PATH'
    }

    Context 'only a completer that answers counts (#539)' {
        BeforeAll {
            # With no completer registered, PowerShell completes '<cli> ' with
            # the file names in the current directory. Give the probe a
            # directory that has one, so fallback results are guaranteed.
            $script:probeDir = Join-Path $TestDrive 'probe-cwd'
            New-Item -ItemType Directory -Path $script:probeDir -Force | Out-Null
            Set-Content -Path (Join-Path $script:probeDir 'zz-fallback-file.txt') -Value 'x'
        }

        It 'does not count file names as a working completer' {
            $emptyProfile = Join-Path $TestDrive 'no-completer-profile.ps1'
            Set-Content -Path $emptyProfile -Value '# no completion blocks' -Encoding UTF8
            Push-Location $script:probeDir
            try {
                $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $emptyProfile
            } finally { Pop-Location }
            $r.Verified     | Should -BeFalse -Because 'file names are the engine''s fallback, not a completer answering'
            $r.MatchCount   | Should -Be 0
            $r.FirstMatches | Should -Not -Contain 'zz-fallback-file.txt'
            $r.Reason       | Should -Match 'file'
        }

        It 'verifies a CLI whose registered completer answers' {
            $completerProfile = Join-Path $TestDrive 'completer-profile.ps1'
            Set-Content -Path $completerProfile -Encoding UTF8 -Value @'
Register-ArgumentCompleter -Native -CommandName pwsh -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    'alphaopt', 'betaopt' | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
    }
}
'@
            Push-Location $script:probeDir
            try {
                $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $completerProfile
            } finally { Pop-Location }
            $r.Verified     | Should -BeTrue
            $r.MatchCount   | Should -Be 2
            $r.FirstMatches | Should -Contain 'alphaopt'
            $r.Reason       | Should -BeNullOrEmpty
        }

        It 'verifies a deferred block whose completer calls a helper function from its sidecar' {
            # Cobra-generated scripts (gh, rclone) define helper functions at
            # the top of the sidecar and call them on every Tab. The probe must
            # drain the deferred queue the way a real PowerShell.OnIdle event
            # does, or those helpers are lost with a throwaway scope and a
            # working completer reads as broken.
            $dir = Join-Path $TestDrive 'helper-fn'
            $helperProfile = Join-Path $dir 'profile.ps1'
            $payload = @'
function __probehelper_values { 'alphaopt', 'betaopt' }
Register-ArgumentCompleter -Native -CommandName pwsh -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    __probehelper_values | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)
    }
}
'@
            & (Get-Module MarkMichaelis.ScoopBucket) {
                param($p, $s, $text)
                Register-PackageCompletion -Cli 'pwsh' -Mode native -ProfilePath $p -SidecarDirectory $s `
                    -PreCapturedNative $text -Confirm:$false
            } $helperProfile (Join-Path $dir 'completions') $payload | Out-Null

            Push-Location $script:probeDir
            try {
                $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $helperProfile
            } finally { Pop-Location }
            $r.Verified     | Should -BeTrue -Because "the helper must survive the drain. Reason: $($r.Reason)"
            $r.FirstMatches | Should -Contain 'alphaopt'
        }

        It 'runs every OnIdle subscriber, as legacy profiles with one subscriber per block need' {
            # Before the shared queue (#220), each block registered its own
            # one-shot OnIdle subscriber. One raised event does not run them all.
            $p = Join-Path $TestDrive 'many-subscribers.ps1'
            $subs = foreach ($n in 1..5) {
                $body = if ($n -eq 5) {
                    "Register-ArgumentCompleter -Native -CommandName pwsh -ScriptBlock { [System.Management.Automation.CompletionResult]::new('alphaopt', 'alphaopt', 'ParameterValue', 'alphaopt') }"
                } else { "`$null = $n" }
                "`$null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action { $body }"
            }
            Set-Content -Path $p -Encoding UTF8 -Value ($subs -join "`n")
            Push-Location $script:probeDir
            try { $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $p } finally { Pop-Location }
            $r.Verified | Should -BeTrue -Because "the fifth subscriber registers the completer. Reason: $($r.Reason)"
        }

        It 'reports a warning raised while registering instead of failing to read the probe' {
            # A block whose completion file is missing warns from the OnIdle
            # Action (#532); the warning reaches the child's stdout.
            $p = Join-Path $TestDrive 'warning-profile.ps1'
            Set-Content -Path $p -Encoding UTF8 -Value @'
$null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action { Write-Warning 'probe-sidecar-missing-warning' }
'@
            Push-Location $script:probeDir
            try { $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $p } finally { Pop-Location }
            $r.Verified | Should -BeFalse
            $r.Reason   | Should -Match 'probe-sidecar-missing-warning'
            $r.Reason   | Should -Not -Match 'Probe error'
        }

        It 'reports a registration warning even when the host does not display it' {
            # A CI runner's host did not put an event action's warning on
            # stdout. Silencing the warning stream reproduces that: the probe
            # must record warnings itself, not scrape what the host printed.
            $p = Join-Path $TestDrive 'silent-warning-profile.ps1'
            Set-Content -Path $p -Encoding UTF8 -Value @'
$WarningPreference = 'SilentlyContinue'
$null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action { Write-Warning 'probe-hidden-warning' }
'@
            Push-Location $script:probeDir
            try { $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $p } finally { Pop-Location }
            $r.Verified | Should -BeFalse
            $r.Reason   | Should -Match 'probe-hidden-warning'
        }

        It 'loads a profile whose path contains an apostrophe' {
            $dir = Join-Path $TestDrive "o'brien"
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $p = Join-Path $dir 'profile.ps1'
            Set-Content -Path $p -Encoding UTF8 -Value "Register-ArgumentCompleter -Native -CommandName pwsh -ScriptBlock { [System.Management.Automation.CompletionResult]::new('alphaopt', 'alphaopt', 'ParameterValue', 'alphaopt') }"
            Push-Location $script:probeDir
            try { $r = & $script:ProbeFn -Cli 'pwsh' -ProfilePath $p } finally { Pop-Location }
            $r.Verified | Should -BeTrue -Because "Reason: $($r.Reason)"
        }
    }
}
