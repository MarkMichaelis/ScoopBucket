#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The engine helpers read what npm, dotnet, winget, scoop and choco
# print and return one state (#734). Functions stand in for the programs.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Update-NpmGlobalPackage' -Tag 'Light', 'Module' {
    BeforeAll {
        # Runs the engine; $List and $Install are what `npm list` and `npm install` print.
        $script:update = {
            param([string]$Id, [string[]]$List, [string[]]$Install = @(), [int]$ExitCode = 0, [switch]$WhatIf)
            InModuleScope MarkMichaelis.ScoopBucket -Parameters $PSBoundParameters {
                param($Id, $List, [string[]]$Install = @(), $ExitCode = 0, $WhatIf)
                $calls = [Collections.Generic.List[string]]::new()
                function npm.cmd {
                    $calls.Add($args -join ' ')
                    if ($args[0] -eq 'list') { $global:LASTEXITCODE = 0; $List } else { $global:LASTEXITCODE = $ExitCode; $Install }
                }
                $result = Update-NpmGlobalPackage -Package ([Package]@{ Name = 'Tool'; Installer = 'npmGlobal'; Id = $Id }) -WhatIf:$WhatIf
                [pscustomobject]@{ State = $result.State; Reason = $result.Reason; Calls = $calls }
            }
        }
        $script:list = 'C:\npm', '+-- @anthropic-ai/claude-code@1.0.2', '`-- npm-check-updates@17.1.0'
    }

    It 'installs the latest version of an installed package' {
        $r = & $script:update -Id '@anthropic-ai/claude-code' -List $script:list
        $r.State | Should -Be 'Updated'
        $r.Calls[-1] | Should -Be 'install --global @anthropic-ai/claude-code@latest'
    }

    It 'does not install a package that is not there, also when its name is part of another one' {
        $r = & $script:update -Id 'npm-check' -List $script:list
        $r.State | Should -Be 'NotInstalled'
        $r.Calls -match '^install' | Should -BeNullOrEmpty
    }

    It 'returns Failed with what npm printed' {
        $r = & $script:update -Id 'npm-check-updates' -List $script:list -Install 'npm error code EACCES' -ExitCode 243
        $r.State | Should -Be 'Failed'
        $r.Reason | Should -Match '243[\s\S]*EACCES'
    }

    It 'runs nothing with -WhatIf' {
        $r = & $script:update -Id 'npm-check-updates' -List $script:list -WhatIf
        $r.State | Should -Be 'Updated'
        $r.Calls | Should -BeNullOrEmpty
    }
}

Describe 'Update-DotnetToolPackage' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:update = {
            param([string]$Id, [string[]]$Update = @(), [int]$ExitCode = 0, [switch]$WhatIf)
            InModuleScope MarkMichaelis.ScoopBucket -Parameters $PSBoundParameters {
                param($Id, [string[]]$Update = @(), $ExitCode = 0, $WhatIf)
                $calls = [Collections.Generic.List[string]]::new()
                function dotnet {
                    $calls.Add($args -join ' ')
                    if ($args[1] -eq 'list') {
                        $global:LASTEXITCODE = 0
                        'Package Id           Version      Commands', '-------------------------------------------', 'dotnet-ef            9.0.1        dotnet-ef'
                    } else { $global:LASTEXITCODE = $ExitCode; $Update }
                }
                $result = Update-DotnetToolPackage -Package ([Package]@{ Name = 'Tool'; Installer = 'dotnetTool'; Id = $Id }) -WhatIf:$WhatIf
                [pscustomobject]@{ State = $result.State; Reason = $result.Reason; Calls = $calls }
            }
        }
    }

    It 'returns <State> when dotnet exits <ExitCode> and prints "<Update>"' -ForEach @(
        @{ State = 'Updated'; ExitCode = 0; Update = "Tool 'dotnet-ef' was successfully updated from version '9.0.1' to version '9.0.2'." }
        @{ State = 'AlreadyLatest'; ExitCode = 0; Update = "Tool 'dotnet-ef' was reinstalled with the stable version (version '9.0.2'), which was already installed." }
        @{ State = 'NotInstalled'; ExitCode = 1; Update = "Tool 'dotnet-ef' is not installed." }
        @{ State = 'Failed'; ExitCode = 1; Update = 'error NU1101: Unable to find package dotnet-ef.' }
    ) {
        $r = & $script:update -Id 'dotnet-ef' -Update $Update -ExitCode $ExitCode
        $r.State | Should -Be $State
        $r.Calls[-1] | Should -Be 'tool update -g dotnet-ef'
        if ($State -eq 'Failed') { $r.Reason | Should -Match 'NU1101' }
    }

    It 'does not update a tool that is not there, also when its name is part of another one' {
        $r = & $script:update -Id 'ef'
        $r.State | Should -Be 'NotInstalled'
        $r.Calls | Should -Be 'tool list -g'
    }

    It 'runs nothing with -WhatIf' {
        $r = & $script:update -Id 'dotnet-ef' -WhatIf
        $r.State | Should -Be 'Updated'
        $r.Calls | Should -BeNullOrEmpty
    }
}

Describe 'Resolve-ScoopRoot' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:saved = @{ SCOOP = $env:SCOOP; ProgramData = $env:ProgramData; USERPROFILE = $env:USERPROFILE }
        $script:custom, $script:shared, $script:own = 'custom', 'shared', 'own' | ForEach-Object { Join-Path $TestDrive "$([guid]::NewGuid())/$_" }
        $env:SCOOP = $null
        $env:ProgramData = $script:shared
        $env:USERPROFILE = $script:own
        $script:new = { param($Root) $null = New-Item -ItemType Directory -Force (Join-Path $Root 'apps/scoop/current') }
        $script:resolve = { InModuleScope MarkMichaelis.ScoopBucket { Resolve-ScoopRoot } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { } -ParameterFilter { $Name -like 'scoop.*' }
    }
    AfterEach { foreach ($name in $script:saved.Keys) { [Environment]::SetEnvironmentVariable($name, $script:saved[$name]) } }

    It 'takes SCOOP first, then the shared folder, then the one in the user profile' {
        & $script:new (Join-Path $script:own 'scoop')
        & $script:resolve | Should -Be (Join-Path $script:own 'scoop')
        & $script:new (Join-Path $script:shared 'scoop')
        & $script:resolve | Should -Be (Join-Path $script:shared 'scoop')
        & $script:new $script:custom
        $env:SCOOP = $script:custom
        & $script:resolve | Should -Be $script:custom
    }

    It 'passes over a SCOOP folder that holds no scoop' {
        $env:SCOOP = $script:custom
        & $script:new (Join-Path $script:shared 'scoop')
        & $script:resolve | Should -Be (Join-Path $script:shared 'scoop')
    }

    It 'follows the scoop shim on PATH, and returns nothing without one' {
        & $script:resolve | Should -BeNullOrEmpty
        & $script:new $script:custom
        $shim = Join-Path $script:custom 'shims/scoop.ps1'
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { [pscustomobject]@{ Source = $shim } } -ParameterFilter { $Name -eq 'scoop.ps1' }
        & $script:resolve | Should -Be $script:custom
    }
}

Describe 'The npm and dotnet install and uninstall engines' -Tag 'Light', 'Module' {
    BeforeAll {
        # Runs $Engine. $Output is what the change prints.
        $script:run = {
            param([string]$Engine, [string]$Installer, [string]$Output, [int]$ExitCode = 0, [bool]$Present, [switch]$WhatIf)
            InModuleScope MarkMichaelis.ScoopBucket -Parameters $PSBoundParameters {
                param($Engine, $Installer, $Output, $ExitCode = 0, $Present, $WhatIf)
                $calls = [Collections.Generic.List[string]]::new()
                $program = {
                    $calls.Add($args -join ' ')
                    if ($args -contains 'list') { $global:LASTEXITCODE = 0; if ($Present) { 'acme.tool    1.0.0    acme' } else { 'acme.tool.extra    1.0.0    extra' } }
                    else { $global:LASTEXITCODE = $ExitCode; $Output }
                }
                Set-Item Function:dotnet $program
                Set-Item Function:npm.cmd $program
                Mock Get-PackagePresence { @{ Present = $Present; Reason = 'found' } }
                $result = & $Engine -Package ([Package]@{ Name = 'Tool'; Installer = $Installer; Id = 'acme.tool' }) -WhatIf:$WhatIf 6>$null
                # npm's own output comes before the result.
                [pscustomobject]@{ State = $result.State; Reason = $result.Reason; Calls = $calls }
            }
        }
    }

    It '<Engine> returns <State> when the program exits <ExitCode> and prints "<Output>"' -ForEach @(
        @{ Engine = 'Install-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $false; ExitCode = 0; Output = 'ok'; State = 'Installed'; Call = 'tool install -g acme.tool' }
        @{ Engine = 'Install-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $false; ExitCode = 1; Output = "Tool 'acme.tool' is already installed."; State = 'AlreadyInstalled'; Call = 'tool install -g acme.tool' }
        @{ Engine = 'Install-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $false; ExitCode = 1; Output = 'error NU1101'; State = 'Failed'; Reason = 'NU1101'; Call = 'tool install -g acme.tool' }
        @{ Engine = 'Install-NpmGlobalPackage'; Installer = 'npmGlobal'; Present = $false; ExitCode = 0; Output = 'added 1 package'; State = 'Installed'; Call = 'install --global acme.tool' }
        @{ Engine = 'Install-NpmGlobalPackage'; Installer = 'npmGlobal'; Present = $false; ExitCode = 243; Output = 'EACCES'; State = 'Failed'; Reason = '243'; Call = 'install --global acme.tool' }
        @{ Engine = 'Uninstall-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $true; ExitCode = 0; Output = 'ok'; State = 'Uninstalled'; Call = 'tool uninstall --global acme.tool' }
        @{ Engine = 'Uninstall-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $true; ExitCode = 1; Output = "A tool with the package Id 'acme.tool' is not installed."; State = 'NotInstalled'; Call = 'tool uninstall --global acme.tool' }
        @{ Engine = 'Uninstall-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $true; ExitCode = 1; Output = 'Access denied'; State = 'Failed'; Reason = 'Access denied'; Call = 'tool uninstall --global acme.tool' }
    ) {
        $r = & $script:run -Engine $Engine -Installer $Installer -Present $Present -ExitCode $ExitCode -Output $Output
        $r.State | Should -Be $State
        $r.Calls[-1] | Should -Be $Call
        if ($Reason) { $r.Reason | Should -Match $Reason }
    }

    It '<Engine> changes nothing when there is nothing to do' -ForEach @(
        @{ Engine = 'Install-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $true; State = 'AlreadyInstalled' }
        @{ Engine = 'Install-NpmGlobalPackage'; Installer = 'npmGlobal'; Present = $true; State = 'AlreadyInstalled' }
        # Only a tool with a longer name is there.
        @{ Engine = 'Uninstall-DotnetToolPackage'; Installer = 'dotnetTool'; Present = $false; State = 'NotInstalled' }
    ) {
        $r = & $script:run -Engine $Engine -Installer $Installer -Present $Present
        $r.State | Should -Be $State
        $r.Calls -notmatch 'list' | Should -BeNullOrEmpty
    }

    It '<Engine> runs nothing with -WhatIf' -ForEach @(
        @{ Engine = 'Install-DotnetToolPackage'; Installer = 'dotnetTool' }
        @{ Engine = 'Install-NpmGlobalPackage'; Installer = 'npmGlobal' }
        @{ Engine = 'Uninstall-DotnetToolPackage'; Installer = 'dotnetTool' }
    ) {
        $r = & $script:run -Engine $Engine -Installer $Installer -Present $false -WhatIf
        $r.Reason | Should -Be '(WhatIf)'
        $r.Calls | Should -BeNullOrEmpty
    }
}

Describe 'Test-MoveTargetAvailable' -Tag 'Light', 'Module' {
    # The answer is asked for before the old copy is removed, so a wrong '' loses the app.
    BeforeAll {
        $script:ask = {
            param([hashtable]$Package, [string]$Output, [int]$ExitCode)
            InModuleScope MarkMichaelis.ScoopBucket -Parameters $PSBoundParameters {
                param($Package, $Output, $ExitCode)
                $calls = [Collections.Generic.List[string]]::new()
                function winget { $calls.Add($args -join ' '); $global:LASTEXITCODE = $ExitCode; $Output }
                Mock Invoke-ScoopCommand { $global:LASTEXITCODE = $ExitCode; $Output }
                Mock Test-ChocolateyAvailable { $ExitCode -eq 0 }
                [pscustomobject]@{ Answer = Test-MoveTargetAvailable -Package ([Package]($Package + @{ Name = 'App' })); Calls = $calls }
            }
        }
    }

    It 'answers "<Expected>" for <Package.Installer> when the program exits <ExitCode> and prints "<Output>"' -ForEach @(
        @{ Package = @{ Installer = 'winget'; Id = 'Acme.App' }; ExitCode = 0; Output = 'Found'; Expected = '^$' }
        @{ Package = @{ Installer = 'winget'; Id = 'Acme.App' }; ExitCode = -1978335212; Output = 'No package found'; Expected = 'cannot supply Acme\.App' }
        @{ Package = @{ Installer = 'winget'; Id = 'Acme.App' }; ExitCode = 0; Output = 'No applicable installer found'; Expected = 'no installer of Acme\.App for this PC' }
        @{ Package = @{ Installer = 'scoop'; Id = 'main/app' }; ExitCode = 0; Output = 'ok'; Expected = '^$' }
        @{ Package = @{ Installer = 'scoop'; Id = 'main/app' }; ExitCode = 1; Output = "Downloading`nHash check failed!"; Expected = 'cannot download main/app: Hash check failed!$' }
        @{ Package = @{ Installer = 'choco'; Id = 'app' }; ExitCode = 0; Output = ''; Expected = '^$' }
        @{ Package = @{ Installer = 'choco'; Id = 'app' }; ExitCode = 1; Output = ''; Expected = 'Chocolatey is not installed' }
    ) {
        (& $script:ask -Package $Package -Output $Output -ExitCode $ExitCode).Answer | Should -Match $Expected
    }

    It 'asks winget about the scope that will be installed: <Expected>' -ForEach @(
        @{ Extra = @{ Scope = 'user' }; Expected = '--source winget --scope user$' }
        @{ Extra = @{ }; Expected = '--source winget --scope machine$' }
        @{ Extra = @{ Source = 'msstore' }; Expected = '--source msstore$' }
    ) {
        (& $script:ask -Package (@{ Installer = 'winget'; Id = 'Acme.App' } + $Extra) -Output 'Found' -ExitCode 0).Calls | Should -Match $Expected
    }
}

Describe 'Invoke-PredecessorRestore' -Tag 'Light', 'Module' {
    # Runs after a move removed the old copy and the new install failed (#640).
    BeforeAll {
        $script:restore = {
            param([string]$Previous, [string]$State = 'Installed', [bool]$Present, [string]$Scope = 'global')
            InModuleScope MarkMichaelis.ScoopBucket -Parameters $PSBoundParameters {
                param($Previous, $State = 'Installed', $Present, $Scope = 'global')
                Mock Get-PackagePresence { @{ Present = $Present } }
                Mock Update-PathFromRegistry { }
                Mock Write-UpdateStatus { }
                $ran = [Collections.Generic.List[string]]::new()
                $record = {
                    param($Engine, $Package)
                    $ran.Add("$Engine $($Package.Id) $($Package.Scope)")
                    if ($State -eq 'Throws') { throw 'No network.' }
                    @{ State = $State; Reason = 'No network.' }
                }
                Mock Install-WingetPackage { & $record 'Install-WingetPackage' $Package }
                Mock Install-ScoopPackage { & $record 'Install-ScoopPackage' $Package }
                Mock Install-ChocoPackage { & $record 'Install-ChocoPackage' $Package }
                Mock Install-NpmGlobalPackage { & $record 'Install-NpmGlobalPackage' $Package }
                Mock Install-DotnetToolPackage { & $record 'Install-DotnetToolPackage' $Package }
                $text = Invoke-PredecessorRestore -Package ([Package]@{
                        Name = 'App'; Installer = 'winget'; Id = 'Acme.New'; Scope = $Scope; PreviousInstaller = $Previous; PreviousId = 'old-app'
                    })
                [pscustomobject]@{ Text = $text; Ran = $ran }
            }
        }
    }

    It 'puts the <Previous> copy back through <Engine>' -ForEach @(
        @{ Previous = 'winget'; Engine = 'Install-WingetPackage' }
        @{ Previous = 'scoop'; Engine = 'Install-ScoopPackage' }
        @{ Previous = 'choco'; Engine = 'Install-ChocoPackage' }
        @{ Previous = 'npmGlobal'; Engine = 'Install-NpmGlobalPackage' }
        @{ Previous = 'dotnetTool'; Engine = 'Install-DotnetToolPackage' }
    ) {
        $r = & $script:restore -Previous $Previous
        $r.Ran | Should -Be "$Engine old-app global"
        $r.Text | Should -Be "The $Previous install (old-app) it replaces was put back."
    }

    It 'puts nothing back while the new copy is installed, because that would leave two' {
        $r = & $script:restore -Previous 'scoop' -Present $true
        $r.Text | Should -Be ''
        $r.Ran | Should -BeNullOrEmpty
    }

    It 'gives the command to run by hand when the engine <State>: <Command>' -ForEach @(
        @{ Previous = 'scoop'; Scope = 'global'; State = 'Failed'; Command = 'scoop install -g --no-update-scoop old-app' }
        @{ Previous = 'scoop'; Scope = 'user'; State = 'Failed'; Command = 'scoop install --no-update-scoop old-app' }
        @{ Previous = 'winget'; Scope = 'user'; State = 'Throws'; Command = 'winget install --id old-app --exact --scope user' }
        @{ Previous = 'choco'; Scope = 'global'; State = 'Throws'; Command = 'choco install old-app -y' }
    ) {
        $r = & $script:restore -Previous $Previous -Scope $Scope -State $State
        $r.Text | Should -Match 'No network\. Put it back by hand: '
        $r.Text | Should -Match ([regex]::Escape($Command) + '$')
    }
}
