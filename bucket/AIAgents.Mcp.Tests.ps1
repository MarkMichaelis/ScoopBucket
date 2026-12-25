#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior-first tests for AIAgents.Mcp.ps1 helpers (issue #242).

.DESCRIPTION
    Each test asserts observable behavior (file contents, return
    values, env-scope writes) using a temp-directory fixture so the
    real user environment is never touched. Calls into
    [Environment]::SetEnvironmentVariable are routed through the
    Set-PersistedGitHubToken / Clear-PersistedGitHubToken helpers,
    which Pester mocks intercept.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'AIAgents.Mcp.ps1')

    function New-TempDir {
        $p = Join-Path ([System.IO.Path]::GetTempPath()) "scoopbucket-mcp-tests-$([Guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $p -Force | Out-Null
        return $p
    }

    $script:TempRoots = New-Object System.Collections.Generic.List[string]

    # The code under test edits the agents' config files. Point the profile
    # folders at a scratch one, so that a missing mock can never reach the real
    # files of whoever runs the tests (#723).
    $script:RealProfile = @{}
    $script:ScratchProfile = New-TempDir
    $script:TempRoots.Add($script:ScratchProfile)
    foreach ($name in 'USERPROFILE', 'APPDATA', 'LOCALAPPDATA') {
        $script:RealProfile[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, (Join-Path $script:ScratchProfile $name))
    }
}

AfterAll {
    foreach ($name in $script:RealProfile.Keys) { [Environment]::SetEnvironmentVariable($name, $script:RealProfile[$name]) }
    foreach ($p in $script:TempRoots) {
        if ($p -and (Test-Path $p)) { Remove-Item -Path $p -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'AIAgents.Mcp helpers' -Tag 'Light','Bundle' {

    It 'runs against a scratch profile, never the real agent config files (#723)' {
        $paths = @(Get-AIAgentsMcpJsonAgent) + @(Get-AIAgentsMcpTomlAgent) | ForEach-Object { $_.Path }
        $paths.Count | Should -Be 6
        foreach ($path in $paths) { $path.StartsWith($script:ScratchProfile) | Should -BeTrue -Because $path }
    }

    Context 'Get-McpProfileSentinelBlock' {
        It 'emits the canonical start and end markers' {
            $block = Get-McpProfileSentinelBlock
            $block | Should -Match '# >>> ScoopBucket: GitHub PAT for MCP servers >>>'
            $block | Should -Match '# <<< ScoopBucket: GitHub PAT for MCP servers <<<'
        }

        It 'guards the gh call with `-not $env:GITHUB_PERSONAL_ACCESS_TOKEN`' {
            $block = Get-McpProfileSentinelBlock
            $block | Should -Match 'if \(-not \$env:GITHUB_PERSONAL_ACCESS_TOKEN'
        }

        It 'defines the Update-GitHubTokenFromGh helper' {
            $block = Get-McpProfileSentinelBlock
            $block | Should -Match 'function Update-GitHubTokenFromGh'
        }
    }

    Context 'Get-McpProfileTargets' {
        It 'returns AllUsersAllHosts only when -IsElevated' {
            $targets = @(Get-McpProfileTargets -IsElevated)
            @($targets).Count | Should -Be 1
            $targets[0] | Should -Be $PROFILE.AllUsersAllHosts
        }

        It 'returns CurrentUserAllHosts plus a WindowsPowerShell\profile.ps1 path when not elevated' {
            $targets = @(Get-McpProfileTargets)
            @($targets).Count | Should -Be 2
            $targets[0] | Should -Be $PROFILE.CurrentUserAllHosts
            $targets[1] | Should -Match 'Documents\\WindowsPowerShell\\profile\.ps1$'
        }
    }

    Context 'Add-McpProfileSentinel / Remove-McpProfileSentinel' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:ProfilePath = Join-Path $script:TmpDir 'profile.ps1'
        }

        It 'creates the profile file with the sentinel block when it does not exist' {
            $written = Add-McpProfileSentinel -Path $script:ProfilePath
            $written | Should -BeTrue
            (Test-Path $script:ProfilePath) | Should -BeTrue
            $content = Get-Content -Path $script:ProfilePath -Raw
            $content | Should -Match '# >>> ScoopBucket: GitHub PAT for MCP servers >>>'
            $content | Should -Match '# <<< ScoopBucket: GitHub PAT for MCP servers <<<'
        }

        It 'is idempotent: a second call does not duplicate the block' {
            Add-McpProfileSentinel -Path $script:ProfilePath | Out-Null
            $second = Add-McpProfileSentinel -Path $script:ProfilePath
            $second | Should -BeFalse
            $content = Get-Content -Path $script:ProfilePath -Raw
            ([regex]::Matches($content, [regex]::Escape('# >>> ScoopBucket: GitHub PAT for MCP servers >>>'))).Count | Should -Be 1
        }

        It 'preserves any pre-existing profile content' {
            Set-Content -Path $script:ProfilePath -Value "Set-Alias ll Get-ChildItem`r`n" -Encoding UTF8 -NoNewline
            Add-McpProfileSentinel -Path $script:ProfilePath | Out-Null
            $content = Get-Content -Path $script:ProfilePath -Raw
            $content | Should -Match 'Set-Alias ll Get-ChildItem'
            $content | Should -Match '# >>> ScoopBucket: GitHub PAT for MCP servers >>>'
        }

        It 'Remove strips the sentinel block while preserving surrounding content' {
            Set-Content -Path $script:ProfilePath -Value "Set-Alias ll Get-ChildItem`r`n" -Encoding UTF8 -NoNewline
            Add-McpProfileSentinel -Path $script:ProfilePath | Out-Null
            $removed = Remove-McpProfileSentinel -Path $script:ProfilePath
            $removed | Should -BeTrue
            (Test-Path $script:ProfilePath) | Should -BeTrue
            $content = Get-Content -Path $script:ProfilePath -Raw
            $content | Should -Match 'Set-Alias ll Get-ChildItem'
            $content | Should -Not -Match '# >>> ScoopBucket'
        }

        It 'keeps a UTF-16 profile readable when it adds and removes the block (#734)' {
            [IO.File]::WriteAllText($script:ProfilePath, "# caf$([char]0xE9)`r`n", [Text.Encoding]::Unicode)
            Add-McpProfileSentinel -Path $script:ProfilePath | Should -BeTrue
            [IO.File]::ReadAllBytes($script:ProfilePath)[0..1] | Should -Be 0xFF, 0xFE
            [IO.File]::ReadAllText($script:ProfilePath) | Should -Match "^# caf$([char]0xE9)\r\n# >>> ScoopBucket"
            Remove-McpProfileSentinel -Path $script:ProfilePath | Should -BeTrue
            [IO.File]::ReadAllBytes($script:ProfilePath)[0..1] | Should -Be 0xFF, 0xFE
            [IO.File]::ReadAllText($script:ProfilePath).Trim() | Should -BeExactly "# caf$([char]0xE9)"
        }

        It 'leaves a profile that is not UTF-8 alone, and warns, <Name> (#734)' -ForEach @(
            @{ Name = 'without a BOM'; Bom = [byte[]]@() }
            @{ Name = 'with a UTF-8 BOM'; Bom = [byte[]](0xEF, 0xBB, 0xBF) }
        ) {
            [byte[]]$before = $Bom + [Text.Encoding]::Latin1.GetBytes("# caf$([char]0xE9)`r`n$(Get-McpProfileSentinelBlock)`r`n")
            [IO.File]::WriteAllBytes($script:ProfilePath, $before)
            Remove-McpProfileSentinel -Path $script:ProfilePath -WarningVariable warned -WarningAction SilentlyContinue | Should -BeFalse
            $warned | Should -Match 'not UTF-8'
            [Convert]::ToHexString([IO.File]::ReadAllBytes($script:ProfilePath)) | Should -BeExactly ([Convert]::ToHexString($before))
        }

        It 'warns and carries on when another program keeps it from <Verb> the profile (#734)' -ForEach @(
            @{ Verb = 'reading'; Access = 'ReadWrite'; Share = 'None'; Message = 'Could not read' }
            @{ Verb = 'writing'; Access = 'Read'; Share = 'Read'; Message = 'Could not write' }
        ) {
            if ($Access -eq 'Read' -and -not $IsWindows) { Set-ItResult -Skipped -Because 'only Windows enforces a lock that allows reading' }
            [IO.File]::WriteAllText($script:ProfilePath, "# mine`r`n")
            Add-McpProfileSentinel -Path $script:ProfilePath | Out-Null
            $lock = [IO.File]::Open($script:ProfilePath, 'Open', $Access, $Share)
            try {
                Remove-McpProfileSentinel -Path $script:ProfilePath -WarningVariable warned -WarningAction SilentlyContinue | Should -BeFalse
            } finally { $lock.Dispose() }
            $warned | Should -Match $Message
        }

        It 'Remove on a file with only the sentinel deletes the file' {
            Add-McpProfileSentinel -Path $script:ProfilePath | Out-Null
            Remove-McpProfileSentinel -Path $script:ProfilePath | Out-Null
            (Test-Path $script:ProfilePath) | Should -BeFalse
        }

        It 'Remove is a no-op when the file does not exist' {
            $missing = Join-Path $script:TmpDir 'absent.ps1'
            $result = Remove-McpProfileSentinel -Path $missing
            $result | Should -BeFalse
        }

        It 'Remove is a no-op when the sentinel marker is absent' {
            Set-Content -Path $script:ProfilePath -Value "Set-Alias ll Get-ChildItem`r`n" -Encoding UTF8 -NoNewline
            $result = Remove-McpProfileSentinel -Path $script:ProfilePath
            $result | Should -BeFalse
            $content = Get-Content -Path $script:ProfilePath -Raw
            $content | Should -Match 'Set-Alias ll Get-ChildItem'
        }
    }

    Context 'Set/Clear-PersistedGitHubToken (mocked SetEnvironmentVariable)' {
        BeforeEach {
            $script:CapturedSet = New-Object System.Collections.Generic.List[hashtable]
            Mock -CommandName 'Set-PersistedGitHubToken' -MockWith {
                param($Token, $IsElevated)
                $scope = if ($IsElevated) { 'Machine' } else { 'User' }
                $script:CapturedSet.Add(@{ Token = $Token; Scope = $scope; Cleared = $false })
            }
            Mock -CommandName 'Clear-PersistedGitHubToken' -MockWith {
                param($IsElevated)
                $scope = if ($IsElevated) { 'Machine' } else { 'User' }
                $script:CapturedSet.Add(@{ Token = $null; Scope = $scope; Cleared = $true })
            }
        }

        It 'Set writes at User scope by default' {
            Set-PersistedGitHubToken -Token 'gho_abc'
            $script:CapturedSet[0].Scope | Should -Be 'User'
            $script:CapturedSet[0].Token | Should -Be 'gho_abc'
        }

        It 'Set writes at Machine scope when -IsElevated' {
            Set-PersistedGitHubToken -Token 'gho_xyz' -IsElevated
            $script:CapturedSet[0].Scope | Should -Be 'Machine'
        }

        It 'Clear targets User scope by default' {
            Clear-PersistedGitHubToken
            $script:CapturedSet[0].Cleared | Should -BeTrue
            $script:CapturedSet[0].Scope   | Should -Be 'User'
        }

        It 'Clear targets Machine scope when -IsElevated' {
            Clear-PersistedGitHubToken -IsElevated
            $script:CapturedSet[0].Scope | Should -Be 'Machine'
        }
    }

    Context 'Get-NpmGlobalRoot' {
        It 'uses npm.cmd (not npm.ps1) so args are not mangled by the .ps1 shim (#249)' {
            # Repro for #249: on Windows where `npm` resolves to npm.ps1
            # (Scoop nodejs install), `& npm prefix -g` is dispatched
            # through the .ps1 shim as `npm pm -g` and fails with
            # "Unknown command: pm". Verify by placing an npm.cmd stub on
            # a temp PATH that echoes a known path, and asserting we
            # actually invoked it (not the broken default npm).
            $stubDir = New-TempDir
            $script:TempRoots.Add($stubDir)
            $expected = (Join-Path $stubDir 'global-root').Replace('\','/')
            New-Item -ItemType Directory -Path (Join-Path $stubDir 'global-root') | Out-Null

            # The .cmd stub: if invoked correctly with `prefix -g`, echo $expected.
            # If the .ps1 shim were invoked instead, it would never reach this.
            $stubCmd = Join-Path $stubDir 'npm.cmd'
            @"
@echo off
if "%1"=="prefix" if "%2"=="-g" (echo $($expected -replace '/','\') & exit /b 0)
echo unexpected: %*
exit /b 1
"@ | Set-Content -Path $stubCmd -Encoding ASCII

            $savedPath = $env:PATH
            try {
                $env:PATH = "$stubDir;$env:PATH"
                $result = Get-NpmGlobalRoot
                $result | Should -Be ($expected -replace '/','\')
            } finally {
                $env:PATH = $savedPath
            }
        }
    }

    Context 'Get-AIAgentsNpmInstallArgument' {
        It 'suppresses warn-level deprecation/EBADENGINE noise and funding banners' {
            # The whole point of #348: a successful global install must not be
            # buried in npm warn/funding chatter. These flags are the behavior.
            $args = Get-AIAgentsNpmInstallArgument -Package '@upstash/context7-mcp@latest'
            $args | Should -Contain '--loglevel=error'
            $args | Should -Contain '--no-fund'
            $args | Should -Contain '--no-audit'
        }

        It 'still performs a global install of the requested package' {
            $args = Get-AIAgentsNpmInstallArgument -Package '@playwright/test'
            $args[0] | Should -Be 'install'
            $args | Should -Contain '--global'
            $args | Should -Contain '@playwright/test'
        }
    }

    Context 'Resolve-NpmBin' {
        BeforeEach {
            $script:TmpRoot = New-TempDir
            $script:TempRoots.Add($script:TmpRoot)
            $script:NodeModules = Join-Path $script:TmpRoot 'node_modules'
            New-Item -ItemType Directory -Path $script:NodeModules -Force | Out-Null
        }

        It 'resolves a string-form bin to a .cmd shim under the global root' {
            $pkgDir = Join-Path $script:NodeModules '@upstash\context7-mcp'
            New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
            Set-Content -Path (Join-Path $pkgDir 'package.json') -Value '{"name":"@upstash/context7-mcp","bin":"./dist/index.js"}' -Encoding UTF8
            Set-Content -Path (Join-Path $script:TmpRoot 'context7-mcp.cmd') -Value '@echo off' -Encoding UTF8

            $bin = Resolve-NpmBin -PackageName '@upstash/context7-mcp' -NpmGlobalRoot $script:TmpRoot
            $bin | Should -Not -BeNullOrEmpty
            $bin | Should -Match 'context7-mcp\.cmd$'
        }

        It 'resolves an object-form bin to the first key.cmd' {
            $pkgDir = Join-Path $script:NodeModules '@modelcontextprotocol\server-github'
            New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
            $manifest = '{"name":"@modelcontextprotocol/server-github","bin":{"mcp-server-github":"./dist/index.js"}}'
            Set-Content -Path (Join-Path $pkgDir 'package.json') -Value $manifest -Encoding UTF8
            Set-Content -Path (Join-Path $script:TmpRoot 'mcp-server-github.cmd') -Value '@echo off' -Encoding UTF8

            $bin = Resolve-NpmBin -PackageName '@modelcontextprotocol/server-github' -NpmGlobalRoot $script:TmpRoot
            $bin | Should -Match 'mcp-server-github\.cmd$'
        }

        It 'returns $null when the package is not installed' {
            Resolve-NpmBin -PackageName 'no-such-pkg' -NpmGlobalRoot $script:TmpRoot | Should -Be $null
        }

        It 'returns $null when the bin shim file is missing' {
            $pkgDir = Join-Path $script:NodeModules 'some-pkg'
            New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
            Set-Content -Path (Join-Path $pkgDir 'package.json') -Value '{"name":"some-pkg","bin":"./x.js"}' -Encoding UTF8
            # NOTE: no some-pkg.cmd shim created.
            Resolve-NpmBin -PackageName 'some-pkg' -NpmGlobalRoot $script:TmpRoot | Should -Be $null
        }
    }

    Context 'Resolve-McpServerCommand' {
        BeforeEach {
            $script:TmpRoot = New-TempDir
            $script:TempRoots.Add($script:TmpRoot)
            $script:NodeModules = Join-Path $script:TmpRoot 'node_modules'
            New-Item -ItemType Directory -Path $script:NodeModules -Force | Out-Null
        }

        It 'returns the resolved bin command with empty args when globally installed' {
            $pkgDir = Join-Path $script:NodeModules '@upstash\context7-mcp'
            New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
            Set-Content -Path (Join-Path $pkgDir 'package.json') -Value '{"bin":"./i.js"}' -Encoding UTF8
            Set-Content -Path (Join-Path $script:TmpRoot 'context7-mcp.cmd') -Value '@echo off' -Encoding UTF8

            $r = Resolve-McpServerCommand -PackageName '@upstash/context7-mcp' -NpmGlobalRoot $script:TmpRoot
            $r.Command   | Should -Match 'context7-mcp\.cmd$'
            $r.Arguments | Should -Be @()
        }

        It 'falls back to npx -y <pkg> when bin resolution fails' {
            $r = Resolve-McpServerCommand -PackageName '@nope/missing' -NpmGlobalRoot $script:TmpRoot
            $r.Command   | Should -Be 'npx'
            $r.Arguments | Should -Be @('-y', '@nope/missing')
        }

        It 'appends ExtraArguments to the npx fallback args' {
            $r = Resolve-McpServerCommand -PackageName '@x/y' -NpmGlobalRoot $script:TmpRoot -ExtraArguments @('--root', 'C:\foo')
            $r.Command   | Should -Be 'npx'
            $r.Arguments | Should -Be @('-y', '@x/y', '--root', 'C:\foo')
        }

        It 'preserves ExtraArguments on the resolved-bin path' {
            $pkgDir = Join-Path $script:NodeModules '@modelcontextprotocol\server-filesystem'
            New-Item -ItemType Directory -Path $pkgDir -Force | Out-Null
            Set-Content -Path (Join-Path $pkgDir 'package.json') -Value '{"bin":{"mcp-server-filesystem":"./i.js"}}' -Encoding UTF8
            Set-Content -Path (Join-Path $script:TmpRoot 'mcp-server-filesystem.cmd') -Value '@echo off' -Encoding UTF8

            $r = Resolve-McpServerCommand -PackageName '@modelcontextprotocol/server-filesystem' -NpmGlobalRoot $script:TmpRoot -ExtraArguments @('C:\Users\me')
            $r.Command   | Should -Match 'mcp-server-filesystem\.cmd$'
            $r.Arguments | Should -Be @('C:\Users\me')
        }
    }

    Context 'PoshMcp full-access config' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:PoshCfg = Join-Path $script:TmpDir 'sub\appsettings.full.json'
        }

        It 'exposes the full PowerShell surface via IncludePatterns *' {
            Write-PoshMcpFullAccessConfig -Path $script:PoshCfg | Should -Be $script:PoshCfg
            $cfg = Get-Content -Path $script:PoshCfg -Raw | ConvertFrom-Json
            @($cfg.PowerShellConfiguration.IncludePatterns) | Should -Be @('*')
            @($cfg.PowerShellConfiguration.ExcludePatterns) | Should -Be @()
        }

        It 'creates the parent directory when missing' {
            Test-Path (Split-Path -Parent $script:PoshCfg) | Should -BeFalse
            Write-PoshMcpFullAccessConfig -Path $script:PoshCfg | Out-Null
            Test-Path $script:PoshCfg | Should -BeTrue
        }

        It 'is idempotent: re-running leaves a single valid full-access config' {
            Write-PoshMcpFullAccessConfig -Path $script:PoshCfg | Out-Null
            Write-PoshMcpFullAccessConfig -Path $script:PoshCfg | Out-Null
            $cfg = Get-Content -Path $script:PoshCfg -Raw | ConvertFrom-Json
            @($cfg.PowerShellConfiguration.IncludePatterns) | Should -Be @('*')
        }
    }

    Context 'Get-PoshMcpServerEntry' {
        It 'points poshmcp serve at the supplied --config path' {
            $entry = Get-PoshMcpServerEntry -ConfigPath 'C:\cfg\appsettings.full.json'
            $entry.Name    | Should -Be 'posh'
            $entry.Command | Should -Be 'poshmcp'
            $entry.Arguments | Should -Contain 'serve'
            $entry.Arguments | Should -Contain '--transport'
            $entry.Arguments | Should -Contain 'stdio'
            $entry.Arguments | Should -Contain '--config'
            $entry.Arguments | Should -Contain 'C:\cfg\appsettings.full.json'
        }

        It 'orders --config immediately before its value' {
            $entry = Get-PoshMcpServerEntry -ConfigPath 'C:\cfg\x.json'
            $idx = [array]::IndexOf($entry.Arguments, '--config')
            $idx | Should -BeGreaterThan -1
            $entry.Arguments[$idx + 1] | Should -Be 'C:\cfg\x.json'
        }
    }

    Context 'Test-PoshMcpShouldConfigure' {
        It 'configures when poshmcp is already present even if the update failed (#344)' {
            # Regression: a running MCP client locks the tool store, so
            # `dotnet tool update -g poshmcp` returns non-zero with
            # "Access to the path '...\.store\poshmcp\<ver>' is denied" -- but the
            # already-installed tool is still usable, so the server must be wired.
            Test-PoshMcpShouldConfigure -ToolPresent $true -InstallExitCode 1 | Should -BeTrue
        }

        It 'configures when a fresh install succeeded' {
            Test-PoshMcpShouldConfigure -ToolPresent $false -InstallExitCode 0 | Should -BeTrue
        }

        It 'skips when the tool is absent and the install failed' {
            Test-PoshMcpShouldConfigure -ToolPresent $false -InstallExitCode 1 | Should -BeFalse
        }
    }

    Context 'Get-PoshMcpInstallFailureDetail' {
        It 'classifies a missing .NET SDK (runtime-only machine) (#350)' {
            # Real `dotnet tool update` output when only the .NET runtime is present.
            $raw = @(
                'The command could not be loaded, possibly because:'
                '  * You intended to execute a .NET application:'
                "      The application 'tool' does not exist."
                '  * You intended to execute a .NET SDK command:'
                '      No .NET SDKs were found.'
                'Download a .NET SDK:'
                'https://aka.ms/dotnet/download'
            )
            $detail = Get-PoshMcpInstallFailureDetail -RawOutput $raw
            $detail | Should -Match 'no \.NET SDK found'
            # The multi-line dotnet block must be collapsed to a single line.
            $detail | Should -Not -Match "`n"
        }

        It 'classifies a locked tool store (running MCP client) (#350)' {
            $raw = @(
                "Failed to uninstall tool package 'poshmcp':"
                "Access to the path 'C:\Users\Mark\.dotnet\tools\.store\poshmcp\0.8.11' is denied."
            )
            Get-PoshMcpInstallFailureDetail -RawOutput $raw | Should -Match 'tool store locked'
        }

        It 'falls back to the last meaningful line for an unrecognized failure (#350)' {
            $raw = @('warming up', '', 'Something specific went wrong')
            Get-PoshMcpInstallFailureDetail -RawOutput $raw | Should -Be 'Something specific went wrong'
        }
    }

    Context 'Add-McpServerToJsonConfig: env emission' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:JsonPath = Join-Path $script:TmpDir 'config.json'
        }

        It 'omits the env block when Server has no Env key' {
            $server = @{ Name = 'github'; Command = 'npx'; Arguments = @('-y','@modelcontextprotocol/server-github') }
            Add-McpServerToJsonConfig -Path $script:JsonPath -AgentLabel 'Test' -Server $server
            $cfg = Get-Content -Path $script:JsonPath -Raw | ConvertFrom-Json
            $cfg.mcpServers.github.command | Should -Be 'npx'
            $cfg.mcpServers.github.PSObject.Properties['env'] | Should -Be $null
        }

        It 'overwrites a pre-existing env block when re-run without Env (migration)' {
            $initial = @{
                mcpServers = @{
                    github = @{
                        command = 'npx'
                        args    = @('-y', '@modelcontextprotocol/server-github')
                        env     = @{ GITHUB_PERSONAL_ACCESS_TOKEN = 'leaked' }
                    }
                }
            }
            $initial | ConvertTo-Json -Depth 10 | Set-Content -Path $script:JsonPath -Encoding UTF8

            $server = @{ Name = 'github'; Command = 'npx'; Arguments = @('-y','@modelcontextprotocol/server-github') }
            Add-McpServerToJsonConfig -Path $script:JsonPath -AgentLabel 'Test' -Server $server

            $cfg = Get-Content -Path $script:JsonPath -Raw | ConvertFrom-Json
            $cfg.mcpServers.github.PSObject.Properties['env'] | Should -Be $null
            (Get-Content -Path $script:JsonPath -Raw) | Should -Not -Match 'leaked'
        }

        It 'keeps user-managed keys on an existing entry while refreshing command and args (#535)' {
            # Antigravity's app toggles `disabled` and tool filters in this
            # shared file; a re-run must not silently re-enable a server.
            $initial = @{
                mcpServers = @{
                    github = @{
                        command        = 'old'
                        args           = @('stale')
                        disabled       = $true
                        disabledTools  = @('create_issue')
                        timeoutSeconds = 30
                    }
                }
            }
            $initial | ConvertTo-Json -Depth 10 | Set-Content -Path $script:JsonPath -Encoding UTF8

            $server = @{ Name = 'github'; Command = 'npx'; Arguments = @('-y','@modelcontextprotocol/server-github') }
            Add-McpServerToJsonConfig -Path $script:JsonPath -AgentLabel 'Test' -Server $server

            $entry = (Get-Content -Path $script:JsonPath -Raw | ConvertFrom-Json).mcpServers.github
            $entry.command          | Should -Be 'npx'
            @($entry.args)          | Should -Be @('-y','@modelcontextprotocol/server-github')
            $entry.disabled         | Should -BeTrue
            @($entry.disabledTools) | Should -Be @('create_issue')
            $entry.timeoutSeconds   | Should -Be 30
        }

        It 'still emits env when Server has a populated Env hashtable (other servers, sanity check)' {
            $server = @{
                Name = 'with-env'; Command = 'foo'; Arguments = @()
                Env  = @{ TOKEN = 'abc' }
            }
            Add-McpServerToJsonConfig -Path $script:JsonPath -AgentLabel 'Test' -Server $server
            $cfg = Get-Content -Path $script:JsonPath -Raw | ConvertFrom-Json
            $cfg.mcpServers.'with-env'.env.TOKEN | Should -Be 'abc'
        }
    }

    Context 'Add-McpServerToTomlConfig: env emission' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:TomlPath = Join-Path $script:TmpDir 'config.toml'
        }

        It 'omits [mcp_servers.<name>.env] when Server has no Env key' {
            $server = @{ Name = 'github'; Command = 'npx'; Arguments = @('-y','@modelcontextprotocol/server-github') }
            Add-McpServerToTomlConfig -Path $script:TomlPath -AgentLabel 'Test' -Server $server
            $content = Get-Content -Path $script:TomlPath -Raw
            $content | Should -Match '\[mcp_servers\.github\]'
            $content | Should -Not -Match '\[mcp_servers\.github\.env\]'
        }

        It 'strips an existing [mcp_servers.github.env] block on rewrite' {
            Set-Content -Path $script:TomlPath -Value @"
[mcp_servers.github]
command = "npx"
args = ["-y", "@modelcontextprotocol/server-github"]

[mcp_servers.github.env]
GITHUB_PERSONAL_ACCESS_TOKEN = "leaked"
"@ -Encoding UTF8

            $server = @{ Name = 'github'; Command = 'npx'; Arguments = @('-y','@modelcontextprotocol/server-github') }
            Add-McpServerToTomlConfig -Path $script:TomlPath -AgentLabel 'Test' -Server $server
            $content = Get-Content -Path $script:TomlPath -Raw
            $content | Should -Not -Match 'leaked'
            $content | Should -Not -Match '\[mcp_servers\.github\.env\]'
        }

        It 'keeps the other sections of an existing config (e.g. Grok [models]) on rewrite' {
            Set-Content -Path $script:TomlPath -Value @"
[models]
default = "grok-build"
"@ -Encoding UTF8

            $server = @{ Name = 'context7'; Command = 'npx'; Arguments = @('-y','@upstash/context7-mcp') }
            Add-McpServerToTomlConfig -Path $script:TomlPath -AgentLabel 'Test' -Server $server
            Add-McpServerToTomlConfig -Path $script:TomlPath -AgentLabel 'Test' -Server $server
            $content = Get-Content -Path $script:TomlPath -Raw
            $content | Should -Match '(?m)^\[models\]\r?\ndefault = "grok-build"'
            ([regex]::Matches($content, '(?m)^\[mcp_servers\.context7\]')).Count | Should -Be 1
        }
    }

    Context 'Remove-McpServerFromTomlConfig' {
        It 'removes the named server and its env block, keeping the others' {
            $tmp = New-TempDir
            $script:TempRoots.Add($tmp)
            $path = Join-Path $tmp 'config.toml'
            Set-Content -Path $path -Value @"
[mcp_servers.shell]
command = "old"
args = []

[mcp_servers.shell.env]
X = "1"

[mcp_servers.context7]
command = "npx"
args = ["-y", "@upstash/context7-mcp"]
"@ -Encoding UTF8

            Remove-McpServerFromTomlConfig -Path $path -AgentLabel 'Test' -ServerName 'shell'
            $content = Get-Content -Path $path -Raw
            $content | Should -Not -Match 'mcp_servers\.shell'
            $content | Should -Match '\[mcp_servers\.context7\]'
        }
    }

    Context 'Get-AIAgentsMcpTomlAgent' {
        It 'lists Codex CLI and Grok CLI with their user config.toml paths' {
            $agents = @(Get-AIAgentsMcpTomlAgent)
            ($agents | Where-Object Label -eq 'Codex CLI').Path |
                Should -Be (Join-Path $env:USERPROFILE '.codex\config.toml')
            ($agents | Where-Object Label -eq 'Grok CLI').Path |
                Should -Be (Join-Path $env:USERPROFILE '.grok\config.toml')
        }
    }

    Context 'Add-McpServerToTomlConfig: Codex per-tool approval (#527)' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:CodexPath = Join-Path $script:TmpDir 'config.toml'
            $script:Server = @{
                Name = 'godaddy'; Command = 'C:\Program Files\PowerShell\7\pwsh.exe'; Arguments = @('-File', 'C:\x\GoDaddyDnsMcp.ps1')
                CodexToolApproval = [ordered]@{ godaddy_list_domains = 'approve'; godaddy_delete_dns_record = 'prompt' }
            }
        }

        It 'emits one approval_mode table per tool' {
            Add-McpServerToTomlConfig -Path $script:CodexPath -AgentLabel 'Codex CLI' -Server $script:Server
            $content = Get-Content -Path $script:CodexPath -Raw
            $content | Should -Match '(?m)^\[mcp_servers\.godaddy\.tools\.godaddy_list_domains\]\r?\napproval_mode = "approve"'
            $content | Should -Match '(?m)^\[mcp_servers\.godaddy\.tools\.godaddy_delete_dns_record\]\r?\napproval_mode = "prompt"'
        }

        It 'rewrites the tool tables on a re-run instead of duplicating them, and keeps other servers' {
            Set-Content -Path $script:CodexPath -Value "[mcp_servers.other]`r`ncommand = `"x`"`r`n" -Encoding UTF8
            Add-McpServerToTomlConfig -Path $script:CodexPath -AgentLabel 'Codex CLI' -Server $script:Server
            Add-McpServerToTomlConfig -Path $script:CodexPath -AgentLabel 'Codex CLI' -Server $script:Server
            $content = Get-Content -Path $script:CodexPath -Raw
            ([regex]::Matches($content, '\[mcp_servers\.godaddy\.tools\.godaddy_list_domains\]')).Count | Should -Be 1
            ([regex]::Matches($content, '(?m)^\[mcp_servers\.godaddy\]')).Count | Should -Be 1
            $content | Should -Match '\[mcp_servers\.other\]'
        }

        It 'removes the server and all its sub-tables, leaving a similarly named server alone' {
            Add-McpServerToTomlConfig -Path $script:CodexPath -AgentLabel 'Codex CLI' -Server $script:Server
            Add-McpServerToTomlConfig -Path $script:CodexPath -AgentLabel 'Codex CLI' -Server @{ Name = 'godaddy2'; Command = 'y'; Arguments = @() }
            Remove-McpServerFromTomlConfig -Path $script:CodexPath -AgentLabel 'Codex CLI' -ServerName 'godaddy'
            $content = Get-Content -Path $script:CodexPath -Raw
            $content | Should -Not -Match '\[mcp_servers\.godaddy[\].]'
            $content | Should -Match '\[mcp_servers\.godaddy2\]'
        }

        It 'writes approval tables only for Codex, not for other TOML agents such as Grok' {
            $grok = Join-Path $script:TmpDir 'grok.toml'
            Add-McpServerToTomlConfig -Path $grok -AgentLabel 'Grok CLI' -Server $script:Server
            $content = Get-Content -Path $grok -Raw
            $content | Should -Match '(?m)^\[mcp_servers\.godaddy\]'
            $content | Should -Not -Match 'approval_mode' -Because 'only the Codex schema is known to accept per-tool approval'
        }
    }

    Context 'GoDaddy DNS MCP wiring (#527)' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
        }

        It 'builds a pwsh stdio entry where reads run unattended and writes always prompt in Codex' {
            $e = Get-GoDaddyMcpServerEntry -ScriptPath 'C:\x\GoDaddyDnsMcp.ps1' -PwshPath 'C:\pwsh.exe'
            $e.Name | Should -Be 'godaddy'
            $e.Command | Should -Be 'C:\pwsh.exe'
            $e.Arguments | Should -Be @('-NoLogo', '-NoProfile', '-NonInteractive', '-File', 'C:\x\GoDaddyDnsMcp.ps1')
            foreach ($t in (Get-GoDaddyMcpToolName).Read) { $e.CodexToolApproval[$t] | Should -Be 'approve' }
            foreach ($t in (Get-GoDaddyMcpToolName).Write) { $e.CodexToolApproval[$t] | Should -Be 'prompt' }
        }

        It 'skips agents with no verified per-call approval (Grok CLI, Antigravity), naming why' {
            $e = Get-GoDaddyMcpServerEntry -ScriptPath 'C:\x\GoDaddyDnsMcp.ps1' -PwshPath 'C:\pwsh.exe'
            $e.SkipAgents | Should -Be @('Grok CLI', 'Antigravity')
            $e.SkipReason | Should -Match 'approval'
            $labels = @((Get-AIAgentsMcpJsonAgent) + (Get-AIAgentsMcpTomlAgent) | ForEach-Object Label)
            foreach ($skip in $e.SkipAgents) { $labels | Should -Contain $skip -Because 'a skip must name a real wired agent' }
        }

        It 'lists the same tool names the server exposes' {
            Import-Module (Join-Path $PSScriptRoot 'ai\GoDaddyDnsMcp.psm1') -Force
            try {
                $served = @(Get-GoDaddyMcpToolDefinitions | ForEach-Object { $_.name }) | Sort-Object
                $wired = @((Get-GoDaddyMcpToolName).Read + (Get-GoDaddyMcpToolName).Write) | Sort-Object
                $wired | Should -Be $served
            }
            finally { Remove-Module GoDaddyDnsMcp -Force -ErrorAction SilentlyContinue }
        }

        It 'finds the server files under ai\ (repo) and flat (scoop app folder)' {
            $repo = Join-Path $script:TmpDir 'repo'; New-Item -ItemType Directory -Path (Join-Path $repo 'ai') -Force | Out-Null
            'x' | Set-Content (Join-Path $repo 'ai\GoDaddyDnsMcp.ps1'); 'x' | Set-Content (Join-Path $repo 'ai\GoDaddyDnsMcp.psm1')
            Find-GoDaddyMcpSource -BaseDirectory $repo | Should -Be (Join-Path $repo 'ai')
            $flat = Join-Path $script:TmpDir 'flat'; New-Item -ItemType Directory -Path $flat -Force | Out-Null
            'x' | Set-Content (Join-Path $flat 'GoDaddyDnsMcp.ps1'); 'x' | Set-Content (Join-Path $flat 'GoDaddyDnsMcp.psm1')
            Find-GoDaddyMcpSource -BaseDirectory $flat | Should -Be $flat
            Find-GoDaddyMcpSource -BaseDirectory $script:TmpDir | Should -BeNullOrEmpty
        }

        It 'deploys the server files to a stable folder and returns an entry pointing there' {
            Mock Test-GoDaddyCliPresent { $true }
            $dest = Join-Path $script:TmpDir 'deployed'
            $e = Install-GoDaddyMcpServer -BaseDirectory $PSScriptRoot -DestinationDirectory $dest 6>$null
            $e.Arguments[-1] | Should -Be (Join-Path $dest 'GoDaddyDnsMcp.ps1')
            (Get-FileHash (Join-Path $dest 'GoDaddyDnsMcp.psm1')).Hash | Should -Be (Get-FileHash (Join-Path $PSScriptRoot 'ai\GoDaddyDnsMcp.psm1')).Hash
            { Install-GoDaddyMcpServer -BaseDirectory $PSScriptRoot -DestinationDirectory $dest 6>$null } | Should -Not -Throw -Because 'a re-run must be safe'
        }

        It 'returns nothing and deploys nothing when gddy is not installed' {
            Mock Test-GoDaddyCliPresent { $false }
            $dest = Join-Path $script:TmpDir 'never'
            Install-GoDaddyMcpServer -BaseDirectory $PSScriptRoot -DestinationDirectory $dest 6>$null | Should -BeNullOrEmpty
            Test-Path $dest | Should -BeFalse
        }

        It 'adds Claude Code rules once, keeping existing settings and rules' {
            $settings = Join-Path $script:TmpDir 'settings.json'
            '{ "theme": "dark", "permissions": { "allow": ["Bash(git status)"], "deny": ["Read(./.env)"] } }' | Set-Content $settings
            Set-GoDaddyMcpClaudePermission -SettingsPath $settings | Should -BeTrue
            Set-GoDaddyMcpClaudePermission -SettingsPath $settings | Should -BeFalse -Because 'a second run changes nothing'
            $s = Get-Content $settings -Raw | ConvertFrom-Json
            $s.theme | Should -Be 'dark'
            $s.permissions.deny | Should -Be @('Read(./.env)')
            $s.permissions.allow | Should -Contain 'Bash(git status)'
            $s.permissions.allow | Should -Contain 'mcp__godaddy__godaddy_list_dns_records'
            $s.permissions.allow | Should -Not -Contain 'mcp__godaddy__godaddy_update_dns_record'
            $s.permissions.ask | Should -Contain 'mcp__godaddy__godaddy_update_dns_record'
            foreach ($rule in 'Bash(gddy dns set:*)', 'Bash(*gddy* dns delete *)', 'PowerShell(gddy dns set *)', 'PowerShell(*gddy* api call *)') {
                $s.permissions.ask | Should -Contain $rule -Because 'raw gddy writes must prompt from either shell tool'
            }
            @($s.permissions.allow | Where-Object { $_ -eq 'mcp__godaddy__godaddy_verify_dns' }).Count | Should -Be 1
        }

        It 'keeps a one-time backup of the original and leaves date-like values untouched' {
            $settings = Join-Path $script:TmpDir 'settings.json'
            $original = '{ "note": "2024-01-15T10:00:00Z", "permissions": { "allow": [] } }'
            $original | Set-Content $settings -NoNewline
            Set-GoDaddyMcpClaudePermission -SettingsPath $settings | Out-Null
            Get-Content "$settings.pre-godaddy.bak" -Raw | Should -Be $original
            (Get-Content $settings -Raw) | Should -Match '"note": "2024-01-15T10:00:00Z"'
            @(Get-ChildItem $script:TmpDir -Filter '*.tmp') | Should -BeNullOrEmpty
        }

        It 'creates Claude Code settings when none exist, and leaves invalid JSON untouched' {
            $fresh = Join-Path $script:TmpDir 'new\settings.json'
            Set-GoDaddyMcpClaudePermission -SettingsPath $fresh | Should -BeTrue
            (Get-Content $fresh -Raw | ConvertFrom-Json).permissions.ask | Should -Contain 'mcp__godaddy__godaddy_create_dns_record'
            $bad = Join-Path $script:TmpDir 'bad.json'
            '{ not json' | Set-Content $bad
            Set-GoDaddyMcpClaudePermission -SettingsPath $bad 3>$null | Should -BeFalse
            Get-Content $bad -Raw | Should -Match 'not json'
        }
    }

    Context 'Install-AIAgentsMcpConfiguration (orchestration)' {
        BeforeEach {
            # Force npm/npx/dotnet/gh/playwright "absent" so the real package
            # installers never run; everything else is mocked at the helper
            # seam so we assert wiring behavior, not side effects.
            Mock Get-Command -ParameterFilter { $Name -in @('npm','npx','dotnet','gh','playwright') } { $null }
            Mock Get-NpmGlobalRoot { 'C:\fake\npm' }
            Mock Resolve-McpServerCommand { @{ Command = 'npx'; Arguments = @('-y', $PackageName) } }
            Mock Add-McpServerToJsonConfig { }
            Mock Add-McpServerToTomlConfig { }
            Mock Test-IsElevated { $false }
            Mock Set-PersistedGitHubToken { }
            Mock Get-McpProfileTargets { @() }
            Mock Add-McpProfileSentinel { $false }
            # Whether gddy is installed is machine state; pin it absent here.
            Mock Install-GoDaddyMcpServer { $null }
            Mock Set-GoDaddyMcpClaudePermission { $false }
        }

        It 'writes the godaddy server into Claude Code, Claude Desktop, Copilot CLI and Codex -- not Grok or Antigravity -- with Claude Code permissions, when gddy is present' {
            Mock Install-GoDaddyMcpServer { Get-GoDaddyMcpServerEntry -ScriptPath 'C:\x\GoDaddyDnsMcp.ps1' -PwshPath 'pwsh' }
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            Install-AIAgentsMcpConfiguration 6>$null
            foreach ($label in 'Claude Code CLI', 'Claude Desktop', 'GitHub Copilot CLI') {
                Should -Invoke Add-McpServerToJsonConfig -Times 1 -Exactly -ParameterFilter { $Server.Name -eq 'godaddy' -and $AgentLabel -eq $label }
            }
            Should -Invoke Add-McpServerToJsonConfig -Times 0 -Exactly -ParameterFilter { $Server.Name -eq 'godaddy' -and $AgentLabel -eq 'Antigravity' }
            Should -Invoke Add-McpServerToTomlConfig -Times 1 -Exactly -ParameterFilter { $Server.Name -eq 'godaddy' -and $AgentLabel -eq 'Codex CLI' }
            Should -Invoke Add-McpServerToTomlConfig -Times 0 -Exactly -ParameterFilter { $Server.Name -eq 'godaddy' -and $AgentLabel -eq 'Grok CLI' }
            Should -Invoke Set-GoDaddyMcpClaudePermission -Times 1 -Exactly
        }

        It 'skips the godaddy server and its permissions when gddy is absent' {
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            Install-AIAgentsMcpConfiguration 6>$null
            Should -Invoke Add-McpServerToJsonConfig -Times 0 -Exactly -ParameterFilter { $Server.Name -eq 'godaddy' }
            Should -Invoke Set-GoDaddyMcpClaudePermission -Times 0 -Exactly
        }

        It 'writes every MCP server into every non-skipped JSON agent' {
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            Install-AIAgentsMcpConfiguration 6>$null
            # 4 servers (no posh -- dotnet absent) x 4 agents = 16, minus
            # context7 and github in both Claude apps (account connectors) and
            # github in GitHub Copilot CLI (built in) = 11.
            Should -Invoke Add-McpServerToJsonConfig -Times 11 -Exactly
        }

        It 'writes every MCP server into both TOML agents, Codex CLI and Grok CLI' {
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            Install-AIAgentsMcpConfiguration 6>$null
            # 4 servers (no posh -- dotnet absent), none skipped for TOML agents.
            Should -Invoke Add-McpServerToTomlConfig -Times 4 -Exactly -ParameterFilter {
                $AgentLabel -eq 'Codex CLI' -and $Path -like '*\.codex\config.toml'
            }
            Should -Invoke Add-McpServerToTomlConfig -Times 4 -Exactly -ParameterFilter {
                $AgentLabel -eq 'Grok CLI' -and $Path -like '*\.grok\config.toml'
            }
        }

        It 'does NOT write the github server into GitHub Copilot CLI (built-in)' {
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            Install-AIAgentsMcpConfiguration 6>$null
            Should -Invoke Add-McpServerToJsonConfig -Times 0 -Exactly -ParameterFilter {
                $AgentLabel -eq 'GitHub Copilot CLI' -and $Server.Name -eq 'github'
            }
        }

        It 'persists the GitHub PAT when one is available' {
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = 'tok_behaviortest'
            try {
                Install-AIAgentsMcpConfiguration 6>$null
                Should -Invoke Set-PersistedGitHubToken -Times 1 -Exactly -ParameterFilter {
                    $Token -eq 'tok_behaviortest'
                }
            } finally {
                $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            }
        }
    }

    Context 'One server at a time (#721)' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:JsonPath = Join-Path $script:TmpDir 'claude.json'
            $script:TomlPath = Join-Path $script:TmpDir 'config.toml'
            Mock Get-AIAgentsMcpJsonAgent { @{ Label = 'Antigravity'; Path = $script:JsonPath } }
            Mock Get-AIAgentsMcpTomlAgent { @{ Label = 'Codex CLI'; Path = $script:TomlPath } }
            Mock Get-Command -ParameterFilter { $Name -in @('npm','npx','dotnet','gh','playwright') } { $null }
            Mock Get-NpmGlobalRoot { $null }
            Mock Test-IsElevated { $false }
            Mock Set-PersistedGitHubToken { }
            Mock Clear-PersistedGitHubToken { }
            Mock Get-McpProfileTargets { @() }
            Mock Install-GoDaddyMcpServer { throw 'not asked for' }
            Mock Test-MachineGitHubTokenPresent { $false }
        }

        It 'installs only the server it is asked for, and then finds only that one' {
            Install-AIAgentsMcpConfiguration -Name 'context7' 6>$null 3>$null
            foreach ($server in Get-AIAgentsMcpServerName) {
                Test-AIAgentsMcpServer -Name $server | Should -Be ($server -eq 'context7') -Because $server
            }
            Should -Invoke Set-PersistedGitHubToken -Times 0 -Exactly
        }

        It 'says nothing about what the other servers need' {
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = ''
            $warnings = @(Install-AIAgentsMcpConfiguration -Name 'context7' 6>$null 3>&1)
            "$warnings" | Should -Not -Match 'GitHub|PoshMcp|playwright'
        }

        It 'finds a server that only a TOML agent names, and not one with a longer name' {
            "[mcp_servers.github-work]`ncommand = `"x`"" | Set-Content $script:TomlPath
            Test-AIAgentsMcpServer -Name 'github' | Should -BeFalse
            "[mcp_servers.github]`ncommand = `"x`"" | Set-Content $script:TomlPath
            Test-AIAgentsMcpServer -Name 'github' | Should -BeTrue
        }

        It 'reads a Claude Code file whose project paths differ only by case' {
            '{ "projects": { "C:/Git": {}, "c:/git": {} }, "mcpServers": { "posh": {} } }' | Set-Content $script:JsonPath
            Test-AIAgentsMcpServer -Name 'posh' | Should -BeTrue
        }

        It 'writes to and removes from such a file, and keeps everything else in it' {
            '{ "when": "2026-01-02T03:04:05+02:00", "projects": { "C:/Git": { "a": 1 }, "c:/git": { "b": 2 } }, "mcpServers": { "mine": { "command": "x" }, "context7": { "command": "old", "disabled": true, "env": { "K": "v" } } } }' |
                Set-Content $script:JsonPath
            Add-McpServerToJsonConfig -Path $script:JsonPath -AgentLabel 'A' -Server @{ Name = 'context7'; Command = 'new'; Arguments = @('-y') } 6>$null
            $c = Get-Content $script:JsonPath -Raw | ConvertFrom-Json -AsHashtable
            $c['mcpServers']['context7']['command'] | Should -Be 'new'
            $c['mcpServers']['context7']['disabled'] | Should -BeTrue
            $c['mcpServers']['context7'].Contains('env') | Should -BeFalse
            Uninstall-AIAgentsMcpServer -Name 'context7' 6>$null
            Test-AIAgentsMcpServer -Name 'context7' | Should -BeFalse
            $c = Get-Content $script:JsonPath -Raw | ConvertFrom-Json -AsHashtable
            $c['mcpServers']['mine']['command'] | Should -Be 'x'
            $c['projects']['C:/Git']['a'] | Should -Be 1
            Get-Content $script:JsonPath -Raw | Should -Match '2026-01-02T03:04:05\+02:00'
            $c['projects']['c:/git']['b'] | Should -Be 2
        }

        It 'counts a missing or invalid config file as not installed' {
            Test-AIAgentsMcpServer -Name 'posh' | Should -BeFalse
            '{ not json' | Set-Content $script:JsonPath
            Test-AIAgentsMcpServer -Name 'posh' | Should -BeFalse
        }

        It 'removes one server from every agent and keeps the others' {
            Install-AIAgentsMcpConfiguration -Name 'context7', 'github' 6>$null 3>$null
            Uninstall-AIAgentsMcpServer -Name 'context7' 6>$null
            Test-AIAgentsMcpServer -Name 'context7' | Should -BeFalse
            Test-AIAgentsMcpServer -Name 'github' | Should -BeTrue
            Should -Invoke Clear-PersistedGitHubToken -Times 0 -Exactly
        }

        It 'clears the saved GitHub token with the GitHub server' {
            Install-AIAgentsMcpConfiguration -Name 'github' 6>$null 3>$null
            Uninstall-AIAgentsMcpServer -Name 'github' 6>$null
            Test-AIAgentsMcpServer -Name 'github' | Should -BeFalse
            Should -Invoke Clear-PersistedGitHubToken -Times 1 -Exactly
        }

        It 'clears a token saved for this user and one saved for all users when elevated' {
            Mock Test-IsElevated { $true }
            Uninstall-AIAgentsMcpServer -Name 'github' 6>$null
            Should -Invoke Clear-PersistedGitHubToken -Times 1 -Exactly -ParameterFilter { $IsElevated }
            Should -Invoke Clear-PersistedGitHubToken -Times 1 -Exactly -ParameterFilter { -not $IsElevated }
        }

        It 'fails when a token saved for all users stays behind' {
            Mock Test-MachineGitHubTokenPresent { $true }
            { Uninstall-AIAgentsMcpServer -Name 'github' 6>$null } | Should -Throw '*as administrator*'
        }
    }

    Context 'Remote servers, once per agent (#723)' {
        BeforeEach {
            $script:TmpDir = New-TempDir
            $script:TempRoots.Add($script:TmpDir)
            $script:Paths = @{}
            foreach ($a in 'Claude Desktop', 'Claude Code CLI', 'Antigravity', 'GitHub Copilot CLI', 'Codex CLI', 'Grok CLI') {
                $script:Paths[$a] = Join-Path $script:TmpDir "$a.config"
            }
            Mock Get-AIAgentsMcpJsonAgent {
                foreach ($a in 'Claude Desktop', 'Claude Code CLI', 'Antigravity', 'GitHub Copilot CLI') { @{ Label = $a; Path = $script:Paths[$a] } }
            }
            Mock Get-AIAgentsMcpTomlAgent { foreach ($a in 'Codex CLI', 'Grok CLI') { @{ Label = $a; Path = $script:Paths[$a] } } }
            Mock Get-Command { $null } -ParameterFilter { $Name -in @('npm', 'npx', 'dotnet', 'gh', 'playwright') }
            Mock Get-NpmGlobalRoot { $null }
            Mock Test-IsElevated { $false }
            Mock Set-PersistedGitHubToken { }
            Mock Get-McpProfileTargets { @() }
            $env:GITHUB_PERSONAL_ACCESS_TOKEN = 'tok_behaviortest'
            $script:Servers = { param($agent) (Get-Content $script:Paths[$agent] -Raw | ConvertFrom-Json -AsHashtable)['mcpServers'] }
            $script:Apply = { Install-AIAgentsMcpConfiguration -Name 'context7', 'github' 6>$null 3>$null }
        }
        AfterEach { $env:GITHUB_PERSONAL_ACCESS_TOKEN = '' }

        It 'gives each agent the remote address in its own form' {
            & $script:Apply
            (& $script:Servers 'Antigravity')['context7'].Keys | Should -Be 'serverUrl'
            (& $script:Servers 'Antigravity')['context7']['serverUrl'] | Should -Be 'https://mcp.context7.com/mcp'
            $copilot = (& $script:Servers 'GitHub Copilot CLI')
            $copilot.Keys | Should -Be 'context7'
            $copilot['context7']['type'] | Should -Be 'http'
            $copilot['context7']['url'] | Should -Be 'https://mcp.context7.com/mcp'
            foreach ($agent in 'Codex CLI', 'Grok CLI') {
                $toml = Get-Content $script:Paths[$agent] -Raw
                $toml | Should -Match '(?s)\[mcp_servers\.context7\]\s+url = "https://mcp\.context7\.com/mcp"'
                $toml | Should -Match '(?s)\[mcp_servers\.github\]\s+url = "https://api\.githubcopilot\.com/mcp/"\s+bearer_token_env_var = "GITHUB_PERSONAL_ACCESS_TOKEN"'
                $toml | Should -Not -Match 'command ='
            }
        }

        It 'runs GitHub locally in Antigravity, and writes the token to no file' {
            & $script:Apply
            (& $script:Servers 'Antigravity')['github']['command'] | Should -Be 'npx'
            (& $script:Servers 'Antigravity')['github'].Contains('serverUrl') | Should -BeFalse
            foreach ($file in Get-ChildItem $script:TmpDir -File) { Get-Content $file -Raw | Should -Not -Match 'tok_behaviortest' }
        }

        It 'removes the local copies this bucket wrote into Claude, and nothing else' {
            '{ "keep": 1, "mcpServers": { "mine": { "command": "x" },
               "context7": { "command": "C:\\npm\\context7-mcp.cmd", "args": [] },
               "github": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"] } } }' |
                Set-Content $script:Paths['Claude Code CLI']
            '{ "mcpServers": { "github": { "command": "C:\\npm\\mcp-server-github.cmd", "args": [] } } }' | Set-Content $script:Paths['Claude Desktop']
            & $script:Apply
            (& $script:Servers 'Claude Code CLI').Keys | Should -Be 'mine'
            (Get-Content $script:Paths['Claude Code CLI'] -Raw | ConvertFrom-Json).keep | Should -Be 1
            (& $script:Servers 'Claude Desktop').Count | Should -Be 0
        }

        It 'keeps an entry in Claude or Copilot CLI that someone else wrote: <Entry>' -ForEach @(
            @{ Entry = '{ "type": "http", "url": "https://api.githubcopilot.com/mcp/" }' }
            @{ Entry = '{ "command": "docker", "args": ["run", "-i", "mcp/server-github"] }' }
            @{ Entry = '{ "command": "npx", "args": ["-y", "@modelcontextprotocol/server-github", "--extra"] }' }
            @{ Entry = '{ "command": "C:\\npm\\mcp-server-github.cmd", "args": [], "env": { "GITHUB_HOST": "https://ghe.example" } }' }
        ) {
            $agents = 'Claude Code CLI', 'GitHub Copilot CLI'
            foreach ($agent in $agents) { "{ `"mcpServers`": { `"github`": $Entry } }" | Set-Content $script:Paths[$agent] }
            Test-AIAgentsMcpServer -Name 'github' | Should -BeFalse -Because 'the bucket did not set it up'
            & $script:Apply
            foreach ($agent in $agents) { (& $script:Servers $agent).Keys | Should -Contain 'github' }
            Mock Clear-PersistedGitHubToken { }
            Mock Test-MachineGitHubTokenPresent { $false }
            Uninstall-AIAgentsMcpServer -Name 'github' 6>$null
            Reset-AIAgentsMcpConfiguration 6>$null
            foreach ($agent in $agents) { (& $script:Servers $agent).Keys | Should -Contain 'github' }
            Test-AIAgentsMcpServer -Name 'github' | Should -BeFalse
        }

        It 'removes a very old copy that holds the token, from Claude and from Copilot CLI' {
            foreach ($agent in 'Claude Code CLI', 'GitHub Copilot CLI') {
                '{ "mcpServers": { "github": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"], "env": { "GITHUB_PERSONAL_ACCESS_TOKEN": "old" } } } }' |
                    Set-Content $script:Paths[$agent]
            }
            & $script:Apply
            foreach ($agent in 'Claude Code CLI', 'GitHub Copilot CLI') { (& $script:Servers $agent).Keys | Should -Not -Contain 'github' }
        }

        It 'removes the old copies on a reset too' {
            Mock Clear-PersistedGitHubToken { }
            Mock Test-MachineGitHubTokenPresent { $false }
            $agents = 'Claude Code CLI', 'GitHub Copilot CLI'
            foreach ($agent in $agents) {
                '{ "mcpServers": { "github": { "command": "npx", "args": ["-y", "@modelcontextprotocol/server-github"] } } }' | Set-Content $script:Paths[$agent]
            }
            Reset-AIAgentsMcpConfiguration 6>$null
            foreach ($agent in $agents) { (& $script:Servers $agent).Count | Should -Be 0 }
        }

        It 'does not create a Claude config file for these two' {
            & $script:Apply
            Test-Path $script:Paths['Claude Code CLI'] | Should -BeFalse
            Test-Path $script:Paths['Claude Desktop'] | Should -BeFalse
        }

        It 'turns a local entry into a remote one, keeps the user''s settings, and changes nothing on a second run' {
            '{ "mcpServers": { "context7": { "command": "context7-mcp.cmd", "args": [], "env": { "K": "v" }, "disabled": true, "headers": { "Authorization": "mine" } } } }' |
                Set-Content $script:Paths['Antigravity']
            "[mcp_servers.github]`r`ncommand = `"npx`"`r`nargs = [`"-y`"]`r`n[mcp_servers.github.env]`r`nX = `"1`"`r`n" | Set-Content $script:Paths['Codex CLI']
            & $script:Apply
            $c7 = (& $script:Servers 'Antigravity')['context7']
            @($c7.Keys | Sort-Object) | Should -Be @('disabled', 'headers', 'serverUrl')
            Get-Content $script:Paths['Codex CLI'] -Raw | Should -Not -Match 'command =|\.env\]'
            $before = @(Get-ChildItem $script:TmpDir -File | Get-FileHash).Hash
            & $script:Apply
            @(Get-ChildItem $script:TmpDir -File | Get-FileHash).Hash | Should -Be $before
        }

        It 'turns a remote entry back into a local one without the address' {
            '{ "mcpServers": { "s": { "type": "http", "url": "https://x", "tools": ["*"] } } }' | Set-Content $script:Paths['GitHub Copilot CLI']
            Add-McpServerToJsonConfig -Path $script:Paths['GitHub Copilot CLI'] -AgentLabel 'GitHub Copilot CLI' -Server @{ Name = 's'; Command = 'c'; Arguments = @('a') } 6>$null
            @((& $script:Servers 'GitHub Copilot CLI')['s'].Keys | Sort-Object) | Should -Be @('args', 'command', 'tools')
        }

        It 'installs no npm package for Context7' {
            Get-AIAgentsMcpNpmPackage -Name 'context7' | Should -BeNullOrEmpty
        }
    }

    Context 'Reset-AIAgentsMcpConfiguration (prune)' {
        BeforeEach {
            Mock Get-Command -ParameterFilter { $Name -eq 'npm' } { $null }
            Mock Remove-McpServerFromJsonConfig { }
            Mock Remove-McpServerFromTomlConfig { }
            Mock Test-IsElevated { $false }
            Mock Get-McpProfileTargets { @() }
            Mock Clear-PersistedGitHubToken { }
        }

        It 'uninstalls the Context7 package of an older version (#723)' {
            Mock Get-Command -ParameterFilter { $Name -eq 'npm' } { 'npm' }
            $script:removed = @()
            function npm.cmd { $script:removed += $args[-1] }
            Reset-AIAgentsMcpConfiguration 6>$null
            $script:removed | Should -Contain '@upstash/context7-mcp'
        }

        It 'prunes every deprecated server from both TOML agents, Codex CLI and Grok CLI' {
            Reset-AIAgentsMcpConfiguration 6>$null
            foreach ($name in (Get-AIAgentsDeprecatedMcpServer)) {
                foreach ($label in 'Codex CLI','Grok CLI') {
                    Should -Invoke Remove-McpServerFromTomlConfig -Times 1 -Exactly -ParameterFilter {
                        $AgentLabel -eq $label -and $ServerName -eq $name
                    }
                }
            }
        }
    }
}
