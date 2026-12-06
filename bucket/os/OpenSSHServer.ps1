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
         built-in client and ssh-agent. It is added with dism.exe, which
         works from any shell; Add-WindowsCapability can fail under
         PowerShell 7 with "Class not registered" (#611). dism's exit code
         3010 (added, restart pending) counts as success.
      2. The sshd service starts automatically and is running. Its first
         start creates the host keys and C:\ProgramData\ssh\sshd_config.
      3. The 'OpenSSH-Server-In-TCP' firewall rule (TCP 22 inbound), which the
         feature creates, exists and is enabled. It is created as Microsoft's
         docs do when missing; its profiles are left as Windows sets them.
         With -RemoteAddress it accepts connections only from that range.
      4. An SSH session starts in PowerShell 7 (HKLM:\SOFTWARE\OpenSSH
         DefaultShell) when it is installed machine-wide, else in cmd.exe.

    Sign-in is left at the Windows default: a Windows account password or an
    SSH key. Keys for an administrator account go in
    C:\ProgramData\ssh\administrators_authorized_keys, not ~\.ssh.

    A work (Entra ID / Azure AD) account cannot sign in with a key: Windows
    OpenSSH does not support it (PowerShell/Win32-OpenSSH#1787). Sign in as a
    local account, or one linked to a personal Microsoft account, instead --
    SshOwnerAccess sets that up across the owner's PCs.

    The Windows PowerShell module folder is added to this session's module
    path when it is missing, so the firewall cmdlets load under PowerShell 7
    on a PC whose PSModulePath was replaced (#611).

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

.PARAMETER RemoteAddress
    Accept connections only from these addresses or ranges, such as
    Tailscale's 100.64.0.0/10. Without it, a run keeps whatever range the
    firewall rule already has (every address, for a new rule). scoop cannot
    pass it, so run this script directly, elevated, to set it.

.EXAMPLE
    sudo scoop install MarkMichaelis/OpenSSHServer

.EXAMPLE
    & "$(scoop prefix OpenSSHServer)\OpenSSHServer.ps1" -RemoteAddress 100.64.0.0/10

.EXAMPLE
    .\OpenSSHServer.ps1 -Uninstall
#>
[CmdletBinding()]
param(
    [switch]$Uninstall,
    [string[]]$RemoteAddress
)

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
    FirewallScope      = "limit the '$script:FirewallRuleName' firewall rule to the requested addresses"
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

function Add-WindowsPowerShellModulePath {
    <#
    .SYNOPSIS
        Put the Windows PowerShell module folder on this session's module
        path when it is missing, so NetSecurity (Get-NetFirewallRule) loads
        under PowerShell 7 (#611).
    #>
    [CmdletBinding()]
    param()
    $folder = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules'
    $paths = @($env:PSModulePath -split ';' | Where-Object { $_ })
    if ($paths | Where-Object { $_.TrimEnd('\') -ieq $folder }) { return }
    $env:PSModulePath = (@($paths) + $folder) -join ';'
}

function Invoke-DismAddCapability {
    <#
    .SYNOPSIS
        Add a Windows capability with dism.exe and return its exit code.
        Wrapped so tests can stub it.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$Name)
    & (Join-Path $env:SystemRoot 'System32\dism.exe') /Online /Add-Capability "/CapabilityName:$Name" /NoRestart /English | Out-Host
    return $LASTEXITCODE
}

function ConvertTo-FirewallAddress {
    <#
    .SYNOPSIS
        An address as the firewall reads it back: an IPv4 prefix
        (100.64.0.0/10) becomes address/mask (100.64.0.0/255.192.0.0);
        anything else is returned as given.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Address)
    if ($Address -match '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$' -and [int]$Matches[2] -le 32) {
        $bits = [int]$Matches[2]
        # A single address reads back without a prefix.
        if ($bits -eq 32) { return $Matches[1] }
        $mask = if ($bits -eq 0) { [uint32]0 } else { [uint32]::MaxValue -shl (32 - $bits) }
        $bytes = [BitConverter]::GetBytes($mask)
        [Array]::Reverse($bytes)
        return "$($Matches[1])/$([System.Net.IPAddress]::new($bytes))"
    }
    return $Address
}

function Get-FirewallRuleRemoteAddress {
    <#
    .SYNOPSIS
        The remote addresses a firewall rule accepts ('Any' for all).
        Wrapped so tests can mock it: the address filter binds only to a
        real CIM rule.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][object]$Rule)
    return @(($Rule | Get-NetFirewallAddressFilter -ErrorAction SilentlyContinue).RemoteAddress)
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
    $remote = if ($rule) { @(Get-FirewallRuleRemoteAddress -Rule $rule) } else { @() }
    $shell = (Get-ItemProperty -Path $script:OpenSSHKey -Name DefaultShell -ErrorAction SilentlyContinue).DefaultShell
    return [pscustomobject]@{
        ServiceInstalled    = [bool]$service
        StartType           = if ($service) { [string]$service.StartType }
        Status              = if ($service) { [string]$service.Status }
        FirewallRule        = [bool]$rule
        # Enabled is the NetSecurity 'True'/'False' enum, not a [bool].
        FirewallRuleEnabled = [bool]$rule -and [string]$rule.Enabled -eq 'True'
        DefaultShell        = [string]$shell
        RemoteAddress       = [string[]]$remote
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
        [AllowNull()][AllowEmptyString()][string]$ShellPath,
        [string[]]$RemoteAddress
    )
    $changes = [System.Collections.Generic.List[string]]::new()
    if (-not $State.ServiceInstalled) {
        $changes.Add('Capability')
    } else {
        if ($State.StartType -notin 'Automatic', 'AutomaticDelayedStart') { $changes.Add('StartType') }
        if ($State.Status -ne 'Running') { $changes.Add('Start') }
        if (-not $State.FirewallRule) { $changes.Add('FirewallRule') }
        elseif (-not $State.FirewallRuleEnabled) { $changes.Add('FirewallEnable') }
        if ($State.FirewallRule -and $RemoteAddress) {
            $want = @($RemoteAddress | ForEach-Object { (ConvertTo-FirewallAddress $_).ToLowerInvariant() } | Sort-Object -Unique)
            $have = @($State.RemoteAddress | ForEach-Object { ([string]$_).ToLowerInvariant() } | Sort-Object -Unique)
            if (($want -join ',') -ne ($have -join ',')) { $changes.Add('FirewallScope') }
        }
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
    param([string[]]$RemoteAddress)
    Add-WindowsPowerShellModulePath
    $shell = Get-SshServerShellPath
    $changes = @(Get-OpenSSHServerInstallChange -State (Get-OpenSSHServerState) -ShellPath $shell -RemoteAddress $RemoteAddress)
    if ($changes.Count -eq 0) {
        Write-Host 'OpenSSH Server: already installed, running and open on TCP 22; nothing to change.'
        return
    }
    Assert-ElevatedForChange -Change $changes -Command 'sudo scoop install MarkMichaelis/OpenSSHServer'

    if ($changes -contains 'Capability') {
        Write-Host 'OpenSSH Server: adding the Windows feature (this can take a few minutes)...'
        $exitCode = Invoke-DismAddCapability -Name $script:CapabilityName
        if ($exitCode -notin 0, 3010) {
            throw "OpenSSH Server: dism.exe could not add the Windows feature (exit code $exitCode). Nothing else was changed."
        }
        $state = Get-OpenSSHServerState
        if (-not $state.ServiceInstalled) {
            $restart = if ($exitCode -eq 3010) { ' Windows asks for a restart to finish adding it: restart, then' } else { '' }
            throw "OpenSSH Server: the Windows feature was added but there is no sshd service yet.$restart install this again."
        }
        $changes = @(Get-OpenSSHServerInstallChange -State $state -ShellPath $shell -RemoteAddress $RemoteAddress)
    }

    foreach ($change in $changes) {
        switch ($change) {
            'StartType'      { Set-Service -Name $script:ServiceName -StartupType Automatic -ErrorAction Stop }
            'Start'          { Start-Service -Name $script:ServiceName -ErrorAction Stop }
            'FirewallRule'   {
                $scope = if ($RemoteAddress) { @{ RemoteAddress = $RemoteAddress } } else { @{} }
                New-NetFirewallRule -Name $script:FirewallRuleName -DisplayName 'OpenSSH Server (sshd)' -Enabled True `
                    -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 @scope -ErrorAction Stop | Out-Null
            }
            'FirewallEnable' { Enable-NetFirewallRule -Name $script:FirewallRuleName -ErrorAction Stop }
            'FirewallScope'  { Set-NetFirewallRule -Name $script:FirewallRuleName -RemoteAddress $RemoteAddress -ErrorAction Stop }
            'DefaultShell'   { Set-SshServerDefaultShell -Path $shell }
        }
        Write-Host "OpenSSH Server: $($script:ChangeDescription[$change])."
    }
    $sessionShell = if ($shell) { 'PowerShell 7' } else { 'cmd.exe (install PowerShellCore, then this again, for PowerShell 7)' }
    Write-Host "OpenSSH Server: ready. From another machine: ssh $env:USERNAME@$env:COMPUTERNAME -- sessions start in $sessionShell. Sign in with your Windows password or a key; an administrator account's keys go in $env:ProgramData\ssh\administrators_authorized_keys. A work (Entra) account cannot use a key (Win32-OpenSSH#1787): sign in as a local or personal Microsoft account."
}

function Uninstall-OpenSSHServer {
    <#
    .SYNOPSIS
        Stop accepting SSH connections. Idempotent; a no-op when nothing is
        left to undo.
    #>
    [CmdletBinding()]
    param()
    Add-WindowsPowerShellModulePath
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
    if ($Uninstall) { Uninstall-OpenSSHServer } else { Install-OpenSSHServer -RemoteAddress $RemoteAddress }
}
