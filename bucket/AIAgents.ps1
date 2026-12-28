#requires -Version 7.0
# See OSBasePackages.ps1: stops scoop recording a failed install (#504).

[CmdletBinding()]
param(
    # When set, prune any MCP server names this bucket has retired
    # (see $DeprecatedMcpServers below) from existing user MCP configs.
    # Off by default so a routine `scoop install` / reinstall never removes
    # entries the user may still rely on. Intended for direct invocation:
    #   pwsh -File AIAgents.ps1 -Reset
    [switch]$Reset
)

Write-Verbose 'Installing and configuring AIAgents...'
#region MarkMichaelis.ScoopBucket bundle module import (scoop-portable; see README)
$scoopBucketModule = 'MarkMichaelis.ScoopBucket'
$scoopBucketPsd1 = Join-Path $PSScriptRoot "..\module\$scoopBucketModule\$scoopBucketModule.psd1"
if (-not (Test-Path $scoopBucketPsd1)) {
    $scoopBucketRoot = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $PSScriptRoot '..\..\..' }
    $scoopBucketFound = Get-ChildItem -Path (Join-Path $scoopBucketRoot "buckets\*\module\$scoopBucketModule\$scoopBucketModule.psd1") -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($scoopBucketFound) { $scoopBucketPsd1 = $scoopBucketFound.FullName }
}
if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module $scoopBucketModule -Force }
#endregion MarkMichaelis.ScoopBucket bundle module import

# ---------------------------------------------------------------------------
# Package list.
#
# AIAgents owns:
#   - the agent apps themselves (Claude Desktop + every chat/CLI agent we
#     publish a bucket manifest for)
#   - the runtimes those MCP servers need at runtime (Node.js so `npx` is on
#     PATH; PoshMcp pulled in via dotnetTool when the .NET SDK is present)
# The MCP-server JSON/TOML wiring is config state, not a package, so it
# runs as a tail block below.
# ---------------------------------------------------------------------------

$Packages = [Package[]]@(
    # Runtime prerequisites first so MCP-server entries written below
    # actually resolve at agent start-up. DependsOn pulls these in
    # transitively when -Name selects an agent.
    #
    # Node.js, Playwright and GitHub Copilot CLI are Developer Base's too, so
    # each is declared once, in SharedPackages.ps1 (#563). Node.js is the one
    # source of node/npm/npx completion (#222).
    & "$PSScriptRoot\SharedPackages.ps1" -Name 'Node.js'

    # Playwright is a runtime prerequisite, not an agent: the `playwright` MCP
    # server (@playwright/mcp, wired below) drives a real Chromium instance,
    # and the npm package alone ships no browser binaries.
    & "$PSScriptRoot\SharedPackages.ps1" -Name 'Playwright'

    # Office and its AI add-ins, declared once in SharedPackages.ps1 (#663,
    # #766). They are Claude Desktop's and ChatGPT's companions; Office is the
    # Excel/PowerPoint/Word add-ins' dependency, so choosing it here installs
    # Office. The picker shows Office as an item only in MicrosoftOffice365;
    # here it appears under the add-in.
    & "$PSScriptRoot\SharedPackages.ps1" -Name 'Microsoft 365 Apps'

    # Agent apps.
    [Package]@{
        Name        = 'Claude Desktop'
        Installer   = 'winget'
        Id          = 'Anthropic.Claude'
        # Anthropic ships Claude Desktop in two flavors: a machine-context MSIX
        # (requires the runFullTrust restricted capability, only honored on
        # interactive Windows desktop sessions with sideloading enabled) and a
        # user-scope EXE. On headless Windows Server hosted CI runners winget's
        # default MSIX selection fails with APPINSTALLER_CLI_ERROR_INSTALL_SYSTEM_NOT_SUPPORTED
        # (-1978334957). Forcing --scope user routes winget to the EXE installer,
        # which is also Anthropic's actual deployment model (per-user app under
        # %LOCALAPPDATA%\AnthropicClaude). See #85.
        Scope       = 'user'
        # The Claude Office add-ins, shown under Claude Desktop too (#663).
        Companions  = @('Claude for Excel, PowerPoint and Word', 'Claude for Outlook')
        Notes       = 'MCP-capable desktop client. This declarative entry is the only home for the package; the old Claude.json manifest that duplicated it was retired (#550).'
    }
    [Package]@{
        Name        = 'ChatGPT'
        # #553: declared under winget's msstore source, the engine that installs
        # the Store app, for the reason given at 'Claude Code CLI' below. The
        # MarkMichaelis/ChatGPT scoop manifest only runs ai/ChatGPT.ps1, so the
        # wrapper declaration made Update-Package ask scoop, which re-runs it only
        # when this bucket bumps its version. ai/ChatGPT.ps1 stays the canonical
        # declaration; keep Id, Source and VerifyScript identical to it. No
        # PreviousId: that would make Install-Package refuse ChatGPT.json, which
        # stays a valid manifest.
        #
        # Upgrading while ChatGPT runs needs no set-aside: the Store stages the
        # new version without touching the running app, and Windows registers
        # it later (Dakar, 2026-11-25: registration refused at 15:36 with
        # 0x80073D02 "apps need to be closed", then done during the 15:48
        # sign-in). winget asks the Store to close a running app only with
        # --force (AllowForcedAppRestart), which this module never passes.
        # That update was the Store's own; what winget reports for one it
        # starts while the app runs was not observed, so Update-Package may
        # read Updated before Windows registers the new version.
        Installer   = 'winget'
        Id          = '9PLM9XGG6VKS'
        Source      = 'msstore'
        VerifyScript = {
            [bool](Get-AppxPackage -Name 'OpenAI.Codex' -ErrorAction SilentlyContinue)
        }
        # Its Office add-in, off until chosen (#766).
        Companions  = @('ChatGPT for Excel, PowerPoint and Word')
        Notes       = 'Official MS Store listing (publisher: OpenAI), package OpenAI.Codex. Same declaration as ai/ChatGPT.ps1 (canonical). Replaces ChatGPT Classic (9NT1R1C2HH7J), retiring 2027-01-30 (#511).'
    }
    [Package]@{
        Name      = 'Gemini'
        Installer = 'scoop'
        Id        = 'MarkMichaelis/Gemini'
        # Google's terminal agent is Antigravity CLI now that Gemini CLI no
        # longer serves individual accounts (#535).
        Companions = @('Antigravity CLI')
        CISkip    = 'Wraps winget Google.GeminiDesktop, a user-scope nullsoft installer (#534) not yet validated on a headless Server runner.'
    }
    # Antigravity 2.0, Google's desktop agent app (antigravity.google). Not the
    # Antigravity IDE (Google.AntigravityIDE, a VS Code fork): owner decision,
    # #535. The winget manifest declares a nullsoft installer with Scope: user
    # and no machine variant, so Scope='user' is required; without it winget
    # walks back to a stale machine-applicable version (#433).
    [Package]@{
        Name      = 'Antigravity'
        Installer = 'winget'
        Id        = 'Google.Antigravity'
        Scope     = 'user'
        Notes     = 'Antigravity 2.0 desktop agent app, winget Google.Antigravity (publisher Google). User-scope nullsoft only. Shares ~/.gemini/config/mcp_config.json with Antigravity CLI, which the MCP Server Configuration entry below writes.'
    }
    [Package]@{
        Name      = 'Microsoft Copilot'
        Installer = 'scoop'
        Id        = 'MarkMichaelis/MicrosoftCopilot'
    }
    [Package]@{
        Name        = 'Warp'
        Installer   = 'winget'
        Id          = 'Warp.Warp'
        # Warp ships only a per-user installer on Windows (drops warp.exe at
        # %LOCALAPPDATA%\Programs\Warp\warp.exe). Force --scope user so winget
        # doesn't fall back to a machine-context selection that fails on
        # headless CI runners (mirrors the Claude Desktop note above).
        Scope       = 'user'
        # Warp ships a Squirrel-based installer that pops a progress
        # window during install. --silent suppresses that installer UI,
        # and --disable-interactivity keeps winget itself non-interactive
        # so headless / CI runs do not stall on prompts.
        WingetExtraArgs = @('--silent', '--disable-interactivity')
        # Warp's Squirrel installer has been observed to stall after the
        # download phase on real-world updates (issues #269, #272). The
        # 5-minute default sweep timeout (from Update-Package's
        # -PackageTimeoutMinutes) was killing the install before it could
        # finish on slower links / large deltas. Bump *this* package's
        # ceiling to 20 minutes -- still bounded, but generous enough that
        # a healthy download + Squirrel apply completes without being
        # killed. Other packages are unaffected; the global default stays
        # at 5 minutes.
        UpdateTimeoutMinutes = 20
        # Two surfaces from a single binary:
        #   * `warp` — launches the Warp terminal UI (GUI) when run bare,
        #              or the embedded Oz CLI when run with subcommands.
        #   * `oz`   — Warp's canonical CLI name per
        #              docs.warp.dev/reference/cli, used in every CLI
        #              example in Warp's own docs (`oz agent run`,
        #              `oz mcp`, `oz whoami`, etc.). On Windows Warp's
        #              "Install Oz CLI Command" Command Palette action
        #              normally creates this alias; PostInstallScript
        #              below mirrors that headlessly.
        CliCommands = @('warp','oz')
        Completion  = 'auto'
        NativeCompletionKind = 'native'
        Notes       = 'Agentic AI terminal (warp.dev). One binary, two exposed entry points: `warp` (UI + CLI passthrough) and `oz` (the canonical "Oz CLI" used in Warp''s docs for agent / MCP / run management). The winget installer drops warp.exe at %LOCALAPPDATA%\Programs\Warp\ but does NOT add it to PATH; PostInstallScript copies warp.exe -> oz.exe in-place (warp uses argv[0] to brand its --help text and Register-ArgumentCompleter target, so a rename is required — a launcher shim would leave argv[0] as warp.exe) and registers both as scoop shims, mirroring the bcomp.com pattern in DeveloperBasePackages. Tab completion is sourced from the binary itself via `warp completions powershell` / `oz completions powershell` so it tracks whatever subcommands Warp ships. MCP wiring below intentionally skips Warp: Warp manages MCP servers via its in-app Settings > Agents > MCP servers UI (its own store); use `oz mcp` from CLI if parity with the JSON/TOML-wired agents is needed.'
        ExpectedCompletions = @{
            warp = @('--help','--version','agent','mcp','run','completions')
            oz   = @('--help','--version','agent','mcp','run','completions')
        }
        NativeCommandScript = {
            @"
# Warp ships its own clap-derived PowerShell completer. Dot-source it for
# each surface so the completion catalog tracks whatever subcommands the
# installed Warp build actually supports. Warp brands the completer using
# argv[0], so warp.exe registers for `warp.exe` and oz.exe (a copy)
# registers for `oz.exe`; we invoke both. Fall back to a curated top-level
# list per command if the bundled completer is missing or returns
# something we can't recognize (e.g., Warp regressed `… completions
# powershell`, or the binary is not yet on disk when the completion
# profile is being generated).
`$warpDir = Join-Path `$env:LOCALAPPDATA 'Programs\Warp'
`$warpExe = Join-Path `$warpDir 'warp.exe'
`$ozExe   = Join-Path `$warpDir 'oz.exe'

`$fallbackTokens = @(
    '--help','--version','--api-key','--output-format','--debug',
    '--crash-recovery-mechanism',
    'agent','environment','mcp','run','model','login','logout','whoami',
    'integration','schedule','secret','federate','artifact','completions','help'
)

foreach (`$pair in @(
    @{ Cli = 'warp'; Exe = `$warpExe },
    @{ Cli = 'oz';   Exe = `$ozExe   }
)) {
    `$registered = `$false
    if (Test-Path `$pair.Exe) {
        try {
            `$script = & `$pair.Exe completions powershell 2>`$null | Out-String
            if (`$script -match 'Register-ArgumentCompleter') {
                Invoke-Expression `$script
                `$registered = `$true
            }
        } catch { }
    }
    if (-not `$registered) {
        `$cliName = `$pair.Cli
        `$tokens  = `$fallbackTokens
        Register-ArgumentCompleter -Native -CommandName `$cliName -ScriptBlock {
            param(`$wordToComplete, `$commandAst, `$cursorPosition)
            `$tokens | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
                [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
            }
        }.GetNewClosure()
    }
}
"@
        }
        PostInstallScript = {
            try {
                $warpDir = Join-Path $env:LOCALAPPDATA 'Programs\Warp'
                $warpExe = Join-Path $warpDir 'warp.exe'
                $ozExe   = Join-Path $warpDir 'oz.exe'

                if (-not (Test-Path $warpExe)) {
                    Write-Warning "Warp PostInstallScript: warp.exe not found at $warpExe; skipping shims."
                    return
                }

                # Idempotent: drop any prior shim before re-adding so this
                # PostInstallScript stays safe across re-runs / Warp upgrades.
                & scoop shim rm warp 2>&1 | Out-Null
                & scoop shim rm oz   2>&1 | Out-Null

                & scoop shim add warp $warpExe 2>&1 | ForEach-Object { Write-Host "  $_" }

                # Warp uses argv[0] to brand its --help text ("warp.exe"
                # vs. "oz.exe") AND its `completions powershell`
                # Register-ArgumentCompleter command name. A scoop shim is
                # a launcher that spawns the target process, so the
                # target's argv[0] stays warp.exe regardless of the shim
                # name. Copy warp.exe -> oz.exe in-place so `oz` users see
                # the documented branding and the completer registers
                # under the right command name. Re-copy if warp.exe has a
                # newer mtime (handles Warp self-updates).
                $needsCopy = (-not (Test-Path $ozExe)) -or `
                    ((Get-Item $warpExe).LastWriteTimeUtc -gt (Get-Item $ozExe).LastWriteTimeUtc)
                if ($needsCopy) {
                    Copy-Item $warpExe $ozExe -Force
                }

                & scoop shim add oz $ozExe 2>&1 | ForEach-Object { Write-Host "  $_" }
            } catch {
                Write-Warning "Warp shim setup failed: $($_.Exception.Message)"
            }
        }
    }
    # Claude Design (claude.ai/design) has NO separate installer -- it is a
    # surface of the Claude ecosystem, not a package, so there is deliberately
    # no ClaudeDesign manifest. Its local-project-directory workflow ships
    # through THIS `claude` CLI: `/design` imports/edits/syncs a design project
    # inside your codebase and `/design-sync` pulls a design system in. The
    # visual canvas lives at claude.ai/design and appears in the Claude Desktop
    # sidebar (Chat / Cowork / Code / Design) once Anthropic enables its gated
    # rollout for your account. Nothing to install here beyond Claude Code.
    [Package]@{
        Name        = 'Claude Code CLI'
        # #547: declared under winget, the engine that actually installs claude.exe
        # (a per-user portable). The retired MarkMichaelis/ClaudeCode scoop manifest
        # only wrapped this winget call, so declaring the wrapper made Update-Package
        # ask scoop -- which re-ran the wrapper only when this bucket bumped its
        # version, never when Anthropic shipped one -- and made the #464 gate refuse
        # the real winget install as a foreign copy. PreviousInstaller records the wrapper:
        # it takes effect when Uninstall-Package removes the CLI (the wrapper puts
        # nothing on PATH, so the install-time gate never needs it). That uninstall
        # runs at this entry's user scope, so a wrapper installed with -g keeps an
        # empty scoop record -- harmless, since the wrapper itself installs nothing.
        Installer   = 'winget'
        Id          = 'Anthropic.ClaudeCode'
        Scope       = 'user'
        PreviousInstaller = 'scoop'
        PreviousId  = 'MarkMichaelis/ClaudeCode'
        CliCommands = @('claude')
        DependsOn   = @('Node.js')
        Completion  = 'auto'
        Notes       = 'claude has no completion subcommand and no PSCompletions entry. Hand-curated top-level command list. Also the install home for Claude Design''s local-project workflow (/design, /design-sync); claude.ai/design is the web canvas and there is no separate ClaudeDesign package.'
        ExpectedCompletions = @{ claude = @('--help','--version','mcp') }
        # #412: tab-session hook (resume in restored Windows Terminal tabs), Prompt
        # Spotlight theme, and the "Outcomes, not code" output style.
        # #431: test for the FILE, not for $PSScriptRoot. $PSScriptRoot is empty when
        # Update-Package/Install-Package harvest this entry, and under `scoop install`
        # it is the app dir -- which holds only this .ps1 (the manifest's sole url),
        # never the ai\ sibling. Either way the import's module-relative default
        # resolves the same file from scoop's bucket checkout.
        ConfigScript        = {
            $localConfig = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'ai\MarkMichaelisClaudeCodeSettings.jsonc' }
            if ($localConfig -and (Test-Path -LiteralPath $localConfig -PathType Leaf)) {
                Import-ClaudeCodeSettings -ConfigPath $localConfig
            } else {
                Import-ClaudeCodeSettings
            }
        }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName claude -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--print','--continue','--resume','--model','--add-dir',
        '--allowedTools','--disallowedTools','--mcp-config','--append-system-prompt',
        '--verbose','--debug','mcp','config','update','migrate-installer','doctor'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{
        Name        = 'IntelliSDLC.ai'
        Installer   = 'custom'
        Scope       = 'user'
        DependsOn   = @('Claude Code CLI')
        CISkip      = 'Per-user: needs an account that is signed in on the desktop, and changes its Claude Code settings.'
        Notes       = 'Installs the IntelliSDLC.ai machine updater (github.com/IntelliTect-Samples/IntelliSDLC.ai), a per-user scheduled task that keeps the shared working rules for AI coding agents current. Only installs it; afterwards the updater keeps itself current. Runs as the signed-in user, never elevated. Skips with a warning when git, PowerShell 7.5 or Claude Code is missing, or under SYSTEM (#715).'
        UpdateMode  = 'Reinstall'  # rerun the install; it does nothing once the updater is there.
        CustomInstallScript = { Install-IntelliSdlcUpdater }
        VerifyScript        = { Test-IntelliSdlcUpdaterPackage }
    }
    [Package]@{
        Name        = 'Codex CLI'
        # #553: declared under winget, the engine that installs codex.exe (a
        # portable zip, so the #547 set-aside lets it upgrade while codex runs),
        # for the reason given at 'Claude Code CLI' above. The retired
        # MarkMichaelis/Codex scoop manifest only wrapped this winget call. No
        # Scope, so it installs machine-wide and links codex into
        # C:\Program Files\WinGet\Links, like 'Antigravity CLI' and 'Grok CLI'.
        Installer   = 'winget'
        Id          = 'OpenAI.Codex'
        PreviousInstaller = 'scoop'
        PreviousId  = 'MarkMichaelis/Codex'
        CliCommands = @('codex')
        DependsOn   = @('Node.js')
        Completion  = 'auto'
        Notes       = 'codex has no completion subcommand and no PSCompletions entry. Hand-curated top-level command list.'
        ExpectedCompletions = @{ codex = @('--help','--version','exec') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName codex -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--model','--config','--cd','--ask-for-approval','--sandbox',
        '--dangerously-bypass-approvals-and-sandbox','--full-auto','exec','login','logout',
        'mcp','completion','update','resume','--profile'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    # Antigravity CLI replaces Gemini CLI, which Google stopped serving to
    # individual accounts on 2026-06-18 (#535). Gemini CLI is no longer
    # declared; an existing install is left for the owner to remove
    # (choco uninstall gemini-cli; scoop uninstall GeminiCli -g).
    [Package]@{
        Name        = 'Antigravity CLI'
        Installer   = 'winget'
        Id          = 'Google.AntigravityCLI'
        CliCommands = @('agy')
        Completion  = 'auto'
        Notes       = 'Antigravity CLI (agy), Google''s terminal coding agent (antigravity.google/docs/cli). winget per README rule 1: Google.AntigravityCLI is a portable install whose manifest declares the command alias agy and no Scope, so the machine-scope install links agy into C:\Program Files\WinGet\Links (same shape as grok). agy has no completion subcommand and no PSCompletions entry; hand-curated top-level subcommand/flag list. The MCP Server Configuration entry below writes the bucket''s MCP servers into ~/.gemini/config/mcp_config.json, which the CLI shares with the Antigravity app and IDE.'
        # Drawn from `agy --help` of the real 1.4.12 binary.
        ExpectedCompletions = @{ agy = @('--help','--model','mcp','models') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName agy -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        'agent','agents','changelog','help','install','mcp','mic-serve','models','plugin','plugins',
        'remote-control','update',
        '--help','--version','--add-dir','--agent','-c','--continue','--conversation',
        '--dangerously-skip-permissions','--disable-slash-commands','--effort','-i','--input-format',
        '--json-schema','--log-file','--mode','--model','--new-project','--output-format','-p','--print',
        '--print-timeout','--project','--prompt','--prompt-interactive','--remote-control','--sandbox',
        '--settings'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    & "$PSScriptRoot\SharedPackages.ps1" -Name 'GitHub Copilot CLI'
    # Grok Bot (winget xAI.GrokBot), xAI's Windows desktop app. #507 left it
    # out; the owner reversed that in #588. xAI ships no Windows Grok chat
    # app (docs.grok.com lists web, iOS and Android only, checked
    # 2026-12-02), so Grok Bot is the only xAI desktop app. It is a paid
    # agent product (Premium and up). The winget manifest declares a nullsoft
    # installer with Scope: user and no machine variant, so Scope='user' is
    # required, as for Antigravity (#433).
    [Package]@{
        Name      = 'Grok Bot'
        Installer = 'winget'
        Id        = 'xAI.GrokBot'
        Scope     = 'user'
        Notes     = 'Grok Bot, xAI''s desktop agent app (x.ai/bot), winget xAI.GrokBot (publisher xAI). User-scope nullsoft only, installs to %LocalAppData%\Programs\Grok Bot. Requires a paid Grok plan (Premium and up). There is no Windows Grok chat app; use grok.com for chat.'
        CISkip    = 'Wraps winget xAI.GrokBot, a user-scope nullsoft installer not yet validated on a headless Server runner.'
    }
    [Package]@{
        Name        = 'Grok CLI'
        Installer   = 'winget'
        Id          = 'xAI.GrokBuild'
        CliCommands = @('grok')
        Completion  = 'native'
        NativeCompletionKind = 'native'
        NativeCommandScript = { grok completions powershell }
        Notes       = 'Grok Build, xAI''s coding-agent CLI (x.ai/cli). winget per README rule 1: xAI.GrokBuild is published by xAI Corp. as a portable install whose manifest declares the command alias grok and no Scope; `winget show --id xAI.GrokBuild --scope machine` resolves it, so the machine-scope install links grok into C:\Program Files\WinGet\Links (same shape as ripgrep / rclone); winget installs its Microsoft.VCRedist.2015+ dependency itself. Tab completion is clap-generated by the binary (`grok completions powershell`, verified against 1.0.70), so it tracks whatever subcommands the installed build ships. The MCP Server Configuration entry below writes the bucket''s MCP servers into ~/.grok/config.toml ([mcp_servers.<name>], the same TOML layout as Codex).'
        ExpectedCompletions = @{ grok = @('login','mcp','models','sessions','completions') }
    }
    # MCP-server wiring as declarative config. Unlike imperative tail code,
    # a ConfigScript is re-applied by the framework on every install and
    # every update (including no-op updates where no newer version exists)
    # -- the same always-run guarantee completions get. Refresh every installed
    # server on demand with `Update-Package 'MCP Server Configuration'`.
    #
    # Each server is a package (#721), shown under this one in the package
    # list, so it can be turned off or removed on its own. This package only
    # holds them together: it counts as installed when any of them is.
    [Package]@{
        Name       = 'MCP Server Configuration'
        Installer  = 'custom'
        Scope      = 'user'
        Companions = @('Context7 MCP server', 'Playwright MCP server', 'File system MCP server',
            'GitHub MCP server', 'PowerShell MCP server', 'GoDaddy DNS MCP server')
        Notes      = 'Holds the MCP servers together: one package per server, its companions. Refresh the installed ones on demand with Update-Package "MCP Server Configuration".'
        # No-op: the companions do the work.
        CustomInstallScript = { }
    }
    foreach ($mcp in @(
            @{ Package = 'Context7 MCP server';    Server = 'context7';   Needs = @() }
            @{ Package = 'Playwright MCP server';  Server = 'playwright'; Needs = @('Node.js', 'Playwright') }
            @{ Package = 'File system MCP server'; Server = 'filesystem'; Needs = @('Node.js') }
            @{ Package = 'GitHub MCP server';      Server = 'github';     Needs = @('Node.js') }
            @{ Package = 'PowerShell MCP server';  Server = 'posh';       Needs = @() }
            # Listed only where gddy is installed ($script:PackageTargetCommands).
            @{ Package = 'GoDaddy DNS MCP server'; Server = 'godaddy';    Needs = @() })) {
        # Resolve the helper path eagerly (at $Packages-assignment time) and bake
        # it into the scripts as a literal. $PSScriptRoot is correct here on
        # a real bundle dot-source AND under the Get-BundlePackageObjects AST
        # harvest, which seeds $PSScriptRoot for the assignment scope. A deferred
        # `{ ... $PSScriptRoot ... }` body would instead see an EMPTY automatic
        # $PSScriptRoot when Update-Package runs the harvested scriptblock (the
        # ::Create scriptblock has no source file), breaking the dot-source.
        $helper = ". '" + ((Join-Path $PSScriptRoot 'AIAgents.Mcp.ps1') -replace "'", "''") + "'`n"
        [Package]@{
            Name                  = $mcp.Package
            Installer             = 'custom'
            # Per user: it writes the agents' config files in the user's profile.
            Scope                 = 'user'
            DependsOn             = $mcp.Needs
            Notes                 = "Wires the '$($mcp.Server)' MCP server into the MCP-capable agents that do not have it another way. Re-applied on every install, and on every update while an agent has it."
            # Engine no-op: the configuration IS the work, performed in ConfigScript.
            CustomInstallScript   = { }
            ConfigScript          = [scriptblock]::Create($helper + "Install-AIAgentsMcpConfiguration -Name '$($mcp.Server)'")
            VerifyScript          = [scriptblock]::Create($helper + "Test-AIAgentsMcpServer -Name '$($mcp.Server)'")
            CustomUninstallScript = [scriptblock]::Create($helper + "Uninstall-AIAgentsMcpServer -Name '$($mcp.Server)'")
        }
    }
)

# Invoke-PackageInstall finishes every package, then throws one summary error
# when any failed (#522). The tail below runs from the finally so a single
# failed package does not skip it for every package that did install.
try {
    Invoke-PackageInstall -Packages $Packages -Bundle 'AIAgents'
}
finally {
    # Probe-mode short-circuit: when Get-BundlePackages enumerates the bundle
    # in a child runspace it shims Invoke-PackageInstall and sets this flag.
    # The normal MCP wiring now runs as the MCP server packages'
    # ConfigScripts (invoked by the install driver above), so only the opt-in
    # -Reset prune and the best-effort completion sweep remain as tail work.
    # (A condition, not `return`: control cannot leave a finally block.)
    if (-not $global:__SBPKG_IS_PROBE) {
        # Dot-source MCP-wiring helpers. AIAgents.Mcp.ps1 contains function
        # definitions only -- no top-level work -- so the file is safe to source
        # from this bundle as well as from bucket/AIAgents.Mcp.Tests.ps1.
        . (Join-Path $PSScriptRoot 'AIAgents.Mcp.ps1')

        if ($Reset) {
            Reset-AIAgentsMcpConfiguration
        }

        # Tab-completion registration: idempotent best-effort. Skipped (with a
        # warning) when the session isn't elevated so a normal scoop reinstall
        # still succeeds for users without admin rights.
        try {
            Invoke-CliCompletionsSweep -Force -Confirm:$false -ErrorAction Stop | Out-Null
        }
        catch {
            Write-Warning "Skipping CLI tab-completion registration: $($_.Exception.Message)"
        }
    }
}
