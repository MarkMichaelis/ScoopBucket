function Update-PackageCompletion {
    <#
    .SYNOPSIS
        Repair / refresh tab-completion sentinel blocks for every
        Package in the bucket whose CliCommand is on PATH but has no
        block in $PROFILE.CurrentUserAllHosts.

    .DESCRIPTION
        Solves the "I have the CLI installed but `<cli> <Tab>` only
        completes file names" recovery scenario: after restoring a dev
        machine, the CLIs are back on PATH but $PROFILE.CurrentUserAllHosts
        was not part of the backup, so no sentinel blocks exist. For
        native-completion CLIs (`gh`, `rg`, …) this used to require
        running the original Install-Package per bundle.

        Update-PackageCompletion walks every declarative bundle via
        Get-BundlePackages, finds Packages whose Completion mode is
        'pscompletions', 'native', or 'auto' (with or without a
        NativeCommandScript), confirms each CliCommand resolves via
        Get-Command, and calls Register-PackageCompletion when no block
        exists in the profile, when the block dot-sources a completion
        file that is missing on this machine (#532 -- the profile roams,
        %ProgramData% does not), or when the block names this machine's
        profile folder by its absolute path, which no other machine sharing
        the profile can load (#656). Other existing sentinel blocks are
        preserved unless -Force is passed.

        It then removes stale copies from $PROFILE.AllUsersAllHosts: blocks
        written there before #397 that the per-user profile now supersedes
        (#540). A machine block with no per-user counterpart is kept. Writing
        $PSHOME\profile.ps1 needs elevation; an unelevated run removes
        nothing and warns once with the count and the path.

        Native-mode repairs use the NativeCommandOutputs hashtable that
        Get-BundlePackages pre-captures in its child runspace — so the
        repair walks need no access to the original `<cli> completion
        powershell` command and no re-install.

        Issue #241 removed the PSCompletions integration: any package
        declared Completion='pscompletions' (none remain in this bucket)
        now resolves to Source='Skipped' with a remediation Reason
        instead of being routed through `psc add`/`psc list`. The
        'pscompletions' Completion value is preserved as a recognized
        package class for schema compatibility, but no longer
        contributes a runtime completion block. The PSCompletions
        bundle itself was deleted in #241, so the previously-documented
        "Install-Package PSCompletions heals already-installed CLIs"
        flow no longer applies.

    .PARAMETER BucketPath
        Override the auto-detected bucket directory (forwarded to
        Get-BundlePackages).

    .PARAMETER Force
        Re-register every eligible CLI even when a sentinel block
        already exists. Without -Force, CLIs that already have a block
        are left alone.

    .PARAMETER ProfilePath
        Test hook: read/write this file instead of
        $PROFILE.CurrentUserAllHosts. Bypasses elevation check.

    .PARAMETER IncludeUnchanged
        Return every row, Preserved and Skipped included. Without it the
        command returns only the rows that changed something (Registered,
        Removed, WhatIf; #285) and, when rows were hidden, prints up to two
        host-only lines instead:
          Already registered: the CLIs on PATH whose block was already in
                    the profile (#660), each named once and sorted. A CLI
                    with a block but not on PATH counts as skipped.
          Hidden:   the count of hidden rows by Action. Rows are per CLI
                    and package, so it can exceed the number of names.
        Neither line is pipeline output, so callers that capture the rows
        are unaffected.

    .OUTPUTS
        PSCustomObject[] — one record per (Cli, Package) candidate,
        with Cli, Package, Bundle, Mode, Action (Registered | Preserved
        | Removed | Skipped | WhatIf), Source (Native | Existing | Skipped |
        WhatIf | Superseded — 'Existing' accompanies Action='Preserved', 'WhatIf'
        accompanies a -WhatIf preview row, 'Superseded' marks a stale
        AllUsersAllHosts copy (#540); PSCompletions was removed in
        #241), and Reason fields. WhatIf preview rows carry an empty
        Reason — the Action column already says 'WhatIf' — and do NOT
        emit the built-in "What if:" host line (the returned summary
        table is the single source of truth).

        The Mode column reports how the completion block is sourced (#289):
          native  — the block is produced live from the tool's own
                    completion engine (dotnet/rg/warp/todoist), declared
                    via the package's NativeCompletionKind='native'.
          curated — a hand-maintained subcommand/flag list shipped by this
                    bucket (the default for native registrations whose
                    NativeCompletionKind is unset).
          pscompletions — legacy class retained for schema compatibility;
                    no packages resolve to it after #241.
        Both native and curated use the same Register-ArgumentCompleter
        -Native wiring; Mode describes the SOURCE, not the mechanism.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject[]])]
    param(
        [string]$BucketPath,
        [switch]$Force,
        [string]$ProfilePath,
        [switch]$IncludeUnchanged
    )

    $bundleArgs = @{}
    if ($BucketPath) { $bundleArgs['BucketPath'] = $BucketPath }
    $bundles = Get-BundlePackages @bundleArgs

    # Resolve the profile we will read for "block already exists?"
    # checks. When -ProfilePath supplied use it as-is; otherwise read
    # the same per-user profile registration writes to (#397). Reading
    # needs no probing — Register-PackageCompletion validates
    # writability when it actually writes.
    $profileTarget = $ProfilePath
    if (-not $profileTarget) { $profileTarget = $PROFILE.CurrentUserAllHosts }
    $existingContent = ''
    if ($profileTarget -and (Test-Path $profileTarget)) {
        $raw = Get-Content -Path $profileTarget -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if ($null -ne $raw) { $existingContent = $raw }
    }

    $results = New-Object System.Collections.Generic.List[object]
    # Only an Intact block is preserved without -Force; each other state is
    # repaired, and its row says why.
    $repairNotes = @{
        SidecarMissing = 'Completion file was missing on this machine; regenerated.'
        NotPortable    = "Block named this machine's profile folder by its full path, so no other machine sharing the profile could load it; rewritten."
    }

    foreach ($b in $bundles) {
        foreach ($p in $b.Packages) {
            if (-not $p.CliCommands -or $p.CliCommands.Count -eq 0) { continue }
            $mode = "$($p.Completion)"
            if ([string]::IsNullOrWhiteSpace($mode)) { $mode = 'auto' }
            if ($mode -notin @('pscompletions','auto','native')) { continue }

            # Decide the effective registration mode per package:
            #   - 'native' or 'auto' + NativeCommandScript -> native (rebuild
            #     the block from NativeCommandOutputs, the text the bundle
            #     loader captured at $Packages-export time).
            #   - 'auto' without a NativeCommandScript     -> pscompletions
            #     (only safe repair path when no native source exists).
            #   - 'pscompletions'                           -> pscompletions.
            $hasNative = [bool]$p.HasNativeCommandScript -or [bool]$p.NativeCommandScript
            $effectiveMode = $mode
            if ($mode -eq 'auto') {
                $effectiveMode = if ($hasNative) { 'native' } else { 'pscompletions' }
            }

            # Reporting label for the Mode column. A native registration is
            # either 'native' (the block is sourced live from the tool's own
            # completion engine -- dotnet/rg/warp/todoist) or 'curated' (a
            # hand-maintained list this bucket ships because the tool has no
            # PowerShell-native completion). The package declares which via
            # NativeCompletionKind; an unset kind under-claims as 'curated'.
            # The registration mechanism is identical for both
            # (Register-ArgumentCompleter -Native), so $effectiveMode -- the
            # value handed to Register-PackageCompletion below -- stays
            # 'native'; only the displayed Mode differs.
            $displayMode = $effectiveMode
            if ($effectiveMode -eq 'native') {
                $displayMode = if ("$($p.NativeCompletionKind)" -eq 'native') { 'native' } else { 'curated' }
            }

            foreach ($cli in $p.CliCommands) {
                if (-not (Get-Command $cli -ErrorAction SilentlyContinue)) {
                    $results.Add([pscustomobject]@{
                        Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                        Mode = $displayMode; Action = 'Skipped'; Source = 'Skipped'
                        Reason = "CLI '$cli' not on PATH."
                    })
                    continue
                }

                # A block that dot-sources a missing sidecar (#532), or that
                # only this machine can load (#656), is not healthy: repair it
                # even without -Force.
                $blockState = Get-PackageCompletionBlockState -Content $existingContent -Cli $cli
                $repairNote = $repairNotes[$blockState]
                if ($blockState -eq 'Intact' -and -not $Force) {
                    $results.Add([pscustomobject]@{
                        Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                        Mode = $displayMode; Action = 'Preserved'; Source = 'Existing'
                        Reason = 'Sentinel block already in profile; pass -Force to refresh.'
                    })
                    continue
                }

                # When the package was loaded via Get-BundlePackages
                # (PSCustomObject path) the live NativeCommandScript
                # was stripped by JSON serialization, but its pre-invoked
                # output is preserved in NativeCommandOutputs[$cli].
                # Synthesize a scriptblock that re-emits that text so
                # Register-PackageCompletion's resolver can wrap it in
                # the standard Get-Command guard. For real in-memory
                # [Package] callers we just forward the live scriptblock.
                $nativeArg = $null
                if ($effectiveMode -eq 'native') {
                    if ($p.NativeCommandScript -is [scriptblock]) {
                        $nativeArg = $p.NativeCommandScript
                    } else {
                        $preCaptured = $null
                        $no = $p.NativeCommandOutputs
                        if ($no) {
                            if ($no -is [hashtable] -and $no.ContainsKey($cli)) {
                                $preCaptured = [string]$no[$cli]
                            } elseif ($no.PSObject -and ($no.PSObject.Properties.Name -contains $cli)) {
                                $preCaptured = [string]$no.$cli
                            }
                        }
                        if ($preCaptured -and $preCaptured.Trim()) {
                            $literal = $preCaptured.Replace("'","''")
                            $nativeArg = [scriptblock]::Create("'$literal'")
                        }
                    }
                    if (-not $nativeArg) {
                        $results.Add([pscustomobject]@{
                            Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                            Mode = $displayMode; Action = 'Skipped'; Source = 'Skipped'
                            Reason = "No pre-captured native completion source for '$cli' (NativeCommandOutputs empty); re-run Install-Package to refresh."
                        })
                        continue
                    }
                }

                $action = "Register $effectiveMode completion block for '$cli'"

                # -WhatIf preview: record the would-be row WITHOUT calling
                # $PSCmdlet.ShouldProcess. ShouldProcess's built-in
                # "What if: Performing the operation ..." line is written
                # straight to the host (it bypasses every output stream, so
                # it can't be redirected) and merely duplicates this row in
                # the summary table -- which is the single source of truth.
                # The Action column already says 'WhatIf', so the Reason is
                # left empty rather than a redundant '(would register)'.
                if ($WhatIfPreference) {
                    $results.Add([pscustomobject]@{
                        Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                        Mode = $displayMode; Action = 'WhatIf'; Source = 'WhatIf'
                        Reason = ''
                    })
                    continue
                }

                # Real run (or -Confirm). ShouldProcess still gates the write
                # and drives the -Confirm prompt; a declined prompt is a
                # Skipped row, not a registration.
                if (-not $PSCmdlet.ShouldProcess($profileTarget, $action)) {
                    $results.Add([pscustomobject]@{
                        Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                        Mode = $displayMode; Action = 'Skipped'; Source = 'Skipped'
                        Reason = 'Declined at the confirmation prompt.'
                    })
                    continue
                }

                $registerArgs = @{
                    Cli   = $cli
                    Mode  = $effectiveMode
                }
                if ($nativeArg) { $registerArgs['NativeCommand'] = $nativeArg }
                if ($ProfilePath) { $registerArgs['ProfilePath'] = $ProfilePath }

                try {
                    $r = Register-PackageCompletion @registerArgs
                    $results.Add([pscustomobject]@{
                        Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                        Mode = $displayMode
                        Action = $(if ($r.Source -eq 'Skipped') { 'Skipped' } else { 'Registered' })
                        Source = $r.Source
                        Reason = $(if ($r.Reason) { $r.Reason } else { $repairNote })
                    })
                } catch {
                    $results.Add([pscustomobject]@{
                        Cli = $cli; Package = $p.Name; Bundle = $b.Bundle
                        Mode = $displayMode; Action = 'Skipped'; Source = 'Skipped'
                        Reason = "Register-PackageCompletion threw: $($_.Exception.Message)"
                    })
                }
            }
        }
    }

    # Procedural CLIs (#397). gh, gk, pwsh, powershell and wsl are registered
    # by a bare Register-CliCompletion call inside their install script rather
    # than by a [Package], so the bundle walk above cannot see them. Re-running
    # the owning script is not an option -- those scripts also install software
    # -- so repair from the recipe carried in CompletionCoverage.psd1.
    $catalogRoot = $BucketPath
    if (-not $catalogRoot) {
        $catalogRoot = Resolve-BucketPath -BucketPath $catalogRoot -CallerScriptRoot $PSScriptRoot
    }
    $proceduralDefs = if ($catalogRoot -and (Test-Path $catalogRoot)) {
        @(Get-ProceduralCompletionDefinition -BucketPath $catalogRoot)
    } else {
        Write-Verbose 'Bucket directory not resolved; procedural completion repair skipped.'
        @()
    }
    # A CLI claimed by a declarative [Package] is handled above and must not
    # be touched again here: the procedural walk runs second, so it would
    # overwrite the richer declarative registration (which can carry
    # pre-captured native output) with the catalog's fallback recipe.
    # Declarative wins.
    $declarativeClis = [System.Collections.Generic.HashSet[string]]::new(
        [string[]]@($results | ForEach-Object { $_.Cli }),
        [StringComparer]::OrdinalIgnoreCase)
    foreach ($def in $proceduralDefs) {
        if ($declarativeClis.Contains($def.Cli)) {
            Write-Verbose "Procedural repair skipped for '$($def.Cli)': already handled by a declarative package."
            continue
        }
        if (-not (Get-Command $def.Cli -ErrorAction SilentlyContinue)) {
            # Only register what is actually installed.
            $results.Add([pscustomobject]@{
                Cli = $def.Cli; Package = $def.Script; Bundle = 'procedural'
                Mode = 'native'; Action = 'Skipped'; Source = 'Skipped'
                Reason = "CLI '$($def.Cli)' not on PATH."
            })
            continue
        }

        $blockState = Get-PackageCompletionBlockState -Content $existingContent -Cli $def.Cli
        $repairNote = $repairNotes[$blockState]
        if ($blockState -eq 'Intact' -and -not $Force) {
            $results.Add([pscustomobject]@{
                Cli = $def.Cli; Package = $def.Script; Bundle = 'procedural'
                Mode = 'native'; Action = 'Preserved'; Source = 'Existing'
                Reason = 'Sentinel block already in profile; pass -Force to refresh.'
            })
            continue
        }

        # Route through Register-PackageCompletion, NOT the legacy
        # Register-CliCompletion the install scripts use. The legacy path
        # writes an EAGER block that registers at profile load; the modern
        # one emits the deferred PowerShell.OnIdle form (#220). Repairing
        # via the legacy path would quietly give these five CLIs different
        # startup behaviour from every other block in the same profile.
        # No -Force: Register-PackageCompletion always overwrites, and the
        # preserve-unless-Force decision was already made above.
        $regArgs = @{
            Cli           = $def.Cli
            NativeCommand = $def.NativeCommand
            Mode          = 'native'
            Confirm       = $false
        }
        if ($ProfilePath) { $regArgs['ProfilePath'] = $ProfilePath }
        try {
            $r = Register-PackageCompletion @regArgs
            $results.Add([pscustomobject]@{
                Cli = $def.Cli; Package = $def.Script; Bundle = 'procedural'
                Mode = 'native'
                Action = $(if ($r.Source -eq 'Skipped') { 'Skipped' } else { 'Registered' })
                Source = $r.Source
                Reason = $(if ($r.Reason) { $r.Reason } else { $repairNote })
            })
        } catch {
            $results.Add([pscustomobject]@{
                Cli = $def.Cli; Package = $def.Script; Bundle = 'procedural'
                Mode = 'native'; Action = 'Skipped'; Source = 'Skipped'
                Reason = "Register-PackageCompletion threw: $($_.Exception.Message)"
            })
        }
    }

    # Blocks written before #397 to $PROFILE.AllUsersAllHosts load first and
    # duplicate the per-user ones (#540). Remove each copy the per-user
    # profile now supersedes. Never touches the real machine profile when
    # -ProfilePath redirects the per-user one to a sandbox.
    $legacyProfile = Resolve-SupersededCompletionProfilePath -OverridePath $ProfilePath
    if ($legacyProfile) {
        $currentUserContent = if ($profileTarget) { Read-PackageCompletionProfileContent -Path $profileTarget } else { '' }
        foreach ($row in @(Remove-SupersededCompletionBlock -CurrentUserContent $currentUserContent -LegacyProfilePath $legacyProfile)) {
            if ($row) { $results.Add($row) }
        }
    }

    $arr = $results.ToArray()

    # Tag every row with a type name so the format view can render a tidy,
    # consistent column set (mirrors the #283 PackageResult table).
    foreach ($row in $arr) {
        if ($row -and -not ($row.PSObject.TypeNames -contains 'MarkMichaelis.ScoopBucket.CompletionResult')) {
            $row.PSObject.TypeNames.Insert(0, 'MarkMichaelis.ScoopBucket.CompletionResult')
        }
    }

    # The returned row objects ARE the output -- a Write-Host tally of the
    # VISIBLE rows would duplicate them (the anti-pattern removed from the
    # package tables in #276). Mirror a one-line tally to the transient verbose
    # stream only.
    $byAction = $arr | Group-Object Action | ForEach-Object { "$($_.Name)=$($_.Count)" }
    if ($byAction) {
        Write-Verbose "Update-PackageCompletion: $($byAction -join ', ')"
    } else {
        Write-Verbose 'Update-PackageCompletion: no eligible CLIs found.'
    }

    if ($IncludeUnchanged) {
        return , $arr
    }

    # Changed-only view (#285): show only rows that represent an action --
    # Registered (we wrote a block) or WhatIf (we would). Preserved (already in
    # the profile) and Skipped (CLI absent / no native source) are the quiet
    # majority; summarize their counts on a host-only line that, unlike the
    # removed #276 tally, never duplicates a visible row.
    $changed = @('Registered', 'Removed', 'WhatIf')
    $shown = New-Object System.Collections.Generic.List[object]
    $suppressed = @{}
    # Rows are per (Cli, Package), so one CLI can be preserved more than once.
    $alreadyRegistered = [System.Collections.Generic.SortedSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($row in $arr) {
        if ($changed -contains $row.Action) {
            [void]$shown.Add($row)
            continue
        }
        if ($row.Action -eq 'Preserved') { [void]$alreadyRegistered.Add("$($row.Cli)") }
        $label = "$($row.Action)".ToLowerInvariant()
        if ($suppressed.ContainsKey($label)) { $suppressed[$label]++ } else { $suppressed[$label] = 1 }
    }

    # The counts say how many CLIs already have completion, not which (#660),
    # so name them. Only the hidden Preserved rows: a CLI registered by this
    # run is a row in the table, and naming it again would duplicate it (#276).
    if ($alreadyRegistered.Count -gt 0) {
        Write-Host ("Already registered: {0}" -f (@($alreadyRegistered) -join ', ')) -ForegroundColor DarkGray
    }

    if ($suppressed.Count -gt 0) {
        $parts = $suppressed.GetEnumerator() |
            Sort-Object @{ Expression = 'Value'; Descending = $true }, @{ Expression = 'Key'; Descending = $false } |
            ForEach-Object { "$($_.Value) $($_.Key)" }
        Write-Host ("Hidden: {0}   (-IncludeUnchanged to show all)" -f ($parts -join ', ')) -ForegroundColor DarkGray
        Write-Host ''
    }

    return , $shown.ToArray()
}
