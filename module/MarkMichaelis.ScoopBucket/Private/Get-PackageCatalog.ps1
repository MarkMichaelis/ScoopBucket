# The tree the package picker shows (#543), built from the bucket every time.
#
# Nothing here is a maintained list. The tree is derived from what the bucket
# holds right now, so a package or manifest added or removed appears or
# disappears on its own:
#
#   - Top level: the declarative bundles whose script sits at the bucket root
#     (OSBasePackages, ClientBasePackages, ...). A top-level bundle is never
#     also nested under another one, so a group only ever affects its own
#     children -- even where one bundle pulls another in (ClientBasePackages
#     links AIAgents).
#   - Nested: a bundle that is not top-level and that another bundle pulls in,
#     either through a package that links to it (Installer 'scoop', Id
#     'MarkMichaelis/<bundle>') or through the parent manifest's `depends`.
#   - Also available: declarative bundles and bare manifests that no bundle
#     uses go under the top-level group their folder is named after (ai ->
#     AIAgents, client -> ClientBasePackages, ...), in a group of their own.
#     A folder no top-level bundle's name starts with becomes a top-level
#     group itself (admin).
#
# Companions of a package named in $script:PickerCompanionGroups
# (PackageDescriptions.ps1) get a group of their own beside that package,
# instead of a place under it (#695).
#
# A package whose Id names a bare manifest of this bucket ('MarkMichaelis/Tool')
# is an ordinary package: that manifest is how it installs, so the manifest is
# not listed again as an extra.

function ConvertTo-PickerDisplayName {
    # 'OSBasePackages' -> 'OS Base Packages', 'MicrosoftOffice365' -> 'Microsoft
    # Office 365'. A word starts at a capital followed by a lower-case letter
    # (or ending the name), so an acronym such as 'ChatGPT' stays whole.
    # 'PowerShell' is one word, the product's own spelling (#563).
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)
    $Name -creplace '([a-z])(?=[A-Z](?:[a-z]|$))', '$1 ' -creplace '([A-Z]+)([A-Z][a-z])', '$1 $2' -creplace '([A-Za-z])(\d)', '$1 $2' -creplace '\bPower Shell\b', 'PowerShell'
}

function Get-PickerIdentity {
    # One identity per installable thing, shared by every declaration of it:
    # the same Installer and Id in two bundles is one package to the picker.
    # The same key Install-Package -Name '*' de-duplicates on
    # (Resolve-DefaultInstallSet), so the two agree on what a twin is.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Package, [Parameter(Mandatory)][string]$Bundle)
    if ($Package.Id) { "$($Package.Installer)|$($Package.Id)" } else { "$Bundle|$($Package.Name)" }
}

function Get-PickerLinkTarget {
    # The bundle or manifest of THIS bucket a scoop package installs, or $null.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Package)
    if ($Package.Installer -eq 'scoop' -and [string]$Package.Id -match '^MarkMichaelis/(?<target>[^/]+)$') { return $Matches['target'] }
    $null
}

function Get-PackageCatalog {
    <#
    .SYNOPSIS
        Build the picker's tree from the bucket.

    .PARAMETER BucketPath
        The bucket directory.

    .PARAMETER Bundle
        Get-BundlePackages output, when the caller already has it (it takes
        seconds to produce). Loaded here otherwise.

    .OUTPUTS
        PSCustomObject: Roots (group nodes), Bundles (bundle name -> Bundle,
        BundlePath, Packages), Order (bundle names, name order).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BucketPath,
        [object[]]$Bundle
    )

    $bucketFull = (Resolve-Path -LiteralPath $BucketPath).ProviderPath.TrimEnd('\')
    # Get-BundlePackages emits its list as ONE array object: assign it (which
    # unwraps it) rather than piping it, as Install-Package does.
    if (-not $Bundle) { $Bundle = Get-BundlePackages -BucketPath $bucketFull }
    $declarative = foreach ($candidate in $Bundle) { if (@($candidate.Packages).Count -gt 0) { $candidate } }
    $ignoreCase = [System.StringComparer]::OrdinalIgnoreCase
    $folderOf = {
        param([string]$Path)
        $dir = (Split-Path -Parent $Path).TrimEnd('\')
        if ($dir -ieq $bucketFull) { '' } else { $dir.Substring($bucketFull.Length).TrimStart('\') }
    }

    # Every manifest, with the folder it lives in and what it depends on.
    $manifests = [System.Collections.Generic.Dictionary[string, object]]::new($ignoreCase)
    foreach ($file in Get-ChildItem -LiteralPath $bucketFull -Filter '*.json' -File -Recurse -ErrorAction SilentlyContinue) {
        $depends = @()
        $json = $null
        try { $json = Get-Content -Raw -LiteralPath $file.FullName | ConvertFrom-Json } catch { }
        if ($json) { $depends = @($json.depends | Where-Object { $_ }) }
        # The picker's markers (#628) ride in Scoop's comment field, which its
        # schema allows: "##": "picker: personal" marks an item set up for
        # the bucket's owner; "picker: hidden" keeps one out of the list.
        $markers = @()
        if ($json -and $json.PSObject.Properties['##']) {
            foreach ($c in @($json.'##')) { if ([string]$c -match '^\s*picker:\s*(\w+)') { $markers += $Matches[1].ToLowerInvariant() } }
        }
        $manifests[$file.BaseName] = [pscustomobject]@{
            Name = $file.BaseName; Path = $file.FullName; Folder = & $folderOf $file.FullName; Depends = $depends
            Description = if ($json -and $json.description -is [string]) { $json.description } else { '' }
            Personal    = $markers -contains 'personal'
            Hidden      = $markers -contains 'hidden'
            # Whether `scoop uninstall` undoes the install (#697): a manifest
            # with an installer or install script and no uninstaller would only
            # be forgotten, leaving the app or its settings behind.
            Removable   = [bool]($json -and ($json.uninstaller -or -not ($json.installer -or $json.pre_install -or $json.post_install)))
        }
    }

    # Every declarative bundle, loaded once.
    $bundles = [System.Collections.Generic.Dictionary[string, object]]::new($ignoreCase)
    foreach ($b in @($declarative | Sort-Object Bundle)) {
        $packages = @(Get-BundlePackageObjects -BundlePath $b.BundlePath)
        $folder = & $folderOf $b.BundlePath
        $bundles[$b.Bundle] = [pscustomobject]@{
            Bundle     = $b.Bundle
            BundlePath = $b.BundlePath
            Packages   = $packages
            Folder     = $folder
            IsRoot     = $folder -eq ''
            Depends    = @(if ($manifests.ContainsKey($b.Bundle)) { $manifests[$b.Bundle].Depends })
        }
    }

    # A top-level bundle that another top-level bundle installs is shown only
    # inside it (#559: AIAgents inside ClientBasePackages), so toggling the
    # parent changes only its own children -- down a whole chain. A bundle
    # stays on top only when every bundle installing it is one it installs
    # in turn (a cycle), so that no bundle disappears from the tree.
    $rootLinks = @{}       # top-level bundle -> top-level bundles it installs
    $rootLinkedBy = @{}    # top-level bundle -> top-level bundles installing it
    foreach ($b in @($bundles.Values | Where-Object IsRoot)) {
        $rootLinks[$b.Bundle] = [System.Collections.Generic.List[string]]::new()
        $targets = @($b.Packages | ForEach-Object { Get-PickerLinkTarget -Package $_ } | Where-Object { $_ }) + @($b.Depends)
        foreach ($t in $targets) {
            if ($t -ine $b.Bundle -and $bundles.ContainsKey($t) -and $bundles[$t].IsRoot) {
                $rootLinks[$b.Bundle].Add($t)
                if (-not $rootLinkedBy.ContainsKey($t)) { $rootLinkedBy[$t] = [System.Collections.Generic.List[string]]::new() }
                $rootLinkedBy[$t].Add($b.Bundle)
            }
        }
    }
    $reaches = {
        param([string]$From, [string]$To)
        $seenRoots = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        $queue = [System.Collections.Generic.Queue[string]]::new()
        $queue.Enqueue($From)
        while ($queue.Count -gt 0) {
            $cur = $queue.Dequeue()
            if (-not $seenRoots.Add($cur)) { continue }
            foreach ($next in @($rootLinks[$cur])) { if ($next -ieq $To) { return $true }; $queue.Enqueue($next) }
        }
        $false
    }
    $nestedRoots = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    foreach ($t in $rootLinkedBy.Keys) {
        if (@($rootLinkedBy[$t] | Where-Object { -not (& $reaches $t $_) }).Count -gt 0) { [void]$nestedRoots.Add($t) }
    }
    $showsOnTop = { param([string]$Name) $bundles[$Name].IsRoot -and -not $nestedRoots.Contains($Name) }

    # What the bundles use: linked or depended-on bundles, and bare manifests
    # that packages install through.
    $usedBundles   = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    $usedManifests = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    foreach ($b in $bundles.Values) {
        $targets = @($b.Packages | ForEach-Object { Get-PickerLinkTarget -Package $_ } | Where-Object { $_ }) + @($b.Depends)
        foreach ($t in $targets) {
            if ($bundles.ContainsKey($t)) { [void]$usedBundles.Add($t) } else { [void]$usedManifests.Add($t) }
        }
    }

    # A manifest that a package installs is that package wherever it shows up,
    # so checking it in one place cannot install it twice.
    $manifestPackage = [System.Collections.Generic.Dictionary[string, string]]::new($ignoreCase)
    foreach ($b in $bundles.Values) {
        foreach ($p in $b.Packages) {
            $t = Get-PickerLinkTarget -Package $p
            if ($t -and -not $bundles.ContainsKey($t) -and -not $manifestPackage.ContainsKey($t)) {
                $manifestPackage[$t] = Get-PickerIdentity -Package $p -Bundle $b.Bundle
            }
        }
    }

    # Sub-items (#559). A package's Companions and DependsOn are shown under
    # it. A companion is only ever shown there. A dependency stays an item of
    # its group too, unless another bundle lists the same package as an item
    # of its own -- Node.js is AIAgents' dependency but DeveloperBasePackages'
    # item. Every choco package needs Chocolatey, shown as its dependency.
    # One key per thing a package installs: a link to another bundle is keyed
    # by that bundle (two bundles linking it list the same thing).
    function Get-SubItemKey([object]$Package, [string]$Bundle) {
        $target = Get-PickerLinkTarget -Package $Package
        if ($target -and $bundles.ContainsKey($target)) { "bundle|$target" } else { Get-PickerIdentity -Package $Package -Bundle $Bundle }
    }
    # When every bundle declaring a package lists it only as a dependency, the
    # top-level bundles among them keep it as an item and a nested bundle
    # shows it only under what needs it (#563: Node.js is Developer Base's
    # item and AI Agents' dependency, though both need it for something).
    $subNames = @{}      # bundle -> names shown only as sub-items
    $ownedBy = @{}       # identity -> bundles that list it as an item of their own
    $topDependencyOf = @{}   # identity -> top-level bundles that list it only as a dependency
    foreach ($b in $bundles.Values) {
        $companions = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        $dependencies = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        $neededBy = @{}   # name -> the packages of this bundle that DependsOn it
        foreach ($p in $b.Packages) {
            foreach ($c in @($p.Companions)) { if ($c) { [void]$companions.Add($c) } }
            foreach ($d in @($p.DependsOn)) {
                if (-not $d) { continue }
                [void]$dependencies.Add($d)
                if (-not $neededBy.ContainsKey($d)) { $neededBy[$d] = [System.Collections.Generic.List[string]]::new() }
                $neededBy[$d].Add($p.Name)
            }
        }
        $subNames[$b.Bundle] = [pscustomobject]@{ Companions = $companions; Dependencies = $dependencies }
        foreach ($p in $b.Packages) {
            if ($companions.Contains($p.Name)) { continue }
            $id = Get-SubItemKey $p $b.Bundle
            # A package with companions heads its own sub-tree: it is an item
            # of its own wherever something other than its companions needs
            # it. Office is MicrosoftOffice365's item (its CLI shims need it)
            # but in AIAgents only its own companion, the Claude add-in, needs
            # it, so there it shows only under that add-in (#663).
            $ownItem = -not $dependencies.Contains($p.Name) -or (
                @($p.Companions).Count -gt 0 -and
                @($neededBy[$p.Name] | Where-Object { @($p.Companions) -notcontains $_ }).Count -gt 0)
            $map = if ($ownItem) { $ownedBy } elseif (& $showsOnTop $b.Bundle) { $topDependencyOf } else { continue }
            if (-not $map.ContainsKey($id)) { $map[$id] = [System.Collections.Generic.List[string]]::new() }
            $map[$id].Add($b.Bundle)
        }
    }
    # Is a dependency of this bundle shown only under what needs it?
    $isSubItemOnly = {
        param([string]$Id, [string]$Bundle)
        $owners = if ($ownedBy.ContainsKey($Id)) { $ownedBy[$Id] } elseif ($topDependencyOf.ContainsKey($Id)) { $topDependencyOf[$Id] } else { @() }
        $owners -notcontains $Bundle -and @($owners | Where-Object { $_ -ne $Bundle }).Count -gt 0
    }
    $chocoManifest = if ($manifests.ContainsKey('Chocolatey')) { $manifests['Chocolatey'] } else { $null }
    if ($chocoManifest -and @($bundles.Values | ForEach-Object { $_.Packages } | Where-Object { $_.Installer -eq 'choco' }).Count -gt 0) {
        [void]$usedManifests.Add('Chocolatey')
    }

    $groups = [System.Collections.Generic.Dictionary[string, object]]::new($ignoreCase)
    $building = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    function New-PackageNode([object]$Package, [string]$Bundle, [string]$Role, [string[]]$Path) {
        $info = $bundles[$Bundle]
        # A package installed through a bare manifest of this bucket takes
        # that manifest's description and personal flag (#628).
        $own = $null
        if ($Package.Installer -eq 'scoop' -and $Package.Id -match '^MarkMichaelis/(.+)$' -and $manifests.ContainsKey($Matches[1])) { $own = $manifests[$Matches[1]] }
        $node = [pscustomobject]@{
            # Notes are for maintainers, so they are not shown. The picker's
            # own table comes first, then the manifest's description (#645).
            Description = Get-PackageDescription -Name $Package.Name -Fallback $(if ($own) { $own.Description } else { '' })
            Personal = [bool]($own -and $own.Personal)
            Depends = @(if ($own) { $own.Depends })
            Removable = if ($own) { $own.Removable } elseif ($Package.Installer -eq 'custom') { [bool]$Package.CustomUninstallScript } else { $true }
            Kind = 'Package'; Name = $Package.Name; Key = "pkg:$Bundle/$($Package.Name)"
            Bundle = $Bundle; BundlePath = $info.BundlePath
            Identity = Get-PickerIdentity -Package $Package -Bundle $Bundle
            Default = [bool]$Package.Default; Package = $Package; Role = $Role
            Children = [System.Collections.Generic.List[object]]::new()
            # Companions shown in a group beside this package, not under it.
            Grouped = [System.Collections.Generic.List[object]]::new()
        }
        $here = @($Path) + $Package.Name
        $byName = { param($n) $info.Packages | Where-Object { $_.Name -eq $n } | Select-Object -First 1 }
        foreach ($pair in @(@(@($Package.Companions), 'Companion'), @(@($Package.DependsOn), 'Dependency'))) {
            foreach ($n in $pair[0]) {
                $sub = if ($n -and $here -notcontains $n) { & $byName $n }
                if (-not $sub) { continue }
                # Assigned outside an 'if' expression, which would unroll an
                # empty list to $null.
                $place = $node.Children
                if ($pair[1] -eq 'Companion' -and $script:PickerCompanionGroups.ContainsKey($Package.Name)) { $place = $node.Grouped }
                $target = Get-PickerLinkTarget -Package $sub
                if ($target -and $bundles.ContainsKey($target)) {
                    # A sub-item that is another bundle: shown as that bundle
                    # (a copy, so the role is not written onto the shared node).
                    $linked = (Get-NestedNode $target).PSObject.Copy()
                    $linked | Add-Member -NotePropertyName Role -NotePropertyValue $pair[1] -Force
                    $place.Add($linked)
                } else {
                    $place.Add((New-PackageNode $sub $Bundle $pair[1] $here))
                }
            }
        }
        if ($Package.Installer -eq 'choco' -and $chocoManifest) {
            $choco = New-ManifestNode $chocoManifest
            $choco | Add-Member -NotePropertyName Role -NotePropertyValue 'Dependency'
            $node.Children.Add($choco)
        }
        $node
    }
    function New-ManifestNode([object]$Manifest) {
        $identity = if ($manifestPackage.ContainsKey($Manifest.Name)) { $manifestPackage[$Manifest.Name] } else { "manifest|$($Manifest.Name)" }
        [pscustomobject]@{
            Kind = 'Manifest'; Name = $Manifest.Name; Key = "manifest:$($Manifest.Name)"
            Identity = $identity; Default = $false; Folder = $Manifest.Folder
            Description = Get-PackageDescription -Name $Manifest.Name -Fallback $Manifest.Description; Personal = $Manifest.Personal
            Removable = $Manifest.Removable; Depends = @($Manifest.Depends)
        }
    }
    function Get-BundleNode([string]$Name) {
        if ($groups.ContainsKey($Name)) { return $groups[$Name] }
        $info = $bundles[$Name]
        $node = [pscustomobject]@{
            Kind = 'Group'; Name = ConvertTo-PickerDisplayName $Name; Key = "bundle:$Name"
            Bundle = $Name; Children = [System.Collections.Generic.List[object]]::new()
        }
        $groups[$Name] = $node   # before the children, so a link cycle terminates
        [void]$building.Add($Name)
        foreach ($p in $info.Packages) {
            $target = Get-PickerLinkTarget -Package $p
            if ($target -and $bundles.ContainsKey($target)) {
                $sub = $subNames[$Name]
                if ($sub.Companions.Contains($p.Name)) { continue }
                if ($sub.Dependencies.Contains($p.Name) -and (& $isSubItemOnly "bundle|$target" $Name)) { continue }
                # A top-level bundle is shown once, at the top.
                if (-not (& $showsOnTop $target)) { $node.Children.Add((Get-NestedNode $target)) }
                continue
            }
            # A companion is shown only under its package; a dependency only
            # there too when another bundle lists it as an item of its own.
            $sub = $subNames[$Name]
            if ($sub.Companions.Contains($p.Name)) { continue }
            if ($sub.Dependencies.Contains($p.Name) -and (& $isSubItemOnly (Get-SubItemKey $p $Name) $Name)) { continue }
            $item = New-PackageNode $p $Name $null @()
            $node.Children.Add($item)
            if ($item.Grouped.Count -gt 0) {
                $node.Children.Add([pscustomobject]@{
                        Kind = 'Group'; Name = $script:PickerCompanionGroups[$p.Name]; Key = "companions:$Name/$($p.Name)"
                        Bundle = $null; Children = $item.Grouped
                    })
            }
        }
        foreach ($d in $info.Depends) {
            if ($bundles.ContainsKey($d)) { if (-not (& $showsOnTop $d)) { $node.Children.Add((Get-NestedNode $d)) } }
            elseif ($manifests.ContainsKey($d)) { $node.Children.Add((New-ManifestNode $manifests[$d])) }
        }
        [void]$building.Remove($Name)
        $node
    }
    # A bundle shown inside another place: a one-package bundle is shown as
    # that package rather than as a group of one. A bundle still being built
    # (a link cycle) is not complete yet, so it stays a group.
    function Get-NestedNode([string]$Name) {
        $group = Get-BundleNode $Name
        if (-not $building.Contains($Name) -and $group.Children.Count -eq 1 -and $group.Children[0].Kind -ne 'Group') {
            return $group.Children[0]
        }
        $group
    }

    $roots = [System.Collections.Generic.List[object]]::new()
    foreach ($b in @($bundles.Values | Where-Object { & $showsOnTop $_.Bundle } | Sort-Object Bundle)) { $roots.Add((Get-BundleNode $b.Bundle)) }

    $byFolder = [System.Collections.Generic.SortedDictionary[string, object]]::new($ignoreCase)
    $addStandalone = {
        param([string]$Folder, $Node)
        $key = if ($Folder) { $Folder } else { '(bucket root)' }
        if (-not $byFolder.ContainsKey($key)) { $byFolder[$key] = [System.Collections.Generic.List[object]]::new() }
        $byFolder[$key].Add($Node)
    }
    # An unused bundle whose one package the tree already lists is the same
    # checkbox; it is not offered again under "Also available".
    $listed = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    $seenKeys = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    $collect = {
        param($n)
        if (-not $seenKeys.Add($n.Key)) { return }
        if ($n.Kind -ne 'Group' -and $n.Identity) { [void]$listed.Add($n.Identity) }
        foreach ($c in @($n.Children)) { if ($c) { & $collect $c } }
    }
    foreach ($r in $roots) { & $collect $r }
    foreach ($b in $bundles.Values) {
        if ($b.IsRoot -or $usedBundles.Contains($b.Bundle)) { continue }
        $standalone = Get-NestedNode $b.Bundle
        if ($standalone.Kind -ne 'Group' -and $listed.Contains($standalone.Identity)) { continue }
        & $addStandalone $b.Folder $standalone
    }
    foreach ($m in $manifests.Values) {
        if ($m.Hidden) { continue }
        if (-not $bundles.ContainsKey($m.Name) -and -not $usedManifests.Contains($m.Name)) { & $addStandalone $m.Folder (New-ManifestNode $m) }
    }
    # Each folder's unused items join the top-level group named like the
    # folder; a folder no top-level bundle matches becomes a group itself.
    $rootInfo = @($bundles.Values | Where-Object IsRoot)
    $ownGroups = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $byFolder.GetEnumerator()) {
        $items = @($entry.Value | Sort-Object Name)
        $first = ($entry.Key -split '\\')[0]
        # A plain, case-insensitive prefix: a folder name is never a wildcard.
        $match = @($rootInfo | Where-Object { $first -and $_.Bundle.StartsWith($first, [System.StringComparison]::OrdinalIgnoreCase) })
        if ($match.Count -eq 1) {
            $extra = [pscustomobject]@{
                Kind = 'Group'; Name = 'Also available'; Key = "extras:$($match[0].Bundle)"; Bundle = $null
                Children = [System.Collections.Generic.List[object]]::new()
            }
            foreach ($n in $items) { $extra.Children.Add($n) }
            $groups[$match[0].Bundle].Children.Add($extra)
        } else {
            $own = [pscustomobject]@{
                Kind = 'Group'; Name = (Get-Culture).TextInfo.ToTitleCase($entry.Key); Key = "folder:$($entry.Key)"; Bundle = $null
                Children = [System.Collections.Generic.List[object]]::new()
            }
            foreach ($n in $items) { $own.Children.Add($n) }
            $ownGroups.Add($own)
        }
    }
    foreach ($g in @($ownGroups | Sort-Object Name)) { $roots.Add($g) }

    [pscustomobject]@{
        Roots   = $roots.ToArray()
        Bundles = $bundles
        Order   = @($bundles.Keys | Sort-Object)
    }
}
