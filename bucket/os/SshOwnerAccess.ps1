#requires -Version 7.0
<#
.SYNOPSIS
    Make this PC reachable over SSH from the owner's other PCs, as a local
    administrator account, with the keys and config shared through Dropbox:
    non-elevated by default, with sudo to elevate -- or, with -Uninstall,
    stop trusting those keys.

.DESCRIPTION
    Opt-in (#615): it lets anyone holding the shared keys run commands here
    as an administrator, so no bundle declares it and Install-Package '*'
    never adds it. Install it by name. It depends on OpenSSHServer, which
    installs and opens sshd.

    Why a local account: Windows OpenSSH cannot sign in a work (Entra ID /
    Azure AD) account with a key (PowerShell/Win32-OpenSSH#1787). Sessions
    sign in as a local account, or one linked to a personal Microsoft
    account, that is an administrator here. This package never creates one.

    Why sessions start non-elevated (#617): Windows OpenSSH gives an
    administrator account a fully elevated session, with no UAC split
    (PowerShell/Win32-OpenSSH#1652), and Windows' sudo.exe cannot elevate
    over SSH (its UAC prompt shows on the PC's own screen). So the shared
    key's line forces every session through SshNormalSession.exe, which
    starts it with a normal-user token (Administrators deny-only, Medium
    integrity). A second key, the sudo key, has no forced command and so
    opens an elevated session; 'sudo' in an SSH session signs in again with
    it. The account stays an administrator: the desktop is unchanged.

    The shared files live in $env:Data\Profile\.ssh (what ~\.ssh links to
    through GitLinkSshToData, #563): the key id_ed25519 and its .pub, the
    sudo key id_ed25519_sudo and its .pub, and the config.

    Install brings the machine to this state, changing only what differs:
      1. The shared config has an entry for this PC -- 'Host <pc> <PC>' with
         HostName, User and IdentityFile ~/.ssh/id_ed25519 -- so every PC
         that shares the config reaches this one with 'ssh <pc>'. An entry
         that already names this PC is left as it is, and its User is the
         account sessions sign in as.
      2. The account: the User of that entry; without one, the only enabled
         local administrator other than the built-in Administrator. With
         several, it stops and names them: add the entry by hand.
      3. The sudo key pair exists in the shared folder (the first PC creates
         it, without a passphrase; Dropbox brings it to the rest), and the
         account has its own copy in C:\ProgramData\ssh\sudo that only it,
         SYSTEM and Administrators can read: Windows OpenSSH refuses a key
         another account can read, and Dropbox does not carry permissions.
      4. C:\ProgramData\ssh\bin holds SshNormalSession.exe, compiled here from
         SshNormalSession.cs by Windows PowerShell 5.1, and SshSudo.ps1. Only
         SYSTEM and Administrators can change the folder, so a non-elevated
         session cannot replace them.
      5. The machine-wide PowerShell 7 profile defines 'sudo' as SshSudo.ps1
         in SSH sessions only; the desktop keeps sudo.exe.
      6. C:\ProgramData\ssh\administrators_authorized_keys (the only key file
         sshd reads for an administrator) trusts the sudo key, tagged
         MarkMichaelis-Dropbox-sudo, and the shared key with
         command="...\SshNormalSession.exe", tagged MarkMichaelis-Dropbox-shared.
         The file's access list is SYSTEM and Administrators only, which sshd
         requires. The sudo key is proven to open an elevated session before
         the shared key's line changes, and the shared key's line is put back
         if it then does not open a non-elevated one: no step locks you out.
      7. The account trusts the owner's git folders that exist here (D:\Git,
         C:\Git) as safe.directory, so git works on the owner's clones in an
         SSH session. This runs over SSH as the account itself, so the
         account's own .gitconfig is written by it.

    Steps 4 to 6 need elevation. Without it, signing in with each key and
    seeing what kind of session it opens stands in for reading the key
    file, so a run on a PC that is already set up is a no-op from any shell
    (scoop update included). When something still needs elevation, an
    unelevated run fails before changing it.

    administrators_authorized_keys applies to every administrator account,
    so the keys sign in as any of them, not only the account named in the
    config: treat them as administrator access to this PC.

    Uninstall removes the sudo key's lines from administrators_authorized_keys
    (and any line with its tag), the bin folder and the profile block. It
    removes the shared key only when a record shows the install added it
    (#651). Without that record, the shared key stays and loses only the
    launcher's forced command. It keeps the config entry
    (other PCs still name this one), safe.directory and the key pairs in
    Dropbox.

.PARAMETER Uninstall
    Stop trusting the shared keys instead of installing.

.EXAMPLE
    sudo scoop install MarkMichaelis/SshOwnerAccess

.EXAMPLE
    .\SshOwnerAccess.ps1 -Uninstall
#>
[CmdletBinding()]
param([switch]$Uninstall)

$script:KeyName = 'id_ed25519'
$script:KeyTag = 'MarkMichaelis-Dropbox-shared'
$script:SudoKeyName = 'id_ed25519_sudo'
$script:SudoKeyTag = 'MarkMichaelis-Dropbox-sudo'
$script:GitFolder = @('D:\Git', 'C:\Git')
# Well-known SIDs: LocalSystem and BUILTIN\Administrators.
$script:KeyFileSid = @('S-1-5-18', 'S-1-5-32-544')
$script:LauncherName = 'SshNormalSession'
$script:ProfileBegin = '# >>> MarkMichaelis/SshOwnerAccess: sudo in SSH sessions (#617) >>>'
$script:ProfileEnd = '# <<< MarkMichaelis/SshOwnerAccess: sudo in SSH sessions <<<'
# SYSTEM and Administrators full control, Authenticated Users read and run:
# sshd starts the launcher as the signed-in account, which must not be able
# to replace it from a non-elevated session.
$script:SshBinSddl = 'D:PAI(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;0x1200a9;;;AU)'

$script:ChangeDescription = @{
    ConfigEntry  = 'add an entry for this PC to the shared SSH config'
    SudoKeyPair  = 'create the sudo key (id_ed25519_sudo) in the shared SSH folder'
    SshBin       = 'install the non-elevated session launcher and sudo in C:\ProgramData\ssh\bin'
    SudoKeyCopy  = 'give the SSH account its own copy of the sudo key in C:\ProgramData\ssh\sudo'
    SudoProfile  = 'define sudo for SSH sessions in the machine-wide PowerShell 7 profile'
    TrustSudoKey = 'trust the sudo key for elevated sign-in'
    NormalKey    = 'make the shared SSH key open non-elevated sessions'
    KeyFileAcl   = 'limit administrators_authorized_keys to SYSTEM and Administrators'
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

function Get-AdministratorsAuthorizedKeysPath {
    <#
    .SYNOPSIS
        The key file sshd reads for every administrator account.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path $env:ProgramData 'ssh\administrators_authorized_keys')
}

function Get-AddedSharedKeyMarkerPath {
    <#
    .SYNOPSIS
        The file that records that this package added the shared key to
        administrators_authorized_keys itself (#651). Without it, uninstalling
        leaves the shared key trusted: it was added by hand, by another
        script, or by an install from before #651.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path (Split-Path -Parent (Get-AdministratorsAuthorizedKeysPath)) 'SshOwnerAccess.added-shared-key')
}

function Get-SharedSshPath {
    <#
    .SYNOPSIS
        The Dropbox-shared SSH folder and the files in it this package uses.
        Throws when $env:Data or the shared public key is missing.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    if (-not $env:Data) {
        throw 'SSH owner access: $env:Data is not set, so there is no shared SSH folder to take the key and config from. Set it (the Dropbox companion does), then install this again.'
    }
    $folder = Join-Path $env:Data 'Profile\.ssh'
    $paths = [pscustomobject]@{
        Folder    = $folder
        Key       = Join-Path $folder $script:KeyName
        PublicKey     = Join-Path $folder "$script:KeyName.pub"
        SudoKey       = Join-Path $folder $script:SudoKeyName
        SudoPublicKey = Join-Path $folder "$script:SudoKeyName.pub"
        Config        = Join-Path $folder 'config'
    }
    if (-not (Test-Path -LiteralPath $paths.PublicKey -PathType Leaf)) {
        throw "SSH owner access: there is no shared key $($paths.PublicKey). Put the shared key pair ($script:KeyName and $script:KeyName.pub) in $folder, then install this again."
    }
    return $paths
}

function Get-SshKeyBody {
    <#
    .SYNOPSIS
        The key type and key of an authorized_keys or .pub line, without
        options in front or the comment after; $null for a blank or comment
        line.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Line)
    if (-not $Line -or $Line.Trim().StartsWith('#')) { return $null }
    $tokens = @($Line.Trim() -split '\s+')
    for ($i = 0; $i -lt $tokens.Count - 1; $i++) {
        if ($tokens[$i] -match '^(ssh-|ecdsa-|sk-)') { return "$($tokens[$i]) $($tokens[$i + 1])" }
    }
    return $null
}

function Find-SshConfigHost {
    <#
    .SYNOPSIS
        Whether an ssh config has a Host entry naming this PC exactly (any
        case; a wildcard pattern does not count), and that entry's User.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [AllowNull()][AllowEmptyCollection()][string[]]$Line,
        [Parameter(Mandatory)][string]$Name
    )
    $inEntry = $false
    $found = $false
    $user = $null
    foreach ($text in @($Line)) {
        $trimmed = ([string]$text).Trim()
        if ($trimmed -match '^(?i)(Host|Match)\s+(.+)$') {
            if ($found) { break }
            $inEntry = $Matches[1] -ieq 'Host' -and (@($Matches[2] -split '\s+') -contains $Name)
            if ($inEntry) { $found = $true }
            continue
        }
        if ($inEntry -and -not $user -and $trimmed -match '^(?i)User\s*=?\s*(\S+)') { $user = $Matches[1] }
    }
    return [pscustomobject]@{ Found = $found; User = $user }
}

function New-SshConfigHostEntry {
    <#
    .SYNOPSIS
        The config entry for this PC, as the hand-made DAKAR one reads.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$Account
    )
    $name = $Computer.ToLowerInvariant()
    return @(
        "Host $name $($Computer.ToUpperInvariant())"
        "  HostName $name"
        "  User $($Account.ToLowerInvariant())"
        "  IdentityFile ~/.ssh/$script:KeyName"
    )
}

function Get-FileNewLine {
    <#
    .SYNOPSIS
        The line end a text already uses; CRLF for a text with none.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowEmptyString()][string]$Text)
    if ($Text.Contains("`r`n")) { return "`r`n" }
    if ($Text.Contains("`n")) { return "`n" }
    return "`r`n"
}

function Add-TextLine {
    <#
    .SYNOPSIS
        Append lines to a text file in its own line ends, UTF-8 without a
        byte-order mark, optionally after a blank line. Writes in place, so
        the file keeps its owner and access list.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Line,
        [switch]$BlankLineBefore
    )
    $text = if (Test-Path -LiteralPath $Path) { [IO.File]::ReadAllText($Path) } else { '' }
    $nl = Get-FileNewLine $text
    if ($text -and -not $text.EndsWith("`n")) { $text += $nl }
    if ($text -and $BlankLineBefore) { $text += $nl }
    $text += ($Line -join $nl) + $nl
    [IO.File]::WriteAllText($Path, $text, [Text.UTF8Encoding]::new($false))
}

function Add-SshConfigHostEntry {
    <#
    .SYNOPSIS
        Append a Host entry to an ssh config, after a blank line.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string[]]$Entry
    )
    Add-TextLine -Path $Path -Line $Entry -BlankLineBefore
}

function Get-LocalAdministratorAccount {
    <#
    .SYNOPSIS
        The local user accounts in BUILTIN\Administrators: Name, Disabled,
        SID. Uses CIM, which works under PowerShell 7 where the
        LocalAccounts module may not load (#611).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject[]])]
    param()
    $group = Get-CimInstance -ClassName Win32_Group -Filter "LocalAccount=True AND SID='S-1-5-32-544'" -ErrorAction Stop
    return @(Get-CimAssociatedInstance -InputObject $group -Association Win32_GroupUser -ResultClassName Win32_UserAccount -ErrorAction Stop |
        Where-Object LocalAccount |
        ForEach-Object { [pscustomobject]@{ Name = $_.Name; Disabled = [bool]$_.Disabled; SID = [string]$_.SID } })
}

function Resolve-SshAccount {
    <#
    .SYNOPSIS
        The account SSH sessions sign in as: the config's User for this PC,
        else the only enabled local administrator (never the built-in one).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()][AllowEmptyString()][string]$ConfigUser,
        [AllowEmptyCollection()][object[]]$Administrator,
        [string]$ConfigPath = 'the shared SSH config'
    )
    $enabled = @($Administrator | Where-Object { $_ -and -not $_.Disabled -and $_.SID -notmatch '-500$' })
    # 'PC\user' and '.\user' name the same local account.
    if ($ConfigUser) { $ConfigUser = $ConfigUser -replace "^(?i)(\.|$([regex]::Escape([string]$env:COMPUTERNAME)))\\", '' }
    if ($ConfigUser) {
        $match = $enabled | Where-Object { $_.Name -ieq $ConfigUser } | Select-Object -First 1
        if ($match) { return $match.Name }
        throw "SSH owner access: $ConfigPath signs in to this PC as '$ConfigUser', which is not an enabled local administrator account here. Fix that entry's User, or add that account as an administrator, then install this again."
    }
    if ($enabled.Count -eq 1) { return $enabled[0].Name }
    if ($enabled.Count -eq 0) {
        throw 'SSH owner access: this PC has no local administrator account to sign in as. A work (Entra) account cannot sign in with an SSH key (Win32-OpenSSH#1787): add a local account, or one linked to a personal Microsoft account, as an administrator, then install this again. This package never creates accounts.'
    }
    $names = ($enabled.Name | Sort-Object) -join ', '
    $pc = $env:COMPUTERNAME
    throw "SSH owner access: several local administrator accounts could be the one to sign in as: $names. Add an entry for this PC to $ConfigPath naming it -- 'Host $($pc.ToLowerInvariant()) $pc' with 'User <name>' -- then install this again."
}

function Test-AuthorizedKeysAcl {
    <#
    .SYNOPSIS
        Whether a key file's access list is SYSTEM and Administrators only,
        not inherited.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowNull()][object]$Acl)
    if (-not $Acl -or -not $Acl.AreAccessRulesProtected) { return $false }
    $rules = @($Acl.GetAccessRules($true, $true, [System.Security.Principal.SecurityIdentifier]))
    if ($rules | Where-Object { $_.AccessControlType -ne 'Allow' -or [string]$_.IdentityReference -notin $script:KeyFileSid }) { return $false }
    foreach ($sid in $script:KeyFileSid) {
        if (-not ($rules | Where-Object { [string]$_.IdentityReference -eq $sid })) { return $false }
    }
    return $true
}

function Set-AuthorizedKeysAcl {
    <#
    .SYNOPSIS
        Set a key file's access list to SYSTEM and Administrators, full
        control, not inherited.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$Path)
    if (-not $PSCmdlet.ShouldProcess($Path, 'Allow only SYSTEM and Administrators')) { return }
    $security = [System.Security.AccessControl.FileSecurity]::new()
    $security.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)', 'Access')
    [System.IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($Path), $security)
}

function Invoke-SshAsAccount {
    <#
    .SYNOPSIS
        Run a PowerShell script on this PC over SSH as the account, with the
        shared key; returns ExitCode, Output and Error. The script travels
        as -EncodedCommand, so no quoting survives two shells. It connects
        to localhost, so name resolution, the network and a firewall range
        play no part, and checks the host key under this PC's own name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath,
        [Parameter(Mandatory)][string]$Script
    )
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Script))
    $sshArgs = @(
        # -n: no stdin, so a session that starts a shell instead of the
        # command ends at once rather than waiting for input.
        '-n', '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=20'
        '-o', "HostKeyAlias=$($Computer.ToLowerInvariant())"
        '-i', $KeyPath, '-l', $Account, 'localhost'
        "pwsh -NoProfile -NonInteractive -EncodedCommand $encoded"
    )
    $all = @(& ssh.exe @sshArgs 2>&1)
    $exitCode = $LASTEXITCODE
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
        # The account's own profile can print errors on every command; they
        # matter only when the call fails.
        Error    = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { [string]$_ })
    }
}

function Get-SshSessionElevation {
    <#
    .SYNOPSIS
        Sign in to this PC as the account with a key and report whether the
        session is elevated: $true, $false, or $null when the sign-in fails.
        The shared key should give $false (#617), the sudo key $true.
    #>
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath
    )
    if (-not (Test-Path -LiteralPath $KeyPath -PathType Leaf)) { return $null }
    $probe = '"elevated=$(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"; exit 0'
    $result = Invoke-SshAsAccount -Account $Account -Computer $Computer -KeyPath $KeyPath -Script $probe
    if ($result.ExitCode -ne 0) { return $null }
    $line = @($result.Output | Where-Object { $_ -match '^elevated=(True|False)$' }) | Select-Object -Last 1
    if (-not $line) { return $null }
    return $line -eq 'elevated=True'
}

function Test-SudoFromNormalSession {
    <#
    .SYNOPSIS
        Whether sudo works end to end: in a non-elevated session opened with
        the shared key, sudo (with the sudo key, read as that session can)
        runs a command with a High integrity label.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath
    )
    $sudo = (Join-Path (Get-SshBinPath) 'SshSudo.ps1') -replace "'", "''"
    $result = Invoke-SshAsAccount -Account $Account -Computer $Computer -KeyPath $KeyPath -Script "& '$sudo' whoami.exe /groups; exit `$LASTEXITCODE"
    # S-1-16-12288: Mandatory Label\High Mandatory Level.
    return $result.ExitCode -eq 0 -and [bool]($result.Output | Where-Object { $_ -match 'S-1-16-12288' })
}


function Get-WantedSafeDirectory {
    <#
    .SYNOPSIS
        The safe.directory values for the owner's git folders that exist on
        this PC, in git's forward-slash form.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([string[]]$Folder = $script:GitFolder)
    return @($Folder | Where-Object { Test-Path -LiteralPath $_ -PathType Container } |
        ForEach-Object { "$($_.TrimEnd('\') -replace '\\', '/')/*" })
}

function Get-SafeDirectoryToAdd {
    <#
    .SYNOPSIS
        The wanted safe.directory values the account does not have yet.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyCollection()][string[]]$Have,
        [AllowEmptyCollection()][string[]]$Want
    )
    return @($Want | Where-Object { @($Have) -notcontains $_ })
}

function Get-SshFailureMessage {
    <#
    .SYNOPSIS
        Why an SSH call as the account failed, in one line.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Result, [Parameter(Mandatory)][string]$Account)
    $reason = (@($Result.Error) | Where-Object { $_ } | Select-Object -Last 3) -join ' '
    return "SSH owner access: signing in over SSH as $Account failed (exit code $($Result.ExitCode)): $reason"
}

function Get-AccountSafeDirectory {
    <#
    .SYNOPSIS
        The account's global safe.directory values, read over SSH as it.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath
    )
    $remote = @'
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { [Console]::Error.WriteLine('git is not on the PATH'); exit 3 }
foreach ($value in @(git config --global --get-all safe.directory 2>$null)) { "safe.directory=$value" }
exit 0
'@
    $result = Invoke-SshAsAccount -Account $Account -Computer $Computer -KeyPath $KeyPath -Script $remote
    if ($result.ExitCode -ne 0) { throw (Get-SshFailureMessage -Result $result -Account $Account) }
    return @($result.Output | Where-Object { $_ -like 'safe.directory=*' } | ForEach-Object { $_.Substring('safe.directory='.Length) })
}

function Add-AccountSafeDirectory {
    <#
    .SYNOPSIS
        Add safe.directory values to the account's global git config, over
        SSH as it, each behind a -notcontains check: the config can already
        hold many entries.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath,
        [Parameter(Mandatory)][string[]]$Directory
    )
    $list = ($Directory | ForEach-Object { "'$($_ -replace "'", "''")'" }) -join ', '
    $remote = @"
`$have = @(git config --global --get-all safe.directory 2>`$null)
foreach (`$dir in @($list)) {
    if (`$have -notcontains `$dir) {
        git config --global --add safe.directory `$dir
        if (`$LASTEXITCODE) { exit `$LASTEXITCODE }
    }
}
exit 0
"@
    $result = Invoke-SshAsAccount -Account $Account -Computer $Computer -KeyPath $KeyPath -Script $remote
    if ($result.ExitCode -ne 0) { throw (Get-SshFailureMessage -Result $result -Account $Account) }
}

function Get-AuthorizedKeyLine {
    <#
    .SYNOPSIS
        The lines of administrators_authorized_keys; none when it is missing.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @() }
    return @(Get-Content -LiteralPath $Path)
}

function Assert-ElevatedForChange {
    <#
    .SYNOPSIS
        Throw, naming the changes, when they need an elevated session this
        one is not.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Change,
        [Parameter(Mandatory)][string]$Command
    )
    if (Test-IsElevated) { return }
    $what = ($Change | ForEach-Object { $script:ChangeDescription[$_] }) -join '; '
    throw "SSH owner access: nothing was changed. It still has to $what -- and that takes an elevated (Run as administrator) PowerShell. Run it again from one, e.g. '$Command'."
}

function Get-SshBinPath {
    <#
    .SYNOPSIS
        The admin-only folder for the launcher and sudo (#617).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path $env:ProgramData 'ssh\bin')
}

function Get-NormalKeyLine {
    <#
    .SYNOPSIS
        The shared key's line: every session it opens goes through the
        launcher, which starts it non-elevated.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$KeyBody)
    $launcher = Join-Path (Get-SshBinPath) "$script:LauncherName.exe"
    # sshd runs a forced command through its DefaultShell. PowerShell's -c
    # turns a native command's exit code into 0 or 1, so under PowerShell the
    # command hands the launcher's code on itself, or `ssh <pc> 'exit 7'`
    # would end with 1; 255, as the launcher's own failure, when it can't run.
    if ((Split-Path (Get-SshDefaultShell) -Leaf) -match '^(pwsh|powershell)(\.exe)?$') {
        return "command=`"& '$launcher'; exit `$(if (`$null -eq `$LASTEXITCODE) { 255 } else { `$LASTEXITCODE })`" $KeyBody $script:KeyTag"
    }
    return "command=`"$launcher`" $KeyBody $script:KeyTag"
}

function Get-SshDefaultShell {
    <#
    .SYNOPSIS
        sshd's DefaultShell, as OpenSSHServer sets it; cmd.exe without one.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    $shell = (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\OpenSSH' -Name DefaultShell -ErrorAction SilentlyContinue).DefaultShell
    if ($shell) { return $shell }
    return 'cmd.exe'
}

function Test-SshExitCode {
    <#
    .SYNOPSIS
        Whether a command's exit code comes back through an SSH session as
        the account with this key; $null when ssh itself fails (255), which
        other checks report.
    #>
    [CmdletBinding()]
    [OutputType([System.Nullable[bool]])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath
    )
    $code = (Invoke-SshAsAccount -Account $Account -Computer $Computer -KeyPath $KeyPath -Script 'exit 7').ExitCode
    if ($code -eq 255) { return $null }
    return $code -eq 7
}

function Get-SudoKeyLine {
    <#
    .SYNOPSIS
        The sudo key's line: no forced command, so its sessions are elevated.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$KeyBody)
    return "$KeyBody $script:SudoKeyTag"
}

function Update-AuthorizedKeyLine {
    <#
    .SYNOPSIS
        The key file's lines with one key's line made exactly the wanted
        line: the first line holding that key is replaced, any others
        holding it dropped, and the line appended when none does. Every
        other line is kept as it is.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [AllowEmptyCollection()][string[]]$Line,
        [Parameter(Mandatory)][string]$Want
    )
    $body = Get-SshKeyBody $Want
    $result = [System.Collections.Generic.List[string]]::new()
    $placed = $false
    foreach ($text in @($Line)) {
        if ((Get-SshKeyBody $text) -ceq $body) {
            if (-not $placed) { $result.Add($Want); $placed = $true }
            continue
        }
        $result.Add($text)
    }
    if (-not $placed) { $result.Add($Want) }
    return [string[]]$result.ToArray()
}

function Write-AuthorizedKeyLine {
    <#
    .SYNOPSIS
        Write the key file's lines, UTF-8 without a byte-order mark, in its
        own line ends, with its access list SYSTEM and Administrators only.
        A new file gets that access list before any key is in it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Line
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        [IO.File]::WriteAllText($Path, '')
        Set-AuthorizedKeysAcl -Path $Path
    }
    $nl = Get-FileNewLine ([IO.File]::ReadAllText($Path))
    $text = if ($Line) { ($Line -join $nl) + $nl } else { '' }
    [IO.File]::WriteAllText($Path, $text, [Text.UTF8Encoding]::new($false))
    Set-AuthorizedKeysAcl -Path $Path
}

function New-SudoKeyPair {
    <#
    .SYNOPSIS
        Create the sudo key pair, without a passphrase (sudo runs unattended),
        in the shared folder, from where Dropbox takes it to every PC.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    # Through ArgumentList, so the empty passphrase reaches ssh-keygen as an
    # argument on every PowerShell 7 (7.0-7.2 drop an empty native one).
    $start = [Diagnostics.ProcessStartInfo]::new('ssh-keygen.exe')
    foreach ($arg in @('-q', '-t', 'ed25519', '-N', '', '-C', $script:SudoKeyTag, '-f', $Path)) { $start.ArgumentList.Add($arg) }
    $start.UseShellExecute = $false
    $process = [Diagnostics.Process]::Start($start)
    $process.WaitForExit()
    if ($process.ExitCode -ne 0 -or -not (Test-Path -LiteralPath "$Path.pub" -PathType Leaf)) {
        throw "SSH owner access: ssh-keygen could not create the sudo key $Path (exit code $($process.ExitCode))."
    }
}

function Get-AccountPrincipal {
    <#
    .SYNOPSIS
        The account as Windows names it: as given when qualified (PC\user,
        user@domain), else this PC's local account.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Account)
    if ($Account -match '[\\@]') { return $Account }
    return "$($env:COMPUTERNAME)\$Account"
}

function Remove-SudoKeyGrant {
    <#
    .SYNOPSIS
        Take back a read grant for the SSH account on the shared sudo key, as
        an earlier build of this package added. Windows OpenSSH refuses a
        private key that any account but the one running ssh (and SYSTEM and
        Administrators) can read, so the grant broke the key for its owner.
        A no-op when there is none.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Account
    )
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
    $principal = Get-AccountPrincipal $Account
    $sid = try { [Security.Principal.NTAccount]::new($principal).Translate([Security.Principal.SecurityIdentifier]).Value } catch { $null }
    if (-not $sid -or $sid -eq [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) { return }
    $granted = @((Get-Acl -LiteralPath $Path).Access | Where-Object {
            -not $_.IsInherited -and $(try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $sid } catch { $false })
        })
    if (-not $granted) { return }
    $null = & icacls.exe $Path /remove:g $principal
    if ($LASTEXITCODE -ne 0) { Write-Warning "SSH owner access: could not take $principal's access off $Path (icacls exit code $LASTEXITCODE); ssh will refuse that key until it is removed." }
    else { Write-Host "SSH owner access: took $principal's access off $Path, which made ssh refuse the key." }
}

function Get-SudoKeyCopyPath {
    <#
    .SYNOPSIS
        This PC's copy of the sudo key for the SSH account. sudo runs as that
        account, non-elevated, and Windows OpenSSH loads a private key only
        when no other account can read it -- so the Dropbox key, which its
        owner uses, cannot serve both. Dropbox does not carry permissions,
        so each PC makes its own.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Account)
    return (Join-Path $env:ProgramData "ssh\sudo\$script:SudoKeyName-$($Account.ToLowerInvariant())")
}

function Test-SudoKeyCopyCurrent {
    <#
    .SYNOPSIS
        Whether the account's copy is of the current shared sudo key, by the
        hash recorded next to it (the copy itself only the account can read).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$SourcePath
    )
    $sidecar = "$(Get-SudoKeyCopyPath $Account).sha256"
    if (-not (Test-Path -LiteralPath $sidecar -PathType Leaf)) { return $false }
    $want = Get-FileHashText $SourcePath
    return [bool]$want -and (Get-Content -LiteralPath $sidecar -Raw).Trim() -eq $want
}

function Install-SudoKeyCopy {
    <#
    .SYNOPSIS
        Copy the shared sudo key for the account: owner Administrators, read
        for the account, full control for SYSTEM and Administrators only --
        the access list Windows OpenSSH accepts when the account runs ssh.
        The access list is set before the key goes in.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$SourcePath
    )
    $copy = Get-SudoKeyCopyPath $Account
    $folder = Split-Path $copy -Parent
    if (-not (Test-Path -LiteralPath $folder -PathType Container)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
    $folderSecurity = [System.Security.AccessControl.DirectorySecurity]::new()
    $folderSecurity.SetSecurityDescriptorSddlForm($script:SshBinSddl, 'Access')
    [System.IO.FileSystemAclExtensions]::SetAccessControl([IO.DirectoryInfo]::new($folder), $folderSecurity)

    $sid = [Security.Principal.NTAccount]::new((Get-AccountPrincipal $Account)).Translate([Security.Principal.SecurityIdentifier]).Value
    if (-not (Test-Path -LiteralPath $copy -PathType Leaf)) { [IO.File]::WriteAllText($copy, '') }
    $security = [System.Security.AccessControl.FileSecurity]::new()
    $security.SetSecurityDescriptorSddlForm("O:BAD:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;$sid)", 'Owner, Access')
    [System.IO.FileSystemAclExtensions]::SetAccessControl([IO.FileInfo]::new($copy), $security)
    # Truncating in place keeps the access list just set.
    [IO.File]::WriteAllBytes($copy, [IO.File]::ReadAllBytes($SourcePath))
    Set-Content -LiteralPath "$copy.sha256" -Value (Get-FileHashText $SourcePath) -NoNewline
}

function Get-FileHashText {
    <#
    .SYNOPSIS
        A file's SHA256, or $null when it is missing.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Get-SshBinSource {
    <#
    .SYNOPSIS
        The launcher source and sudo script shipped next to this script.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()
    return [pscustomobject]@{
        Launcher = Join-Path $PSScriptRoot "$script:LauncherName.cs"
        Sudo     = Join-Path $PSScriptRoot 'SshSudo.ps1'
    }
}

function Test-SshBinCurrent {
    <#
    .SYNOPSIS
        Whether the bin folder holds a launcher built from this source and
        this sudo script. Reads without elevation.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $bin = Get-SshBinPath
    $source = Get-SshBinSource
    $built = Join-Path $bin "$script:LauncherName.sha256"
    if (-not (Test-Path -LiteralPath (Join-Path $bin "$script:LauncherName.exe") -PathType Leaf)) { return $false }
    if (-not (Test-Path -LiteralPath $built -PathType Leaf)) { return $false }
    if ((Get-Content -LiteralPath $built -Raw).Trim() -ne (Get-FileHashText $source.Launcher)) { return $false }
    return (Get-FileHashText (Join-Path $bin 'SshSudo.ps1')) -eq (Get-FileHashText $source.Sudo)
}

function Invoke-LauncherCompile {
    <#
    .SYNOPSIS
        Compile the launcher with Windows PowerShell 5.1's Add-Type, which
        every PC has: no SDK, and no binary in the repository.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Output
    )
    $script = "Add-Type -LiteralPath '$($Source -replace "'", "''")' -OutputType ConsoleApplication -OutputAssembly '$($Output -replace "'", "''")' -ErrorAction Stop"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $log = @(& $powershell -NoProfile -NonInteractive -EncodedCommand $encoded 2>&1)
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $Output -PathType Leaf)) {
        throw "SSH owner access: compiling $Source failed: $(($log | ForEach-Object { [string]$_ }) -join ' ')"
    }
}

function Install-SshBin {
    <#
    .SYNOPSIS
        Build the launcher and put it, sudo and the source hash in the bin
        folder, with the folder's access list set first. A launcher a
        running session still uses is renamed aside rather than overwritten.
    #>
    [CmdletBinding()]
    param()
    $bin = Get-SshBinPath
    $source = Get-SshBinSource
    if (-not (Test-Path -LiteralPath $bin -PathType Container)) { New-Item -ItemType Directory -Path $bin -Force | Out-Null }
    $security = [System.Security.AccessControl.DirectorySecurity]::new()
    $security.SetSecurityDescriptorSddlForm($script:SshBinSddl, 'Access')
    [System.IO.FileSystemAclExtensions]::SetAccessControl([IO.DirectoryInfo]::new($bin), $security)

    # Built inside the admin-only folder, not %TEMP%: a non-elevated
    # process must not be able to swap the program between build and copy.
    $temp = Join-Path $bin "build-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $temp -Force | Out-Null
    try {
        $built = Join-Path $temp "$script:LauncherName.exe"
        Invoke-LauncherCompile -Source $source.Launcher -Output $built
        $exe = Join-Path $bin "$script:LauncherName.exe"
        Get-ChildItem -LiteralPath $bin -Filter "$script:LauncherName.exe.old-*" -ErrorAction SilentlyContinue |
            Remove-Item -Force -ErrorAction SilentlyContinue
        $aside = $null
        if (Test-Path -LiteralPath $exe) {
            $aside = "$script:LauncherName.exe.old-$([DateTime]::UtcNow.Ticks)"
            Rename-Item -LiteralPath $exe -NewName $aside
        }
        try {
            # Copy, not move: a copy takes the bin folder's access list.
            Copy-Item -LiteralPath $built -Destination $exe -ErrorAction Stop
        } catch {
            # The shared key's forced command names this file: put the
            # working one back rather than leave it missing.
            if ($aside) {
                Remove-Item -LiteralPath $exe -Force -ErrorAction SilentlyContinue
                Rename-Item -LiteralPath (Join-Path $bin $aside) -NewName "$script:LauncherName.exe" -ErrorAction SilentlyContinue
            }
            throw
        }
        Copy-Item -LiteralPath $source.Sudo -Destination (Join-Path $bin 'SshSudo.ps1') -Force
        Set-Content -LiteralPath (Join-Path $bin "$script:LauncherName.sha256") -Value (Get-FileHashText $source.Launcher) -NoNewline
    } finally {
        Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Get-SudoProfilePath {
    <#
    .SYNOPSIS
        The machine-wide PowerShell 7 profile (AllUsersAllHosts), which only
        administrators can change. sshd's DefaultShell is PowerShell 7.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Join-Path $PSHOME 'profile.ps1')
}

function Get-SudoProfileBlock {
    <#
    .SYNOPSIS
        The profile lines that make 'sudo' in an SSH session sign in again
        with the sudo key; outside SSH, Windows' sudo.exe stays.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()
    $sudo = (Join-Path (Get-SshBinPath) 'SshSudo.ps1') -replace "'", "''"
    return @(
        $script:ProfileBegin
        "if (`$env:SSH_CONNECTION -and (Test-Path -LiteralPath '$sudo')) {"
        "    function sudo { & '$sudo' @args }"
        '}'
        $script:ProfileEnd
    )
}

function Update-TextBlock {
    <#
    .SYNOPSIS
        A text with the block between Begin and End lines replaced by Block,
        or removed when Block is empty; a missing block is appended after a
        blank line. Keeps the text's own line ends.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyString()][string]$Text,
        [AllowEmptyCollection()][string[]]$Block,
        [Parameter(Mandatory)][string]$Begin,
        [Parameter(Mandatory)][string]$End
    )
    $nl = Get-FileNewLine $Text
    # $null (an 'if' that yields nothing) means no block, not one empty line.
    $Block = @($Block | Where-Object { $null -ne $_ })
    $lines = @(if ($Text) { $Text -split "\r?\n" })
    if ($lines.Count -and $lines[-1] -eq '') { $lines = @($lines | Select-Object -SkipLast 1) }
    $start = [array]::IndexOf([string[]]$lines, $Begin)
    $stop = if ($start -ge 0) { [array]::IndexOf([string[]]$lines, $End, $start) } else { -1 }
    if ($start -ge 0 -and $stop -lt 0) {
        throw "SSH owner access: the profile has the line '$Begin' without '$End' after it. Fix or remove that block by hand, then run this again."
    }
    if ($start -ge 0 -and $stop -ge $start) {
        $before = if ($start -gt 0) { @($lines[0..($start - 1)]) } else { @() }
        $after = if ($stop -lt $lines.Count - 1) { @($lines[($stop + 1)..($lines.Count - 1)]) } else { @() }
        if (-not $Block -and $before.Count -and $before[-1] -eq '' -and -not $after) { $before = @($before | Select-Object -SkipLast 1) }
        $lines = @($before) + @($Block) + @($after)
    } elseif ($Block) {
        $lines = if ($lines.Count) { @($lines) + '' + @($Block) } else { @($Block) }
    }
    if (-not $lines) { return '' }
    return ($lines -join $nl) + $nl
}

function Test-SudoProfileCurrent {
    <#
    .SYNOPSIS
        Whether the machine-wide profile already holds this block, whatever
        its line ends.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $path = Get-SudoProfilePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $false }
    $lines = [string[]]@([IO.File]::ReadAllText($path) -split "\r?\n")
    $block = [string[]]@(Get-SudoProfileBlock)
    $start = [array]::IndexOf($lines, $block[0])
    if ($start -lt 0 -or $start + $block.Count -gt $lines.Count) { return $false }
    return (@($lines[$start..($start + $block.Count - 1)]) -join "`n") -ceq ($block -join "`n")
}

function Set-SudoProfileBlock {
    <#
    .SYNOPSIS
        Write (or, with -Remove, take out) the sudo block in the machine-wide
        profile, in place, so the file keeps its access list.
    #>
    [CmdletBinding()]
    param([switch]$Remove)
    $path = Get-SudoProfilePath
    $exists = Test-Path -LiteralPath $path -PathType Leaf
    if ($Remove -and -not $exists) { return }
    $text = if ($exists) { [IO.File]::ReadAllText($path) } else { '' }
    $block = @(if (-not $Remove) { Get-SudoProfileBlock })
    $new = Update-TextBlock -Text $text -Block $block -Begin $script:ProfileBegin -End $script:ProfileEnd
    if ($new -ne $text) { [IO.File]::WriteAllText($path, $new, [Text.UTF8Encoding]::new($false)) }
}

function Install-SshOwnerAccess {
    <#
    .SYNOPSIS
        Make this PC reachable with the shared key, non-elevated, and with
        the sudo key, elevated. Idempotent.
    .DESCRIPTION
        Changes apply in an order that cannot lock the owner out: the sudo
        key is trusted, and proven to open an elevated session, before the
        shared key's line gets its forced command; when the shared key then
        does not open a non-elevated session, its line is put back as it was.
    #>
    [CmdletBinding()]
    param()
    $paths = Get-SharedSshPath
    $computer = $env:COMPUTERNAME
    $configLines = if (Test-Path -LiteralPath $paths.Config -PathType Leaf) { @(Get-Content -LiteralPath $paths.Config) } else { @() }
    $entry = Find-SshConfigHost -Line $configLines -Name $computer
    $account = Resolve-SshAccount -ConfigUser $entry.User -Administrator (Get-LocalAdministratorAccount) -ConfigPath $paths.Config
    $keyBody = Get-SshKeyBody (@(Get-Content -LiteralPath $paths.PublicKey) | Where-Object { $_.Trim() } | Select-Object -First 1)
    if (-not $keyBody) { throw "SSH owner access: $($paths.PublicKey) holds no SSH public key." }
    $keysPath = Get-AdministratorsAuthorizedKeysPath
    $elevated = Test-IsElevated
    $ssh = @{ Account = $account; Computer = $computer }

    $changes = [System.Collections.Generic.List[string]]::new()
    if (-not $entry.Found) { $changes.Add('ConfigEntry') }
    $hasSudoKey = (Test-Path -LiteralPath $paths.SudoKey -PathType Leaf) -and (Test-Path -LiteralPath $paths.SudoPublicKey -PathType Leaf)
    if (-not $hasSudoKey) { $changes.Add('SudoKeyPair') }
    if ($hasSudoKey) { Remove-SudoKeyGrant -Path $paths.SudoKey -Account $account }
    if (-not (Test-SshBinCurrent)) { $changes.Add('SshBin') }
    if (-not $hasSudoKey -or -not (Test-SudoKeyCopyCurrent -Account $account -SourcePath $paths.SudoKey)) { $changes.Add('SudoKeyCopy') }
    if (-not (Test-SudoProfileCurrent)) { $changes.Add('SudoProfile') }
    if ($elevated) {
        $lines = @(Get-AuthorizedKeyLine -Path $keysPath)
        $sudoBody = if ($hasSudoKey) { Get-SshKeyBody (@(Get-Content -LiteralPath $paths.SudoPublicKey) | Where-Object { $_.Trim() } | Select-Object -First 1) }
        if (-not $sudoBody -or (@(Update-AuthorizedKeyLine -Line $lines -Want (Get-SudoKeyLine $sudoBody)) -join "`n") -cne ($lines -join "`n")) { $changes.Add('TrustSudoKey') }
        if ((@(Update-AuthorizedKeyLine -Line $lines -Want (Get-NormalKeyLine $keyBody)) -join "`n") -cne ($lines -join "`n")) { $changes.Add('NormalKey') }
        if (-not $changes.Contains('TrustSudoKey') -and -not $changes.Contains('NormalKey') -and
            -not (Test-AuthorizedKeysAcl -Acl (Get-Acl -LiteralPath $keysPath))) { $changes.Add('KeyFileAcl') }
    } else {
        # Unelevated, the key file cannot be read: sign in with each key and
        # see what kind of session it opens.
        if (-not $hasSudoKey -or (Get-SshSessionElevation @ssh -KeyPath $paths.SudoKey) -ne $true) { $changes.Add('TrustSudoKey') }
        if ((Get-SshSessionElevation @ssh -KeyPath $paths.Key) -ne $false) { $changes.Add('NormalKey') }
    }
    $needsElevation = @($changes | Where-Object { $_ -notin @('ConfigEntry', 'SudoKeyPair') })
    if ($needsElevation) { Assert-ElevatedForChange -Change $needsElevation -Command 'sudo scoop install MarkMichaelis/SshOwnerAccess' }

    $done = { param($change) Write-Host "SSH owner access: $($script:ChangeDescription[$change])." }
    if ($changes.Contains('ConfigEntry')) {
        Add-SshConfigHostEntry -Path $paths.Config -Entry (New-SshConfigHostEntry -Computer $computer -Account $account)
        & $done 'ConfigEntry'
    }
    if ($changes.Contains('SudoKeyPair')) {
        New-SudoKeyPair -Path $paths.SudoKey
        & $done 'SudoKeyPair'
    }
    if ($changes.Contains('SshBin')) { Install-SshBin; & $done 'SshBin' }
    if ($changes.Contains('SudoKeyCopy')) { Install-SudoKeyCopy -Account $account -SourcePath $paths.SudoKey; & $done 'SudoKeyCopy' }
    if ($changes.Contains('SudoProfile')) { Set-SudoProfileBlock; & $done 'SudoProfile' }
    if ($changes.Contains('TrustSudoKey')) {
        $sudoBody = Get-SshKeyBody (@(Get-Content -LiteralPath $paths.SudoPublicKey) | Where-Object { $_.Trim() } | Select-Object -First 1)
        if (-not $sudoBody) { throw "SSH owner access: $($paths.SudoPublicKey) holds no SSH public key." }
        Write-AuthorizedKeyLine -Path $keysPath -Line (Update-AuthorizedKeyLine -Line @(Get-AuthorizedKeyLine -Path $keysPath) -Want (Get-SudoKeyLine $sudoBody))
        & $done 'TrustSudoKey'
    }

    if ($elevated) {
        # The way back in comes first: without an elevated sudo session, the
        # shared key's line is not touched.
        if ((Get-SshSessionElevation @ssh -KeyPath $paths.SudoKey) -ne $true) {
            throw "SSH owner access: the sudo key is trusted in administrators_authorized_keys, but it does not open an elevated session as $account, so the shared key was left as it was. Check that sshd is running and see why with: ssh -v -o BatchMode=yes -o IdentitiesOnly=yes -o HostKeyAlias=$($computer.ToLowerInvariant()) -i `"$($paths.SudoKey)`" -l $account localhost exit"
        }
        $before = @(Get-AuthorizedKeyLine -Path $keysPath)
        $hadSharedKey = [bool](@($before | Where-Object { (Get-SshKeyBody $_) -ceq $keyBody }).Count)
        $proven = $false
        try {
            if ($changes.Contains('NormalKey')) {
                Write-AuthorizedKeyLine -Path $keysPath -Line (Update-AuthorizedKeyLine -Line $before -Want (Get-NormalKeyLine $keyBody))
            }
            $normal = Get-SshSessionElevation @ssh -KeyPath $paths.Key
            $proven = $normal -eq $false
        } finally {
            # Any way out but a proven non-elevated session -- a failed check,
            # an error, Ctrl+C -- puts the shared key's line back.
            if (-not $proven -and $changes.Contains('NormalKey')) { Write-AuthorizedKeyLine -Path $keysPath -Line $before }
        }
        if (-not $proven) {
            $what = if ($null -eq $normal) { 'does not sign in' } else { 'still opens an elevated session' }
            if ($changes.Contains('NormalKey')) { $what += '; its line was put back as it was' }
            throw "SSH owner access: the shared key $what as $account. 'sudo' sign-in still works. See why with: ssh -v -o BatchMode=yes -o IdentitiesOnly=yes -o HostKeyAlias=$($computer.ToLowerInvariant()) -i `"$($paths.Key)`" -l $account localhost exit"
        }
        if ($changes.Contains('NormalKey')) {
            # Uninstall removes the shared key only when this added it (#651).
            if (-not $hadSharedKey) { Set-Content -LiteralPath (Get-AddedSharedKeyMarkerPath) -Value 'The shared key was added by SshOwnerAccess; uninstalling it removes the key.' }
            & $done 'NormalKey'
        }
        if ($changes.Contains('KeyFileAcl')) { Set-AuthorizedKeysAcl -Path $keysPath; & $done 'KeyFileAcl' }
    }

    $warned = $false
    # Every run, so a PC with an older shared-key line hears about it.
    if ((Test-SshExitCode @ssh -KeyPath $paths.Key) -eq $false) {
        $warned = $true
        $fix = "check the shared key's command= line in administrators_authorized_keys against sshd's DefaultShell"
        if (-not $elevated) { $fix = "install this again elevated (sudo scoop install MarkMichaelis/SshOwnerAccess); if that does not fix it, $fix" }
        Write-Warning "SSH owner access: in an SSH session as $account, a command's exit code does not come back (ssh $($computer.ToLowerInvariant()) 'exit 7' should end with 7). To fix it, $fix."
    }
    if ($changes.Count -or $elevated) {
        if (-not (Test-SudoFromNormalSession @ssh -KeyPath $paths.Key)) {
            $warned = $true
            Write-Warning "SSH owner access: in a non-elevated SSH session as $account, sudo did not run elevated. Check that $account can read $(Get-SudoKeyCopyPath $account) and that only SYSTEM, Administrators and $account have access to it, then install this again."
        }
    }

    $missing = @()
    $want = @(Get-WantedSafeDirectory)
    if ($want) {
        # SSH access is in place by now; git trust is a convenience on top,
        # so a failure here warns rather than failing the install.
        try {
            $have = @(Get-AccountSafeDirectory @ssh -KeyPath $paths.Key)
            $missing = @(Get-SafeDirectoryToAdd -Have $have -Want $want)
            if ($missing) {
                Add-AccountSafeDirectory @ssh -KeyPath $paths.Key -Directory $missing
                Write-Host "SSH owner access: $account now trusts $($missing -join ', ') for git."
            }
        } catch {
            $missing = @()
            $warned = $true
            Write-Warning "$($_.Exception.Message) -- so git safe.directory for $account was not checked. Install this again once that is fixed."
        }
    }
    $how = "From any of your PCs: ssh $($computer.ToLowerInvariant()) (signs in as $account, not elevated); in that session, sudo <command> runs it elevated and sudo alone opens an elevated shell."
    if ($changes.Count -eq 0 -and -not $missing -and -not $warned) {
        Write-Host "SSH owner access: already set up; nothing to change. $how"
        return
    }
    Write-Host "SSH owner access: ready. $how"
}

function Uninstall-SshOwnerAccess {
    <#
    .SYNOPSIS
        Stop trusting the shared and sudo keys, and remove the launcher and
        the sudo profile block. Idempotent.
    .DESCRIPTION
        Removes every line holding the current sudo key or tagged
        MarkMichaelis-Dropbox-sudo, so a rotated or deleted key is removed too.
        The shared key's lines (its current key, or tagged
        MarkMichaelis-Dropbox-shared) go only when the install added the key
        itself, as a record from that install shows (#651). Without that
        record, the shared key stays: its line loses only the launcher's
        forced command, and keeps any other option. An install from before
        #651 left no record, so its shared key stays trusted; remove that line
        by hand if it should go. After a failed install, no key changes.
        Unelevated, the key file cannot be read, and a failed sign-in proves
        nothing (sshd may only be stopped), so it then needs elevation
        whenever there is anything to remove. The sudo key pair stays in
        Dropbox: other PCs use it.
    #>
    [CmdletBinding()]
    param()
    $keysPath = Get-AdministratorsAuthorizedKeysPath
    $bin = Get-SshBinPath
    $keep = 'The config entry, git safe.directory and the shared keys in Dropbox stay.'
    $hasKeys = Test-Path -LiteralPath $keysPath
    $hasBin = Test-Path -LiteralPath $bin
    $sudoCopies = Split-Path (Get-SudoKeyCopyPath 'x') -Parent
    $hasSudoCopies = Test-Path -LiteralPath $sudoCopies
    $profilePath = Get-SudoProfilePath
    $profileText = if (Test-Path -LiteralPath $profilePath -PathType Leaf) { [IO.File]::ReadAllText($profilePath) } else { '' }
    $hasProfile = try {
        # Update-TextBlock throws on a damaged block; a whole block is there to remove.
        $null = Update-TextBlock -Text $profileText -Block @() -Begin $script:ProfileBegin -End $script:ProfileEnd
        @($profileText -split "\r?\n") -contains $script:ProfileBegin
    } catch {
        # A damaged block must not stop the keys from being revoked.
        Write-Warning "$($_.Exception.Message) The sudo profile block in $profilePath was left alone."
        $false
    }
    $hasMarker = Test-Path -LiteralPath (Get-AddedSharedKeyMarkerPath)
    if (-not ($hasKeys -or $hasBin -or $hasSudoCopies -or $hasProfile -or $hasMarker)) {
        Write-Host "SSH owner access: nothing to undo. $keep"
        return
    }
    if (-not (Test-IsElevated)) {
        throw "SSH owner access: nothing was changed. Removing the trusted keys, the launcher, the sudo key copies and the sudo profile block takes an elevated (Run as administrator) PowerShell, e.g. 'sudo scoop uninstall SshOwnerAccess'."
    }

    if ($hasKeys) {
        $readBody = { param($pub) if (Test-Path -LiteralPath $pub -PathType Leaf) { Get-SshKeyBody (@(Get-Content -LiteralPath $pub) | Where-Object { $_.Trim() } | Select-Object -First 1) } }
        $sharedBody = $null
        $sudoBody = $null
        try {
            $paths = Get-SharedSshPath
            $sharedBody = & $readBody $paths.PublicKey
            $sudoBody = & $readBody $paths.SudoPublicKey
        } catch { }   # no Data folder: the tags still find the lines
        $addedShared = Test-Path -LiteralPath (Get-AddedSharedKeyMarkerPath) -PathType Leaf
        $lines = @(Get-AuthorizedKeyLine -Path $keysPath)
        $keptShared = $false
        $droppedLauncher = $false
        $kept = @(foreach ($line in $lines) {
                $body = Get-SshKeyBody $line
                $tag = if ($body) { ($line.Trim() -split '\s+')[-1] }
                if ($body -and (($sudoBody -and $body -ceq $sudoBody) -or $tag -ceq $script:SudoKeyTag)) { continue }
                if ($body -and (($sharedBody -and $body -ceq $sharedBody) -or $tag -ceq $script:KeyTag)) {
                    if ($addedShared) { continue }
                    # No record shows this install added the key, so it stays.
                    # Only the launcher's forced command goes, as the launcher
                    # goes; any other option (from=, no-pty, ...) stays (#651).
                    $keptShared = $true
                    # Find the key as written: a hand-edited line may hold a tab
                    # or several spaces between its type and its key.
                    $type, $key = $body -split ' ', 2
                    $found = [regex]::Match($line, "(?<=^|\s)$([regex]::Escape($type))\s+$([regex]::Escape($key))")
                    if ($found.Success) {
                        $options = $line.Substring(0, $found.Index).Trim()
                        $rest = $line.Substring($found.Index)
                        $launcherOption = "command=`"[^`"]*$([regex]::Escape($script:LauncherName))[^`"]*`""
                        $left = $options -replace "^$launcherOption,?|,$launcherOption(?=,|$)", ''
                        if ($left -cne $options) {
                            $droppedLauncher = $true
                            if ($left) { "$left $rest" } else { $rest }
                            continue
                        }
                    }
                }
                $line
            })
        $what = if (-not $keptShared) { 'the shared and sudo keys no longer sign in here' }
        else {
            $how = if ($droppedLauncher) { ', without the launcher' } else { '' }
            "the sudo key no longer signs in here. The shared key stays trusted$($how): no record shows this install added it (#651)"
        }
        if ($lines.Count -eq 0 -or $kept.Count -eq 0) {
            # No key left (or an empty file an interrupted install left):
            # remove the file, so a later unelevated run sees nothing to undo.
            Remove-Item -LiteralPath $keysPath -Force
            Write-Host "SSH owner access: $what."
        } elseif (($kept -join "`n") -cne ($lines -join "`n")) {
            Write-AuthorizedKeyLine -Path $keysPath -Line $kept
            Write-Host "SSH owner access: $what."
        }
    }
    # Whatever happened to the key file, the record goes with the package.
    $marker = Get-AddedSharedKeyMarkerPath
    if (Test-Path -LiteralPath $marker) { Remove-Item -LiteralPath $marker -Force }
    if ($hasProfile) {
        Set-SudoProfileBlock -Remove
        Write-Host 'SSH owner access: removed sudo for SSH sessions from the machine-wide PowerShell profile.'
    }
    if ($hasSudoCopies) {
        Remove-Item -LiteralPath $sudoCopies -Recurse -Force
        Write-Host "SSH owner access: removed this PC's copies of the sudo key ($sudoCopies)."
    }
    if ($hasBin) {
        try {
            Remove-Item -LiteralPath $bin -Recurse -Force -ErrorAction Stop
            Write-Host "SSH owner access: removed $bin."
        } catch {
            Write-Warning "SSH owner access: could not remove $bin ($($_.Exception.Message)); an open SSH session may still use the launcher. Uninstall again once it has ended."
        }
    }
    Write-Host "SSH owner access: undone. $keep"
}


# Main orchestration: runs only when invoked (not when dot-sourced by tests).
if ($MyInvocation.InvocationName -ne '.') {
    if ($Uninstall) { Uninstall-SshOwnerAccess } else { Install-SshOwnerAccess }
}
