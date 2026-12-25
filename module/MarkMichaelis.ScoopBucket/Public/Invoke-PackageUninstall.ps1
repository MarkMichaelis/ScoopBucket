function Invoke-PackageUninstall {
    <#
    .SYNOPSIS
        Bundle-driven uninstall pipeline. Mirrors Invoke-PackageInstall:
        validate every Package, walk the collection, dispatch to a
        per-installer uninstall, optionally strip the sentinel
        completion blocks the install wrote.

    .DESCRIPTION
        Called by Uninstall-Package after it resolves a user-requested
        Name (or bundle name) to a concrete [Package[]] collection.
        Honours -DryRun the same way Invoke-PackageInstall does (engines
        run with -WhatIf so no real CLI is invoked) and -KeepCompletion
        (preserve the profile sentinel block instead of removing it).

        Emits one [PackageResult] per package (Operation='Uninstall') on
        the success stream, rendered by the format.ps1xml view; Status ∈
        Uninstalled | NotInstalled | Failed | Skipped. Failed packages
        also emit a structured ErrorRecord on the error stream
        (FullyQualifiedErrorId = 'PackageUninstallFailed') and the sweep
        continues to the next package.

        CISkip honored same as install: if $env:CI is truthy and the
        package declared CISkip, the entry is skipped (State='Skipped').

        For Installer='custom', invokes Package.CustomUninstallScript when
        present; when absent, records State='Skipped' with a reason
        (installs may declare a CustomInstallScript that simply has no
        reversible counterpart).

    .PARAMETER Packages
        Declarative [Package[]] collection to uninstall (typically the
        Name-filtered subset Uninstall-Package resolved).

    .PARAMETER Bundle
        Originating bundle name — appears on each summary record.

    .PARAMETER Name
        Optional further filter. Only packages whose Name matches one of
        these entries are processed.

    .PARAMETER DryRun
        Plan only; engines receive -WhatIf and do not invoke the CLI.
        The same as -WhatIf.

    .PARAMETER KeepCompletion
        Preserve the sentinel completion block in
        $PROFILE.AllUsersAllHosts. Default removes it.

    .PARAMETER SkipCompletion
        Don't touch the profile at all (also skips removal). Useful when
        the profile isn't writable (e.g. unelevated CI).
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([PackageResult])]
    param(
        [Parameter(Mandatory)][object[]]$Packages,
        [Parameter(Mandatory)][string]$Bundle,
        [string[]]$Name,
        [switch]$DryRun,
        [switch]$KeepCompletion,
        [switch]$SkipCompletion,
        [string]$ProfilePath
    )

    # One preview mechanism, as in Invoke-PackageInstall (#299): -DryRun and
    # -WhatIf both reach the engines as -WhatIf, so neither removes anything.
    if ($DryRun) { $WhatIfPreference = $true }
    $isWhatIf = [bool]$WhatIfPreference

    $filtered = if ($Name -and $Name.Count -gt 0) {
        $Packages | Where-Object { $Name -contains $_.Name }
    } else { $Packages }
    $filtered = @($filtered)

    # Order matters: companions and DependsOn-dependents must be
    # uninstalled BEFORE their owners/prerequisites so DependsOn
    # invariants are respected during teardown. Compute the install
    # order over the full bundle (so cross-cutting Companions / DependsOn
    # ordering edges are respected) and reverse the subset we're
    # actually going to uninstall.
    try {
        $installOrder = Resolve-PackageOrder -Packages $Packages
        $filteredSet  = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@($filtered | ForEach-Object { $_.Name }),
            [System.StringComparer]::OrdinalIgnoreCase
        )
        $orderedSubset = @($installOrder | Where-Object { $filteredSet.Contains($_.Name) })
        [array]::Reverse($orderedSubset)
        $filtered = $orderedSubset
    } catch {
        # Cycle or unresolved reference -- fall back to declaration
        # order; Resolve-PackageOrder's full-collection sort is best-
        # effort here. The driver-level Validate() above will have
        # rejected truly broken inputs.
        Write-Verbose "Invoke-PackageUninstall: Resolve-PackageOrder failed ($($_.Exception.Message)); falling back to declaration order."
    }

    Write-UpdateStatus -Activity 'Uninstall-Package' "Invoke-PackageUninstall: $Bundle ($($filtered.Count) packages)..."

    # Per-package outcome records; PackageResult emission is deferred until
    # after the loop so an interactive run renders a single table. A failed
    # package becomes a Failed row plus an ErrorRecord on the error stream
    # and the sweep continues (parity with install/update).
    $states = New-Object System.Collections.Generic.List[object]
    $isCi = [bool]$env:CI

    $addState = {
        param($p, $st, $rs, $err)
        $states.Add([pscustomobject]@{ Pkg = $p; State = $st; Reason = $rs; Err = $err })
    }

    $failPackage = {
        param($p, $rs, $name)
        $pkgName = if ($name) { $name } else { $p.Name }
        $errRec = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("${pkgName}: $rs"),
            'PackageUninstallFailed',
            [System.Management.Automation.ErrorCategory]::NotSpecified,
            $p)
        & $addState $p 'Failed' $rs $errRec
        $PSCmdlet.WriteError($errRec)
    }

    # -Confirm asks about each package before the first one is removed. After
    # that the preference is off, or each small step of an uninstall would ask
    # again (#737).
    $declined = [System.Collections.Generic.HashSet[object]]::new()
    if (-not $isWhatIf -and $ConfirmPreference -in 'Low', 'Medium') {
        foreach ($pkg in $filtered) {
            if (-not $pkg -or ($pkg.CISkip -and $isCi)) { continue }
            if (-not $PSCmdlet.ShouldProcess($pkg.Name, "Uninstall ($($pkg.Installer))")) { $null = $declined.Add($pkg) }
        }
        $ConfirmPreference = 'None'
    }

    foreach ($pkg in $filtered) {
        # Validate per package (non-throwing) so a malformed declaration
        # fails just this one teardown and the batch continues — same
        # resilient sweep the install/update paths use.
        $declErr = Get-PackageValidationError $pkg
        if ($declErr) {
            $pkgName = if ($null -ne $pkg -and $pkg.PSObject.Properties.Name -contains 'Name') { $pkg.Name } else { '<unknown>' }
            & $failPackage $pkg "Invalid package declaration: $declErr" $pkgName
            continue
        }

        if ($pkg.CISkip -and $isCi) {
            $reason = "CISkip: $($pkg.CISkip)"
            Write-UpdateStatus -Activity 'Uninstall-Package' "[skip] $($pkg.Name) -- $reason"
            & $addState $pkg 'Skipped' $reason $null
            continue
        }

        if ($declined.Contains($pkg)) {
            & $addState $pkg 'Skipped' 'Not confirmed.' $null
            continue
        }

        Write-UpdateStatus -Activity 'Uninstall-Package' "[uninstall] $pkg"

        try {
            if ($pkg.Installer -eq 'custom') {
                if (-not $pkg.CustomUninstallScript) {
                    $reason = "Installer='custom' but no CustomUninstallScript on Package."
                    Write-UpdateStatus -Activity 'Uninstall-Package' "  $reason"
                    & $addState $pkg 'Skipped' $reason $null
                    continue
                }
                if ($isWhatIf) {
                    Write-UpdateStatus -Activity 'Uninstall-Package' "  [DryRun] CustomUninstallScript"
                    $result = @{ State = 'Uninstalled'; Reason = '(DryRun)' }
                } else {
                    # Its output must not land among the [PackageResult] rows.
                    & $pkg.CustomUninstallScript $pkg | Out-Host
                    $result = @{ State = 'Uninstalled'; Reason = $null }
                }
            } else {
                $result = switch ($pkg.Installer) {
                    'winget'      { Uninstall-WingetPackage     -Package $pkg -WhatIf:$isWhatIf }
                    'scoop'       { Uninstall-ScoopPackage      -Package $pkg -WhatIf:$isWhatIf }
                    'choco'       { Uninstall-ChocoPackage      -Package $pkg -WhatIf:$isWhatIf }
                    'npmGlobal'   { Uninstall-NpmGlobalPackage  -Package $pkg -WhatIf:$isWhatIf }
                    'dotnetTool'  { Uninstall-DotnetToolPackage -Package $pkg -WhatIf:$isWhatIf }
                    default       { throw "Invoke-PackageUninstall: unknown Installer '$($pkg.Installer)' for '$($pkg.Name)'." }
                }
            }
            $state  = $result.State
            $reason = $result.Reason

            # A reclassified package may still have its PREVIOUS engine's copy
            # on the machine; the declared engine's uninstall cannot see it, so
            # without this the old install is orphaned -- shims and all -- and
            # keeps answering on PATH after the package was "removed" (#464).
            #
            # Skipped when the declared engine's own removal FAILED: the Failed
            # row below carries the real reason, and promoting $state on a
            # successful predecessor removal would report the package as
            # Uninstalled while the primary copy is still installed. The retry
            # (once the user fixes the primary failure) removes the predecessor
            # too, so nothing is lost by deferring.
            $prevInstaller = ''
            if ($pkg.PSObject.Properties['PreviousInstaller']) { $prevInstaller = [string]$pkg.PreviousInstaller }
            if ($prevInstaller -and $pkg.Installer -ne 'custom' -and $state -ne 'Failed') {
                Write-UpdateStatus -Activity 'Uninstall-Package' "  [predecessor] $($pkg.Name): also removing the $prevInstaller install"
                try {
                    $prevResult = Invoke-PredecessorUninstall -Package $pkg -WhatIf:$isWhatIf
                } catch {
                    $prevResult = @{ State = 'Failed'; Reason = "predecessor uninstall threw: $($_.Exception.Message)" }
                }
                if ($prevResult.State -eq 'Failed') {
                    # Report it, but don't undo a successful primary removal:
                    # a Failed row with the engine named is more useful than
                    # pretending the package is still installed.
                    & $failPackage $pkg "Removed the $($pkg.Installer) install but the $prevInstaller predecessor ($($pkg.PreviousId)) failed to uninstall: $($prevResult.Reason)"
                    continue
                }
                if ($prevResult.State -eq 'Uninstalled') {
                    # The predecessor WAS present, so something really was
                    # removed even when the declared engine had nothing. Under
                    # a preview nothing was removed, so say so -- the module's
                    # (DryRun)/(WhatIf) sentinel convention.
                    $state  = 'Uninstalled'
                    $reason = if ($isWhatIf) {
                        "Would also remove the $prevInstaller predecessor ($($pkg.PreviousId)). (DryRun)"
                    } else {
                        "Also removed the $prevInstaller predecessor ($($pkg.PreviousId))."
                    }
                }
            }
        } catch {
            & $failPackage $pkg "Uninstall threw: $($_.Exception.Message)"
            continue
        }

        if ($state -eq 'Failed') {
            & $failPackage $pkg $reason
            continue
        }

        # Strip sentinel completion blocks for each CliCommand unless
        # the caller asked us to keep them. NotInstalled / Failed don't
        # block removal: the block is just text in the profile and
        # there's no reason to keep an orphaned completer registered.
        if (-not $SkipCompletion -and -not $KeepCompletion -and -not $isWhatIf -and
            $pkg.CliCommands.Count -gt 0) {
            foreach ($cli in $pkg.CliCommands) {
                try {
                    $removeArgs = @{ Cli = $cli; Confirm = $false }
                    if ($ProfilePath) { $removeArgs['ProfilePath'] = $ProfilePath }
                    $null = Remove-PackageCompletionBlock @removeArgs
                } catch {
                    Write-Warning "  $($pkg.Name)/$cli completion block removal failed: $($_.Exception.Message)"
                }
            }
        }

        & $addState $pkg $state $reason $null
    }

    # Best-effort teardown of the transient status bar / progress line (#451).
    # This is cosmetic, and a throw from here would skip the [PackageResult]
    # emission below and lose every outcome the sweep collected -- the same
    # cascade that took down a whole Install-Package run.
    try { Write-UpdateStatus -Activity 'Uninstall-Package' -Completed } catch {
        Write-Verbose "Invoke-PackageUninstall: progress teardown failed (ignored): $($_.Exception.Message)"
    }

    # Emit one PackageResult per package on the success stream; the
    # format.ps1xml view renders Status as a colored glyph for interactive
    # display, while piped/exported consumers see the plain Status string.
    foreach ($s in $states) {
        [PackageResult]@{
            Operation = 'Uninstall'
            Status    = $s.State
            Name      = $s.Pkg.Name
            Installer = $s.Pkg.Installer
            Scope     = $s.Pkg.Scope
            Id        = $s.Pkg.Id
            Bundle    = $Bundle
            Reason    = $s.Reason
            Error     = $s.Err
        }
    }
}
