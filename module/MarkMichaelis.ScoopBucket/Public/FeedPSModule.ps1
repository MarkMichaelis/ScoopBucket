# Hooks for the PSModules package in ClientBasePackages (#676).
#
# Some of the owner's PowerShell modules are published to private GitHub
# Packages NuGet feeds rather than the PowerShell Gallery. FeedPSModules.json
# (next to the module manifest) lists the feeds and the modules to install
# from each. The package is Installer='custom' with UpdateMode='Reinstall', so
# every Update-Package run (and the after-Windows-Update task) checks the feeds:
#
#   Install-FeedPSModule     -- CustomInstallScript: register the feeds, save
#                               each module's newest version locally.
#   Set-FeedPSModuleProfile  -- ConfigScript: put the local module root first
#                               on PSModulePath in the user's profile.
#
# FeedPSModuleUpdateTask.ps1 holds the daily update (#683), and
# Private\FeedPSModuleStatus.ps1 the status file every run writes (#714).
#
# The modules go to %LOCALAPPDATA%\PowerShell\Modules, not the CurrentUser
# module path under Documents: Documents is often OneDrive-synced, and binary
# modules there break (locked DLLs, Files-On-Demand placeholders, two machines
# writing one folder).
#
# Reading a feed needs a token with read:packages. It comes from the GitHub
# CLI's sign-in, or GITHUB_TOKEN / GH_TOKEN. Nothing here prompts.

$script:FeedPSModuleListPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'FeedPSModules.json'
$script:FeedPSModuleRepositoryPriority = 10   # PSGallery is 50; lower wins.
$script:FeedPSModuleKeepVersions = 2

function Test-FeedPSModuleRunningAsSystem {
    $IsWindows -and [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem
}

function Get-FeedPSModuleDefaultRoot {
    if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'PowerShell\Modules' }
}

function Invoke-GhAuthToken {
    <#
    .SYNOPSIS
        The GitHub CLI's token, or nothing. Never prompts: `gh auth token`
        only reads the stored credential. Wrapped so tests can mock it.
    #>
    if (-not (Get-Command gh -CommandType Application -ErrorAction Ignore)) { return }
    $token = & gh auth token 2>$null
    if ($LASTEXITCODE -eq 0 -and $token) { ([string]$token).Trim() }
}

function Get-FeedPSModuleToken {
    <#
    .SYNOPSIS
        A token that can read the feeds: the GitHub CLI's, else GITHUB_TOKEN,
        else GH_TOKEN. Returns nothing when none is set.
    #>
    $token = Invoke-GhAuthToken
    if ($token) { return $token }
    if ($env:GITHUB_TOKEN) { return $env:GITHUB_TOKEN }
    if ($env:GH_TOKEN) { return $env:GH_TOKEN }
}

function Register-FeedPSModuleRepository {
    <#
    .SYNOPSIS
        Register a feed with PSResourceGet as trusted at priority 10, or fix
        an existing registration of that name. Changes nothing when it is
        already right.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Url)

    $settings = @{ Name = $Name; Uri = $Url; Trusted = $true; Priority = $script:FeedPSModuleRepositoryPriority }
    $existing = Get-PSResourceRepository -Name $Name -ErrorAction Ignore
    if (-not $existing) {
        Register-PSResourceRepository @settings
        return
    }
    $sameUri = ([string]$existing.Uri).TrimEnd('/') -ieq $Url.TrimEnd('/')
    if (-not $sameUri -or -not $existing.Trusted -or $existing.Priority -ne $script:FeedPSModuleRepositoryPriority) {
        Set-PSResourceRepository @settings
    }
}

function Get-FeedPSModuleInstalledVersion {
    <#
    .SYNOPSIS
        The versions under <ModulesRoot>\<Name> that hold a manifest, newest
        first. A version folder without one is the leftover of a failed
        install and is not counted.
    #>
    param([string]$ModulesRoot, [string]$Name)
    $parsed = $null
    @(Get-ChildItem -LiteralPath (Join-Path $ModulesRoot $Name) -Directory -ErrorAction Ignore |
        Where-Object { [version]::TryParse($_.Name, [ref]$parsed) -and (Test-Path -LiteralPath (Join-Path $_.FullName "$Name.psd1")) } |
        Sort-Object { [version]$_.Name } -Descending)
}

function Move-FeedPSModuleFolder {
    <#
    .SYNOPSIS
        Move a folder within one volume (a rename). Wrapped so tests can mock
        the refusal Windows gives while a file in the folder is loaded.
    #>
    param([string]$Path, [string]$Destination)
    [IO.Directory]::Move($Path, $Destination)
}

function Remove-FeedPSModuleFolder {
    <#
    .SYNOPSIS
        Remove a folder only as a whole: rename it to .trash-<guid> under the
        module root, then delete it. Windows refuses to rename a folder while
        a file in it is loaded, so a version an open shell holds stays intact
        instead of losing every file but its DLL. Returns $true when removed.
    #>
    param([string]$ModulesRoot, [System.IO.DirectoryInfo]$Folder, [string]$Label)
    $trash = Join-Path $ModulesRoot ".trash-$([guid]::NewGuid().ToString('N'))"
    try {
        Move-FeedPSModuleFolder -Path $Folder.FullName -Destination $trash
    } catch {
        Write-Warning "Could not remove $Label ($($_.Exception.Message)); it may be loaded in an open shell. The next update tries again."
        return $false
    }
    Remove-Item -LiteralPath $trash -Recurse -Force -ErrorAction Ignore
    return $true
}

function Remove-FeedPSModuleOldVersion {
    <#
    .SYNOPSIS
        Keep the newest versions of a module and remove older ones, plus any
        version folder without a manifest (a leftover of a failed install).
    #>
    param([string]$ModulesRoot, [string]$Name)
    $installed = @(Get-FeedPSModuleInstalledVersion -ModulesRoot $ModulesRoot -Name $Name)
    $keep = @($installed | Select-Object -First $script:FeedPSModuleKeepVersions | ForEach-Object FullName)
    foreach ($dir in @(Get-ChildItem -LiteralPath (Join-Path $ModulesRoot $Name) -Directory -ErrorAction Ignore)) {
        if ($keep -contains $dir.FullName) { continue }
        Remove-FeedPSModuleFolder -ModulesRoot $ModulesRoot -Folder $dir -Label "$Name $($dir.Name)" | Out-Null
    }
}

function Clear-FeedPSModuleLeftover {
    <#
    .SYNOPSIS
        Delete .trash-* and .staging-* folders an earlier run left behind
        (a crash, or a delete that failed). Best effort. A staging folder
        younger than an hour may belong to a run in progress (the daily task
        beside an Update-Package), so it stays.
    #>
    param([string]$ModulesRoot)
    Get-ChildItem -LiteralPath $ModulesRoot -Directory -Force -ErrorAction Ignore |
        Where-Object { $_.Name -like '.trash-*' -or ($_.Name -like '.staging-*' -and $_.CreationTimeUtc -lt [datetime]::UtcNow.AddHours(-1)) } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Recurse -Force -ErrorAction Ignore }
}

function Get-FeedPSModuleErrorKind {
    <#
    .SYNOPSIS
        Classify a feed error: 'Access' (401/403: token missing a scope,
        expired, or no access), 'NotFound' (the package is not on the feed),
        or 'Unreachable' (anything else: DNS, timeout, outage).
    #>
    param([string]$Message)
    # A proxy that refuses the tunnel also says 403; that is the network.
    if ($Message -match 'proxy|\b407\b') { return 'Unreachable' }
    if ($Message -match '\b40[13]\b|Unauthori[sz]ed|Forbidden') { return 'Access' }
    if ($Message -match '\b404\b|could not be found|not found') { return 'NotFound' }
    return 'Unreachable'
}

function Test-FeedPSModuleInstalled {
    <#
    .SYNOPSIS
        Whether any module listed in FeedPSModules.json is installed: the
        package's VerifyScript. "Any", not "all", so a module newly added to
        the list does not make the package read as absent, which would stop
        Update-Package from installing it.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [string]$ModulesRoot = (Get-FeedPSModuleDefaultRoot),
        [string]$ListPath = $script:FeedPSModuleListPath
    )
    if (-not $ModulesRoot) { return $false }
    $list = Get-Content -LiteralPath $ListPath -Raw | ConvertFrom-Json
    return [bool](@($list.modules) | Where-Object { Get-FeedPSModuleInstalledVersion -ModulesRoot $ModulesRoot -Name ([string]$_.name) })
}

function Get-FeedPSModuleNoAccessMarker {
    param([string]$ModulesRoot)
    Join-Path $ModulesRoot '.no-access'
}

function Set-FeedPSModuleNoAccess {
    <#
    .SYNOPSIS
        Record that this machine has no access to the feeds, so the package's
        VerifyScript passes and Update-Package does not report a failure on
        every run. Cleared by the next run that has access.
    #>
    param([string]$ModulesRoot, [string]$Reason)
    New-Item -ItemType Directory -Path $ModulesRoot -Force | Out-Null
    Set-Content -LiteralPath (Get-FeedPSModuleNoAccessMarker -ModulesRoot $ModulesRoot) -Value $Reason -Encoding utf8
}

function Test-FeedPSModulePackage {
    <#
    .SYNOPSIS
        The PSModules package's VerifyScript: true when a listed module is
        installed, or when the last run found no access to the feeds and
        installed nothing on purpose (a machine without access to the
        owner's private feeds).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [string]$ModulesRoot = (Get-FeedPSModuleDefaultRoot),
        [string]$ListPath = $script:FeedPSModuleListPath
    )
    if (-not $ModulesRoot) { return $false }
    if (Test-Path -LiteralPath (Get-FeedPSModuleNoAccessMarker -ModulesRoot $ModulesRoot)) { return $true }
    return Test-FeedPSModuleInstalled -ModulesRoot $ModulesRoot -ListPath $ListPath
}

function Install-FeedPSModule {
    <#
    .SYNOPSIS
        Install or update the modules listed in FeedPSModules.json from the
        private GitHub Packages feeds.

    .DESCRIPTION
        Registers each feed with PSResourceGet (trusted, priority 10, so it
        beats PSGallery for a module of the same name). For each module, finds
        the newest stable version on its feed and, when that version is not
        already installed, saves it to <ModulesRoot>\<Name>\<Version>. Then
        keeps the newest two versions and removes older ones.

        Versions sit side by side, so an open shell keeps its loaded DLL and a
        new shell loads the newest. A save goes to a staging folder first and
        moves into place only when it holds the module's manifest, so a failed
        download never leaves a half-populated version folder. A version is
        removed only as a whole folder; one an open shell still holds stays
        until a later run.

        Cheap to rerun: with nothing new on the feeds it saves nothing. The
        package uses UpdateMode='Reinstall', which runs this on every update.

        Errors:
          - Feed unreachable (DNS, timeout, outage) with a version installed:
            warns and keeps that version.
          - Feed refuses the token (401/403), or the module is gone from the
            feed: a failure, so a stale install does not pass unnoticed.
          - No token, or every feed refuses access, while no listed module is
            installed: warns with the command to run and returns. This is a
            machine that never had access (the bundle is public), and the
            package must not fail on every update there.
        Failures are collected; the remaining modules still install, then it
        throws once naming each failure.

        Under the SYSTEM account it skips with a warning: the modules belong
        to the user who runs them.

        Records the result in %LOCALAPPDATA%\MachineUpdaters\psmodules.json
        (#714), unless ModulesRoot is another folder than the default.

    .PARAMETER ModulesRoot
        Where modules go. Defaults to %LOCALAPPDATA%\PowerShell\Modules.

    .PARAMETER ListPath
        Test hook: the feed and module list. Defaults to FeedPSModules.json
        beside the module manifest.
    #>
    [CmdletBinding()]
    param(
        [string]$ModulesRoot = (Get-FeedPSModuleDefaultRoot),
        [string]$ListPath = $script:FeedPSModuleListPath
    )
    Invoke-FeedPSModuleRun -ModulesRoot $ModulesRoot -ListPath $ListPath
}

function Invoke-FeedPSModuleInstall {
    <#
    .SYNOPSIS
        The work of Install-FeedPSModule, without the status file. Throws when
        a module failed. Otherwise returns one object with Result and Message:
        'ok'; 'kept' (a feed was unreachable, so an installed version stays);
        'noAccess' (no access to the feeds and no module installed); or
        'skipped' (the SYSTEM account).
    #>
    [CmdletBinding()]
    param([string]$ModulesRoot, [string]$ListPath)

    if (Test-FeedPSModuleRunningAsSystem) {
        Write-Warning 'PSModules installs per user; skipping under the SYSTEM account. Rerun as the user who will use the modules.'
        return [pscustomobject]@{ Result = 'skipped'; Message = '' }
    }
    if (-not $ModulesRoot) { throw 'No module root: LOCALAPPDATA is not set for this account.' }

    $list = Get-Content -LiteralPath $ListPath -Raw | ConvertFrom-Json
    $feeds = @{}
    foreach ($feed in @($list.feeds)) { $feeds[[string]$feed.name] = [string]$feed.url }
    foreach ($module in @($list.modules)) {
        if (-not $feeds.ContainsKey([string]$module.feed)) {
            throw "FeedPSModules.json: module '$($module.name)' names feed '$($module.feed)', which is not in its feeds list."
        }
    }

    $anyInstalled = Test-FeedPSModuleInstalled -ModulesRoot $ModulesRoot -ListPath $ListPath
    $signInHint = "Sign in to the GitHub CLI with the read:packages scope: 'gh auth login' (or, when already signed in, 'gh auth refresh -s read:packages'). Or set GITHUB_TOKEN to a token with read:packages."

    $token = Get-FeedPSModuleToken
    if (-not $token) {
        if (-not $anyInstalled) {
            Write-Warning "PSModules: no GitHub token, so no modules were installed from the private feeds. $signInHint"
            Set-FeedPSModuleNoAccess -ModulesRoot $ModulesRoot -Reason 'No GitHub token.'
            return [pscustomobject]@{ Result = 'noAccess'; Message = '' }
        }
        throw "No GitHub token to read the module feeds. $signInHint"
    }
    # GitHub Packages checks the token; the user name is not used.
    $credential = [pscredential]::new('PSModules', (ConvertTo-SecureString -String $token -AsPlainText -Force))

    foreach ($name in $feeds.Keys) { Register-FeedPSModuleRepository -Name $name -Url $feeds[$name] }
    Clear-FeedPSModuleLeftover -ModulesRoot $ModulesRoot

    $failures = [Collections.Generic.List[string]]::new()
    $kept = [Collections.Generic.List[string]]::new()
    $unreachable = [Collections.Generic.SortedSet[string]]::new()
    $accessDenied = 0
    foreach ($module in @($list.modules)) {
        $name = [string]$module.name
        $repository = [string]$module.feed
        $installed = @(Get-FeedPSModuleInstalledVersion -ModulesRoot $ModulesRoot -Name $name)

        try {
            # Newest stable version only; a prerelease-only module reads as not found.
            $latest = Find-PSResource -Name $name -Repository $repository -Credential $credential -ErrorAction Stop |
                Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1
        } catch {
            $message = $_.Exception.Message
            $kind = Get-FeedPSModuleErrorKind -Message $message
            if ($kind -eq 'Unreachable' -and $installed) {
                Write-Warning "Could not reach feed '$repository' for $name ($message); keeping installed version $($installed[0].Name)."
                $kept.Add("$name $($installed[0].Name)")
                $unreachable.Add("'$repository'") | Out-Null
            } else {
                # GitHub can answer 404 to a token that cannot see a private package.
                if ($kind -in 'Access', 'NotFound') { $accessDenied++ }
                $failures.Add("${name}: feed '$repository': $message")
            }
            continue
        }
        if (-not $latest) {
            $accessDenied++
            $failures.Add("${name}: not found on feed '$repository'.")
            continue
        }

        $version = [string]$latest.Version
        if ($installed.Name -contains $version) {
            Write-Verbose "$name $version is already installed."
        } else {
            $staging = Join-Path $ModulesRoot ".staging-$([guid]::NewGuid().ToString('N'))"
            # Save-PSResource needs -Path to exist.
            New-Item -ItemType Directory -Path $staging -Force | Out-Null
            try {
                Save-PSResource -Name $name -Version $version -Repository $repository -Credential $credential `
                    -Path $staging -TrustRepository -ErrorAction Stop
                $saved = Join-Path $staging $name $version
                if (-not (Test-Path -LiteralPath (Join-Path $saved "$name.psd1"))) {
                    throw "the saved package has no $name.psd1."
                }
                $others = @(Get-ChildItem -LiteralPath $staging -Directory | Where-Object Name -ne $name)
                if ($others) {
                    throw "it brought dependencies this package does not install: $($others.Name -join ', '). List them in FeedPSModules.json."
                }
                $target = Join-Path $ModulesRoot $name $version
                if (Test-Path -LiteralPath (Join-Path $target "$name.psd1")) {
                    # Another run installed it meanwhile.
                    Write-Verbose "$name $version was installed by another run."
                } else {
                    # A version folder without a manifest is a leftover; replace it.
                    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
                    New-Item -ItemType Directory -Path (Join-Path $ModulesRoot $name) -Force | Out-Null
                    Move-Item -LiteralPath $saved -Destination $target
                    Write-Host "Installed $name $version to $target."
                }
            } catch {
                $failures.Add("${name}: could not install $version from feed '$repository': $($_.Exception.Message)")
            } finally {
                if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction Ignore }
            }
        }

        Remove-FeedPSModuleOldVersion -ModulesRoot $ModulesRoot -Name $name
    }

    # Re-check: this run may have installed some modules before others were refused.
    if ($failures.Count -and $accessDenied -eq $failures.Count -and
        -not (Test-FeedPSModuleInstalled -ModulesRoot $ModulesRoot -ListPath $ListPath)) {
        Write-Warning "PSModules: the feeds refused access, so no modules were installed. $signInHint`n  $($failures -join "`n  ")"
        Set-FeedPSModuleNoAccess -ModulesRoot $ModulesRoot -Reason 'The feeds refused access.'
        return [pscustomobject]@{ Result = 'noAccess'; Message = '' }
    }
    Remove-Item -LiteralPath (Get-FeedPSModuleNoAccessMarker -ModulesRoot $ModulesRoot) -Force -ErrorAction Ignore
    if ($failures.Count) {
        throw "PSModules: $($failures.Count) module(s) failed:`n  $($failures -join "`n  ")"
    }
    if ($kept.Count) {
        return [pscustomobject]@{ Result = 'kept'; Message = "Could not reach feed $($unreachable -join ', '); kept $($kept -join ', ')." }
    }
    [pscustomobject]@{ Result = 'ok'; Message = '' }
}

function Set-FeedPSModuleProfile {
    <#
    .SYNOPSIS
        Write a profile block that puts %LOCALAPPDATA%\PowerShell\Modules
        first on PSModulePath, and do the same in this session, so the
        modules load without opening a new window.

    .DESCRIPTION
        The block is delimited by `# ScoopBucket:FeedPSModules:BEGIN <ver>`
        and `# ScoopBucket:FeedPSModules:END`; a rerun leaves the profile
        byte-identical. The profile is usually OneDrive-synced, so every
        machine gets the same block; the folder it names stays local to each
        machine. The block adds the folder only when it is missing, so
        dot-sourcing the profile again does not add it twice.

        First on the path, so a listed module from the feed wins over an older
        copy of the same name elsewhere. Import a module by path to use a
        local build instead.

    .PARAMETER ProfilePath
        Profile to edit. Defaults to $PROFILE.CurrentUserAllHosts, which every
        PowerShell 7 host loads for this user.
    #>
    [CmdletBinding()]
    param([string]$ProfilePath = $PROFILE.CurrentUserAllHosts)

    if (Test-FeedPSModuleRunningAsSystem) {
        Write-Warning 'The PSModules profile block is per user; skipping under the SYSTEM account.'
        return
    }
    # This session too: the profile only takes effect in the next window (#683).
    $root = Get-FeedPSModuleDefaultRoot
    if ($root -and ($env:PSModulePath -split [IO.Path]::PathSeparator) -notcontains $root) {
        $env:PSModulePath = $root + [IO.Path]::PathSeparator + $env:PSModulePath
    }
    if (-not $ProfilePath) {
        Write-Warning 'No CurrentUserAllHosts profile path for this account; skipping the PSModules profile block.'
        return
    }

    $body = @(
        '# Modules from the private GitHub Packages feeds (PSModules package).'
        '# The folder is local to this machine, not OneDrive.'
        'if ($env:LOCALAPPDATA) {'
        "    `$scoopBucketFeedModules = Join-Path `$env:LOCALAPPDATA 'PowerShell\Modules'"
        "    if ((`$env:PSModulePath -split [IO.Path]::PathSeparator) -notcontains `$scoopBucketFeedModules) {"
        "        `$env:PSModulePath = `$scoopBucketFeedModules + [IO.Path]::PathSeparator + `$env:PSModulePath"
        '    }'
        '    Remove-Variable scoopBucketFeedModules'
        '}'
    )
    if ((Set-ProfileBlock -ProfilePath $ProfilePath -Name 'FeedPSModules' -Version 'v1' -Body $body) -eq 'Unbalanced') {
        Write-UnbalancedProfileBlockWarning -ProfilePath $ProfilePath -Name 'FeedPSModules'
    }
}
