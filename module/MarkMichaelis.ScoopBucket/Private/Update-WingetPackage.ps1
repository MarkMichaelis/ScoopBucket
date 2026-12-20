# Winget engine: updates a single Package via `winget upgrade`.
#
# Mirrors Install-WingetPackage. Behaviour:
#   - Presence probe (Test-WingetPackageInstalled; #516); not found ⇒ NotInstalled.
#   - `winget upgrade --id <Id> --silent --accept-package-agreements --accept-source-agreements`
#     plus --scope mapping (global/machine→machine, user→user) and any
#     WingetExtraArgs the bundle declared.
#   - Exit code -1978335212 (NO_APPLICABLE_UPGRADE) AND -1978335189
#     (already-installed sentinel) map to State='AlreadyLatest'.
#   - Source='msstore' uses --source msstore (no --scope).

function Update-WingetPackage {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][object]$Package,
        [switch]$WhatIf,
        # Per-call hard cap on winget runtime. Set to 0 to disable (the
        # legacy behavior). Default 5 minutes covers the vast majority
        # of winget upgrades, which complete in <60s after download.
        # Heavy installers (Visual Studio, Office, large SDKs) can opt
        # into a longer per-package cap via Package.UpdateTimeoutMinutes
        # in their bundle declaration. See #269, #271.
        [int]$TimeoutMinutes = 5
    )

    $id = $Package.Id
    if (-not $id) {
        return @{ State = 'Failed'; Reason = "winget: Id is empty for '$($Package.Name)'." }
    }

    # Name the installed package exactly as the probe found it: a plain --id is
    # a substring match, which can also hit a Store app whose package family
    # contains the id (OpenAI.Codex vs the ChatGPT Store app, #553).
    $target = @('--id', $id)
    if (-not $WhatIf) {
        try {
            $probe = Test-WingetPackageInstalled -Package $Package
            if (-not $probe.Installed) {
                return @{ State = 'NotInstalled'; Reason = $probe.Reason }
            }
            if ($probe.Id) { $target = @('--id', $probe.Id, '--exact') }
        } catch {
            Write-Verbose "Update-WingetPackage: presence probe failed: $($_.Exception.Message)"
        }
    }

    $upgradeArgs = @('upgrade') + $target + @('--silent', '--accept-package-agreements', '--accept-source-agreements')
    if ($Package.Source -eq 'msstore') {
        $upgradeArgs += @('--source', 'msstore')
    }
    # Intentionally NOT passing --scope on upgrade (see #336): `winget upgrade`
    # filters by --scope and returns NO_APPLICABLE_UPGRADE (-1978335212) when
    # no install matches that scope -- which our engine then maps to
    # AlreadyLatest, silently hiding stale installs. The real-world case is
    # Bitwarden CLI: bundle declares Scope='global' (default) but winget
    # installs it at user scope, so --scope machine masked a real upgrade.
    # Scope selection matters at INSTALL time (Install-WingetPackage keeps it);
    # for upgrades we always operate on whatever scope the package is at.
    if ($Package.WingetExtraArgs -and $Package.WingetExtraArgs.Count -gt 0) {
        $upgradeArgs += @($Package.WingetExtraArgs)
    }

    if ($WhatIf) {
        Write-UpdateStatus "  [WhatIf] winget $($upgradeArgs -join ' ')"
        return @{ State = 'Updated'; Reason = '(WhatIf)' }
    }

    # A portable package's executables are locked while any copy runs, so winget
    # could not replace them (#547). Set them aside first; running copies keep the
    # previous version, and the settle below deletes or restores the set-aside files.
    $aside = @(Move-InUseFileAside -Directory @(Get-WingetPortableDirectory -Id $id))
    $result = $null
    try {
        $result = Invoke-WingetUpgradeCommand -Package $Package -UpgradeArgs $upgradeArgs -TimeoutMinutes $TimeoutMinutes
    } finally {
        # Only an upgrade that went through may leave a set-aside file un-restored
        # (the new version stopped shipping it); anything else puts it back.
        $settled = Complete-InUseFileAside -Moved $aside -Upgraded:($result.State -eq 'Updated')
    }
    if ($result.State -eq 'Updated' -and $settled.Moved -gt $settled.Restored) {
        $result.Reason = Get-InUseUpgradeNote -Count ($settled.Moved - $settled.Restored)
    }
    return $result
}

# APPINSTALLER_CLI_ERROR_ADMIN_CONTEXT_REPAIR_PROHIBITED-family code that winget
# returns for `upgrade` too: "The requested operation is not permitted from an
# administrator context on packages installed within the user scope." (#672)
$script:WingetAdminContextUserScopeExit = -1978335107

function Invoke-WingetUpgradeCommand {
    # Runs `winget upgrade` for one package and maps the exit code to a result.
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][object]$Package,
        [Parameter(Mandatory)][string[]]$UpgradeArgs,
        [int]$TimeoutMinutes = 5
    )

    $id = $Package.Id
    Write-UpdateStatus "Updating $($Package.Name) (winget $id)..."
    Write-Verbose "  winget $($upgradeArgs -join ' ')"
    # Per-package override: a bundle can declare UpdateTimeoutMinutes
    # on a single [Package] (e.g. Visual Studio, Office) to grant it
    # more headroom than the global default. 0 = use caller's default.
    $effectiveTimeout = if ($Package.UpdateTimeoutMinutes -and $Package.UpdateTimeoutMinutes -gt 0) {
        [int]$Package.UpdateTimeoutMinutes
    } else {
        $TimeoutMinutes
    }
    $captured = ''
    if ($effectiveTimeout -gt 0) {
        # -CaptureOutput keeps winget's output off the host (it is no longer
        # streamed live, by design -- see #276); we mirror it to Write-Verbose
        # for `-Verbose` and fold a tail into the failure Reason instead.
        $r = Invoke-WithTimeout -FilePath 'winget' -Arguments $upgradeArgs -TimeoutSeconds ($effectiveTimeout * 60) -CaptureOutput
        if ($r.TimedOut) {
            return @{ State = 'Failed'; Reason = "winget upgrade --id $id timed out after $effectiveTimeout minute(s) and was killed (see #269)." }
        }
        $exit = $r.ExitCode
        $captured = [string]$r.Output
        if ($captured) { Write-Verbose $captured }
    } else {
        & winget @upgradeArgs
        $exit = $LASTEXITCODE
    }
    # winget refuses to upgrade a per-user install from an elevated process
    # (#672). Run the same upgrade once more as the signed-in user, without
    # elevation, and take that result instead.
    $asUserNote = ''
    if ($exit -eq $script:WingetAdminContextUserScopeExit) {
        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $normalWindow = "Run Update-Package '$($Package.Name)' from a normal (not elevated) window."
        if (-not (Test-IsElevated)) {
            return @{ State = 'Failed'; Reason = "winget upgrade --id $id exited with $($exit): it is installed for one user only and winget refused to upgrade it from this process. $normalWindow" }
        }
        Write-UpdateStatus "  $($Package.Name) is installed for $user only; winget will not upgrade it from an elevated window, so running the upgrade as $user without elevation..."
        $timeoutSeconds = if ($effectiveTimeout -gt 0) { $effectiveTimeout * 60 } else { 3600 }
        $asUser = Invoke-AsSignedInUser -FilePath 'winget' -ArgumentList $UpgradeArgs -TimeoutSeconds $timeoutSeconds
        if (-not $asUser.Ran) {
            return @{ State = 'Failed'; Reason = "winget upgrade --id $id exited with $($exit): it is installed for $user only, and winget will not upgrade it from an elevated window. Running it without elevation failed: $($asUser.Reason). $normalWindow" }
        }
        $exit = [int]$asUser.ExitCode
        $captured = [string]$asUser.Output
        if ($captured) { Write-Verbose $captured }
        if ($exit -eq $script:WingetAdminContextUserScopeExit) {
            # A limited run level still gets an admin token when UAC is off or
            # for the built-in Administrator account.
            return @{ State = 'Failed'; Reason = "winget upgrade --id $id exited with $($exit) even without elevation: Windows gave $user an administrator token anyway (UAC is off, or this is the built-in Administrator account). Upgrade it while signed in as a user whose token is not elevated." }
        }
        $asUserNote = "Upgraded as $user without elevation (per-user install)."
    }
    if ($exit -eq 0) {
        if ($asUserNote) { return @{ State = 'Updated'; Reason = $asUserNote } }
        return @{ State = 'Updated'; Reason = $null }
    }
    # APPINSTALLER_CLI_ERROR_UPDATE_NOT_APPLICABLE (-1978335212) — "no
    # applicable upgrade found": the installed version is already the
    # latest the configured source advertises. Treat as a successful
    # no-op, not Failed.
    if ($exit -eq -1978335212 -or $exit -eq -1978335189) {
        return @{ State = 'AlreadyLatest'; Reason = "winget reports no applicable upgrade (exit $exit)." }
    }
    return @{ State = 'Failed'; Reason = "winget upgrade --id $id exited with $exit.$(Get-CapturedOutputTail $captured)" }
}
