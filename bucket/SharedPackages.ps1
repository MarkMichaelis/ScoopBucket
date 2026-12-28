#requires -Version 7.0
# The packages more than one bundle installs, each declared ONCE (#563).
#
# A bundle includes a group inside its own `$Packages = [Package[]]@(...)`
# assignment:
#
#     & "$PSScriptRoot\SharedPackages.ps1" -Name 'Visual Studio Code'
#
# Every bundle that includes a group therefore holds the same declaration, so
# the picker shows one checkbox for it ("also in ...") and Install-Package,
# Update-Package and Uninstall-Package behave the same whichever bundle a name
# resolves to. Two copies could drift; one cannot. SharedPackages.Tests.ps1
# fails when two bundle files declare the same Installer|Id.
#
# Rules for a group:
#   - Call it with the call operator (&), inside the $Packages assignment:
#     Get-BundlePackageObjects evaluates only that assignment.
#   - Sub-items (Companions / DependsOn) are same-bundle only, so a group
#     carries its companions with it, and a bundle that includes a group whose
#     package DependsOn another group includes that group too (GitHub Copilot
#     CLI -> Node.js).
#   - It lives at the bucket root, beside the bundles that include it, and
#     every one of their manifests ships it, so $PSScriptRoot finds it both in
#     a checkout and in a scoop app directory. A bundle in a subfolder
#     (client\MicrosoftOffice365.ps1) looks beside itself first, then one
#     level up.

[CmdletBinding()]
param(
    [Parameter(Mandatory)][string[]]$Name
)

# The Claude and ChatGPT add-ins for Excel, PowerPoint and Word install and are
# detected the same way (#766); each script looks up what differs by $pkg.Id.
# The table is inside each script because a script block does not keep this
# file's variables once the file has run.
$officeAddinInstall = {
    param($pkg)
    $addin = @{
        'Anthropic.ClaudeForMicrosoft365' = @{ App = 'Claude'; Listing = 'WA200010725'; Page = 'Claude for Microsoft 365'; Marker = 'ClaudeForMicrosoft365.opened' }
        'OpenAI.ChatGPTForMicrosoft365'   = @{ App = 'ChatGPT'; Listing = 'WA200010215'; Page = 'ChatGPT'; Marker = 'ChatGPTForMicrosoft365.opened' }
    }[$pkg.Id]
    if (-not $addin) { throw "$($pkg.Name): no Office add-in is known for '$($pkg.Id)'." }
    $listing = "https://marketplace.microsoft.com/en-us/product/office/$($addin.Listing)"
    $marker  = Join-Path $env:LOCALAPPDATA "MarkMichaelis.ScoopBucket\$($addin.Marker)"
    $verify  = { try { [bool](& $pkg.VerifyScript $pkg) } catch { $false } }

    if (& $verify) {
        Write-Host "  $($pkg.Name): the $($addin.App) add-in is already in Excel, PowerPoint and Word; skipping."
        return
    }
    # Open the page once per PC and user; never nag on every sweep.
    if (Test-Path -LiteralPath $marker) {
        Write-Warning "  $($pkg.Name): not detected in all of Excel, PowerPoint and Word. If you have not installed it yet, open $listing and select 'Get it now', then open each app once."
        return
    }
    # Never block on input that cannot come: no browser click is
    # possible in CI, a non-interactive session or over SSH.
    $nonInteractive = ($env:CI -and $env:CI -notin @('false','0')) -or $env:SSH_CONNECTION -or
        -not [Environment]::UserInteractive -or [Console]::IsInputRedirected
    if ($nonInteractive) {
        Write-Warning "  $($pkg.Name): needs one click in a browser. Open $listing and select 'Get it now'."
        return
    }

    Write-Host "  Opening the $($addin.Page) page on Microsoft AppSource. Select 'Get it now', then open Excel, PowerPoint and Word once each."
    try {
        Start-Process $listing | Out-Null
        New-Item -ItemType Directory -Path (Split-Path -Parent $marker) -Force | Out-Null
        Set-Content -LiteralPath $marker -Value (Get-Date -Format o)
    } catch {
        Write-Warning "  Could not open the browser: $($_.Exception.Message). Open $listing yourself."
        return
    }
    $deadline = (Get-Date).AddSeconds(180)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 10
        if (& $verify) { Write-Host "  $($pkg.Name): detected in Excel, PowerPoint and Word."; return }
    }
    Write-Warning "  $($pkg.Name): not detected in all three apps yet. Office records the add-in the first time each app starts after the install, so open Excel, PowerPoint and Word once."
}
$officeAddinVerify = {
    param($pkg)
    # The domain each add-in is served from, as a pattern.
    $domain = @{
        'Anthropic.ClaudeForMicrosoft365' = 'pivot\.claude\.ai'
        'OpenAI.ChatGPTForMicrosoft365'   = 'bps\.openai\.com'
    }[$pkg.Id]
    # An empty pattern would match every add-in.
    if (-not $domain) { return $false }
    # Each Office app the entry covers must have the add-in.
    $officeApps = @('Excel', 'Word', 'PowerPoint')
    $wef = Join-Path $env:LOCALAPPDATA 'Microsoft\Office\16.0\Wef'
    if (-not (Test-Path -LiteralPath $wef)) { return $false }
    # Cache files are binary or UTF-16 and may be open in a running
    # Office app: read shared, search the bytes as Latin-1 for the
    # app domain in both 8-bit and UTF-16 form, skip unreadable files.
    $readText = {
        param([string]$path)
        try {
            $stream = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
            $buffer = [IO.MemoryStream]::new()
            try { $stream.CopyTo($buffer) } finally { $stream.Dispose() }
            # Code page 28591 is Latin-1 on every .NET version.
            [Text.Encoding]::GetEncoding(28591).GetString($buffer.ToArray()) -replace "`0", ''
        } catch { '' }
    }
    # Ids (GUID or lower-case AppSource asset id) of cached add-in
    # manifests that name the app domain. Real ExtendedManifest
    # files can be tiny stubs without the domain (seen on a real PC),
    # so this is only one of two signals.
    $addinIds = @(Get-ChildItem -LiteralPath $wef -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Directory.Name -in @('ExtendedManifest', 'Manifests') -and $_.Length -lt 5MB } |
        Where-Object { (& $readText $_.FullName) -match $domain } |
        ForEach-Object { ($_.Name -split '_')[0] } | Sort-Object -Unique)
    # AppCommands file names are <id>18.0<App><locale>, one per app;
    # the file itself holds the add-in's commands, which name the app
    # domain. A file counts when its id has such a manifest or its
    # own contents name the domain.
    $commandFiles = @(Get-ChildItem -LiteralPath (Join-Path $wef 'AppCommands') -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Length -lt 5MB })
    foreach ($app in $officeApps) {
        $found = $false
        foreach ($file in $commandFiles) {
            # The version part (18.0 today) is matched loosely.
            if ($file.Name -notmatch "\d+\.\d+$app") { continue }
            # Ids can end in digits, so test known ids as a prefix
            # rather than parse the id out of the name.
            $name = $file.Name
            $idMatch = @($addinIds | Where-Object { $name -match ('^' + [regex]::Escape($_) + "\d+\.\d+$app") }).Count -gt 0
            if ($idMatch -or (& $readText $file.FullName) -match $domain) { $found = $true; break }
        }
        if (-not $found) { return $false }
    }
    return $true
}

$groups = [ordered]@{
'Git' = @(
    # Git's set-up, split out of the retired GitConfigure manifest so each
    # piece can be turned off on its own (#563). Installed with Git as its
    # companions; OS Base and Git Tools both show them under Git.
    [Package]@{ Name = 'ssh-agent';                    Installer = 'scoop'; Id = 'MarkMichaelis/GitSshAgent' }
    [Package]@{ Name = 'Global Git settings';          Installer = 'scoop'; Id = 'MarkMichaelis/GitGlobalSettings' }
    [Package]@{ Name = 'Debug diff tools';             Installer = 'scoop'; Id = 'MarkMichaelis/GitDebugDiffTools' }
    [Package]@{ Name = 'Share Git settings from Data'; Installer = 'scoop'; Id = 'MarkMichaelis/GitShareDataSettings' }
    # Off: it puts private SSH keys in the Data folder, which syncs to Dropbox.
    [Package]@{ Name = 'Link ~\.ssh to Data';          Installer = 'scoop'; Id = 'MarkMichaelis/GitLinkSshToData'; Default = $false }
    [Package]@{
        Name              = 'Git'
        Installer         = 'winget'
        Id                = 'Git.Git'
        # The bucket itself needs git: always installed, never unchecked (#559).
        Required          = $true
        # install.ps1 needs git before any bucket exists, so it installs this
        # predecessor; declaring it is what hands the machine over to this
        # package. Winget also recognizes a Program Files install from any
        # other source (#498).
        PreviousInstaller = 'scoop'
        PreviousId        = 'main/mingit'
        Companions        = @('ssh-agent', 'Global Git settings', 'Debug diff tools', 'Share Git settings from Data', 'Link ~\.ssh to Data')
        CliCommands       = @('git')
        Completion        = 'auto'
        Notes             = 'Git for Windows, machine scope. git has no PowerShell completion command. Git Tools'' posh-git item activates posh-git, which is far richer, so the hand-curated subcommand list below stands aside wherever posh-git is available; registering over it would make the profile order decide which completer wins.'
        ExpectedCompletions = @{ git = @('status','commit','push') }
        NativeCommandScript = {
            @"
if (-not (`$env:PSModulePath -split ';' | Where-Object { `$_ -and (Test-Path -LiteralPath (Join-Path `$_ 'posh-git')) })) {
    Register-ArgumentCompleter -Native -CommandName git -ScriptBlock {
        param(`$wordToComplete, `$commandAst, `$cursorPosition)
        @(
            'add','bisect','branch','checkout','cherry-pick','clone','commit','config','diff',
            'fetch','grep','init','log','merge','mv','pull','push','rebase','remote','reset',
            'restore','revert','rm','show','stash','status','switch','tag','worktree'
        ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
            [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
        }
    }
}
"@
        }
    }
)
'Visual Studio Code' = @(
    # Git's diff and merge tool settings for VS Code; installed with VS Code as
    # its companion, and can be turned off on its own (#559).
    [Package]@{ Name = 'Git settings for VS Code'; Installer = 'scoop'; Id = 'MarkMichaelis/GitConfigVSCode' }
    [Package]@{
        Name        = 'Visual Studio Code'
        Installer   = 'winget'
        Id          = 'Microsoft.VisualStudioCode'
        Companions  = @('Git settings for VS Code')
        CliCommands = @('code')
        Completion  = 'auto'
        Notes       = '`code --help` lists CLI switches but `code` has no completion subcommand and no PSCompletions catalog entry. Hand-curated flag list.'
        ExpectedCompletions = @{ code = @('--help','--diff','--new-window') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName code -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--diff','--merge','--add','--goto','--new-window','--reuse-window',
        '--wait','--locale','--user-data-dir','--profile','--extensions-dir','--list-extensions',
        '--install-extension','--uninstall-extension','--enable-proposed-api','--status',
        '--prof-startup','--disable-extensions','--disable-extension','--sync','--inspect-extensions',
        '--inspect-brk-extensions','--verbose','--log','--telemetry'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
        # EDITOR is the fallback every CLI tool reaches for when it needs the
        # user to edit a file: git with no core.editor, npm, gh, and most
        # POSIX-minded tooling. ConfigScript rather than PostInstallScript so
        # it is re-applied on updates too, not just first install.
        #
        # The decision (claim EDITOR only when unset or already pointing at
        # VS Code; never revert a deliberately chosen editor; warn rather than
        # throw when a machine-scope write needs elevation) lives in
        # Set-DefaultEditorVariable, next to the other desired-state hooks.
        # Because ConfigScript may call only exported functions (scoop runs a
        # bundle outside the module, #524).
        ConfigScript = { Set-DefaultEditorVariable | Out-Null }
    }
)
'Node.js' = @(
    [Package]@{
        Name        = 'Node.js'
        Installer   = 'winget'
        Id          = 'OpenJS.NodeJS.LTS'
        CliCommands = @('node','npm','npx')
        Completion  = 'auto'
        Notes       = 'winget per README rule 1 (#632). The #465 exception kept this on choco while winget lagged it (2026-10-03: choco 26.10.0 vs winget OpenJS.NodeJS 26.7.0 / LTS 24.19.0); it expired when winget caught up: on 2026-12-08 choco nodejs and winget OpenJS.NodeJS.LTS were both 26.14.0, a machine-scope MSI from the OpenJS Foundation. LTS, not OpenJS.NodeJS: winget''s Current id was behind at 26.12.1 the same day. The cross-engine gate does not fire for a choco install (its node.exe is in Program Files\nodejs, outside the choco root); the Node MSI upgrades the existing install in place, and Chocolatey''s record of it is left behind -- drop it with `choco uninstall nodejs nodejs.install -n --skip-autouninstaller`. Required for every npx-based MCP server (playwright, filesystem, github). node/npm have PSCompletions entries but npx does not, so ship a shared hand-curated NativeCommandScript that registers all three uniformly here.'
        ExpectedCompletions = @{
            node = @('--help','--version','--eval')
            npm  = @('install','run','version')
            npx  = @('--help','--version','--package')
        }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName node -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--eval','--print','--check','--interactive','--require','--inspect',
        '--inspect-brk','--enable-source-maps','--experimental-modules','--experimental-vm-modules',
        '--unhandled-rejections','--use-openssl-ca','--no-warnings','--trace-warnings'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
Register-ArgumentCompleter -Native -CommandName npm -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        'install','uninstall','update','run','start','test','version','init','publish','pack',
        'config','cache','audit','outdated','ls','list','link','unlink','search','view','prune',
        'rebuild','restart','stop','adduser','login','logout','whoami','--help','--version'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
Register-ArgumentCompleter -Native -CommandName npx -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--package','--call','--no-install','--ignore-existing','--yes','--no',
        '--shell','--cache','--prefer-offline','--prefer-online','--offline','--quiet','--verbose'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
)
'GitHub Copilot CLI' = @(
    [Package]@{
        Name        = 'GitHub Copilot CLI'
        # #547: declared under winget like the DeveloperBasePackages copy, for
        # the same reason as 'Claude Code CLI' above -- the retired
        # MarkMichaelis/GitHubCopilotCli scoop manifest only wrapped winget
        # GitHub.Copilot (a portable copilot.exe), so the wrapper declaration
        # hid new versions and made the #464 gate refuse the real install.
        Installer   = 'winget'
        Id          = 'GitHub.Copilot'
        PreviousInstaller = 'scoop'
        PreviousId  = 'MarkMichaelis/GitHubCopilotCli'
        CliCommands = @('copilot')
        DependsOn   = @('Node.js')
        Completion  = 'auto'
        Notes       = '`copilot completion` only supports bash/zsh/fish; not in PSCompletions catalog (#73). Hand-curated top-level flag/command list.'
        ExpectedCompletions = @{ copilot = @('--help','--version','--model') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName copilot -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--model','--prompt','--allow-tool','--deny-tool',
        '--allow-all-tools','--add-dir','--no-color','--banner','--resume','--continue',
        '--screen-reader','--log-level','--log-dir','-p','--allow-all-paths'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
)
'Microsoft 365 Apps' = @(
    # Office and its AI add-ins (#663, #766). MicrosoftOffice365 shows the
    # add-ins in a group beside Office (#695); AIAgents shows them under Claude
    # Desktop and ChatGPT, with Office as the Excel/PowerPoint/Word add-ins'
    # dependency.
    [Package]@{
        Name      = 'Microsoft 365 Apps for Enterprise'
        Installer = 'choco'
        Id        = 'Office365ProPlus'
        # The Claude add-ins are installed with Office (#663). ChatGPT's is
        # offered beside them, off until chosen (#766).
        Companions = @('Claude for Excel, PowerPoint and Word', 'Claude for Outlook', 'ChatGPT for Excel, PowerPoint and Word')
        CISkip    = 'Requires GUI session and license activation (choco exit 17004); skipped in CI.'
        Notes     = 'Choco package is the only unattended path; winget Office IDs require an interactive sign-in. Re-confirmed in #465: winget does publish Microsoft.Office (16.0.20228.20124), but it is an Office Deployment Tool wrapper that needs configuration XML and tenant sign-in, so README rule 3 (last resort) is correctly invoked here. Deployment-specific -- do not reclassify without checking the tenant''s activation story.'
    }
    [Package]@{
        # Claude for Microsoft 365: ONE AppSource listing (WA200010725) adds
        # Claude to Excel, PowerPoint and Word. It replaced the Excel-only
        # 'Claude for Excel' entry (#663), whose listing was Excel-only.
        Name        = 'Claude for Excel, PowerPoint and Word'
        Installer   = 'custom'
        # An Id makes the twin declarations one package to the picker (one
        # checkbox under Office and under Claude Desktop).
        Id          = 'Anthropic.ClaudeForMicrosoft365'
        # Per-user: it opens a browser, writes a marker under %LOCALAPPDATA%
        # and reads the user's Office cache, so it must not join Office's
        # elevated batch (#663).
        Scope       = 'user'
        DependsOn   = @('Microsoft 365 Apps for Enterprise')
        UpdateMode  = 'SelfManaged'  # Hosted Office web add-in (AppSource); Microsoft serves updates server-side -- nothing to drive locally.
        Notes       = 'Office Web Add-in from Microsoft AppSource ("Claude for Microsoft 365", asset id WA200010725), one listing for Excel, PowerPoint and Word. No winget/choco/msstore path exists; install is one "Get it now" click in the browser. The page opens once per PC and user (marker ClaudeForMicrosoft365.opened under %LOCALAPPDATA%\MarkMichaelis.ScoopBucket); later runs only print the link until the add-in is detected. Detection: Office''s per-user add-in cache (%LOCALAPPDATA%\Microsoft\Office\16.0\Wef) holds an AppCommands file per Office app whose name carries the add-in id and the app (Excel, Word, PowerPoint) and whose contents name the add-in''s app domain pivot.claude.ai; a cached manifest naming that domain also marks the id as Claude''s (real ExtendedManifest files can be stubs without it). The WEF registry holds only ids, never "Claude" or "Anthropic". Verified only when all three apps have it.'
        CustomInstallScript = $officeAddinInstall
        VerifyScript        = $officeAddinVerify
    }
    [Package]@{
        # OpenAI's one AppSource listing (WA200010215) adds ChatGPT to Excel,
        # PowerPoint and Word. OpenAI has no Outlook add-in (2026-12-28).
        Name        = 'ChatGPT for Excel, PowerPoint and Word'
        Installer   = 'custom'
        Id          = 'OpenAI.ChatGPTForMicrosoft365'
        Scope       = 'user'  # Per-user, like the entry above (#663).
        DependsOn   = @('Microsoft 365 Apps for Enterprise')
        Default     = $false  # Optional (#766): only when chosen, named, or its bundle runs in full.
        UpdateMode  = 'SelfManaged'  # Hosted Office web add-in (AppSource); Microsoft serves updates server-side -- nothing to drive locally.
        Notes       = 'Office Web Add-in from Microsoft AppSource ("ChatGPT", publisher OpenAI, asset id WA200010215), one listing for Excel, PowerPoint and Word. Installed and detected like the Claude entry above; its app domain is bps.openai.com and its marker ChatGPTForMicrosoft365.opened.'
        CustomInstallScript = $officeAddinInstall
        VerifyScript        = $officeAddinVerify
    }
    [Package]@{
        # Outlook add-ins are installed into the MAILBOX, not the PC: one
        # install covers Outlook on the web, new Outlook and classic Outlook
        # on every PC that opens that mailbox. AppSource listing WA200010724
        # (public beta as of 2026-12).
        Name        = 'Claude for Outlook'
        Installer   = 'custom'
        Id          = 'Anthropic.ClaudeForOutlook'
        Scope       = 'user'  # Per-user, like the entry above (#663).
        UpdateMode  = 'SelfManaged'  # Hosted Office web add-in (AppSource); Microsoft serves updates server-side -- nothing to drive locally.
        Notes       = 'Office Web Add-in from Microsoft AppSource ("Claude for Outlook", asset id WA200010724, public beta). It is installed into the Exchange Online mailbox, so one "Get it now" click covers every PC and Outlook on the web. No registry sideload exists for Outlook. The page opens once per PC and user (marker ClaudeForOutlook.opened under %LOCALAPPDATA%\MarkMichaelis.ScoopBucket); later runs only print the link until the add-in is detected. Detection is local and best-effort: a Claude manifest (app domain pivot.claude.ai) cached by classic Outlook in %LOCALAPPDATA%\Microsoft\Office\16.0\Wef that names the Mailbox host, an Outlook AppCommands file that names that domain or belongs to such a manifest, or the app domain in a small file of new Outlook''s local cache. A PC that has not opened Outlook since the install, or that uses only Outlook on the web, shows as not installed.'
        CustomInstallScript = {
            param($pkg)
            $listing = 'https://marketplace.microsoft.com/en-us/product/office/WA200010724'
            $marker  = Join-Path $env:LOCALAPPDATA 'MarkMichaelis.ScoopBucket\ClaudeForOutlook.opened'
            $verify  = { try { [bool](& $pkg.VerifyScript $pkg) } catch { $false } }

            if (& $verify) {
                Write-Host "  $($pkg.Name): the Claude add-in is already in Outlook; skipping."
                return
            }
            # Open the page once per PC and user; never nag on every sweep.
            if (Test-Path -LiteralPath $marker) {
                Write-Warning "  $($pkg.Name): not detected on this PC. If you have not installed it yet, open $listing and select 'Get it now'. It installs into your mailbox, so every PC gets it."
                return
            }
            # Never block on input that cannot come: no browser click is
            # possible in CI, a non-interactive session or over SSH.
            $nonInteractive = ($env:CI -and $env:CI -notin @('false','0')) -or $env:SSH_CONNECTION -or
                -not [Environment]::UserInteractive -or [Console]::IsInputRedirected
            if ($nonInteractive) {
                Write-Warning "  $($pkg.Name): needs one click in a browser. Open $listing and select 'Get it now'."
                return
            }

            Write-Host "  Opening the Claude for Outlook page on Microsoft AppSource. Select 'Get it now'. It installs into your mailbox, so Outlook on every PC gets it."
            try {
                Start-Process $listing | Out-Null
                New-Item -ItemType Directory -Path (Split-Path -Parent $marker) -Force | Out-Null
                Set-Content -LiteralPath $marker -Value (Get-Date -Format o)
            } catch {
                Write-Warning "  Could not open the browser: $($_.Exception.Message). Open $listing yourself."
                return
            }
            $deadline = (Get-Date).AddSeconds(180)
            while ((Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 15
                if (& $verify) { Write-Host "  $($pkg.Name): detected in Outlook."; return }
            }
            Write-Warning "  $($pkg.Name): not detected on this PC yet. Outlook caches the add-in only after it starts, so open Outlook, open any email and select the Claude button."
        }
        VerifyScript = {
            param($pkg)
            # Cache files may be open in a running Outlook: read shared,
            # search the bytes as Latin-1 (8-bit and UTF-16 forms), skip
            # unreadable files.
            $readText = {
                param([string]$path)
                try {
                    $stream = [IO.File]::Open($path, 'Open', 'Read', 'ReadWrite, Delete')
                    $buffer = [IO.MemoryStream]::new()
                    try { $stream.CopyTo($buffer) } finally { $stream.Dispose() }
                    # Code page 28591 is Latin-1 on every .NET version.
                    [Text.Encoding]::GetEncoding(28591).GetString($buffer.ToArray()) -replace "`0", ''
                } catch { '' }
            }
            # Classic Outlook: the Office add-in cache.
            $wef = Join-Path $env:LOCALAPPDATA 'Microsoft\Office\16.0\Wef'
            if (Test-Path -LiteralPath $wef) {
                $claudeIds = [System.Collections.Generic.List[string]]::new()
                foreach ($file in @(Get-ChildItem -LiteralPath $wef -Recurse -File -ErrorAction SilentlyContinue |
                        Where-Object { $_.Directory.Name -in @('ExtendedManifest', 'Manifests') -and $_.Length -lt 5MB })) {
                    $text = & $readText $file.FullName
                    if ($text -notmatch 'pivot\.claude\.ai') { continue }
                    if ($text -match '\bMailbox\b') { return $true }
                    $claudeIds.Add(($file.Name -split '_')[0])
                }
                # Outlook AppCommands files (<id>18.0Outlook<locale>) count when
                # the id has a Claude manifest or the file names the app domain:
                # real ExtendedManifest files can be stubs without it.
                foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $wef 'AppCommands') -Recurse -File -ErrorAction SilentlyContinue |
                        Where-Object { $_.Length -lt 5MB })) {
                    if ($file.Name -notmatch '\d+\.\d+Outlook') { continue }
                    # Ids can end in digits: test known ids as a prefix.
                    $name = $file.Name
                    $idMatch = @($claudeIds | Where-Object { $name -match ('^' + [regex]::Escape($_) + '\d+\.\d+Outlook') }).Count -gt 0
                    if ($idMatch -or (& $readText $file.FullName) -match 'pivot\.claude\.ai') { return $true }
                }
            }
            # New Outlook: small JSON/extensionless files in its package's
            # local cache (mail data files are large and skipped).
            $newOutlook = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.OutlookForWindows_8wekyb3d8bbwe'
            if (Test-Path -LiteralPath $newOutlook) {
                foreach ($file in @(Get-ChildItem -LiteralPath $newOutlook -Recurse -File -ErrorAction SilentlyContinue |
                        Where-Object { $_.Length -lt 1MB -and $_.Extension -in @('', '.json', '.xml', '.ldb', '.log') })) {
                    if ((& $readText $file.FullName) -match 'pivot\.claude\.ai') { return $true }
                }
            }
            return $false
        }
    }
)
'Playwright' = @(
    [Package]@{
        Name        = 'Playwright'
        # #672: declared 'custom' with the member manifest's own scripts (the
        # global npm install, the @playwright/test hand-over and the Chromium
        # download). Declaring the MarkMichaelis/Playwright scoop wrapper made the
        # #464 cross-engine gate find `playwright` under %APPDATA%\npm, owned by
        # npm, and refuse every install (the #473 pattern). 'custom' is outside
        # that gate. Plain npmGlobal is not enough: a global @playwright/test owns
        # the `playwright` shims, so `npm install -g playwright` fails with EEXIST
        # until it is removed, which the custom script does first.
        Installer   = 'custom'
        Id          = 'playwright'
        CliCommands = @('playwright')
        DependsOn   = @('Node.js')
        Completion  = 'auto'
        Notes       = 'Browser automation runtime for the playwright MCP server: the global `playwright` npm package, installed by the same scripts as the Playwright member manifest; ConfigScript downloads the Chromium browser (the npm package ships no browsers). playwright has no completion subcommand and no PSCompletions entry; hand-curated command/flag list, kept identical to the Playwright member bundle so name-resolution order cannot change uninstall/update behavior.'
        ExpectedCompletions = @{ playwright = @('test','install','codegen','show-report') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName playwright -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        'open','codegen','install','install-deps','uninstall','screenshot','pdf',
        'show-trace','trace','cli','mcp','test','show-report','merge-reports',
        'clear-cache','init-agents','init-skills','help',
        '--help','-h','--version','-V',
        '--browser','--headed','--project','--reporter','--workers','--debug','--ui','--grep',
        '--list','--repeat-each','--retries','--timeout','--update-snapshots','--trace','--config'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
        # Install, update, uninstall and Chromium download: kept identical to
        # bucket/developer/Playwright.ps1.
        CustomInstallScript = {
            param($Package)
            $superseded = '@playwright/test'
            if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
                throw 'npm is not on PATH. Install Node.js first.'
            }
            $globalList = & npm.cmd list -g --depth=0 2>$null | Out-String

            # The conflicting global runner must go before npm will place the
            # driver's bin. Only the global copy; projects keep their own.
            if ($globalList -match "(?m)^\S+\s+$([regex]::Escape($superseded))@") {
                Write-Host "Removing the global $superseded; it owns the ``$($Package.Id)`` command the driver needs..."
                & npm.cmd uninstall --global $superseded 2>&1 | ForEach-Object { Write-Host "  $_" }
                if ($LASTEXITCODE -ne 0) {
                    throw "npm uninstall --global $superseded exited with $LASTEXITCODE; installing the driver would fail with EEXIST."
                }
            }

            if ($globalList -match "(?m)^\S+\s+$([regex]::Escape($Package.Id))@") {
                Write-Host "  $($Package.Id) is already installed globally."
                return
            }
            Write-Host "  npm install --global $($Package.Id)"
            & npm.cmd install --global $Package.Id
            if ($LASTEXITCODE -ne 0) { throw "npm install --global $($Package.Id) exited with $LASTEXITCODE." }
        }
        # The only update hook a custom package gets. Same migration, but it
        # always re-runs the install: for npm that IS the upgrade path.
        PostUpdateScript = {
            param($Package)
            $superseded = '@playwright/test'
            if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
                throw 'npm is not on PATH. Install Node.js first.'
            }
            $globalList = & npm.cmd list -g --depth=0 2>$null | Out-String
            if ($globalList -match "(?m)^\S+\s+$([regex]::Escape($superseded))@") {
                Write-Host "Removing the global $superseded; it owns the ``$($Package.Id)`` command the driver needs..."
                & npm.cmd uninstall --global $superseded 2>&1 | ForEach-Object { Write-Host "  $_" }
                if ($LASTEXITCODE -ne 0) {
                    throw "npm uninstall --global $superseded exited with $LASTEXITCODE; installing the driver would fail with EEXIST."
                }
            }
            Write-Host "  npm install --global $($Package.Id)"
            & npm.cmd install --global $Package.Id
            if ($LASTEXITCODE -ne 0) { throw "npm install --global $($Package.Id) exited with $LASTEXITCODE." }
        }
        CustomUninstallScript = {
            param($Package)
            if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
                throw 'npm is not on PATH.'
            }
            & npm.cmd uninstall --global $Package.Id
            if ($LASTEXITCODE -ne 0) { throw "npm uninstall --global $($Package.Id) exited with $LASTEXITCODE." }
        }
        ConfigScript = {
            # Drive the shim in npm's OWN global bin, not whatever `playwright`
            # resolves to on PATH. On a machine with a second Node install,
            # `Get-Command playwright` can point at a different tree entirely --
            # so the browser download would be requested from a binary this
            # package never installed, for a browser revision it never pins.
            $shim = $null
            if (Get-Command npm.cmd -ErrorAction SilentlyContinue) {
                $prefix = (& npm.cmd prefix -g 2>$null | Select-Object -First 1)
                if ($prefix) {
                    $candidate = Join-Path $prefix 'playwright.cmd'
                    if (Test-Path $candidate) { $shim = $candidate }
                }
            }
            if ($shim) {
                Write-Host 'Downloading the Chromium browser for Playwright...'
                & $shim install chromium
            }
            elseif (Get-Command npx -ErrorAction SilentlyContinue) {
                Write-Host 'Downloading the Chromium browser for Playwright (via npx)...'
                & npx.cmd -y 'playwright' install chromium
            }
            else {
                Write-Warning 'Neither the global playwright shim nor npx was found; skipping the Chromium browser download. Run `playwright install chromium` once Node.js is available.'
                return
            }
            if ($LASTEXITCODE -ne 0) {
                Write-Warning "playwright install chromium exited with code $LASTEXITCODE; browser-driving tools (including the Playwright MCP server) may fail at runtime."
            }
        }
    }
)
}

foreach ($n in $Name) {
    if (-not $groups.Contains($n)) {
        throw "SharedPackages.ps1: no shared group named '$n'. Known groups: $($groups.Keys -join ', ')."
    }
    $groups[$n]
}