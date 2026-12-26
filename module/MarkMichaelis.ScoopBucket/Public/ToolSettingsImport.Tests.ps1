<#
.SYNOPSIS
    Light-suite Pester coverage for the MarkMichaelis tool configuration imports
    (Import-WindowsTerminalSettings, Import-ClaudeCodeSettings; #412).

.DESCRIPTION
    Pins the desired-state contract both ConfigScripts rely on. Every target path is
    redirected into TestDrive, each import runs twice, and the second run must change
    nothing while the user's unrelated settings, hooks, and profile lines survive.
#>

BeforeAll {
    Import-Module (Resolve-Path (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1')) -Force
    $script:bucketDir = Resolve-Path (Join-Path $PSScriptRoot '..\..\..\bucket')
    $script:wtConfig = Join-Path $script:bucketDir 'os\MarkMichaelisWindowsTerminalSettings.jsonc'
    $script:claudeConfig = Join-Path $script:bucketDir 'ai\MarkMichaelisClaudeCodeSettings.jsonc'

    function Invoke-WtImport {
        param([Parameter(Mandatory)][string]$Root, [switch]$NoGitBash, [switch]$WhatIf)
        $gitBash = Join-Path $Root 'Git\bin\bash.exe'
        if (-not $NoGitBash -and -not $WhatIf) { New-Item -ItemType File -Path $gitBash -Force | Out-Null }
        Import-WindowsTerminalSettings -ConfigPath $script:wtConfig `
            -SettingsPath (Join-Path $Root 'wt\settings.json') -ClaudeHome (Join-Path $Root '.claude') `
            -ProfilePath (Join-Path $Root 'profile.ps1') -BashrcPath (Join-Path $Root '.bashrc') `
            -BashProfilePath (Join-Path $Root '.bash_profile') -GitBashPath $gitBash -WhatIf:$WhatIf `
            -LegacyTabsDir (Join-Path $Root 'legacy')
    }

    function Invoke-ClaudeImport {
        param([Parameter(Mandatory)][string]$Root, [switch]$WhatIf)
        Import-ClaudeCodeSettings -ConfigPath $script:claudeConfig -ClaudeHome (Join-Path $Root '.claude') -WhatIf:$WhatIf
    }

    function Read-TestJson([string]$Path) { Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable }

    function Set-TestFile([string]$Path, [string]$Text) {
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        Set-Content -LiteralPath $Path -Value $Text
    }
}

Describe 'Import-WindowsTerminalSettings' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null
        $script:wt = Join-Path $script:root 'wt\settings.json'
    }

    It 'merges the committed settings, keeps unrelated ones, and changes nothing on a second run' {
        Set-TestFile $script:wt '{ "defaultProfile": "{abc}", "keybindings": [ { "id": "User.copy", "keys": "ctrl+c" } ], "profiles": { "list": [ { "guid": "{abc}", "name": "PowerShell" } ] }, "themes": [ { "name": "Other" } ] }'

        $first = Invoke-WtImport -Root $script:root
        $second = Invoke-WtImport -Root $script:root

        $first.Changed | Should -Contain 'Windows Terminal settings'
        $second.Changed | Should -BeNullOrEmpty
        $s = Read-TestJson $script:wt
        $s['firstWindowPreference'] | Should -Be 'persistedWindowLayout'
        $s['startOnUserLogin'] | Should -BeTrue
        $s['theme'] | Should -Be 'Claude Tabs'
        @($s['themes'] | ForEach-Object { $_['name'] }) | Should -Be @('Other', 'Claude Tabs')
        # A selected tab with no folder color is dark gray, not the Windows accent color (#474).
        ($s['themes'] | Where-Object { $_['name'] -eq 'Claude Tabs' })['tab']['background'] | Should -Be '#3C3C3CFF'
        $s['defaultProfile'] | Should -Be '{abc}'
        $s['keybindings'][0]['keys'] | Should -Be 'ctrl+c'
        @($s['profiles']['list'] | ForEach-Object { $_['name'] }) | Should -Be @('PowerShell', 'Git Bash')
        ($s['profiles']['list'] | Where-Object { $_['name'] -eq 'Git Bash' })['commandline'] | Should -BeLike '*Git\bin\bash.exe" --login -i'
    }

    It 'keeps a Git Bash profile the user already has instead of adding another' {
        Set-TestFile $script:wt '{ "profiles": { "list": [ { "guid": "{mine}", "name": "Git Bash", "commandline": "bash" } ] } }'

        Invoke-WtImport -Root $script:root | Out-Null

        $gitBash = @((Read-TestJson $script:wt)['profiles']['list'] | Where-Object { $_['name'] -eq 'Git Bash' })
        $gitBash.Count | Should -Be 1
        $gitBash[0]['guid'] | Should -Be '{mine}'
    }

    It 'replaces a Claude Tabs theme an earlier install wrote, rather than keeping its accent background (#474)' {
        Set-TestFile $script:wt '{ "themes": [ { "name": "Claude Tabs", "tab": { "background": "accent" } } ] }'

        Invoke-WtImport -Root $script:root | Out-Null

        $claudeTabs = @((Read-TestJson $script:wt)['themes'] | Where-Object { $_['name'] -eq 'Claude Tabs' })
        $claudeTabs.Count | Should -Be 1
        $claudeTabs[0]['tab']['background'] | Should -Be '#3C3C3CFF'
    }

    It 'creates the settings file when Windows Terminal has not written one yet' {
        Invoke-WtImport -Root $script:root | Out-Null

        $s = Read-TestJson $script:wt
        $s['$schema'] | Should -Not -BeNullOrEmpty
        $s['firstWindowPreference'] | Should -Be 'persistedWindowLayout'
    }

    It 'installs the shell integration, with LF-only line endings for bash' {
        Invoke-WtImport -Root $script:root | Out-Null

        $scripts = Join-Path $script:root '.claude\scripts'
        foreach ($name in 'ClaudeTabs.psm1', 'claude-tabs.js', 'claude-tabs.bash') { Join-Path $scripts $name | Should -Exist }
        [System.IO.File]::ReadAllText((Join-Path $scripts 'claude-tabs.bash')) | Should -Not -Match "`r"
    }

    It 'replaces the profile and .bashrc lines an earlier install wrote, in place, then removes its scripts' {
        $profilePath = Join-Path $script:root 'profile.ps1'
        Set-TestFile $profilePath (@(
                'Import-Module posh-git'
                '# Windows Terminal: color tabs by repo; resume Claude sessions in tabs restored after a crash or reboot'
                '$claudeTabsModule = Join-Path $env:LOCALAPPDATA ''WindowsTerminalTabs\ClaudeTabs.psm1'''
                'if (Test-Path $claudeTabsModule) { Import-Module $claudeTabsModule; Invoke-ClaudeTabRestore }'
                'Remove-Variable claudeTabsModule'
                'Import-Module Other'
            ) -join "`r`n")
        [System.IO.File]::WriteAllText((Join-Path $script:root '.bashrc'), (@(
                'alias ll=ls'
                '# note to self: claude-tabs.bash comes from the scoop bucket'
                '# Windows Terminal: color tabs by repo; resume Claude sessions in tabs restored after a crash or reboot'
                '_wtt="$(cygpath -u "$LOCALAPPDATA")/WindowsTerminalTabs/claude-tabs.bash"; [ -f "$_wtt" ] && . "$_wtt"; unset _wtt'
                ''
            ) -join "`n"))
        foreach ($name in 'ClaudeTabs.psm1', 'claude-tabs.js', 'claude-tabs.bash') { Set-TestFile (Join-Path $script:root "legacy\$name") 'old' }

        $first = Invoke-WtImport -Root $script:root
        $second = Invoke-WtImport -Root $script:root

        $first.Changed | Should -Contain 'PowerShell profile'
        $first.Changed | Should -Contain '.bashrc'
        $first.Changed | Should -Contain 'obsolete tab scripts'
        $second.Changed | Should -BeNullOrEmpty
        $profileLines = Get-Content -LiteralPath $profilePath
        $profileLines.Count | Should -Be 6
        $profileLines[0] | Should -Be 'Import-Module posh-git'
        $profileLines[2] | Should -Be '$claudeTabsModule = Join-Path $HOME ''.claude\scripts\ClaudeTabs.psm1'''
        $profileLines[5] | Should -Be 'Import-Module Other'
        $bashrc = [System.IO.File]::ReadAllText((Join-Path $script:root '.bashrc'))
        $bashrc | Should -Not -Match 'WindowsTerminalTabs|\r'
        @($bashrc -split "`n" | Where-Object { $_ -match '^\[ -f .*claude-tabs\.bash' }).Count | Should -Be 1
        $bashrc | Should -Match '^alias ll=ls\n# note to self: claude-tabs\.bash comes from the scoop bucket\n'
        Join-Path $script:root 'legacy' | Should -Not -Exist
    }

    It 'keeps the earlier install''s scripts while a startup file still loads them' {
        Set-TestFile (Join-Path $script:root '.bashrc') '_wtt="$(cygpath -u "$LOCALAPPDATA")/WindowsTerminalTabs/claude-tabs.bash"'
        Set-TestFile (Join-Path $script:root 'legacy\claude-tabs.bash') 'old'

        Invoke-WtImport -Root $script:root -NoGitBash | Out-Null

        Join-Path $script:root 'legacy\claude-tabs.bash' | Should -Exist
    }

    It 'adds the profile import and the bash source line exactly once' {
        Set-TestFile (Join-Path $script:root 'profile.ps1') 'Import-Module posh-git'

        Invoke-WtImport -Root $script:root | Out-Null
        $second = Invoke-WtImport -Root $script:root

        $second.Changed | Should -BeNullOrEmpty
        $profileLines = Get-Content -LiteralPath (Join-Path $script:root 'profile.ps1')
        $profileLines[0] | Should -Be 'Import-Module posh-git'
        @($profileLines | Where-Object { $_ -match 'ClaudeTabs\.psm1' }).Count | Should -Be 1
        $bashrc = [System.IO.File]::ReadAllText((Join-Path $script:root '.bashrc'))
        @($bashrc -split "`n" | Where-Object { $_ -match 'claude-tabs\.bash' }).Count | Should -Be 1
        $bashrc | Should -Not -Match "`r"
        [System.IO.File]::ReadAllText((Join-Path $script:root '.bash_profile')) | Should -Match '\. ~/\.bashrc'
    }

    It 'leaves an existing ~/.bash_profile alone' {
        Set-TestFile (Join-Path $script:root '.bash_profile') 'echo mine'

        Invoke-WtImport -Root $script:root | Out-Null

        (Get-Content -LiteralPath (Join-Path $script:root '.bash_profile') -Raw).Trim() | Should -Be 'echo mine'
    }

    It 'skips the Git Bash profile and bash files when Git for Windows is absent' {
        Invoke-WtImport -Root $script:root -NoGitBash | Out-Null

        (Read-TestJson $script:wt).Contains('profiles') | Should -BeFalse
        Join-Path $script:root '.bashrc' | Should -Not -Exist
        Join-Path $script:root '.bash_profile' | Should -Not -Exist
    }

    It 'writes nothing under -WhatIf' {
        Invoke-WtImport -Root $script:root -WhatIf | Out-Null

        @(Get-ChildItem -LiteralPath $script:root -Recurse -File).Count | Should -Be 0
    }
}

Describe 'Import-ClaudeCodeSettings' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null
        $script:settings = Join-Path $script:root '.claude\settings.json'
    }

    It 'sets the theme and output style, adds the hook once, and keeps other settings and hooks' {
        Set-TestFile $script:settings '{ "model": "opus", "hooks": { "SessionStart": [ { "hooks": [ { "type": "command", "command": "echo other" } ] } ] } }'

        $first = Invoke-ClaudeImport -Root $script:root
        $second = Invoke-ClaudeImport -Root $script:root

        $first.Changed | Should -Contain 'Claude Code settings'
        $second.Changed | Should -BeNullOrEmpty
        $s = Read-TestJson $script:settings
        $s['model'] | Should -Be 'opus'
        $s['theme'] | Should -Be 'custom:prompt-spotlight'
        $s['outputStyle'] | Should -Be 'Outcomes, not code'
        @($s['hooks']['SessionStart']).Count | Should -Be 2
        $s['hooks']['SessionStart'][0]['hooks'][0]['command'] | Should -Be 'echo other'
        @($s['hooks']['SessionEnd']).Count | Should -Be 1
        $s['hooks']['SessionEnd'][0]['hooks'][0]['command'] | Should -BeLike 'node "*\.claude\scripts\tab-session-hook.js"'
    }

    It 'recognizes an existing tab-session hook even at another path' {
        Set-TestFile $script:settings '{ "hooks": { "SessionStart": [ { "hooks": [ { "type": "command", "command": "node \"D:\\elsewhere\\tab-session-hook.js\"" } ] } ] } }'

        Invoke-ClaudeImport -Root $script:root | Out-Null

        @((Read-TestJson $script:settings)['hooks']['SessionStart']).Count | Should -Be 1
    }

    It 'installs the hook, theme, and output style, and creates settings when missing' {
        Invoke-ClaudeImport -Root $script:root | Out-Null

        $claudeHome = Join-Path $script:root '.claude'
        Join-Path $claudeHome 'scripts\tab-session-hook.js' | Should -Exist
        Join-Path $claudeHome 'output-styles\outcomes-not-code.md' | Should -Exist
        $theme = Read-TestJson (Join-Path $claudeHome 'themes\prompt-spotlight.json')
        $theme['name'] | Should -Be 'Prompt Spotlight'
        $theme['overrides']['userMessageBackground'] | Should -Not -BeNullOrEmpty
        (Read-TestJson $script:settings)['theme'] | Should -Be 'custom:prompt-spotlight'
    }

    It 'writes nothing under -WhatIf' {
        Invoke-ClaudeImport -Root $script:root -WhatIf | Out-Null

        @(Get-ChildItem -LiteralPath $script:root -Recurse -File).Count | Should -Be 0
    }

    Context 'Plugins and marketplaces (#610)' {
        BeforeAll {
            # Stands in for the claude CLI. A function outranks claude.exe, so no test
            # reaches the real CLI or the real ~/.claude.
            function global:claude {
                $line = $args -join ' '
                $global:ClaudeStub.Calls.Add($line)
                $global:LASTEXITCODE = 0
                switch -Regex ($line) {
                    '^plugin marketplace list --json$' {
                        if ($global:ClaudeStub.NotJson) { return 'A new version of claude is available.' }
                        return ConvertTo-Json -InputObject @($global:ClaudeStub.Marketplaces) -Depth 5
                    }
                    '^plugin list --json$' { return ConvertTo-Json -InputObject @($global:ClaudeStub.Plugins) -Depth 5 }
                    '^plugin marketplace update ' {
                        if ($global:ClaudeStub.FailUpdate) { $global:LASTEXITCODE = 1; Write-Error 'network unreachable' -ErrorAction Continue }
                    }
                    '^plugin install ' {
                        # The CLI writes its errors to stderr, not to its output.
                        if ($global:ClaudeStub.FailInstall) { $global:LASTEXITCODE = 1; Write-Error 'plugin not found' -ErrorAction Continue; return }
                    }
                    '^plugin marketplace add (\S+)#(\S+)$' {
                        if ($global:ClaudeStub.FailAdd) { $global:LASTEXITCODE = 1; Write-Error 'clone failed' -ErrorAction Continue; return }
                        $repo = $Matches[1]; $ref = $Matches[2]
                        # Claude Code CLI 2.1.332 rewrites the settings entry without autoUpdate.
                        $path = Join-Path $env:CLAUDE_CONFIG_DIR 'settings.json'
                        $s = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -AsHashtable
                        $s['extraKnownMarketplaces']['intellisdlc-ai'] = @{ source = @{ source = 'github'; repo = $repo; ref = $ref } }
                        Set-Content -LiteralPath $path -Value ($s | ConvertTo-Json -Depth 10)
                        $global:ClaudeStub.Marketplaces = @(@{ name = 'intellisdlc-ai'; source = 'github'; repo = $repo; ref = $ref })
                    }
                    '^plugin install (\S+)$' { $global:ClaudeStub.Plugins += @{ id = $Matches[1]; scope = 'user'; enabled = $true } }
                }
            }
            $script:repo = 'IntelliTect-Samples/IntelliSDLC.ai'
            $script:followingDeployed = @(@{ name = 'intellisdlc-ai'; source = 'github'; repo = $script:repo; ref = 'deployed' })
            $script:pluginInstalled = @(@{ id = 'intellisdlc@intellisdlc-ai'; scope = 'user'; enabled = $true })
            function Get-ChangingCall { @($global:ClaudeStub.Calls | Where-Object { $_ -match '^plugin (marketplace (add|update)|install) ' }) }
        }
        AfterAll {
            Remove-Item -Path Function:\claude -ErrorAction SilentlyContinue
            Remove-Variable -Name ClaudeStub -Scope Global -ErrorAction SilentlyContinue
        }
        BeforeEach {
            $script:savedConfigDir = $env:CLAUDE_CONFIG_DIR
            $env:CLAUDE_CONFIG_DIR = Join-Path $script:root '.claude'
            $global:ClaudeStub = @{
                Calls = [System.Collections.Generic.List[string]]::new(); Marketplaces = @(); Plugins = @()
                FailAdd = $false; FailUpdate = $false; FailInstall = $false; NotJson = $false
            }
        }
        AfterEach { $env:CLAUDE_CONFIG_DIR = $script:savedConfigDir }

        It 'keeps a PC''s own plugins and marketplaces, adds the committed ones, and changes nothing on a second run' {
            Set-TestFile $script:settings '{ "enabledPlugins": { "other@elsewhere": true }, "extraKnownMarketplaces": { "elsewhere": { "source": { "source": "github", "repo": "someone/elsewhere" } }, "intellisdlc-ai": { "source": { "source": "github", "repo": "IntelliTect-Samples/IntelliSDLC.ai" }, "installLocation": "kept" } } }'
            $global:ClaudeStub.Marketplaces = $script:followingDeployed
            $global:ClaudeStub.Plugins = $script:pluginInstalled

            Invoke-ClaudeImport -Root $script:root | Out-Null
            $second = Invoke-ClaudeImport -Root $script:root

            $second.Changed | Should -BeNullOrEmpty
            $s = Read-TestJson $script:settings
            $s['enabledPlugins']['other@elsewhere'] | Should -BeTrue
            $s['enabledPlugins']['intellisdlc@intellisdlc-ai'] | Should -BeTrue
            $s['extraKnownMarketplaces']['elsewhere']['source']['repo'] | Should -Be 'someone/elsewhere'
            $marketplace = $s['extraKnownMarketplaces']['intellisdlc-ai']
            $marketplace['source']['ref'] | Should -Be 'deployed'
            $marketplace['autoUpdate'] | Should -BeTrue
            $marketplace['installLocation'] | Should -Be 'kept' -Because 'a nested key the configuration does not set is kept'
        }

        It 'registers the marketplace at the deployed branch, puts autoUpdate back after the add drops it, then updates it and installs the plugin' {
            $global:ClaudeStub.Marketplaces = @(@{ name = 'intellisdlc-ai'; source = 'github'; repo = $script:repo })

            $first = Invoke-ClaudeImport -Root $script:root

            $calls = Get-ChangingCall
            $calls | Should -Be @(
                "plugin marketplace add $($script:repo)#deployed",
                'plugin marketplace update intellisdlc-ai',
                'plugin install intellisdlc@intellisdlc-ai')
            $marketplace = (Read-TestJson $script:settings)['extraKnownMarketplaces']['intellisdlc-ai']
            $marketplace['source']['ref'] | Should -Be 'deployed'
            $marketplace['autoUpdate'] | Should -BeTrue -Because 'the add drops autoUpdate, so it must be set again'
            $first.Changed | Should -Contain 'marketplace intellisdlc-ai'
            $first.Changed | Should -Contain 'plugin intellisdlc@intellisdlc-ai'

            $global:ClaudeStub.Calls.Clear()
            $second = Invoke-ClaudeImport -Root $script:root

            Get-ChangingCall | Should -BeNullOrEmpty
            $second.Changed | Should -BeNullOrEmpty
        }

        It 'makes no marketplace add on a PC that already follows the deployed branch' {
            $global:ClaudeStub.Marketplaces = $script:followingDeployed
            $global:ClaudeStub.Plugins = $script:pluginInstalled

            Invoke-ClaudeImport -Root $script:root | Out-Null

            Get-ChangingCall | Should -BeNullOrEmpty
        }

        It 'puts the original settings back and fails when a CLI step fails' {
            $original = '{ "model": "opus" }'
            Set-TestFile $script:settings $original
            $global:ClaudeStub.FailAdd = $true

            { Invoke-ClaudeImport -Root $script:root } | Should -Throw '*marketplace add*clone failed*' -Because 'the error names the command and quotes what claude wrote to stderr'

            (Get-Content -LiteralPath $script:settings -Raw).Trim() | Should -Be $original
        }

        It 'removes a settings file it created when the plugin install fails' {
            $global:ClaudeStub.Marketplaces = $script:followingDeployed
            $global:ClaudeStub.FailInstall = $true

            { Invoke-ClaudeImport -Root $script:root } | Should -Throw '*plugin install*plugin not found*'

            $script:settings | Should -Not -Exist
        }

        It 'names the command when claude returns output that is not JSON' {
            $global:ClaudeStub.NotJson = $true

            { Invoke-ClaudeImport -Root $script:root } | Should -Throw '*marketplace list*not JSON*'
        }

        It 'keeps the new settings and only warns when the update after the add fails' {
            $global:ClaudeStub.FailUpdate = $true

            $warnings = @(Invoke-ClaudeImport -Root $script:root 3>&1 | Where-Object { $_ -is [System.Management.Automation.WarningRecord] })

            $warnings.Message | Should -BeLike '*intellisdlc-ai*update*network unreachable*'
            $marketplace = (Read-TestJson $script:settings)['extraKnownMarketplaces']['intellisdlc-ai']
            $marketplace['source']['ref'] | Should -Be 'deployed'
            $marketplace['autoUpdate'] | Should -BeTrue
            Get-ChangingCall | Should -Contain 'plugin install intellisdlc@intellisdlc-ai'
        }

        It 'leaves the CLI alone when the settings folder is not the one the CLI uses' {
            $env:CLAUDE_CONFIG_DIR = Join-Path $TestDrive 'elsewhere'

            Invoke-ClaudeImport -Root $script:root | Out-Null

            $global:ClaudeStub.Calls | Should -BeNullOrEmpty
            (Read-TestJson $script:settings)['enabledPlugins']['intellisdlc@intellisdlc-ai'] | Should -BeTrue
        }

        It 'leaves the CLI alone when claude is not on PATH' {
            # Reading PATH again from the registry would find the real claude.
            Mock Add-MissingRegistryPath -ModuleName MarkMichaelis.ScoopBucket { }
            $stub = ${function:global:claude}
            $savedPath = $env:PATH
            try {
                # Remove-Item function:global:<name> silently removes nothing; Function:\<name>
                # removes the function wherever it is defined.
                Remove-Item -Path Function:\claude
                $env:PATH = Join-Path $env:SystemRoot 'System32'
                Get-Command -Name claude -ErrorAction SilentlyContinue | Should -BeNullOrEmpty -Because 'this test needs no claude at all'

                { Invoke-ClaudeImport -Root $script:root } | Should -Not -Throw
            } finally {
                $env:PATH = $savedPath
                ${function:global:claude} = $stub
            }
            $global:ClaudeStub.Calls | Should -BeNullOrEmpty
            (Read-TestJson $script:settings)['extraKnownMarketplaces']['intellisdlc-ai']['source']['ref'] | Should -Be 'deployed'
            Should -Invoke Add-MissingRegistryPath -ModuleName MarkMichaelis.ScoopBucket -Times 1 -Exactly -Because 'a fresh install puts claude on PATH only in the registry'
        }

        It 'changes nothing through the CLI under -WhatIf' {
            $result = Invoke-ClaudeImport -Root $script:root -WhatIf

            Get-ChangingCall | Should -BeNullOrEmpty
            $result.Changed | Should -BeNullOrEmpty
        }
    }
}

Describe 'Merge-JsonSettings' -Tag 'Light', 'Module' {
    It 'merges nested objects, keeps keys it does not set, and replaces scalars and arrays' {
        $target = [ordered]@{ a = [ordered]@{ keep = 1; over = 1; deep = [ordered]@{ x = 1 } }; list = @(1, 2); s = 'old' }
        $source = [ordered]@{ a = [ordered]@{ over = 2; deep = [ordered]@{ y = 2 } }; list = @(3); s = 'new'; added = [ordered]@{ z = 1 } }

        & (Get-Module MarkMichaelis.ScoopBucket) { param($t, $s) Merge-JsonSettings -Target $t -Source $s } $target $source

        $target['a']['keep'] | Should -Be 1
        $target['a']['over'] | Should -Be 2
        $target['a']['deep']['x'] | Should -Be 1
        $target['a']['deep']['y'] | Should -Be 2
        $target['list'] | Should -Be @(3)
        $target['s'] | Should -Be 'new'
        $target['added']['z'] | Should -Be 1

        $target['added']['z'] = 9
        $source['added']['z'] | Should -Be 1 -Because 'an object copied into the target is not shared with the source'
    }
}

Describe 'Add-MissingRegistryPath' -Tag 'Light', 'Module' {
    It 'adds the registry PATH entries this process lacks, keeps its own, and adds nothing twice' {
        $savedPath = $env:PATH
        try {
            $env:PATH = 'C:\only-in-this-process'
            $machineEntry = @([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';' | Where-Object { $_ })[0]

            & (Get-Module MarkMichaelis.ScoopBucket) { Add-MissingRegistryPath }
            $once = $env:PATH
            & (Get-Module MarkMichaelis.ScoopBucket) { Add-MissingRegistryPath }

            ($once -split ';')[0] | Should -Be 'C:\only-in-this-process'
            $once -split ';' | Should -Contain $machineEntry
            $env:PATH | Should -Be $once -Because 'a second run finds nothing missing'
        } finally {
            $env:PATH = $savedPath
        }
    }
}

Describe 'Committed MarkMichaelis terminal configuration assets' -Tag 'Light', 'Module' {
    It 'parses both configurations' {
        (Read-TestJson $script:wtConfig)['settings']['theme'] | Should -Be 'Claude Tabs'
        (Read-TestJson $script:claudeConfig)['settings']['outputStyle'] | Should -Be 'Outcomes, not code'
    }

    It 'declares the IntelliSDLC.ai marketplace at the deployed branch with auto-update, and enables its plugin (#610)' {
        $settings = (Read-TestJson $script:claudeConfig)['settings']
        $marketplace = $settings['extraKnownMarketplaces']['intellisdlc-ai']
        $marketplace['source']['source'] | Should -Be 'github'
        $marketplace['source']['repo'] | Should -Be 'IntelliTect-Samples/IntelliSDLC.ai'
        $marketplace['source']['ref'] | Should -Be 'deployed'
        $marketplace['autoUpdate'] | Should -BeTrue
        $settings['enabledPlugins']['intellisdlc@intellisdlc-ai'] | Should -BeTrue
    }

    It 'ships a tab module that parses cleanly' {
        $errors = $null
        [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $script:bucketDir 'os\MarkMichaelisClaudeTabs.psm1'), [ref]$null, [ref]$errors) | Out-Null
        $errors | Should -BeNullOrEmpty
    }
}

Describe 'Default configuration when the module loads through its scoop\modules link (#757)' -Tag 'Light', 'Module' {
    # A child process, because the link is a second copy of the module.
    It 'finds the committed configuration in the bucket' {
        $modules = Join-Path $TestDrive 'scoop/modules'
        New-Item -ItemType Directory -Path $modules | Out-Null
        $link = Join-Path $modules 'MarkMichaelis.ScoopBucket'
        $target = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        New-Item -ItemType ($IsWindows ? 'Junction' : 'SymbolicLink') -Path $link -Target $target | Out-Null
        try {
            $run = Join-Path $TestDrive 'run.ps1'
            Set-Content -LiteralPath $run -Value @'
param($Link, $Root)
$env:SCOOPBUCKET_BUCKET_PATH = $null
Import-Module (Join-Path $Link 'MarkMichaelis.ScoopBucket.psd1')
$tabs = @{
    SettingsPath = "$Root/wt/settings.json"; ClaudeHome = "$Root/.claude"; ProfilePath = "$Root/profile.ps1"
    BashrcPath = "$Root/.bashrc"; BashProfilePath = "$Root/.bash_profile"; GitBashPath = "$Root/none"; LegacyTabsDir = "$Root/legacy"
}
$imports = [ordered]@{
    Claude    = { Import-ClaudeCodeSettings -ClaudeHome "$Root/.claude" -WhatIf }
    Terminal  = { Import-WindowsTerminalSettings @tabs -WhatIf }
    PowerToys = { Import-PowerToysSettings -SettingsRoot "$Root/PowerToys" -NoRestart -WhatIf }
}
foreach ($name in $imports.Keys) {
    try { & $imports[$name] | Out-Null; "${name}: ok" } catch { "${name}: $_" }
}
'@
            $out = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $run $link (Join-Path $TestDrive 'target') 2>&1 | ForEach-Object { "$_" }
            $out | Where-Object { $_ -match '^(Claude|Terminal|PowerToys): ' } |
                Should -Be @('Claude: ok', 'Terminal: ok', 'PowerToys: ok') -Because ($out -join "`n")
        } finally {
            # Deletes the link only; a recursive delete would follow it. Some
            # hosts create a junction read-only, which blocks the delete.
            $item = Get-Item -LiteralPath $link -Force
            $item.Attributes = $item.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
            [System.IO.Directory]::Delete($link, $false)
        }
    }
}
