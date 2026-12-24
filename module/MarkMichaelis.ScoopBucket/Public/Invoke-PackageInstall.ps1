function Invoke-PackageInstall {
    <#
    .SYNOPSIS
        Bundle entry-point: drive a full [Package[]] collection through
        validation, topological sort, install, post-install hooks,
        completion registration, and verification.

    .DESCRIPTION
        This is the function every migrated bundle script calls at the
        bottom of its file — once, with its full declarative `$Packages`
        collection — to actually perform the installs. It is exported
        only because Scoop runs each `bucket\<Bundle>.ps1` in a separate
        PowerShell process (via the manifest installer.script), and that
        process needs a public name to import.

        End users / interactive callers should use **Install-Package**
        instead, which targets a specific Name (or names), discovers the
        owning bundle automatically, and routes a minimal slice through
        this driver.

        Pipeline for each Package:
          1. Validate cross-field invariants ($pkg.Validate()).
          2. Filter by -Name (transitive closure) / -Skip / CISkip-in-CI.
          3. Topologically sort by DependsOn (deterministic tie-break by
             original array order).
          4. AlreadyInstalled probe (engine-specific). An app that is here
             but came another way counts too, and is left as it is (#699).
          5. Install via engine dispatcher OR CustomInstallScript.
          6. Refresh `$env:Path` from registry so freshly-installed shims
             resolve.
          7. Run PostInstallScript if present.
          8. Verify install — every CliCommand resolves via Get-Command,
             or run VerifyScript when provided.
          9. Register tab-completion per Package.Completion.
         10. Record an [installed | already-installed | skipped | failed]
             entry on the summary.

        Outputs (mirror of Invoke-PackageUpdate):
          - **Success stream** — one [PackageResult] per package
            (Operation='Install'; Status Installed / AlreadyInstalled /
            Skipped / Failed), emitted after the run so an interactive
            caller sees a single table rendered by the format.ps1xml view.
            The Status stays a plain string for filtering / export:
              `Install-Package Foo | Where-Object Status -eq 'Failed'`.
          - **Error stream** — each Failed package emits a structured
            `ErrorRecord` (FullyQualifiedErrorId = 'PackageInstallFailed',
            TargetObject = the [Package], Exception.Message = the
            failure reason). Renders red by default; `$?` flips false;
            `-ErrorAction Stop` makes it terminating; `-ErrorVariable`
            captures it.
          - **Progress / verbose stream** — per-package install log lines
            are routed through Write-UpdateStatus (transient progress,
            mirrored to -Verbose), quiet by default. No Write-Host table.

    .PARAMETER Packages
        The declarative [Package[]] collection for this bundle.

    .PARAMETER Bundle
        Bundle name (e.g. 'OSBasePackages'). Appears in log lines and
        the result record's Bundle field.

    .PARAMETER Name
        Selective install: only these packages (and their transitive
        DependsOn closure) are processed.

    .PARAMETER Skip
        Drop these packages. Packages that DependsOn-ed them log a warning.

    .PARAMETER DryRun
        Preview only — plan every action without invoking engines.
        `-DryRun` is a first-class ALIAS for the standard `-WhatIf`
        preview: it simply sets `$WhatIfPreference = $true` for the call
        scope, so it and `-WhatIf` drive the SAME ShouldProcess machinery
        (the per-engine `-WhatIf` checks, the per-hook guards below).
        Preview is opt-in; the default performs the real install.

    .PARAMETER SkipCompletion
        Don't attempt completion registration (used by tests / CI when
        the AllUsersAllHosts profile isn't writable).
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([PackageResult])]
    param(
        [Parameter(Mandatory)][object[]]$Packages,
        [Parameter(Mandatory)][string]$Bundle,
        [string[]]$Name,
        [string[]]$Skip,
        [switch]$DryRun,
        [switch]$SkipCompletion,
        # Restore the legacy "ensure present" semantics: an already-installed
        # package is reported AlreadyInstalled and left at whatever version it
        # is at, instead of being routed through the engine's upgrade path.
        # Use for bootstrap and CI smoke runs that only care about presence and
        # do not want to pay for a full upgrade sweep. See #401.
        [switch]$NoUpgrade
    )

    # Bridge the `-DryRun` alias into the single preview mechanism: flipping
    # $WhatIfPreference for this scope makes every nested `$PSCmdlet.ShouldProcess`
    # / `-WhatIf` check (here and in the engines) treat the run as a preview, so
    # `-DryRun` and `-WhatIf` are indistinguishable downstream. Derive one
    # boolean and key every preview branch off it.
    if ($DryRun) { $WhatIfPreference = $true }
    $isWhatIf = [bool]$WhatIfPreference

    # Cross-field validation is intentionally NOT done in a pre-loop. A
    # single malformed declaration must fail only THAT package (as a Failed
    # row) and let the remaining installs proceed -- mirror of
    # Invoke-PackageUpdate. See the per-package Get-PackageValidationError
    # check inside the loop below. Resolve-PackageOrder only reads
    # Name/DependsOn, so ordering before validating is safe.

    $sortArgs = @{ Packages = $Packages }
    if ($Name) { $sortArgs['Name'] = $Name }
    # A companion for a program that is not on this PC is left out, unless it
    # was asked for by name (#721).
    $companions = @($Packages | ForEach-Object { $_.Companions })
    $absent = @($companions | Where-Object { $_ -and $Name -notcontains $_ -and -not (Test-PackageTargetPresent -Name $_) })
    $Skip = @(@($Skip) + $absent | Where-Object { $_ } | Select-Object -Unique)
    if ($Skip) { $sortArgs['Skip'] = $Skip }
    $ordered = Resolve-PackageOrder @sortArgs

    Write-UpdateStatus -Activity 'Install-Package' "Invoke-PackageInstall: $Bundle ($($ordered.Count) packages)..."

    # Per-package outcome records. Emission of the [PackageResult] objects is
    # deferred until after the loop so an interactive run renders a single
    # table; failures additionally go to the error stream at each failure site.
    $states = New-Object System.Collections.Generic.List[object]
    $configFailures = New-Object System.Collections.Generic.List[object]
    $runStart = Get-Date
    $isCi = [bool]$env:CI

    # Engine ownership map for the cross-engine gate below (#464). Resolved
    # once: Get-EngineRootMap touches the filesystem (Resolve-ScoopRoot) and
    # the answer cannot change mid-sweep. A failure here is reported rather
    # than swallowed -- without the map the gate cannot run, and a skipped
    # gate is exactly the silent-duplicate behaviour the gate exists to stop.
    $engineRoots = $null
    try {
        $engineRoots = Get-EngineRootMap
    } catch {
        Write-Warning "Invoke-PackageInstall: could not map engine directories ($($_.Exception.Message)); cross-engine install detection is unavailable this run."
    }

    # Every installed app, for the check that none is installed twice (#699).
    # Read once, and only when a package needs it.
    $installedApps = $null

    $addState = {
        param($p, $st, $rs, $err)
        $states.Add([pscustomobject]@{ Pkg = $p; State = $st; Reason = $rs; Err = $err })
    }

    # Bundle scripts -- what scoop runs -- call this bare, and the module's
    # $ErrorActionPreference = 'Stop' would turn the first per-package
    # WriteError into a terminating error, abandoning every package after it
    # (#522). Without an explicit -ErrorAction, report each failure without
    # stopping and raise one summary error once every package has been tried
    # (see the end of this function). An explicit -ErrorAction keeps its
    # standard meaning: Install-Package passes Continue; Stop stops.
    $deferFailures = -not $PSBoundParameters.ContainsKey('ErrorAction')

    # Build + write the standard Failed ErrorRecord, and record the state
    # carrying that same ErrorRecord so the emitted result's .Error is
    # populated. The caller gets a Failed row plus a structured ErrorRecord
    # on the error stream.
    $failPackage = {
        param($p, $rs, $name)
        $pkgName = if ($name) { $name } else { $p.Name }
        $errRec = [System.Management.Automation.ErrorRecord]::new(
            [System.Exception]::new("${pkgName}: $rs"),
            'PackageInstallFailed',
            [System.Management.Automation.ErrorCategory]::NotInstalled,
            $p)
        & $addState $p 'Failed' $rs $errRec
        if ($deferFailures) {
            $ErrorActionPreference = 'Continue'
        }
        $PSCmdlet.WriteError($errRec)
    }

    try {
    foreach ($pkg in $ordered) {
        $state  = 'Pending'
        $reason = $null

        # Validate per package so a malformed declaration fails just this
        # one install and the batch continues (parity with the update path).
        $declErr = Get-PackageValidationError $pkg
        if ($declErr) {
            $reason = "Invalid package declaration: $declErr"
            $pkgName = if ($null -ne $pkg -and $pkg.PSObject.Properties.Name -contains 'Name') { $pkg.Name } else { '<unknown>' }
            & $failPackage $pkg $reason $pkgName
            continue
        }

        if ($pkg.CISkip -and $isCi) {
            $state  = 'Skipped'
            $reason = "CISkip: $($pkg.CISkip)"
            Write-UpdateStatus -Activity 'Install-Package' "[skip] $($pkg.Name) -- $reason"
            & $addState $pkg $state $reason $null
            continue
        }

        Write-UpdateStatus -Activity 'Install-Package' "[install] $pkg"

        # --- Cross-engine gate (#464) --------------------------------------
        # Installing on top of a copy that ANOTHER engine owns leaves two
        # installs whose PATH order -- not the declaration -- decides which
        # binary runs. Determinism here means ending with exactly one copy, so
        # there are only two acceptable outcomes: remove the predecessor the
        # bucket declared and install, or refuse and name the command.
        $migratedFrom = $null
        # Only a predecessor this run actually removed may be put back (#640).
        $predecessorRemoved = $false
        $conflict = $null
        # No engine map => no gate. Skipped rather than retried per package:
        # without -EngineRoot the probe re-runs Get-EngineRootMap internally and
        # re-throws for every package, turning one environment problem into 40
        # identical warnings. The single warning at the top of the run is the
        # notice that detection is off.
        if ($engineRoots) {
            try {
                $conflict = Get-PackageEngineConflict -Package $pkg -EngineRoot $engineRoots
            } catch {
                Write-Warning "  $($pkg.Name): cross-engine install detection failed ($($_.Exception.Message)); proceeding with the declared engine."
            }
        }

        # --- Installed another way (#699) -----------------------------------
        # The app is here, but not from the declared engine: install nothing.
        # Its settings and completion below still apply.
        $otherInstall = $null
        if (-not ($conflict -and $conflict.Declared) -and (Test-OtherInstallCheckable -Package $pkg)) {
            try {
                if ($null -eq $installedApps) { $installedApps = @(Get-InstalledAppRow) }
                $otherInstall = Find-OtherInstall -Package $pkg -App $installedApps -EngineRoot $engineRoots
            } catch {
                Write-Warning "  $($pkg.Name): could not check whether it is already installed another way ($($_.Exception.Message))."
            }
        }

        if ($conflict -and $conflict.Declared) {
            # The bucket predicted this migration (PreviousInstaller/PreviousId),
            # so the removal command is declared rather than inferred and can
            # run unattended.
            Write-UpdateStatus -Activity 'Install-Package' "  [migrate] $($pkg.Name): removing the $($conflict.Engine) install ($($conflict.PreviousId)) before installing from $($conflict.DeclaredInstaller)"
            try {
                $removal = Invoke-PredecessorUninstall -Package $pkg -WhatIf:$isWhatIf
            } catch {
                $removal = @{ State = 'Failed'; Reason = "predecessor uninstall threw: $($_.Exception.Message)" }
            }
            if ($removal.State -eq 'Failed') {
                # Installing anyway is the one thing we must not do: it would
                # produce the duplicate this gate exists to prevent.
                $reason = "Cross-engine migration from $($conflict.Engine) failed, so nothing was installed: $($removal.Reason). Remove it by hand and re-run: $($conflict.UninstallCommand)"
                & $failPackage $pkg $reason
                continue
            }
            if (-not $isWhatIf) { Update-PathFromRegistry }
            $migratedFrom = $conflict.Engine
            $predecessorRemoved = (-not $isWhatIf) -and $removal.State -eq 'Uninstalled'
        } elseif ($conflict -and -not $otherInstall) {
            # Undeclared, and either both copies are here already or only some
            # of the package's commands are. The owning engine's id is not knowable from a path,
            # so auto-removal would be a guess on a destructive operation.
            # Report loudly with the best command we can build and install
            # nothing -- a Failed row is unmissable where a Skipped row would
            # be folded into the "Hidden: ..." summary line.
            $reason = "'$($conflict.Cli)' on PATH resolves to $($conflict.Path), owned by $($conflict.Engine), not the declared $($conflict.DeclaredInstaller) install. Installing would leave two copies and PATH order, not this declaration, would decide which one runs. Remove the $($conflict.Engine) copy first: $($conflict.UninstallCommand) -- or declare PreviousInstaller/PreviousId on the package so the migration runs automatically."
            & $failPackage $pkg $reason
            continue
        }

        try {
            if ($otherInstall) {
                Write-UpdateStatus -Activity 'Install-Package' "  [skip] $($pkg.Name) -- $otherInstall"
                $result = @{ State = 'AlreadyInstalled'; Reason = $otherInstall }
            } elseif ($pkg.CustomInstallScript) {
                if ($isWhatIf) {
                    Write-UpdateStatus -Activity 'Install-Package' "  [DryRun] CustomInstallScript"
                    $result = @{ State = 'Installed'; Reason = '(DryRun)' }
                } else {
                    # Discard any pipeline output the user's
                    # CustomInstallScript may emit — we treat it as
                    # purely side-effecting (the synthesized $result
                    # below is what we actually use). Without the
                    # [void], stray return values land on our function's
                    # success stream and pollute the [Package] output.
                    [void](& $pkg.CustomInstallScript $pkg 2>$null)
                    # A custom step runs on every install and cannot tell a
                    # first run from a repeat, so its row must not claim a
                    # "new install" (#672).
                    $result = @{ State = 'Installed'; Reason = 'setup ran' }
                }
            } else {
                $result = switch ($pkg.Installer) {
                    'winget'      { Install-WingetPackage     -Package $pkg -WhatIf:$isWhatIf }
                    'scoop'       { Install-ScoopPackage      -Package $pkg -WhatIf:$isWhatIf }
                    'choco'       { Install-ChocoPackage      -Package $pkg -WhatIf:$isWhatIf }
                    'npmGlobal'   { Install-NpmGlobalPackage  -Package $pkg -WhatIf:$isWhatIf }
                    'dotnetTool'  { Install-DotnetToolPackage -Package $pkg -WhatIf:$isWhatIf }
                    default       { throw "Invoke-PackageInstall: unknown Installer '$($pkg.Installer)' for '$($pkg.Name)'." }
                }
            }

            # Install-or-upgrade (#401): "install" means "ensure LATEST", not
            # merely "ensure present". When the engine reports the package is
            # already there, route it through the same upgrade path
            # Update-Package would use. This is what makes scoop re-running a
            # bundle's installer script actually move versions, since scoop
            # itself only ever calls the installer.
            #
            # Held packages are the deliberate exception: their version is
            # coupled to another product, so an unattended upgrade is the bug.
            # Installer='custom' has no engine upgrade path and is left alone.
            if ($result.State -eq 'AlreadyInstalled' -and
                -not $otherInstall -and
                -not $NoUpgrade -and
                -not $pkg.CustomInstallScript -and
                $pkg.Installer -ne 'custom') {

                if ($pkg.HoldUpgrade) {
                    Write-UpdateStatus -Activity 'Install-Package' "  [held] $($pkg.Name) -- $($pkg.HoldUpgrade)"
                    $result = @{ State = 'AlreadyInstalled'; Reason = "Upgrade held: $($pkg.HoldUpgrade)" }
                } else {
                    Write-UpdateStatus -Activity 'Install-Package' "  [upgrade] $($pkg.Name) already installed; checking for a newer version"
                    $upgrade = Invoke-EngineUpdate -Package $pkg -WhatIf:$isWhatIf
                    # AlreadyLatest is the common, uninteresting outcome and
                    # keeps the install-shaped AlreadyInstalled status so the
                    # summary reads the way callers expect. A real version move
                    # (Updated) and a Failed upgrade both surface as themselves.
                    if ($upgrade.State -eq 'AlreadyLatest') {
                        $result = @{ State = 'AlreadyInstalled'; Reason = $upgrade.Reason }
                    } else {
                        $result = $upgrade
                    }
                }
            }

            $state  = $result.State
            $reason = $result.Reason

            # Record the migration on the row so a reclassification is visible
            # in the summary rather than looking like an ordinary install.
            if ($migratedFrom -and $state -ne 'Failed') {
                $reason = if ($reason) { "Migrated from ${migratedFrom}: $reason" } else { "Migrated from $migratedFrom." }
            }
        } catch {
            $reason = "Install threw: $($_.Exception.Message)"
            # A migration already removed the predecessor: put it back (#640).
            if ($predecessorRemoved) { $restore = Invoke-PredecessorRestore -Package $pkg; if ($restore) { $reason = "$(([string]$reason).TrimEnd('.')). $restore" } }
            & $failPackage $pkg $reason
            continue
        }

        if ($state -eq 'Failed') {
            # Engine returned a structured Failed result (e.g. winget
            # exit code mapped to State='Failed').
            if ($predecessorRemoved) { $restore = Invoke-PredecessorRestore -Package $pkg; if ($restore) { $reason = "$(([string]$reason).TrimEnd('.')). $restore" } }
            & $failPackage $pkg $reason
            continue
        }

        if (-not $isWhatIf) { Update-PathFromRegistry }

        if ($pkg.PostInstallScript) {
            if ($isWhatIf) {
                Write-UpdateStatus -Activity 'Install-Package' "  [DryRun] PostInstallScript"
            } else {
                try {
                    # PostInstallScript is purely side-effecting; discard
                    # any pipeline output so it doesn't pollute our
                    # function's success stream of [Package] objects.
                    [void](& $pkg.PostInstallScript $pkg 2>$null)
                    Update-PathFromRegistry
                } catch {
                    $reason = "PostInstallScript threw: $($_.Exception.Message)"
                    & $failPackage $pkg $reason
                    continue
                }
            }
        }

        # ConfigScript: idempotent machine configuration re-applied on every
        # install (Installed OR AlreadyInstalled), mirroring the always-run
        # nature of completion registration. A throw fails the package, like
        # PostInstallScript. See [Package].ConfigScript.
        if ($pkg.ConfigScript) {
            if ($isWhatIf) {
                Write-UpdateStatus -Activity 'Install-Package' "  [DryRun] ConfigScript ($($pkg.Name))"
            } else {
                # Capture ConfigScript output into the transient channel + a buffer
                # so success runs stay quiet and failures stay visible (#352).
                $buf = New-Object System.Collections.Generic.List[string]
                try {
                    Invoke-ConfigScriptCaptured -ConfigScript $pkg.ConfigScript -Package $pkg -Buffer $buf -Activity 'Install-Package'
                } catch {
                    $reason = "ConfigScript threw: $($_.Exception.Message)$(Get-CapturedOutputTail (($buf) -join [Environment]::NewLine))"
                    & $failPackage $pkg $reason
                    Out-CapturedFailure -Name $pkg.Name -Lines $buf
                    $configFailures.Add([pscustomobject]@{
                            Name   = $pkg.Name
                            Reason = "ConfigScript threw: $($_.Exception.Message)"
                            Output = ($buf -join [Environment]::NewLine)
                        })
                    continue
                }
            }
        }

        # After ConfigScript, which for some packages is the whole install (#721).
        if (-not $isWhatIf) {
            $verified = Test-PackageInstalled -Package $pkg
            if (-not $verified -and ($pkg.CliCommands.Count -gt 0 -or $pkg.VerifyScript)) {
                Write-Warning "  $($pkg.Name): verification failed (CliCommands not on PATH and/or VerifyScript=false)."
            }
        }

        if (-not $SkipCompletion -and -not $isWhatIf -and
            $pkg.Completion -ne 'none' -and $pkg.CliCommands.Count -gt 0) {
            foreach ($cli in $pkg.CliCommands) {
                $registerArgs = @{ Cli = $cli; Mode = $pkg.Completion }
                if ($pkg.NativeCommandScript) { $registerArgs['NativeCommand'] = $pkg.NativeCommandScript }
                # Prefer the loader's pre-captured native completer text
                # (NativeCommandOutputs[$cli]) when present -- avoids
                # re-running the CLI's `<cli> completions powershell`
                # subprocess inside Register-PackageCompletion (#212).
                if ($pkg.PSObject.Properties.Name -contains 'NativeCommandOutputs' -and $pkg.NativeCommandOutputs) {
                    $no = $pkg.NativeCommandOutputs
                    $preCaptured = $null
                    if ($no -is [hashtable] -and $no.ContainsKey($cli)) {
                        $preCaptured = [string]$no[$cli]
                    } elseif ($no.PSObject -and ($no.PSObject.Properties.Name -contains $cli)) {
                        $preCaptured = [string]$no.$cli
                    }
                    if ($preCaptured -and $preCaptured.Trim()) {
                        $registerArgs['PreCapturedNative'] = $preCaptured
                    }
                }
                try {
                    $null = Register-PackageCompletion @registerArgs
                } catch {
                    Write-Warning "  $($pkg.Name)/$cli completion registration failed: $($_.Exception.Message)"
                }
            }
        }

        & $addState $pkg $state $reason $null
    }
    }
    finally {
        # Tear down the transient status bar / progress line before emitting results
        # so the two don't fight over the host's rendering. In a finally so an aborted
        # or throwing run never leaves the terminal with a stuck VT scroll region.
        #
        # Swallowed on purpose (#451): this is cosmetic. When the run has already
        # gone wrong badly enough that even Write-UpdateStatus cannot be resolved
        # -- a bundle installer script re-imported this module with -Force and
        # disposed the session state mid-sweep -- a throw from HERE would skip the
        # [PackageResult] emission below and lose every outcome the sweep collected.
        try { Write-UpdateStatus -Activity 'Install-Package' -Completed } catch {
            Write-Verbose "Invoke-PackageInstall: progress teardown failed (ignored): $($_.Exception.Message)"
        }
    }

    # Persist a per-run failure log when any ConfigScript failed (#352).
    if ($configFailures.Count -gt 0 -and -not $isWhatIf) {
        try {
            $logName = Get-FailureLogFileName -Verb 'Install' -Timestamp $runStart
            $logPath = Get-FailureLogPath -FileName $logName -PreferredDirectory (Get-Location).Path -FallbackDirectory $env:TEMP
            $written = Write-FailureLog -Path $logPath -Verb 'Install' -Failures $configFailures.ToArray()
            Write-Host "Install-Package: wrote failure log to $written" -ForegroundColor Yellow
        } catch {
            Write-Warning "Install-Package: could not write failure log: $($_.Exception.Message)"
        }
    }

    # Emit one PackageResult per package on the success stream. The
    # format.ps1xml view renders Status as a colored glyph for interactive
    # display; piped/exported consumers see the plain Status string and the
    # structured .Error ErrorRecord on failures.
    foreach ($s in $states) {
        [PackageResult]@{
            Operation = 'Install'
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

    # Every package has been tried and reported; now fail the run as a whole
    # so scoop does not record a partly-installed bundle and the next update
    # retries it (#522).
    if ($deferFailures) {
        $failed = @($states | Where-Object State -EQ 'Failed' | ForEach-Object { if ($_.Pkg.Name) { $_.Pkg.Name } else { '<unknown>' } })
        if ($failed.Count -gt 0) {
            throw "${Bundle}: $($failed.Count) of $($states.Count) package(s) failed: $($failed -join ', '). The other packages were processed; see the results above."
        }
    }
}

function Test-PackageInstalled {
    <#
    .SYNOPSIS
        Default install verification: every Package.CliCommands entry
        resolves via Get-Command, or — when set — Package.VerifyScript
        returns truthy.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$Package)

    if ($Package.VerifyScript) {
        try { return [bool](& $Package.VerifyScript $Package) }
        catch {
            Write-Verbose "VerifyScript for '$($Package.Name)' threw: $($_.Exception.Message)"
            return $false
        }
    }

    if ($Package.CliCommands.Count -eq 0) {
        return $true
    }

    foreach ($cli in $Package.CliCommands) {
        if (-not (Get-Command $cli -ErrorAction SilentlyContinue)) { return $false }
    }
    return $true
}
