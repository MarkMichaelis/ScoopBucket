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
    [pscustomobject]@{ Name = 'gdrive-enable';           Type = 'drive';    Account = 'mark@enable.org';      Kind = '';         Label = 'Google Drive' }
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
- A remote that is missing: ask the user to run this in a PowerShell 7 (pwsh) window, which opens a browser sign-in for each missing remote: ``$($script:SignInCommand)``. A remote whose sign-in expired: ``rclone config reconnect <remote>:``.
"@
    $text = $text -replace "`r`n", "`n"
    if ((Test-Path -LiteralPath $path) -and ((Get-Content -Raw -LiteralPath $path) -replace "`r`n", "`n") -ceq $text) { return }
    New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null
    [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
    Write-Host "  rclone remotes: told Claude Code agents about the remotes ($path)."
}

function Test-Interactive {
    # A prompt is only seen when both input and output are the console:
    # Install-Package captures a scoop install's output, so a prompt there
    # would be invisible and the install would look hung.
    try {
        [Environment]::UserInteractive -and
            -not [Console]::IsInputRedirected -and -not [Console]::IsOutputRedirected -and
            $Host.Name -eq 'ConsoleHost' -and
            -not ($env:CI -and $env:CI -notin 'false', '0') -and
            -not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^-noni' })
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

function Test-SignedInAccount($Remote, $AllConfig) {
    # Returns '' when the new remote looks like the account it should be;
    # otherwise why not. For OneDrive the address itself cannot be read with
    # rclone's permissions, so it checks the drive type and that no other of
    # these remotes already has the same drive.
    $config = if ($AllConfig) { $AllConfig[$Remote.Name] }
    if (-not $config) { return 'rclone did not save the remote.' }
    if ($Remote.Type -eq 'onedrive') {
        if ($config.drive_type -ne $Remote.Kind) {
            return "it is a $($config.drive_type) OneDrive, not $($Remote.Kind). Sign in with the $($Remote.Label) account."
        }
        if ($config.drive_id) {
            foreach ($other in $script:remotes.Name) {
                if ($other -ne $Remote.Name -and $AllConfig[$other] -and $AllConfig[$other].drive_id -eq $config.drive_id) {
                    return "it is the same drive as remote '$other', so the browser used that account."
                }
            }
        }
        return ''
    }
    try {
        $token = ($config.token | ConvertFrom-Json).access_token
        $about = Invoke-RestMethod -Uri 'https://www.googleapis.com/drive/v3/about?fields=user' -Headers @{ Authorization = "Bearer $token" }
        $email = $about.user.emailAddress
    } catch {
        Write-Warning "  rclone remotes: could not check which account '$($Remote.Name)' signed in to ($($_.Exception.Message)). Kept it; check it with: rclone about $($Remote.Name):"
        return ''
    }
    if ($email -ine $Remote.Account) { return "it signed in as $email." }
    ''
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

    $existing = @(rclone listremotes 2>$null | ForEach-Object { "$_".Trim().TrimEnd(':') } | Where-Object { $_ })
    if ($LASTEXITCODE -ne 0) { throw "rclone remotes: 'rclone listremotes' failed (exit $LASTEXITCODE)." }
    $missing = @($script:remotes | Where-Object { $existing -notcontains $_.Name })
    if (-not $missing) {
        Write-Host '  rclone remotes: every remote is already signed in.'
        return
    }
    if (-not (Test-Interactive)) {
        Write-Notice "  rclone remotes: no browser sign-in started, because this run cannot show a prompt. Not signed in yet: $($missing.Name -join ', '). To sign in, run this in a PowerShell 7 (pwsh) window: $($script:SignInCommand)"
        return
    }

    $failed = @()
    foreach ($remote in $missing) {
        Write-Host ''
        Write-Host "  rclone remotes: '$($remote.Name)' needs a browser sign-in as $($remote.Account) ($($remote.Label))."
        if ($remote.Type -eq 'onedrive' -and $remote.Account -eq 'mark@michaelis.net') {
            Write-Host '  This address has both a personal and a work account. When Microsoft asks, pick the one named above.'
        }
        Write-Host '  rclone waits until the browser sign-in finishes. If you close the tab, press Ctrl+C.'
        $answer = Read-Host '  Press Enter to sign in, or type s to skip this one'
        if ($answer -match '^\s*s') { Write-Host "  Skipped '$($remote.Name)'."; continue }

        # stdout is dropped: after a sign-in rclone prints the saved section,
        # tokens included. Its browser instructions go to stderr and still show.
        $authUrl = "auth_url=$(Get-AuthUrl $remote)"
        if ($remote.Type -eq 'drive') { rclone config create $remote.Name drive scope=drive $authUrl | Out-Null }
        else { rclone config create $remote.Name onedrive $authUrl | Out-Null }
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "  rclone remotes: sign-in for '$($remote.Name)' failed (exit $LASTEXITCODE)."
            rclone config delete $remote.Name 2>$null | Out-Null
            $failed += $remote.Name
            continue
        }

        $dump = rclone config dump 2>$null | Out-String
        $all = if ($LASTEXITCODE -eq 0 -and $dump.Trim()) { $dump | ConvertFrom-Json -AsHashtable }
        $problem = Test-SignedInAccount -Remote $remote -AllConfig $all
        if ($problem) {
            Write-Warning "  rclone remotes: '$($remote.Name)' is the wrong account: $problem Removed it."
            rclone config delete $remote.Name 2>$null | Out-Null
            $failed += $remote.Name
            continue
        }
        $checked = if ($remote.Type -eq 'onedrive') { ' (drive type checked; OneDrive does not let rclone read the address)' } else { " (account $($remote.Account) checked)" }
        Write-Host "  rclone remotes: '$($remote.Name)' is signed in$checked. Space:"
        rclone about "$($remote.Name):"
    }

    # A warning, not a throw: a throw would leave scoop's install unfinished,
    # and then the retry command below could not find the script.
    if ($failed) {
        Write-Warning "rclone remotes: not signed in: $($failed -join ', '). To retry, run this in a PowerShell 7 (pwsh) window: $($script:SignInCommand)"
    }
}

# Dot-sourcing (the tests) only defines the functions.
if ($MyInvocation.InvocationName -ne '.') { Invoke-RcloneRemotes }
