# Chocolatey is installed on demand (#624): the bootstrap no longer installs
# it, so the first choco package on a machine installs the bucket's
# Chocolatey manifest first.

function Test-ChocolateyAvailable {
    <#
    .SYNOPSIS
        True when choco.exe resolves. Restricted to Application so the
        module's own `choco` wrapper FUNCTION never counts (#432).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    [bool](Get-Command choco.exe -CommandType Application -ErrorAction SilentlyContinue)
}

function Install-ChocolateyOnDemand {
    <#
    .SYNOPSIS
        Make sure Chocolatey is installed before a choco package installs.
        Returns $null when Chocolatey is (now) available, otherwise a
        Failed result hashtable the caller returns as-is.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([switch]$WhatIf)

    if (Test-ChocolateyAvailable) { return $null }

    $chocolatey = [Package]@{ Name = 'Chocolatey'; Installer = 'scoop'; Id = 'MarkMichaelis/Chocolatey' }
    Write-Host '  Chocolatey is not installed; installing it first.'
    $r = Install-ScoopPackage -Package $chocolatey -WhatIf:$WhatIf
    if ($WhatIf) { return $null }
    if ($r.State -notin 'Installed', 'AlreadyInstalled') {
        return @{ State = 'Failed'; Reason = "Chocolatey is required but could not be installed: $($r.Reason)" }
    }
    # The installer put choco on Machine PATH; this process still has the old one.
    Update-PathFromRegistry
    if (-not (Test-ChocolateyAvailable)) {
        if ($r.State -eq 'AlreadyInstalled') {
            # scoop's record outlived the install (the folder was deleted).
            return @{ State = 'Failed'; Reason = 'scoop lists Chocolatey as installed but choco.exe is not on PATH. Run `scoop uninstall -g Chocolatey`, then retry: the reinstall repairs PATH or reinstalls Chocolatey.' }
        }
        return @{ State = 'Failed'; Reason = 'Chocolatey was installed but choco.exe is still not on PATH.' }
    }
    return $null
}
