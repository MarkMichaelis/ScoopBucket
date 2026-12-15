# rclone remotes for the owner's cloud drives (#665): signs rclone in to each
# OneDrive and Google Drive account below, one browser sign-in per account,
# and tells Claude Code agents which remotes exist.
#
# Twice-runnable: a remote that already exists is left as it is, so a second
# run asks for no sign-in. To redo one, delete it (rclone config delete
# <name>) and install this again.
#
# Never blocks: in a non-interactive run (scheduled task, CI, redirected
# input, pwsh -NonInteractive) every sign-in is skipped with a message.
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

function Write-AgentNote {
    # Claude Code reads every file in ~/.claude/rules in every project, so
    # this note reaches all its sessions. The file is ours alone: rewritten
    # only when its text changes.
    $rulesDir = Join-Path $env:USERPROFILE '.claude\rules'
    $path = Join-Path $rulesDir 'rclone-remotes.md'
    $rows = ($script:remotes | ForEach-Object { "| ``$($_.Name):`` | $($_.Account) | $($_.Label) |" }) -join "`n"
    $text = @"
# Cloud drives through rclone

rclone is signed in to the owner's cloud drives. Use it for any OneDrive or
Google Drive question or file task. Run ``rclone listremotes`` to see which
remotes are signed in on this PC.

| Remote | Account | Drive |
|---|---|---|
$rows

- Free space: ``rclone about <remote>:`` (Total, Used, Free, Trashed). Add ``--json`` for numbers.
- List: ``rclone lsf <remote>:<folder>``, or ``rclone lsjson`` for details. Search: ``rclone lsf -R --include "*name*" <remote>:``.
- Copy: ``rclone copy <source> <destination>``. Check: ``rclone check``.
- Ask the user before ``sync``, ``move``, ``delete``, ``purge`` or ``dedupe``: they change or remove files.
- Never print rclone.conf or ``rclone config show``: it holds the sign-in tokens.
- A remote that is missing or fails to sign in: the user re-installs the RcloneRemotes package (``scoop install RcloneRemotes``), which opens the browser sign-in.
"@
    $text = $text -replace "`r`n", "`n"
    if ((Test-Path -LiteralPath $path) -and ((Get-Content -Raw -LiteralPath $path) -replace "`r`n", "`n") -ceq $text) { return }
    New-Item -ItemType Directory -Path $rulesDir -Force | Out-Null
    [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($false))
    Write-Host "  rclone remotes: told Claude Code agents about the remotes ($path)."
}

function Test-Interactive {
    try {
        [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
            $Host.Name -eq 'ConsoleHost' -and
            -not ($env:CI -and $env:CI -notin 'false', '0') -and
            -not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^-noni(nteractive)?$' })
    } catch { $false }
}

function Test-SignedInAccount($Remote, $AllConfig) {
    # Returns '' when the new remote is the account it should be; otherwise
    # why not. The browser may reuse an account it is already signed in to.
    $config = $AllConfig[$Remote.Name]
    if (-not $config) { return 'rclone did not save the remote.' }
    if ($Remote.Type -eq 'onedrive') {
        if ($config.drive_type -ne $Remote.Kind) {
            return "it is a $($config.drive_type) OneDrive, not $($Remote.Kind). Sign in with the $($Remote.Label) account."
        }
        foreach ($other in $AllConfig.Keys) {
            if ($other -ne $Remote.Name -and $AllConfig[$other].type -eq 'onedrive' -and $AllConfig[$other].drive_id -eq $config.drive_id) {
                return "it is the same drive as remote '$other', so the browser used that account."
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
    # A PATH from before rclone was installed (same session) does not have it yet.
    $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User')) -join ';'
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
        Write-Host "  rclone remotes: not an interactive session, so no browser sign-in was started. Not signed in yet: $($missing.Name -join ', '). Install RcloneRemotes again from a normal PowerShell window to sign in."
        return
    }

    $failed = @()
    foreach ($remote in $missing) {
        Write-Host ''
        Write-Host "  rclone remotes: '$($remote.Name)' needs a browser sign-in as $($remote.Account) ($($remote.Label))."
        if ($remote.Type -eq 'onedrive' -and $remote.Account -eq 'mark@michaelis.net') {
            Write-Host '  This address has both a personal and a work account. When Microsoft asks, pick the one named above.'
        }
        Write-Host '  If the browser picks another account on its own, use "Sign in with another account".'
        $answer = Read-Host '  Press Enter to sign in, or type s to skip this one'
        if ($answer -match '^\s*s') { Write-Host "  Skipped '$($remote.Name)'."; continue }

        if ($remote.Type -eq 'drive') { rclone config create $remote.Name drive scope=drive }
        else { rclone config create $remote.Name onedrive }
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "  rclone remotes: sign-in for '$($remote.Name)' failed (exit $LASTEXITCODE)."
            rclone config delete $remote.Name 2>$null | Out-Null
            $failed += $remote.Name
            continue
        }

        $all = rclone config dump 2>$null | Out-String | ConvertFrom-Json -AsHashtable
        $problem = Test-SignedInAccount -Remote $remote -AllConfig $all
        if ($problem) {
            Write-Warning "  rclone remotes: '$($remote.Name)' is the wrong account: $problem Removed it; install RcloneRemotes again to retry."
            rclone config delete $remote.Name | Out-Null
            $failed += $remote.Name
            continue
        }
        Write-Host "  rclone remotes: '$($remote.Name)' is signed in. Space:"
        rclone about "$($remote.Name):"
    }

    if ($failed) {
        throw "rclone remotes: not signed in: $($failed -join ', '). Install RcloneRemotes again to retry those."
    }
}

# Dot-sourcing (the tests) only defines the functions.
if ($MyInvocation.InvocationName -ne '.') { Invoke-RcloneRemotes }
