#requires -Version 7.0
# rclone remotes for the owner's cloud drives (#665): signs rclone in to each
# OneDrive and Google Drive account below, one browser sign-in per account,
# and tells Claude Code agents which remotes exist.
#
# Owner only: does nothing until $env:Data (the owner's synced folder) is set,
# like the other personal items, so another person's PC never gets the
# owner's accounts.
#
# Twice-runnable: a remote that already exists is left as it is, so a second
# run asks for no sign-in. To redo one, delete it (rclone config delete
# <name>) and run this script again.
#
# Never blocks: when it cannot prompt (Install-Package captures a scoop
# install's output, a scheduled task, CI, redirected input or output,
# pwsh -NonInteractive) every sign-in is skipped with a message that names
# the command to run instead.
#
# Tokens stay in this PC's own rclone.conf (%APPDATA%\rclone): OneDrive
# rotates its refresh token on use, so one config shared through Dropbox
# would break on the other PCs.

$ErrorActionPreference = 'Stop'

$script:remotes = @(
    [pscustomobject]@{ Name = 'onedrive-michaelis';      Type = 'onedrive'; Account = 'mark@michaelis.net';   Kind = 'personal'; Label = 'OneDrive Personal' }
    [pscustomobject]@{ Name = 'onedrive-michaelis-work'; Type = 'onedrive'; Account = 'mark@michaelis.net';   Kind = 'business'; Label = 'OneDrive for Business (work or school account)' }
    [pscustomobject]@{ Name = 'onedrive-intellitect';    Type = 'onedrive'; Account = 'mark@intellitect.com'; Kind = 'personal'; Label = 'OneDrive Personal' }
    [pscustomobject]@{ Name = 'gdrive-michaelis';        Type = 'drive';    Account = 'mark@michaelis.net';   Kind = '';         Label = 'Google Drive' }
    [pscustomobject]@{ Name = 'gdrive-enable';           Type = 'drive';    Account = 'mark@enable.org';      Kind = '';         Label = 'Google Drive'; Aliases = @('mark@enabl.org') }
)

# The command that signs in the remotes still missing. A scoop install that
# skipped them counts as installed, so installing again would do nothing.
$script:SignInCommand = '& "$(scoop prefix RcloneRemotes)\RcloneRemotes.ps1"'

function Write-Notice([string]$Message) {
    # stderr: Install-Package captures a scoop install's stdout (Write-Host
    # included), so a line the owner must act on goes where it still shows.
    [Console]::Error.WriteLine($Message)
}

function Write-AgentNote {
    # Claude Code reads every file in its user rules folder in every project,
    # so this note reaches all its sessions. The file is ours alone: rewritten
    # only when its text changes.
    $claudeHome = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $env:USERPROFILE '.claude' }
    $rulesDir = Join-Path $claudeHome 'rules'
    $path = Join-Path $rulesDir 'rclone-remotes.md'
    $rows = ($script:remotes | ForEach-Object { "| ``$($_.Name):`` | $($_.Account) | $($_.Label) |" }) -join "`n"
    $text = @"
# Cloud drives through rclone

rclone is set up for the owner's cloud drives. Use it for any OneDrive or
Google Drive question or file task. Run ``rclone listremotes`` first: only
the remotes listed there are signed in on this PC.

| Remote | Account | Drive |
|---|---|---|
$rows

- Free space: ``rclone about <remote>:`` (Total, Used, Free, Trashed). Add ``--json`` for numbers.
- List: ``rclone lsf <remote>:<folder>``, or ``rclone lsjson`` for details. Search: ``rclone lsf -R --include "*name*" <remote>:``.
- Copy: ``rclone copy <source> <destination>``. Check: ``rclone check``.
- Ask the user before ``sync``, ``move``, ``delete``, ``purge`` or ``dedupe``: they change or remove files.
- Never print rclone.conf or ``rclone config show`` / ``config dump``: they hold the sign-in tokens.
- Uninstalling the package keeps the remotes and this note; remove a remote with ``rclone config delete <remote>``.
- A remote that is missing: ask the user to run this in a PowerShell 7 (pwsh) window, which opens a browser sign-in for each missing remote: ``$($script:SignInCommand)``. A remote whose sign-in expired: ``rclone config reconnect <remote>:``.
"@
    $text = $text -replace "`r`n", "`n"
    if ((Test-Path -LiteralPath $path) -and ((Get-Content -Raw -LiteralPath $path) -replace "`r`n", "`n") -ceq $text) { return }
    New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null
    [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
    Write-Host "  rclone remotes: told Claude Code agents about the remotes ($path)."
}

function Invoke-Rclone {
    # Every rclone call goes through here: --ask-password=false makes an
    # encrypted rclone.conf fail at once instead of prompting where the
    # prompt may be invisible.
    rclone --ask-password=false @args
}

function Test-CanPrompt {
    # A prompt is only seen when both input and output are this console:
    # Install-Package captures a scoop install's output, so a prompt there
    # would be invisible and the install would look hung. Over SSH the
    # browser sign-in opens on the remote PC's screen, out of reach.
    [OutputType([bool])]
    param(
        [bool]$UserInteractive, [bool]$InputRedirected, [bool]$OutputRedirected,
        [string]$HostName, [string]$CI, [string]$SshConnection, [string[]]$CommandLine
    )
    $UserInteractive -and -not $InputRedirected -and -not $OutputRedirected -and
        $HostName -eq 'ConsoleHost' -and
        -not ($CI -and $CI -notin 'false', '0') -and
        -not $SshConnection -and
        -not ($CommandLine | Where-Object { $_ -match '^-noni' })
}

function Test-Interactive {
    try {
        Test-CanPrompt -UserInteractive ([Environment]::UserInteractive) `
            -InputRedirected ([Console]::IsInputRedirected) -OutputRedirected ([Console]::IsOutputRedirected) `
            -HostName $Host.Name -CI $env:CI -SshConnection $env:SSH_CONNECTION `
            -CommandLine ([Environment]::GetCommandLineArgs())
    } catch { $false }
}

function Get-AuthUrl($Remote) {
    # Names the account on the sign-in page, so the browser does not just
    # reuse whichever account it is already signed in to. Go's oauth2 appends
    # its own parameters with '&' when the URL already has a '?'.
    $hint = [uri]::EscapeDataString($Remote.Account)
    if ($Remote.Type -eq 'onedrive') { "https://login.microsoftonline.com/common/oauth2/v2.0/authorize?prompt=select_account&login_hint=$hint" }
    else { "https://accounts.google.com/o/oauth2/auth?login_hint=$hint" }
}

function Get-CreateArguments($Remote) {
    # rclone's OneDrive scopes plus User.Read, so the check below can read
    # the signed-in address (GET /me) instead of guessing from the drive.
    $auth = "auth_url=$(Get-AuthUrl $Remote)"
    if ($Remote.Type -eq 'drive') { @('config', 'create', $Remote.Name, 'drive', 'scope=drive', $auth) }
    else { @('config', 'create', $Remote.Name, 'onedrive', $auth, 'access_scopes=Files.Read Files.ReadWrite Files.Read.All Files.ReadWrite.All Sites.Read.All offline_access User.Read') }
}

function Get-SignedInAddress($Remote, $Config) {
    # The address the new remote signed in as, or $null when it cannot be
    # read. Throws nothing.
    try {
        $headers = @{ Authorization = "Bearer $(($Config.token | ConvertFrom-Json).access_token)" }
        if ($Remote.Type -eq 'drive') {
            return (Invoke-RestMethod -Uri 'https://www.googleapis.com/drive/v3/about?fields=user' -Headers $headers).user.emailAddress
        }
        $me = Invoke-RestMethod -Uri 'https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName' -Headers $headers
        return @($me.mail, $me.userPrincipalName) | Where-Object { $_ }
    } catch {
        return $null
    }
}

function Test-SignedInAccount($Remote, $AllConfig) {
    # Problem: '' when the new remote is the account it should be, otherwise
    # why not. Verified: whether the signed-in address itself was compared.
    $config = if ($AllConfig) { $AllConfig[$Remote.Name] }
    if (-not $config) { return [pscustomobject]@{ Problem = 'rclone did not save the remote.'; Verified = $false } }
    if ($Remote.Type -eq 'onedrive' -and $config.drive_type -ne $Remote.Kind) {
        return [pscustomobject]@{ Problem = "it is a $($config.drive_type) OneDrive, not $($Remote.Kind). Sign in with the $($Remote.Label) account."; Verified = $false }
    }
    $addresses = @(Get-SignedInAddress -Remote $Remote -Config $config)
    if ($addresses) {
        # Aliases: other addresses of the same account (Google may report
        # either one), accepted as a match.
        $accepted = @($Remote.Account) + @($Remote.PSObject.Properties['Aliases'] | ForEach-Object { $_.Value })
        if (@($addresses | Where-Object { $accepted -contains $_ }).Count -gt 0) { return [pscustomobject]@{ Problem = ''; Verified = $true } }
        return [pscustomobject]@{ Problem = "it signed in as $($addresses[0]), not $($Remote.Account)."; Verified = $true }
    }
    # The address could not be read: fall back to what the config shows. Two
    # of these remotes on one OneDrive means this sign-in reused an account.
    if ($Remote.Type -eq 'onedrive' -and $config.drive_id) {
        foreach ($other in $script:remotes.Name) {
            if ($other -ne $Remote.Name -and $AllConfig[$other] -and $AllConfig[$other].drive_id -eq $config.drive_id) {
                return [pscustomobject]@{ Problem = "it is the same OneDrive as remote '$other', so one of the two signed in to the wrong account. Check '$other' too."; Verified = $false }
            }
        }
    }
    [pscustomobject]@{ Problem = ''; Verified = $false }
}

function Remove-Remote([string]$Name) {
    Invoke-Rclone config delete $Name 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Warning "  rclone remotes: could not remove '$Name' (exit $LASTEXITCODE). It may be half made; remove it with: rclone config delete $Name"
    }
}

function Invoke-RemoteSignIn([object[]]$Missing) {
    # One browser sign-in per remote, each checked. Returns the names that
    # did not end up signed in and the ones kept without an address check.
    $failed = @(); $unverified = @()
    foreach ($remote in $Missing) {
        Write-Host ''
        Write-Host "  rclone remotes: '$($remote.Name)' needs a browser sign-in as $($remote.Account) ($($remote.Label))."
        if ($remote.Type -eq 'onedrive' -and $remote.Account -eq 'mark@michaelis.net') {
            Write-Host '  This address has both a personal and a work account. When Microsoft asks, pick the one named above.'
        }
        Write-Host '  rclone waits until the browser sign-in finishes. If you close the tab, press Ctrl+C.'
        $answer = Read-Host '  Press Enter to sign in, or type s to skip this one'
        if ($answer -match '^\s*s') { Write-Host "  Skipped '$($remote.Name)'."; $failed += $remote.Name; continue }

        # stdout is dropped: after a sign-in rclone prints the saved section,
        # tokens included. Its browser instructions go to stderr and still show.
        $createArgs = Get-CreateArguments $remote
        Invoke-Rclone @createArgs | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "  rclone remotes: sign-in for '$($remote.Name)' failed (exit $LASTEXITCODE)."
            Remove-Remote $remote.Name
            $failed += $remote.Name
            continue
        }

        $all = $null
        try {
            $dump = Invoke-Rclone config dump 2>$null | Out-String
            if ($LASTEXITCODE -eq 0 -and $dump.Trim()) { $all = $dump | ConvertFrom-Json -AsHashtable }
        } catch { $all = $null }
        if (-not $all) {
            Write-Warning "  rclone remotes: could not read rclone's config to check '$($remote.Name)'. Kept it unchecked; check it with: rclone about $($remote.Name):"
            $unverified += $remote.Name
            continue
        }
        $check = Test-SignedInAccount -Remote $remote -AllConfig $all
        if ($check.Problem) {
            Write-Warning "  rclone remotes: '$($remote.Name)' failed the account check: $($check.Problem) Removed it."
            Remove-Remote $remote.Name
            $failed += $remote.Name
            continue
        }
        if (-not $check.Verified) { $unverified += $remote.Name }
        $how = if ($check.Verified) { "signed in as $($remote.Account)" } else { 'signed in (address could not be read)' }
        Write-Host "  rclone remotes: '$($remote.Name)' is $how. Space:"
        Invoke-Rclone about "$($remote.Name):" | Out-Host
    }
    [pscustomobject]@{ Failed = $failed; Unverified = $unverified }
}

function Invoke-RcloneRemotes {
    if (-not $env:Data) {
        Write-Notice "  rclone remotes: `$env:Data is not set, so this is not the owner's PC (or it is not set up yet). Nothing to do. Once Data is set, run this in a PowerShell 7 (pwsh) window to sign in: $($script:SignInCommand)"
        return
    }

    # A PATH from before rclone was installed (same session) does not have it yet.
    if (-not (Get-Command rclone -CommandType Application -ErrorAction SilentlyContinue)) {
        $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
    }
    if (-not (Get-Command rclone -CommandType Application -ErrorAction SilentlyContinue)) {
        throw 'rclone remotes: rclone is not on PATH. Install rclone first (Install-Package -Name rclone).'
    }

    Write-AgentNote

    $existing = @(Invoke-Rclone listremotes 2>$null | ForEach-Object { "$_".Trim().TrimEnd(':') } | Where-Object { $_ })
    if ($LASTEXITCODE -ne 0) { throw "rclone remotes: 'rclone listremotes' failed (exit $LASTEXITCODE). If rclone.conf is encrypted, set RCLONE_CONFIG_PASS first." }
    $missing = @($script:remotes | Where-Object { $existing -notcontains $_.Name })
    if (-not $missing) {
        Write-Host '  rclone remotes: every remote is already signed in.'
        return
    }
    if (-not (Test-Interactive)) {
        Write-Notice "  rclone remotes: no browser sign-in started, because this run cannot show a prompt. Not signed in yet: $($missing.Name -join ', '). To sign in, run this in a PowerShell 7 (pwsh) window on this PC (not over SSH): $($script:SignInCommand)"
        return
    }

    $result = Invoke-RemoteSignIn -Missing $missing
    if ($result.Unverified) {
        Write-Host "  rclone remotes: kept without an address check: $($result.Unverified -join ', '). Check each with: rclone about <remote>:"
    }
    # A warning, not a throw: a throw would leave scoop's install unfinished,
    # and then the retry command below could not find the script.
    if ($result.Failed) {
        Write-Warning "rclone remotes: not signed in: $($result.Failed -join ', '). To retry, run this in a PowerShell 7 (pwsh) window: $($script:SignInCommand)"
    }
}

# Dot-sourcing (the tests) only defines the functions.
if ($MyInvocation.InvocationName -ne '.') { Invoke-RcloneRemotes }
