# Is an app already on this PC, put there by something other than the engine
# its package declares (#699)? One app is never installed twice, so every
# install route and the picker ask here.
#
# An engine sees only its own installs: Spotify from its own installer is not
# in `scoop list`. Two signals fill the gap:
#
#   1. Its name, in `winget list` and in Windows' own list of installed
#      programs. Whoever installed an app, it is in one of them.
#   2. Its commands. A copy outside winget's reach (a vendor's zip, Node.js from
#      Chocolatey) still answers on PATH. ALL of a package's commands must
#      resolve: one tool of the Sysinternals Suite is not the suite.
#
# A wrong match stops an install, so what is likely to be something else never
# counts: website shortcuts a browser lists as apps, launchers that come with
# Windows under the name of the app they advertise, Store alias stubs,
# Windows' own System32 tools, and the packages Test-OtherInstallCheckable
# leaves out.

# Names an app is listed under when they are not its package's name, as regular
# expressions matched against the whole Get-ComparableAppName result. An entry
# here also opts in an app installed by this bucket's own manifest. (A table
# rather than a [Package] property: a window that already loaded the old class
# would reject the new property.)
$script:OtherInstallNames = @{
    'Claude Desktop'                    = @('claude')
    'Visual Studio Code'                = @('microsoft visual studio code')
    'TotalCommander'                    = @('total commander')
    'Zoom'                              = @('zoom workplace')
    'Spotify'                           = @('spotify music', 'spotify . music and podcasts')
    'GeoSetter'                         = @('geosetter')
    'SmugMug'                           = @('smugmug')
    'Epubor'                            = @('epubor ultimate')
    'AdobeLightroomClassic'             = @('adobe lightroom classic')
    # Any Click-to-Run Office suite (#668), not a lone Visio or Project.
    'Microsoft 365 Apps for Enterprise' = @(
        'microsoft 365', 'microsoft 365 apps .+',
        'microsoft office (ltsc )?(home|professional|standard|personal)\b.*'
    )
}

# Ids of rows that are not the app they are named after:
#   - A website installed as an app. Chromium browsers name its uninstall entry
#     after an MD5 hash, 32 hex digits (cut short in a narrow console); Edge
#     packages it as an MSIX named after the site ('MSIX\www.notion.so-6F2A1B3C_...').
#   - Launchers preinstalled with Windows: the Office hub, once named
#     "Microsoft 365 (Office)", and the old consumer Teams.
$script:NotTheAppId = '^ARP\\User\\.*\\(_crx_)?[0-9a-f]{8,32}$|^MSIX\\[a-z0-9.-]+\.[a-z]{2,}-[0-9A-F]{8}_|^MSIX\\(Microsoft\.MicrosoftOfficeHub|MicrosoftTeams)_'

function Get-ComparableAppName {
    # An installed app's display name without what varies between copies of the
    # same app: '7-Zip 24.08 (x64)' -> '7-zip', 'Snagit 2025' -> 'snagit',
    # 'Microsoft 365 Apps for enterprise - en-us' -> '... for enterprise'.
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Name)
    $text = ([string]$Name).ToLowerInvariant()
    $text = $text -replace '\s+-\s+[a-z]{2,3}-[a-z]{2,4}$', ''
    $text = $text -replace '\s*\([^)]*\)', ' '
    $text = $text -replace '(?<=\s)(x64|x86|arm64|(64\+)?(32|64)[- ]?bit)(?=\s|$)', ' '
    $text = $text.Trim() -replace '\s+(version\s+)?v?\d+(\.\d+)+\S*$', '' -replace '\s+20\d\d$', ''
    ($text -replace '\s+', ' ').Trim()
}

function Test-OtherInstallCheckable {
    <#
    .SYNOPSIS
        Can this package be a second copy of an app at all?
    .DESCRIPTION
        No for:
          - custom packages: their own script decides, on every run;
          - packages for one version line (Python.Python.3.14,
            Microsoft.DotNet.SDK.10): another version is another app;
          - this bucket's own manifests, unless the package has commands or an
            entry in $OtherInstallNames: the rest are links to a bundle, whose
            packages are checked one by one, or only change settings. Aspire
            is such a link even though it names the command of one of them.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Package)
    if ($Package.CustomInstallScript -or [string]$Package.Installer -in '', 'custom') { return $false }
    if ($Package.Installer -eq 'winget' -and [string]$Package.Id -match '\.\d+$') { return $false }
    if ($Package.Id -eq 'MarkMichaelis/Aspire') { return $false }
    if ((Get-PickerLinkTarget -Package $Package) -and -not $script:OtherInstallNames.ContainsKey([string]$Package.Name) -and
        @($Package.CliCommands | Where-Object { $_ }).Count -eq 0) { return $false }
    $true
}

function Get-OtherInstall {
    <#
    .SYNOPSIS
        The evidence that a package's app is installed another way, as text, or
        $null. The caller has already established that the declared engine does
        not have it (Find-OtherInstall does both).

    .PARAMETER App
        Every installed app (Get-InstalledAppRow).

    .PARAMETER EngineRoot
        Get-EngineRootMap output. $null leaves the PATH signal out: without it
        a leftover shim of the declared engine would look like another copy.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Package,
        [AllowNull()][AllowEmptyCollection()][object[]]$App,
        [AllowNull()][hashtable]$EngineRoot
    )
    if (-not (Test-OtherInstallCheckable -Package $Package)) { return $null }

    $paths = @()
    if ($EngineRoot) {
        $clis = @($Package.CliCommands | Where-Object { $_ })
        $paths = @(foreach ($cli in $clis) {
                $path = Get-CommandSourcePath -Cli $cli
                if (-not $path) { continue }
                $owner = Resolve-PathOwningEngine -Path $path -EngineRoot $EngineRoot
                # The copy a declared migration replaces is not a reason to
                # leave the package alone (#464).
                if ($owner -and $owner -eq [string]$Package.PreviousInstaller) { return $null }
                if ($owner -eq [string]$Package.Installer) { continue }
                if ($path -match '\\Microsoft\\WindowsApps\\|\\Windows\\System32\\') { continue }
                $path
            })
        if ($paths.Count -lt $clis.Count) { $paths = @() }
    }

    $row = Get-OtherInstallRow -Package $Package -App $App | Select-Object -First 1
    if ($row) { return "'$($row.Name)' is already on this PC" }
    if ($paths.Count) { return "$(@($Package.CliCommands)[0]) already runs from $($paths[0])" }
    $null
}

function Get-OtherInstallRow {
    # The installed apps, among -App, that are the package's app by name.
    [OutputType([object[]])]
    param([Parameter(Mandatory)][object]$Package, [AllowNull()][AllowEmptyCollection()][object[]]$App)
    $wanted = @([regex]::Escape((Get-ComparableAppName -Name $Package.Name))) + @($script:OtherInstallNames[[string]$Package.Name] | Where-Object { $_ })
    $pattern = '^(?:' + ($wanted -join '|') + ')$'
    foreach ($row in $App) {
        if (-not $row -or -not $row.Name) { continue }
        if ([string]$row.Id -match $script:NotTheAppId) { continue }
        if ((Get-ComparableAppName -Name $row.Name) -match $pattern) { $row }
    }
}

function Get-InstalledAppRow {
    <#
    .SYNOPSIS
        Every installed app, as rows with a Name and an Id.
    .DESCRIPTION
        `winget list` plus Windows' own list of installed programs. The second
        keeps the check working where winget is missing or cuts long names to
        the width of a console that is not there; the first adds Store apps.
    .PARAMETER Index
        A Get-PackageUpdateIndex result that covers winget, when the caller
        has one already.
    #>
    [OutputType([object[]])]
    param([AllowNull()][hashtable]$Index)
    if (-not $Index -or -not $Index.ContainsKey('winget')) { $Index = Get-PackageUpdateIndex -Installers 'winget' }
    if ($Index -and $Index['winget']) { $Index['winget'].Values }
    Get-UninstallEntryRow
}

function Get-UninstallEntryRow {
    # The programs Windows Settings lists, with ids in winget's form.
    [OutputType([object[]])]
    param()
    if (-not $IsWindows) { return }
    foreach ($root in @(
            @{ Path = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; Id = 'ARP\Machine\X64' }
            @{ Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; Id = 'ARP\Machine\X86' }
            @{ Path = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; Id = 'ARP\User\X64' })) {
        foreach ($key in @(Get-ChildItem -LiteralPath $root.Path -ErrorAction Ignore)) {
            $name = [string]$key.GetValue('DisplayName')
            if ($name -and $key.GetValue('SystemComponent') -ne 1) {
                @{ Name = $name; Id = "$($root.Id)\$($key.PSChildName)"; ProductCode = $key.PSChildName; Installed = [string]$key.GetValue('DisplayVersion'); Folder = [string]$key.GetValue('InstallLocation') }
            }
        }
    }
}

function Find-OtherInstall {
    <#
    .SYNOPSIS
        The row's reason when a package's app is installed another way and the
        declared engine does not have it, or $null.
    .DESCRIPTION
        The engine is asked only about a package that has evidence against it,
        so a run pays for one `winget list` and not for a probe per package.
        An engine that cannot answer does not clear the evidence.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Package,
        [AllowNull()][AllowEmptyCollection()][object[]]$App,
        [AllowNull()][hashtable]$EngineRoot
    )
    # The list is moving this app to the declared engine right now, and looks
    # after its old copy itself (PackageMove.ps1).
    if ($script:MovingPackage -and $script:MovingPackage -eq $Package.Name) { return $null }
    if ($Package.Installer -eq 'winget' -and @($App | Where-Object { $_.Id -eq $Package.Id }).Count) { return $null }
    $evidence = Get-OtherInstall -Package $Package -App $App -EngineRoot $EngineRoot
    if (-not $evidence -or (Get-PackagePresence -Package $Package).Present -eq $true) { return $null }
    "$($script:OtherInstallPrefix): $evidence. To switch to the $($Package.Installer) copy, uninstall that one first."
}

# Starts the reason of every row for an app installed another way; the result
# table and the summary line recognize the row by it.
$script:OtherInstallPrefix = 'Installed another way'
