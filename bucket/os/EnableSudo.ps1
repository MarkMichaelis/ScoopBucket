#requires -Version 7.0
<#
.SYNOPSIS
    Turn on Windows sudo in inline mode, so `sudo <command>` runs elevated in
    the same window.

.DESCRIPTION
    Windows 11 ships sudo.exe (24H2 and later) but leaves it off, so the
    bucket's own 'sudo scoop install ...' advice failed with "Sudo is disabled
    on this machine" (#590).

    When sudo is off, install turns it on in inline mode -- `sudo config
    --enable normal`, stored as HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo
    Enabled = 3. When it is already on, in any mode, it changes nothing: a
    new-window or input-disabled mode was chosen on purpose. The check reads
    without elevation, so a run on a machine that is already set up is a no-op
    from any shell (scoop update included). A change needs an elevated
    session; without one the run fails before changing anything.

    On a Windows build without sudo.exe it skips with a note rather than
    failing the OS Base bundle.

    sudo.exe enforces any Group Policy cap on the mode; a capped machine fails
    here with sudo's own message.

.EXAMPLE
    scoop install MarkMichaelis/EnableSudo    # from a Run as administrator window
#>
[CmdletBinding()]
param()

$script:SudoKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo'
# sudo.exe's SudoMode: 0 Disabled, 1 ForceNewWindow, 2 DisableInput, 3 Normal.
$script:InlineMode = 3

function Test-IsElevated {
    <#
    .SYNOPSIS
        Whether this session holds an elevated (administrator) token.
        Wrapped so tests can mock it.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-SudoPath {
    <#
    .SYNOPSIS
        The inbox sudo.exe when this Windows build ships it, else $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $path = Join-Path $env:SystemRoot 'System32\sudo.exe'
    if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
    return $null
}

function Get-SudoMode {
    <#
    .SYNOPSIS
        The configured sudo mode; 0 (disabled) when it was never set, as
        sudo.exe itself reads a missing value.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()
    $value = (Get-ItemProperty -Path $script:SudoKey -Name Enabled -ErrorAction SilentlyContinue).Enabled
    if ($null -eq $value) { return 0 }
    return [int]$value
}

function Invoke-SudoConfig {
    <#
    .SYNOPSIS
        Run `sudo config --enable <mode>`. Wrapped so tests can mock it; the
        caller reads $LASTEXITCODE.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Mode
    )
    & $Path config --enable $Mode
}

function Install-EnableSudo {
    <#
    .SYNOPSIS
        Turn on sudo in inline mode. Idempotent.
    #>
    [CmdletBinding()]
    param()
    $sudo = Get-SudoPath
    if (-not $sudo) {
        Write-Host 'EnableSudo: this Windows build has no sudo.exe (it ships with Windows 11 24H2 and later); nothing to do.'
        return
    }
    $mode = Get-SudoMode
    if ($mode -ne 0) {
        Write-Host "EnableSudo: sudo is already on (mode $mode); nothing to change."
        return
    }
    if (-not (Test-IsElevated)) {
        # Not 'sudo scoop install': sudo is what is still off.
        throw "EnableSudo: nothing was changed. Turning sudo on takes an elevated PowerShell: open one with Run as administrator, then run 'scoop install MarkMichaelis/EnableSudo' again."
    }

    Invoke-SudoConfig -Path $sudo -Mode 'normal'
    if ($LASTEXITCODE -ne 0) {
        throw "EnableSudo: 'sudo config --enable normal' failed (exit code $LASTEXITCODE); see its message above. A Group Policy can cap or turn off sudo."
    }
    if ((Get-SudoMode) -ne $script:InlineMode) {
        throw "EnableSudo: 'sudo config --enable normal' succeeded, but sudo is still not inline (Enabled is $(Get-SudoMode), not $script:InlineMode)."
    }
    Write-Host 'EnableSudo: sudo is on, inline: `sudo <command>` now runs elevated in the same window.'
}

# Main orchestration: runs only when invoked (not when dot-sourced by tests).
if ($MyInvocation.InvocationName -ne '.') {
    Install-EnableSudo
}
