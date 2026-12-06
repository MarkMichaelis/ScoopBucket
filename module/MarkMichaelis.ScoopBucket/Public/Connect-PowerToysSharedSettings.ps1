function Connect-PowerToysSharedSettings {
    <#
    .SYNOPSIS
        Link PowerToys module settings folders to a folder every machine
        shares through Dropbox, so the settings stay in sync (#604).
    .DESCRIPTION
        For each module, the live folder under %LOCALAPPDATA%\Microsoft\PowerToys
        becomes a directory junction to <SharedRoot>\<module>. PowerToys keeps
        saving through the junction, and Dropbox carries the files to the other
        machines (proven in #603). Idempotent:

          - already linked to the shared folder: nothing;
          - the shared folder exists (another machine seeded it): the local
            folder is backed up and replaced -- the shared settings win, so a
            new machine's defaults never overwrite them;
          - the shared folder is missing: it is seeded from the local folder,
            or from the folder an older link pointed at (the #603 experiment);
          - the module folder does not exist yet: it is linked to the shared one.

        PowerToys is stopped while folders are swapped, and started on every
        path, since Client Base imports the snapshot without restarting it.
        Without Dropbox (no SharedRoot) it links nothing. A machine picks up
        another machine's changes the next time PowerToys starts.

        Each module's Logs folders and lock files are marked ignored by Dropbox
        (#608), so only settings sync: both machines writing the same daily log
        produced conflicted copies. Each machine keeps its own logs.
    .PARAMETER Module
        Module folder names to share (default: Keyboard Manager).
    .PARAMETER SettingsRoot
        The live PowerToys settings folder.
    .PARAMETER SharedRoot
        The shared folder (default: Profile\PowerToys in the personal Dropbox).
    .PARAMETER BackupRoot
        Where a replaced local folder is kept.
    .EXAMPLE
        Connect-PowerToysSharedSettings
    #>
    [CmdletBinding()]
    param(
        [string[]]$Module = @('Keyboard Manager'),
        [string]$SettingsRoot = (Get-PowerToysSettingsPath),
        [AllowEmptyString()][string]$SharedRoot = (Get-PowerToysSharedSettingsRoot),
        [string]$BackupRoot = (Join-Path $env:LOCALAPPDATA 'MarkMichaelis.ScoopBucket\PowerToysSettingsBackups')
    )
    # Every path ends by starting PowerToys: the Client Base ConfigScript
    # imports the snapshot with -NoRestart and leaves the one restart to this,
    # so PowerToys is never starting up while folders are swapped.
    try {
        if ([string]::IsNullOrWhiteSpace($SharedRoot)) {
            Write-Host 'PowerToys settings sync: no Dropbox on this machine; settings stay local.'
            return
        }
        # The Profile folder exists once Dropbox has synced. Linking earlier
        # could seed the shared folder from this machine's defaults and, once
        # Dropbox catches up, push them to every machine. Try again on the next
        # update. (Dropbox creates folders before their files, so this narrows
        # the window rather than closing it.)
        if (-not (Test-Path -LiteralPath (Split-Path -Parent $SharedRoot) -PathType Container)) {
            Write-Warning "PowerToys settings sync: Dropbox has not synced $(Split-Path -Parent $SharedRoot) yet; settings stay local until the next update."
            return
        }

        $pending = foreach ($name in $Module) {
            $live = Join-Path $SettingsRoot $name
            $shared = Join-Path $SharedRoot $name
            $item = Get-Item -LiteralPath $live -Force -ErrorAction SilentlyContinue
            $target = if ($item -and $item.LinkType) { @($item.Target)[0] }
            if ($target -and [System.IO.Path]::GetFullPath($target).TrimEnd('\') -eq [System.IO.Path]::GetFullPath($shared).TrimEnd('\')) { continue }
            [pscustomobject]@{ Name = $name; Live = $live; Shared = $shared; Item = $item; Target = $target }
        }
        if ($pending) { Stop-PowerToysProcess }
        # A process that would not stop (e.g. PowerToys running elevated) could
        # recreate a folder mid-swap; leave everything as it is.
        if ($pending -and @(Get-Process -Name 'PowerToys*' -ErrorAction SilentlyContinue).Count -gt 0) {
            Write-Warning 'PowerToys settings sync: PowerToys is still running; nothing was linked. Close PowerToys and run the update again.'
            $pending = $null
        }
        foreach ($p in $pending) {
            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            if (-not (Test-Path -LiteralPath $p.Shared)) {
                # The first machine (or a moved link) seeds the shared folder.
                $source = if ($p.Target) { $p.Target } elseif ($p.Item) { $p.Live }
                New-Item -ItemType Directory -Path $p.Shared -Force | Out-Null
                if ($source -and (Test-Path -LiteralPath $source)) {
                    Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $p.Shared -Recurse -Force
                }
            } elseif ($p.Target -and (Test-Path -LiteralPath $p.Target)) {
                Write-Warning "PowerToys settings sync: $($p.Name) now uses $($p.Shared); settings saved only in $($p.Target) are not carried over (that folder is kept)."
            }
            if ($p.Target) {
                [System.IO.Directory]::Delete($p.Live)   # the link only, not its target
            } elseif ($p.Item) {
                # A rename on the same volume: nothing is half-copied or half-deleted.
                New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
                Move-Item -LiteralPath $p.Live -Destination (Join-Path $BackupRoot "$($p.Name)-$stamp")
            }
            New-Item -ItemType Directory -Path $SettingsRoot -Force | Out-Null
            New-Item -ItemType Junction -Path $p.Live -Target $p.Shared | Out-Null
            Write-Host "PowerToys settings sync: $($p.Name) -> $($p.Shared)"
        }
        # Every run, linked or not: PowerToys recreates a Logs folder that
        # another machine's Dropbox removed, and the new folder is unmarked.
        foreach ($name in $Module) { Set-PowerToysSyncIgnored -Path (Join-Path $SharedRoot $name) }
    } finally {
        Start-PowerToysProcess
    }
}
