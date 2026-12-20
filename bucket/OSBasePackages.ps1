#requires -Version 7.0
# Stops outright under Windows PowerShell. Without it the module import fails,
# the script runs on, and scoop records the bundle as installed (#504).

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

# Refs:
#   #29  ffmpeg via scoop main rather than winget Gyan.FFmpeg (nested-installer drift)
#   #43  ripgrep via scoop main (v14+) so `rg --generate complete-powershell` works
#   #44  procexp / sysinternals via scoop extras (winget hash drift)
#   #73  rg native completion + gcloud PSCompletions fallback

$Packages = [Package[]]@(
    [Package]@{
        Name        = 'Windows Terminal'
        Installer   = 'winget'
        Id          = 'Microsoft.WindowsTerminal'
        CliCommands = @('wt')
        Completion  = 'auto'
        Notes       = 'Phase 2: converted from pscompletions to a native in-tree completer (#232). wt has no upstream PowerShell completion command; documented CLI surface is small and stable (https://learn.microsoft.com/en-us/windows/terminal/command-line-arguments).'
        ExpectedCompletions = @{ wt = @('new-tab','split-pane','focus-tab','move-focus','swap-pane','--window','-w','--maximized','-M','--fullscreen','-F','--focus','-f') }
        # #412: restore windows/tabs after a reboot, Claude Tabs theme, Git Bash profile,
        # and per-repo tab colors + Claude session resume for PowerShell and Git Bash.
        # #431: test for the FILE, not for $PSScriptRoot. $PSScriptRoot is empty when
        # Update-Package/Install-Package harvest this entry, and under `scoop install`
        # it is the app dir -- which holds only this .ps1 (the manifest's sole url),
        # never the os\ sibling. Either way the import's module-relative default
        # resolves the same file from scoop's bucket checkout.
        ConfigScript        = {
            $localConfig = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'os\MarkMichaelisWindowsTerminalSettings.jsonc' }
            if ($localConfig -and (Test-Path -LiteralPath $localConfig -PathType Leaf)) {
                Import-WindowsTerminalSettings -ConfigPath $localConfig
            } else {
                Import-WindowsTerminalSettings
            }
        }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName wt -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        'new-tab','split-pane','focus-tab','move-focus','swap-pane',
        '--window','-w','--maximized','-M','--fullscreen','-F','--focus','-f',
        '--help','-h','--version','-v'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    # PowerShell 7, its preview and the Windows PowerShell 5.1 modules, shown
    # as one group (os\PowerShell.ps1, #563).
    [Package]@{ Name = 'PowerShell'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShell' }
    [Package]@{
        Name        = '7-Zip'
        Installer   = 'winget'
        Id          = '7Zip.7Zip'
        # Scoop installs its own main/7zip whenever a manifest needs 7z
        # extraction (main/git's PortableGit, for one), and its 7z shim then
        # shadows this package. Name it as the predecessor so the bundle
        # removes it, and point scoop at this 7z so it is not reinstalled (#518).
        PreviousInstaller = 'scoop'
        PreviousId        = 'main/7zip'
        # Sets use_external_7zip only when a non-scoop 7z answers on PATH. A
        # ConfigScript may call only exported functions: scoop runs this
        # bundle outside the module (#524).
        ConfigScript      = { $null = Set-ScoopExternal7Zip }
        CliCommands = @('7z')
        Completion  = 'auto'
        Notes       = '7z has no `7z completion powershell` subcommand; the PSCompletions catalog entry is third-party. Phase 2 of the native-completion migration replaces it with a hand-curated NativeCommandScript covering 7z''s small/stable CLI surface (commands a/b/d/e/h/i/l/rn/t/u/x and the common switches). See #233.'
        ExpectedCompletions = @{ '7z' = @('a','x','l','t','-y') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName 7z -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        'a','b','d','e','h','i','l','rn','t','u','x',
        '-y','-r','-p','-o','-mx','-mx0','-mx1','-mx2','-mx3','-mx4','-mx5','-mx6','-mx7','-mx8','-mx9',
        '-t7z','-tzip','-tgzip','-tbzip2','-ttar','-txz','-twim','-tiso',
        '-aoa','-aos','-aou','-aot','-bd','-bb','-bso','-bse','-bsp',
        '-sdel','-sfx','-si','-so','-spd','-spe','-spf','-ssc','-ssw',
        '-stl','-stx','-slp','-snh','-snl','-snr','-stm','-w','-x','-i'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{
        Name              = 'TotalCommander'
        Installer         = 'winget'
        Id                = 'Ghisler.TotalCommander'
        # Was MarkMichaelis/TotalCommander, a scoop manifest whose only job was
        # `choco install TotalCommander` (#624).
        Notes             = 'winget per README rule 1 (#624): Ghisler publishes it with a machine-scope installer. Total Commander is a GUI app with no CLI, so the cross-engine gate (which works from CLI paths) cannot see the old choco copy, and PreviousInstaller would never fire. The choco package only ran the vendor''s installer, so winget finds the existing install and updates it in place; Chocolatey''s own record of it is left behind. Drop it with `choco uninstall TotalCommander -n --skip-autouninstaller` (#624). A machine that had the old wrapper also keeps a scoop record of it: `scoop uninstall -g TotalCommander`.'
    }
    # Git and VS Code are declared once, in SharedPackages.ps1: Developer
    # Base's Git Tools and Developer Base show the same packages (#563).
    & "$PSScriptRoot\SharedPackages.ps1" -Name 'Git'
    [Package]@{ Name = 'Everything';                    Installer = 'winget'; Id = 'voidtools.Everything'
                Companions = @('Everything CLI') }
    [Package]@{
        Name        = 'Everything CLI'
        Installer   = 'winget'
        Id          = 'voidtools.Everything.Cli'
        CliCommands = @('es')
        Completion  = 'auto'
        Notes       = 'es.exe has no PowerShell completion subcommand and no PSCompletions catalog entry; ship hand-curated top-level flags so Tab returns the common search-control switches.'
        ExpectedCompletions = @{ es = @('-s','-r','-n','-sort','-help') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName es -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '-s','-r','-i','-w','-p','-c','-n','-sort','-name','-path','-size','-date-modified',
        '-date-created','-attributes','-r-name','-r-path','-help','-export-csv','-export-txt',
        '-folder','-file','-instance','-set-run-count','-inc-run-count'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{ Name = 'Google Chrome';                 Installer = 'winget'; Id = 'Google.Chrome' }
    [Package]@{ Name = 'Brave';                         Installer = 'winget'; Id = 'Brave.Brave' }
    [Package]@{ Name = 'WinDirStat';                    Installer = 'winget'; Id = 'WinDirStat.WinDirStat' }
    [Package]@{ Name = 'UniversalSilentSwitchFinder';   Installer = 'winget'; Id = 'WindowsPostInstallWizard.UniversalSilentSwitchFinder' }
    [Package]@{ Name = 'Tailscale';                     Installer = 'winget'; Id = 'Tailscale.Tailscale' }
    [Package]@{
        Name        = 'Parsec'
        Installer   = 'custom'
        Notes       = 'winget Parsec.Parsec pins a SHA256 against the rolling builds.parsec.app installer URL; once Parsec ships a newer build the hash mismatches and an elevated (machine-scope) winget install cannot override it ("Installer hash does not match; this cannot be overridden when running as admin", #388). Download the current parsec-windows.exe and run the documented silent switches instead.'
        UpdateMode  = 'Reinstall'  # re-run the idempotent download-latest installer; VerifyScript gates it.
        CustomInstallScript = {
            $exe = Join-Path $env:ProgramFiles 'Parsec\parsecd.exe'
            if (Test-Path $exe) { return }
            $tmp = Join-Path $env:TEMP 'parsec-windows.exe'
            Invoke-WebRequest -Uri 'https://builds.parsec.app/package/parsec-windows.exe' -OutFile $tmp
            try {
                $proc = Start-Process -FilePath $tmp -ArgumentList '/silent', '/norun', '/nocleanuser', '/allusers' -Wait -PassThru
                if ($proc.ExitCode -ne 0) { throw "Parsec installer exited with code $($proc.ExitCode)." }
            } finally {
                Remove-Item $tmp -ErrorAction Ignore
            }
        }
        VerifyScript = { Test-Path (Join-Path $env:ProgramFiles 'Parsec\parsecd.exe') }
    }
    [Package]@{
        Name        = 'bat'
        Installer   = 'winget'
        Id          = 'sharkdp.bat'
        CliCommands = @('bat')
        Completion  = 'auto'
        Notes       = 'bat ships zsh/bash/fish completion only; no PowerShell command and no PSCompletions entry. Hand-curated top-level flag list.'
        ExpectedCompletions = @{ bat = @('--help','--list-languages','--style') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName bat -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--list-languages','--list-themes','--language','--theme',
        '--style','--paging','--color','--decorations','--wrap','--tabs','--line-range',
        '--show-all','--plain','--number','--cache-build','--diff','--diff-context'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{
        Name        = 'fzf'
        Installer   = 'winget'
        Id          = 'junegunn.fzf'
        CliCommands = @('fzf')
        Completion  = 'auto'
        Notes       = 'fzf ships shell-key-binding completion for bash/zsh/fish (and a PowerShell PSFzf module) but no native `fzf completion powershell` and no PSCompletions entry. Hand-curated top-level flag list.'
        ExpectedCompletions = @{ fzf = @('--help','--height','--reverse') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName fzf -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','--height','--reverse','--multi','--query','--filter',
        '--preview','--preview-window','--bind','--header','--prompt','--ansi',
        '--no-sort','--exact','--cycle','--layout','--border','--color','--print0',
        '--read0','--info','--scroll-off','--tabstop','--no-mouse'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{
        Name        = 'Google Cloud SDK'
        Installer   = 'winget'
        Id          = 'Google.CloudSDK'
        CliCommands = @('gcloud')
        Completion  = 'auto'
        Notes       = '`gcloud` has no PowerShell completion command and is not in PSCompletions catalog; ship a hand-curated top-level command-group completer (#73).'
        ExpectedCompletions = @{ gcloud = @('auth','config','version') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName gcloud -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    `$cmds = @(
        'auth','components','config','compute','container','dataflow','dataproc',
        'deployment-manager','dns','functions','iam','init','kms','logging','ml',
        'organizations','projects','pubsub','run','services','source','spanner',
        'sql','storage','topic','version','help'
    )
    `$cmds | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }

    # Editor included in the OS baseline so a freshly imaged box has a text
    # editor before Developer Base runs.
    & "$PSScriptRoot\SharedPackages.ps1" -Name 'Visual Studio Code'

    # scoop replacements for winget entries with upstream drift
    [Package]@{
        Name        = 'ffmpeg'
        Installer   = 'scoop'
        Id          = 'main/ffmpeg'
        CliCommands = @('ffmpeg')
        Completion  = 'auto'
        Notes       = 'Stays on scoop: winget Gyan.FFmpeg carries the same version (9.0.2) but its manifest is InstallerType zip with a nested RelativeFilePath of ffmpeg-<version>-full_build\bin\ffmpeg.exe, and that path drifts every release as Gyan rebuilds the zip -- the exact failure #29 recorded before this entry was moved to scoop. scoop main/ffmpeg also shims ffplay and ffprobe, which winget''s portable aliases would not reproduce here. Re-confirmed against the live 9.0.2 manifest in #465. ffmpeg has no PowerShell completion command and is not in PSCompletions catalog (#73). Surface area is too large to enumerate dynamically (encoders/decoders/filters in the thousands), so v1 ships a hand-curated list of the most-used flags. Future enhancement: parse `ffmpeg -encoders` / `-formats` for value completion.'
        ExpectedCompletions = @{ ffmpeg = @('-i','-c:v','-c:a','-y','-vf') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName ffmpeg -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '-i','-c:v','-c:a','-b:v','-b:a','-r','-s','-vf','-af','-y','-n',
        '-ss','-t','-to','-f','-vn','-an','-codec:v','-codec:a','-preset',
        '-crf','-pix_fmt','-loglevel'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{
        Name        = 'ripgrep'
        Installer   = 'winget'
        Id          = 'BurntSushi.ripgrep.MSVC'
        CliCommands = @('rg')
        Completion  = 'native'
        NativeCompletionKind = 'native'
        NativeCommandScript = { rg --generate complete-powershell }
        Notes       = 'winget per the README engine preference (winget first for CLIs). This entry used to be scoop main/ripgrep on the grounds that "scoop gives v14+, required for --generate complete-powershell" (#73) -- winget''s ripgrep was then too old. That exception has expired: winget BurntSushi.ripgrep.MSVC is at 15.2.0, the same version main/ripgrep ships, from the identical artifact (ripgrep-15.2.0-x86_64-pc-windows-msvc.zip), InstallerType zip / NestedInstallerType portable with PortableCommandAlias rg, and --scope machine resolves. Completion is unaffected: `rg --generate complete-powershell` is a property of the binary, not the engine. This was the entry rclone was wrongly modelled on (#462/#463); audited in #465.'
        ExpectedCompletions = @{ rg = @('--help','--version','--color') }
    }
    [Package]@{
        Name        = 'rclone'
        Installer   = 'winget'
        Id          = 'Rclone.Rclone'
        CliCommands = @('rclone')
        Completion  = 'native'
        NativeCompletionKind = 'native'
        NativeCommandScript = { rclone completion powershell }
        Notes       = 'Cloud-storage CLI: sync/copy/mount/serve against ~70 providers. winget per the README engine preference (winget first for CLIs; scoop only when this bucket owns the package or winget lacks it). Rclone.Rclone is a portable zip of the same official GitHub release scoop consumes, shimmed into the WinGet Links directory. Unlike ripgrep (#73) there is no version reason to prefer scoop. Cobra-generated PowerShell completer via `rclone completion powershell`; completion is a property of the binary, not the engine (#459, #462).'
        ExpectedCompletions = @{ rclone = @('config','copy','sync','mount','check') }
        # Signs rclone in to the owner's cloud drives (#665). Personal, so the
        # picker shows it only for the owner (see its manifest).
        Companions  = @('rclone remotes')
    }
    # A per-user scoop app: the sign-ins and the agent note live in the
    # owner's profile. Does nothing without $env:Data, so another person's PC
    # is untouched. Sign-ins need a direct run in pwsh: Install-Package
    # captures the output, so the script skips them and says how.
    [Package]@{ Name = 'rclone remotes'; Installer = 'scoop'; Id = 'MarkMichaelis/RcloneRemotes'; Scope = 'user' }
    [Package]@{
        Name        = 'Sysinternals Suite'
        Installer   = 'scoop'
        Id          = 'extras/sysinternals'
        # Curated subset of the 70+ shims extras/sysinternals creates. We
        # only enumerate the tools most commonly used interactively so
        # tab-completion is registered for them. The full set is still on
        # PATH via scoop's shims; users who want completion for additional
        # tools can extend this list.
        CliCommands = @('handle','procexp','autoruns','autorunsc','accesschk','psexec','pslist','sigcheck','procdump','tcpview')
        Completion  = 'native'
        # Sysinternals tools share a small, stable set of universal flags
        # (Win32 conventions: both slash- and dash-prefixed). No upstream
        # PowerShell completer ships for any of them; PSCompletions has
        # no entries either. Emit a per-CLI Register-ArgumentCompleter
        # from this single shared script (Resolve-PackageCompletionSource
        # passes $Cli so the same script generates each tool's block).
        NativeCommandScript = {
            param($Cli)
@"
Register-ArgumentCompleter -Native -CommandName $Cli -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @('/?','-?','/accepteula','-accepteula','/nobanner','-nobanner','/h','-h') |
        Where-Object { `$_ -like "`$wordToComplete*" } |
        ForEach-Object {
            [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
        }
}
"@
        }
        ExpectedCompletions = @{
            handle     = @('/?','/accepteula','/nobanner')
            procexp    = @('/?','/accepteula','/nobanner')
            autoruns   = @('/?','/accepteula','/nobanner')
            autorunsc  = @('/?','/accepteula','/nobanner')
            accesschk  = @('/?','/accepteula','/nobanner')
            psexec     = @('/?','/accepteula','/nobanner')
            pslist     = @('/?','/accepteula','/nobanner')
            sigcheck   = @('/?','/accepteula','/nobanner')
            procdump   = @('/?','/accepteula','/nobanner')
            tcpview    = @('/?','/accepteula','/nobanner')
        }
        Notes       = 'Stays on scoop: winget Microsoft.Sysinternals.Suite carries the same build (2026-09-10 == 20260910) and resolves at --scope machine, but Microsoft re-uploads SysinternalsSuite.zip in place, so winget''s pinned SHA256 goes stale between manifest updates and an elevated install hard-fails with "Installer hash does not match; this cannot be overridden when running as admin" (#44). winget also ships only per-tool portable aliases, not the whole suite. Re-confirmed in #465. extras/sysinternals declares every tool in its manifest "bin" list, so scoop creates a shim per tool (procexp, autoruns, accesschk, ...) automatically. No PATH update required. CliCommands enumerates the curated subset that gets tab-completion via a shared per-CLI flag completer (universal Sysinternals flags: /?, /accepteula, /nobanner). See #44.'
    }
    # Make Install-Package in every new shell this bucket's command (#559,
    # owner's N9). install.ps1 adds the MarkMichaelis bucket itself, so
    # AddMarkMichaelisScoopBucket is not offered here (#628).
    [Package]@{ Name = 'RegisterBucketModule';        Installer = 'scoop'; Id = 'MarkMichaelis/RegisterBucketModule' }
    # Removes the McAfee trial OEM images ship with (#563).
    [Package]@{ Name = 'McAfeeUninstall'; Installer = 'scoop'; Id = 'MarkMichaelis/McAfeeUninstall' }
    # Windows ships sudo off; this bucket's notes say 'sudo scoop install' (#590).
    [Package]@{ Name = 'EnableSudo'; Installer = 'scoop'; Id = 'MarkMichaelis/EnableSudo' }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'OSBasePackages'
