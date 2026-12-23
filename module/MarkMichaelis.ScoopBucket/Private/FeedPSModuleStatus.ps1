# The PSModules status file (#714):
# %LOCALAPPDATA%\MachineUpdaters\psmodules.json, written after every module
# update, so that a check at the start of a Claude Code session can name an
# update that failed or stopped running. The format is a contract:
# https://github.com/IntelliTect-Samples/IntelliSDLC.ai/blob/deployed/docs/updater-status.md

function Get-FeedPSModuleStatusPath {
    if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'MachineUpdaters' 'psmodules.json' }
}

function Write-FeedPSModuleStatus {
    <#
    .SYNOPSIS
        Write the status file, or do nothing when that fails: the update
        matters more than the report.
    .DESCRIPTION
        'ok' sets lastSuccess to now; any other result keeps the one in the
        existing file. The file is replaced in one step, so a reader never
        sees half of it. Calls no other function of this module, because
        Start-FeedPSModuleLauncherWatch runs it in a separate runspace.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][ValidateSet('ok', 'kept', 'failed')][string]$Result,
        [string]$Message,
        [string]$Log
    )
    $temporary = "$Path.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        $format = { param([datetime]$Time) $Time.ToUniversalTime().ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", [cultureinfo]::InvariantCulture) }
        $now = & $format ([datetime]::UtcNow)
        $lastSuccess = $null
        if ($Result -eq 'ok') {
            $lastSuccess = $now
        } else {
            try {
                # ConvertFrom-Json turns an ISO 8601 time into a datetime.
                $previous = (Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json).lastSuccess
                if ($previous -is [datetime]) { $lastSuccess = & $format $previous }
            } catch { Write-Verbose "No earlier status to read: $($_.Exception.Message)" }
        }
        # One line, and no URL query or user name: either can carry a secret.
        $text = ($Message -replace '(https?://)[^/\s@]+@', '$1' -replace '(https?://[^\s?''"]+)\?[^\s''"]*', '$1' -replace '\s+', ' ').Trim()
        if ($text.Length -gt 300) { $text = $text.Substring(0, 297) + '...' }

        $status = [ordered]@{
            schema          = 1
            name            = 'PowerShell modules'
            result          = $Result
            lastAttempt     = $now
            lastSuccess     = $lastSuccess
            staleAfterHours = 48
        }
        if ($text) { $status.message = $text }
        if ($Log) { $status.log = $Log }
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force -ErrorAction Stop | Out-Null
        [IO.File]::WriteAllText($temporary, ($status | ConvertTo-Json))
        [IO.File]::Move($temporary, $Path, $true)
    } catch {
        Write-Verbose "Could not write the status file '$Path': $($_.Exception.Message)"
        Remove-Item -LiteralPath $temporary -Force -ErrorAction Ignore
    }
}

function Test-FeedPSModuleTaskDisabled {
    <#
    .SYNOPSIS
        Whether the user turned the daily update off by disabling its task.
        False when there is no task yet, or when it cannot be read.
    #>
    [OutputType([bool])]
    param()
    if (-not (Test-FeedPSModuleTaskSupported)) { return $false }
    try {
        $task = Get-ScheduledTask -TaskName (Get-FeedPSModuleTaskName) -TaskPath $script:FeedPSModuleTaskPath -ErrorAction Ignore
        return [string]$task.State -eq 'Disabled'
    } catch { return $false }
}

function Invoke-FeedPSModuleRun {
    <#
    .SYNOPSIS
        Install or update the modules, then record the result in the status
        file. Rethrows a failure.
    .DESCRIPTION
        Removes the file instead when nothing should be reported: the user
        disabled the daily task, or this machine has no access to the feeds
        and no module from them. Leaves the file alone under SYSTEM, and when
        ModulesRoot is not the user's own module folder.
    .PARAMETER KeptMessage
        Why this run works from an older module list. An otherwise good run is
        then 'kept', not 'ok'.
    .PARAMETER Log
        The log of this run, when it has one.
    #>
    [CmdletBinding()]
    param(
        [string]$ModulesRoot = (Get-FeedPSModuleDefaultRoot),
        [string]$ListPath = $script:FeedPSModuleListPath,
        [string]$KeptMessage,
        [string]$Log
    )
    $statusPath = if ($ModulesRoot -eq (Get-FeedPSModuleDefaultRoot)) { Get-FeedPSModuleStatusPath }
    $result = 'failed'; $message = ''
    try {
        $outcome = @(Invoke-FeedPSModuleInstall -ModulesRoot $ModulesRoot -ListPath $ListPath)[-1]
        $result = $outcome.Result
        $message = $outcome.Message
        if ($KeptMessage -and $result -in 'ok', 'kept') {
            $result = 'kept'
            $message = "$KeptMessage $message"
        }
    } catch {
        $message = $_.Exception.Message
        throw
    } finally {
        if ($statusPath -and $result -ne 'skipped') {
            if ($result -eq 'noAccess' -or (Test-FeedPSModuleTaskDisabled)) {
                Remove-Item -LiteralPath $statusPath -Force -ErrorAction Ignore
            } else {
                Write-FeedPSModuleStatus -Path $statusPath -Result $result -Message $message -Log $Log
            }
        }
    }
}
