# Chocolatey engine: installs a single Package via `choco install -y`.
#
# AlreadyInstalled probe parses `choco list <id> --local-only --no-progress`.
# Scope is meaningless for choco (it installs machine-wide); the Scope
# field on Package is ignored here.

function Install-ChocoPackage {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][object]$Package,
        [switch]$WhatIf
    )

    $id = $Package.Id
    if (-not $id) {
        return @{ State = 'Failed'; Reason = "choco: Id is empty for '$($Package.Name)'." }
    }

    # Chocolatey itself is installed on first use (#624).
    $missing = Install-ChocolateyOnDemand -WhatIf:$WhatIf
    if ($missing) { return $missing }

    if (-not $WhatIf) {
        $presence = Get-PackagePresence -Package $Package
        if ($presence.Present) { return @{ State = 'AlreadyInstalled'; Reason = $presence.Reason } }
    }

    $installArgs = @('install', '-y', $id)
    if ($WhatIf) {
        Write-Host "  [WhatIf] choco $($installArgs -join ' ')"
        return @{ State = 'Installed'; Reason = '(WhatIf)' }
    }

    Write-Host "  choco $($installArgs -join ' ')"
    # choco prints nothing while a package's own installer runs, and the
    # Microsoft 365 Apps one downloads several GB silently (#636).
    $slow = if ($id -match '^Office365') { ' Microsoft 365 Apps downloads several GB and can take up to an hour.' } else { '' }
    Write-Host "  This step can run for a long time with no output.$slow Leave it running."
    & choco @installArgs
    $exit = $LASTEXITCODE
    # 0 = success; 1641 / 3010 = reboot pending; 1605 = not installed
    # (uninstall path). Treat 0/1641/3010 as success.
    if ($exit -in @(0, 1641, 3010)) {
        return @{ State = 'Installed'; Reason = if ($exit -ne 0) { "Reboot pending (choco exit $exit)." } else { $null } }
    }
    return @{ State = 'Failed'; Reason = "choco install -y $id exited with $exit." }
}
