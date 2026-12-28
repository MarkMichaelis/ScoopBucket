# One-line descriptions the picker shows for each item (#645), keyed by the
# name the picker shows. A bucket manifest's own "description" is used for a
# name this table leaves out. PackageDescriptions.Tests.ps1 fails when a
# declared package has neither, or when a name here no longer exists.
$script:PackageDescriptions = @{
    # Operating system and shell
    '7-Zip'                            = 'Opens and creates zip, 7z, rar and other archives from Explorer or the command line.'
    'bat'                              = 'A cat replacement that shows files with syntax highlighting and line numbers.'
    'Brave'                            = 'A privacy-focused web browser that blocks ads and trackers by default.'
    'Chocolatey'                       = 'The Chocolatey package manager. Installed only when a checked item still needs it.'
    'EnableHybernate'                  = 'Turns on hibernation (powercfg /hibernate on), so Hibernate shows in the power menu.'
    'EnableRemoteDesktop'              = 'Turns on Remote Desktop and opens its firewall rule, so you can connect to this PC with RDP.'
    'Everything'                       = 'Instant file-name search across every drive (voidtools Everything).'
    'Everything CLI'                   = 'es.exe: search the Everything index from the command line.'
    'ffmpeg'                           = 'Command-line tools to convert, cut and record audio and video.'
    'fzf'                              = 'An interactive fuzzy finder for the command line (history, files, anything piped to it).'
    'Google Chrome'                    = 'Google''s web browser.'
    'Google Cloud SDK'                 = 'gcloud, gsutil and bq: command-line tools for Google Cloud.'
    'McAfeeUninstall'                  = 'Removes McAfee software that came preinstalled on the PC.'
    'Parsec'                           = 'Low-latency remote desktop for using another PC (or gaming) over the network.'
    'PowerShellCore'                   = 'PowerShell 7, the current cross-platform release, installed machine-wide.'
    'PowerShellCorePreview'            = 'The preview release of PowerShell 7, side by side with the stable one.'
    'PowerToysSettingsBackup'          = 'Backs up and restores PowerToys settings, so a new PC gets the same setup.'
    'rclone'                           = 'Syncs and copies files to and from cloud storage (Dropbox, OneDrive, Google Drive, S3 and more).'
    'RemapShiftLockToWindowsKey'       = 'Remaps the Caps Lock key to act as the Windows key.'
    'ripgrep'                          = 'rg: very fast text search through files and folders.'
    'SetPowerConfiguration'            = 'Sets sleep, screen-off and lid timeouts for battery and plugged-in power.'
    'Sysinternals Suite'               = 'Microsoft''s troubleshooting tools: Process Explorer, Autoruns, Process Monitor and more.'
    'Tailscale'                        = 'A private network (VPN) between your devices, so you can reach them from anywhere.'
    'TotalCommander'                   = 'A two-pane file manager with built-in FTP, archive and compare tools.'
    'UniversalSilentSwitchFinder'      = 'Finds the silent-install switches of an installer (.exe or .msi).'
    'WinDirStat'                       = 'Shows what is using disk space, as a tree and a color map.'
    'Windows PowerShell 5.1 modules'   = 'Sets up modules and settings for the Windows PowerShell 5.1 that ships with Windows.'
    'Windows Terminal'                 = 'Microsoft''s tabbed terminal for PowerShell, Command Prompt, WSL and SSH.'
    'WSLUbuntu'                        = 'Ubuntu 24.04 LTS under the Windows Subsystem for Linux.'
    'Az PowerShell module'             = 'Azure PowerShell (the Az modules), for managing Azure from PowerShell 7.'

    # Git and developer tools
    'Android Platform Tools'           = 'adb and fastboot, for connecting to and managing Android devices.'
    'Aspire CLI'                       = 'The .NET Aspire command line, for creating and running Aspire apps.'
    'Avalonia Developer Tools'         = 'Developer tools for inspecting Avalonia UI apps while they run.'
    'Beyond Compare'                   = 'Compares and merges files and folders side by side.'
    'Debug diff tools'                 = 'Adds two git diff tools that only print the file paths git passes, for debugging diff setups.'
    'dotnet'                           = 'The .NET SDK, for building and running .NET apps.'
    'Git'                              = 'Git for Windows: the git command line, Git Bash and the credential manager.'
    'Git Extensions'                   = 'A graphical Git client for Windows.'
    'Git settings for Beyond Compare'  = 'Makes Beyond Compare git''s diff and merge tool.'
    'Git settings for Visual Studio'   = 'Registers Visual Studio as a git diff and merge tool you can choose; it does not become the default.'
    'Git settings for VS Code'         = 'Registers VS Code as a git diff and merge tool you can choose; it does not become the default.'
    'GitHub CLI'                       = 'gh: work with GitHub pull requests, issues and repositories from the command line.'
    'GitHub CLI settings'              = 'Lets git sign in to GitHub through gh, and adds a few gh aliases.'
    'GitHub Copilot CLI'               = 'GitHub Copilot in the terminal: an AI coding agent that works in your repositories.'
    'GitKraken'                        = 'A graphical Git client with a visual commit graph.'
    'GitKraken CLI'                    = 'gk: GitKraken''s command line for working across repositories and pull requests.'
    'Global Git settings'              = 'Sets git''s colors, push behavior and line-ending handling.'
    'GoDaddy CLI'                      = 'GoDaddy''s command line for domains, DNS records and hosting.'
    'Lazygit'                          = 'A text-based Git interface that runs in the terminal.'
    'Node.js'                          = 'The Node.js runtime and npm (long-term-support release). Several AI tools need it.'
    'Playwright'                       = 'Browser automation, used by the Playwright MCP server so AI agents can drive a browser.'
    'posh-git'                         = 'Shows git branch and status in the PowerShell prompt, with tab completion for git.'
    'Python'                           = 'The Python language and pip.'
    'ssh-agent'                        = 'Enables the Windows ssh-agent service, so SSH keys can be loaded once per sign-in.'
    'Visual Studio'                    = 'Visual Studio Enterprise, Microsoft''s full IDE for .NET and C++ development.'
    'Visual Studio Code'               = 'Microsoft''s lightweight code editor.'
    'AddLocalRepoBucket'               = 'Adds this bucket a second time, as LocalRepo, for testing bucket changes.'

    # AI agents
    'Antigravity'                      = 'Google''s Antigravity desktop agent app (not the Antigravity IDE).'
    'ChatGPT'                          = 'OpenAI''s ChatGPT desktop app.'
    'Claude Code CLI'                  = 'Anthropic''s Claude Code: an AI coding agent for the terminal.'
    'Claude Desktop'                   = 'Anthropic''s Claude desktop app.'
    'IntelliSDLC.ai'                   = 'Keeps the shared IntelliSDLC.ai working rules for AI coding agents current on this PC.'
    'Codex CLI'                        = 'OpenAI''s Codex: an AI coding agent for the terminal.'
    'Gemini'                           = 'Google''s Gemini desktop app.'
    'Grok Bot'                         = 'xAI''s Grok desktop agent app (needs a paid Grok plan).'
    'Grok CLI'                         = 'xAI''s Grok coding agent for the terminal.'
    'MCP Server Configuration'         = 'Connects the AI agents on this PC to the MCP servers listed below it. Each one can be turned off.'
    'Context7 MCP server'              = 'Lets AI agents look up current documentation for programming libraries. Claude uses your account''s connector.'
    'Playwright MCP server'            = 'Lets AI agents drive a web browser (Chromium).'
    'File system MCP server'           = 'Lets AI agents read and change files in your user folder.'
    'GitHub MCP server'                = 'Lets AI agents work with GitHub, signed in with your GitHub CLI account. Claude uses your account''s connector.'
    'PowerShell MCP server'            = 'Lets AI agents run any PowerShell command on this PC. Needs the .NET SDK.'
    'GoDaddy DNS MCP server'           = 'Lets AI agents read and change GoDaddy DNS records. Needs the GoDaddy CLI.'
    'Microsoft Copilot'                = 'Microsoft Copilot, the consumer AI assistant. Built into Windows 11, so nothing is installed.'
    'Warp'                             = 'An AI-enabled terminal with command search and an agent mode.'

    # Everyday apps
    'AdobeLightroomClassic'            = 'Adobe Lightroom Classic, for organizing and editing photos.'
    'Amazon Kindle'                    = 'Read Kindle books on the PC.'
    'Bitwarden'                        = 'The Bitwarden password manager.'
    'Bitwarden CLI'                    = 'bw: use your Bitwarden vault from the command line.'
    'Bitwarden machine key'            = 'Saves this PC''s access to Bitwarden Secrets Manager for your Multiplex tools. Asks for the key.'
    'calibre'                          = 'Manages an e-book library and converts between e-book formats.'
    'ChatGPT for Excel, PowerPoint and Word' = 'ChatGPT add-in for Excel, PowerPoint and Word. Opens its Microsoft AppSource page; one click there installs it.'
    'Claude for Excel, PowerPoint and Word' = 'Claude add-in for Excel, PowerPoint and Word. Opens its Microsoft AppSource page; one click there installs it.'
    'Claude for Outlook'               = 'Claude add-in for Outlook (beta). Opens its AppSource page; one click adds it to your mailbox for every PC.'
    'DbxCli'                           = 'dbxcli: use Dropbox from the command line.'
    'Dbx drive'                        = 'Type Dbx: in PowerShell to open your Dropbox account, without signing in each time.'
    'DbxProvider'                      = 'The PowerShell module that opens Dropbox as a drive.'
    'PSModules'                        = 'Installs your modules from private GitHub Packages feeds.'
    'Dropbox'                          = 'The Dropbox desktop app, which syncs your Dropbox folder.'
    'Epubor'                           = 'Epubor Ultimate, which converts e-books between formats.'
    'eSpeak NG'                        = 'A text-to-speech engine for many languages.'
    'exiftool'                         = 'Reads and writes photo metadata (EXIF, GPS, dates) from the command line.'
    'Foxit PDF Reader'                 = 'A PDF reader with annotation and form filling.'
    'GeoSetter'                        = 'Adds and edits GPS locations in photos on a map.'
    'Grammarly'                        = 'Grammarly''s desktop app, which checks writing in other apps.'
    'Handy'                            = 'Speech-to-text: hold a key, speak, and it types what you said (runs offline).'
    'Microsoft 365 Apps for Enterprise' = 'Word, Excel, PowerPoint, Outlook and the other Office desktop apps.'
    'Microsoft Office CLI shims'       = 'winword, excel, powerpnt and outlook commands that open Office apps from the command line.'
    'Microsoft OneDrive (machine-wide)' = 'Installs OneDrive for all users on the PC, in place of the per-user copy.'
    'Microsoft Teams'                  = 'Microsoft Teams, for chat, meetings and calls.'
    'Notion'                           = 'Notion''s desktop app, for notes, docs and projects.'
    'PowerToys'                        = 'Microsoft PowerToys: FancyZones, PowerRename, Color Picker and other utilities.'
    'Pushbullet'                       = 'Shows phone notifications on the PC and sends files and links between devices.'
    'Readwise Reader'                  = 'Readwise''s read-it-later app for articles, PDFs and e-books.'
    'Send to Kindle'                   = 'Sends documents from the PC to your Kindle library.'
    'Signal'                           = 'The Signal private messenger.'
    'SmugMug'                          = 'SmugMug''s desktop app, which uploads photos to your SmugMug site.'
    'Snagit'                           = 'TechSmith Snagit, for screenshots and screen recordings.'
    'SoX'                              = 'Sound eXchange: converts and edits audio files from the command line.'
    'Spotify'                          = 'The Spotify music app.'
    'Todoist'                          = 'The Todoist to-do list app.'
    'VPN Unlimited'                    = 'KeepSolid''s VPN Unlimited app.'
    'WhatsApp'                         = 'The WhatsApp desktop app.'
    'Zoom'                             = 'Zoom video meetings.'
}

function Get-PackageDescription {
    # The description the picker shows for an item: this table's, else the
    # fallback (a bucket manifest's own description), else none.
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name, [string]$Fallback = '')
    $own = $script:PackageDescriptions[$Name]
    if ($own) { $own } elseif ($Fallback) { $Fallback } else { '' }
}

# Companions shown in a group of their own beside their package, instead of
# under it: the package's name, then the group's (#695).
$script:PickerCompanionGroups = @{
    'Microsoft 365 Apps for Enterprise' = 'Microsoft 365 Add-in Apps'
}

# Prerequisites the list does not show (#709): they install with whatever needs
# them, and by name with Install-Package.
$script:PickerHiddenPackages = @('Playwright')

# Prerequisites shown only as an item of their own group, not again under each
# package that needs them (#709).
$script:PickerItemOnlyPackages = @('Node.js')

# What else stops working when an item is uninstalled, shown under it on the
# review screen (#697), keyed by the name the picker shows.
$script:PickerRemovalWarnings = @{
    'OpenSSHServer'        = 'Your other PCs can no longer reach this PC over SSH.'
    'RegisterBucketModule' = 'New PowerShell windows will no longer have Install-Package.'
    'SshOwnerAccess'       = 'Your other PCs may no longer sign in to this PC over SSH.'
    'Windows Terminal'     = 'If this window is Windows Terminal, it closes and the rest does not run.'
}

# Packages that only act on a program already on the PC (#701): the package's
# name, then the installed-program name it needs. Without that program, the
# list and Install-Package -Name '*' leave the package out.
$script:PackageTargetPrograms = @{
    'McAfeeUninstall' = '*McAfee*'   # also 'WebAdvisor by McAfee'
}

# The same for a package that needs a command-line tool: the package's name,
# then the command, and where its installer puts it under LOCALAPPDATA.
$script:PackageTargetCommands = @{
    'GoDaddy DNS MCP server' = @{ Command = 'gddy'; LocalPath = 'Programs\gddy\gddy.exe' }
}

function Test-PackageTargetPresent {
    # $false only for a package above whose program or command is not on this PC.
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Name)
    if ($script:PackageTargetCommands.ContainsKey($Name)) {
        $target = $script:PackageTargetCommands[$Name]
        return [bool](Get-Command $target.Command -CommandType Application -ErrorAction SilentlyContinue) -or
            ($env:LOCALAPPDATA -and (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA $target.LocalPath)))
    }
    if (-not $script:PackageTargetPrograms.ContainsKey($Name)) { return $true }
    # An uninstall entry that cannot be read must not stop the list.
    [bool](Get-Program $script:PackageTargetPrograms[$Name] -ErrorAction SilentlyContinue)
}
