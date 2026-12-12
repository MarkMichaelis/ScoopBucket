# Module-internal CLI tab-completion registration.
#
# Mirrors the well-tested bucket/Utils.ps1 implementation but lives
# inside the module so a migrated bundle can simply
# `Import-Module MarkMichaelis.ScoopBucket` and let Invoke-PackageInstall route
# completion through Register-PackageCompletion below.
#
# Strategy:
#   - Sentinel-delimited block per CLI in $PROFILE.CurrentUserAllHosts
#     (per-user, so every PowerShell install loads it -- see #397).
#   - Native scriptblock is the only completion source. Issue #241
#     removed the PSCompletions fallback once every bucket entry
#     adopted a NativeCommandScript. If the native script produces
#     no output (or there is no native script at all), the CLI
#     resolves to Source='Skipped' with a Reason -- it is no longer
#     routed through `psc add`/`psc list`.
#   - Idempotent: existing blocks preserved unless -Force.
#   - No elevation required (per-user profile); honours
#     SupportsShouldProcess.

$script:CompletionSentinelVersion = 'v4'

# Characters PowerShell accepts as a single quote: ASCII plus the curly
# variants. Inside a single-quoted string any of them must be doubled.
$script:CompletionQuoteChar = "['`u{2018}`u{2019}`u{201A}`u{201B}]"

# Sidecars hold cached native completer payloads (v3+, #216). Each
# registered CLI gets <Dir>\<cli>.ps1 holding the raw payload -- `.ps1`
# lets the payload's leading `using namespace ...` parse legally, which it
# cannot when inlined inside an OnIdle Action scriptblock.
#
# There are two standard places for one (#656), listed in the order a
# profile block looks in them:
#   1. Beside the profile, `<dir of $PROFILE.CurrentUserAllHosts>\completions`.
#      Always user-writable; the fallback when ProgramData is not (#397, #402).
#      It roams with the profile.
#   2. `$env:ProgramData\ScoopBucket\completions`. Shared by the machine's
#      users; the default write target. It does not roam.
# Base is PowerShell that a profile block evaluates when it runs; Resolve
# yields the same base for this session.
$script:CompletionSidecarLocations = @(
    [pscustomobject]@{
        Base    = '(Split-Path -Parent $PROFILE.CurrentUserAllHosts)'
        Child   = 'completions'
        Resolve = { if ($PROFILE.CurrentUserAllHosts) { Split-Path -Parent $PROFILE.CurrentUserAllHosts } }
    }
    [pscustomobject]@{
        Base    = '$env:ProgramData'
        Child   = 'ScoopBucket\completions'
        Resolve = { $env:ProgramData }
    }
)

function Get-CompletionSidecarLocation {
    <#
    .SYNOPSIS
        The standard sidecar locations, in lookup order, each with the
        directory it resolves to in this session (Directory is $null when
        the base is unset here).
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param()
    foreach ($location in $script:CompletionSidecarLocations) {
        $base = & $location.Resolve
        [pscustomobject]@{
            Base      = $location.Base
            Child     = $location.Child
            Directory = if ($base) { Join-Path $base $location.Child } else { $null }
        }
    }
}

function Get-SharedCompletionSidecarDirectory {
    <#
    .SYNOPSIS
        The default sidecar directory: `$env:ProgramData\ScoopBucket\completions`,
        or the temp folder on a host with no ProgramData. Read live, so a
        test that points $env:ProgramData at a sandbox is honoured.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()
    $shared = @(Get-CompletionSidecarLocation)[-1].Directory
    if ($shared) { return $shared }
    return Join-Path ([System.IO.Path]::GetTempPath()) 'ScoopBucket\completions'
}

function Test-CompletionSamePath {
    # Directory equality as Windows sees it: full path, case-insensitive,
    # trailing separators ignored.
    [OutputType([bool])]
    [CmdletBinding()]
    param([string]$Left, [string]$Right)
    if (-not $Left -or -not $Right) { return $false }
    $norm = { param($p) [System.IO.Path]::GetFullPath($p).TrimEnd('\', '/') }
    return [string]::Equals((& $norm $Left), (& $norm $Right), [StringComparison]::OrdinalIgnoreCase)
}

function Get-PackageCompletionSidecarDirectory {
    <#
    .SYNOPSIS
        Resolve the directory that holds cached native completer payloads
        (one `<cli>.ps1` per registered CLI). v3+ (#216).
    .DESCRIPTION
        Resolution order:
          1. -OverrideDirectory wins (test hook).
          2. When -ProfilePath is supplied AND sits in a different directory
             than the real $PROFILE.CurrentUserAllHosts, use
             `<dir-of-ProfilePath>\completions`. This keeps Pester sandboxes
             self-contained without an additional explicit hook.
          3. Otherwise return Get-SharedCompletionSidecarDirectory
             ($env:ProgramData\ScoopBucket\completions).
        Creates the directory on demand. ProgramData needs admin to create,
        so when that fails (unelevated run) fall back to a directory beside
        the profile, which is always user-writable (#397).
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [string]$ProfilePath,
        [string]$OverrideDirectory
    )

    $dir = $OverrideDirectory
    $profileDir = if ($ProfilePath) { Split-Path -Parent $ProfilePath } else { $null }
    if (-not $dir) {
        $defaultDir = if ($PROFILE.CurrentUserAllHosts) {
            Split-Path -Parent $PROFILE.CurrentUserAllHosts
        } else { $null }
        if ($profileDir -and $defaultDir -and $profileDir -ne $defaultDir) {
            $dir = Join-Path $profileDir 'completions'
        } else {
            $dir = Get-SharedCompletionSidecarDirectory
        }
    }
    if (-not (Test-Path $dir)) {
        try {
            New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
        } catch {
            if (-not $profileDir) { throw }
            # ProgramData needs admin; fall back beside the profile (#397).
            $dir = Join-Path $profileDir 'completions'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
    }
    return $dir
}

function Write-PackageCompletionSidecar {
    <#
    .SYNOPSIS
        Atomically write the raw native completer payload for $Cli to
        `<Directory>\<Cli>.ps1` as UTF-8 (no BOM).
    .DESCRIPTION
        Falls back to -FallbackDirectory when the primary write fails, and
        returns the path actually used so the caller embeds the right path
        in the generated profile block.

        The fallback exists because permission failures here are per-FILE,
        not per-directory (#402). On a machine where completions were first
        registered elevated, ProgramData looks like this:

            ...\completions          BUILTIN\Users = Write
            ...\completions\adb.ps1  BUILTIN\Users = ReadAndExecute
                                     owner         = BUILTIN\Administrators

        An unelevated user may create NEW sidecars there but cannot replace
        existing ones, because Move-Item -Force needs delete rights on the
        target. Probing the directory does not detect this: a probe creates
        and deletes a file it owns, so it succeeds while the real overwrite
        of an Administrators-owned file still fails. Hence the fallback must
        live at the actual write.
    .PARAMETER FallbackDirectory
        Written to when the primary directory rejects the write. Omitted for
        callers that have nowhere else to go, in which case the failure
        propagates.

        When the primary write succeeds and a copy already sits in the
        fallback directory, that copy is rewritten too (#656). Profile blocks
        look beside the profile first, and that folder roams, so a copy left
        there by another machine would otherwise shadow the payload just
        written. A failure to refresh it is a warning, not an error.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Payload,
        [Parameter(Mandatory)][string]$Directory,
        [string]$FallbackDirectory
    )

    $write = {
        param($dir)
        $target = Join-Path $dir ($Cli + '.ps1')
        $tmp = "$target.tmp"
        [System.IO.File]::WriteAllText($tmp, $Payload, [System.Text.UTF8Encoding]::new($false))
        # -Force still needs delete rights on an existing target.
        Move-Item -Path $tmp -Destination $target -Force -ErrorAction Stop
        return $target
    }

    $written = $null
    try {
        $written = & $write $Directory
    } catch {
        if (-not $FallbackDirectory -or (Test-CompletionSamePath $FallbackDirectory $Directory)) { throw }

        # Leave no half-written .tmp behind in the directory we are abandoning.
        $orphan = Join-Path $Directory ($Cli + '.ps1.tmp')
        if (Test-Path -LiteralPath $orphan) { Remove-Item -LiteralPath $orphan -Force -ErrorAction SilentlyContinue }

        if (-not (Test-Path $FallbackDirectory)) {
            New-Item -ItemType Directory -Path $FallbackDirectory -Force | Out-Null
        }
        # Warn rather than stay silent: a partially relocated sidecar set is
        # something the user should be able to see.
        Write-Warning "Could not write completion payload for '$Cli' to '$Directory' ($($_.Exception.Message)). Falling back to '$FallbackDirectory'. Re-run elevated to keep payloads in the shared location."
        return & $write $FallbackDirectory
    }

    if ($FallbackDirectory -and -not (Test-CompletionSamePath $FallbackDirectory $Directory) -and
        (Test-Path -LiteralPath (Join-Path $FallbackDirectory ($Cli + '.ps1')))) {
        try {
            & $write $FallbackDirectory | Out-Null
        } catch {
            Write-Warning "Wrote the completion payload for '$Cli' to '$Directory', but could not refresh the older copy in '$FallbackDirectory', which is loaded first ($($_.Exception.Message))."
        }
    }
    return $written
}

function Remove-PackageCompletionSidecar {
    <#
    .SYNOPSIS
        Delete `<Directory>\<Cli>.ps1` if it exists. Inverse of
        Write-PackageCompletionSidecar. Silent no-op when absent.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [Parameter(Mandatory)][string]$Directory
    )
    $target = Join-Path $Directory ($Cli + '.ps1')
    if (Test-Path $target) {
        Remove-Item -LiteralPath $target -Force -ErrorAction Stop
        return $true
    }
    return $false
}

function Format-CompletionSidecarLoader {
    <#
    .SYNOPSIS
        Emit the profile code that loads one CLI's sidecar payload.
    .DESCRIPTION
        Shared by Register-PackageCompletion (deferred blocks) and the legacy
        Register-CliCompletion (eager blocks) so the loader exists once.

        The profile roams (OneDrive) but the sidecar does not
        (%ProgramData%), so a block written on one machine can arrive on
        another where the CLI is installed but the sidecar was never
        generated (#532). The loader therefore checks the file exists, and
        turns a missing file or a load error into a warning that names the
        repair command. When the CLI itself is absent the block stays a
        silent no-op, as before.

        A sidecar in one of the standard locations (Get-CompletionSidecarLocation)
        is never named by its absolute path (#656). The profile commonly sits
        in OneDrive, which lives at a different absolute path on each machine,
        so a literal path beside the profile worked only on the machine that
        wrote it. Instead the block works each location out when it runs and
        loads the first that exists. The text is therefore identical whichever
        location the payload landed in and whichever machine wrote it.
        Re-registering on another machine leaves the roaming profile
        unchanged. A sidecar anywhere else (a test sandbox, an override) keeps
        its literal path.

        Paths are emitted as single-quoted literals, so an apostrophe or `$`
        in a path stays inert. PowerShell treats the curly apostrophes as
        quote characters too, so they are doubled as well. The block sets no
        variables: it runs in the caller's scope (dot-sourced in the OnIdle
        drain, or at profile top level for legacy eager blocks).
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [Parameter(Mandatory)][string]$SidecarPath
    )
    $literal = { param($s) "'" + ($s -replace "($script:CompletionQuoteChar)", '$1$1') + "'" }
    $leaf = Split-Path -Leaf $SidecarPath
    $locations = @(Get-CompletionSidecarLocation)
    $standard = $locations | Where-Object { Test-CompletionSamePath $_.Directory (Split-Path -Parent $SidecarPath) }
    $candidates = @(if ($standard) {
        $locations | ForEach-Object { "(Join-Path $($_.Base) $(& $literal "$($_.Child)\$leaf"))" }
    } else {
        & $literal $SidecarPath
    })

    $failed = & $literal "ScoopBucket: tab completion for '$Cli' failed to load from '"
    $colon  = & $literal "': "
    $repair = & $literal ' Run Update-PackageCompletion -Force to regenerate it.'
    $missing = if ($candidates.Count -eq 1) {
        "$(& $literal "ScoopBucket: tab completion for '$Cli' is not loaded because '") + $($candidates[0]) + $(& $literal "' is missing on this machine. Run Update-PackageCompletion to regenerate it.")"
    } else {
        "$(& $literal "ScoopBucket: tab completion for '$Cli' is not loaded because neither '") + " +
            ($candidates -join " + $(& $literal "' nor '") + ") +
            " + $(& $literal "' exists on this machine. Run Update-PackageCompletion to regenerate it.")"
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("if (Get-Command $Cli -ErrorAction SilentlyContinue) {")
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        $c = $candidates[$i]
        $lines.Add($(if ($i -eq 0) { "    if (Test-Path -LiteralPath $c) {" } else { "    } elseif (Test-Path -LiteralPath $c) {" }))
        $lines.Add("        try { . $c }")
        $lines.Add("        catch { Write-Warning ($failed + $c + $colon + `$_.Exception.Message + $repair) }")
    }
    $lines.Add('    } else {')
    $lines.Add("        Write-Warning ($missing)")
    $lines.Add('    }')
    $lines.Add('}')
    return $lines -join "`r`n"
}

function Get-PackageCompletionBlockState {
    <#
    .SYNOPSIS
        Classify the profile block for $Cli: 'Absent', 'Intact',
        'SidecarMissing' (the block cannot find the file it dot-sources), or
        'NotPortable' (it names this machine's profile folder by its absolute
        path, so it loads here and nowhere else the profile roams, #656).
    .DESCRIPTION
        Lets Update-PackageCompletion's gap-fill repair a block that exists
        but cannot load, which is what the loader's warning tells the user to
        run (#532), and rewrite one that only this machine can load (#656).
        A block that references no sidecar (older inline payloads) counts as
        Intact.

        A block written by Format-CompletionSidecarLoader for a standard
        location lists several places and loads the first that exists; each
        is resolved here against this session exactly as the block resolves
        it when it runs. The block is SidecarMissing only when none exists.

        Presence keys on the BEGIN sentinel alone, as it did before: a block
        whose END was lost (a sync conflict, a hand edit) still counts as
        present and runs to the next block's BEGIN. Every block for the CLI
        is checked, so a duplicate pointing at a missing file is caught; a
        missing file outranks a non-portable path.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Cli
    )
    $e = [regex]::Escape($Cli)
    $blocks = [regex]::Matches($Content,
        "(?ms)^\# ScoopBucket:CliCompletion:$e`:BEGIN \w+.*?(?=^\# ScoopBucket:CliCompletion:$e`:END|^\# ScoopBucket:CliCompletion:[^:\r\n]+:BEGIN |\z)")
    if ($blocks.Count -eq 0) { return 'Absent' }

    $locations = @(Get-CompletionSidecarLocation)
    $besideProfile = $locations[0].Directory
    # The dot-source operator sits at the start of a line or right after `{`;
    # anchoring on that keeps the warning text's quoted path from matching.
    # Delimiters are always ASCII quotes; doubled quote characters inside are
    # escapes (see Format-CompletionSidecarLoader).
    $quoted = "'((?:[^']|'')+)'"
    $unquote = { param($s) $s -replace "($script:CompletionQuoteChar)\1", '$1' }
    $notPortable = $false
    foreach ($block in $blocks) {
        $paths = [System.Collections.Generic.List[string]]::new()
        foreach ($m in [regex]::Matches($block.Value, "(?m)(?:^|\{)\s*\.\s+$quoted")) {
            $path = & $unquote $m.Groups[1].Value
            $paths.Add($path)
            if (Test-CompletionSamePath (Split-Path -Parent $path) $besideProfile) { $notPortable = $true }
        }
        foreach ($location in $locations) {
            $pattern = "(?m)(?:^|\{)\s*\.\s+\(Join-Path $([regex]::Escape($location.Base)) '$([regex]::Escape($location.Child))\\((?:[^']|'')+)'\)"
            foreach ($m in [regex]::Matches($block.Value, $pattern)) {
                # A base unset in this session resolves to nothing, as it
                # would when the block runs.
                if ($location.Directory) { $paths.Add((Join-Path $location.Directory (& $unquote $m.Groups[1].Value))) }
                else { $paths.Add('') }
            }
        }
        if ($paths.Count -gt 0 -and -not ($paths | Where-Object { $_ -and (Test-Path -LiteralPath $_) })) {
            return 'SidecarMissing'
        }
    }
    if ($notPortable) { return 'NotPortable' }
    return 'Intact'
}

function Format-DeferredCompletionBlock {
    <#
    .SYNOPSIS
        Wrap a completer-registration scriptblock string in a queue-add
        statement that defers all per-CLI registration to a single
        shared PowerShell.OnIdle handler (#220).
    .DESCRIPTION
        v3 (#216) wrapped each CLI's registration in its own
        Register-EngineEvent. Empirically, PowerShell.OnIdle fires only
        one engine-event Action per pump tick, so with 30+ subscribers
        the LAST CLIs didn't register until ~10-13 seconds after the
        prompt drew -- long enough for users to hit Tab and see no
        completions.
        v4 collapses this to a per-block enqueue plus a one-time
        bootstrap. The first block evaluated initializes
        `$Global:__ScoopBucketCompletionQueue` and registers a SINGLE
        OnIdle subscriber that drains the whole queue on the first
        idle. All subsequent blocks just call .Add(). Result: a single
        OnIdle tick (typically within ~50ms of the prompt) registers
        every queued CLI.
        Profile-block only -- in-runspace activation via
        Import-PackageCompletion stays synchronous because the user
        there explicitly asked to register NOW (#212).
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$InnerCode)
    # The bootstrap-and-enqueue pattern is identical in every block;
    # the bootstrap clause is idempotent so removing any single block
    # never breaks the others. `| Out-Null` keeps the returned
    # PSEventJob off the success stream so dot-sourcing the profile
    # stays silent. The drain warns rather than discarding an error
    # (#532): a warning raised inside an engine-event Action reaches the
    # console, and a silent catch is what hid broken completions.
    return @"
if (-not `$Global:__ScoopBucketCompletionQueue) {
    `$Global:__ScoopBucketCompletionQueue = [System.Collections.Generic.List[scriptblock]]::new()
}
`$Global:__ScoopBucketCompletionQueue.Add({
$InnerCode
}) | Out-Null
if (-not `$Global:__ScoopBucketCompletionBootstrap) {
    `$Global:__ScoopBucketCompletionBootstrap = `$true
    `$null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action {
        `$q = `$Global:__ScoopBucketCompletionQueue
        if (`$q) {
            foreach (`$sb in `$q) { try { . `$sb } catch { Write-Warning "ScoopBucket: a tab-completion registration failed: `$(`$_.Exception.Message)" } }
            `$q.Clear()
        }
    } | Out-Null
}
"@
}

function Resolve-CompletionProfileTarget {
    <#
    .SYNOPSIS
        Resolve the profile file that completion blocks are written into.
    .DESCRIPTION
        Targets $PROFILE.CurrentUserAllHosts.

        Deliberately NOT AllUsersAllHosts (#397). That path is
        `$PSHOME\profile.ps1` -- scoped to a single PowerShell *installation*,
        not to the machine. A box carrying both the Store/MSIX and the MSI
        build of PowerShell 7 has two of them, so whichever install happens to
        run the installer is the only host that ends up with completions; the
        other launches with none. Worse, the Store build's copy lives under
        %ProgramFiles%\WindowsApps, which Windows refuses to write even for
        administrators -- so elevation cannot rescue that case, and an
        AllUsers strategy can never serve a Store-installed PowerShell.

        CurrentUserAllHosts (Documents\PowerShell\profile.ps1) is loaded by
        every PowerShell 7 host for this user regardless of which install
        launched it, requires no elevation, and is already where this module
        writes its MCP PAT sentinel block.

        Note when running elevated: this resolves against the *elevated*
        account. UAC elevation of the same user keeps the same profile, but
        "run as" a separate admin account would write to that account's
        profile instead. The resolved path is surfaced on the result object
        so a mismatch is visible.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()

    $target = $PROFILE.CurrentUserAllHosts
    if ([string]::IsNullOrWhiteSpace($target)) {
        Write-Verbose 'Host has no CurrentUserAllHosts profile path; completion registration skipped.'
        return $null
    }
    $dir = Split-Path -Parent $target
    if (-not (Test-Path $dir)) {
        try { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        catch { throw "Cannot create profile directory '$dir': $($_.Exception.Message)" }
    }
    try {
        $fs = [System.IO.File]::Open($target, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::ReadWrite)
        $fs.Dispose()
    } catch {
        throw "Completion profile '$target' is not writable: $($_.Exception.Message)."
    }
    return $target
}

function Get-PackageCompletionProfilePath {
    [OutputType([string])]
    [CmdletBinding()]
    param([string]$OverridePath)

    if ($OverridePath) { return $OverridePath }
    return Resolve-CompletionProfileTarget
}

function Resolve-PackageCompletionSource {
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [scriptblock]$NativeCommand,
        [switch]$PreferPSCompletions
    )

    # Issue #241: PSCompletions integration was removed once every
    # production bucket entry adopted Completion='auto' with a
    # NativeCommandScript or Completion='native'. The 'pscompletions'
    # value is preserved as a recognized package class (so the
    # [Package] schema does not break) but resolution always reports
    # Source='Skipped' with a clear remediation reason. To revive it,
    # restore the helper from git history (last present at the parent
    # commit of the change that closed Issue #241).

    if ($NativeCommand -and -not $PreferPSCompletions) {
        $native = $null
        $nativeError = $null
        $nativeStderr = $null
        # Pass $Cli so multi-CLI packages (e.g. Sysinternals Suite) can emit
        # a per-CLI Register-ArgumentCompleter from a single shared
        # NativeCommandScript. Existing paramless scriptblocks (gh, rg, bw,
        # gcloud) simply ignore the extra argument.
        # Capture both terminating exceptions ($nativeError) and
        # non-terminating error records ($nativeStderr) so a script
        # that fails by writing to the error stream without throwing
        # still surfaces a meaningful Reason instead of silently
        # collapsing to "produced no output".
        try {
            $native = & $NativeCommand $Cli 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) {
                    if (-not $nativeStderr) { $nativeStderr = New-Object System.Collections.Generic.List[string] }
                    $nativeStderr.Add($_.ToString())
                } else { $_ }
            } | Out-String
        } catch { $nativeError = $_.Exception.Message }
        if ($native -and $native.Trim()) {
            $guarded = "if (Get-Command $Cli -ErrorAction SilentlyContinue) {`r`n$native}"
            # NativePayload is the RAW completer text (may start with
            # `using namespace ...`); callers that persist to a sidecar
            # .ps1 use it verbatim. `Code` is the legacy in-runspace form
            # wrapped in a Get-Command guard, still used by
            # Import-PackageCompletion's synchronous execution path.
            return @{ Source = 'Native'; Code = $guarded; PSCompletionsName = $null; NativePayload = $native }
        }
        # Native path was attempted but produced no usable completer.
        # Surface the actual failure mode (empty output / stderr text /
        # thrown exception) instead of blaming PSCompletions removal --
        # now that the PSCompletions fallback is gone, this IS the
        # failure.
        $reason = if ($nativeError) {
            "NativeCommandScript for '$Cli' threw: $nativeError. No PSCompletions fallback (#241); fix the script or set Completion='none'."
        } elseif ($nativeStderr -and $nativeStderr.Count -gt 0) {
            $errSummary = ($nativeStderr -join '; ')
            if ($errSummary.Length -gt 240) { $errSummary = $errSummary.Substring(0, 240) + '...' }
            "NativeCommandScript for '$Cli' produced no stdout; stderr: $errSummary. No PSCompletions fallback (#241); fix the script or set Completion='none'."
        } else {
            "NativeCommandScript for '$Cli' produced no output. No PSCompletions fallback (#241); fix the script or set Completion='none'."
        }
        return @{
            Source = 'Skipped'
            Code = $null
            PSCompletionsName = $null
            Reason = $reason
        }
    }

    return @{
        Source = 'Skipped'
        Code = $null
        PSCompletionsName = $null
        Reason = if ($PreferPSCompletions) {
            "PSCompletions integration removed (#241); '$Cli' was declared Completion='pscompletions' but the resolver no longer has a PSCompletions branch. Migrate to Completion='auto' with a NativeCommandScript."
        } else {
            "No NativeCommandScript supplied for '$Cli' and PSCompletions fallback was removed (#241). Migrate to Completion='auto' with a NativeCommandScript or set Completion='none'."
        }
    }
}

function Read-PackageCompletionProfileContent {
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path $Path) {
        # Get-Content -Raw returns $null for an empty file; coalesce so
        # callers can pass the result straight to [regex]::IsMatch
        # without "Value cannot be null" exceptions.
        $raw = Get-Content -Path $Path -Raw -Encoding UTF8
        if ($null -eq $raw) { return '' }
        return $raw
    }
    return ''
}

function Get-CompletionBlockPattern {
    <#
    .SYNOPSIS
        Regex for one complete completion block for $Cli: its BEGIN line
        through its own END line.
    .DESCRIPTION
        The body may not contain any block's BEGIN line. A lazy BEGIN..END
        match alone let a block whose END was lost run on to a later END for
        the same CLI, so replacing or removing it deleted everything in
        between, the user's own code included (#540). With this rule a
        truncated block simply does not match.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Cli)
    $e = [regex]::Escape($Cli)
    "(?ms)^\# ScoopBucket:CliCompletion:$e`:BEGIN \w+(?:(?!^\# ScoopBucket:CliCompletion:[^:\r\n]+:BEGIN ).)*?^\# ScoopBucket:CliCompletion:$e`:END\r?\n?"
}

function Remove-PackageCompletionProfileBlock {
    <#
    .SYNOPSIS
        Strip the sentinel-delimited completion block for $Cli from $Content.
        Pure string transform — shares the regex shape with
        Set-PackageCompletionProfileBlock so the block format lives in
        exactly one place.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Cli
    )
    $pattern = Get-CompletionBlockPattern -Cli $Cli
    $match = [regex]::Match($Content, $pattern)
    if (-not $match.Success) {
        return [pscustomobject]@{ Changed = $false; Content = $Content }
    }
    $before = $Content.Substring(0, $match.Index)
    $after  = $Content.Substring($match.Index + $match.Length)
    # Collapse the extra blank line we add when writing blocks (see
    # Set-PackageCompletionProfileBlock: appends `r`n`r`n before block).
    $combined = ($before.TrimEnd("`r","`n") + "`r`n" + $after.TrimStart("`r","`n"))
    if (-not $before -and -not $after.Trim()) { $combined = '' }
    return [pscustomobject]@{ Changed = $true; Content = $combined }
}

function Remove-PackageCompletionBlock {
    <#
    .SYNOPSIS
        Remove the sentinel-delimited completion block for $Cli from
        $PROFILE.AllUsersAllHosts (or -ProfilePath override). Inverse of
        Register-PackageCompletion.
    .DESCRIPTION
        Used by Uninstall-Package so removing a package also cleans up
        the completer it registered. Requires elevation to write to
        AllUsersAllHosts (mirrors Register-PackageCompletion). Honors
        SupportsShouldProcess. Returns a PSCustomObject describing the
        outcome (Action = 'Removed' | 'NotPresent' | 'Skipped' | 'WhatIf').
    .PARAMETER Cli
        Bare command name whose block to strip.
    .PARAMETER ProfilePath
        Test hook: read/write this file instead of AllUsersAllHosts.
        Bypasses the elevation check.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [string]$ProfilePath,
        # Test hook: read/delete sidecars from here instead of
        # $env:ProgramData\ScoopBucket\completions. v3+ (#216).
        [string]$SidecarDirectory
    )

    $target = Get-PackageCompletionProfilePath -OverridePath $ProfilePath
    if (-not $target) {
        return [pscustomobject]@{
            Cli = $Cli; Action = 'Skipped'; ProfilePath = $null
            Reason = 'No CurrentUserAllHosts profile path available on this host.'
        }
    }
    if (-not (Test-Path $target)) {
        return [pscustomobject]@{
            Cli = $Cli; Action = 'NotPresent'; ProfilePath = $target
            Reason = 'Profile file does not exist.'
        }
    }

    $content  = Read-PackageCompletionProfileContent -Path $target
    $stripped = Remove-PackageCompletionProfileBlock -Content $content -Cli $Cli
    if (-not $stripped.Changed) {
        return [pscustomobject]@{
            Cli = $Cli; Action = 'NotPresent'; ProfilePath = $target
            Reason = "No completion block for '$Cli' in profile."
        }
    }

    if (-not $PSCmdlet.ShouldProcess($target, "Remove completion block for '$Cli'")) {
        return [pscustomobject]@{
            Cli = $Cli; Action = 'WhatIf'; ProfilePath = $target
            Reason = '-WhatIf or -Confirm declined.'
        }
    }

    $tmp = "$target.tmp"
    [System.IO.File]::WriteAllText($tmp, $stripped.Content, [System.Text.UTF8Encoding]::new($false))
    Move-Item -Path $tmp -Destination $target -Force

    # v3 (#216): also delete the matching sidecar `<cli>.ps1` so we
    # don't leave orphaned cached payloads behind when a CLI is
    # uninstalled. Silent no-op if no sidecar exists (e.g. PSCompletions
    # source, or never registered under v3).
    #
    # The copy beside the profile (the #397/#402 fallback) is the one a block
    # loads first (#656); with the block gone nothing loads it, and left
    # behind it would shadow a later registration's fresh payload. It is
    # always the user's to delete, so it goes first and on its own: a
    # ProgramData copy an unelevated user may not delete must not stop it.
    $besideProfile = Join-Path (Split-Path -Parent $target) 'completions'
    $removeSidecar = {
        param($dir)
        try { Remove-PackageCompletionSidecar -Cli $Cli -Directory $dir | Out-Null }
        catch { Write-Warning "Remove-PackageCompletionBlock: failed to remove sidecar for '$Cli' from '$dir': $($_.Exception.Message)" }
    }
    & $removeSidecar $besideProfile
    try {
        $sidecarDir = Get-PackageCompletionSidecarDirectory -ProfilePath $target -OverrideDirectory $SidecarDirectory
        if (-not (Test-CompletionSamePath $sidecarDir $besideProfile)) { & $removeSidecar $sidecarDir }
    } catch {
        Write-Warning "Remove-PackageCompletionBlock: failed to remove sidecar for '$Cli': $($_.Exception.Message)"
    }

    return [pscustomobject]@{
        Cli = $Cli; Action = 'Removed'; ProfilePath = $target; Reason = $null
    }
}

function Set-PackageCompletionProfileBlock {
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Content,
        [Parameter(Mandatory)][string]$Cli,
        [Parameter(Mandatory)][string]$Block
    )
    $ver = $script:CompletionSentinelVersion
    $begin = "# ScoopBucket:CliCompletion:$Cli`:BEGIN $ver"
    $end   = "# ScoopBucket:CliCompletion:$Cli`:END"
    $pattern = Get-CompletionBlockPattern -Cli $Cli
    $newBlock = "$begin`r`n$Block`r`n$end`r`n"
    $match = [regex]::Match($Content, $pattern)
    if ($match.Success) {
        $before = $Content.Substring(0, $match.Index)
        $after  = $Content.Substring($match.Index + $match.Length)
        return $before + $newBlock + $after
    }
    $trimmed = $Content.TrimEnd("`r","`n")
    if ($trimmed) { return "$trimmed`r`n`r`n$newBlock" }
    return $newBlock
}

function Register-PackageCompletion {
    <#
    .SYNOPSIS
        Register PowerShell tab-completion for a single CLI by embedding a
        sentinel-delimited block in the AllUsersAllHosts profile.
    .DESCRIPTION
        Module-internal helper called from Invoke-PackageInstall. Mirrors
        Register-CliCompletion in bucket/Utils.ps1 but reads/writes its
        own sentinel blocks (same sentinel format and v1 schema, so the
        two are interoperable — both produce identical block layout
        with `# ScoopBucket:CliCompletion:<cli>:BEGIN v1`).
    .PARAMETER Cli
        Bare command name (e.g. 'gh').
    .PARAMETER NativeCommand
        Scriptblock that emits the CLI's PowerShell completion source on
        stdout. When omitted (or empty output), the CLI resolves to
        Source='Skipped' with a Reason (post-#241 the resolver no
        longer falls back to a PSCompletions catalog probe).
    .PARAMETER Mode
        'native'        — only the native scriptblock.
        'pscompletions' — preserved as a recognized value for schema
                          compatibility (Package.Completion ValidateSet);
                          post-#241 always resolves to 'Skipped' with a
                          remediation Reason, because the PSCompletions
                          branch was removed.
        'auto'          — native scriptblock if available, otherwise
                          'Skipped' (pre-#241 this used to fall back
                          to PSCompletions).
        Defaults to 'auto'.
    .PARAMETER ProfilePath
        Test hook: write to this file instead of AllUsersAllHosts.
        Bypasses the elevation check.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [scriptblock]$NativeCommand,
        [ValidateSet('native','pscompletions','auto')][string]$Mode = 'auto',
        [string]$ProfilePath,
        # Pre-captured native completer text (the body of a
        # `Register-ArgumentCompleter -Native` block) as already
        # produced once by Get-BundlePackages in its child runspace.
        # When supplied AND -Mode is not 'pscompletions' AND the text
        # is non-empty, we skip Resolve-PackageCompletionSource's
        # native invocation entirely -- this is the fast path that
        # avoids re-spawning the CLI's `<cli> completions powershell`
        # at every install/update (#212).
        [string]$PreCapturedNative,
        # Test hook: write `<dir>\<cli>.ps1` sidecars here instead of
        # $env:ProgramData\ScoopBucket\completions. v3+ (#216).
        [string]$SidecarDirectory
    )

    $target = Get-PackageCompletionProfilePath -OverridePath $ProfilePath
    if (-not $target) {
        return [pscustomobject]@{
            Cli = $Cli; Source = 'Skipped'; Action = 'Skipped'; ProfilePath = $null
            Reason = 'No CurrentUserAllHosts profile path available on this host.'
        }
    }

    $content  = Read-PackageCompletionProfileContent -Path $target
    $existed  = [regex]::IsMatch($content, "(?ms)^\# ScoopBucket:CliCompletion:$([regex]::Escape($Cli))`:BEGIN \w+")

    # Fast path: cached native text bypasses Resolve-PackageCompletionSource.
    $resolved = $null
    if ($PreCapturedNative -and $PreCapturedNative.Trim() -and $Mode -ne 'pscompletions') {
        $guarded = "if (Get-Command $Cli -ErrorAction SilentlyContinue) {`r`n$PreCapturedNative}"
        $resolved = @{ Source = 'Native'; Code = $guarded; PSCompletionsName = $null; NativePayload = $PreCapturedNative }
    } else {
        $resolveSplat = @{ Cli = $Cli }
        if ($NativeCommand -and $Mode -ne 'pscompletions') {
            $resolveSplat['NativeCommand'] = $NativeCommand
        }
        if ($Mode -eq 'pscompletions') {
            $resolveSplat['PreferPSCompletions'] = $true
        }
        $resolved = Resolve-PackageCompletionSource @resolveSplat
    }

    # When Mode='native' (no fallback allowed) and resolution went to
    # PSCompletions, downgrade to Skipped.
    if ($Mode -eq 'native' -and $resolved.Source -eq 'PSCompletions') {
        $resolved = @{ Source = 'Skipped'; Code = $null; PSCompletionsName = $null }
    }

    if ($resolved.Source -eq 'Skipped') {
        $reason = if ($resolved.Reason) {
            $resolved.Reason
        } elseif ($NativeCommand) {
            "Native command produced no output for '$Cli' and PSCompletions has no catalog entry."
        } else {
            "No -NativeCommand supplied and PSCompletions has no catalog entry for '$Cli'."
        }
        if ($NativeCommand -and $Mode -ne 'pscompletions' -and -not $resolved.Reason) {
            Write-Warning "Register-PackageCompletion: $reason"
        }
        return [pscustomobject]@{
            Cli = $Cli; Source = 'Skipped'; Action = 'Skipped'; ProfilePath = $target
            Reason = $reason
        }
    }

    # Issue #241: Source can no longer be 'PSCompletions' -- the
    # resolver always returns Native or Skipped. Any 'pscompletions'
    # mode request falls through to Skipped above, so no post-resolve
    # `psc add` step is needed.

    $shouldProcessAction = if ($existed) { "Replace completion block for '$Cli' ($($resolved.Source))" }
                           else         { "Add completion block for '$Cli' ($($resolved.Source))" }
    if (-not $PSCmdlet.ShouldProcess($target, $shouldProcessAction)) {
        return [pscustomobject]@{
            Cli = $Cli; Source = $resolved.Source; Action = 'WhatIf'
            ProfilePath = $target; Reason = '-WhatIf or -Confirm declined.'
        }
    }

    # Wrap the resolved code in a PowerShell.OnIdle one-shot deferred
    # handler so the cost of Register-ArgumentCompleter is paid AFTER
    # the prompt is drawn (#212). In-runspace activation via
    # Import-PackageCompletion deliberately bypasses this -- the user
    # there is asking to register NOW, not on next idle.
    #
    # v3 (#216): for Native sources, persist the raw payload to a
    # sidecar `<cli>.ps1` and make the deferred body a tiny dot-source.
    # `.ps1` files are the only place a leading `using namespace ...`
    # parses legally; inlining the payload inside the OnIdle Action
    # block (as v2 did) is a fatal parse error for clap/Rust completers
    # whose first line IS `using namespace System.Management.Automation`.
    if ($resolved.Source -eq 'Native' -and $resolved.NativePayload) {
        $sidecarDir  = Get-PackageCompletionSidecarDirectory -ProfilePath $target -OverrideDirectory $SidecarDirectory
        # Beside the profile is always writable by the user who owns it, so
        # it is the safe landing spot when the shared ProgramData location
        # rejects an overwrite (#402).
        $sidecarFallback = Join-Path (Split-Path -Parent $target) 'completions'
        $sidecarPath = Write-PackageCompletionSidecar -Cli $Cli -Payload $resolved.NativePayload -Directory $sidecarDir -FallbackDirectory $sidecarFallback
        $innerCode = Format-CompletionSidecarLoader -Cli $Cli -SidecarPath $sidecarPath
    } else {
        $innerCode = $resolved.Code
    }
    $deferred = Format-DeferredCompletionBlock -InnerCode $innerCode

    $newContent = Set-PackageCompletionProfileBlock -Content $content -Cli $Cli -Block $deferred
    $tmp = "$target.tmp"
    [System.IO.File]::WriteAllText($tmp, $newContent, [System.Text.UTF8Encoding]::new($false))
    Move-Item -Path $tmp -Destination $target -Force

    return [pscustomobject]@{
        Cli = $Cli; Source = $resolved.Source
        Action = $(if ($existed) { 'Replaced' } else { 'Added' })
        ProfilePath = $target; Reason = $null
    }
}

function Test-PackageCompletionWorks {
    <#
    .SYNOPSIS
        End-to-end check that tab-completion is actually producing
        suggestions for $Cli. Spawns a fresh `pwsh -NoProfile`, loads
        the profile we just wrote, and asks PowerShell's completion
        engine to complete "$Cli ".
    .DESCRIPTION
        Closes the gap noted in the plan: the existing
        CliCompletionOutput.Tests.ps1 only checks generator output text;
        it never asks the completion engine itself whether the wiring
        actually produces matches. This helper does that by calling
        [System.Management.Automation.CommandCompletion]::CompleteInput
        in a child runspace that has dot-sourced the target profile.
    .PARAMETER Cli
        The CLI command name to probe.
    .PARAMETER ProfilePath
        The profile to load before probing. Defaults to the same profile
        registration writes to (CurrentUserAllHosts, #397).
    .OUTPUTS
        PSCustomObject with Cli, Verified (bool), MatchCount, FirstMatches,
        Reason. MatchCount and FirstMatches cover only suggestions from a
        registered completer: the engine's file-name fallback (ProviderItem /
        ProviderContainer results) is excluded, so a CLI whose completer is
        missing or broken is not Verified just because the current
        directory has files in it (#539). The flip side: a completer that
        only ever offers file paths reads as not Verified too.

        When not Verified, Reason also carries any warning the deferred
        registration raised (for example a missing completion file, #532)
        and the count of blocks still queued if the drain did not finish.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$Cli,
        [string]$ProfilePath
    )

    if (-not $ProfilePath) { $ProfilePath = $PROFILE.CurrentUserAllHosts }
    if (-not (Test-Path $ProfilePath)) {
        return [pscustomobject]@{
            Cli = $Cli; Verified = $false; MatchCount = 0; FirstMatches = @()
            Reason = "Profile not found: $ProfilePath"
        }
    }

    # Skip when the CLI isn't on PATH — we can't meaningfully test
    # completion for a CLI we can't even invoke.
    if (-not (Get-Command $Cli -ErrorAction SilentlyContinue)) {
        return [pscustomobject]@{
            Cli = $Cli; Verified = $false; MatchCount = 0; FirstMatches = @()
            Reason = "$Cli not on PATH; cannot probe completion."
        }
    }

    $pwsh = (Get-Process -Id $PID).Path
    if (-not $pwsh) { $pwsh = 'pwsh' }

    # The probe script: dot-source the profile, then ask the completion
    # engine to complete `$Cli ` (trailing space triggers argument
    # completion). Emit JSON so the parent process can deserialize.
    # Both literals are single-quoted, so double every quote character
    # PowerShell accepts there (ASCII and curly, as the loader does).
    $profileLiteral = $ProfilePath -replace "($script:CompletionQuoteChar)", '$1$1'
    $lineLiteral = "$Cli " -replace "($script:CompletionQuoteChar)", '$1$1'
    $probe = @"
`$ErrorActionPreference='SilentlyContinue'
# Record every warning raised while the profile loads and the deferred
# blocks register (a missing or failing completion file, #532), wherever
# the host would have sent it: a CI runner's host did not put an event
# action's warning on stdout. A function outranks the cmdlet of the same
# name, from the event action and the dot-sourced loaders alike.
`$Global:__ScoopBucketProbeWarnings = [System.Collections.Generic.List[string]]::new()
function global:Write-Warning {
    param([Parameter(Position = 0, ValueFromPipeline)][string]`$Message)
    process { `$Global:__ScoopBucketProbeWarnings.Add(`$Message) }
}
. '$profileLiteral' 2>`$null
# The profile blocks written by Register-PackageCompletion defer their
# Register-ArgumentCompleter calls to a single PowerShell.OnIdle
# subscriber that drains a shared queue (#220). OnIdle does not
# auto-fire in non-interactive `pwsh -File` runs, so raise the event
# ourselves and let the engine run the subscriber, exactly as an
# interactive shell would. Re-running the Action's text with & instead
# would dot-source every sidecar into a throwaway scope, losing the
# helper functions Cobra-generated completers (gh, rclone) call on
# every Tab (#539). One raise does not run every subscriber, and older
# profiles register one per block, so raise until none is left or the
# count stops falling (a permanent subscriber of someone else's).
`$stalled = 0; `$previous = -1; `$pending = 0
for (`$i = 0; `$i -lt 250; `$i++) {
    `$subs = @(Get-EventSubscriber -SourceIdentifier PowerShell.OnIdle -ErrorAction SilentlyContinue).Count
    `$pending = if (`$Global:__ScoopBucketCompletionQueue) { `$Global:__ScoopBucketCompletionQueue.Count } else { 0 }
    if (`$pending -eq 0) {
        if (`$subs -eq 0) { break }
        if (`$subs -eq `$previous) { `$stalled++; if (`$stalled -ge 5) { break } } else { `$stalled = 0 }
    }
    `$previous = `$subs
    `$null = New-Event -SourceIdentifier PowerShell.OnIdle
    Start-Sleep -Milliseconds 20
}
`$line = '$lineLiteral'
`$cc = [System.Management.Automation.CommandCompletion]::CompleteInput(`$line, `$line.Length, `$null)
# With no completer answering, the engine falls back to file names in the
# current directory (#539). Those are not evidence of a working completer.
`$all = @(`$cc.CompletionMatches)
`$answered = @(`$all | Where-Object { `$_.ResultType -notin 'ProviderItem', 'ProviderContainer' })
`$results = @(`$answered | Select-Object -First 25 -ExpandProperty CompletionText)
@{ Count = `$answered.Count; FallbackCount = `$all.Count - `$answered.Count; Pending = `$pending; Matches = `$results; Warnings = @(`$Global:__ScoopBucketProbeWarnings) } | ConvertTo-Json -Compress
"@
    $probeFile = Join-Path $env:TEMP "ScoopBucket-completion-probe-$PID-$([guid]::NewGuid().ToString('N')).ps1"
    try {
        Set-Content -Path $probeFile -Value $probe -Encoding UTF8
        # The probe returns the warnings it recorded in its JSON. Any that a
        # host still prints land on stdout as WARNING: lines; never let
        # them pass for the JSON.
        $out = @(& $pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $probeFile 2>$null | ForEach-Object { "$_" })
        $printed = @($out | Where-Object { $_ -like 'WARNING:*' } | ForEach-Object { $_.Substring(8).Trim() })
        $json = $out | Where-Object { $_.StartsWith('{') } | Select-Object -Last 1
        if (-not $json) {
            $warned = if ($printed) { " Registration warned: $($printed -join ' | ')" } else { '' }
            return [pscustomobject]@{
                Cli = $Cli; Verified = $false; MatchCount = 0; FirstMatches = @()
                Reason = "Probe produced no output.$warned"
            }
        }
        $obj = $json | ConvertFrom-Json -ErrorAction Stop
        $warnings = @(@($obj.Warnings) + $printed | Where-Object { $_ } | Select-Object -Unique)
        $warned = if ($warnings) { " Registration warned: $($warnings -join ' | ')" } else { '' }
        $count = [int]$obj.Count
        $fallback = [int]$obj.FallbackCount
        $pending = [int]$obj.Pending
        $matches = @($obj.Matches)
        $reason = if ($count -ge 1) { $null }
            elseif ($fallback -ge 1) { "No completer answered for '$Cli'; the engine fell back to $fallback file name(s)." }
            else { 'Completion engine returned 0 matches.' }
        if ($reason) {
            if ($pending -gt 0) { $reason += " Deferred registration did not finish: $pending block(s) still queued." }
            $reason += $warned
        }
        return [pscustomobject]@{
            Cli = $Cli
            Verified = ($count -ge 1)
            MatchCount = $count
            FirstMatches = $matches
            Reason = $reason
        }
    } catch {
        return [pscustomobject]@{
            Cli = $Cli; Verified = $false; MatchCount = 0; FirstMatches = @()
            Reason = "Probe error: $($_.Exception.Message)"
        }
    } finally {
        Remove-Item -Path $probeFile -ErrorAction Ignore
    }
}
