# Install-Package's one refresh of the bucket when it cannot find a name (#684).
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
    $command = "`$env:SCOOP = $(& $q (Resolve-ScoopRoot)); $quiet; `$global:LASTEXITCODE = 1; $run update$tee; exit `$LASTEXITCODE"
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
    $context = Get-ElevationContext
    $scoopApp = Join-Path (Resolve-ScoopRoot) 'apps\scoop\current'
    $needsAdmin = -not $context.Elevated -and
        -not ((Test-GitCloneWritable -Path $scoopApp) -and (Test-GitCloneWritable -Path $clone))

    $cannotAsk = "The local copy of the bucket may be out of date, and refreshing it needs admin. Run 'scoop update' in an elevated window, then try again."
    if ($needsAdmin -and ($context.Ssh -or -not $context.Interactive)) { return & $result $false $cannotAsk }
    if ($needsAdmin) {
        try {
            $answer = [string](Read-Host 'It may be out of date. Refresh it as admin and look again (one Windows prompt)? [Y/n]')
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            return & $result $false $cannotAsk
        }
        if ($answer -and $answer -notmatch '^\s*(y(es)?)?\s*$') {
            return & $result $false 'The bucket was not refreshed, so the local copy may be out of date.'
        }
    }

    $before = Get-CloneFetchTime -Path $clone
    try {
        $refresh = if ($needsAdmin) { Invoke-ElevatedBucketRefresh -Context $context } else { Update-ScoopBucket }
    } catch [System.Management.Automation.PipelineStoppedException] {
        throw
    } catch {
        $refresh = @{ State = 'Failed'; Reason = $_.Exception.Message }
    } finally {
        # Close the live status bar before the prompts and errors that follow.
        Write-UpdateStatus -Completed
    }
    if ($refresh.State -ne 'Refreshed') {
        return & $result $false "Refreshing the bucket failed, so the local copy may be out of date: $($refresh.Reason)"
    }
    if (-not (Test-CloneUpdated -Path $clone -Since $before)) {
        $where = if ($needsAdmin) { 'there in an elevated window' } else { 'there' }
        return & $result $true "Scoop ran its update, but the copy in '$clone' was not brought up to date, so it may be old. Run 'git pull' $where to see why.$($refresh.Reason)"
    }
    & $result $true 'The bucket was refreshed first, so check the spelling.'
}
