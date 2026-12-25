# Refreshing the bucket: once when Install-Package cannot find a name (#684), and
# before Update-Package looks for newer versions (#703).
#
# The local clone may be older than the package. `scoop update` fixes that, but
# two things get in the way:
#   - On a machine-wide Scoop (C:\ProgramData\scoop) a normal window cannot
#     write to the clones ("cannot open '.git/FETCH_HEAD': Permission denied",
#     #517), so the refresh has to run elevated.
#   - The module itself lives in the clone. A window keeps the module it loaded,
#     so a package that needs new module code fails until a new window opens.

function Get-ModuleFileSignature {
    <#
    .SYNOPSIS
        A cheap fingerprint of the module's code files: name, size and write
        time. A git pull rewrites only the files it changes.
    #>
    [OutputType([string])]
    param([string]$Path = (Split-Path -Parent $PSScriptRoot))

    $files = foreach ($dir in '.', 'Classes', 'Private', 'Public') {
        $folder = Join-Path $Path $dir
        if (Test-Path -LiteralPath $folder) { Get-ChildItem -LiteralPath $folder -Filter '*.ps*1' -File }
    }
    (@($files | Where-Object { $_.Name -notlike '*.Tests.ps1' } | Sort-Object FullName |
        ForEach-Object { "$($_.Name)|$($_.Length)|$($_.LastWriteTimeUtc.Ticks)" }) -join "`n")
}

function Test-ModuleChangedOnDisk {
    <#
    .SYNOPSIS
        Whether the module's files changed after this window loaded them.
    #>
    [OutputType([bool])]
    param()
    [bool]($script:LoadedModuleSignature -and $script:LoadedModuleSignature -cne (Get-ModuleFileSignature))
}

function Test-InstallNameKnown {
    <#
    .SYNOPSIS
        Whether Install-Package can resolve this name: a package, a declarative
        bundle, or a bare manifest.
    #>
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Name,
        [object[]]$Bundle = @(),
        [string]$BucketPath
    )
    foreach ($b in $Bundle) {
        if (@($b.Packages).Count -eq 0) { continue }
        if ($b.Bundle -ieq $Name -or @($b.Packages | Where-Object { $_.Name -ieq $Name }).Count) { return $true }
    }
    [bool](Resolve-BucketManifestPath -Name $Name -BucketPath $BucketPath)
}

function Get-ScoopBucketClone {
    <#
    .SYNOPSIS
        The Scoop clone (<scoopRoot>\buckets\<name>) a bucket folder is in, or
        $null when `scoop update` does not manage that folder.
    #>
    [OutputType([string])]
    param([string]$BucketPath)

    # A Scoop that cannot be located must not hide the "not found" error.
    $root = try { Resolve-ScoopRoot } catch { $null }
    if (-not $root -or -not $BucketPath) { return $null }
    $sep = [System.IO.Path]::DirectorySeparatorChar
    $buckets = [System.IO.Path]::GetFullPath((Join-Path $root 'buckets')) + $sep
    $full = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BucketPath))
    if (-not $full.StartsWith($buckets, [System.StringComparison]::OrdinalIgnoreCase)) { return $null }
    Join-Path $buckets ($full.Substring($buckets.Length) -split '[\\/]')[0]
}

function Test-GitCloneWritable {
    <#
    .SYNOPSIS
        Whether this process can fetch into a clone: git rewrites FETCH_HEAD
        and HEAD in place. A clone with neither file is left for git to judge.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)

    foreach ($file in 'FETCH_HEAD', 'HEAD') {
        $target = Join-Path (Join-Path $Path '.git') $file
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { continue }
        try {
            [System.IO.File]::Open($target, 'Open', 'Write', 'ReadWrite').Dispose()
        } catch [System.UnauthorizedAccessException] {
            return $false
        } catch {
            Write-Verbose "Test-GitCloneWritable: $target could not be checked: $($_.Exception.Message)"
        }
    }
    return $true
}

function Get-CloneFetchTime {
    # When git last fetched into this clone, or $null.
    param([Parameter(Mandatory)][string]$Path)
    $file = Join-Path (Join-Path $Path '.git') 'FETCH_HEAD'
    if (Test-Path -LiteralPath $file -PathType Leaf) { [System.IO.File]::GetLastWriteTimeUtc($file) }
}

function Test-CloneUpdated {
    <#
    .SYNOPSIS
        Whether a clone was fetched after -Since and holds what was fetched.
    .DESCRIPTION
        `scoop update` exits 0 even when the pull of a bucket failed (local
        edits, a diverged history, credentials), so its exit code does not say
        that this bucket is current.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path, [AllowNull()][object]$Since)

    $fetched = Get-CloneFetchTime -Path $Path
    if (-not $fetched -or ($Since -and $fetched -le $Since)) { return $false }
    if (-not (Get-Command git -CommandType Application -ErrorAction Ignore)) { return $true }
    $ErrorActionPreference = 'Continue'
    $PSNativeCommandUseErrorActionPreference = $false
    # Read-only. safe.directory: a clone made elevated belongs to
    # Administrators, which git otherwise refuses to read.
    $null = & git -c 'safe.directory=*' -C $Path merge-base --is-ancestor FETCH_HEAD HEAD 2>&1
    return $LASTEXITCODE -eq 0
}

function Invoke-ElevatedBucketRefresh {
    <#
    .SYNOPSIS
        Run `scoop update` elevated (one Windows prompt) and return the same
        State / Reason table as Update-ScoopBucket.
    #>
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][pscustomobject]$Context)

    $entry = Resolve-ScoopEntryScript
    if (-not $entry) { return @{ State = 'Failed'; Reason = "scoop's entry script was not found" } }

    $useSudo = $Context.SudoPath -and $Context.SudoMode -eq 3
    if (-not $useSudo -and $Context.SudoPath) { $useSudo = Enable-InlineSudo -Context $Context }

    # The elevated process may be another account, so name this Scoop outright.
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    # A separate admin window closes when it is done, so keep its output.
    $log = if ($useSudo) { $null } else { Join-Path ([System.IO.Path]::GetTempPath()) "ScoopBucket-refresh-$([guid]::NewGuid().ToString('N')).txt" }
    $tee = if ($log) { " *>&1 | Tee-Object -LiteralPath $(& $q $log)" } else { '' }
    # Start from a failure, so a pipeline that never ran scoop does not exit 0.
    # The commit list is off for that account too: Set-ScoopQuietUpdate (#701),
    # spelled out because the elevated process does not load this module.
    $run = "& $(& $q $entry)"
    $quiet = "try { if ((`$($run config show_update_log *>&1) | Out-String) -match 'is not set') { `$null = $run config show_update_log false *>&1 } } catch { }"
    # So is the trust for clones that another account owns, for the same reason.
    $trust = "$(foreach ($f in 'Test-ScoopCloneOwnerIsAdmin', 'Add-ScoopCloneTrust') { "function $f {$((Get-Command $f).Definition)}`n" })" +
        "Add-ScoopCloneTrust -Path $(@(Get-ScoopUpdateClone | ForEach-Object { & $q $_ }) -join ', ')"
    $command = "`$env:SCOOP = $(& $q (Resolve-ScoopRoot)); $quiet; $trust; `$global:LASTEXITCODE = 1; $run update$tee; exit `$LASTEXITCODE"
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
    $exit = Invoke-ElevatedProcess -Context $Context -EncodedCommand $encoded -UseSudo:$useSudo
    $tail = ''
    if ($log -and (Test-Path -LiteralPath $log)) {
        $tail = Get-CapturedOutputTail ([string](Get-Content -Raw -LiteralPath $log))
        Remove-Item -LiteralPath $log -Force -ErrorAction Ignore
    }
    switch ($exit) {
        0       { return @{ State = 'Refreshed'; Reason = $tail } }
        1223    { return @{ State = 'Failed'; Reason = 'the Windows admin prompt was cancelled' } }
        default { return @{ State = 'Failed'; Reason = "the elevated scoop update exited with $exit.$tail" } }
    }
}

function Get-ScoopBucketClones {
    <#
    .SYNOPSIS
        Every bucket clone `scoop update` pulls (<scoopRoot>\buckets\<name>).
    #>
    [OutputType([string])]
    param()
    # Folders that cannot be read must not end the update; the caller warns when
    # it gets no clones. '.git' is a file in a git worktree, which keeps its
    # FETCH_HEAD elsewhere, so it cannot be checked.
    try {
        Get-ChildItem -LiteralPath (Join-Path (Resolve-ScoopRoot) 'buckets') -Directory -ErrorAction Stop |
            Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') -PathType Container } |
            ForEach-Object FullName
    } catch [System.Management.Automation.PipelineStoppedException] {
        throw
    } catch {
        Write-Verbose "Get-ScoopBucketClones: $($_.Exception.Message)"
    }
}

function Get-ScoopUpdateClone {
    # Every clone `scoop update` pulls: Scoop itself, then the buckets.
    [OutputType([string])]
    param()
    $root = try { Resolve-ScoopRoot } catch { return }
    Join-Path $root 'apps\scoop\current'
    Get-ScoopBucketClones
}

function Invoke-BucketRefresh {
    <#
    .SYNOPSIS
        Run `scoop update` once, elevated when this window cannot write to the
        clones, and check that these clones really were updated.
    .DESCRIPTION
        Shared by Install-Package (#684) and Update-Package (#703). Asks before
        it elevates, and never asks when nobody can answer.
    .OUTPUTS
        PSCustomObject with State, Reason, Elevated and Stale (the clones left
        behind). State is one of:
          Refreshed  every clone is current
          Stale      scoop reported no error, but the clones in Stale are old
          Failed     the refresh failed; Reason says why
          Declined   the user answered no
          CannotAsk  it needs admin and nobody can answer
          Skipped    there is no scoop
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Clone,
        [Parameter(Mandatory)][string]$Question,
        # Do not ask (-Confirm:$false): a refresh that needs admin is not run.
        [switch]$NoPrompt
    )

    $needsAdmin = $false
    $result = {
        param([string]$State, [string]$Reason, [string[]]$Stale = @())
        [pscustomobject]@{ State = $State; Reason = $Reason; Elevated = $needsAdmin; Stale = $Stale }
    }

    if ($Clone.Count -gt 0) {
        $context = Get-ElevationContext
        $scoopApp = Join-Path (Resolve-ScoopRoot) 'apps\scoop\current'
        $needsAdmin = -not $context.Elevated -and
            @(@($scoopApp) + $Clone | Where-Object { -not (Test-GitCloneWritable -Path $_) }).Count -gt 0
    }
    if ($needsAdmin) {
        if ($NoPrompt -or $context.Ssh -or -not $context.Interactive) { return & $result 'CannotAsk' }
        try {
            $answer = [string](Read-Host $Question)
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            return & $result 'CannotAsk'
        }
        if ($answer -notmatch '^\s*(y(es)?)?\s*$') { return & $result 'Declined' }
    }

    $before = @{}
    foreach ($path in $Clone) { $before[$path] = Get-CloneFetchTime -Path $path }
    try {
        $refresh = if ($needsAdmin) { Invoke-ElevatedBucketRefresh -Context $context } else { Update-ScoopBucket }
    } catch [System.Management.Automation.PipelineStoppedException] {
        throw
    } catch {
        $refresh = @{ State = 'Failed'; Reason = $_.Exception.Message }
    } finally {
        # Close the live status bar before the prompts and messages that follow.
        Write-UpdateStatus -Completed
    }
    if ($refresh.State -ne 'Refreshed') { return & $result $refresh.State $refresh.Reason }

    $stale = @($Clone | Where-Object { -not (Test-CloneUpdated -Path $_ -Since $before[$_]) })
    & $result $(if ($stale.Count) { 'Stale' } else { 'Refreshed' }) $refresh.Reason $stale
}

function Update-BucketForMissingPackage {
    <#
    .SYNOPSIS
        Refresh the bucket once because these names were not found in it.
    .OUTPUTS
        PSCustomObject: Refreshed, and Note -- a sentence for the "not found"
        error that says whether the local copy is current.
    #>
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [string]$BucketPath,
        [switch]$Preview
    )

    $result = { param([bool]$Refreshed, [string]$Note) [pscustomobject]@{ Refreshed = $Refreshed; Note = $Note } }

    $clone = Get-ScoopBucketClone -BucketPath $BucketPath
    if (-not $clone) { return & $result $false '' }
    if ($Preview) {
        return & $result $false 'The local copy of the bucket may be out of date; a real run refreshes it and looks again.'
    }

    Write-Host "Not in the local copy of the bucket: $($Name -join ', ')."
    $refresh = Invoke-BucketRefresh -Clone $clone -Question 'It may be out of date. Refresh it as admin and look again (one Windows prompt)? [Y/n]'
    switch ($refresh.State) {
        'Refreshed' { return & $result $true 'The bucket was refreshed first, so check the spelling.' }
        'Stale' {
            $where = if ($refresh.Elevated) { 'there in an elevated window' } else { 'there' }
            return & $result $true "Scoop ran its update, but the copy in '$clone' was not brought up to date, so it may be old. Run 'git pull' $where to see why.$($refresh.Reason)"
        }
        'CannotAsk' { return & $result $false "The local copy of the bucket may be out of date, and refreshing it needs admin. Run 'scoop update' in an elevated window, then try again." }
        'Declined' { return & $result $false 'The bucket was not refreshed, so the local copy may be out of date.' }
        default { return & $result $false "Refreshing the bucket failed, so the local copy may be out of date: $($refresh.Reason)" }
    }
}

function Update-BucketForPackageUpdate {
    <#
    .SYNOPSIS
        Refresh every bucket before Update-Package looks for newer versions,
        and warn when that did not work (#703): the updates that follow then
        compare against old package definitions.
    #>
    [OutputType([void])]
    param([switch]$NoPrompt)

    $clones = @(Get-ScoopBucketClones)
    $refresh = Invoke-BucketRefresh -Clone $clones -NoPrompt:$NoPrompt `
        -Question 'Checking for new versions needs admin on this PC (one Windows prompt). Refresh the buckets now? [Y/n]'
    $where = if ($refresh.Elevated) { ' in an elevated window' } else { '' }
    $problem = switch ($refresh.State) {
        'Stale' {
            $names = @($refresh.Stale | ForEach-Object { Split-Path -Leaf $_ }) -join ', '
            "scoop did not bring these buckets up to date: $names. To see why, run 'git pull'$where in $($refresh.Stale -join ' and ').$($refresh.Reason)"
        }
        'CannotAsk' { "the bucket refresh needs admin and was not run. Run 'scoop update' in an elevated window, then try again." }
        'Declined' { 'the bucket refresh was not run.' }
        'Failed' { "the bucket refresh failed ($($refresh.Reason))." }
        'Refreshed' {
            if ($clones.Count -eq 0) { "no bucket clone could be read, so the refresh could not be checked." }
        }
    }
    if ($problem) {
        Write-Warning "Update-Package: $problem Newer versions may be missed, and an update may use an old package definition."
    }
}
