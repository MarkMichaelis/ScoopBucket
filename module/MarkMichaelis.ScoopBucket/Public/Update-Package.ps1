function Update-Package {
    <#
    .SYNOPSIS
        Update packages declared by this bucket (default), or update every
        installed package on the machine across all supported engines
        (-MachineWide).

    .DESCRIPTION
        Two operating modes:

        1) Bucket-scoped (default, -Name). Mirrors Install-Package's
           name-resolution model with one extra wildcard shorthand:
             (*) The literal '*' expands to "every declarative package across
                 every bundle in this bucket" (the bucket-wide update sweep).
             (a) Package.Name match within a declarative bundle.
             (b) Bundle-name match — update every package in the bundle.
             (c) Bare manifest fallback — `<name>.json` with no declarative
                 owner: no metadata to drive a typed update; surface as
                 Skipped with a reason.

           This mode operates ONLY on packages declared in this bucket's
           bundles. To update every installed package on the machine
           regardless of source, use -MachineWide.

        2) Machine-wide (-MachineWide, mutually exclusive with -Name).
           Sweeps every package manager this module knows about — winget,
           scoop, chocolatey, npm (global), and dotnet tools — and runs
           that engine's bulk-upgrade command. **This updates EVERY installed
           package the engine knows about on the local machine, INCLUDING
           packages that were NOT installed by this bucket.** Bundle metadata
           is bypassed entirely; DependsOn, PostInstallScript,
           PostUpdateScript, and CISkip have no effect in this mode.
           Tab-completers are not refreshed automatically — run
           Update-PackageCompletion afterwards if you need the latest CLI
           completers. Engines that aren't installed on the machine are
           skipped silently with a Skipped row in the summary; a per-engine
           failure does not abort the remaining sweeps.

        For each resolved package in bucket-scoped mode the dispatch goes
        through Invoke-PackageUpdate which:
          - Topologically sorts by DependsOn (does NOT auto-install
            missing prereqs — warns instead).
          - Runs the per-engine `Update-*Package` (or PostUpdateScript
            for Installer='custom').
          - Refreshes `$env:Path` and re-registers completion when a
            CLI version actually changed.

        A package named individually that is not installed is offered for
        installation (#681): an interactive window asks (Enter means yes), and
        a session where nobody can answer (redirected input, -NonInteractive,
        CI) or -Confirm:$false installs it through Install-Package without
        asking. '*' and bundle names skip packages that are not installed.
        A preview installs nothing; for winget, Chocolatey and dotnet tools it
        also says that the package is missing.

        Before any per-app scoop update runs in bucket-scoped mode, the
        scoop bucket clones under ~/scoop/buckets/<name> are refreshed
        once (`scoop update` with no args) so that per-app updates see
        the latest manifests rather than a stale local mirror. See #267.
        When Scoop is machine-wide, a normal window asks first, because the
        refresh needs admin. A refresh that did not happen, or that left a
        bucket behind, is a warning, and the updates continue (#703).
        Suppress with -SkipBucketRefresh.

    .PARAMETER Name
        One or more package names, bundle names, or the literal '*'.
        Operates ONLY on packages declared in this bucket's bundles.
        Mutually exclusive with -MachineWide. To update every installed
        package on the machine regardless of source, use **-MachineWide**.

    .PARAMETER MachineWide
        Run a machine-wide update sweep across every engine this module
        knows about, independent of bundle metadata. This updates EVERY
        installed package the engine knows about on the local machine,
        INCLUDING packages that were NOT installed by this bucket.
        Mutually exclusive with -Name.

        The five engine commands invoked (in order: scoop, winget, choco,
        npmGlobal, dotnetTool) are:
          - winget upgrade --all --include-unknown --silent --accept-package-agreements --accept-source-agreements
          - scoop update *
          - choco upgrade all -y --no-progress
          - npm update -g
          - dotnet tool update -g --all   (with per-tool fallback on older SDKs)

        An engine that is not installed on the machine is skipped silently
        with a Skipped row in the summary. Completers are NOT auto-refreshed
        under -MachineWide; run `Update-PackageCompletion` manually if a
        CLI version bumped.

    .PARAMETER SkipCompletion
        Don't re-register completion blocks after a successful update.

    .PARAMETER SkipBucketRefresh
        Suppress the automatic ``scoop update`` (bucket refresh) that
        Update-Package runs once per invocation when the dispatch plan
        contains a scoop-engine package. Useful when callers know the
        local bucket clones are already current and want to shave the
        few-seconds refresh cost, or when running offline. Has no
        effect under -WhatIf or -MachineWide (which bypass it already).

    .PARAMETER DryRun
        Preview only — plan the update without invoking engines. `-DryRun`
        is the preferred ALIAS for the idiomatic `-WhatIf` preview:
        supplying it sets `$WhatIfPreference = $true` for the whole call so
        it and `-WhatIf` (and `-Confirm`) drive the SAME ShouldProcess
        machinery. Preview is opt-in; the default performs real updates.

    .PARAMETER BucketPath
        Override the auto-detected bucket directory.

    .EXAMPLE
        Update-Package -Name 'ripgrep'
        # Not installed? Asks whether to install it, or installs it when run
        # unattended.

    .EXAMPLE
        Update-Package -Name '*' -WhatIf

    .EXAMPLE
        Update-Package -Name 'ripgrep' -DryRun
        # -DryRun is an alias for -WhatIf: previews without updating.

    .EXAMPLE
        Update-Package -Name 'OSBasePackages'

    .EXAMPLE
        Update-Package -MachineWide -WhatIf
        # Plan a machine-wide update across every engine this module knows
        # about (winget, scoop, chocolatey, npm global, dotnet tools).
        # Mutually exclusive with -Name. Bundle metadata is bypassed --
        # each engine's native bulk-upgrade command runs against every
        # package it knows about on the machine, INCLUDING packages NOT
        # installed by this bucket.
    #>
    [CmdletBinding(DefaultParameterSetName = 'ByName', SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([PackageResult])]
    param(
        [Parameter(ParameterSetName = 'ByName', Mandatory, Position = 0)][string[]]$Name,
        [Parameter(ParameterSetName = 'MachineWide', Mandatory)]
        [switch]$MachineWide,
        [switch]$SkipCompletion,
        [switch]$SkipBucketRefresh,
        # Preferred alias for the standard -WhatIf preview (see .PARAMETER
        # DryRun). Bridged into $WhatIfPreference below so both spellings
        # drive one ShouldProcess mechanism.
        [switch]$DryRun,
        # Show every package in the result table, including unchanged rows
        # (AlreadyLatest / NotInstalled / SelfManaged / NoAutoUpdateSupport /
        # Skipped). By default only changed rows (Updated / Failed) are shown
        # and the rest are summarized in a one-line host message. See #283.
        [switch]$IncludeUnchanged,
        [string]$BucketPath,
        # Hard cap on per-package winget upgrade time (minutes). Default
        # 5 minutes (vast majority of winget upgrades finish in <60s).
        # Pass 0 to disable. Forwarded to Invoke-PackageUpdate and only
        # affects the winget engine. Heavy installers can opt into a
        # longer per-package cap via [Package].UpdateTimeoutMinutes in
        # the bundle. See #269, #271.
        [int]$PackageTimeoutMinutes = 5
    )

    # Update-Package advertises SupportsShouldProcess, so -WhatIf flips
    # $WhatIfPreference in this scope (and is inherited by Invoke-PackageUpdate
    # and the engines, which key off -WhatIf). The preferred `-DryRun` alias
    # bridges into the same flag so both spellings preview identically.
    if ($DryRun) { $WhatIfPreference = $true }
    $isWhatIf = [bool]$WhatIfPreference

    # Machine-wide sweep: bypass bundle resolution entirely and dispatch
    # straight to each engine's native bulk-upgrade command. The hint at
    # the end of the run reminds users to run Update-PackageCompletion
    # manually since we can't tell which CLIs (if any) version-bumped.
    if ($MachineWide) {
        $mwResults = @(Invoke-AllEnginesUpdate -DryRun:$isWhatIf)
        Select-PackageResultSummary -Result $mwResults -IncludeUnchanged:$IncludeUnchanged
        return
    }

    $bundleArgs = @{}
    if ($BucketPath) { $bundleArgs['BucketPath'] = $BucketPath }
    $bundles = Get-BundlePackages @bundleArgs

    $effectiveBucket = $BucketPath
    if (-not $effectiveBucket) {
        $effectiveBucket = Resolve-BucketPath -CallerScriptRoot $PSScriptRoot
    }

    $bundleIndex = @{}
    foreach ($b in $bundles) {
        if ($b.Packages -and $b.Packages.Count -gt 0) {
            $bundleIndex[$b.Bundle] = $b
        }
    }

    $byBundle      = @{}     # BundlePath -> @{ Bundle; BundlePath; Names = [List[string]] }
    $fullBundles   = New-Object System.Collections.Generic.List[object]
    $manifestNames = New-Object System.Collections.Generic.List[string]

    # First pass: '*' shorthand expands to every declarative bundle. Any
    # other names continue through the per-needed resolver below.
    $expanded = New-Object System.Collections.Generic.List[string]
    $starSeen = $false
    foreach ($n in $Name) {
        if ($n -eq '*') { $starSeen = $true; continue }
        $expanded.Add($n)
    }
    if ($starSeen) {
        # Hashtable enumeration order is unspecified, so a bucket-wide
        # `Update-Package *` sweep would log (and dispatch to) bundles
        # in a non-deterministic order. Sort by bundle name so the
        # transcript is stable run-to-run — useful when diffing dry-run
        # outputs across iterations and when downstream tooling parses
        # the summary table.
        foreach ($b in ($bundleIndex.Values | Sort-Object Bundle)) { $fullBundles.Add($b) }
    }

    foreach ($needed in $expanded) {
        # (a) Exact Package.Name match wins over bundle / manifest matches.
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

        # (b) Bundle-name match.
        $bundleMatch = $null
        foreach ($key in $bundleIndex.Keys) {
            if ($key -ieq $needed) { $bundleMatch = $bundleIndex[$key]; break }
        }
        if ($bundleMatch) {
            $fullBundles.Add($bundleMatch)
            continue
        }

        # (c) Bare manifest fallback — no declarative metadata, surface as Skipped.
        # Searched recursively so a config-only manifest in a category
        # subfolder (developer/, os/, ...) resolves the same way scoop and
        # bundle discovery resolve it. See #452.
        if ($effectiveBucket) {
            if (Resolve-BucketManifestPath -Name $needed -BucketPath $effectiveBucket) {
                $manifestNames.Add($needed)
                continue
            }
        }

        throw "Update-Package: no bundle declares a package named '$needed' and no '$needed.json' manifest was found in the bucket."
    }

    # De-duplicate $fullBundles by BundlePath (a '*' sweep plus an
    # explicit bundle name could otherwise double-process a bundle).
    if ($fullBundles.Count -gt 1) {
        $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $dedup = New-Object System.Collections.Generic.List[object]
        foreach ($fb in $fullBundles) {
            if ($seen.Add($fb.BundlePath)) { [void]$dedup.Add($fb) }
        }
        $fullBundles = $dedup
    }

    # Packages named individually, wherever they are dispatched from; the ones
    # that turn out to be missing are offered for installation below (#681).
    $namedPackages = @($byBundle.Values | ForEach-Object { $_.Names } | Select-Object -Unique)

    # Cross-dedup: when a bundle appears in both $fullBundles (full sweep
    # or explicit bundle-name match) AND $byBundle (an individual package
    # within that same bundle was also named), the full-bundle dispatch
    # subsumes the per-name dispatch. Drop the $byBundle entry so we don't
    # update the same package twice in the same Update-Package call.
    if ($fullBundles.Count -gt 0 -and $byBundle.Count -gt 0) {
        $fullPaths = [System.Collections.Generic.HashSet[string]]::new(
            [string[]]@($fullBundles | ForEach-Object { $_.BundlePath }),
            [System.StringComparer]::OrdinalIgnoreCase
        )
        foreach ($key in @($byBundle.Keys)) {
            if ($fullPaths.Contains($key)) { [void]$byBundle.Remove($key) }
        }
    }

    # Auto bucket refresh (#267). When the dispatch plan contains any
    # scoop-engine package, refresh scoop's bucket clones ONCE before the
    # per-app updates. Without this, a stale per-bucket clone under
    # ~/scoop/buckets/<name> serves the previous manifest version, and a
    # per-app `scoop update <app>` can fail (e.g. the 404 in #265 that
    # persisted across user `Update-Package` runs because the local
    # bucket clone hadn't fast-forwarded). Gated:
    #   * Skipped under -DryRun (refresh has no plan/apply distinction;
    #     a dry run shouldn't have engine side effects).
    #   * Skipped under -SkipBucketRefresh (escape hatch).
    #   * Skipped when no scoop packages are in scope.
    # A failed refresh does not abort dispatch -- we surface a warning
    # and continue; per-app updates may still succeed if they happen to
    # already have the latest manifest cached.
    if (-not $isWhatIf -and -not $SkipBucketRefresh) {
        $scoopInScope = $false
        foreach ($entry in $byBundle.Values) {
            $pkgObjects = @(Get-BundlePackageObjects -BundlePath $entry.BundlePath)
            if ($pkgObjects.Count -eq 0) {
                $b = $bundles | Where-Object BundlePath -eq $entry.BundlePath | Select-Object -First 1
                $pkgObjects = @($b.Packages | ForEach-Object { ConvertTo-PackageFromMetadata $_ })
            }
            if ($pkgObjects | Where-Object { $_.Installer -eq 'scoop' -and ($entry.Names -contains $_.Name) } | Select-Object -First 1) {
                $scoopInScope = $true; break
            }
        }
        if (-not $scoopInScope) {
            foreach ($b in $fullBundles) {
                $pkgObjects = @(Get-BundlePackageObjects -BundlePath $b.BundlePath)
                if ($pkgObjects.Count -eq 0) {
                    $pkgObjects = @($b.Packages | ForEach-Object { ConvertTo-PackageFromMetadata $_ })
                }
                if ($pkgObjects | Where-Object Installer -eq 'scoop' | Select-Object -First 1) {
                    $scoopInScope = $true; break
                }
            }
        }
        if ($scoopInScope) {
            Update-BucketForPackageUpdate -NoPrompt:($ConfirmPreference -eq 'None')
        }
    }

    # Track per-bundle errors across both dispatch loops so the sweep
    # cannot be aborted by a caller that runs with $ErrorActionPreference='Stop'
    # (which would otherwise upgrade Invoke-PackageUpdate's non-terminating
    # WriteError into a terminating error at the call site). See issue #272.
    $pkgErrors = [System.Collections.Generic.List[object]]::new()

    # Collect every PackageResult the drivers emit so the summary view can
    # filter to changed rows (and render a single table for a '*' sweep rather
    # than one table per bundle). See #283.
    $results = New-Object System.Collections.Generic.List[object]

    # Dispatch (a): selective per-bundle Name filter.
    foreach ($entry in $byBundle.Values) {
        $pkgObjects = @(Get-BundlePackageObjects -BundlePath $entry.BundlePath)
        if ($pkgObjects.Count -eq 0) {
            $b = $bundles | Where-Object BundlePath -eq $entry.BundlePath | Select-Object -First 1
            $pkgObjects = @($b.Packages | ForEach-Object { ConvertTo-PackageFromMetadata $_ })
        }
        Write-UpdateStatus "Update-Package: dispatching $($entry.Names -join ', ') via $($entry.Bundle)..."
        # -ErrorAction/-ErrorVariable only tame the driver's NON-terminating
        # PackageUpdateFailed records. A terminating error from the driver's own
        # setup or teardown propagates regardless, skips its result emission, and
        # used to abort the whole sweep -- the #451 failure mode, which surfaced
        # on the install side first but is identical here. Keep each bundle's
        # blast radius to that bundle.
        try {
            $results.AddRange([object[]]@(
                Invoke-PackageUpdate -Packages $pkgObjects -Bundle $entry.Bundle `
                    -Name @($entry.Names) -WhatIf:$isWhatIf -SkipCompletion:$SkipCompletion `
                    -PackageTimeoutMinutes $PackageTimeoutMinutes `
                    -ErrorAction Continue -ErrorVariable +pkgErrors))
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            $failure = New-BundleDispatchFailure -Bundle $entry.Bundle -Operation 'Update' -Message $_.Exception.Message
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
        }
    }

    # Dispatch (b): full-bundle update.
    foreach ($b in $fullBundles) {
        $pkgObjects = @(Get-BundlePackageObjects -BundlePath $b.BundlePath)
        if ($pkgObjects.Count -eq 0) {
            $pkgObjects = @($b.Packages | ForEach-Object { ConvertTo-PackageFromMetadata $_ })
        }
        Write-UpdateStatus "Update-Package: dispatching bundle '$($b.Bundle)' (all packages)..."
        try {
            $results.AddRange([object[]]@(
                Invoke-PackageUpdate -Packages $pkgObjects -Bundle $b.Bundle `
                    -WhatIf:$isWhatIf -SkipCompletion:$SkipCompletion `
                    -PackageTimeoutMinutes $PackageTimeoutMinutes `
                    -ErrorAction Continue -ErrorVariable +pkgErrors))
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            $failure = New-BundleDispatchFailure -Bundle $b.Bundle -Operation 'Update' -Message $_.Exception.Message
            $pkgErrors.Add($failure.Error)
            $PSCmdlet.WriteError($failure.Error)
            $results.Add($failure)
        }
    }

    # Dispatch (c): bare manifests — no declarative [Package] metadata,
    # so no engine routing is possible. Surface as a Warning (the
    # documented "Skipped with a reason" outcome) instead of a quiet
    # Write-Host, so it survives -InformationAction SilentlyContinue
    # and shows up in CI logs.
    foreach ($n in $manifestNames) {
        Write-Warning "Update-Package: '$n' is a bare manifest with no declarative [Package] match; skipped because Update-Package requires declarative metadata to drive an engine update. Use 'scoop update $n' directly if needed."
    }

    # Offer to install the named packages that are missing (#681). The install
    # rows replace the matching "not installed" rows.
    $missing = @($results | Where-Object { $_.Status -eq 'NotInstalled' -and $_.Name -in $namedPackages } |
        ForEach-Object { $_.Name } | Select-Object -Unique)
    if ($missing.Count -gt 0) {
        $installRows = @(Install-MissingPackage -Name $missing -Preview:$isWhatIf -NoPrompt:($ConfirmPreference -eq 'None') `
            -SkipCompletion:$SkipCompletion -BucketPath $BucketPath)
        # Install-Package wrote the errors for its own rows; a run it refused
        # is written here. The module runs with Stop, so without an explicit
        # -ErrorAction, report the failure and carry on (#522).
        foreach ($row in @($installRows | Where-Object { $_.Status -eq 'Failed' -and $_.Bundle -eq '(install)' })) {
            if (-not $PSBoundParameters.ContainsKey('ErrorAction')) { $ErrorActionPreference = 'Continue' }
            $PSCmdlet.WriteError($row.Error)
        }
        # A named dependency can have an update row and an unchanged install
        # row; the update row is enough.
        $installRows = @($installRows | Where-Object {
                $_.Status -ne 'AlreadyInstalled' -or $_.Name -notin @($results | Where-Object Status -NE 'NotInstalled' | ForEach-Object Name) })
        $kept = @($results | Where-Object { $_.Status -ne 'NotInstalled' -or $_.Name -notin $installRows.Name })
        $results.Clear()
        $results.AddRange([object[]]($kept + $installRows))
    }

    # Count only our structured PackageUpdateFailed records. A caught
    # terminating error inside an engine/script also leaks (duplicated)
    # into -ErrorVariable -- a PowerShell quirk -- but those carry the
    # original FullyQualifiedErrorId, not 'PackageUpdateFailed'. Filtering
    # keeps the reported failure count equal to the real number of failed
    # packages.
    $failed = @($pkgErrors | Where-Object { $_.FullyQualifiedErrorId -like 'PackageUpdateFailed*' })
    if ($failed.Count -gt 0) {
        Write-Warning "Update-Package: $($failed.Count) package update(s) failed; the sweep continued past each failure. See errors above for details."
    }

    # Emit the collected results through the summary view: changed rows only by
    # default (with a one-line host summary of the rest), or every row under
    # -IncludeUnchanged. See #283.
    Select-PackageResultSummary -Result $results.ToArray() -IncludeUnchanged:$IncludeUnchanged
}
