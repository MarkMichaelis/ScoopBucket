# Shared PATH / environment helpers used by engine dispatchers and
# PostInstallScript scriptblocks. Kept here (Private/) so the module is
# self-contained and does not depend on bucket/Utils.ps1.

function Test-IsElevated {
    <#
    .SYNOPSIS
        Return $true when the current process is elevated (Windows admin
        or root on Unix-like). Used to decide whether completion
        registration / Machine-scope env updates are safe to attempt.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param()
    if (-not $IsWindows -and ($PSVersionTable.PSEdition -eq 'Core')) {
        try { return ((whoami) -eq 'root') } catch { return $false }
    }
    try {
        $current = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($current)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Update-PathFromRegistry {
    <#
    .SYNOPSIS
        Refresh $env:Path from the Machine + User registry hives. After
        an installer drops a new shim folder onto Machine PATH the
        current process still has the stale value cached; calling this
        makes the freshly-installed CLI resolvable via Get-Command
        without spawning a new shell.
    #>
    [CmdletBinding()]
    param()
    try {
        $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
        $user    = [Environment]::GetEnvironmentVariable('Path', 'User')
        $parts = @()
        if ($machine) { $parts += $machine }
        if ($user)    { $parts += $user }
        # De-dupe while preserving order.
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $unique = foreach ($p in ($parts -join ';' -split ';')) {
            if ($p -and $seen.Add($p)) { $p }
        }
        $env:Path = ($unique -join ';')
    } catch {
        Write-Verbose "Update-PathFromRegistry: $($_.Exception.Message)"
    }
}

function Open-EnvironmentKey {
    # The registry key that holds the persisted variables of $Scope, or nothing
    # off Windows. The caller closes it.
    [OutputType([Microsoft.Win32.RegistryKey])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Machine', 'User')][string]$Scope,
        [switch]$Writable
    )
    if (-not $IsWindows) { return }
    if ($Scope -eq 'Machine') {
        [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $Writable)
    } else {
        [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $Writable)
    }
}

function Get-PersistedPath {
    <#
    .SYNOPSIS
        Return the persisted PATH of a scope as it is stored, with entries
        such as %SystemRoot%\system32 unexpanded.
    .DESCRIPTION
        [Environment]::GetEnvironmentVariable expands them, and writing that
        value back would replace each one with a fixed folder (#737).
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Machine', 'User')][string]$Scope)
    $key = Open-EnvironmentKey -Scope $Scope
    if (-not $key) { return '' }
    try {
        [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    } finally { $key.Dispose() }
}

function Set-PersistedPath {
    # Stores $Value as the PATH of $Scope, in the kind that Windows expands, and
    # tells running programs. Throws when the scope cannot be written.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Machine', 'User')][string]$Scope,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )
    $key = Open-EnvironmentKey -Scope $Scope -Writable
    if (-not $key) { throw "The registry key of the $Scope environment does not exist." }
    try {
        $key.SetValue('Path', $Value, [Microsoft.Win32.RegistryValueKind]::ExpandString)
    } finally { $key.Dispose() }
    Send-EnvironmentChange -Scope $Scope
}

function Send-EnvironmentChange {
    # A direct registry write does not tell new shells about the change. Setting
    # and removing a variable through [Environment] does.
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('Machine', 'User')][string]$Scope)
    [Environment]::SetEnvironmentVariable('ScoopBucketPathRefresh', '1', $Scope)
    [Environment]::SetEnvironmentVariable('ScoopBucketPathRefresh', $null, $Scope)
}

function Add-MachinePath {
    <#
    .SYNOPSIS
        Idempotently append a directory to the Machine PATH environment
        variable AND the current process's $env:Path. No-op if the
        directory is already on Machine PATH (compared case-insensitively
        with trailing-slash normalization).
    .PARAMETER Path
        Absolute directory to add.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    if (-not $Path) { return }
    $norm = $Path.TrimEnd('\','/')
    $machine = Get-PersistedPath -Scope 'Machine'
    $already = $false
    if ($machine) {
        $already = ($machine -split ';' | Where-Object {
                [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\','/') -ieq $norm
            } | Select-Object -First 1)
    }
    if ($already) {
        Write-Verbose "Add-MachinePath: '$Path' already present on Machine PATH."
    } else {
        if ($PSCmdlet.ShouldProcess($Path, 'Append to Machine PATH')) {
            $newPath = if ($machine) { "$machine;$Path" } else { $Path }
            try {
                Set-PersistedPath -Scope 'Machine' -Value $newPath
                Write-Verbose "Add-MachinePath: appended '$Path' to Machine PATH."
            } catch {
                Write-Warning "Add-MachinePath: could not write Machine PATH ($($_.Exception.Message)). Re-run elevated."
            }
        }
    }
    if (-not ($env:Path -split ';' | Where-Object { $_.TrimEnd('\','/') -ieq $norm } | Select-Object -First 1)) {
        $env:Path = if ($env:Path) { "$env:Path;$Path" } else { $Path }
    }
}

function Resolve-ScoopRoot {
    <#
    .SYNOPSIS
        Best-effort lookup of the active scoop root directory.
        Mirrors bucket/Utils.ps1's helper of the same name so the
        module is self-contained.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()
    if ($env:SCOOP -and (Test-Path (Join-Path $env:SCOOP 'apps\scoop\current'))) {
        return $env:SCOOP
    }
    $candidates = @(
        (Join-Path $env:ProgramData 'scoop'),
        (Join-Path $env:USERPROFILE 'scoop')
    )
    foreach ($root in $candidates) {
        if ($root -and (Test-Path (Join-Path $root 'apps\scoop\current'))) {
            return $root
        }
    }
    $shim = Get-Command 'scoop.ps1' -CommandType ExternalScript -ErrorAction SilentlyContinue |
            Select-Object -First 1
    if (-not $shim) {
        $shim = Get-Command 'scoop.cmd' -CommandType Application -ErrorAction SilentlyContinue |
                Select-Object -First 1
    }
    if ($shim -and $shim.Source) {
        $root = Split-Path -Parent (Split-Path -Parent $shim.Source)
        if ($root -and (Test-Path (Join-Path $root 'apps\scoop\current'))) {
            return $root
        }
    }
    return $null
}

function Get-ScoopShimDirectory {
    <#
    .SYNOPSIS
        Resolve the scoop `shims` directory that packages should write
        their .cmd shims into.

    .DESCRIPTION
        Scoop installs either per-user (~\scoop) or globally
        (C:\ProgramData\scoop). This bucket's own install.ps1 sets SCOOP
        to the ProgramData root at Machine scope, so the global layout is
        the one the repo itself creates -- a package that assumes the
        per-user default throws "Scoop shim directory ... not found" on
        exactly the machine the repo provisioned.

        Candidate roots are probed in order and the first whose `shims`
        subdirectory EXISTS wins:

          1. $env:SCOOP\shims
          2. $env:SCOOP_GLOBAL\shims
          3. $env:USERPROFILE\scoop\shims
          4. $env:ProgramData\scoop\shims

        Same order as bucket/developer/GitConfigBeyondCompare.ps1 uses to
        find scoop-installed binaries.

        Distinct from Resolve-ScoopRoot, which answers "is scoop itself
        installed here" by probing apps\scoop\current. A machine can have
        a populated shims directory on PATH without scoop's own app dir
        (shims dropped by other installers), and that directory is still
        the right place to write a shim.

        Note the two helpers also differ in fallback ORDER: Resolve-ScoopRoot
        tries ProgramData before USERPROFILE, this one the reverse (it follows
        GitConfigBeyondCompare.ps1's precedent). They agree whenever $env:SCOOP
        is set -- which is how this repo's install.ps1 configures a machine.
        They can diverge once it is unset: Resolve-ScoopRoot never reads
        $env:SCOOP_GLOBAL at all, and it prefers ProgramData where this one
        prefers ~\scoop. In practice that rarely bites, because scoop sets
        SCOOP_GLOBAL to ProgramData\scoop when it sets it at all.

        The order here is inherited from that precedent rather than derived
        from a measured constraint; it is also the intuitive one for this
        purpose, since a shim is a per-user convenience.

        Does NOT check whether the resolved directory is on PATH; a shim
        written somewhere off PATH will not resolve. Existence is used as a
        proxy because scoop creates its own scoop.ps1/scoop.cmd shims during
        bootstrap, so an active root always has the folder.

    .OUTPUTS
        The resolved shims directory path, or $null when no candidate root
        has one. Callers decide whether that is fatal.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()

    $roots = @(
        $env:SCOOP
        $env:SCOOP_GLOBAL
        $(if ($env:USERPROFILE) { Join-Path $env:USERPROFILE 'scoop' })
        $(if ($env:ProgramData) { Join-Path $env:ProgramData 'scoop' })
    )

    foreach ($root in $roots) {
        if (-not $root) { continue }
        $shims = Join-Path $root 'shims'
        if (Test-Path -LiteralPath $shims -PathType Container) { return $shims }
    }
    return $null
}
