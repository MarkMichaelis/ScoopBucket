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

        PowerToys is stopped while folders are swapped and started again after.
        Without Dropbox (no SharedRoot) it does nothing. A machine picks up
        another machine's changes the next time PowerToys starts.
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
    if ([string]::IsNullOrWhiteSpace($SharedRoot)) {
        Write-Host 'PowerToys settings sync: no Dropbox on this machine; settings stay local.'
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
    if (-not $pending) { return }

    Stop-PowerToysProcess
    try {
        foreach ($p in $pending) {
            $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
            if (-not (Test-Path -LiteralPath $p.Shared)) {
                # The first machine (or a moved link) seeds the shared folder.
                $source = if ($p.Target) { $p.Target } elseif ($p.Item) { $p.Live }
                New-Item -ItemType Directory -Path $p.Shared -Force | Out-Null
                if ($source -and (Test-Path -LiteralPath $source)) {
                    Get-ChildItem -LiteralPath $source -Force | Copy-Item -Destination $p.Shared -Recurse -Force
                }
            }
            if ($p.Target) {
                [System.IO.Directory]::Delete($p.Live)   # the link only, not its target
            } elseif ($p.Item) {
                $backup = Join-Path $BackupRoot "$($p.Name)-$stamp"
                New-Item -ItemType Directory -Path $BackupRoot -Force | Out-Null
                Copy-Item -LiteralPath $p.Live -Destination $backup -Recurse
                Remove-Item -LiteralPath $p.Live -Recurse -Force
            }
            New-Item -ItemType Directory -Path $SettingsRoot -Force | Out-Null
            New-Item -ItemType Junction -Path $p.Live -Target $p.Shared | Out-Null
            Write-Host "PowerToys settings sync: $($p.Name) -> $($p.Shared)"
        }
    } finally {
        Start-PowerToysProcess
    }
}
