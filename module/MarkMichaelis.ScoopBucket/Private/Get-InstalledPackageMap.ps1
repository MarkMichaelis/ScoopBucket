# Which of the picker's items are installed (#543), answered with one bulk
# query per engine rather than a probe per package: on a fresh machine almost
# every item is absent, and probing ~80 of them one by one would keep the
# owner waiting a minute or more before the picker appears.
#
# Only custom packages fall back to Get-PackagePresence (their VerifyScript or
# CliCommands), since no engine inventory covers them. A wrong "not
# installed" here costs nothing: the install path probes again and upgrades.
#
# An app installed another way -- Spotify from its own installer where the
# bucket declares the scoop package -- is invisible to the declared engine,
# but Get-OtherInstall finds it, with the check the install itself makes
# (#699). It maps to 'Elsewhere' (#625): the picker shows it installed and does
# not let it be checked.

function Get-InstalledPackageMap {
    <#
    .SYNOPSIS
        Map each picker item's identity to $true / $false / $null (unknown),
        or 'Elsewhere' when it is installed another way (#625).
    .PARAMETER Catalog
        Get-PackageCatalog output.
    .PARAMETER Detail
        A hashtable to fill, identity -> @{ UpdateAvailable; Installed;
        Available; Move }. UpdateAvailable is $true, $false, or $null when
        nothing can say. Move (Get-PackageMoveSource) is there for an
        'Elsewhere' app only.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][object]$Catalog, [hashtable]$Detail = @{})

    $WhatIfPreference = $false   # only reads; see Get-PackagePresence

    # One sample node per identity.
    $nodes = @{}
    $seen = [System.Collections.Generic.HashSet[string]]::new()
    $walk = {
        param($list)
        foreach ($n in $list) {
            if ($n.Kind -eq 'Group') {
                if ($seen.Add($n.Key)) { & $walk $n.Children }
            } else {
                if (-not $nodes.ContainsKey($n.Identity)) { $nodes[$n.Identity] = $n }
                # A package's sub-items (#559) are items too.
                if ($seen.Add($n.Key)) { & $walk @(Get-PickerSubItems -Node $n) }
            }
        }
    }
    & $walk $Catalog.Roots

    $installerOf = { param($n) if ($n.Kind -eq 'Manifest') { 'scoop' } else { ($n.Identity -split '\|', 2)[0] } }
    $wanted = @($nodes.Values | ForEach-Object { & $installerOf $_ } | Sort-Object -Unique)

    $index = @{}
    # winget is always asked: its list is also the inventory of apps
    # installed another way (#625).
    $bulk = @(@('winget') + @($wanted | Where-Object { $_ -in 'choco', 'dotnetTool', 'scoop', 'npmGlobal' }))
    if ($bulk) { try { $index = Get-PackageUpdateIndex -Installers $bulk } catch { Write-Verbose "Get-InstalledPackageMap: $($_.Exception.Message)" } }
    $scoopApps = $null
    if ('scoop' -in $wanted -and (Get-Command scoop -ErrorAction SilentlyContinue)) {
        try { $scoopApps = @(Get-ScoopInstalledAppName) } catch { $scoopApps = $null }
    }
    $npmList = $null
    if ('npmGlobal' -in $wanted -and (Get-Command npm.cmd -ErrorAction SilentlyContinue)) {
        try { $npmList = & npm.cmd list -g --depth=0 2>$null | Out-String } catch { $npmList = $null }
    }

    $map = @{}
    foreach ($id in $nodes.Keys) {
        $n = $nodes[$id]
        $installer = & $installerOf $n
        $map[$id] = switch ($installer) {
            { $_ -in 'winget', 'choco', 'dotnetTool' } {
                if (-not $index.ContainsKey($installer)) { $false; break }   # engine absent: nothing installed by it
                (Resolve-PackageVersionInfo -Package $n.Package -Index $index).Present
            }
            'scoop' {
                # Chocolatey may have been installed outside scoop (older
                # bootstraps did, #559): choco.exe on PATH is what counts, not
                # the module's always-present `choco` wrapper function (#624).
                if ($n.Kind -eq 'Manifest' -and $n.Name -eq 'Chocolatey') { Test-ChocolateyAvailable; break }
                if ($null -eq $scoopApps) { $null; break }
                $app = if ($n.Kind -eq 'Manifest') { $n.Name } else { ($n.Package.Id -split '/')[-1] }
                $scoopApps -contains $app
            }
            'npmGlobal' {
                if ($null -eq $npmList) { $false; break }
                $npmList -match "(?im)^\S+\s+$([regex]::Escape($n.Package.Id))@"
            }
            default { (Get-PackagePresence -Package $n.Package).Present }
        }
    }

    # Installed another way (#625, #699).
    $chocoRecords = $null
    $apps = @(Get-InstalledAppRow -Index $index)
    $engineRoots = $null
    try { $engineRoots = Get-EngineRootMap } catch { Write-Verbose "Get-InstalledPackageMap: $($_.Exception.Message)" }
    foreach ($id in @($map.Keys)) {
        $n = $nodes[$id]
        if ($map[$id] -eq $true -or $n.Kind -eq 'Manifest' -or -not $n.Name) { continue }
        if (-not (Get-OtherInstall -Package $n.Package -App $apps -EngineRoot $engineRoots)) { continue }
        # The bulk list can miss a Store app that a query for its id finds.
        $map[$id] = if ((Get-PackagePresence -Package $n.Package).Present -eq $true) { $true } else { 'Elsewhere' }
        if ($map[$id] -is [string]) {
            if ($null -eq $chocoRecords) { $chocoRecords = Get-ChocoRecordMap -Index $index }
            $Detail[$id] = @{ Move = Get-PackageMoveSource -Package $n.Package -App $apps -EngineRoot $engineRoots -ChocoRecord $chocoRecords }
        }
    }

    # Which installed apps have a newer version.
    foreach ($id in @($map.Keys)) {
        if ($map[$id] -isnot [bool] -or -not $map[$id]) { continue }
        $n = $nodes[$id]
        # A manifest of this bucket versions its script, not an app.
        if ($n.Kind -eq 'Manifest' -or $n.Package.CustomInstallScript -or (Get-PickerLinkTarget -Package $n.Package)) { continue }
        $info = Resolve-PackageVersionInfo -Package $n.Package -Index $index
        # An update the package's declaration holds back is never applied. For
        # a Store app winget knows no newer version, so its silence says nothing.
        $newer = if ($n.Package.HoldUpgrade -or -not $info.Present) { $null }
                 elseif (-not $info.UpdateAvailable -and [string]$n.Package.Source -eq 'msstore') { $null }
                 elseif (-not $info.UpdateAvailable -and $index['Unsure'] -and
                     ($index['Unsure'][[string]$n.Package.Installer] -or $index['Unsure']["$($n.Package.Installer)|$(($n.Package.Id -split '/')[-1])"])) { $null }
                 else { $info.UpdateAvailable }
        $Detail[$id] = @{ UpdateAvailable = $newer; Installed = $info.Installed; Available = $info.Available }
    }

    # A custom package with nothing of its own to check that only holds its
    # companions together (MCP Server Configuration, #721) is installed when
    # one of them is. Without this it looked new on every run.
    foreach ($id in @($map.Keys)) {
        $n = $nodes[$id]
        if ($null -ne $map[$id] -or (& $installerOf $n) -in 'winget', 'scoop', 'choco', 'npmGlobal', 'dotnetTool') { continue }
        foreach ($c in (Get-PickerSubItems -Node $n)) {
            if ($c.Role -eq 'Companion' -and $c.PSObject.Properties['Identity'] -and $map[$c.Identity] -eq $true) { $map[$id] = $true; break }
        }
    }
    $map
}
