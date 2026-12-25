# Scoop engine: uninstalls a single Package via `scoop uninstall`.
#
# Scoop's uninstall command takes the bare app name (no bucket prefix),
# so we strip the '<bucket>/' segment from Package.Id before dispatch.

function Uninstall-ScoopPackage {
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

    $copies = 0
    if (-not $WhatIf) {
        try {
            $copies = @(Get-ScoopInstalledAppName -AppName $appName).Count
            if (-not $copies) {
                return @{ State = 'NotInstalled'; Reason = "scoop list $appName returned no row." }
            }
        } catch {
            Write-Verbose "Uninstall-ScoopPackage: presence probe failed: $($_.Exception.Message)"
        }
    }

    # Scope must mirror Install-ScoopPackage: scoop keeps global (-g) and user
    # installs in separate roots, and `scoop uninstall <app>` against a -g
    # install reports "isn't installed" and exits non-zero WITHOUT removing
    # anything. That silently left the old copy in place during a cross-engine
    # migration -- which is the duplicate the migration exists to avoid (#464).
    $uninstallArgs = @('uninstall')
    if ($Package.Scope -ne 'user') { $uninstallArgs += '-g' }
    $uninstallArgs += $appName

    if ($WhatIf) {
        Write-Host "  [WhatIf] scoop $($uninstallArgs -join ' ')"
        return @{ State = 'Uninstalled'; Reason = '(WhatIf)' }
    }

    Write-Host "  scoop $($uninstallArgs -join ' ')"
    # Out of process: a manifest's uninstaller.script re-imports this module
    # with -Force. See Invoke-ScoopCommand and #451.
    $out = @(Invoke-ScoopCommand @uninstallArgs *>&1 | ForEach-Object { [string]$_ })
    $exit = $LASTEXITCODE
    $out | Out-Host
    # scoop also exits 0 when it refuses, such as without admin rights or
    # while the app runs. So look again: the exit code alone would report a
    # removal that did not happen (#520). Compare the counts, because the
    # other scope can hold a copy of its own.
    if ($out -match 'need admin rights') {
        return @{ State = 'Failed'; Reason = "scoop needs admin rights to uninstall $appName. Run this again from an elevated PowerShell." }
    }
    if ($exit -eq 0) {
        try {
            if ($copies -and @(Get-ScoopInstalledAppName -AppName $appName).Count -ge $copies) {
                return @{ State = 'Failed'; Reason = "scoop reported no error, but $appName is still installed. See its message above." }
            }
        } catch {
            Write-Verbose "Uninstall-ScoopPackage: presence check after the uninstall failed: $($_.Exception.Message)"
        }
        return @{ State = 'Uninstalled'; Reason = $null }
    }
    return @{ State = 'Failed'; Reason = "scoop uninstall $appName exited with $exit." }
}
