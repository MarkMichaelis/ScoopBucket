#requires -Version 7.0
# See OSBasePackages.ps1: stops scoop recording a failed install (#504).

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
#   #5/#6/#7/#10/#12  scoop extras for apps with no machine-scope winget installer
#   #465             engine-preference audit: per-entry engine rationale now lives
#                    in each Package's Notes; notion/exiftool await an owner ruling
#   #8/#46            Pushbullet: no maintained installer; CISkip
#   #9/#11/#394       Snagit / Todoist / Kindle via Microsoft Store (winget --source msstore)
#   #13/#46           DbxCli delisted from choco; install via local bucket manifest
#   #27               foxitreader choco package times out; use winget
#   #73               bw / gcloud have no PSCompletions catalog entry — ship our own native completer

$Packages = [Package[]]@(
    [Package]@{
        Name        = 'exiftool'
        Installer   = 'winget'
        Id          = 'OliverBetz.ExifTool'
        CliCommands = @('exiftool')
        Completion  = 'auto'
        Notes       = 'winget per the README engine preference: choco is rule 3 (last resort) and nothing forces it here, so the owner ruled this moves (#465). OliverBetz.ExifTool is the same software at the same version as choco''s exiftool 13.59.0 -- 13.59, machine-scope inno installer, resolves at --scope machine. Worth knowing: the two are different repackagers of Phil Harvey''s ExifTool (choco''s is mkevenaar''s automatic package wrapping the exiftool.org distribution, winget''s is Oliver Betz''s installer, which exiftool.org itself links); neither is upstream, since Phil Harvey ships only a zip. The engine change also moves the `exiftool` command from Chocolatey''s shim directory to the PATH entry the Inno installer adds, so an existing choco install must be removed first (`choco uninstall exiftool -y`) or two copies compete -- see #464. exiftool has no completion subcommand and no PSCompletions entry. Hand-curated common-options list (full surface is ~500 tag names).'
        ExpectedCompletions = @{ exiftool = @('-help','-overwrite_original','-r') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName exiftool -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '-help','-ver','-r','-q','-quiet','-overwrite_original','-overwrite_original_in_place',
        '-preserve','-P','-ext','-ee','-G','-a','-s','-S','-T','-csv','-json','-xml','-html',
        '-args','-charset','-d','-list','-listw','-listf','-listg','-listr','-listx',
        '-Filename','-Directory','-FileModifyDate','-Comment','-Keywords','-Subject','-Title'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{ Name = 'GeoSetter';        Installer = 'scoop';  Id = 'MarkMichaelis/GeoSetter'
                Notes = 'Neither winget nor Scoop''s public buckets carry GeoSetter, so this bucket ships its own manifest (bucket/client/GeoSetter.json) that runs the vendor''s Inno Setup installer silently -- no Chocolatey needed (#624). Moved from choco. GeoSetter is a GUI app with no CLI, so the cross-engine gate (which works from CLI paths) cannot see the old choco copy, and PreviousInstaller would never fire. The choco package only ran the vendor''s installer, so its Inno Setup installer finds the existing install and updates it in place; Chocolatey''s own record of it is left behind. Drop it with `choco uninstall geosetter -n --skip-autouninstaller` (#624). GeoSetter is still maintained (3.5.3), correcting #465''s "abandoned at 3.4.16".' }

    [Package]@{
        Name        = 'DbxCli'
        Installer   = 'scoop'
        Id          = 'MarkMichaelis/DbxCli'
        CliCommands = @('dbxcli')
        Completion  = 'auto'
        Notes       = 'dbxcli delisted from chocolatey (#13). Installed via this bucket''s DbxCli.json which pulls upstream GitHub release. dbxcli is a cobra-based tool but ships no completion subcommand; hand-curate the top-level command list.'
        ExpectedCompletions = @{ dbxcli = @('get','put','ls') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName dbxcli -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        'account','du','get','ls','mkdir','mv','put','restore','revs','rm','search','share',
        'team','version','help','--help','-h'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }

    [Package]@{ Name = 'AIAgents bundle';  Installer = 'scoop';  Id = 'MarkMichaelis/AIAgents'
                Notes = 'Pulls every AI agent + Claude Desktop and configures MCP servers; see AIAgents.ps1.' }

    # Owner's outline (#563): Handy and eSpeak NG are installed only when asked for.
    [Package]@{ Name = 'Handy';            Installer = 'winget'; Id = 'cjpais.Handy'; Scope = 'user'; Default = $false
                WingetExtraArgs = @('--skip-dependencies')
                Notes = 'Free open-source local speech-to-text (https://handy.computer). Runs Whisper/Parakeet locally; no cloud. User-scope only. Declares a KhronosGroup.VulkanRT dependency winget cannot resolve on most machines (already present via GPU drivers), so we skip dependency processing.' }

    [Package]@{
        Name        = 'eSpeak NG'
        Installer   = 'scoop'
        Id          = 'main/espeak-ng'
        Default     = $false
        CliCommands = @('espeak-ng')
        Completion  = 'auto'
        Notes       = 'Stays on scoop: winget eSpeak-NG.eSpeak-NG carries the same version (1.52.0) and the same espeak-ng.msi, but `winget show --id eSpeak-NG.eSpeak-NG --exact --scope machine` returns "No applicable installer found" -- there is no machine-scope installer, and the manifest also declares a Microsoft.VCRedist.2015+.x64 dependency. README rule 2 applies (winget lacks a usable package). #6 still holds; re-confirmed in #465. espeak-ng has no completion subcommand and no PSCompletions entry. Hand-curated flag list.'
        ExpectedCompletions = @{ 'espeak-ng' = @('--help','-v','-s') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName espeak-ng -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--version','-v','-s','-p','-a','-g','-k','-l','-f','-w','-x','-X','-q','-m',
        '-b','--stdin','--stdout','--pho','--phonout','--punct','--split','--path','--ipa',
        '--voices','--compile','--compile-debug'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{ Name = 'Notion';           Installer = 'winget'; Id = 'Notion.Notion'
                Notes = 'winget per the README engine preference; the owner ruled this moves and accepted the MSIX packaging shape (#465). Notion.Notion is 7.36.1, the same version extras/notion ships. NOTE THE PACKAGING DIFFERENCE from the scoop install it replaces: winget''s default installer for this id is nullsoft (per-user), and it is only at --scope machine that it resolves to an MSIX (Notion-7.36.1.msix) -- so this entry depends on machine scope selecting the MSIX, and must not be given Scope = ''user''. MSIX at machine context is provisioning: it needs runFullTrust on an interactive desktop with sideloading enabled, which is the shape that failed for Claude Desktop on headless runners in #85 (-1978334957). #7 recorded the original reason for scoop (no machine-scope installer existed then); that is no longer true. Migrating an existing scoop install needs `scoop uninstall notion` first -- see #464.' }
    [Package]@{ Name = 'Spotify';          Installer = 'scoop';  Id = 'extras/spotify'
                Notes = 'Stays on scoop: winget Spotify.Spotify carries the same version (1.3.3.264.gdaf3b824) but `winget show --id Spotify.Spotify --exact --scope machine` returns "No applicable installer found" -- Spotify ships a per-user installer only. README rule 2 applies. #10 still holds; re-confirmed in #465.' }
    [Package]@{ Name = 'Zoom';             Installer = 'scoop';  Id = 'extras/zoom'
                Notes = 'Stays on scoop: winget Zoom.Zoom.EXE carries the same version (7.2.1 (48556)) but `winget show --id Zoom.Zoom.EXE --exact --scope machine` returns "No applicable installer found". (Zoom''s machine-wide MSI is a separate admin-only download, not this winget id.) README rule 2 applies. #12 still holds; re-confirmed in #465.' }

    [Package]@{ Name = 'Bitwarden';        Installer = 'winget'; Id = 'Bitwarden.Bitwarden'
                Companions = @('Bitwarden CLI')
                WingetExtraArgs = @('--installer-type', 'nullsoft')
                Notes = 'Since 2026.11 the winget manifest also lists an appx, and winget prefers it. A machine-wide appx install fails on some systems (-1978334957, seen on a GitHub runner), and it would put a second copy beside the machine-wide nullsoft install that existing PCs have. So ask for the nullsoft installer, which every earlier version used (#578).' }
    [Package]@{
        Name        = 'Bitwarden CLI'
        Installer   = 'winget'
        Id          = 'Bitwarden.CLI'
        CliCommands = @('bw')
        Completion  = 'auto'
        DependsOn   = @('Bitwarden')
        Notes       = '`bw completion` only supports zsh and PSCompletions has no `bw` entry; ship a hand-curated top-level subcommand completer (#73).'
        ExpectedCompletions = @{ bw = @('login','logout','sync','list','unlock','status') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName bw -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    `$cmds = @(
        'completion','config','create','delete','device-approval','edit','encode',
        'export','generate','get','help','import','list','lock','login','logout',
        'restore','send','serve','share','status','sync','unlock','update'
    )
    `$cmds | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    [Package]@{ Name = 'calibre';          Installer = 'winget'; Id = 'calibre.calibre' }
    [Package]@{
        Name        = 'SoX'
        Installer   = 'winget'
        Id          = 'ChrisBagwell.SoX'
        CliCommands = @('sox')
        Completion  = 'auto'
        Notes       = 'sox has no completion subcommand and no PSCompletions entry. Hand-curated common-options list (effect names enumerated via `sox --help-effect` are out of scope).'
        ExpectedCompletions = @{ sox = @('--help','--version','-r') }
        NativeCommandScript = {
            @"
Register-ArgumentCompleter -Native -CommandName sox -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @(
        '--help','--help-effect','--help-format','--version','-r','-c','-b','-e','-t','-V','-S',
        '-n','-d','-D','-q','-G','-R','--norm','--combine','--effects-file','--multi-threaded',
        '--no-clobber','--show-progress','--type','--channels','--bits','--rate','--encoding'
    ) | Where-Object { `$_ -like "`$wordToComplete*" } | ForEach-Object {
        [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
    }
}
"@
        }
    }
    # Personal (see its manifest). Off: each PC needs its own token, made in
    # Bitwarden first, and the install waits for it (#764).
    [Package]@{ Name = 'Bitwarden machine key'; Installer = 'scoop'; Id = 'MarkMichaelis/BitwardenMachineKey'; Default = $false }
    [Package]@{ Name = 'Dropbox';          Installer = 'winget'; Id = 'Dropbox.Dropbox'; Companions = @('DbxCli', 'DbxProvider', 'Dbx drive') }
    [Package]@{
        Name        = 'DbxProvider'
        Installer   = 'custom'
        Notes       = 'PowerShell module mounting Dropbox as the Dbx: drive (github.com/MarkMichaelis/DbxProvider). Not on winget, scoop or the PowerShell Gallery: installed from its GitHub release zip into the CurrentUser module path. The Dbx: profile function is the owner''s own set-up, so it is the personal item Dbx drive (#760); anyone else runs `Connect-Dropbox` (#509). Per-user: the module path belongs to the account running the install, so under SYSTEM the install skips with a warning.'
        UpdateMode  = 'Reinstall'  # rerun the install; it downloads only when a newer release exists.
        CustomInstallScript = { Install-DbxProviderModule }
        # Under SYSTEM the install deliberately skips (per-user module), so
        # report present rather than failing the package.
        VerifyScript        = { [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or [bool](Get-Module -ListAvailable -Name DbxProvider) }
    }
    # Personal (see its manifest): the picker offers it only on the owner's PCs.
    # Dropbox's companion, not DbxProvider's: a scoop app needs admin, and the
    # module alone must not. DependsOn puts the module in the admin batch, first.
    [Package]@{ Name = 'Dbx drive';        Installer = 'scoop';  Id = 'MarkMichaelis/DbxDrive'; DependsOn = @('DbxProvider') }
    [Package]@{
        Name        = 'PSModules'
        Installer   = 'custom'
        Notes       = 'The owner''s PowerShell modules published to private GitHub Packages NuGet feeds (e.g. the Multiplex modules Delta, GoogleFlights, Pushover, TripIt on the IntelliTect-dev feed); the list is module/MarkMichaelis.ScoopBucket/FeedPSModules.json. Installed side by side into %LOCALAPPDATA%\PowerShell\Modules, NOT the OneDrive-synced Documents module path, and the newest two versions are kept. Reading a feed needs a token with read:packages: the GitHub CLI sign-in (`gh auth refresh -s read:packages` once per machine), else GITHUB_TOKEN / GH_TOKEN; never prompts. With no token, or no access to the feeds, and nothing installed yet, it only warns, so this public bundle does not fail on machines without access. ConfigScript puts that folder first on PSModulePath through a profile block, and registers a daily task (not elevated) that updates the modules (#683); disable the task to stop it. Per-user: under SYSTEM both hooks skip with a warning (#676).'
        UpdateMode  = 'Reinstall'  # rerun the install; it saves only versions it does not have.
        CustomInstallScript = { Install-FeedPSModule }
        # Under SYSTEM the install deliberately skips (per-user modules), so
        # report present rather than failing the package.
        VerifyScript        = { [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem -or (Test-FeedPSModulePackage) }
        ConfigScript        = { Set-FeedPSModuleProfile; Register-FeedPSModuleUpdateTask }
    }
    [Package]@{ Name = 'PowerToys';        Installer = 'winget'; Id = 'Microsoft.PowerToys'
                Notes = 'Microsoft PowerToys suite; installed for the maintained Mouse Without Borders module (mouse/keyboard/clipboard sharing across machines), which replaces the unmaintained standalone Microsoft.MouseWithoutBorders 2.2.1 build.'
                # #431: test for the FILE, not for $PSScriptRoot. $PSScriptRoot is empty when
                # Update-Package/Install-Package harvest this entry, and under `scoop install`
                # it is the app dir -- which holds only this .ps1 (the manifest's sole url),
                # never the os\ sibling. Either way the import's module-relative default
                # resolves the same snapshot from scoop's bucket checkout.
                ConfigScript = {
                    $localSnapshot = if ($PSScriptRoot) { Join-Path $PSScriptRoot 'os\MarkMichaelisPowerToysSettings.jsonc' }
                    if ($localSnapshot -and (Test-Path -LiteralPath $localSnapshot -PathType Leaf)) {
                        Import-PowerToysSettings -NoRestart -SnapshotPath $localSnapshot
                    } else {
                        Import-PowerToysSettings -NoRestart
                    }
                    # Then share Keyboard Manager through Dropbox (#604). The
                    # import above skips linked folders; this starts PowerToys.
                    Connect-PowerToysSharedSettings
                } }
    [Package]@{ Name = 'Foxit PDF Reader'; Installer = 'winget'; Id = 'Foxit.FoxitReader'
                Notes = 'choco foxitreader times out downloading upstream installer (#27). winget is preferred per README.' }
    [Package]@{
        Name        = 'Pushbullet'
        Installer   = 'winget'
        Id          = 'Pushbullet.Pushbullet'
        CISkip      = 'No machine-scope installer and no maintained alternative (#8/#46).'
    }
    [Package]@{ Name = 'Signal';           Installer = 'winget'; Id = 'OpenWhisperSystems.Signal'; Scope = 'user'
                Notes = 'User-scope only: current releases ship a per-user NSIS installer with no machine-applicable variant. Without Scope=user the default global maps to --scope machine, and winget walks backwards through manifest versions until it finds one that is machine-applicable -- silently landing on 6.1.0 (released 2022-12-15) and running it with /S /ALLUSERS, so Signal installed years-stale while 8.28.0 was current (#433). The historical installer ACCESS_VIOLATION crashes (#22/#65/#66/#75, all closed) likely traced to that 2022 build rather than to Signal itself; Install-WingetPackage still retries up to 3x. Deliberately NOT CISkip-ed: same nullsoft installer type as Handy, which is also not CISkip-ed, so CI already attempts a user-scope nullsoft install this way -- though no recent validate-installs run has completed green, so neither is confirmed succeeding there. Pushbullet is CISkip-ed for a user-scope installer (#8) but is a different case -- a defunct client with no alternative on any source. If Signal turns out to install unreliably under the elevated CI runner, CISkip it then rather than pre-emptively, so the first validate-installs run actually exercises this fix.' }

    [Package]@{ Name = 'Amazon Kindle';    Installer = 'winget'; Id = '9P8JQ0JJSTLL'; Source = 'msstore'
                HoldUpgrade = 'DRM-coupled to Epubor (bucket/client/Epubor.json): a newer Kindle build routinely breaks Epubor until it ships support. Confirm Epubor lists the target Kindle version as supported, then clear HoldUpgrade for that upgrade. Only stops THIS tool -- Store auto-update can still move it (#394).'
                Notes = 'Legacy Kindle for PC (Amazon.Kindle, winget default source) was discontinued 2026-06-30; the Store app is the only supported distribution (#394). Version is upstream-coupled to Epubor (bucket/client/Epubor.json) and cannot be pinned: msstore exposes a single "Unknown" version, winget pin does not stop Store auto-update, and Store update suppression is machine-wide only. Expect occasional DRM breakage until Epubor catches up to a new Kindle build.' }
    [Package]@{
        Name        = 'Send to Kindle'
        Installer   = 'custom'
        Notes       = 'Sends documents to a Kindle library from Explorer, print, or drag-and-drop (#658). Not from winget: its package has a fixed address that Amazon closed (403 for everyone); the button on amazon.com/sendtokindle/pc gets a new link for each download, and the link soon expires (#732). The installer is machine-wide only and needs admin, so the package is also in $AdminCustomPackages (PackageElevation.ps1). The installer brings its own VC++ runtime (vc_redist.x86.exe). The version is known only after the download, so each update downloads about 30 MB. Not DRM-coupled to Epubor, so no HoldUpgrade (unlike Amazon Kindle above).'
        UpdateMode  = 'Reinstall'  # re-run the idempotent download-latest installer; VerifyScript gates it.
        CustomInstallScript = {
            # What the page's button does: ask for a link, then download it.
            # The page is opened first for its cookies.
            $null = Invoke-WebRequest -Uri 'https://www.amazon.com/sendtokindle/pc' -SessionVariable amazon -ErrorAction Stop
            $link = (Invoke-RestMethod -Uri 'https://www.amazon.com/sendtokindle/download/pc' -WebSession $amazon -ErrorAction Stop).downloadUrl
            if (-not $link) { throw 'Send to Kindle: Amazon gave no download link. Its page may have changed: https://www.amazon.com/sendtokindle/pc' }

            $tmp = Join-Path $env:TEMP "SendToKindle-$([guid]::NewGuid()).exe"
            try {
                Invoke-WebRequest -Uri $link -OutFile $tmp -ErrorAction Stop
                $signature = Get-AuthenticodeSignature -LiteralPath $tmp
                if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notlike 'CN=Amazon.com Services LLC, *') {
                    throw "Send to Kindle: the downloaded file is not signed by Amazon (signature: $($signature.Status)), so it was not run."
                }

                $newest = "$((Get-Item -LiteralPath $tmp).VersionInfo.FileVersion)".Trim()
                $key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\SendToKindle'
                $installed = (Get-ItemProperty -Path $key -ErrorAction Ignore).DisplayVersion
                if ($installed -and $installed -eq $newest) {
                    Write-Host "  Send to Kindle $installed is the newest version."
                    return
                }
                # The silent installer replaces the files of a running copy.
                if (Get-Process -Name 'SendToKindle' -ErrorAction Ignore) {
                    throw 'Send to Kindle is running, so it was not updated. Close it and run this again.'
                }
                $proc = Start-Process -FilePath $tmp -ArgumentList '/S' -Wait -PassThru -ErrorAction Stop
                # Not the exit code: a good install can give 1223, the code for "cancelled".
                if ((Get-ItemProperty -Path $key -ErrorAction Ignore).DisplayVersion -ne $newest) {
                    throw "Send to Kindle $newest was not installed. Its installer exited with code $($proc.ExitCode)."
                }
            } finally {
                Remove-Item -LiteralPath $tmp -ErrorAction Ignore
            }
        }
        CustomUninstallScript = {
            $key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\SendToKindle'
            $entry = Get-ItemProperty -Path $key -ErrorAction Ignore
            if (-not $entry) { return }
            $null = Start-Process -FilePath $entry.UninstallString.Trim('"') -ArgumentList '/S' -Wait -PassThru -ErrorAction Stop
            # The uninstaller continues from a copy of itself, which -Wait can miss.
            for ($i = 0; $i -lt 60 -and (Get-ItemProperty -Path $key -ErrorAction Ignore); $i++) { Start-Sleep -Seconds 1 }
            if (Get-ItemProperty -Path $key -ErrorAction Ignore) { throw 'Send to Kindle is still installed after its uninstaller ran.' }
        }
        VerifyScript = {
            [bool](Get-ItemProperty -Path 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\SendToKindle' -ErrorAction Ignore)
        }
    }
    [Package]@{ Name = 'VPN Unlimited';    Installer = 'winget'; Id = '9NRQBLR605RG'; Source = 'msstore' }
    [Package]@{ Name = 'Grammarly';        Installer = 'winget'; Id = 'XPDDXX9QW8N9D7'; Source = 'msstore' }
    [Package]@{ Name = 'WhatsApp';         Installer = 'winget'; Id = '9NKSQGP7F2NH'; Source = 'msstore' }
    [Package]@{ Name = 'Snagit';           Installer = 'winget'; Id = 'XPDNSF6TXN2R6Z'; Source = 'msstore'
                Notes = 'winget default source ships user-scope MSIX only; ms-store is the automated path (#9).' }
    [Package]@{ Name = 'Todoist';          Installer = 'winget'; Id = '9MWF2DWS5Z9N'; Source = 'msstore'
                Notes = 'winget default source ships user-scope MSIX only; ms-store is the automated path (#11). The sachaos/todoist CLI companion was removed in #326 because Sachaos.Todoist was delisted from winget (confirmed on CI, #325).' }

    [Package]@{
        Name        = 'Readwise Reader'
        Installer   = 'custom'
        Scope       = 'user'
        Notes       = 'Per-user installer from readwise.io/read/download; not in winget or Microsoft Store. The MSIX that this package installed before is no longer published (#734).'
        UpdateMode  = 'Reinstall'  # re-run the idempotent download-latest installer; VerifyScript gates it.
        CustomInstallScript = {
            # A second copy beside the old MSIX would leave two Readers, and
            # removing an app the user has is not this script's choice.
            if (Get-AppxPackage -Name '*Readwise*' -ErrorAction SilentlyContinue) {
                Write-Warning 'Readwise Reader: an older MSIX copy is installed, and Readwise no longer publishes updates for it. Uninstall it in Settings > Apps, then run this again to get the current version.'
                return
            }
            # The silent installer replaces the files of a running Reader.
            $files = Join-Path $env:LOCALAPPDATA 'Reader\*'
            if (Get-Process -ErrorAction SilentlyContinue | Where-Object Path -Like $files) {
                Write-Warning 'Readwise Reader is running, so it was not updated. Close it and run this again.'
                return
            }
            $tmp = Join-Path $env:TEMP 'ReadwiseReader.exe'
            Invoke-WebRequest -Uri 'https://reader-desktop-releases.readwise.io/Reader.exe' -OutFile $tmp
            try {
                $proc = Start-Process -FilePath $tmp -ArgumentList '/S' -Wait -PassThru
                if ($proc.ExitCode -ne 0) { throw "Readwise Reader installer exited with code $($proc.ExitCode)." }
            } finally {
                Remove-Item $tmp -ErrorAction Ignore
            }
        }
        VerifyScript = {
            (Test-Path (Join-Path $env:LOCALAPPDATA 'Reader\uninstall.exe')) -or
                [bool](Get-AppxPackage -Name '*Readwise*' -ErrorAction SilentlyContinue)
        }
    }

    # Bare manifests of this bucket the owner's outline makes defaults (#563).
    [Package]@{ Name = 'AdobeLightroomClassic'; Installer = 'scoop'; Id = 'MarkMichaelis/AdobeLightroomClassic'
        CISkip = 'The installer opens a window that waits for a sign-in to an Adobe account (#578).' }
    [Package]@{ Name = 'Epubor';                Installer = 'scoop'; Id = 'MarkMichaelis/Epubor' }
    [Package]@{ Name = 'SmugMug';               Installer = 'scoop'; Id = 'MarkMichaelis/SmugMug' }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'ClientBasePackages'
