# The daily update of the PSModules package's modules (#683).
#
#   Register-FeedPSModuleUpdateTask  -- ConfigScript: register a daily
#                                       scheduled task for this user.
#   Invoke-FeedPSModuleDailyUpdate   -- what the task runs, through
#                                       Scripts\Update-FeedPSModule.ps1.
#
# The task runs as the user, not elevated: the modules and the GitHub sign-in
# belong to the user. It calls Install-FeedPSModule, not Update-Package,
# because a process that is not elevated cannot refresh a bucket clone under
# C:\ProgramData\scoop. It reads the newest module list from GitHub instead,
# so a module added to the list still arrives.

$script:FeedPSModuleTaskPath = '\MarkMichaelis.ScoopBucket\'
$script:FeedPSModuleTaskTime = '08:00:00'
# Bump when a trigger, setting or principal below changes, so that the next
# install or update replaces a task registered by an older version.
$script:FeedPSModuleTaskVersion = 'v1'
$script:FeedPSModuleListUrl = 'https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/module/MarkMichaelis.ScoopBucket/FeedPSModules.json'
# The GitHub owners a downloaded list may install from. Add one here before
# FeedPSModules.json names a feed of another owner.
$script:FeedPSModuleOwners = 'IntelliTect-dev', 'IntelliTect', 'MarkMichaelis'
$script:FeedPSModuleMaxLogBytes = 1MB

function Test-FeedPSModuleTaskSupported { [bool]$IsWindows }

function Get-FeedPSModuleTaskName {
    <#
    .SYNOPSIS
        The task's name. It holds the user name, because each user of a
        machine has their own modules and needs their own task.
    #>
    "UpdatePSModules-$([Environment]::UserName)"
}

function Get-FeedPSModuleLogRoot {
    if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'MarkMichaelis.ScoopBucket\PSModules' }
}

function Get-FeedPSModuleScoopRoot {
    @($env:SCOOP, $(if ($env:ProgramData) { Join-Path $env:ProgramData 'scoop' }), $(if ($env:USERPROFILE) { Join-Path $env:USERPROFILE 'scoop' })) |
        Where-Object { $_ } | Select-Object -Unique
}

function Resolve-FeedPSModuleUpdateScript {
    <#
    .SYNOPSIS
        Scripts\Update-FeedPSModule.ps1 in the scoop bucket clone, or nothing.
        Never the copy beside this module: that can be a repository worktree,
        and the task would break when the worktree is removed.
    #>
    param([string[]]$ScoopRoot = (Get-FeedPSModuleScoopRoot))
    foreach ($root in $ScoopRoot) {
        $buckets = @(Get-ChildItem -LiteralPath (Join-Path $root 'buckets') -Directory -ErrorAction Ignore |
            Sort-Object { $_.Name -ne 'MarkMichaelis' }, Name)
        foreach ($bucket in $buckets) {
            $candidate = Join-Path $bucket.FullName 'module' 'MarkMichaelis.ScoopBucket' 'Scripts' 'Update-FeedPSModule.ps1'
            if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
        }
    }
}

function Resolve-FeedPSModulePwshPath {
    <#
    .SYNOPSIS
        A pwsh.exe path that survives PowerShell updates: the MSI location,
        else the Store's per-user alias, else the bare name.
    #>
    foreach ($path in "$env:ProgramFiles\PowerShell\7\pwsh.exe", "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe") {
        if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    }
    'pwsh.exe'
}

function New-FeedPSModuleTaskDefinition {
    <#
    .SYNOPSIS
        Build the task's action, trigger, settings and principal. Creates
        client-side objects only; registers nothing.
    #>
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][string]$ScriptPath)

    # conhost.exe --headless gives pwsh a console without a window; started
    # directly, pwsh flashes one before -WindowStyle Hidden applies (#662).
    # conhost always exits 0, so the log, not Last Run Result, shows a failure.
    $arguments = "--headless `"$(Resolve-FeedPSModulePwshPath)`" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptPath`""
    $trigger = New-ScheduledTaskTrigger -Daily -At $script:FeedPSModuleTaskTime
    # Without an offset, the time is local time on both sides of a DST change.
    $trigger.StartBoundary = (Get-Date).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) + "T$script:FeedPSModuleTaskTime"
    @{
        Action      = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument $arguments
        Trigger     = $trigger
        # StartWhenAvailable: a start missed while the machine was off or the
        # user was signed out happens at the next chance.
        Settings    = New-ScheduledTaskSettingsSet -StartWhenAvailable -RunOnlyIfNetworkAvailable -MultipleInstances IgnoreNew `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 30)
        Principal   = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
        Description = "Updates the PowerShell modules of the MarkMichaelis.ScoopBucket PSModules package every day. Log: %LOCALAPPDATA%\MarkMichaelis.ScoopBucket\PSModules\PSModules.log. ($script:FeedPSModuleTaskVersion)"
    }
}

function Register-FeedPSModuleUpdateTask {
    <#
    .SYNOPSIS
        Register a daily scheduled task that updates the PSModules modules.

    .DESCRIPTION
        Runs on every install and update of the PSModules package. The task
        runs as the current user, not elevated, every day at 08:00, or at the
        next chance after a missed start.

        Leaves the task alone when it is already right, and when the user has
        disabled it: disable the task to stop the daily update for good.

        Registers nothing under SYSTEM, or while no listed module is installed
        (a machine without access to the private feeds). Only warns when it
        cannot register the task, because the modules themselves installed.
    #>
    [CmdletBinding()]
    param(
        [string]$TaskName = (Get-FeedPSModuleTaskName),
        [string]$TaskPath = $script:FeedPSModuleTaskPath
    )

    if (-not (Test-FeedPSModuleTaskSupported) -or (Test-FeedPSModuleRunningAsSystem)) { return }
    if (-not (Test-FeedPSModuleInstalled)) {
        Write-Verbose 'No module from the private feeds is installed; not registering the daily update.'
        return
    }
    $scriptPath = Resolve-FeedPSModuleUpdateScript
    if (-not $scriptPath) {
        Write-Warning "PSModules: the scoop bucket clone has no Update-FeedPSModule.ps1, so the daily update is not registered. Run 'scoop update' (elevated when scoop is in C:\ProgramData\scoop), then 'Update-Package PSModules'."
        return
    }

    try {
        $definition = New-FeedPSModuleTaskDefinition -ScriptPath $scriptPath
        $existing = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Ignore
        if ($existing) {
            if ([string]$existing.State -eq 'Disabled') {
                Write-Verbose "The task '$TaskPath$TaskName' is disabled; leaving it alone."
                return
            }
            if ($existing.Description -eq $definition.Description -and
                @($existing.Actions)[0].Execute -eq $definition.Action.Execute -and
                @($existing.Actions)[0].Arguments -eq $definition.Action.Arguments) {
                return
            }
        }
        Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Force -ErrorAction Stop @definition | Out-Null
        Write-Host "Registered the task '$TaskPath$TaskName': updates the PSModules modules every day."
    } catch {
        Write-Warning "PSModules: could not register the daily update task '$TaskPath$TaskName' ($($_.Exception.Message)). If an elevated window created it, run 'Update-Package PSModules' once from an elevated window."
    }
}

function Test-FeedPSModuleList {
    <#
    .SYNOPSIS
        Whether a downloaded module list is safe to use: the expected shape,
        plain module names (they become folder names), and only GitHub
        Packages feeds of a known owner (each feed is sent the GitHub token).
        A feed is named after its owner, so a list cannot repoint another
        repository registration such as PSGallery.
    #>
    [OutputType([bool])]
    param([AllowNull()][object]$List)
    $feeds = @($List.feeds | Where-Object { $_ })
    $modules = @($List.modules | Where-Object { $_ })
    if (-not $feeds -or -not $modules) { return $false }
    foreach ($feed in $feeds) {
        if ($feed.name -isnot [string] -or $feed.url -isnot [string] -or
            $script:FeedPSModuleOwners -notcontains $feed.name -or
            $feed.url -ne "https://nuget.pkg.github.com/$($feed.name)/index.json") { return $false }
    }
    foreach ($module in $modules) {
        if ([string]$module.name -notmatch '^\w[\w-]*(\.[\w-]+)*\z' -or $feeds.name -notcontains $module.feed) { return $false }
    }
    return $true
}

function Save-FeedPSModuleLatestList {
    <#
    .SYNOPSIS
        Download the newest module list and return its path. Returns the
        bucket clone's copy, with a warning, when that fails.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Folder)
    $path = Join-Path $Folder 'FeedPSModules.json'
    try {
        Invoke-WebRequest -Uri $script:FeedPSModuleListUrl -OutFile $path -TimeoutSec 60 -ErrorAction Stop
        if (-not (Test-FeedPSModuleList (Get-Content -LiteralPath $path -Raw | ConvertFrom-Json))) {
            throw 'the downloaded list is not valid'
        }
        return $path
    } catch {
        Write-Warning "Could not get the newest module list ($($_.Exception.Message)); using the bucket clone's copy."
        return $script:FeedPSModuleListPath
    }
}

function Invoke-FeedPSModuleDailyUpdate {
    <#
    .SYNOPSIS
        Update the modules with the newest module list, and log the run.
        Returns the exit code: 0, or 1 when the update failed.
    .PARAMETER LaunchedBy
        The process that launched this run. When it is the task's console
        host, the run ends when that process does (#713).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$LogRoot = (Get-FeedPSModuleLogRoot),
        [AllowNull()][object]$LaunchedBy
    )

    # Logging is best effort: a log another program holds must not stop the update.
    New-Item -ItemType Directory -Path $LogRoot -Force -ErrorAction Ignore | Out-Null
    $log = Join-Path $LogRoot 'PSModules.log'
    $item = Get-Item -LiteralPath $log -ErrorAction Ignore
    if ($item -and $item.Length -gt $script:FeedPSModuleMaxLogBytes) { Move-Item -LiteralPath $log -Destination "$log.1" -Force -ErrorAction Ignore }
    $write = {
        param([string]$Text)
        try { Add-Content -LiteralPath $log -Value ('{0:yyyy-MM-dd HH:mm:ss} {1}' -f (Get-Date), $Text) } catch { Write-Verbose $_ }
    }

    $launcher = Get-FeedPSModuleLauncherToWatch -Parent $LaunchedBy
    if ($launcher -and $launcher.HasExited) {
        & $write "ERROR: the scheduled task was ended (its console host, pid $($launcher.Id), exited) before the run started; nothing was done."
        $statusPath = Get-FeedPSModuleStatusPath
        if ($statusPath) { Write-FeedPSModuleStatus -Path $statusPath -Result failed -Message 'The scheduled task was ended before the update started.' -Log $log }
        return 1
    }

    & $write 'Checking the feeds.'
    $exitCode = 0
    $watch = $null
    try {
        if ($launcher) {
            # Without the watch the update still works; it only outlives an ended task.
            try { $watch = Start-FeedPSModuleLauncherWatch -Launcher $launcher -Log $log }
            catch { & $write "WARNING: could not watch the task's console host: $($_.Exception.Message)" }
        }
        & {
            $listPath = Save-FeedPSModuleLatestList -Folder $LogRoot
            $keptMessage = if ($listPath -eq $script:FeedPSModuleListPath) { "Could not get the newest module list; used the bucket clone's copy." }
            Invoke-FeedPSModuleRun -ListPath $listPath -KeptMessage $keptMessage -Log $log
        } *>&1 | ForEach-Object {
            if ($_ -is [Management.Automation.WarningRecord]) { & $write "WARNING: $($_.Message)" }
            else { & $write ([string]$_) }
        }
    } catch {
        & $write "ERROR: $($_.Exception.Message)"
        $exitCode = 1
    } finally {
        # The run is over: the watch must not outlive it.
        if ($watch) { $watch | Remove-Job -Force -ErrorAction SilentlyContinue }
    }
    & $write "Finished (exit $exitCode)."
    return $exitCode
}
