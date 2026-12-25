#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Update-NpmGlobalPackage and Update-DotnetToolPackage read what npm and dotnet
# print and return one state (#734). Functions stand in for both programs.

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
