#requires -Version 7.0
<#
.SYNOPSIS
    Install and start the Windows OpenSSH Server, so other machines can
    connect to this one over SSH -- or, with -Uninstall, stop accepting them.

.DESCRIPTION
    Opt-in (#584): it opens inbound TCP 22, so no bundle declares it and
    Install-Package '*' never adds it. Install it by name.

    Install brings the machine to this state, changing only what differs:
      1. The OpenSSH Server Windows feature (capability
         OpenSSH.Server~~~~0.0.1.0) is installed -- the same OpenSSH as the
         built-in client and ssh-agent.
      2. The sshd service starts automatically and is running. Its first
         start creates the host keys and C:\ProgramData\ssh\sshd_config.
      3. The 'OpenSSH-Server-In-TCP' firewall rule (TCP 22 inbound), which the
         feature creates, exists and is enabled. It is created as Microsoft's
         docs do when missing; its profiles are left as Windows sets them.
      4. An SSH session starts in PowerShell 7 (HKLM:\SOFTWARE\OpenSSH
         DefaultShell) when it is installed machine-wide, else in cmd.exe.

    Sign-in is left at the Windows default: a Windows account password or an
    SSH key. Keys for an administrator account go in
    C:\ProgramData\ssh\administrators_authorized_keys, not ~\.ssh.

    Every check reads without elevation, so a run on a machine that is
    already set up is a no-op from any shell (scoop update included). Only a
    change needs an elevated session; without one the run fails before
    changing anything and names what it would change.

    Install replaces a DefaultShell set to anything else.

    Uninstall closes port 22 again: it disables the firewall rule, sets sshd
    to Disabled, removes the DefaultShell this package set and, last, stops
    sshd -- last because stopping it can drop the SSH session the uninstall
    runs in. It leaves the Windows feature, host keys and sshd_config.

.PARAMETER Uninstall
    Stop accepting SSH connections instead of installing.

.EXAMPLE
    sudo scoop install MarkMichaelis/OpenSSHServer

.EXAMPLE
    .\OpenSSHServer.ps1 -Uninstall
#>
[CmdletBinding()]
param([switch]$Uninstall)

$script:CapabilityName = 'OpenSSH.Server~~~~0.0.1.0'
$script:ServiceName = 'sshd'
$script:FirewallRuleName = 'OpenSSH-Server-In-TCP'
$script:OpenSSHKey = 'HKLM:\SOFTWARE\OpenSSH'

$script:ChangeDescription = @{
    Capability         = 'add the OpenSSH Server Windows feature'
    StartType          = 'set the sshd service to start automatically'
    Start              = 'start the sshd service'
    FirewallRule       = "add the '$script:FirewallRuleName' firewall rule (TCP 22 inbound)"
    FirewallEnable     = "enable the '$script:FirewallRuleName' firewall rule"
    DefaultShell       = 'make PowerShell 7 the shell SSH sessions start in'
    Stop               = 'stop the sshd service'
    Disable            = 'set the sshd service to Disabled'
    FirewallDisable    = "disable the '$script:FirewallRuleName' firewall rule"
    RemoveDefaultShell = 'remove PowerShell 7 as the SSH default shell'
}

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

function Get-SshServerShellCandidate {
    <#
    .SYNOPSIS
        The pwsh.exe SSH sessions should start in: PowerShell 7 installed
        machine-wide, where PowerShellCore puts it. Not the Store's or a
        per-user copy, which sshd cannot start for every account.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')
}

function Get-SshServerShellPath {
    <#
    .SYNOPSIS
        The shell candidate when it is installed, else $null (sessions then
        use sshd's default, cmd.exe).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $candidate = Get-SshServerShellCandidate
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
    return $null
}

function Get-OpenSSHServerState {
    <#
    .SYNOPSIS
        What is on the machine now. Reads only what needs no elevation (the
        capability query does need it, so the sshd service stands in for it).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    $service = Get-Service -Name $script:ServiceName -ErrorAction SilentlyContinue
    $rule = Get-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction SilentlyContinue
    $shell = (Get-ItemProperty -Path $script:OpenSSHKey -Name DefaultShell -ErrorAction SilentlyContinue).DefaultShell
    return [pscustomobject]@{
        ServiceInstalled    = [bool]$service
        StartType           = if ($service) { [string]$service.StartType }
        Status              = if ($service) { [string]$service.Status }
        FirewallRule        = [bool]$rule
        # Enabled is the NetSecurity 'True'/'False' enum, not a [bool].
        FirewallRuleEnabled = [bool]$rule -and [string]$rule.Enabled -eq 'True'
        DefaultShell        = [string]$shell
    }
}

function Get-OpenSSHServerInstallChange {
    <#
    .SYNOPSIS
        The changes, in order, that install still has to make. Empty when the
        machine is already set up.
    .DESCRIPTION
        Without the sshd service only the feature (and the shell, which the
        feature does not touch) is planned: the service and firewall rule the
        feature creates are read again once it is in.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][object]$State,
        [AllowNull()][AllowEmptyString()][string]$ShellPath
    )
    $changes = [System.Collections.Generic.List[string]]::new()
    if (-not $State.ServiceInstalled) {
        $changes.Add('Capability')
    } else {
        if ($State.StartType -notin 'Automatic', 'AutomaticDelayedStart') { $changes.Add('StartType') }
        if ($State.Status -ne 'Running') { $changes.Add('Start') }
        if (-not $State.FirewallRule) { $changes.Add('FirewallRule') }
        elseif (-not $State.FirewallRuleEnabled) { $changes.Add('FirewallEnable') }
    }
    if ($ShellPath -and $State.DefaultShell -ne $ShellPath) { $changes.Add('DefaultShell') }
    return $changes.ToArray()
}

function Get-OpenSSHServerUninstallChange {
    <#
    .SYNOPSIS
        The changes, in order, that uninstall still has to make. Empty when
        nothing accepts SSH connections any more.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][object]$State,
        [AllowNull()][AllowEmptyString()][string]$ShellPath
    )
    # Stopping sshd can end the SSH session an uninstall runs in, and the
    # script with it. So everything that keeps port 22 shut across a reboot
    # goes first, and the stop goes last.
    $changes = [System.Collections.Generic.List[string]]::new()
    if ($State.FirewallRuleEnabled) { $changes.Add('FirewallDisable') }
    if ($State.ServiceInstalled -and $State.StartType -ne 'Disabled') { $changes.Add('Disable') }
    # Only the shell this package sets; one set by hand is the owner's.
    if ($ShellPath -and $State.DefaultShell -and $State.DefaultShell -eq $ShellPath) { $changes.Add('RemoveDefaultShell') }
    if ($State.ServiceInstalled -and $State.Status -ne 'Stopped') { $changes.Add('Stop') }
    return $changes.ToArray()
}

function Set-SshServerDefaultShell {
    <#
    .SYNOPSIS
        Point sshd's DefaultShell at the given shell.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)
    if (-not $PSCmdlet.ShouldProcess($script:OpenSSHKey, "Set DefaultShell to $Path")) { return }
    if (-not (Test-Path -Path $script:OpenSSHKey)) { New-Item -Path $script:OpenSSHKey -Force | Out-Null }
    New-ItemProperty -Path $script:OpenSSHKey -Name DefaultShell -Value $Path -PropertyType String -Force | Out-Null
}

function Remove-SshServerDefaultShell {
    <#
    .SYNOPSIS
        Remove sshd's DefaultShell, so sessions start in cmd.exe again.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param()
    if (-not $PSCmdlet.ShouldProcess($script:OpenSSHKey, 'Remove DefaultShell')) { return }
    Remove-ItemProperty -Path $script:OpenSSHKey -Name DefaultShell -ErrorAction SilentlyContinue
}

function Assert-ElevatedForChange {
    <#
    .SYNOPSIS
        Throw, naming the changes and the fix, when they need an elevated
        session this one is not.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Change,
        [Parameter(Mandatory)][string]$Command
    )
    if (Test-IsElevated) { return }
    $what = ($Change | ForEach-Object { $script:ChangeDescription[$_] }) -join '; '
    throw "OpenSSH Server: nothing was changed. It still has to $what -- and that takes an elevated (Run as administrator) PowerShell. Run it again from one, e.g. '$Command'."
}

function Install-OpenSSHServer {
    <#
    .SYNOPSIS
        Install, start and open the OpenSSH Server. Idempotent.
    #>
    [CmdletBinding()]
    param()
    $shell = Get-SshServerShellPath
    $changes = @(Get-OpenSSHServerInstallChange -State (Get-OpenSSHServerState) -ShellPath $shell)
    if ($changes.Count -eq 0) {
        Write-Host 'OpenSSH Server: already installed, running and open on TCP 22; nothing to change.'
        return
    }
    Assert-ElevatedForChange -Change $changes -Command 'sudo scoop install MarkMichaelis/OpenSSHServer'

    if ($changes -contains 'Capability') {
        Write-Host 'OpenSSH Server: adding the Windows feature (this can take a few minutes)...'
        $result = Add-WindowsCapability -Online -Name $script:CapabilityName -ErrorAction Stop
        $state = Get-OpenSSHServerState
        if (-not $state.ServiceInstalled) {
            $restart = if ($result.RestartNeeded) { ' Windows asks for a restart to finish adding it: restart, then' } else { '' }
            throw "OpenSSH Server: the Windows feature was added but there is no sshd service yet.$restart install this again."
        }
        $changes = @(Get-OpenSSHServerInstallChange -State $state -ShellPath $shell)
    }

    foreach ($change in $changes) {
        switch ($change) {
            'StartType'      { Set-Service -Name $script:ServiceName -StartupType Automatic -ErrorAction Stop }
            'Start'          { Start-Service -Name $script:ServiceName -ErrorAction Stop }
            'FirewallRule'   {
                New-NetFirewallRule -Name $script:FirewallRuleName -DisplayName 'OpenSSH Server (sshd)' -Enabled True `
                    -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 -ErrorAction Stop | Out-Null
            }
            'FirewallEnable' { Enable-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction Stop }
            'DefaultShell'   { Set-SshServerDefaultShell -Path $shell }
        }
        Write-Host "OpenSSH Server: $($script:ChangeDescription[$change])."
    }
    $sessionShell = if ($shell) { 'PowerShell 7' } else { 'cmd.exe (install PowerShellCore, then this again, for PowerShell 7)' }
    Write-Host "OpenSSH Server: ready. From another machine: ssh $env:USERNAME@$env:COMPUTERNAME -- sessions start in $sessionShell. Sign in with your Windows password or a key; an administrator account's keys go in $env:ProgramData\ssh\administrators_authorized_keys."
}

function Uninstall-OpenSSHServer {
    <#
    .SYNOPSIS
        Stop accepting SSH connections. Idempotent; a no-op when nothing is
        left to undo.
    #>
    [CmdletBinding()]
    param()
    $changes = @(Get-OpenSSHServerUninstallChange -State (Get-OpenSSHServerState) -ShellPath (Get-SshServerShellCandidate))
    if ($changes.Count -eq 0) {
        Write-Host 'OpenSSH Server: not accepting connections; nothing to undo.'
        return
    }
    Assert-ElevatedForChange -Change $changes -Command 'sudo scoop uninstall OpenSSHServer'

    foreach ($change in $changes) {
        switch ($change) {
            'Stop'               { Stop-Service -Name $script:ServiceName -Force -ErrorAction Stop }
            'Disable'            { Set-Service -Name $script:ServiceName -StartupType Disabled -ErrorAction Stop }
            'FirewallDisable'    { Disable-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction Stop }
            'RemoveDefaultShell' { Remove-SshServerDefaultShell }
        }
        Write-Host "OpenSSH Server: $($script:ChangeDescription[$change])."
    }
    Write-Host 'OpenSSH Server: no longer accepting connections. The Windows feature, host keys and sshd_config stay; install this again to turn it back on.'
}

# Main orchestration: runs only when invoked (not when dot-sourced by tests).
if ($MyInvocation.InvocationName -ne '.') {
    if ($Uninstall) { Uninstall-OpenSSHServer } else { Install-OpenSSHServer }
}
