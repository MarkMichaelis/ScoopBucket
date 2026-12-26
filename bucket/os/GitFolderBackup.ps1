#requires -Version 7.0
<#
.SYNOPSIS
    Register (or remove) a daily scheduled task that uploads the Git folder to
    Backup/Git/<computer name> in Dropbox.

.DESCRIPTION
    Protects work that is not pushed yet: uncommitted files, stashes and local
    branches (#741).

    rclone uploads straight to Dropbox, through its own sign-in: the rclone
    remote "dropbox". The Dropbox app takes no part, so the backup needs no
    synced folder and no space on this computer (#749).

    The task runs `rclone sync --backup-dir`, one way. A file that was deleted
    or changed in the Git folder moves to Backup/Git/<computer name>-replaced,
    which keeps the newest such version of each file. A plain `rclone copy`
    would leave deleted files in place, and old files in .git make a restored
    repository wrong: an old branch file wins over packed-refs.

    GitFolderBackup.filter.txt lists what is left out. Browser profiles are
    left out too, because they hold live sign-ins: any folder with a
    "Local State" (Chromium) or "cookies.sqlite" (Firefox) file.

    The task runs as the current user, not elevated, every day at 03:00 or at
    the next chance after a missed start, and only while the user is signed
    in. conhost.exe --headless gives rclone a console without a window (#662).
    conhost always exits 0, so the log, not Last Run Result, shows a failure.
    Ending the task ends only conhost; to stop a copy, stop rclone.exe.

    The filter is copied to %LOCALAPPDATA%, so the task does not depend on
    where this script ran from.

    Idempotent. Leaves the task disabled when the user disabled it.
    Uninstalling removes the task and keeps the backup and the log.

.PARAMETER Uninstall
    Remove the task instead of installing it.

.PARAMETER TaskName
    Scheduled task name. Tests pass a throwaway name.

.PARAMETER TaskPath
    Scheduled task folder.

.PARAMETER InstallRoot
    Folder for the filter and the log.

.EXAMPLE
    scoop install MarkMichaelis/GitFolderBackup

.EXAMPLE
    .\GitFolderBackup.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [string]$TaskName = 'GitFolderBackup',
    [string]$TaskPath = '\MarkMichaelis.ScoopBucket\',
    [string]$InstallRoot = (Join-Path $env:LOCALAPPDATA 'MarkMichaelis.ScoopBucket\GitFolderBackup')
)

$ErrorActionPreference = 'Stop'

function Find-GitFolder {
    <#
    .SYNOPSIS
        The first candidate folder that holds a Git repository, or nothing.
    #>
    [OutputType([string])]
    param([string[]]$Candidate = @('D:\Git', 'C:\Git'))
    foreach ($folder in $Candidate) {
        # On a drive that does not exist, Get-ChildItem has no -Directory and throws.
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        $repository = Get-ChildItem -LiteralPath $folder -Directory -ErrorAction Ignore |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') } |
            Select-Object -First 1
        if ($repository) { return $folder }
    }
}

function Find-Rclone {
    <#
    .SYNOPSIS
        A path to rclone.exe that survives an rclone update, or nothing: the
        winget link, else the command on PATH.
    #>
    [OutputType([string])]
    param([string[]]$Candidate = @("$env:ProgramFiles\WinGet\Links\rclone.exe", "$env:LOCALAPPDATA\Microsoft\WinGet\Links\rclone.exe"))
    foreach ($path in $Candidate) {
        if (Test-Path -LiteralPath $path) { return $path }
    }
    (Get-Command -Name rclone -CommandType Application -ErrorAction Ignore | Select-Object -First 1).Source
}

function Assert-DropboxRemote {
    <#
    .SYNOPSIS
        Throw, naming the command that signs in, unless rclone can reach
        Dropbox. Never waits for input.
    #>
    param([Parameter(Mandatory)][string]$RclonePath)
    $output = & $RclonePath about 'dropbox:' --ask-password=false --retries 1 --low-level-retries 1 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw @"
Git folder backup: rclone cannot reach Dropbox: $($output | Select-Object -Last 1)
If rclone is not signed in to Dropbox on this computer yet, run the next command, approve rclone in the browser, then install this again:
rclone config create dropbox dropbox --no-output
If the sign-in no longer works, run: rclone config reconnect dropbox:
"@
    }
}

function Get-GitFolderBackupArgument {
    <#
    .SYNOPSIS
        The rclone arguments of one backup run.
    #>
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$FilterPath,
        [Parameter(Mandatory)][string]$LogPath
    )
    @(
        'sync', $Source, $Destination
        '--backup-dir', "$Destination-replaced"
        '--filter-from', $FilterPath
        '--exclude-if-present', 'Local State'
        '--exclude-if-present', 'cookies.sqlite'
        '--ignore-case'
        '--skip-links'
        # Dropbox takes the files of all transfers as one batch, so more of them
        # make many small files faster.
        '--transfers', '16'
        # Measured with 16,000 folders: without this limit Dropbox answered "too
        # many requests", and each time rclone waited 5 minutes. With it, never.
        '--tpslimit', '12'
        # Fail instead of asking for a password that nobody can type.
        '--ask-password=false'
        # Ending the task does not end rclone, so rclone must stop by itself
        # before the task's time limit. The next run copies the rest.
        '--max-duration', '11h'
        '--log-file', $LogPath
        '--log-file-max-size', '1M'
        '--log-file-max-backups', '1'
        # One summary line an hour and one at the end, beside the errors.
        '--stats', '1h', '--stats-one-line', '--stats-log-level', 'NOTICE'
    )
}

function New-GitFolderBackupTaskDefinition {
    <#
    .SYNOPSIS
        Build the task's action, trigger, settings and principal. Registers
        nothing.
    #>
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$RclonePath,
        [Parameter(Mandatory)][string[]]$RcloneArgument
    )
    # No value ends in '\', which would escape the closing quote.
    $quoted = @($RclonePath) + $RcloneArgument | ForEach-Object { if ($_ -match '\s') { "`"$_`"" } else { $_ } }
    $trigger = New-ScheduledTaskTrigger -Daily -At '03:00'
    # Without an offset, the time is local time on both sides of a DST change.
    $trigger.StartBoundary = (Get-Date).ToString('yyyy-MM-dd', [cultureinfo]::InvariantCulture) + 'T03:00:00'
    @{
        Action      = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument "--headless $($quoted -join ' ')"
        Trigger     = $trigger
        # 12 hours: the first copy can be tens of gigabytes.
        Settings    = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew `
            -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 12)
        Principal   = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited
        Description = 'Uploads the Git folder to Dropbox every day. Managed by the GitFolderBackup package of MarkMichaelis.ScoopBucket.'
    }
}

function Install-GitFolderBackup {
    <#
    .SYNOPSIS
        Stage the filter and register (or update in place) the task.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$TaskPath,
        [Parameter(Mandatory)][string]$InstallRoot,
        [string]$ComputerName = $env:COMPUTERNAME
    )

    $source = Find-GitFolder
    if (-not $source) { throw 'Git folder backup: neither D:\Git nor C:\Git holds a Git repository, so there is nothing to back up.' }
    $rclone = Find-Rclone
    if (-not $rclone) { throw "Git folder backup: rclone is not installed. Run 'Install-Package rclone', then install this again." }
    Assert-DropboxRemote -RclonePath $rclone

    New-Item -ItemType Directory -Path $InstallRoot -Force | Out-Null
    $filter = Join-Path $InstallRoot 'GitFolderBackup.filter.txt'
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'GitFolderBackup.filter.txt') -Destination $filter -Force

    $destination = "dropbox:Backup/Git/$ComputerName"
    $log = Join-Path $InstallRoot 'GitFolderBackup.log'
    $definition = New-GitFolderBackupTaskDefinition -RclonePath $rclone -RcloneArgument (
        Get-GitFolderBackupArgument -Source $source -Destination $destination -FilterPath $filter -LogPath $log)

    $existing = Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Ignore
    # Registering again would turn a task back on that the user disabled.
    if ($existing -and [string]$existing.State -eq 'Disabled') { $definition.Settings.Enabled = $false }
    Register-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Force @definition | Out-Null
    Write-Host "Registered the task '$TaskPath$TaskName': uploads $source to $destination every day at 03:00. Log: $log"
}

function Uninstall-GitFolderBackup {
    <#
    .SYNOPSIS
        Remove the task. No-op when it is already gone.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TaskName,
        [Parameter(Mandatory)][string]$TaskPath
    )
    if (Get-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -ErrorAction Ignore) {
        Unregister-ScheduledTask -TaskName $TaskName -TaskPath $TaskPath -Confirm:$false
        Write-Host "Removed the task '$TaskPath$TaskName'. The backup is still there."
    }
}

# Runs only when invoked, not when dot-sourced by tests.
if ($MyInvocation.InvocationName -ne '.') {
    if ($Uninstall) {
        Uninstall-GitFolderBackup -TaskName $TaskName -TaskPath $TaskPath
    } else {
        Install-GitFolderBackup -TaskName $TaskName -TaskPath $TaskPath -InstallRoot $InstallRoot
    }
}
