#requires -Version 7.0
<#
.SYNOPSIS
    sudo for SSH sessions (#617): run a command, or open a shell, elevated,
    by signing in to this PC again with the sudo key.

.DESCRIPTION
    SshOwnerAccess routes the shared SSH key through SshNormalSession.exe, so
    'ssh <pc>' opens a non-elevated session. Windows' own sudo.exe cannot
    elevate there: its UAC prompt appears on the PC's own screen. Instead,
    this signs in to localhost as the same account with the sudo key
    (id_ed25519_sudo, next to the shared key), whose line in
    administrators_authorized_keys has no forced command, so Windows OpenSSH
    gives it a fully elevated session.

    The machine-wide PowerShell 7 profile defines 'sudo' as this script only
    in SSH sessions ($env:SSH_CONNECTION); the desktop keeps sudo.exe.

    No password is asked: holding the sudo key is the permission, as with a
    NOPASSWD sudoers entry. Like UAC, it guards against mistakes, not against
    an attacker who already runs code as this account.

.EXAMPLE
    sudo scoop install MarkMichaelis/SshOwnerAccess   # one command, elevated

.EXAMPLE
    sudo                                              # an elevated shell
#>
# Plain $args, not a param block: arguments meant for the command, such as
# -g, must not bind to this script.

function Get-SshSudoKeyPath {
    <#
    .SYNOPSIS
        The sudo key this account can use: this PC's copy for the account,
        which SshOwnerAccess makes readable by it alone (Windows OpenSSH
        refuses a key another account can read); then ~\.ssh and
        $env:Data's shared folder.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $candidate = @(
        (Join-Path $env:ProgramData "ssh\sudo\id_ed25519_sudo-$([Environment]::UserName.ToLowerInvariant())")
        (Join-Path $HOME '.ssh\id_ed25519_sudo')
        if ($env:Data) { Join-Path $env:Data 'Profile\.ssh\id_ed25519_sudo' }
    )
    return $candidate | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

function ConvertTo-PowerShellArgument {
    <#
    .SYNOPSIS
        An argument as PowerShell source: as it is when it is a plain word,
        else in single quotes.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Argument)
    # Not , or @ (an array, a splat) nor $ ( ; and the like: those quote.
    if ($Argument -match '^[\w\-.:/\\=+]+$') { return $Argument }
    return "'$($Argument -replace "'", "''")'"
}

function New-SshSudoScript {
    <#
    .SYNOPSIS
        The script the elevated session runs: in the caller's folder, the
        command (behind &, so a quoted program path still runs), then exit
        with its result (1 when a cmdlet failed without an exit code).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string[]]$Command,
        [Parameter(Mandatory)][string]$Location
    )
    $text = ($Command | ForEach-Object { ConvertTo-PowerShellArgument $_ }) -join ' '
    $folder = $Location -replace "'", "''"
    return @"
Set-Location -LiteralPath '$folder'
`$global:LASTEXITCODE = 0
& $text
if (-not `$?) { if (`$LASTEXITCODE) { exit `$LASTEXITCODE } else { exit 1 } }
exit `$LASTEXITCODE
"@
}

function Get-SshSudoArgument {
    <#
    .SYNOPSIS
        ssh.exe's arguments: sign in to this PC as this account with the
        sudo key, checking the host key under this PC's own name.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$KeyPath,
        [string[]]$Command,
        [string]$Location = (Get-Location -PSProvider FileSystem).ProviderPath,
        [bool]$Interactive = -not ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected)
    )
    $sshArgs = @(
        if ($Command -and -not $Interactive) { '-T' } else { '-t' }
        '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=accept-new'
        '-o', "HostKeyAlias=$($env:COMPUTERNAME.ToLowerInvariant())"
        '-i', $KeyPath, '-l', [Environment]::UserName, 'localhost'
    )
    if ($Command) {
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((New-SshSudoScript -Command $Command -Location $Location)))
        $sshArgs += "pwsh -NoLogo -EncodedCommand $encoded"
    }
    return $sshArgs
}

if ($MyInvocation.InvocationName -ne '.') {
    $key = Get-SshSudoKeyPath
    if (-not $key) {
        Write-Error "sudo: there is no sudo key this session can read. Install MarkMichaelis/SshOwnerAccess (elevated) on this PC to give this account its copy in `$env:ProgramData\ssh\sudo."
        exit 1
    }
    & ssh.exe @(Get-SshSudoArgument -KeyPath $key -Command @($args | ForEach-Object { [string]$_ }))
    exit $LASTEXITCODE
}
