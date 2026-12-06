# Registers the plugin marketplaces and installs the plugins that the committed
# Claude Code configuration declares (#610), through the claude CLI. Settings alone
# are not enough: the CLI does not update a marketplace pinned to a branch ("ref")
# until it is added at that branch, and enabling a plugin does not install it.

function Invoke-ClaudeCli {
    # Runs claude with $Arguments and returns its output. Throws, naming the command,
    # when claude exits non-zero.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$Arguments)

    $output = & claude @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "claude $($Arguments -join ' ') failed with exit code ${LASTEXITCODE}: $($output -join ' ')"
    }
    $output
}

function Sync-ClaudeCodePlugin {
    # For each GitHub marketplace in $Settings.extraKnownMarketplaces that the CLI does
    # not have at the declared repo and ref: adds it, merges $Settings into the settings
    # file again (the add rewrites the marketplace entry without autoUpdate), and updates
    # it. Then installs, at user scope, each plugin $Settings.enabledPlugins enables that
    # is not installed there. Returns 'marketplace <name>' and 'plugin <id>' for each
    # change.
    #
    # Does nothing when $ClaudeHome is not the folder the CLI uses (CLAUDE_CONFIG_DIR,
    # else ~/.claude), so an import into another folder -- a test's -- never touches the
    # real CLI state. Warns and does nothing when claude is not on PATH.
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$ClaudeHome,
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Settings
    )

    $cliHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $normalize = { param($path) [System.IO.Path]::GetFullPath($path).TrimEnd('\', '/') }
    if ((& $normalize $ClaudeHome) -ne (& $normalize $cliHome)) { return }

    $marketplaces = $Settings['extraKnownMarketplaces']
    $plugins = $Settings['enabledPlugins']
    $wantedPlugins = @(if ($plugins -is [System.Collections.IDictionary]) { $plugins.Keys | Where-Object { $plugins[$_] -eq $true } })
    $hasMarketplaces = $marketplaces -is [System.Collections.IDictionary] -and $marketplaces.Count -gt 0
    if (-not $hasMarketplaces -and -not $wantedPlugins) { return }

    if (-not (Get-Command -Name claude -ErrorAction SilentlyContinue)) {
        Write-Warning 'claude is not on PATH, so the Claude Code plugins and marketplaces are set in settings.json but not registered or installed. Run Update-Package again once claude is on PATH.'
        return
    }

    if ($hasMarketplaces) {
        $registered = @((Invoke-ClaudeCli -Arguments 'plugin', 'marketplace', 'list', '--json') -join "`n" | ConvertFrom-Json)
        foreach ($name in @($marketplaces.Keys)) {
            $source = $marketplaces[$name]['source']
            if ($source -isnot [System.Collections.IDictionary] -or $source['source'] -ne 'github' -or -not $source['repo']) { continue }
            $ref = [string]$source['ref']
            $current = $registered | Where-Object { $_.name -eq $name } | Select-Object -First 1
            if ($current -and $current.repo -eq $source['repo'] -and [string]$current.ref -eq $ref) { continue }

            $target = if ($ref) { '{0}#{1}' -f $source['repo'], $ref } else { $source['repo'] }
            if (-not $PSCmdlet.ShouldProcess($name, "Add Claude Code marketplace $target")) { continue }
            Invoke-ClaudeCli -Arguments 'plugin', 'marketplace', 'add', $target | Out-Null
            $file = Read-JsonSettingsFile -Path $SettingsPath
            Merge-JsonSettings -Target $file -Source $Settings
            Write-JsonSettingsFile -Path $SettingsPath -Settings $file -Action 'Apply Claude Code settings' | Out-Null
            Invoke-ClaudeCli -Arguments 'plugin', 'marketplace', 'update', $name | Out-Null
            "marketplace $name"
        }
    }

    if ($wantedPlugins) {
        $installed = @((Invoke-ClaudeCli -Arguments 'plugin', 'list', '--json') -join "`n" | ConvertFrom-Json)
        foreach ($id in $wantedPlugins) {
            if ($installed | Where-Object { $_.id -eq $id -and $_.scope -eq 'user' }) { continue }
            if (-not $PSCmdlet.ShouldProcess($id, 'Install Claude Code plugin')) { continue }
            Invoke-ClaudeCli -Arguments 'plugin', 'install', $id | Out-Null
            "plugin $id"
        }
    }
}
