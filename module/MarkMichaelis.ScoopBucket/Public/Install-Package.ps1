function Install-Package {
    <#
    .SYNOPSIS
        User-facing helper: install one (or a few) named packages from any
        bundle in this bucket, with full DependsOn closure.

    .DESCRIPTION
        Use Install-Package when you know what you want to install ("give
        me ripgrep") but don't care which bundle declared it. It walks
        every migrated bundle via Get-BundlePackages, finds the entry
        whose Name matches, and runs that bundle's Invoke-PackageInstall
        with the -Name filter so DependsOn pulls in prerequisites.

        Use Invoke-PackageInstall (the underlying driver) only from a
        bundle's `.ps1` file — that's where the declarative `[Package[]]`
        collection lives. Bundle scripts call it once at the bottom to
        install everything they declare; end-users should reach for
        Install-Package instead, which is bundle-agnostic.

        Unlike `PackageManagement\Install-Package` (OneGet) this helper:
          - only installs packages declared in this bucket's `$Packages`
            arrays (no PSGallery / NuGet fall-through);
          - takes our refactor's option shape, not OneGet's
            -ProviderName / -RequiredVersion / etc.;
          - the OneGet cmdlet remains reachable via its full
            module-qualified name (PackageManagement\Install-Package).

    .PARAMETER Name
        One or more package names (matched case-insensitively against
        Package.Name), bundle names, or bare manifest names.

        The literal '*' (quote it) converges the machine (#454): it installs
        or upgrades every default package of every declarative bundle, and
        upgrades a package marked `Default = $false` only when it is already
        installed -- an absent one is reported Skipped with the command that
        installs it. Config-only bare manifests are never included. A package
        or bundle also named explicitly is installed regardless of its
        default.

    .PARAMETER DryRun
        Preview only — plan every action without invoking engines.
        `-DryRun` is the preferred ALIAS for the idiomatic `-WhatIf`
        preview: supplying it sets `$WhatIfPreference = $true` for the
        whole call so it and `-WhatIf` (and `-Confirm`) drive the SAME
        ShouldProcess machinery across every dispatch path. Preview is
        opt-in; the default performs real installs, and `-WhatIf:$false`
        forces execution.

    .PARAMETER SkipCompletion
        Don't attempt completion registration.

    .PARAMETER NoUpgrade
        Keep the legacy "ensure present" semantics: leave an already-installed
        package at its current version instead of routing it through the
        engine's upgrade path. Install otherwise means "ensure latest" (#401).

    .PARAMETER BucketPath
        Override the auto-detected bucket directory.

    .EXAMPLE
        Install-Package -Name 'ripgrep'

    .EXAMPLE
        Install-Package -Name 'BitwardenCli' -DryRun

    .EXAMPLE
        Install-Package -Name '*' -DryRun
        # Preview converging this machine: every default package installed or
        # upgraded, optional packages upgraded only where already installed.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([PackageResult])]
    param(
        # Omit it to choose from the interactive picker (#543).
        [Parameter(Position = 0)][string[]]$Name,
        [switch]$DryRun,
        [switch]$SkipCompletion,
        [switch]$NoUpgrade,
        # Show every package in the result table, including unchanged rows
        # (AlreadyInstalled / Skipped). By default only changed rows
        # (Installed / Failed) are shown and the rest are summarized in a
        # one-line host message. See #283.
        [switch]$IncludeUnchanged,
        [string]$BucketPath
    )

    # Bridge the preferred `-DryRun` alias into the single preview mechanism:
    # set $WhatIfPreference for this scope so `-DryRun`, `-WhatIf`, and
    # `-Confirm` all flow through the same ShouldProcess checks (the engine
    # `-WhatIf` gates on paths (a)/(b) and the $PSCmdlet.ShouldProcess gate on
    # the bare-manifest path (c) below). Derive one boolean to thread through.
    if ($DryRun) { $WhatIfPreference = $true }
    $isWhatIf = [bool]$WhatIfPreference

    # Only leaving -Name out opens the picker (#543). An empty list -- say, a
    # script variable that came back empty -- is a mistake, not a request to
    # choose, and used to be refused by the mandatory parameter.
    $usePicker = -not $PSBoundParameters.ContainsKey('Name')
    if (-not $usePicker -and @($Name | Where-Object { $_ }).Count -eq 0) {
        throw "Install-Package: -Name is empty. Name a package or bundle, use -Name '*' for the default set, or leave -Name out to choose from a list."
    }
    # Refuse before the seconds-long bucket scan, so the answer is immediate.
    if ($usePicker -and -not (Test-PickerInteractive)) {
        throw "Install-Package: with no -Name, Install-Package lets you choose from a list, which needs an interactive console. Name what to install (Install-Package -Name <package or bundle>), or install the default set: Install-Package -Name '*'"
    }

    $bundleArgs = @{}
    if ($BucketPath) { $bundleArgs['BucketPath'] = $BucketPath }
    $bundles = Get-BundlePackages @bundleArgs

    # Resolve the effective bucket directory once for manifest fallbacks
    # below (case (c) — `scoop install <name>` for bare json manifests
    # and imperative `.ps1` bundles).
    $effectiveBucket = $BucketPath
    if (-not $effectiveBucket) {
        $effectiveBucket = Resolve-BucketPath -CallerScriptRoot $PSScriptRoot
    }

    # Index lookups: bundle name → bundle entry (only declarative bundles
    # i.e. bundles with at least one [Package] captured by
    # Get-BundlePackages); package name → bundle entry.
    $bundleIndex = @{}
    foreach ($b in $bundles) {
        if ($b.Packages -and $b.Packages.Count -gt 0) {
            $bundleIndex[$b.Bundle] = $b
        }
    }

    # Classify each requested name into one of three dispatch buckets:
    #   ByName    — Package.Name match within a declarative bundle.
    #               Carries forward existing -Name-filtered dispatch.
    #   FullBundle — Bundle name match (declarative bundle, install
    #               every package it declares).
    #   Manifest  — `<name>.json` exists but no [Package] match and no
    #               declarative-bundle match. Falls through to
    #               `scoop install <name>` so the manifest's
    #               `installer.script` runs verbatim.
    $byBundle      = @{}
    $fullBundles   = New-Object System.Collections.Generic.List[object]
    $manifestNames = New-Object System.Collections.Generic.List[string]
    $firstManifests = @()
    $starSeen      = $false

    foreach ($needed in $Name) {
        # '*' converges the machine (#454); expanded below, once every explicit
        # name is classified, so an explicitly named package is never also
        # reported as skipped.
        if ($needed -eq '*') { $starSeen = $true; continue }

        # (a) Exact Package.Name match wins over bundle / manifest
        # matches — most precise intent, and what the historical contract
        # already implied.
        $found = $false
        foreach ($b in $bundles) {
            foreach ($p in $b.Packages) {
                if ($p.Name -ieq $needed) {
                    if (-not $byBundle.ContainsKey($b.BundlePath)) {
                        $byBundle[$b.BundlePath] = @{
                            BundlePath = $b.BundlePath
                            Bundle     = $b.Bundle
                            Names      = [System.Collections.Generic.List[string]]::new()
                        }
                    }
                    $byBundle[$b.BundlePath].Names.Add($p.Name)
                    $found = $true
                    break
                }
            }
            if ($found) { break }
        }
        if ($found) { continue }

        # (b) Bundle name match — install every package in the bundle.
        $bundleMatch = $null
        foreach ($key in $bundleIndex.Keys) {
            if ($key -ieq $needed) { $bundleMatch = $bundleIndex[$key]; break }
        }
        if ($bundleMatch) {
            $fullBundles.Add($bundleMatch)
            continue
        }

        # (c) Bare manifest fallback — any `<name>.json` we haven't
        # otherwise classified, including imperative `.ps1` bundles
        # (Chocolatey, Gemini, ClaudeExcel, PowerShell, ...) whose
        # `Get-BundlePackages` Packages array is empty.
        #
        # Searched RECURSIVELY (Resolve-BucketManifestPath), matching both
        # scoop itself and bundle discovery: in the grouped bucket layout the
        # config-only manifests all live in a category subfolder
        # (developer/GitConfigVSCode.json, os/EnableRemoteDesktop.json, ...), so a
        # root-only probe made every one of them unreachable by name. See #452.
        if ($effectiveBucket) {
            if (Resolve-BucketManifestPath -Name $needed -BucketPath $effectiveBucket) {
                $manifestNames.Add($needed)
                continue
            }
        }

        throw "Install-Package: no bundle declares a package named '$needed' and no '$needed.json' manifest was found in the bucket."
    }

    # --- No names: let the owner choose from the picker (#543) ------------
    # The picker returns the same shape the name classification builds --
    # package names per bundle, plus bare manifest names -- so everything below
    # (dispatch, completion, summary) is shared.
    if ($usePicker) {
        $catalog = Get-PackageCatalog -BucketPath $effectiveBucket -Bundle $bundles
        Write-Host 'Checking what is installed...'
        $plan = Show-PackagePicker -Catalog $catalog -Installed (Get-InstalledPackageMap -Catalog $catalog)
        if (-not $plan) {
            Write-Host 'Install-Package: cancelled; nothing was installed.'
            return
        }
        if (@($plan.ByBundle.Keys).Count -eq 0 -and @($plan.Manifests).Count -eq 0) {
            Write-Host 'Install-Package: nothing is checked; nothing was installed.'
            return
        }
        foreach ($entry in $plan.ByBundle.Values) { $byBundle[$entry.BundlePath] = $entry }
        # A manifest both needed and checked is dispatched once.
        foreach ($m in @($plan.First) + @($plan.Manifests)) { if ($m -and -not @($manifestNames | Where-Object { $_ -ieq $m })) { $manifestNames.Add($m) } }
        $firstManifests = @($plan.First | Where-Object { $_ })
        # The next run starts from what is installed (#645); a dry run
        # installs nothing, so it is not recorded.
        if (-not $isWhatIf) { Set-PickerInstalledMarker }
    }

    # --- '*': every default package, plus optional ones already installed ---
    # Bundles named explicitly install in full, so '*' leaves them alone.
    # Config-only bare manifests are never swept in (see Resolve-DefaultInstallSet).
    $skippedOptional = @()
    if ($starSeen) {
        if ($bundleIndex.Count -eq 0) {
            throw "Install-Package: '*' found no declarative bundle to converge in '$effectiveBucket'."
        }
        $requested = @{}
        foreach ($entry in $byBundle.Values) { $requested[$entry.BundlePath] = @($entry.Names) }
        $plan = Resolve-DefaultInstallSet -Bundle @($bundleIndex.Values) -Requested $requested `
            -FullBundlePath @($fullBundles | ForEach-Object { $_.BundlePath })
        foreach ($b in $bundleIndex.Values) {
            if (-not $plan.Names.ContainsKey($b.BundlePath)) { continue }
            if (-not $byBundle.ContainsKey($b.BundlePath)) {
                $byBundle[$b.BundlePath] = @{
                    BundlePath = $b.BundlePath
                    Bundle     = $b.Bundle
                    Names      = [System.Collections.Generic.List[string]]::new()
                }
            }
            foreach ($n in $plan.Names[$b.BundlePath]) {
                if ($byBundle[$b.BundlePath].Names -notcontains $n) { $byBundle[$b.BundlePath].Names.Add($n) }
            }
            # An optional companion does not come along with its package (#563).
            if ($plan.Skip -and $plan.Skip.ContainsKey($b.BundlePath)) { $byBundle[$b.BundlePath]['Skip'] = @($plan.Skip[$b.BundlePath]) }
        }
        $skippedOptional = @($plan.Skipped)
    }

    # Track per-bundle errors across both dispatch loops so the sweep
    # cannot be aborted by a caller that runs with $ErrorActionPreference='Stop'
    # (which would otherwise upgrade Invoke-PackageInstall's non-terminating
    # WriteError into a terminating error at the call site). Mirrors the
    # resilient sweep Update-Package uses (#272).
    $pkgErrors = [System.Collections.Generic.List[object]]::new()

    # Collect every PackageResult the driver emits so the summary view can
    # filter to changed rows and render a single table. See #283.
    $results = New-Object System.Collections.Generic.List[object]

    # A bundle '*' could not plan is reported like a dispatch that died: a
    # Failed row plus its ErrorRecord, while the other bundles still converge.
    if ($starSeen) {
        foreach ($failure in @($plan.Failed)) {
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
        }
    }

    # --- Elevate only the admin steps (#630) --------------------------------
    # An elevated window installs everything in place, as before. A normal
    # window splits the plan: admin packages first, in one elevated child (one
    # Windows prompt), then the rest here. Completion still imports for every
    # package that was installed, in either batch.
    $completionByBundle = @($byBundle.Values)
    $completionFullBundles = $fullBundles.ToArray()
    $elevation = Get-ElevationContext
    $handoff = $null
    # Rows from a child process: collect, and report a Failed one as an error
    # without stopping (the module runs with Stop; same rule as #522).
    $errorActionBound = $PSBoundParameters.ContainsKey('ErrorAction')
    $addChildRow = {
        param($row)
        $results.Add($row)
        if ($row.Status -eq 'Failed') {
            $errRec = if ($row.Error) { $row.Error } else {
                [System.Management.Automation.ErrorRecord]::new(
                    [System.Exception]::new("$($row.Name): $($row.Reason)"), 'PackageInstallFailed',
                    [System.Management.Automation.ErrorCategory]::NotInstalled, $row.Name)
            }
            $pkgErrors.Add($errRec)
            if (-not $errorActionBound) { $ErrorActionPreference = 'Continue' }
            $PSCmdlet.WriteError($errRec)
        }
    }
    if (-not $elevation.Elevated -or $elevation.OtherAccount) {
        $split = $null
        try {
            $split = Split-InstallPlanByElevation -Entry @(Get-ElevationPlanEntry -ByBundle @($byBundle.Values) -FullBundle $fullBundles.ToArray()) `
                -Manifest @($manifestNames) -First $firstManifests
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            Write-Warning "Install-Package: could not work out which packages need admin ($($_.Exception.Message)); installing everything in this window."
        }
    }

    # A bundle whose file is gone has no packages; it stays in this window's
    # dispatch, which reports it (#559).
    $missingBundles = if ($split) { @($split.User.Entries | Where-Object { @($_.Packages).Count -eq 0 }) } else { @() }
    if ($elevation.Elevated -and $elevation.OtherAccount -and $split -and
        @($split.User.Entries | Where-Object { @($_.Packages).Count -and @($_.Names).Count }).Count -gt 0) {
        # Elevated as another account (#630): the admin packages install here;
        # the per-user ones install as the signed-in user, after them.
        $userEntries = @($split.User.Entries | Where-Object { @($_.Packages).Count -and @($_.Names).Count })
        $userLabels = @($userEntries | ForEach-Object { $_.Names } | Where-Object { $_ })
        if ($isWhatIf) {
            Write-Host "Install-Package: this window runs as $($elevation.CurrentUser), not the signed-in user $($elevation.SignedInUser); a real run installs these as $($elevation.SignedInUser): $($userLabels -join ', ')"
        } else {
            $handoff = [pscustomobject]@{ Entries = $userEntries; Labels = $userLabels }
            $byBundle = @{}
            foreach ($a in @($split.Admin.Entries) + $missingBundles) { $byBundle[$a.BundlePath] = $a }
            $fullBundles = [System.Collections.Generic.List[object]]::new()
        }
    } elseif (-not $elevation.Elevated) {
        if ($split -and @($split.Admin.Labels).Count -gt 0) {
            if ($isWhatIf) {
                Write-Host "Install-Package: these need admin, so a real run from this window elevates them first (one Windows prompt): $(@($split.Admin.Labels) -join ', ')"
            } else {
                $choice = Read-ElevationChoice -Context $elevation -Label @($split.Admin.Labels) -Total $split.Total
                if ($choice -eq 'Cancel') {
                    Write-Host 'Install-Package: cancelled; nothing was installed.'
                    return
                }
                $notInstalled = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
                if ($choice -eq 'Elevate') {
                    # A full path: the admin window may start in another folder.
                    $childBucket = if ($effectiveBucket) { (Resolve-Path -LiteralPath $effectiveBucket).ProviderPath } else { $null }
                    foreach ($row in @(Invoke-ElevatedInstallBatch -Context $elevation -Admin $split.Admin `
                                -BucketPath $childBucket -NoUpgrade:$NoUpgrade -SkipCompletion:$SkipCompletion)) {
                        if ($row.Status -in 'Failed', 'Skipped') { [void]$notInstalled.Add($row.Name) }
                        . $addChildRow $row
                    }
                } else {
                    foreach ($label in @($split.Admin.Labels)) {
                        $results.Add([PackageResult]@{ Operation = 'Install'; Status = 'Skipped'; Name = $label; Reason = 'needs admin; skipped at the prompt' })
                        [void]$notInstalled.Add($label)
                    }
                    $completionFullBundles = @()
                }
                # A user package that depends on an admin package that did not
                # install is skipped too, rather than failing on its own.
                foreach ($row in @(Skip-BlockedUserPackage -Entry @($split.User.Entries) -NotInstalled $notInstalled)) { $results.Add($row) }
                if ($choice -ne 'Elevate') {
                    $completionByBundle = @($split.User.Entries | Where-Object { @($_.Names).Count })
                }
                # The rest of this run installs the user packages only.
                $byBundle = @{}
                foreach ($u in @($split.User.Entries | Where-Object { @($_.Names).Count }) + $missingBundles) { $byBundle[$u.BundlePath] = $u }
                $fullBundles = [System.Collections.Generic.List[object]]::new()
                $manifestNames = New-Object System.Collections.Generic.List[string]
                $firstManifests = @()
            }
        }
    }

    # Bare manifests (dispatch (c) below) run in two passes: the ones the
    # picker's plan needs before anything else (Chocolatey, which the choco
    # packages install with, #559), then the rest after the bundles.
    $manifestPackagesToImport = New-Object System.Collections.Generic.List[object]
    $manifestEngineRoots = $null
    $dispatchManifests = {
        param([string[]]$Names)
    # --- Dispatch (c): scoop install fallback for bare manifests -----------
    # Some bare `<name>.json` manifests are ALSO declared by a [Package] in a
    # bundle via its Id (with the owner prefix stripped -- e.g. the package
    # whose Id is 'MarkMichaelis/VisualStudio2026Enterprise' declares the
    # 'VisualStudio2026Enterprise.json' manifest). Those packages carry the
    # completion metadata (CliCommands / Completion / NativeCommandScript) that
    # path (a) would register when installed by Package.Name. Resolve that
    # declaring [Package] after the install so reaching a manifest by its
    # *manifest* name registers the same completers path (a) does. Manifests
    # with no declaring [Package] are genuinely metadata-less and dispatch as a
    # plain `scoop install` with no completion (#291).
    # Engine ownership map for the cross-engine gate below (#464), resolved once.
    if (@($Names).Count -gt 0 -and $null -eq $manifestEngineRoots) {
        try {
            $manifestEngineRoots = Get-EngineRootMap
        } catch {
            Write-Warning "Install-Package: could not map engine directories ($($_.Exception.Message)); cross-engine detection is unavailable for manifest dispatch this run."
        }
    }

    foreach ($n in @($Names)) {
        # --- Cross-engine gate for the manifest path (#464) ----------------
        # This path dispatches `scoop install <manifest>` directly and never
        # reaches Invoke-PackageInstall, so without its own gate it is a hole
        # straight through the one in the driver: reaching a package by its
        # MANIFEST name instead of its Package.Name (e.g. 'ClaudeCode' rather
        # than 'Claude Code CLI') would install a scoop copy with no detection
        # at all. Both lookups below are by Id, which is the only link a bare
        # manifest has back to a declaration.
        $supersededBy = $null
        $declaredBy   = $null
        foreach ($b in $bundles) {
            foreach ($p in $b.Packages) {
                $prevId = if ($p.PSObject.Properties['PreviousId']) { [string]$p.PreviousId } else { '' }
                if ($prevId -and (($prevId -split '/')[-1] -ieq $n)) { $supersededBy = $p; break }
                # Only a scoop package can declare a scoop manifest -- the link
                # IS its Id ('MarkMichaelis/<manifest>') -- so an Id-base match
                # on a winget/choco/etc. package is coincidental and must not be
                # conflict-checked as if it owned this manifest. Same guard the
                # completion-registration lookup below applies, for the same
                # reason. (A RECLASSIFIED package no longer matches here at all;
                # that is what the PreviousId lookup above is for.)
                #
                # First declaration wins, the way path (a) resolves a
                # Package.Name match -- without the guard the LAST bundle
                # scanned would win and an Id-base collision would make the
                # refusal nondeterministic. The scan continues regardless,
                # because a superseded match outranks a declaring one.
                if (-not $declaredBy -and $p.Id -and $p.Installer -ieq 'scoop' -and
                    (($p.Id -split '/')[-1] -ieq $n)) { $declaredBy = $p }
            }
            if ($supersededBy) { break }
        }

        if ($supersededBy) {
            # The declaration says this manifest IS the previous engine's
            # install. Running it would re-create exactly the copy a migration
            # exists to remove, so refuse regardless of current PATH state.
            $failure = New-BundleDispatchFailure -Bundle '(manifest)' -Name $n `
                -Installer 'scoop' -Id $n -Message ("manifest '$n' is the superseded $($supersededBy.PreviousInstaller) install of '$($supersededBy.Name)', which is now declared as $($supersededBy.Installer) ($($supersededBy.Id)). Installing it would re-create the copy the migration removes. Install it by package name instead: Install-Package -Name '$($supersededBy.Name)'")
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
            continue
        }

        if ($declaredBy -and $manifestEngineRoots) {
            $conflict = $null
            try {
                $conflict = Get-PackageEngineConflict -Package $declaredBy -EngineRoot $manifestEngineRoots
            } catch {
                Write-Warning "  ${n}: cross-engine install detection failed ($($_.Exception.Message)); proceeding with scoop install."
            }
            if ($conflict) {
                # Refuse rather than migrate: the declared-migration flow lives
                # on the Package.Name path, and the message names it, so there
                # is exactly one place that performs an automatic uninstall.
                $hint = if ($conflict.Declared) {
                    "Install it by package name so the declared migration runs: Install-Package -Name '$($declaredBy.Name)'"
                } else {
                    "Remove the $($conflict.Engine) copy first: $($conflict.UninstallCommand)"
                }
                $failure = New-BundleDispatchFailure -Bundle '(manifest)' -Name $n `
                    -Installer 'scoop' -Id $n -Message ("'$($conflict.Cli)' on PATH resolves to $($conflict.Path), owned by $($conflict.Engine), not the declared $($conflict.DeclaredInstaller) install of '$($declaredBy.Name)'. Installing manifest '$n' would leave two copies and PATH order, not this declaration, would decide which one runs. $hint")
                $pkgErrors.Add($failure.Error)
                $PSCmdlet.WriteError($failure.Error)
                $results.Add($failure)
                continue
            }
        }

        Write-UpdateStatus -Activity 'Install-Package' "Install-Package: dispatching manifest '$n' via scoop install (no declarative [Package] match)..."
        # Preview mode is uniform across all dispatch paths via the single
        # ShouldProcess mechanism. Paths (a)/(b) forward the preview flag to
        # Invoke-PackageInstall; here we gate the real `scoop install` with
        # $PSCmdlet.ShouldProcess so `-DryRun`/`-WhatIf`/`-Confirm` all skip
        # the engine call identically while still logging the planned action.
        if (-not $PSCmdlet.ShouldProcess($n, 'scoop install')) {
            Write-UpdateStatus -Activity 'Install-Package' "  [DryRun] scoop install $n"
            continue
        }
        # Clear any stale $LASTEXITCODE first. If `scoop` resolves to a
        # PowerShell function/wrapper that runs no native command, it leaves
        # $LASTEXITCODE untouched; a leftover non-zero value from an earlier
        # command would otherwise be misread as a failed install and wrongly
        # suppress completion. A null exit code is treated as success below.
        $global:LASTEXITCODE = $null
        # Delegate to scoop. We pass the bare name (assumes the
        # MarkMichaelis bucket has been added — see
        # `Install-Package AddMarkMichaelisScoopBucket`); scoop will
        # resolve and run the manifest's installer.script.
        #
        # Out of process (#451): that installer.script re-imports this module
        # with -Force, which would dispose the session state an in-process
        # scoop is running inside. See Invoke-ScoopCommand.
        try {
            Invoke-ScoopCommand install $n
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            # A manifest that cannot even be dispatched must not abort the rest
            # of the sweep.
            $failure = New-BundleDispatchFailure -Bundle '(manifest)' -Name $n `
                -Installer 'scoop' -Id $n -Message "scoop install threw: $($_.Exception.Message)"
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
            continue
        }
        # Capture scoop's exit status BEFORE any other command can clobber
        # $LASTEXITCODE. A failed install must not register completers for a
        # CLI that was never actually installed. Treat a null exit code (no
        # native command ran, e.g. a stubbed scoop) as success so the
        # best-effort registration still fires in that case.
        $installExit = $LASTEXITCODE

        if (-not $SkipCompletion -and ($null -eq $installExit -or $installExit -eq 0)) {
            # Find the declarative [Package] (if any) whose Id base name
            # matches this manifest. The Id may carry an owner/bucket prefix
            # ('<owner>/<manifest>'); the manifest base name is the segment
            # after the last '/'.
            $declaring = $null
            foreach ($b in $bundles) {
                foreach ($p in $b.Packages) {
                    if (-not $p.Id) { continue }
                    # Only scoop-installed packages can declare a scoop
                    # manifest; an Id-base collision with a winget/choco/etc.
                    # package is coincidental and must not borrow its
                    # completion metadata.
                    if ($p.Installer -ine 'scoop') { continue }
                    $manifestBase = ($p.Id -split '/')[-1]
                    if ($manifestBase -ieq $n -and $p.Completion -ne 'none') {
                        $declaring = $p
                        break
                    }
                }
                if ($declaring) { break }
            }

            if ($declaring -and $declaring.CliCommands -and $declaring.CliCommands.Count -gt 0) {
                # Persistent sentinel-block registration -- mirrors the path (a)
                # flow in Invoke-PackageInstall so a fresh pwsh inherits the
                # completers on next startup.
                foreach ($cli in $declaring.CliCommands) {
                    $registerArgs = @{ Cli = $cli; Mode = $declaring.Completion }
                    if ($declaring.NativeCommandScript) { $registerArgs['NativeCommand'] = $declaring.NativeCommandScript }
                    # Prefer the loader's pre-captured native completer text
                    # (NativeCommandOutputs[$cli]) when present -- the live
                    # NativeCommandScript scriptblock is stripped by the
                    # Get-BundlePackages JSON round-trip.
                    if ($declaring.PSObject.Properties.Name -contains 'NativeCommandOutputs' -and $declaring.NativeCommandOutputs) {
                        $no = $declaring.NativeCommandOutputs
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
                        Write-Warning "  $n/$cli completion registration failed: $($_.Exception.Message)"
                    }
                }
                # Queue the declaring package for in-session import below.
                [void]$manifestPackagesToImport.Add($declaring)
            }
        }
    }

    }
    . $dispatchManifests @($manifestNames | Where-Object { $firstManifests -contains $_ })

    # --- Dispatch (a): Package.Name flow with -Name filter -----------------
    # In-process: reconstruct real [Package] objects from the bundle and call
    # the driver directly (same model Update-Package uses), so results flow
    # back as live PackageResult objects rendered once by the format view.
    # Bundle-name order keeps a '*' sweep's transcript stable run to run.
    foreach ($entry in @($byBundle.Values | Sort-Object { $_.Bundle })) {
        $pkgObjects = @(Get-BundlePackageObjects -BundlePath $entry.BundlePath)
        # A companion the picker's owner unchecked is skipped (#559). Named
        # packages leave out the optional companions nobody asked for (#563).
        $skip = if ($entry.PSObject.Properties['Skip'] -or ($entry -is [hashtable] -and $entry.ContainsKey('Skip'))) {
            @($entry.Skip | Where-Object { $_ })
        } elseif (@($entry.Names | Where-Object { $_ }).Count -gt 0) {
            @(Get-OptionalCompanionSkip -Packages $pkgObjects -Name @($entry.Names))
        } else {
            @()   # a whole bundle installs everything it declares
        }
        # -ErrorAction/-ErrorVariable only tame the driver's NON-terminating
        # PackageInstallFailed records. A *terminating* error raised inside the
        # driver (#451: a torn-down module session state made the driver's own
        # Write-UpdateStatus teardown throw) propagates regardless and used to
        # abort the whole sweep, discarding every result collected so far. Keep
        # each bundle's blast radius to that bundle. See also #272.
        try {
            Assert-BundleFileExists -BundlePath $entry.BundlePath
            $results.AddRange([object[]]@(
                Invoke-PackageInstall -Packages $pkgObjects -Bundle $entry.Bundle `
                    -Name @($entry.Names) -Skip $skip -DryRun:$isWhatIf -SkipCompletion:$SkipCompletion `
                    -NoUpgrade:$NoUpgrade `
                    -ErrorAction Continue -ErrorVariable +pkgErrors))
        } catch [System.Management.Automation.PipelineStoppedException] {
            # An interrupt must stop the sweep, not be filed as a bundle failure.
            throw
        } catch {
            $failure = New-BundleDispatchFailure -Bundle $entry.Bundle -Message $_.Exception.Message
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
        }
    }

    # --- Dispatch (b): full-bundle install (no -Name filter) ---------------
    foreach ($b in $fullBundles) {
        Write-UpdateStatus -Activity 'Install-Package' "Install-Package: dispatching bundle '$($b.Bundle)' (all packages)..."
        $pkgObjects = @(Get-BundlePackageObjects -BundlePath $b.BundlePath)
        try {
            Assert-BundleFileExists -BundlePath $b.BundlePath
            $results.AddRange([object[]]@(
                Invoke-PackageInstall -Packages $pkgObjects -Bundle $b.Bundle `
                    -DryRun:$isWhatIf -SkipCompletion:$SkipCompletion `
                    -NoUpgrade:$NoUpgrade `
                    -ErrorAction Continue -ErrorVariable +pkgErrors))
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            $failure = New-BundleDispatchFailure -Bundle $b.Bundle -Message $_.Exception.Message
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
        }
    }

    . $dispatchManifests @($manifestNames | Where-Object { $firstManifests -notcontains $_ })

    # --- Per-user packages as the signed-in user (#630) -------------------
    if ($handoff) {
        $notInstalled = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($r in $results) { if ($r.Status -in 'Failed', 'Skipped') { [void]$notInstalled.Add($r.Name) } }
        foreach ($row in @(Skip-BlockedUserPackage -Entry $handoff.Entries -NotInstalled $notInstalled)) { $results.Add($row) }
        $userEntries = @($handoff.Entries | Where-Object { @($_.Names).Count })
        if ($userEntries.Count) {
            $childBucket = if ($effectiveBucket) { (Resolve-Path -LiteralPath $effectiveBucket).ProviderPath } else { $null }
            $batch = [pscustomobject]@{ Entries = $userEntries; Labels = @($userEntries | ForEach-Object { $_.Names }) }
            # The admin packages are in already: a hand-off that throws must
            # not lose their rows, so it becomes Failed rows like any bundle.
            $handoffRows = try {
                @(Invoke-SignedInUserInstallBatch -Context $elevation -Batch $batch `
                        -BucketPath $childBucket -NoUpgrade:$NoUpgrade -SkipCompletion:$SkipCompletion)
            } catch [System.Management.Automation.PipelineStoppedException] {
                throw
            } catch {
                $why = $_.Exception.Message
                @(foreach ($l in $batch.Labels) {
                    New-BundleDispatchFailure -Bundle '(signed-in user)' -Name $l -Message "Not installed as $($elevation.SignedInUser): $why"
                })
            }
            foreach ($row in $handoffRows) { . $addChildRow $row }
        }
    }

    # --- Post-install: register completers in the caller's session ---------
    # Register-PackageCompletion writes sentinel blocks to
    # $PROFILE.AllUsersAllHosts in the child pwsh that runs the bundle;
    # those blocks only auto-load on the next pwsh startup. To save users
    # the "open a fresh terminal" dance, re-resolve each just-installed
    # CLI's completion source from the declarative [Package] data and
    # invoke Register-ArgumentCompleter directly in the current session.
    # Register-ArgumentCompleter -Native is process-global so this works
    # regardless of module scope.
    if (-not $SkipCompletion -and -not $isWhatIf) {
        # NOTE: List[object] (not List[Package]) because $b.Packages items
        # are JSON-deserialized PSCustomObjects from Get-BundlePackages'
        # child runspace, not real [Package] instances. PowerShell can't
        # coerce PSCustomObject -> Package, so List[Package].Add throws
        # "Cannot find an overload for 'Add' and the argument count: '1'".
        # Import-PackageCompletion only reads property names off the
        # objects, so PSCustomObject works fine downstream.
        $packagesToImport = New-Object System.Collections.Generic.List[object]
        foreach ($entry in $completionByBundle) {
            foreach ($b in $bundles) {
                if ($b.BundlePath -ne $entry.BundlePath) { continue }
                foreach ($p in $b.Packages) {
                    if ($entry.Names -contains $p.Name -and $p.Completion -ne 'none') {
                        [void]$packagesToImport.Add($p)
                    }
                }
            }
        }
        foreach ($b in $completionFullBundles) {
            foreach ($p in $b.Packages) {
                if ($p.Completion -ne 'none') { [void]$packagesToImport.Add($p) }
            }
        }
        # Path (c): packages whose manifest was installed via `scoop install`
        # but that a bundle declares via Id (#291). Already filtered to
        # Completion != 'none' and CliCommands present in the dispatch loop.
        foreach ($p in $manifestPackagesToImport) {
            [void]$packagesToImport.Add($p)
        }
        if ($packagesToImport.Count -gt 0) {
            $imported = Import-PackageCompletion -Package $packagesToImport
            $ok = @($imported | Where-Object Action -eq 'Registered')
            if ($ok.Count -gt 0) {
                Write-Host ""
                Write-Host "Install-Package: registered completers in current session for: $(($ok.Cli) -join ', ')"
            }
        }
    }

    # $pkgErrors is collected across every dispatch loop precisely so the run can
    # end with one unmissable line saying the sweep continued past failures --
    # it was never reported, so a machine that converged only partway looked
    # exactly like a clean run (#451). Mirrors Update-Package (#272).
    #
    # A terminating error inside an engine or script also leaks (duplicated)
    # into -ErrorVariable, a PowerShell quirk, but those carry their original
    # FullyQualifiedErrorId rather than 'PackageInstallFailed'. Filtering keeps
    # the reported count equal to the real number of failed packages.
    $failed = @($pkgErrors | Where-Object { $_.FullyQualifiedErrorId -like 'PackageInstallFailed*' })
    if ($failed.Count -gt 0) {
        Write-Warning "Install-Package: $($failed.Count) package install(s) failed; the sweep continued past each failure. See errors above for details."
    }

    # Optional packages '*' left out: Skipped rows, counted in the summary line.
    foreach ($row in $skippedOptional) { $results.Add($row) }

    # Emit the collected results through the summary view: changed rows only by
    # default (with a one-line host summary of the rest), or every row under
    # -IncludeUnchanged. See #283.
    Select-PackageResultSummary -Result $results.ToArray() -IncludeUnchanged:$IncludeUnchanged
}
