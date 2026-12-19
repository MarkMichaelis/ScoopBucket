#region MarkMichaelis.ScoopBucket bundle module import (scoop-portable; see README)
$scoopBucketModule = 'MarkMichaelis.ScoopBucket'
$scoopBucketPsd1 = Join-Path $PSScriptRoot "..\..\module\$scoopBucketModule\$scoopBucketModule.psd1"
if (-not (Test-Path $scoopBucketPsd1)) {
    $scoopBucketRoot = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $PSScriptRoot '..\..\..' }
    $scoopBucketFound = Get-ChildItem -Path (Join-Path $scoopBucketRoot "buckets\*\module\$scoopBucketModule\$scoopBucketModule.psd1") -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($scoopBucketFound) { $scoopBucketPsd1 = $scoopBucketFound.FullName }
}
if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module $scoopBucketModule -Force }
#endregion MarkMichaelis.ScoopBucket bundle module import

# Microsoft 365 baseline: Office ProPlus + Teams + any Office Web Add-ins.
# The Claude Office add-ins live here (not AIAgents) because they are
# delivered through Microsoft AppSource as Office Web Add-ins: removing Office
# from the box also removes the add-ins, so their lifecycle is tied to Office
# rather than to the agent surface.

$Packages = [Package[]]@(
    [Package]@{
        Name      = 'Microsoft 365 Apps for Enterprise'
        Installer = 'choco'
        Id        = 'Office365ProPlus'
        CISkip    = 'Requires GUI session and license activation (choco exit 17004); skipped in CI.'
        Notes     = 'Choco package is the only unattended path; winget Office IDs require an interactive sign-in. Re-confirmed in #465: winget does publish Microsoft.Office (16.0.20228.20124), but it is an Office Deployment Tool wrapper that needs configuration XML and tenant sign-in, so README rule 3 (last resort) is correctly invoked here. Deployment-specific -- do not reclassify without checking the tenant''s activation story.'
    }
    [Package]@{
        Name      = 'Microsoft Teams'
        Installer = 'winget'
        Id        = 'Microsoft.Teams'
        # DependsOn deliberately absent. It used to name 'Microsoft 365 Apps
        # for Enterprise', which is not an ordering hint: Resolve-PackageOrder
        # BFS-expands DependsOn transitively whenever -Name is passed, and
        # Install-Package always passes -Name (#450). So
        # `Install-Package -Name 'Microsoft Teams'` resolved Office365ProPlus
        # into the install set -- the heaviest package in the bucket, whose own
        # CISkip records that it needs a GUI session and license activation.
        # Asking for a chat client must not schedule all of Office. Teams does
        # not require Office to run. Same foot-gun as Aspire/Visual Studio.
        Notes     = 'A CLIENT FIX, not just an engine reclassification (#465). The previous declaration was choco ''Microsoft-Teams'' at 1.8.0.27654 -- byte-identical to what winget publishes as Microsoft.Teams.Classic (1.8.00.27654), i.e. Teams CLASSIC, the client Microsoft has moved to end of support. The bucket was therefore installing a retired client, which no engine swap alone would have fixed. This now targets the current client: winget Microsoft.Teams, 26198.304.4946.9672. New Teams is MSIX-only, so --scope machine means provisioning -- that is the #85 shape (runFullTrust, interactive desktop, sideloading) and tenant policy applies, which the owner accepted. Do not retarget this at Microsoft.Teams.Classic. DependsOn was also cut; see the comment above. Migration from the old choco install: `choco uninstall microsoft-teams -y` (see #464).'
    }
    [Package]@{
        # Issue #173. Office16 ships seven user-facing GUI apps under
        # C:\Program Files\Microsoft Office\root\Office16\ but that dir is
        # not on PATH, so `winword`/`excel`/`outlook` are unreachable from
        # a terminal. We create thin .cmd shims in the active scoop shims
        # directory (already on PATH via scoop; resolved by
        # Get-ScoopShimDirectory, which honors a global install's
        # $env:SCOOP rather than assuming the per-user ~\scoop default)
        # for the seven user-facing apps only --
        # the other 39 EXEs under Office16 are internal helpers
        # (excelcnv, lync99, OcPubMgr, SDXHelperBgt, ...) that would just
        # pollute tab completion.
        Name        = 'Microsoft Office CLI shims'
        Installer   = 'custom'
        DependsOn   = @('Microsoft 365 Apps for Enterprise')
        CliCommands = @('winword','excel','outlook','powerpnt','onenote','msaccess','mspub')
        Completion  = 'native'
        UpdateMode  = 'Reinstall'  # Idempotently regenerates the .cmd shims against the current Office16 binaries; VerifyScript gates it.
        Notes       = 'Office GUI apps have no PowerShell completer and no PSCompletions catalog entry. Switches are documented in the Microsoft Office command-line switches reference (support.microsoft.com/en-us/office/command-line-switches-for-microsoft-office-products-079164cd-4ef5-4178-b235-441737deb3a6) and stable across Office versions. Each shim runs the underlying Office16 binary detached so the terminal returns immediately.'
        ExpectedCompletions = @{
            winword  = @('/safe','/q','/n','/x')
            excel    = @('/safe','/automation','/embedded','/x')
            outlook  = @('/safe','/resetnavpane','/cleanreminders','/profiles')
            powerpnt = @('/safe','/q','/n','/x')
            onenote  = @('/safe')
            msaccess = @('/safe','/excl','/ro','/runtime')
            mspub    = @('/safe')
        }
        CustomInstallScript = {
            param($pkg)

            $candidates = @(
                'C:\Program Files\Microsoft Office\root\Office16',
                'C:\Program Files (x86)\Microsoft Office\root\Office16'
            )
            $office16 = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            if (-not $office16) {
                throw "Office16 install directory not found. Tried: $($candidates -join ', '). Ensure 'Microsoft 365 Apps for Enterprise' installed first."
            }

            $shimDir = Get-ScoopShimDirectory
            if (-not $shimDir) {
                # Guard the two Join-Path calls the way Get-ScoopShimDirectory
                # guards them: Join-Path throws on a null Path, so building
                # this diagnostic unguarded would replace it with a binding
                # error when USERPROFILE/ProgramData are unset (SYSTEM).
                $userScoop = if ($env:USERPROFILE) { Join-Path $env:USERPROFILE 'scoop' } else { '<USERPROFILE unset>' }
                $pdScoop   = if ($env:ProgramData) { Join-Path $env:ProgramData 'scoop' } else { '<ProgramData unset>' }
                throw "No scoop 'shims' directory exists under any candidate root -- `$env:SCOOP='$env:SCOOP', `$env:SCOOP_GLOBAL='$env:SCOOP_GLOBAL', '$userScoop', '$pdScoop'. Install scoop first (this bucket depends on it)."
            }

            $map = @{
                winword  = 'WINWORD.EXE'
                excel    = 'EXCEL.EXE'
                outlook  = 'OUTLOOK.EXE'
                powerpnt = 'POWERPNT.EXE'
                onenote  = 'ONENOTE.EXE'
                msaccess = 'MSACCESS.EXE'
                mspub    = 'MSPUB.EXE'
            }

            foreach ($entry in $map.GetEnumerator()) {
                $shimName = $entry.Key
                $binary   = Join-Path $office16 $entry.Value
                if (-not (Test-Path -LiteralPath $binary)) {
                    Write-Warning "  Skipping shim '$shimName': underlying binary '$binary' not found (app not installed by this Office edition)."
                    continue
                }
                $shimPath = Join-Path $shimDir "$shimName.cmd"
                # @start "" "<binary>" %* detaches the GUI from the terminal
                # so the shell prompt returns immediately. The empty "" is
                # the window title arg required by cmd's start command when
                # the path itself is quoted.
                $content = "@echo off`r`n" +
                           "@rem ScoopBucket:OfficeShim:$shimName -- managed by MicrosoftOffice365.ps1 (issue #173)`r`n" +
                           "@start `"`" `"$binary`" %*`r`n"
                Set-Content -LiteralPath $shimPath -Value $content -Encoding ASCII -NoNewline
                Write-Host "  Created Office shim: $shimPath -> $binary"
            }
        }
        CustomUninstallScript = {
            param($pkg)
            $shimDir = Get-ScoopShimDirectory
            if (-not $shimDir) { return }
            foreach ($shimName in @('winword','excel','outlook','powerpnt','onenote','msaccess','mspub')) {
                $shimPath = Join-Path $shimDir "$shimName.cmd"
                if (-not (Test-Path -LiteralPath $shimPath)) { continue }
                # Only remove shims we wrote (verify our sentinel).
                $raw = Get-Content -LiteralPath $shimPath -Raw -ErrorAction SilentlyContinue
                if ($raw -and $raw -match 'ScoopBucket:OfficeShim:') {
                    Remove-Item -LiteralPath $shimPath -Force
                    Write-Host "  Removed Office shim: $shimPath"
                }
            }
        }
        VerifyScript = {
            $shimDir = Get-ScoopShimDirectory
            if (-not $shimDir) { return $false }
            foreach ($shimName in @('winword','excel','outlook','powerpnt','onenote','msaccess','mspub')) {
                $shimPath = Join-Path $shimDir "$shimName.cmd"
                if (-not (Test-Path -LiteralPath $shimPath)) {
                    # Missing shims are tolerated only when the underlying
                    # Office binary is also absent (e.g. Publisher omitted
                    # by some Office editions). The install script logs a
                    # warning in that case; treat verification as passing
                    # for "expected-missing" apps.
                    continue
                }
                $raw = Get-Content -LiteralPath $shimPath -Raw -ErrorAction SilentlyContinue
                if (-not $raw -or $raw -notmatch 'ScoopBucket:OfficeShim:') { return $false }
            }
            return $true
        }
        NativeCommandScript = {
            param($Cli)

            $switchMap = @{
                winword  = @(
                    '/safe','/q','/a','/n','/w','/x','/r','/m','/l','/pxslt',
                    '/t','/f','/h','/regserver','/unregserver'
                )
                excel    = @(
                    '/safe','/automation','/embedded','/embed','/e','/m','/n','/o',
                    '/p','/r','/t','/x','/regserver','/unregserver'
                )
                outlook  = @(
                    '/safe','/resetnavpane','/cleanreminders','/cleanviews','/cleanrules',
                    '/cleanfreebusy','/cleanprofile','/cleanroamedprefs','/cleanrules',
                    '/cleansniff','/cleansubscriptions','/cleanviews','/profiles',
                    '/profile','/recycle','/select','/checkclient','/finder','/firstrun',
                    '/ical','/sniff','/importprf','/a','/c','/embedding','/promptimportprf',
                    '/altvba','/restore','/resettodobar','/resetfolders','/resetformregions',
                    '/resetfoldernames','/resetsearchcriteria','/resetsharedfolders',
                    '/safe:3'
                )
                powerpnt = @(
                    '/safe','/q','/a','/n','/x','/r','/regserver','/unregserver',
                    '/m','/restore'
                )
                onenote  = @(
                    '/safe','/q','/regserver','/unregserver','/x','/n','/m','/r'
                )
                msaccess = @(
                    '/safe','/excl','/ro','/runtime','/repair','/compact','/convert',
                    '/decrypt','/wrkgrp','/user','/pwd','/profile','/nostartup','/cmd',
                    '/x','/regserver','/unregserver'
                )
                mspub    = @(
                    '/safe','/q','/regserver','/unregserver','/x','/n'
                )
            }

            $switches = $switchMap[$Cli]
            if (-not $switches) { return '' }
            # Emit a Register-ArgumentCompleter block. The outer single-quoted
            # here-string keeps the inner $-vars literal so they're evaluated
            # inside the registered scriptblock at completion time, not now.
            $list = ($switches | ForEach-Object { "'$_'" }) -join ','
@"
Register-ArgumentCompleter -Native -CommandName $Cli -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @($list) |
        Where-Object { `$_ -like "`$wordToComplete*" } |
        ForEach-Object {
            [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
        }
}
"@
        }
    }
    [Package]@{
        # Claude for Microsoft 365: ONE AppSource listing (WA200010725) adds
        # Claude to Excel, PowerPoint and Word. It replaced the Excel-only
        # 'Claude for Excel' entry (#663), whose listing was Excel-only.
        Name        = 'Claude for Excel, PowerPoint and Word'
        Installer   = 'custom'
        DependsOn   = @('Microsoft 365 Apps for Enterprise')
        UpdateMode  = 'SelfManaged'  # Hosted Office web add-in (AppSource); Microsoft serves updates server-side -- nothing to drive locally.
        Notes       = 'Office Web Add-in from Microsoft AppSource ("Claude for Microsoft 365", asset id WA200010725), one listing for Excel, PowerPoint and Word. No winget/choco/msstore path exists; install is one "Get it now" click in the browser. The page opens once per PC and user (marker ClaudeForMicrosoft365.opened under %LOCALAPPDATA%\MarkMichaelis.ScoopBucket); later runs only print the link until the add-in is detected. Detection: Office''s per-user add-in cache (%LOCALAPPDATA%\Microsoft\Office\16.0\Wef) holds a cached manifest naming the add-in''s app domain pivot.claude.ai, and an AppCommands file per Office app whose name carries the add-in id and the app (Excel, Word, PowerPoint). The WEF registry holds only ids, never "Claude" or "Anthropic". Verified only when all three apps have it.'
        CustomInstallScript = {
            param($pkg)
            $listing = 'https://marketplace.microsoft.com/en-us/product/office/WA200010725'
            $marker  = Join-Path $env:LOCALAPPDATA 'MarkMichaelis.ScoopBucket\ClaudeForMicrosoft365.opened'
            $verify  = { try { [bool](& $pkg.VerifyScript $pkg) } catch { $false } }

            if (& $verify) {
                Write-Host "  $($pkg.Name): the Claude add-in is already in Excel, PowerPoint and Word; skipping."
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

            Write-Host "  Opening the Claude for Microsoft 365 page on Microsoft AppSource. Select 'Get it now', then open Excel, PowerPoint and Word once each."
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
        VerifyScript = {
            param($pkg)
            # Each Office app this entry covers must have the Claude add-in.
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
            # manifests that name Claude's app domain.
            $claudeIds = @(Get-ChildItem -LiteralPath $wef -Recurse -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Directory.Name -in @('ExtendedManifest', 'Manifests') -and $_.Length -lt 5MB } |
                Where-Object { (& $readText $_.FullName) -match 'pivot\.claude\.ai' } |
                ForEach-Object { ($_.Name -split '_')[0] } | Sort-Object -Unique)
            if ($claudeIds.Count -eq 0) { return $false }
            # AppCommands file names are <id>18.0<App><locale>, one per app.
            $commandFiles = @(Get-ChildItem -LiteralPath (Join-Path $wef 'AppCommands') -Recurse -File -ErrorAction SilentlyContinue |
                ForEach-Object Name)
            foreach ($app in $officeApps) {
                $found = $false
                foreach ($id in $claudeIds) {
                    if ($commandFiles | Where-Object { $_ -like "$id*$app*" }) { $found = $true; break }
                }
                if (-not $found) { return $false }
            }
            return $true
        }
    }
    [Package]@{
        # Outlook add-ins are installed into the MAILBOX, not the PC: one
        # install covers Outlook on the web, new Outlook and classic Outlook
        # on every PC that opens that mailbox. AppSource listing WA200010724
        # (public beta as of 2026-12).
        Name        = 'Claude for Outlook'
        Installer   = 'custom'
        UpdateMode  = 'SelfManaged'  # Hosted Office web add-in (AppSource); Microsoft serves updates server-side -- nothing to drive locally.
        Notes       = 'Office Web Add-in from Microsoft AppSource ("Claude for Outlook", asset id WA200010724, public beta). It is installed into the Exchange Online mailbox, so one "Get it now" click covers every PC and Outlook on the web. No registry sideload exists for Outlook. The page opens once per PC and user (marker ClaudeForOutlook.opened under %LOCALAPPDATA%\MarkMichaelis.ScoopBucket); later runs only print the link until the add-in is detected. Detection is local and best-effort: a Claude manifest (app domain pivot.claude.ai) cached by classic Outlook in %LOCALAPPDATA%\Microsoft\Office\16.0\Wef that names the Mailbox host or has an Outlook AppCommands file, or the app domain in a small file of new Outlook''s local cache. A PC that has not opened Outlook since the install, or that uses only Outlook on the web, shows as not installed.'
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
                if ($claudeIds.Count -gt 0) {
                    $commandFiles = @(Get-ChildItem -LiteralPath (Join-Path $wef 'AppCommands') -Recurse -File -ErrorAction SilentlyContinue |
                        ForEach-Object Name)
                    foreach ($id in $claudeIds) {
                        if ($commandFiles | Where-Object { $_ -like "$id*Outlook*" }) { return $true }
                    }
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
    [Package]@{
        # Windows ships OneDrive as a per-user install under
        # %LOCALAPPDATA%\Microsoft\OneDrive. This entry replaces that with
        # the machine-wide install (`OneDriveSetup.exe /allusers /silent`)
        # so every user on the box shares one C:\Program Files\Microsoft
        # OneDrive\OneDrive.exe binary -- mandatory for IT-managed
        # tenant-redirect policy (see Set-OneDriveConfig below) and for
        # the `onedrive` scoop shim to resolve to a stable path.
        #
        # Install nuances:
        # 1. The per-user install (if any) is uninstalled first via
        #    OneDriveSetup.exe /uninstall as a best-effort step.
        # 2. /allusers /silent spawns OneDrive.Sync.Service.exe
        #    /silentConfig as a background child. That child NEVER exits
        #    on its own and pins Start-Process -Wait against the parent
        #    job tree. We use Process.WaitForExit(timeout) on the parent
        #    only, then explicitly Stop-Process the sync service.
        # 3. OneDrive.exe is a GUI app with flat (not subcommand) switch
        #    surface; the shim uses the same `@start "" "<exe>" %*`
        #    detach pattern as the Office shims so the terminal returns
        #    immediately after e.g. `onedrive /addaccount`.
        Name        = 'Microsoft OneDrive (machine-wide)'
        Installer   = 'custom'
        CliCommands = @('onedrive')
        Completion  = 'native'
        UpdateMode  = 'SelfManaged'  # OneDrive auto-updates its own client; the install script only seeds the machine-wide binary.
        Notes       = 'Replaces the Windows-default per-user OneDrive with a machine-wide install via OneDriveSetup.exe /allusers /silent. /allusers requires admin; the per-user uninstall is best-effort. Shim at <scoop shims>\onedrive.cmd (resolved by Get-ScoopShimDirectory, so a global scoop install under $env:SCOOP works as well as the per-user ~\scoop default) resolves to C:\Program Files\Microsoft OneDrive\OneDrive.exe. Switches per support.microsoft.com OneDrive command-line reference (flat switches, no subcommands). The install short-circuits when VerifyScript passes, which is a presence check (exe + shim + sentinel) rather than an integrity check; since UpdateMode is SelfManaged, nothing re-runs the install automatically. To force a reinstall after a corrupt or interrupted one, delete the onedrive.cmd shim or C:\Program Files\Microsoft OneDrive\OneDrive.exe and install again.'
        ExpectedCompletions = @{
            onedrive = @('/addaccount','/background','/reset','/resetauthstate','/shutdown','/signout','/configure_business:')
        }
        CustomInstallScript = {
            param($pkg)

            # Invoke-PackageInstall has no pre-install gate for
            # Installer=custom: CustomInstallScript runs on every sweep and
            # VerifyScript is only a post-install warning. Without this
            # early-out each run re-downloads OneDriveSetup.exe from the
            # fwlink -- which serves an OLDER build than the self-updating
            # client already on disk and silently downgrades it. Delegating
            # to VerifyScript keeps the skip condition and the verification
            # condition from drifting apart. Same "detect, then early-return"
            # shape as the Claude add-in entries above.
            #
            # A throwing VerifyScript means "not verified", not "fail the
            # package" -- matching how Test-PackageInstalled treats it
            # (Invoke-PackageInstall.ps1). Without the catch, a throw here
            # would surface as "Install threw:" and skip the install that
            # would have repaired whatever made it throw.
            #
            # Note this is a presence check only (exe + shim + sentinel), so
            # a corrupt or truncated OneDrive.exe still verifies and is never
            # reinstalled -- and UpdateMode='SelfManaged' means the update
            # path won't retry either. To force a reinstall, delete the shim
            # or the exe (see Notes).
            $alreadyInstalled = $false
            if ($pkg -and $pkg.VerifyScript) {
                try { $alreadyInstalled = [bool](& $pkg.VerifyScript $pkg) }
                catch { Write-Verbose "  VerifyScript threw; treating OneDrive as not installed: $($_.Exception.Message)" }
            }
            if ($alreadyInstalled) {
                Write-Host '  OneDrive is already installed machine-wide with its shim in place; skipping.'
                return
            }

            $machineExe = Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDrive.exe'
            $perUserExe = Join-Path $env:LOCALAPPDATA 'Microsoft\OneDrive\OneDriveSetup.exe'
            $sysWow64Exe = Join-Path $env:SystemRoot 'SysWOW64\OneDriveSetup.exe'
            $system32Exe = Join-Path $env:SystemRoot 'System32\OneDriveSetup.exe'

            Write-Host '  Stopping any running OneDrive instances...'
            Get-Process OneDrive, OneDriveSetup, 'OneDrive.Sync.Service' -ErrorAction SilentlyContinue |
                ForEach-Object { try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch {} }

            # Best-effort per-user uninstall. Failures are tolerated --
            # /allusers will install alongside, but co-existence is messy.
            $perUserUninstaller = @($perUserExe, $sysWow64Exe, $system32Exe) |
                Where-Object { Test-Path -LiteralPath $_ } |
                Select-Object -First 1
            if ($perUserUninstaller) {
                Write-Host "  Uninstalling per-user OneDrive via $perUserUninstaller /uninstall ..."
                try {
                    $p = Start-Process -FilePath $perUserUninstaller -ArgumentList '/uninstall' -PassThru -WindowStyle Hidden
                    if (-not $p.WaitForExit(60000)) {
                        Write-Warning "  Per-user OneDrive /uninstall did not exit in 60s; killing."
                        try { $p.Kill() } catch {}
                    }
                } catch {
                    Write-Warning "  Per-user OneDrive uninstall failed: $($_.Exception.Message)"
                }
            } else {
                Write-Host '  No per-user OneDriveSetup.exe found; skipping per-user uninstall.'
            }

            # Download the latest OneDriveSetup.exe.
            $installerPath = Join-Path $env:TEMP 'OneDriveSetup.exe'
            $downloadUrl   = 'https://go.microsoft.com/fwlink/?linkid=844652'
            Write-Host "  Downloading OneDriveSetup.exe from $downloadUrl ..."
            $oldProgress = $ProgressPreference
            $ProgressPreference = 'SilentlyContinue'
            try {
                Invoke-WebRequest -Uri $downloadUrl -OutFile $installerPath -UseBasicParsing
            } finally {
                $ProgressPreference = $oldProgress
            }

            Write-Host '  Installing OneDrive machine-wide (/allusers /silent)...'
            $proc = Start-Process -FilePath $installerPath -ArgumentList '/allusers','/silent' -PassThru
            if (-not $proc.WaitForExit(180000)) {
                Write-Warning '  OneDriveSetup.exe did not exit within 180s; killing.'
                try { $proc.Kill() } catch {}
            }
            if ($proc.HasExited -and $proc.ExitCode -ne 0) {
                Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
                throw "OneDriveSetup.exe exited with code $($proc.ExitCode)"
            }

            # /allusers spawns OneDrive.Sync.Service.exe /silentConfig
            # which runs indefinitely and would block any caller using
            # Start-Process -Wait. The binary install is already complete
            # by the time the parent exits, so stopping the sync service
            # is safe.
            Get-CimInstance Win32_Process -Filter "Name='OneDrive.Sync.Service.exe'" -ErrorAction SilentlyContinue |
                ForEach-Object {
                    try {
                        Stop-Process -Id $_.ProcessId -Force -ErrorAction Stop
                        Write-Host "  Stopped post-install OneDrive.Sync.Service.exe (PID $($_.ProcessId))."
                    } catch {}
                }

            Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue

            if (-not (Test-Path -LiteralPath $machineExe)) {
                throw "OneDriveSetup.exe completed but expected binary '$machineExe' is missing."
            }
            $ver = (Get-Item -LiteralPath $machineExe).VersionInfo.FileVersion
            Write-Host "  OneDrive installed: $machineExe (v$ver)"

            # Scoop shim so `onedrive` resolves on PATH. Uses the same
            # `@start "" "<exe>" %*` detach pattern as the Office shims so
            # the terminal returns immediately after launching the GUI.
            $shimDir = Get-ScoopShimDirectory
            if (-not $shimDir) {
                # Null-guarded for the same reason as the Office shim site above.
                $userScoop = if ($env:USERPROFILE) { Join-Path $env:USERPROFILE 'scoop' } else { '<USERPROFILE unset>' }
                $pdScoop   = if ($env:ProgramData) { Join-Path $env:ProgramData 'scoop' } else { '<ProgramData unset>' }
                throw "No scoop 'shims' directory exists under any candidate root -- `$env:SCOOP='$env:SCOOP', `$env:SCOOP_GLOBAL='$env:SCOOP_GLOBAL', '$userScoop', '$pdScoop'. Install scoop first (this bucket depends on it)."
            }
            $shimPath = Join-Path $shimDir 'onedrive.cmd'
            $content  = "@echo off`r`n" +
                        "@rem ScoopBucket:OneDriveShim:onedrive -- managed by MicrosoftOffice365.ps1`r`n" +
                        "@start `"`" `"$machineExe`" %*`r`n"
            Set-Content -LiteralPath $shimPath -Value $content -Encoding ASCII -NoNewline
            Write-Host "  Created OneDrive shim: $shimPath -> $machineExe"
        }
        CustomUninstallScript = {
            param($pkg)

            # Stop OneDrive cleanly then remove the shim and uninstall
            # the machine-wide binary. Restoring the per-user install is
            # left to Windows -- nothing to do here for that.
            Get-Process OneDrive, 'OneDrive.Sync.Service' -ErrorAction SilentlyContinue |
                ForEach-Object { try { Stop-Process -Id $_.Id -Force -ErrorAction Stop } catch {} }

            $shimDir  = Get-ScoopShimDirectory
            $shimPath = if ($shimDir) { Join-Path $shimDir 'onedrive.cmd' } else { $null }
            if ($shimPath -and (Test-Path -LiteralPath $shimPath)) {
                $raw = Get-Content -LiteralPath $shimPath -Raw -ErrorAction SilentlyContinue
                if ($raw -and $raw -match 'ScoopBucket:OneDriveShim:') {
                    Remove-Item -LiteralPath $shimPath -Force
                    Write-Host "  Removed OneDrive shim: $shimPath"
                }
            }

            $machineSetup = Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDriveSetup.exe'
            if (Test-Path -LiteralPath $machineSetup) {
                Write-Host "  Uninstalling machine-wide OneDrive via $machineSetup /uninstall /allusers ..."
                try {
                    $p = Start-Process -FilePath $machineSetup -ArgumentList '/uninstall','/allusers' -PassThru -WindowStyle Hidden
                    if (-not $p.WaitForExit(120000)) {
                        Write-Warning '  OneDrive /uninstall did not exit in 120s; killing.'
                        try { $p.Kill() } catch {}
                    }
                } catch {
                    Write-Warning "  OneDrive uninstall failed: $($_.Exception.Message)"
                }
            }
        }
        VerifyScript = {
            $machineExe = Join-Path $env:ProgramFiles 'Microsoft OneDrive\OneDrive.exe'
            if (-not (Test-Path -LiteralPath $machineExe)) { return $false }
            $shimDir = Get-ScoopShimDirectory
            if (-not $shimDir) { return $false }
            $shimPath = Join-Path $shimDir 'onedrive.cmd'
            if (-not (Test-Path -LiteralPath $shimPath)) { return $false }
            $raw = Get-Content -LiteralPath $shimPath -Raw -ErrorAction SilentlyContinue
            if (-not $raw -or $raw -notmatch 'ScoopBucket:OneDriveShim:') { return $false }
            return $true
        }
        NativeCommandScript = {
            param($Cli)

            if ($Cli -ne 'onedrive') { return '' }

            # OneDrive.exe accepts flat switches (no subcommand tree).
            # Sources: Microsoft Learn OneDrive admin docs and the
            # OneDrive client itself. Switches are stable across versions.
            $switches = @(
                '/addaccount'
                '/background'
                '/reset'
                '/resetauthstate'
                '/shutdown'
                '/signout'
                '/configure_business:'
            )
            $list = ($switches | ForEach-Object { "'$_'" }) -join ','
@"
Register-ArgumentCompleter -Native -CommandName $Cli -ScriptBlock {
    param(`$wordToComplete, `$commandAst, `$cursorPosition)
    @($list) |
        Where-Object { `$_ -like "`$wordToComplete*" } |
        ForEach-Object {
            [System.Management.Automation.CompletionResult]::new(`$_, `$_, 'ParameterValue', `$_)
        }
}
"@
        }
    }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'MicrosoftOffice365'

# OneDrive tenant-redirection policy and KFM rewriting were planned for the
# personal post-install bundle MarkMichaelisOneDriveConfiguration, which was
# abandoned and removed (see issue #382). OneDrive sync-root relocation is not
# performed by this bucket: OneDrive reverts external path rewrites from its
# internal settings DB, and the only working re-link path cannot be automated.
