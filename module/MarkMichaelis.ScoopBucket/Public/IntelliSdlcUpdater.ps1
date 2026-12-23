# Hooks for the IntelliSDLC.ai package in AIAgents (#715).
#
# IntelliSDLC.ai keeps the shared working rules current on a PC through its own
# updater, a per-user scheduled task. This package only installs that updater:
# afterwards the updater keeps itself current. Nothing in IntelliSDLC.ai
# depends on this bucket.
#
#   Install-IntelliSdlcUpdater      -- CustomInstallScript.
#   Test-IntelliSdlcUpdaterPackage  -- VerifyScript.

function Test-IntelliSdlcUpdaterInstalled {
    <#
    .SYNOPSIS
        Whether this user has the updater: its scheduled task and its script,
        the two signs its documentation names.
    #>
    [OutputType([bool])]
    param()
    if (-not $env:LOCALAPPDATA) { return $false }
    if (-not (Test-Path -LiteralPath (Join-Path $env:LOCALAPPDATA 'IntelliSDLC.ai' 'Update-IntelliSDLC.ps1') -PathType Leaf)) { return $false }
    return [bool](Get-ScheduledTask -TaskPath '\IntelliSDLC\' -TaskName 'Update' -ErrorAction Ignore)
}

function Test-SignedInOnDesktop {
    <#
    .SYNOPSIS
        Whether the current account has a desktop session: an explorer.exe of
        its own. False over SSH with nobody signed in, and in a window that
        was elevated as another account. Needs elevation.
    #>
    [OutputType([bool])]
    param()
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    return [bool](Get-Process -Name explorer -IncludeUserName -ErrorAction Ignore | Where-Object UserName -eq $user)
}

function Get-IntelliSdlcUpdaterInstallScript {
    Join-Path (Split-Path -Parent $PSScriptRoot) 'Scripts' 'Install-IntelliSdlcUpdater.ps1'
}

function Get-IntelliSdlcUpdaterSkipReason {
    <#
    .SYNOPSIS
        Why the updater cannot be installed here now, or nothing.
    #>
    [OutputType([string])]
    param()
    if ([Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
        return 'it installs per user, and this is the SYSTEM account'
    }
    $missing = @(
        if (-not (Get-Command git -CommandType Application -ErrorAction Ignore)) { 'git' }
        if ($PSVersionTable.PSVersion -lt [version]'7.5') { 'PowerShell 7.5 or later' }
        if (-not (Get-Command claude -CommandType Application, ExternalScript -ErrorAction Ignore)) { 'Claude Code' }
    )
    if ($missing) { return "this PC does not have $($missing -join ', ')" }
    if ((Test-IsElevated) -and -not (Test-SignedInOnDesktop)) {
        return 'this window is elevated, and its account is not signed in on the desktop (use a normal PowerShell window)'
    }
}

function Test-IntelliSdlcUpdaterPackage {
    <#
    .SYNOPSIS
        The package's VerifyScript: true when the updater is installed, or
        when Install-IntelliSdlcUpdater skips on purpose, so that a PC without
        Claude Code does not fail on every bucket update.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    return (Test-IntelliSdlcUpdaterInstalled) -or [bool](Get-IntelliSdlcUpdaterSkipReason)
}

function Install-IntelliSdlcUpdater {
    <#
    .SYNOPSIS
        Install the IntelliSDLC.ai machine updater for the signed-in user.

    .DESCRIPTION
        Runs the updater's supported unattended install
        (Scripts\Install-IntelliSdlcUpdater.ps1) without elevation: from an
        elevated window it goes through a temporary task of the same user.
        Does nothing when the updater is already installed, because it keeps
        itself current.

        Skips with a warning when git, PowerShell 7.5 or Claude Code is
        missing, under SYSTEM, and in an elevated window whose account is not
        signed in on the desktop. The next update tries again. Throws when the
        install fails, unless it still registered the updater's task.
    #>
    [CmdletBinding()]
    param()

    if (Test-IntelliSdlcUpdaterInstalled) {
        Write-Verbose 'The IntelliSDLC.ai updater is installed; it keeps itself current.'
        return
    }
    $skip = Get-IntelliSdlcUpdaterSkipReason
    if ($skip) {
        Write-Warning "IntelliSDLC.ai: not installed, because $skip. Once that is fixed, run 'Install-Package IntelliSDLC.ai'; a bucket update also tries again."
        return
    }

    $pwsh = (Get-Process -Id $PID).Path
    $arguments = '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', (Get-IntelliSdlcUpdaterInstallScript)
    Write-Host 'Installing the IntelliSDLC.ai updater; this can take a few minutes.'
    if (Test-IsElevated) {
        # The clone, the settings and the scheduled task must belong to the
        # user at their normal level, or later runs cannot change them.
        $run = Invoke-AsSignedInUser -FilePath $pwsh -ArgumentList $arguments -TimeoutSeconds 900
        if (-not $run.Ran) { throw "IntelliSDLC.ai: the install did not run without elevation: $($run.Reason)" }
        $exitCode = $run.ExitCode
        $output = $run.Output
    } else {
        # As text: Out-String on its own can print each line of the error stream
        # as a whole error record, which hides the reason.
        $output = & $pwsh @arguments 2>&1 | ForEach-Object { "$_" } | Out-String
        $exitCode = $LASTEXITCODE
    }
    if ($output) { Write-Verbose $output }
    if ($exitCode -ne 0) {
        $problem = "IntelliSDLC.ai: the install exited $exitCode.$(Get-CapturedOutputTail $output)"
        # The updater registers its task even when one of its steps fails, and
        # the task tries those steps again.
        if (-not (Test-IntelliSdlcUpdaterInstalled)) { throw $problem }
        Write-Warning "$problem Its scheduled task is registered and tries again."
    }
}
