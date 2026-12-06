# Registers the plugin marketplaces and installs the plugins that the committed
# Claude Code configuration declares (#610), through the claude CLI. Settings alone
# are not enough: the CLI does not update a marketplace pinned to a branch ("ref")
# until it is added at that branch, and enabling a plugin does not install it.

function Invoke-ClaudeCli {
    # Runs claude with $Arguments and returns its standard output; with -Json, the
    # output parsed as JSON (an array's items). Throws, naming the command and quoting
    # its error output, when claude exits non-zero or -Json output is not JSON. Git
    # may not prompt for credentials, so an unattended run never waits on a clone.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Arguments,
        [switch]$Json
    )

    $command = "claude $($Arguments -join ' ')"
    # Neither git's terminal prompt nor Git Credential Manager's sign-in window.
    $savedPrompt = $env:GIT_TERMINAL_PROMPT
    $savedGcm = $env:GCM_INTERACTIVE
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GCM_INTERACTIVE = 'never'
    try {
        $records = @(& claude @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $env:GIT_TERMINAL_PROMPT = $savedPrompt
        $env:GCM_INTERACTIVE = $savedGcm
    }
    $stdout = @($records | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
    $stderr = @($records | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { "$_" })
    if ($exitCode -ne 0) {
        throw "$command failed with exit code ${exitCode}: $(($stderr + $stdout) -join ' ')"
    }
    if (-not $Json) { return $stdout }

    $text = $stdout -join "`n"
    try {
        $parsed = @($text | ConvertFrom-Json | Where-Object { $null -ne $_ })
    } catch {
        throw "$command returned output that is not JSON: $text"
    }
    $parsed
}

function Add-MissingRegistryPath {
    # Appends to this process's PATH each Machine and User PATH entry (from the
    # registry) that it lacks, so a CLI installed earlier in this run is found. Unlike
    # Update-PathFromRegistry, it keeps the entries only this process has.
    [CmdletBinding()]
    param()

    $current = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $env:PATH -split ';') { if ($entry) { $current.Add($entry.TrimEnd('\')) | Out-Null } }
    $added = foreach ($scope in 'Machine', 'User') {
        foreach ($entry in [Environment]::GetEnvironmentVariable('Path', $scope) -split ';') {
            if ($entry -and $current.Add($entry.TrimEnd('\'))) { $entry }
        }
    }
    if ($added) { $env:PATH = (@($env:PATH.TrimEnd(';')) + $added) -join ';' }
}

function Sync-ClaudeCodePlugin {
    # For each GitHub marketplace in $Settings.extraKnownMarketplaces that the CLI does
    # not have at the declared repo and ref: adds it, merges $Settings into the settings
    # file again (the add rewrites the marketplace entry without autoUpdate), and updates
    # it. Then installs, at user scope, each plugin $Settings.enabledPlugins enables that
    # is not installed there. Returns 'marketplace <name>' and 'plugin <id>' for each
    # change. A failed update only warns: the add has already cloned the marketplace at
    # its ref, and the CLI's auto-update retries it.
    #
    # Does nothing when $ClaudeHome is not the folder the CLI uses (CLAUDE_CONFIG_DIR,
    # else ~/.claude), so an import into another folder -- a test's -- never touches the
    # real CLI state. Warns and does nothing when claude is not on PATH, even after the
    # registry's PATH entries are added (a fresh install adds claude to PATH there).
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$ClaudeHome,
        [Parameter(Mandatory)][string]$SettingsPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Settings
    )

    $cliHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $normalize = { param($path) [System.IO.Path]::GetFullPath($path).TrimEnd('\', '/') }
    if ((& $normalize $ClaudeHome) -ne (& $normalize $cliHome)) {
        Write-Verbose "Claude Code plugins: $ClaudeHome is not the folder the claude CLI uses ($cliHome), so no marketplace or plugin is registered."
        return
    }

    $marketplaces = $Settings['extraKnownMarketplaces']
    $plugins = $Settings['enabledPlugins']
    $wantedPlugins = @(if ($plugins -is [System.Collections.IDictionary]) { $plugins.Keys | Where-Object { $plugins[$_] -eq $true } })
    $hasMarketplaces = $marketplaces -is [System.Collections.IDictionary] -and $marketplaces.Count -gt 0
    if (-not $hasMarketplaces -and -not $wantedPlugins) { return }

    if (-not (Get-Command -Name claude -ErrorAction SilentlyContinue)) { Add-MissingRegistryPath }
    if (-not (Get-Command -Name claude -ErrorAction SilentlyContinue)) {
        Write-Warning 'claude is not on PATH, so the Claude Code plugins and marketplaces are set in settings.json but not registered or installed. Run Update-Package again once claude is on PATH.'
        return
    }

    if ($hasMarketplaces) {
        $registered = @(Invoke-ClaudeCli -Json -Arguments 'plugin', 'marketplace', 'list', '--json')
        foreach ($name in @($marketplaces.Keys)) {
            $entry = $marketplaces[$name]
            $source = if ($entry -is [System.Collections.IDictionary]) { $entry['source'] }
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
            try {
                Invoke-ClaudeCli -Arguments 'plugin', 'marketplace', 'update', $name | Out-Null
            } catch {
                Write-Warning "Claude Code marketplace $name was added at $target, but the update after it failed; the CLI's auto-update retries it. $($_.Exception.Message)"
            }
            "marketplace $name"
        }
    }

    if ($wantedPlugins) {
        $installed = @(Invoke-ClaudeCli -Json -Arguments 'plugin', 'list', '--json')
        foreach ($id in $wantedPlugins) {
            if ($installed | Where-Object { $_.id -eq $id -and $_.scope -eq 'user' }) { continue }
            if (-not $PSCmdlet.ShouldProcess($id, 'Install Claude Code plugin')) { continue }
            Invoke-ClaudeCli -Arguments 'plugin', 'install', $id | Out-Null
            "plugin $id"
        }
    }
}
