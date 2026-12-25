# Scoop engine: refresh bucket clones once before bucket-scoped updates.
#
# Scoop's per-bucket git clone (under ~/scoop/buckets/<name>) is what
# `scoop update <app>` reads its manifest from. If the upstream bucket
# moved (e.g. a manifest's `url` field was fixed), the user's local
# clone still serves the old manifest and the per-app update fails --
# in the worst case with a 404 from the old `url`. See #265 and #267.
#
# `scoop update` with no arguments refreshes every bucket clone (it
# does NOT update installed apps). Update-Package calls this once per
# invocation when the dispatch plan contains a scoop package, so the
# subsequent per-app `scoop update <app>` calls always see the latest
# manifests.

function Set-ScoopQuietUpdate {
    <#
    .SYNOPSIS
        Turn off the list of commits scoop prints for every bucket it updates
        (#701), so an update shows only 'Updating Buckets...'.
    .DESCRIPTION
        `scoop install` updates the buckets too when they are a few hours old,
        so filtering the output of `scoop update` alone would not be enough.
        This is scoop's own setting, stored per user, so a `scoop update` typed
        by hand is quiet too. A value the owner set is kept. Checked once
        per session; a failed check is tried again at the next call, and never
        stops the install or update that follows.
    #>
    [CmdletBinding()]
    param()
    if ($script:ScoopQuietUpdateChecked) { return }
    try {
        if ((& scoop config show_update_log *>&1 | Out-String) -match 'is not set') {
            $null = & scoop config show_update_log false *>&1
        }
        $script:ScoopQuietUpdateChecked = $true
    } catch {
        Write-Verbose "Set-ScoopQuietUpdate: $($_.Exception.Message)"
    }
}

function Test-ScoopCloneOwnerIsAdmin {
    <#
    .SYNOPSIS
        Whether this account, or an administrator of this PC, owns a clone and
        the git hooks in it.
    #>
    [OutputType([bool])]
    param([string]$Path)
    # Any user can create a folder in a machine-wide Scoop, and a clone can hold
    # hooks that an elevated update would run. An unknown owner is not trusted.
    try {
        $trusted = @('S-1-5-18', 'S-1-5-32-544', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)
        $name = ([Security.Principal.SecurityIdentifier]'S-1-5-32-544').Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
        $trusted += foreach ($member in ([ADSI]"WinNT://./$name,group").Invoke('Members')) {
            $sid = $member.GetType().InvokeMember('objectSid', 'GetProperty', $null, $member, $null)
            [Security.Principal.SecurityIdentifier]::new([byte[]]$sid, 0).Value
        }
        $git = Join-Path $Path '.git'
        $hooks = Join-Path $git 'hooks'
        $items = @($Path, $git)
        if (Test-Path -LiteralPath $hooks) {
            $items += $hooks
            $items += Get-ChildItem -LiteralPath $hooks -Force -ErrorAction Stop | ForEach-Object FullName
        }
        foreach ($item in $items) {
            $owner = (Get-Acl -LiteralPath $item -ErrorAction Stop).GetOwner([Security.Principal.SecurityIdentifier]).Value
            if ($owner -notin $trusted) { return $false }
        }
        return $true
    } catch { return $false }
}

function Add-ScoopCloneTrust {
    <#
    .SYNOPSIS
        Let this account's git use the Scoop clones that another admin account
        owns (#725).
    .DESCRIPTION
        Git refuses such a clone, and `scoop update` then skips it but reports
        success. The setting stays, so a `scoop update` typed by hand works too.
        Only a clone that git refuses is added, so a second run adds nothing.
        The elevated refresh runs this text without the module: use nothing
        from the module here but Test-ScoopCloneOwnerIsAdmin.
    #>
    param([string[]]$Path)
    if (-not (Get-Command git -CommandType Application -ErrorAction Ignore)) { return }
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    $language = $env:LC_ALL
    $env:LC_ALL = 'C'   # git translates its messages
    try {
        foreach ($clone in $Path) {
            $said = (& git -C $clone rev-parse --git-dir 2>&1) -join "`n"
            # Add the path as git names it: it resolves junctions.
            if ($said -match "dubious ownership in repository at '(.+)'" -and (Test-ScoopCloneOwnerIsAdmin -Path $clone)) {
                $null = & git config --global --add safe.directory $Matches[1] 2>&1
            }
        }
    } finally { $env:LC_ALL = $language }
}

function Update-ScoopBucket {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [switch]$WhatIf
    )

    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
        Write-Verbose 'Update-ScoopBucket: scoop CLI not on PATH; skipping bucket refresh.'
        return @{ State = 'Skipped'; Reason = 'scoop CLI not on PATH.' }
    }

    if ($WhatIf) {
        Write-UpdateStatus '  [WhatIf] scoop update (refresh bucket clones)'
        return @{ State = 'Refreshed'; Reason = '(WhatIf)' }
    }

    Set-ScoopQuietUpdate
    Add-ScoopCloneTrust -Path (Get-ScoopUpdateClone)
    $global:LASTEXITCODE = 0   # git's refusal is not scoop's exit code
    Write-UpdateStatus 'Updating Buckets...'
    Write-Verbose '  scoop update (refresh bucket clones)'
    # Capture all streams (scoop writes progress via Write-Host which
    # in PS7 lands on the Information stream, not stdout).
    $out = & scoop update *>&1
    $exit = $LASTEXITCODE
    $joined = ($out | ForEach-Object { $_.ToString() }) -join "`n"
    if ($joined) { Write-Verbose $joined }
    if ($exit -ne 0) {
        return @{ State = 'Failed'; Reason = "scoop update exited with $exit.$(Get-CapturedOutputTail $joined)" }
    }
    return @{ State = 'Refreshed'; Reason = $null }
}
