#requires -Version 7.0
<#
.SYNOPSIS
    Make this PC reachable over SSH from the owner's other PCs, as a local
    administrator account, with the key and config shared through Dropbox --
    or, with -Uninstall, stop trusting that key.

.DESCRIPTION
    Opt-in (#615): it lets anyone holding the shared key run commands here as
    an administrator, so no bundle declares it and Install-Package '*' never
    adds it. Install it by name. It depends on OpenSSHServer, which installs
    and opens sshd.

    Why a local account: Windows OpenSSH cannot sign in a work (Entra ID /
    Azure AD) account with a key (PowerShell/Win32-OpenSSH#1787). Sessions
    sign in as a local account, or one linked to a personal Microsoft
    account, that is an administrator here. This package never creates one.

    The shared files live in $env:Data\Profile\.ssh (what ~\.ssh links to
    through GitLinkSshToData, #563): the key id_ed25519 and its .pub, and
    the config.

    Install brings the machine to this state, changing only what differs:
      1. The shared config has an entry for this PC -- 'Host <pc> <PC>' with
         HostName, User and IdentityFile ~/.ssh/id_ed25519 -- so every PC
         that shares the config reaches this one with 'ssh <pc>'. An entry
         that already names this PC is left as it is, and its User is the
         account sessions sign in as.
      2. The account: the User of that entry; without one, the only enabled
         local administrator other than the built-in Administrator. With
         several, it stops and names them: add the entry by hand.
      3. The shared public key is a line in
         C:\ProgramData\ssh\administrators_authorized_keys (the only key file
         sshd reads for an administrator), tagged MarkMichaelis-Dropbox-shared.
         A line with the same key under any tag counts. The file's access
         list is SYSTEM and Administrators only, which sshd requires.
      4. The account trusts the owner's git folders that exist here (D:\Git,
         C:\Git) as safe.directory, so git works on the owner's clones in an
         SSH session. This runs over SSH as the account itself, so the
         account's own .gitconfig is written by it.

    Only reading or changing administrators_authorized_keys needs
    elevation. Without it, a working key sign-in as the account stands in
    for reading the file, so a run on a PC that is already set up is a no-op
    from any shell (scoop update included). When the key still has to be
    trusted, an unelevated run fails before changing anything.

    administrators_authorized_keys applies to every administrator account,
    so the shared key signs in as any of them, not only the account named in
    the config: treat the key as administrator access to this PC.

    Uninstall removes the shared key's line from
    administrators_authorized_keys, and any line with its tag. It keeps the
    config entry (other PCs still name this one) and safe.directory.

.PARAMETER Uninstall
    Stop trusting the shared key instead of installing.

.EXAMPLE
    scoop install MarkMichaelis/SshOwnerAccess

.EXAMPLE
    .\SshOwnerAccess.ps1 -Uninstall
#>
[CmdletBinding()]
param([switch]$Uninstall)

$script:KeyName = 'id_ed25519'
$script:KeyTag = 'MarkMichaelis-Dropbox-shared'
$script:GitFolder = @('D:\Git', 'C:\Git')
# Well-known SIDs: LocalSystem and BUILTIN\Administrators.
$script:KeyFileSid = @('S-1-5-18', 'S-1-5-32-544')

$script:ChangeDescription = @{
    ConfigEntry = 'add an entry for this PC to the shared SSH config'
    TrustKey    = 'trust the shared SSH key for administrator sign-in'
    KeyFileAcl  = 'limit administrators_authorized_keys to SYSTEM and Administrators'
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
        PublicKey = Join-Path $folder "$script:KeyName.pub"
        Config    = Join-Path $folder 'config'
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
        '-o', 'BatchMode=yes', '-o', 'IdentitiesOnly=yes', '-o', 'StrictHostKeyChecking=accept-new', '-o', 'ConnectTimeout=20'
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

function Test-SshSignIn {
    <#
    .SYNOPSIS
        Whether the shared key signs in to this PC as the account -- what a
        trusted key amounts to, checked without elevation.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Account,
        [Parameter(Mandatory)][string]$Computer,
        [Parameter(Mandatory)][string]$KeyPath
    )
    return (Invoke-SshAsAccount -Account $Account -Computer $Computer -KeyPath $KeyPath -Script 'exit 0').ExitCode -eq 0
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

function Install-SshOwnerAccess {
    <#
    .SYNOPSIS
        Make this PC reachable with the shared key. Idempotent.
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

    $changes = [System.Collections.Generic.List[string]]::new()
    if (-not $entry.Found) { $changes.Add('ConfigEntry') }
    if (Test-IsElevated) {
        $lines = Get-AuthorizedKeyLine -Path $keysPath
        if (-not ($lines | Where-Object { (Get-SshKeyBody $_) -ceq $keyBody })) { $changes.Add('TrustKey') }
        elseif (-not (Test-AuthorizedKeysAcl -Acl (Get-Acl -LiteralPath $keysPath))) { $changes.Add('KeyFileAcl') }
    } elseif (-not (Test-SshSignIn -Account $account -Computer $computer -KeyPath $paths.Key)) {
        # Unelevated, the key file cannot be read; a key that does not sign
        # in has to be (re)trusted.
        $changes.Add('TrustKey')
    }
    $needsElevation = @($changes | Where-Object { $_ -ne 'ConfigEntry' })
    if ($needsElevation) { Assert-ElevatedForChange -Change $changes -Command 'sudo scoop install MarkMichaelis/SshOwnerAccess' }

    foreach ($change in $changes) {
        switch ($change) {
            'ConfigEntry' { Add-SshConfigHostEntry -Path $paths.Config -Entry (New-SshConfigHostEntry -Computer $computer -Account $account) }
            'TrustKey'    {
                # A new file gets its access list before any key is in it.
                if (-not (Test-Path -LiteralPath $keysPath -PathType Leaf)) {
                    [IO.File]::WriteAllText($keysPath, '')
                    Set-AuthorizedKeysAcl -Path $keysPath
                    Add-TextLine -Path $keysPath -Line "$keyBody $script:KeyTag"
                } else {
                    Add-TextLine -Path $keysPath -Line "$keyBody $script:KeyTag"
                    Set-AuthorizedKeysAcl -Path $keysPath
                }
            }
            'KeyFileAcl'  { Set-AuthorizedKeysAcl -Path $keysPath }
        }
        Write-Host "SSH owner access: $($script:ChangeDescription[$change])."
    }

    # Elevated, the file was read rather than a sign-in tried: prove the key
    # actually signs in (sshd running, access list accepted, host key known).
    if ((Test-IsElevated) -and -not (Test-SshSignIn -Account $account -Computer $computer -KeyPath $paths.Key)) {
        throw "SSH owner access: the shared key is trusted in administrators_authorized_keys, but signing in as $account still fails. Check that sshd is running and see why with: ssh -v -o BatchMode=yes -o IdentitiesOnly=yes -o HostKeyAlias=$($computer.ToLowerInvariant()) -i `"$($paths.Key)`" -l $account localhost exit"
    }

    $missing = @()
    $gitUnchecked = $false
    $want = @(Get-WantedSafeDirectory)
    if ($want) {
        # SSH access is in place by now; git trust is a convenience on top,
        # so a failure here warns rather than failing the install.
        try {
            $have = @(Get-AccountSafeDirectory -Account $account -Computer $computer -KeyPath $paths.Key)
            $missing = @(Get-SafeDirectoryToAdd -Have $have -Want $want)
            if ($missing) {
                Add-AccountSafeDirectory -Account $account -Computer $computer -KeyPath $paths.Key -Directory $missing
                Write-Host "SSH owner access: $account now trusts $($missing -join ', ') for git."
            }
        } catch {
            $missing = @()
            $gitUnchecked = $true
            Write-Warning "$($_.Exception.Message) -- so git safe.directory for $account was not checked. Install this again once that is fixed."
        }
    }
    if ($changes.Count -eq 0 -and -not $missing -and -not $gitUnchecked) {
        Write-Host "SSH owner access: already set up; nothing to change. From any of your PCs: ssh $($computer.ToLowerInvariant()) (signs in as $account)."
        return
    }
    Write-Host "SSH owner access: ready. From any of your PCs: ssh $($computer.ToLowerInvariant()) (signs in as $account)."
}

function Uninstall-SshOwnerAccess {
    <#
    .SYNOPSIS
        Stop trusting the shared key. Idempotent; a no-op when no key file
        exists or it holds no shared key.
    .DESCRIPTION
        Removes every line holding the current shared key and every line
        tagged MarkMichaelis-Dropbox-shared, so a rotated or deleted key is
        removed too. Unelevated, the key file cannot be read, and a failed
        sign-in proves nothing (sshd may only be stopped), so it then needs
        elevation whenever the file exists.
    #>
    [CmdletBinding()]
    param()
    $keysPath = Get-AdministratorsAuthorizedKeysPath
    $keep = 'The config entry and git safe.directory stay.'
    if (-not (Test-Path -LiteralPath $keysPath)) {
        Write-Host "SSH owner access: there is no administrators_authorized_keys; nothing to undo. $keep"
        return
    }
    if (-not (Test-IsElevated)) {
        throw "SSH owner access: nothing was changed. Removing the shared key from administrators_authorized_keys takes an elevated (Run as administrator) PowerShell, e.g. 'sudo scoop uninstall SshOwnerAccess'."
    }

    $keyBody = try {
        $paths = Get-SharedSshPath
        Get-SshKeyBody (@(Get-Content -LiteralPath $paths.PublicKey) | Where-Object { $_.Trim() } | Select-Object -First 1)
    } catch { $null }
    $lines = Get-AuthorizedKeyLine -Path $keysPath
    $kept = @($lines | Where-Object {
        $body = Get-SshKeyBody $_
        -not (($keyBody -and $body -ceq $keyBody) -or ($body -and ($_.Trim() -split '\s+')[-1] -ceq $script:KeyTag))
    })
    if ($lines.Count -eq 0) {
        # An empty file left by an interrupted install: nothing to keep.
        Remove-Item -LiteralPath $keysPath -Force
        Write-Host "SSH owner access: removed an empty administrators_authorized_keys; nothing else to undo. $keep"
        return
    }
    if ($kept.Count -eq $lines.Count) {
        Write-Host "SSH owner access: the shared key is not trusted here; nothing to undo. $keep"
        return
    }
    $text = [IO.File]::ReadAllText($keysPath)
    $nl = Get-FileNewLine $text
    if ($kept) {
        [IO.File]::WriteAllText($keysPath, ($kept -join $nl) + $nl, [Text.UTF8Encoding]::new($false))
    } else {
        # No key left: remove the file, so a later unelevated run sees
        # there is nothing to undo.
        Remove-Item -LiteralPath $keysPath -Force
    }
    Write-Host "SSH owner access: the shared key no longer signs in here. $keep"
}

# Main orchestration: runs only when invoked (not when dot-sourced by tests).
if ($MyInvocation.InvocationName -ne '.') {
    if ($Uninstall) { Uninstall-SshOwnerAccess } else { Install-SshOwnerAccess }
}
