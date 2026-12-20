# Scoop engine: updates a single Package via `scoop update <app>`.
#
# Scoop's update command takes the bare app name (no bucket prefix), so
# we strip the '<bucket>/' segment from Package.Id before dispatch — the
# exact same parsing Install/Uninstall-ScoopPackage use.

function Update-ScoopPackage {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][object]$Package,
        [switch]$WhatIf
    )

    $id = $Package.Id
    if (-not $id) {
        return @{ State = 'Failed'; Reason = "scoop: Id is empty for '$($Package.Name)'." }
    }

    $bucket, $appName = $id -split '/', 2
    if (-not $appName) { $appName = $bucket }

    if (-not $WhatIf) {
        try {
            $listOut = & scoop list $appName 2>$null 6>$null | Out-String
            if ($listOut -notmatch "(?im)^\s*$([regex]::Escape($appName))\s+\S+") {
                return @{ State = 'NotInstalled'; Reason = "scoop list $appName returned no row." }
            }
        } catch {
            Write-Verbose "Update-ScoopPackage: presence probe failed: $($_.Exception.Message)"
        }
    }

    $updateArgs = @('update', $appName)

    if ($WhatIf) {
        Write-UpdateStatus "  [WhatIf] scoop $($updateArgs -join ' ')"
        return @{ State = 'Updated'; Reason = '(WhatIf)' }
    }

    Write-UpdateStatus "Updating $($Package.Name) (scoop $appName)..."
    Write-Verbose "  scoop $($updateArgs -join ' ')"
    # Capture every stream. Scoop writes its per-app status via Write-Host;
    # that reaches us as the child process stdout now the call is out of
    # process (it was the Information stream while scoop ran in-process), and
    # merging the lot keeps the "(latest version)" / "is already installed"
    # markers we rely on to tell Updated from AlreadyLatest whichever stream
    # they arrive on.
    # Out of process: `scoop update <app>` re-runs the manifest's
    # installer.script, which re-imports this module with -Force. See
    # Invoke-ScoopCommand and #451.
    $out = Invoke-ScoopCommand @updateArgs *>&1
    $exit = $LASTEXITCODE
    $joined = ($out | ForEach-Object { $_.ToString() }) -join "`n"
    # Mirror scoop's own output to the verbose stream only (hidden by default,
    # revealed by -Verbose) instead of the host — see #276.
    if ($joined) { Write-Verbose $joined }
    if ($exit -eq 0) {
        # Scoop returns 0 even when the app is already at the latest
        # version; the only signal that distinguishes "did work" from
        # "no work" is the textual "latest version" / "already installed"
        # marker in its output. Surface that as AlreadyLatest.
        if ($joined -match '(?im)latest version|is already installed') {
            return @{ State = 'AlreadyLatest'; Reason = 'scoop reported already at latest version.' }
        }
        return @{ State = 'Updated'; Reason = $null }
    }
    return @{ State = 'Failed'; Reason = "scoop update $appName exited with $exit.$(Get-CapturedOutputTail $joined)" }
}
