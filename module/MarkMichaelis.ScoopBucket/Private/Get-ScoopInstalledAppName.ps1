# The names of the apps scoop has installed.
#
# `scoop list` returns objects. Read their Name, never the printed table:
# PowerShell fixes the column widths from the rows that arrive in the first
# fraction of a second, so on a busy PC a long name is printed cut
# ("Vis..."), and the app looks not installed (#704).

function Get-ScoopInstalledAppName {
    <#
    .SYNOPSIS
        Names of the installed scoop apps, global and user installs alike.
    .PARAMETER AppName
        Ask about this one app only. Returns its name when it is installed,
        nothing when it is not.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$AppName)

    # In-process on purpose: `scoop list` is read-only and cannot run a
    # manifest script, so it cannot trigger the #451 session-state teardown.
    # 6>$null: scoop prints an "Installed apps:" banner to the host.
    if (-not $AppName) { return & scoop list 2>$null 6>$null | ForEach-Object { $_.Name } }
    # scoop matches part of a name; keep only the app itself.
    & scoop list $AppName 2>$null 6>$null | ForEach-Object { $_.Name } | Where-Object { $_ -eq $AppName }
}
