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
