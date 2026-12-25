# The hierarchical package picker (#543): `Install-Package` with no arguments.
#
# Everything except Show-PackagePicker's console loop and Write-PickerScreen is pure -- state in,
# state or text out -- so the tree, the boxes, the keys and the plan are
# tested without a console.
#
# Boxes. An installed item never looks like a new install:
#   [ ]  not installed, not checked          [x]  checked: will be installed, or
#   [*]  installed, will be upgraded              is installed and looked at again
#   [=]  installed, left as it is            [>]  will move to the bucket's installer
#   [!]  not checked, but something checked needs it (DependsOn/Companions)
#   [~]  a group with some of its items installed or checked
#   [R]  installed, will be uninstalled (#697)
#   no box: installed another way, and this list cannot change it
#
# [*] means that a newer version is known (#727). An installed app with none
# says (latest); one that an engine cannot answer for says nothing.
#
# An app that something else installed (#625) is never checked. Space marks it
# to be moved to the installer the bucket declares (#727, PackageMove.ps1).
# Like R, that is one app at a time: no group step or shortcut key does it.
#
# A group counts an item as done when it is installed or checked (#695): all
# done is [x], or [=] when every item is installed and none is checked.
#
# Unchecking an installed item leaves it alone. Only R marks one for removal
# (#697), one app at a time, and the review lists the removals by name before
# anything is uninstalled. An item is never both marked and checked: whatever
# checks a marked item, or needs it, takes the mark off.

function Get-PickerLeaves {
    # The items under a node, one per identity, guarding against link cycles.
    param([Parameter(Mandatory)][object]$Node)
    $ids = [System.Collections.Generic.List[object]]::new()
    # Identities compare without case, as Install-Package -Name '*' compares them.
    $seenIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $seenGroups = [System.Collections.Generic.HashSet[string]]::new()
    $walk = {
        param($n)
        if ($n.Kind -eq 'Group') {
            if ($seenGroups.Add($n.Key)) { foreach ($c in $n.Children) { & $walk $c } }
        } elseif ($seenIds.Add($n.Identity)) {
            $ids.Add($n)
            foreach ($c in (Get-PickerSubItems -Node $n)) { & $walk $c }
        }
    }
    & $walk $Node
    # Emitted one by one (no leading comma), so @(Get-PickerLeaves ...) is the
    # list of leaves rather than a list holding the list.
    $ids.ToArray()
}

function Get-PickerSubItems {
    # A package's sub-items (#559): its companions and dependencies, and
    # Chocolatey under a choco package. Groups keep their own Children.
    param([Parameter(Mandatory)][object]$Node)
    if ($Node.Kind -ne 'Group' -and $Node.PSObject.Properties['Children'] -and $Node.Children) { $Node.Children.ToArray() }
}

function Test-PickerOpenable {
    # A row that unfolds: a group, or a package with sub-items.
    param([Parameter(Mandatory)][object]$Node)
    $Node.Kind -eq 'Group' -or @(Get-PickerSubItems -Node $Node).Count -gt 0
}

function Get-PickerRowChildren {
    param([Parameter(Mandatory)][object]$Node)
    if ($Node.Kind -eq 'Group') { $Node.Children.ToArray() } else { Get-PickerSubItems -Node $Node }
}

function Get-PickerItemName {
    # An item's name. One the list hides (#709) has no leaf, so it is named by
    # the bundle that installs it.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    if ($State.Leaves.ContainsKey($Identity)) { return $State.Leaves[$Identity].Name }
    if ($State.Owner.ContainsKey($Identity)) { return $State.Owner[$Identity].Name }
    ($Identity -split '\|', 2)[-1]
}

function Get-PickerShownLeaves {
    # The items under a node that a filter shows -- the same rule as
    # Get-PickerRows: an item whose name matches, or anything inside a group
    # whose name matches.
    param([Parameter(Mandatory)][object]$Node, [Parameter(Mandatory)][string]$Filter)
    $shown = [System.Collections.Generic.List[object]]::new()
    $seenIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $seenGroups = [System.Collections.Generic.HashSet[string]]::new()
    $walk = {
        param($n, [bool]$all)
        if ($n.Kind -eq 'Group') {
            if (-not $seenGroups.Add($n.Key)) { return }
            $inside = $all -or $n.Name -like "*$Filter*"
            foreach ($c in $n.Children) { & $walk $c $inside }
        } else {
            $hit = $all -or $n.Name -like "*$Filter*"
            if ($hit -and $seenIds.Add($n.Identity)) { $shown.Add($n) }
            foreach ($c in (Get-PickerSubItems -Node $n)) { & $walk $c $hit }
        }
    }
    & $walk $Node $false
    $shown.ToArray()
}

function Get-PickerOfferedCatalog {
    # The catalog without the items this PC cannot use and the prerequisites
    # that need no row (PackageDescriptions.ps1, #709). A group left empty goes
    # too. Returns a copy; the caller's catalog is not changed.
    #   - An item set up for the bucket's owner, on a PC without $env:Data
    #     (#649): it reads from that folder, so it cannot work there. An
    #     installed one stays, so nothing installed vanishes from the list.
    #   - An item for a program that is not on this PC (#701), installed or
    #     not: once McAfee is gone, its removal tool has nothing left to do.
    param([Parameter(Mandatory)][object]$Catalog, [hashtable]$Installed = @{})
    $copies = [System.Collections.Generic.Dictionary[object, object]]::new([System.Collections.Generic.ReferenceEqualityComparer]::Instance)
    $copy = {
        param($n)
        if ($copies.ContainsKey($n)) { return $copies[$n] }
        if ($n.Kind -ne 'Group' -and $script:PickerHiddenPackages -contains $n.Name) { return $null }
        if ($n.Kind -ne 'Group' -and -not (Test-PackageTargetPresent -Name $n.Name)) { return $null }
        if (-not $env:Data -and $n.Kind -ne 'Group' -and $n.PSObject.Properties['Personal'] -and $n.Personal -and
            -not ($Installed.ContainsKey($n.Identity) -and $Installed[$n.Identity])) { return $null }
        $clone = $n.PSObject.Copy()
        $copies[$n] = $clone   # before the children, so a link cycle terminates
        if ($n.PSObject.Properties['Children'] -and $null -ne $n.Children) {
            $kept = [System.Collections.Generic.List[object]]::new()
            foreach ($c in $n.Children) {
                if ($n.Kind -ne 'Group' -and $script:PickerItemOnlyPackages -contains $c.Name) { continue }
                $cc = & $copy $c
                if ($null -ne $cc -and -not ($cc.Kind -eq 'Group' -and $cc.Children.Count -eq 0 -and $c.Children.Count -gt 0)) { $kept.Add($cc) }
            }
            $clone.Children = $kept
        }
        $clone
    }
    $roots = foreach ($r in $Catalog.Roots) {
        $rc = & $copy $r
        if ($null -ne $rc -and -not ($rc.Kind -eq 'Group' -and $rc.Children.Count -eq 0 -and $r.Children.Count -gt 0)) { $rc }
    }
    $result = $Catalog.PSObject.Copy()
    $result.Roots = @($roots)
    $result
}

function Get-PickerAlsoIn {
    <#
    .SYNOPSIS
        For each row of an app that is listed in several places (#705): the
        names of the other places. Row path -> names, the least nested first.
    .DESCRIPTION
        All rows of an app are one checkbox, whichever row is changed. A place
        is named by the first group or package at which its path leaves this
        row's: 'Developer Base Packages' from another top-level group, 'Codex
        CLI' from a neighbour in the same one.
    #>
    [OutputType([hashtable])]
    param([Parameter(Mandatory)][object]$Catalog)
    $places = @{}   # identity -> its rows; a hashtable ignores case, as identities do
    $walk = {
        # The paths Get-PickerRows builds, with everything open.
        param($nodes, [string]$parent, [object[]]$above)
        foreach ($n in $nodes) {
            $path = "$parent/$($n.Key)"
            if ($n.Kind -ne 'Group') {
                if (-not $places.ContainsKey($n.Identity)) { $places[$n.Identity] = [System.Collections.Generic.List[object]]::new() }
                $places[$n.Identity].Add([pscustomobject]@{ Path = $path; Above = $above })
            }
            if ($above.Key -notcontains $n.Key) { & $walk @(Get-PickerRowChildren -Node $n) $path (@($above) + $n) }
        }
    }
    & $walk $Catalog.Roots '' @()
    $alsoIn = @{}
    foreach ($rows in $places.Values) {
        if ($rows.Count -lt 2) { continue }
        foreach ($row in $rows) {
            $names = @(foreach ($other in ($rows | Sort-Object { $_.Above.Count } -Stable)) {
                    $i = 0
                    while ($i -lt $other.Above.Count -and $i -lt $row.Above.Count -and $other.Above[$i].Key -eq $row.Above[$i].Key) { $i++ }
                    if ($i -lt $other.Above.Count) { $other.Above[$i].Name }
                    # Listed beside a package this row is somewhere under.
                    elseif ($i -lt $row.Above.Count) { $other.Above[-1].Name }
                }) | Select-Object -Unique
            if ($names) { $alsoIn[$row.Path] = @($names) }
        }
    }
    $alsoIn
}

function New-PickerState {
    <#
    .SYNOPSIS
        Picker state over a catalog. On a new machine it starts from the
        default set plus what is installed; once the picker has installed
        here before (-Rerun), or most of the default set is installed, it
        starts from what is installed only (#645).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Catalog,
        [hashtable]$Installed = @{},
        # Get-InstalledPackageMap's -Detail: newer versions and possible moves.
        [hashtable]$Detail = @{},
        [bool]$Rerun = $false
    )

    # What this PC cannot use is not offered (#649, #701). A hidden item is
    # never installed as a companion either: it counts as an unchecked
    # companion, which installing its package leaves out (#559).
    $hidden = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $whole = $Catalog
    $Catalog = Get-PickerOfferedCatalog -Catalog $Catalog -Installed $Installed
    $kept = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($root in $Catalog.Roots) { foreach ($leaf in (Get-PickerLeaves -Node $root)) { [void]$kept.Add($leaf.Identity) } }
    foreach ($root in $whole.Roots) { foreach ($leaf in (Get-PickerLeaves -Node $root)) { if (-not $kept.Contains($leaf.Identity)) { [void]$hidden.Add($leaf.Identity) } } }

    # One leaf per identity. A package's own node wins over a manifest node for
    # the same thing, so labels and details describe the package.
    $leaves = @{}
    foreach ($root in $Catalog.Roots) {
        foreach ($leaf in (Get-PickerLeaves -Node $root)) {
            $existing = $leaves[$leaf.Identity]
            if (-not $existing -or ($existing.Kind -eq 'Manifest' -and $leaf.Kind -eq 'Package')) { $leaves[$leaf.Identity] = $leaf }
        }
    }

    $ignoreCase = [System.StringComparer]::OrdinalIgnoreCase
    # A package is a default if any declaration of it says so.
    $defaults = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    $always = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    $owner = @{}
    foreach ($name in $Catalog.Order) {
        $info = $Catalog.Bundles[$name]
        foreach ($p in $info.Packages) {
            # A link to another bundle is that bundle's packages, not a package.
            # A scoop package installed through a bare manifest of this bucket
            # ('MarkMichaelis/ClaudeCode') is an ordinary package.
            $target = Get-PickerLinkTarget -Package $p
            if ($target -and $Catalog.Bundles.ContainsKey($target)) { continue }
            $id = Get-PickerIdentity -Package $p -Bundle $name
            if ($p.Default -and $leaves.ContainsKey($id)) { [void]$defaults.Add($id) }
            if ($p.Required -and $leaves.ContainsKey($id)) { [void]$always.Add($id) }
            # The first bundle (name order, as Install-Package -Name '*' walks
            # them) installs a package several bundles declare.
            if (-not $owner.ContainsKey($id)) { $owner[$id] = [pscustomobject]@{ Bundle = $name; BundlePath = $info.BundlePath; Name = $p.Name } }
        }
    }

    # Where else each row's app is listed (one app, one checkbox).
    $alsoIn = Get-PickerAlsoIn -Catalog $Catalog

    # Each package's companions (#559), and the Chocolatey item every choco
    # package needs.
    $companions = @{}
    $chocoId = $null
    foreach ($leaf in $leaves.Values) {
        if ($leaf.Kind -eq 'Manifest' -and $leaf.Name -eq 'Chocolatey') { $chocoId = $leaf.Identity }
    }
    $seenNodes = [System.Collections.Generic.HashSet[string]]::new()
    $walkNodes = {
        param($n)
        if ($n.Kind -eq 'Group') { if ($seenNodes.Add($n.Key)) { foreach ($c in $n.Children) { & $walkNodes $c } }; return }
        foreach ($c in (Get-PickerSubItems -Node $n)) {
            if ($c.Role -eq 'Companion' -and $c.PSObject.Properties['Identity'] -and $c.Identity) {
                if (-not $companions.ContainsKey($n.Identity)) { $companions[$n.Identity] = [System.Collections.Generic.HashSet[string]]::new($ignoreCase) }
                [void]$companions[$n.Identity].Add($c.Identity)
            }
            & $walkNodes $c
        }
        # Companions shown in a group beside the package (#695) still go with it.
        if ($n.PSObject.Properties['Grouped']) {
            foreach ($c in $n.Grouped) {
                if (-not ($c.PSObject.Properties['Identity'] -and $c.Identity)) { continue }
                if (-not $companions.ContainsKey($n.Identity)) { $companions[$n.Identity] = [System.Collections.Generic.HashSet[string]]::new($ignoreCase) }
                [void]$companions[$n.Identity].Add($c.Identity)
            }
        }
    }
    foreach ($root in $Catalog.Roots) { & $walkNodes $root }
    # The other direction: the packages each companion accompanies.
    $companionOf = @{}
    foreach ($accompanied in $companions.Keys) {
        foreach ($id in $companions[$accompanied]) {
            if (-not $companionOf.ContainsKey($id)) { $companionOf[$id] = [System.Collections.Generic.List[string]]::new() }
            $companionOf[$id].Add($accompanied)
        }
    }

    # Items set up for the bucket's owner (#628): drawn in their own color,
    # toggled together with m. Where $env:Data -- the owner's synced folder
    # they read from -- is not set, only installed ones are left (#649), and
    # they stay off.
    $personal = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    foreach ($leaf in $leaves.Values) {
        if ($leaf.PSObject.Properties['Personal'] -and $leaf.Personal) { [void]$personal.Add($leaf.Identity) }
    }

    $state = [pscustomobject]@{
        Catalog     = $Catalog
        Personal    = $personal
        Hidden      = $hidden
        HasData     = [bool]$env:Data
        Always      = $always
        Companions  = $companions
        CompanionOf = $companionOf
        ChocoId     = $chocoId
        Installed   = $Installed
        Detail      = $Detail
        Leaves      = $leaves
        Defaults    = $defaults
        Owner       = $owner
        Selected    = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        Required    = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        Removed     = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        Moved       = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        # Why the last key did not do what it says, shown until the next key.
        Message     = ''
        Expanded    = [System.Collections.Generic.HashSet[string]]::new()
        Cursor      = 0
        Top         = 0
        ReviewTop   = 0
        ReviewOpened = [DateTime]::MinValue
        Cycle       = $null
        AlsoIn      = $alsoIn
        Filter      = ''
        Mode        = 'Tree'
        ShowDetails = $true
    }
    # The list opens one level deep (#625): each top-level group shows its
    # items, and anything below them stays folded until opened.
    foreach ($root in $Catalog.Roots) {
        if (Test-PickerOpenable -Node $root) { [void]$state.Expanded.Add("/$($root.Key)") }
    }
    # A second run offers upgrades of what is there, not the default set
    # again: the owner unchecked some defaults the first time (#645).
    $installedDefaults = @($defaults | Where-Object { Test-PickerInstalled -State $state -Identity $_ }).Count
    $start = if ($Rerun -or ($defaults.Count -gt 0 -and $installedDefaults * 2 -ge $defaults.Count)) { 'Installed' } else { 'Defaults' }
    Set-PickerSelection -State $state -Mode $start
    $state
}

function Test-PickerCompanionDefault {
    # Not a companion, or a companion of a package that is on by default.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    if (-not $State.CompanionOf.ContainsKey($Identity)) { return $true }
    [bool](@($State.CompanionOf[$Identity] | Where-Object { $State.Defaults.Contains($_) -or $State.Always.Contains($_) }).Count)
}

function Test-PickerInstalled {
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $State.Installed.ContainsKey($Identity) -and $State.Installed[$Identity] -eq $true
}

function Test-PickerInstalledElsewhere {
    # Installed, but not by the engine the bucket declares (#625): Spotify
    # from its own installer where the bucket declares the scoop package.
    # Shown as installed and never checked: an app is not installed twice (#699).
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    # -is [string] first: $true -eq 'Elsewhere' is true in PowerShell.
    $State.Installed.ContainsKey($Identity) -and $State.Installed[$Identity] -is [string] -and $State.Installed[$Identity] -eq 'Elsewhere'
}

function Get-PickerUpdate {
    # Whether an installed app has a newer version: $true, $false, or $null
    # when nothing can say (#727).
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    if ((Test-PickerInstalled -State $State -Identity $Identity) -and $State.Detail[$Identity]) { $State.Detail[$Identity].UpdateAvailable }
}

function Get-PickerMove {
    # Where an app installed another way came from, and whether the list can
    # move it (Get-PackageMoveSource), or $null.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    if ((Test-PickerInstalledElsewhere -State $State -Identity $Identity) -and $State.Detail[$Identity]) { $State.Detail[$Identity].Move }
}

function Get-PickerElsewhereReason {
    # What the list can do about an app that the engine the bucket declares did
    # not install (#705, #727). For the lines at the bottom.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $leaf = $State.Leaves[$Identity]
    $by = Get-EngineDisplayName $(if ($leaf.Kind -eq 'Manifest') { 'scoop' } else { [string]$leaf.Package.Installer })
    $move = Get-PickerMove -State $State -Identity $Identity
    if (-not $move) { return "Not installed by $by, so this list cannot update or remove it." }
    $from = "Installed by $($move.From), not by $by."
    if (-not $move.CanMove) { return "$from $($move.Why)" }
    if ($State.Moved.Contains($Identity)) { return "$from It will move to $by." }
    "$from Space moves it to $by, which then keeps it up to date."
}

function Get-PickerMoveNote {
    # What the review says under an app that will move, a line each.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $package = $State.Leaves[$Identity].Package
    $move = Get-PickerMove -State $State -Identity $Identity
    $by = Get-EngineDisplayName $package.Installer
    if (Test-MoveOverTheTop -Package $package -Source $move) {
        "From $($move.From) to ${by}."
        'Installed over the copy that is here.'
    } else {
        "From $($move.From) to ${by}."
        'The old copy is uninstalled first; its settings may go.'
    }
}

function Test-PickerLocked {
    # A personal item on a PC without $env:Data (#649): it reads from that
    # folder, so it can never be checked there. Only an installed one is in
    # the list at all, shown as [=].
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    -not $State.HasData -and $State.Personal.Contains($Identity)
}

function Get-PickerAlways {
    # The Required items this run handles: every one of them (#559), unless the
    # owner only uninstalls or moves apps. Then one that is installed is left as it is:
    # removing an app must not update Git (#697).
    param([Parameter(Mandatory)][object]$State)
    $onlyRemoves = $State.Removed.Count + $State.Moved.Count -gt 0 -and $State.Selected.Count -eq 0
    foreach ($id in $State.Always) {
        if (-not ($onlyRemoves -and (Test-PickerInstalled -State $State -Identity $id))) { $id }
    }
}

function Update-PickerRequired {
    # What the checked packages pull in (DependsOn / Companions), per the
    # bundle that installs each of them.
    param([Parameter(Mandatory)][object]$State)
    # Every way of checking an item ends here, so this one guard keeps a
    # locked item unchecked: Space on it, a group, its package, m or a (#649).
    foreach ($id in @($State.Personal)) { if (Test-PickerLocked -State $State -Identity $id) { [void]$State.Selected.Remove($id) } }
    # An app installed another way is kept unchecked the same way (#699).
    foreach ($id in @($State.Selected)) { if (Test-PickerInstalledElsewhere -State $State -Identity $id) { [void]$State.Selected.Remove($id) } }
    $State.Required.Clear()
    $always = @(Get-PickerAlways -State $State)
    foreach ($id in $always) { if (-not $State.Selected.Contains($id)) { [void]$State.Required.Add($id) } }
    foreach ($name in $State.Catalog.Order) {
        $info = $State.Catalog.Bundles[$name]
        $names = @(foreach ($id in @($State.Selected) + @($State.Moved) + $always) {
                $o = $State.Owner[$id]
                if ($o -and $o.Bundle -eq $name) { $o.Name }
            })
        if ($names.Count -eq 0) { continue }
        try {
            # Resolve-PackageOrder emits its list as ONE array object; assign
            # before iterating. An unchecked companion is left out (#559).
            $skip = @(Get-PickerSkippedCompanions -State $State -Bundle $name)
            $closure = Resolve-PackageOrder -Packages $info.Packages -Name $names -Skip $skip
        } catch {
            continue   # an unplannable bundle is reported when it is installed
        }
        foreach ($p in $closure) { Add-PickerRequired -State $State -Package $p -Bundle $name }
    }
    # Something checked may need an app installed another way; it is here (#699).
    foreach ($id in @($State.Required)) { if (Test-PickerInstalledElsewhere -State $State -Identity $id) { [void]$State.Required.Remove($id) } }
    # Every choco package needs Chocolatey.
    if ($State.ChocoId -and -not $State.Selected.Contains($State.ChocoId)) {
        foreach ($id in @($State.Selected) + @($State.Moved) + @($State.Required)) {
            $leaf = $State.Leaves[$id]
            if ($leaf -and $leaf.Kind -eq 'Package' -and $leaf.Package.Installer -eq 'choco') { [void]$State.Required.Add($State.ChocoId); break }
        }
    }
    # Every change to the checks ends here, so an item is never installed and
    # uninstalled in one run (#697).
    $stays = @(foreach ($id in @($State.Removed)) {
        if ($State.Selected.Contains($id)) { [void]$State.Removed.Remove($id) }
        elseif (Test-PickerNeeded -State $State -Identity $id) {
            [void]$State.Removed.Remove($id)
            $State.Leaves[$id].Name
        }
    })
    if ($stays) { $State.Message = "Not removing $($stays -join ', '): something you checked needs it." }
}

function Test-PickerNeeded {
    # Will this run install the item for something checked? Required covers
    # what packages declare. Scoop itself also installs what a manifest lists
    # under "depends" (SshOwnerAccess: OpenSSHServer).
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $queue = [System.Collections.Generic.Queue[string]]::new()
    $queue.Enqueue($Identity)
    while ($queue.Count -gt 0) {
        $id = $queue.Dequeue()
        if (-not $seen.Add($id)) { continue }
        if ($State.Required.Contains($id) -or ($id -ne $Identity -and ($State.Selected.Contains($id) -or $State.Moved.Contains($id)))) { return $true }
        foreach ($by in (Get-PickerManifestDependents -State $State -Identity $id)) { $queue.Enqueue($by) }
    }
    $false
}

function Get-PickerManifestDependents {
    # The items whose manifest lists this one under "depends".
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $leaf = $State.Leaves[$Identity]
    $name = if ($leaf.Kind -eq 'Manifest') { $leaf.Name } else { Get-PickerLinkTarget -Package $leaf.Package }
    if (-not $name) { return }
    # A dependency can name its bucket: 'MarkMichaelis/OpenSSHServer'.
    foreach ($other in $State.Leaves.Values) {
        if (@($other.Depends | Where-Object { $_ -and ($_ -split '/')[-1] -eq $name }).Count -gt 0) { $other.Identity }
    }
}

function Get-PickerDependents {
    # The items that declare a dependency on this one, in any bundle.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $found = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $State.Catalog.Order) {
        $packages = $State.Catalog.Bundles[$name].Packages
        $names = @($packages | Where-Object { (Get-PickerIdentity -Package $_ -Bundle $name) -eq $Identity } | ForEach-Object { $_.Name })
        if ($names.Count -eq 0) { continue }
        foreach ($p in $packages) {
            if (@($p.DependsOn | Where-Object { $names -contains $_ }).Count -gt 0) { [void]$found.Add((Get-PickerIdentity -Package $p -Bundle $name)) }
        }
    }
    foreach ($by in (Get-PickerManifestDependents -State $State -Identity $Identity)) { [void]$found.Add($by) }
    @($found | Where-Object { $State.Leaves.ContainsKey($_) -or $State.Hidden.Contains($_) } | Sort-Object)
}

function Get-PickerRemovalBlock {
    # Why R cannot mark this item for removal (#697), or '' when it can. What
    # the checked items need is a separate question: see Switch-PickerRemoval.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    if ($Node.Kind -eq 'Group') { return 'R removes one app at a time, not a group.' }
    $name = $Node.Name
    if (Test-PickerInstalledElsewhere -State $State -Identity $Node.Identity) { return "${name}: remove it in Windows Settings, not here." }
    if (-not (Test-PickerInstalled -State $State -Identity $Node.Identity)) { return "$name is not installed." }
    if ($State.Always.Contains($Node.Identity)) { return "$name is required, so it cannot be removed here." }
    if (-not $State.Leaves[$Node.Identity].Removable) { return "$name has no uninstaller, so it cannot be removed here." }
    ''
}

function Switch-PickerRemoval {
    # R (#697): mark an installed item for removal, or put a marked one back
    # to [=]. Its companions are unchecked with it, as Space does, but stay
    # installed: only what the owner marks is uninstalled.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    if ($Node.Kind -ne 'Group' -and $State.Removed.Remove($Node.Identity)) { Update-PickerRequired -State $State; return }
    $State.Message = Get-PickerRemovalBlock -State $State -Node $Node
    if ($State.Message) { return }
    $id = $Node.Identity
    $before = @($State.Selected)
    [void]$State.Selected.Remove($id)
    if ($State.Companions.ContainsKey($id)) { foreach ($c in $State.Companions[$id]) { [void]$State.Selected.Remove($c) } }
    Update-PickerRequired -State $State
    if (Test-PickerNeeded -State $State -Identity $id) {
        foreach ($b in $before) { [void]$State.Selected.Add($b) }
        Update-PickerRequired -State $State
        $by = @(Get-PickerDependents -State $State -Identity $id | Where-Object { $State.Selected.Contains($_) -or $State.Moved.Contains($_) } | ForEach-Object { $State.Leaves[$_].Name })
        $State.Message = "Uncheck $(if ($by) { $by -join ', ' } else { 'what needs it' }) first: it needs $($Node.Name)."
        return
    }
    [void]$State.Removed.Add($id)
    Update-PickerRequired -State $State   # the first mark changes what else runs
}

function Get-PickerRemovalNotes {
    # What the review warns about under a removal: apps that stay installed but
    # need it, and what else stops working.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Identity)
    $by = @(Get-PickerDependents -State $State -Identity $Identity | Where-Object {
            -not $State.Removed.Contains($_) -and
            ((Test-PickerInstalled -State $State -Identity $_) -or (Test-PickerInstalledElsewhere -State $State -Identity $_))
        } | ForEach-Object { Get-PickerItemName -State $State -Identity $_ })
    # A line each, so a long list is never cut at the window's edge.
    foreach ($name in $by) { "Still needed by $name, which stays installed." }
    $warning = $script:PickerRemovalWarnings[$State.Leaves[$Identity].Name]
    if ($warning) { $warning }
}

function Get-PickerSkippedCompanions {
    # The companions in one bundle that are not checked: installing their
    # package leaves them out (#559).
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][string]$Bundle)
    $ignoreCase = [System.StringComparer]::OrdinalIgnoreCase
    # What the checked packages of this bundle need through DependsOn is
    # never skipped, even when it is also some package's unchecked companion.
    $info = $State.Catalog.Bundles[$Bundle]
    $needed = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    if ($info) {
        $byName = @{}
        foreach ($p in $info.Packages) { if (-not $byName.ContainsKey($p.Name)) { $byName[$p.Name] = $p } }
        $queue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($id in @($State.Selected) + @($State.Moved) + @($State.Always)) {
            $o = $State.Owner[$id]
            if ($o -and $o.Bundle -eq $Bundle) { $queue.Enqueue($o.Name) }
        }
        $seen = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
        while ($queue.Count -gt 0) {
            $n = $queue.Dequeue()
            if (-not $seen.Add($n) -or -not $byName.ContainsKey($n)) { continue }
            foreach ($d in @($byName[$n].DependsOn)) { if ($d) { [void]$needed.Add($d); $queue.Enqueue($d) } }
        }
    }
    $names = [System.Collections.Generic.HashSet[string]]::new($ignoreCase)
    # An item hidden from the list (#649) is never checked, so it is left out
    # too, unless a checked package needs it through DependsOn.
    if ($State.PSObject.Properties['Hidden']) {
        foreach ($id in $State.Hidden) {
            $o = $State.Owner[$id]
            if ($o -and $o.Bundle -eq $Bundle -and -not $needed.Contains($o.Name)) { [void]$names.Add($o.Name) }
        }
    }
    # A companion this bundle declares is skipped here even when another
    # bundle owns it: a shared package (SharedPackages.ps1) can be reached in
    # this bundle too, e.g. through a DependsOn on its parent (#663).
    $ownName = @{}
    if ($info) {
        foreach ($p in $info.Packages) {
            $pkgId = Get-PickerIdentity -Package $p -Bundle $Bundle
            if (-not $ownName.ContainsKey($pkgId)) { $ownName[$pkgId] = $p.Name }
        }
    }
    foreach ($set in $State.Companions.Values) {
        foreach ($id in $set) {
            if ($State.Selected.Contains($id)) { continue }
            $o = $State.Owner[$id]
            $name = if ($o -and $o.Bundle -eq $Bundle) { $o.Name } elseif ($ownName.ContainsKey($id)) { $ownName[$id] }
            if ($name -and -not $needed.Contains($name)) { [void]$names.Add($name) }
        }
    }
    @($names)
}

function Add-PickerRequired {
    # Mark what installing one package will install. A link to another bundle
    # installs that whole bundle (its script runs every package it declares),
    # so every item of that bundle is marked, never the link itself.
    param(
        [Parameter(Mandatory)][object]$State,
        [Parameter(Mandatory)][object]$Package,
        [Parameter(Mandatory)][string]$Bundle,
        [System.Collections.Generic.HashSet[string]]$Visited
    )
    $target = Get-PickerLinkTarget -Package $Package
    if ($target -and $State.Catalog.Bundles.ContainsKey($target)) {
        if (-not $Visited) { $Visited = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase) }
        if (-not $Visited.Add($target)) { return }
        foreach ($p in $State.Catalog.Bundles[$target].Packages) {
            Add-PickerRequired -State $State -Package $p -Bundle $target -Visited $Visited
        }
        return
    }
    $id = Get-PickerIdentity -Package $Package -Bundle $Bundle
    if (-not $State.Selected.Contains($id)) { [void]$State.Required.Add($id) }
}

function Set-PickerSelection {
    param(
        [Parameter(Mandatory)][object]$State,
        [Parameter(Mandatory)][ValidateSet('Defaults', 'Installed', 'All', 'None')][string]$Mode
    )
    $State.Selected.Clear()
    $State.Removed.Clear()   # d, a and n start over (#697)
    $State.Moved.Clear()
    foreach ($id in $State.Leaves.Keys) {
        $on = switch ($Mode) {
            # Never an item that needs the missing Data folder (#649).
            'All'      { $State.HasData -or -not $State.Personal.Contains($id) }
            'None'     { $false }
            # An installed config-only manifest is not re-run, matching
            # Install-Package -Name '*', which never runs manifests. A
            # companion is a default only with a package it accompanies
            # (#563: Visual Studio's Git settings wait for Visual Studio).
            'Defaults' {
                ($State.HasData -or -not $State.Personal.Contains($id)) -and (
                    ($State.Defaults.Contains($id) -and (Test-PickerCompanionDefault -State $State -Identity $id) -and
                        -not (Test-PickerInstalledElsewhere -State $State -Identity $id)) -or
                    ($State.Leaves[$id].Kind -ne 'Manifest' -and (Test-PickerInstalled -State $State -Identity $id)))
            }
            # What is installed, to upgrade: the same rule as the second half
            # of Defaults.
            'Installed' {
                ($State.HasData -or -not $State.Personal.Contains($id)) -and
                    $State.Leaves[$id].Kind -ne 'Manifest' -and (Test-PickerInstalled -State $State -Identity $id)
            }
        }
        if ($on) { [void]$State.Selected.Add($id) }
    }
    Update-PickerRequired -State $State
}

function Switch-PickerPersonal {
    # m (#628): check every personal item, or clear them all when they are
    # all checked already. Installed ones stay installed either way. Without
    # $env:Data they cannot run, so m does nothing there (#649).
    param([Parameter(Mandatory)][object]$State)
    if (-not $State.HasData) { return }
    # An item marked for removal keeps its mark (#697).
    $all = @($State.Personal | Where-Object { -not $State.Removed.Contains($_) })
    if ($all.Count -eq 0) { return }
    $allOn = @($all | Where-Object { -not $State.Selected.Contains($_) }).Count -eq 0
    foreach ($id in $all) {
        if ($allOn) { [void]$State.Selected.Remove($id) } else { [void]$State.Selected.Add($id) }
    }
    Update-PickerRequired -State $State
}

function Get-PickerGroupIds {
    # The identities Space on a group acts on: everything under it, or, while
    # a filter is active, only what the filter shows.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    $leaves = if ($State.Filter) { @(Get-PickerShownLeaves -Node $Node -Filter $State.Filter) } else { @(Get-PickerLeaves -Node $Node) }
    @($leaves | ForEach-Object { $_.Identity })
}

# The color of an item set up for the bucket's owner (#628).
$script:PickerPersonalColor = 'Magenta'

$script:PickerGroupStepNames = @{
    1 = 'add everything not installed'
    2 = 'everything, upgrades too'
    3 = 'only what is installed'
    4 = 'back to how it was'
}

function Get-PickerGroupTarget {
    # The items one cycle step leaves checked, among a group's $Ids.
    param(
        [Parameter(Mandatory)][object]$State,
        [AllowEmptyCollection()][string[]]$Ids,
        [Parameter(Mandatory)][int]$Step,
        [AllowEmptyCollection()][string[]]$Before
    )
    foreach ($id in $Ids) {
        # Without $env:Data a personal item cannot run, so no step checks it (#649).
        if (Test-PickerLocked -State $State -Identity $id) { continue }
        # Nor an app installed another way: it is here already (#699).
        if (Test-PickerInstalledElsewhere -State $State -Identity $id) { continue }
        # An item marked for removal keeps its mark (#697).
        if ($State.Removed.Contains($id)) { continue }
        $installed = Test-PickerInstalled -State $State -Identity $id
        $on = switch ($Step) {
            1 { if ($installed) { $State.Selected.Contains($id) } else { $true } }   # installed items keep their box
            2 { $true }
            3 { $installed -and $State.Leaves[$id].Kind -ne 'Manifest' }              # a config manifest is not re-run
            4 { $Before -contains $id }
        }
        if ($on) { $id }
    }
}

function Get-PickerGroupCycle {
    # The cycle Space on this group continues, or a new one. A cycle continues
    # only for the same group, under the same filter, while its items are
    # exactly as the previous step left them; any other change starts over.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    $ids = @(Get-PickerGroupIds -State $State -Node $Node)
    $checked = @($ids | Where-Object { $State.Selected.Contains($_) })
    $now = ($checked | Sort-Object) -join "`n"
    $key = "$($Node.Key)|$($State.Filter)"
    $c = $State.Cycle
    if ($c -and $c.Key -eq $key -and $c.Last -eq $now) {
        return [pscustomobject]@{ Key = $key; Ids = $ids; Now = $now; Step = $c.Step + 1; Before = $c.Before }
    }
    [pscustomobject]@{ Key = $key; Ids = $ids; Now = $now; Step = 1; Before = $checked }
}

function Get-PickerGroupStep {
    # The step Space on this group takes next, skipping any step that would
    # change nothing (step 4 always ends the cycle).
    [OutputType([int])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    $cycle = Get-PickerGroupCycle -State $State -Node $Node
    $step = $cycle.Step
    while ($step -lt 4) {
        $target = (@(Get-PickerGroupTarget -State $State -Ids $cycle.Ids -Step $step -Before $cycle.Before) | Sort-Object) -join "`n"
        if ($target -ne $cycle.Now) { break }
        $step++
    }
    $step
}

function Switch-PickerNode {
    <#
    .SYNOPSIS
        Space on an item toggles it; on an app that something else installed,
        it marks the app to be moved (#727). Space on a group steps through:
          1. add everything not installed (installed items keep their box)
          2. everything, upgrading what is installed too
          3. only what is installed (pick new installs one by one)
          4. back to how it was before step 1
        A step that would change nothing is skipped, and a group only touches
        its own items (only those a filter shows, while one is active).
    #>
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    if ($Node.Kind -ne 'Group') {
        # A locked item (#649) cannot be checked, so Space on it does nothing.
        if (Test-PickerLocked -State $State -Identity $Node.Identity) { return }
        if (Test-PickerInstalledElsewhere -State $State -Identity $Node.Identity) {
            $move = Get-PickerMove -State $State -Identity $Node.Identity
            if (-not $move) { $State.Message = "$($Node.Name) is here already; to switch, uninstall it."; return }
            if (-not $move.CanMove) { $State.Message = "$($Node.Name): $($move.Why)"; return }
            if (-not $State.Moved.Remove($Node.Identity)) { [void]$State.Moved.Add($Node.Identity) }
            Update-PickerRequired -State $State
            return
        }
        $on = -not $State.Selected.Contains($Node.Identity)
        if ($on) { [void]$State.Selected.Add($Node.Identity) } else { [void]$State.Selected.Remove($Node.Identity) }
        # A package's companions go with it: off with it, and back on by
        # their own default (#559).
        if ($State.Companions.ContainsKey($Node.Identity)) {
            foreach ($id in $State.Companions[$Node.Identity]) {
                if (-not $on) { [void]$State.Selected.Remove($id) }
                elseif ($State.Defaults.Contains($id) -and -not $State.Removed.Contains($id)) { [void]$State.Selected.Add($id) }
            }
        }
        Update-PickerRequired -State $State
        return
    }

    $cycle = Get-PickerGroupCycle -State $State -Node $Node
    $step = Get-PickerGroupStep -State $State -Node $Node
    $target = @(Get-PickerGroupTarget -State $State -Ids $cycle.Ids -Step $step -Before $cycle.Before)
    foreach ($id in $cycle.Ids) {
        if ($target -contains $id) { [void]$State.Selected.Add($id) } else { [void]$State.Selected.Remove($id) }
    }
    Update-PickerRequired -State $State
    if ($step -ge 4) {
        $State.Cycle = $null
    } else {
        $State.Cycle = [pscustomobject]@{
            Key    = $cycle.Key
            Step   = $step
            Before = $cycle.Before
            Last   = (@($cycle.Ids | Where-Object { $State.Selected.Contains($_) }) | Sort-Object) -join "`n"
        }
    }
}

function Get-PickerBoxColor {
    # One color per box, shared by the rows and the legend.
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Box)
    switch ($Box) {
        '[x]' { 'Green' }
        '[*]' { 'Cyan' }
        '[=]' { 'DarkGray' }
        '[!]' { 'Yellow' }
        '[~]' { 'White' }
        '[R]' { 'Red' }
        '[>]' { 'Blue' }
        '   ' { 'DarkGray' }
        default { 'Gray' }
    }
}

function Get-PickerGroupCount {
    # How much of a group is done (#695): Checked items will be installed or
    # upgraded, Installed ones are on this PC, and Done ones are either, less
    # the ones marked for removal.
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    $total = 0; $checked = 0; $installed = 0; $done = 0
    foreach ($leaf in (Get-PickerLeaves -Node $Node)) {
        $id = $leaf.Identity
        $isChecked = $State.Selected.Contains($id) -or $State.Required.Contains($id) -or $State.Moved.Contains($id)
        $isInstalled = (Test-PickerInstalled -State $State -Identity $id) -or (Test-PickerInstalledElsewhere -State $State -Identity $id)
        $total++
        if ($isChecked) { $checked++ }
        if ($isInstalled) { $installed++ }
        if ($isChecked -or ($isInstalled -and -not $State.Removed.Contains($id))) { $done++ }
    }
    [pscustomobject]@{ Total = $total; Checked = $checked; Installed = $installed; Done = $done }
}

function Get-PickerBox {
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][object]$Node)
    if ($Node.Kind -eq 'Group') {
        $count = Get-PickerGroupCount -State $State -Node $Node
        if ($count.Done -eq 0) { return '[ ]' }
        if ($count.Done -lt $count.Total) { return '[~]' }
        if ($count.Checked -eq 0) { return '[=]' }
        return '[x]'
    }
    $id = $Node.Identity
    if ($State.Removed.Contains($id)) { return '[R]' }
    $wanted = $State.Selected.Contains($id) -or $State.Required.Contains($id)
    if (Test-PickerInstalled -State $State -Identity $id) {
        if (-not $wanted) { return '[=]' }
        if (Get-PickerUpdate -State $State -Identity $id) { return '[*]' } else { return '[x]' }
    }
    if (-not $wanted -and (Test-PickerInstalledElsewhere -State $State -Identity $id)) {
        if ($State.Moved.Contains($id)) { return '[>]' }
        $move = Get-PickerMove -State $State -Identity $id
        # No box: there is nothing to check (#727).
        if ($move -and -not $move.CanMove) { return '   ' } else { return '[=]' }
    }
    if ($State.Selected.Contains($id)) { return '[x]' }
    if ($State.Required.Contains($id)) { return '[!]' }
    '[ ]'
}

function Get-PickerRows {
    # The visible rows: groups are collapsed until expanded (top-level
    # groups start expanded, #625), and a filter
    # shows only matching items with every group above them open. A group
    # whose own name matches shows everything in it.
    param([Parameter(Mandatory)][object]$State)
    $rows = [System.Collections.Generic.List[object]]::new()
    $filter = $State.Filter
    $isMatch = {
        param($n, $seen)
        if ($n.Name -like "*$filter*") { return $true }
        if (-not (Test-PickerOpenable -Node $n) -or -not $seen.Add($n.Key)) { return $false }
        foreach ($c in (Get-PickerRowChildren -Node $n)) { if (& $isMatch $c $seen) { return $true } }
        $false
    }
    $walk = {
        param($nodes, [int]$depth, [string]$parent, $onPath, [bool]$showAll)
        foreach ($n in $nodes) {
            if ($filter -and -not $showAll -and -not (& $isMatch $n ([System.Collections.Generic.HashSet[string]]::new()))) { continue }
            $path = "$parent/$($n.Key)"
            $rows.Add([pscustomobject]@{ Node = $n; Depth = $depth; Path = $path; Parent = $parent })
            $open = (Test-PickerOpenable -Node $n) -and ($filter -or $State.Expanded.Contains($path))
            $childrenAll = $showAll -or ($filter -and $n.Name -like "*$filter*")
            if ($open -and $onPath -notcontains $n.Key) { & $walk @(Get-PickerRowChildren -Node $n) ($depth + 1) $path (@($onPath) + $n.Key) $childrenAll }
        }
    }
    & $walk $State.Catalog.Roots 0 '' @() $false
    , $rows.ToArray()
}

function Get-PickerPlan {
    <#
    .SYNOPSIS
        What to install: package names per bundle (each package sent to the
        bundle that declares it, so same-named packages in different bundles
        never mix), bare manifest names, and the lists the review shows.
        What to uninstall (#697) is apart from all of it: RemoveByBundle and
        RemoveManifests. So is what to move (#727): Moves, one entry per app.
    #>
    param([Parameter(Mandatory)][object]$State)
    $byBundle = @{}
    $manifests = [System.Collections.Generic.List[string]]::new()
    $wanted = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($id in @($State.Selected) + @(Get-PickerAlways -State $State)) { [void]$wanted.Add($id) }
    # A needed bare manifest (Chocolatey) is installed when it is missing, and
    # FIRST: the packages that need it are installed with it.
    $first = [System.Collections.Generic.List[string]]::new()
    foreach ($id in @($State.Required | Sort-Object)) {
        $leaf = $State.Leaves[$id]
        if ($leaf -and $leaf.Kind -eq 'Manifest' -and -not $State.Owner[$id] -and -not (Test-PickerInstalled -State $State -Identity $id)) { $first.Add($leaf.Name) }
    }
    foreach ($id in @($wanted | Sort-Object)) {
        # A package goes to the bundle that declares it -- even when it was
        # checked through a manifest node for the same thing; only a manifest
        # no package installs is run as a bare manifest.
        $o = $State.Owner[$id]
        if (-not $o) {
            $leaf = $State.Leaves[$id]
            if ($leaf -and $leaf.Kind -eq 'Manifest') { $manifests.Add($leaf.Name) }
            continue
        }
        if (-not $byBundle.ContainsKey($o.BundlePath)) {
            $byBundle[$o.BundlePath] = [pscustomobject]@{
                BundlePath = $o.BundlePath; Bundle = $o.Bundle
                Names = [System.Collections.Generic.List[string]]::new()
                Skip  = @(Get-PickerSkippedCompanions -State $State -Bundle $o.Bundle)
            }
        }
        $byBundle[$o.BundlePath].Names.Add($o.Name)
    }
    $label = { param($id) Get-PickerItemName -State $State -Identity $id }
    $newIds = [System.Collections.Generic.List[string]]::new()
    $upgradeIds = [System.Collections.Generic.List[string]]::new()
    $currentIds = [System.Collections.Generic.List[string]]::new()   # installed, and no newer version known
    $keptIds = [System.Collections.Generic.List[string]]::new()
    foreach ($id in @($State.Leaves.Keys | Sort-Object)) {
        $installed = Test-PickerInstalled -State $State -Identity $id
        if ($State.Selected.Contains($id)) {
            if (-not $installed) { $newIds.Add($id) }
            elseif (Get-PickerUpdate -State $State -Identity $id) { $upgradeIds.Add($id) }
            else { $currentIds.Add($id) }
        } elseif ($State.Removed.Contains($id) -or $State.Moved.Contains($id)) {
            continue
        } elseif (($installed -or (Test-PickerInstalledElsewhere -State $State -Identity $id)) -and -not $State.Required.Contains($id)) {
            $keptIds.Add($id)
        }
    }
    $removeIds = @($State.Removed | Sort-Object)
    $removeByBundle = @($removeIds | Where-Object { $State.Owner[$_] } | Group-Object { $State.Owner[$_].BundlePath } | ForEach-Object {
            [pscustomobject]@{
                BundlePath = $_.Name; Bundle = $State.Owner[$_.Group[0]].Bundle
                Names = @($_.Group | ForEach-Object { $State.Owner[$_].Name })
            }
        })
    $moveIds = @($State.Moved | Sort-Object)
    $moves = @(foreach ($id in $moveIds) {
            $o = $State.Owner[$id]
            [pscustomobject]@{
                BundlePath = $o.BundlePath; Bundle = $o.Bundle; Name = $o.Name
                Skip = @(Get-PickerSkippedCompanions -State $State -Bundle $o.Bundle)
                Machine = (Get-PickerMove -State $State -Identity $id).Machine
            }
        })
    $names = { param($ids) @($ids | ForEach-Object { & $label $_ } | Sort-Object) }
    [pscustomobject]@{
        RemoveByBundle  = $removeByBundle
        RemoveManifests = @($removeIds | Where-Object { -not $State.Owner[$_] } | ForEach-Object { $State.Leaves[$_].Name })
        RemoveIds       = $removeIds
        Moves       = $moves
        MoveIds     = $moveIds
        ByBundle    = $byBundle
        First       = $first.ToArray()
        Manifests   = $manifests.ToArray()
        New         = & $names $newIds
        Upgrade     = & $names $upgradeIds
        Current     = & $names $currentIds
        Required    = & $names $State.Required
        Kept        = & $names $keptIds
        # The same lists by identity, for the review's tree (#628).
        NewIds      = $newIds.ToArray()
        UpgradeIds  = $upgradeIds.ToArray()
        CurrentIds  = $currentIds.ToArray()
        RequiredIds = @($State.Required)
        KeptIds     = $keptIds.ToArray()
    }
}

# How long after the review opens, or after an ignored Enter, an Enter is
# still taken as the opening one held down or pressed twice.
$script:PickerReviewEnterDelay = [TimeSpan]::FromMilliseconds(1100)

function Get-PickerReviewCount {
    # The items the review installs or updates: new, upgrades, and needed.
    param([Parameter(Mandatory)][object]$Plan)
    @($Plan.NewIds).Count + @($Plan.UpgradeIds).Count + @($Plan.RequiredIds).Count
}

function Get-PickerReviewTree {
    <#
    .SYNOPSIS
        The review's lines for one list of items, laid out as the picker's
        tree: each item under the groups (and the package) it sits in, shown
        once, at its first place. Returns @{ Text; Depth; IsItem; Identity }
        records.
    #>
    param([Parameter(Mandatory)][object]$State, [string[]]$Identity = @())
    $want = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Identity), [System.StringComparer]::OrdinalIgnoreCase)
    $shown = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $walk = {
        param($nodes, [int]$depth, $onPath)
        $out = [System.Collections.Generic.List[object]]::new()
        foreach ($n in $nodes) {
            if ($onPath -contains $n.Key) { continue }
            $isItem = $n.Kind -ne 'Group' -and $want.Contains($n.Identity) -and $shown.Add($n.Identity)
            $under = & $walk @(Get-PickerRowChildren -Node $n) ($depth + 1) (@($onPath) + $n.Key)
            # A group, or a package not in this list, shows only to hold the
            # items under it.
            if ($isItem -or $under.Count -gt 0) {
                $out.Add([pscustomobject]@{ Text = $n.Name; Depth = $depth; IsItem = $isItem; Identity = $(if ($isItem) { $n.Identity }) })
                $out.AddRange([object[]]$under.ToArray())
            }
        }
        , $out
    }
    $lines = & $walk $State.Catalog.Roots 0 @()
    # Anything the tree does not reach still shows, at the top level.
    foreach ($id in @($want | Sort-Object)) {
        if ($shown.Add($id)) {
            $name = Get-PickerItemName -State $State -Identity $id
            $lines.Add([pscustomobject]@{ Text = $name; Depth = 0; IsItem = $true; Identity = $id })
        }
    }
    , $lines.ToArray()
}

function Format-PickerScreen {
    <#
    .SYNOPSIS
        The screen as lines of @{ Text; Color; Highlight }, exactly Height - 1
        of them, each padded or cut to Width.
    #>
    param(
        [Parameter(Mandatory)][object]$State,
        [int]$Width = 100,
        [int]$Height = 30
    )
    $lines = [System.Collections.Generic.List[object]]::new()
    $add = {
        param([string]$Text, [string]$Color = 'Gray', [bool]$Highlight = $false, [object[]]$Segments = $null)
        # A line cut to fit is drawn in one color, so it keeps its '~' marker.
        if ($Text.Length -gt $Width) { $Text = $Text.Substring(0, [Math]::Max(0, $Width - 1)) + '~'; $Segments = $null }
        $line = [pscustomobject]@{ Text = $Text.PadRight($Width); Color = $Color; Highlight = $Highlight }
        if ($Segments) { $line | Add-Member -NotePropertyName Segments -NotePropertyValue $Segments }
        $lines.Add($line)
    }

    if ($State.Mode -eq 'Review') {
        # The body scrolls inside the window; the header and the footer stay.
        $plan = Get-PickerPlan -State $State
        $body = [System.Collections.Generic.List[object]]::new()
        $sections = @(
            # First, so a removal is on the screen without scrolling (#697).
            @{ Title = 'WILL BE UNINSTALLED'; Items = $plan.RemoveIds; Color = 'Red'; Warn = $true }
            @{ Title = "WILL MOVE to the installer this bucket uses"; Items = $plan.MoveIds; Color = 'Blue'; Move = $true }
            @{ Title = 'New installs'; Items = $plan.NewIds; Color = 'Green' }
            @{ Title = 'Upgrades (a newer version is available)'; Items = $plan.UpgradeIds; Color = 'Cyan' }
            @{ Title = 'Needed by what you checked'; Items = $plan.RequiredIds; Color = 'Yellow' }
            @{ Title = 'Checked again (installed, no newer version known)'; Items = $plan.CurrentIds; Color = 'Green' }
            @{ Title = 'Left as they are (installed, unchecked)'; Items = $plan.KeptIds; Color = 'DarkGray' }
        )
        $count = Get-PickerReviewCount -Plan $plan
        $removals = @($plan.RemoveIds).Count
        $moves = @($plan.MoveIds).Count
        $current = @($plan.CurrentIds).Count
        if ($count + $removals + $moves + $current -eq 0) {
            $body.Add(@('  Nothing is checked, so nothing will be installed.', 'Yellow'))
        }
        foreach ($s in $sections) {
            if (@($s.Items).Count -eq 0) { continue }
            $body.Add(@("  $($s.Title) ($(@($s.Items).Count)):", $s.Color))
            # Laid out as the picker's tree (#628): the groups an item sits in
            # are drawn above it, dimmed.
            foreach ($t in (Get-PickerReviewTree -State $State -Identity $s.Items)) {
                $body.Add(@(('    ' + '  ' * $t.Depth + $t.Text), $(if ($t.IsItem) { $s.Color } else { 'DarkGray' })))
                if ($s.Move -and $t.IsItem) { foreach ($note in (Get-PickerMoveNote -State $State -Identity $t.Identity)) { $body.Add(@(('      ' + '  ' * $t.Depth + $note), 'Yellow')) } }
                if ($s.Warn -and $t.IsItem) {
                    foreach ($note in (Get-PickerRemovalNotes -State $State -Identity $t.Identity)) { $body.Add(@(('      ' + '  ' * $t.Depth + "! $note"), 'Yellow')) }
                }
            }
        }
        $room = [Math]::Max(1, $Height - 3)
        $State.ReviewTop = [Math]::Min([Math]::Max(0, $State.ReviewTop), [Math]::Max(0, $body.Count - $room))
        # The confirm key is the first thing on the screen and the last line
        # of it, highlighted: a quiet 'y installs this' was missed (#628).
        $items = { param([int]$n) "$n item$(if ($n -ne 1) { 's' })" }
        $actions = @(
            if ($count -gt 0) { "install or update $(& $items $count)" }
            if ($moves -gt 0) { "MOVE $(& $items $moves)" }
            if ($removals -gt 0) { "UNINSTALL $(& $items $removals)" })
        # What changes nothing by itself is named only when it is all there is.
        if (-not $actions -and $current -gt 0) { $actions = @("check $(& $items $current) again") }
        $prompt = if ($actions) { "Press Enter to $($actions -join ' and ') -- Esc goes back" } else { 'Nothing to install -- press Esc to go back' }
        # The last line of the screen says how to go back, too.
        if ($prompt.Length -ge $Width) { $prompt = $prompt -replace ' -- Esc goes back$', '' }
        & $add " $prompt" $(if ($removals -gt 0) { 'Red' } else { 'White' }) $true
        for ($i = $State.ReviewTop; $i -lt [Math]::Min($body.Count, $State.ReviewTop + $room); $i++) { & $add $body[$i][0] $body[$i][1] }
        while ($lines.Count -lt $room + 1) { & $add '' }
        $below = $body.Count - ($State.ReviewTop + $room)
        $footer = @()
        if ($State.ReviewTop -gt 0) { $footer += "$($State.ReviewTop) above" }
        if ($below -gt 0) { $footer += "$below below" }
        # Short enough for 80 columns with both counts (#628).
        $scroll = if ($footer) { '  (' + ($footer -join ', ') + ' -- wheel or Up/Down)' } else { '' }
        & $add " $(if ($removals + $moves -gt 0 -or ($count -eq 0 -and $current -gt 0)) { 'Enter confirms  ' } elseif ($count -gt 0) { 'Enter installs  ' })Esc goes back$scroll" 'White'
    } else {
        # Both lines fit an 80-column console. The bottom line describes the
        # row under the cursor; ? hides it, showing '? details  Esc cancel'.
        # m and the word mine, in the personal color, are its legend (#628).
        # Without $env:Data, m does nothing, so it is not offered (#649).
        if ($State.HasData) {
            $keys = "Space check  $([char]0x2190)/$([char]0x2192) fold  / filter  d/a/n/m defaults/all/none/"
            $keysTail = '  Enter review'
            & $add "${keys}mine$keysTail" 'White' $false @(
                [pscustomobject]@{ Text = $keys; Color = 'White' }
                [pscustomobject]@{ Text = 'mine'; Color = $script:PickerPersonalColor }
                [pscustomobject]@{ Text = $keysTail; Color = 'White' })
        } else {
            & $add "Space check  $([char]0x2190)/$([char]0x2192) fold  / filter  d/a/n defaults/all/none  Enter review" 'White'
        }
        # The legend: every box, drawn in the color its rows use.
        $check = [char]0x2713
        $legend = @(foreach ($entry in @(
                # Short words and single spaces, for 80 columns; the empty box
                # needs no words. The R in [R] is also its key (#697).
                @('[x]', 'on'), @('[*]', 'update'), @('[>]', 'move'), @('[=]', 'keep'), @('[R]', 'remove'),
                @('[!]', 'needed'), @('[~]', 'some'))) {
            [pscustomobject]@{ Text = "$($entry[0]) $($entry[1]) "; Color = Get-PickerBoxColor -Box $entry[0] }
        }) + [pscustomobject]@{ Text = "$check installed"; Color = 'Gray' }
        $legendText = -join @($legend | ForEach-Object { $_.Text })
        $lines.Add([pscustomobject]@{ Text = $legendText.PadRight($Width).Substring(0, $Width); Color = 'Gray'; Highlight = $false; Segments = @($legend) })
        $rows = Get-PickerRows -State $State
        if ($rows.Count -eq 0) { $State.Cursor = 0 } else { $State.Cursor = [Math]::Min([Math]::Max(0, $State.Cursor), $rows.Count - 1) }
        # Two lines at the bottom describe the row under the cursor (#628).
        $treeHeight = [Math]::Max(3, $Height - 6)
        # A collapse or a filter can shrink the rows below the scroll position.
        $State.Top = [Math]::Min($State.Top, [Math]::Max(0, $rows.Count - $treeHeight))
        if ($State.Cursor -lt $State.Top) { $State.Top = $State.Cursor }
        if ($State.Cursor -ge $State.Top + $treeHeight) { $State.Top = $State.Cursor - $treeHeight + 1 }
        $cutNote = ''   # the cursor row's whole note, when the row has a short one
        for ($i = $State.Top; $i -lt [Math]::Min($rows.Count, $State.Top + $treeHeight); $i++) {
            $row = $rows[$i]
            $box = Get-PickerBox -State $State -Node $row.Node
            $suffix = ''
            $note = ''
            # The fold marker sits against the box: '+' folded,
            # '-' open, blank for a row with nothing under it. After the name
            # it read as add / remove next to "installed" (#563). A package
            # with sub-items unfolds like a group (#559).
            $fold = if (-not (Test-PickerOpenable -Node $row.Node)) { ' ' }
                    elseif ($State.Filter -or $State.Expanded.Contains($row.Path)) { '-' } else { '+' }
            if ($row.Node.Kind -eq 'Group') {
                $count = Get-PickerGroupCount -State $State -Node $row.Node
                $suffix = "  $($count.Done)/$($count.Total)"
                $isInstalled = $count.Total -gt 0 -and $count.Installed -eq $count.Total
            } else {
                # Installed is the checkmark column, and needed is the [!] box:
                # a word after the name read as part of it (#563).
                if ($State.Always.Contains($row.Node.Identity)) { $suffix += '  (required)' }
                if ($row.Node.Kind -eq 'Manifest') { $suffix += '  (manifest)' }
                $another = Test-PickerInstalledElsewhere -State $State -Identity $row.Node.Identity
                $isInstalled = $another -or (Test-PickerInstalled -State $State -Identity $row.Node.Identity)
                $move = Get-PickerMove -State $State -Identity $row.Node.Identity
                $update = Get-PickerUpdate -State $State -Identity $row.Node.Identity
                if ($move) { $suffix += "  (from $($move.From))" }
                elseif ($update -eq $false) { $suffix += '  (latest)' }
                elseif ($update -and $box -eq '[=]') { $suffix += '  (update available)' }
                # Every row of an app shares one checkbox, so each says where
                # the others are (#705).
                $alsoIn = @($State.AlsoIn[$row.Path])
                if ($alsoIn) { $note = "  (also in $($alsoIn -join ', '))" }
            }
            $color = Get-PickerBoxColor -Box $box
            $marker = if ($i -eq $State.Cursor) { '>' } else { ' ' }
            $mark = if ($isInstalled) { $check } else { ' ' }
            # The installed checkmark, then the fold marker against the box:
            # "✓ +[*] name" (#563).
            $text = "{0} {1}{2} {3}{4} {5}{6}" -f $marker, ('  ' * $row.Depth), $mark, $fold, $box, $row.Node.Name, $suffix
            # Too long for the row: a short note, and the bottom line has it all.
            if ($note -and ($text + $note).Length -gt $Width) {
                if ($i -eq $State.Cursor) { $cutNote = "Also in $($alsoIn -join ', ')." }
                if ($alsoIn.Count -gt 1) { $note = "  (also in $($alsoIn[0]) and $($alsoIn.Count - 1) more)" }
                if (($text + $note).Length -gt $Width) { $note = '  (duplicate)' }
            }
            # The "also in" note is a side remark: dimmed, unless the cursor
            # row's highlight already draws the whole line in one color.
            $segments = $null
            if ($i -ne $State.Cursor) {
                $parts = [System.Collections.Generic.List[object]]::new()
                if ($row.Node.Kind -ne 'Group' -and $State.Personal.Contains($row.Node.Identity)) {
                    # A personal item's name is in its own color; the box keeps
                    # the color that says what will happen to it (#628).
                    $nameAt = $text.Length - $suffix.Length - $row.Node.Name.Length
                    $parts.Add([pscustomobject]@{ Text = $text.Substring(0, $nameAt); Color = $color })
                    $parts.Add([pscustomobject]@{ Text = $text.Substring($nameAt); Color = $script:PickerPersonalColor })
                } elseif ($note) {
                    $parts.Add([pscustomobject]@{ Text = $text; Color = $color })
                }
                if ($parts.Count -and $note) { $parts.Add([pscustomobject]@{ Text = $note; Color = 'DarkGray' }) }
                if ($parts.Count) { $segments = $parts.ToArray() }
            }
            & $add ($text + $note) $color ($i -eq $State.Cursor) $segments
        }
        while ($lines.Count -lt $treeHeight + 2) { & $add '' }
        $plan = Get-PickerPlan -State $State
        if ($State.Mode -eq 'Filter') {
            & $add "Filter: $($State.Filter)_   Enter keeps it   Esc clears it" 'White'
        } elseif ($State.Message) {
            & $add $State.Message 'Yellow'
        } else {
            $hint = ''
            if ($rows.Count -gt 0 -and $rows[$State.Cursor].Node.Kind -eq 'Group') {
                $next = $script:PickerGroupStepNames[(Get-PickerGroupStep -State $State -Node $rows[$State.Cursor].Node)]
                $hint = "     Space: $next"
            } elseif ($rows.Count -gt 0) {
                $node = $rows[$State.Cursor].Node
                $move = Get-PickerMove -State $State -Identity $node.Identity
                if ($State.Removed.Contains($node.Identity)) { $hint = '     R: keep it' }
                elseif ($State.Moved.Contains($node.Identity)) { $hint = '     Space: leave it' }
                elseif ($move -and $move.CanMove) { $hint = '     Space: move it' }
                elseif (-not (Get-PickerRemovalBlock -State $State -Node $node)) { $hint = '     R: uninstall' }
            }
            $removing = if (@($plan.RemoveIds).Count -gt 0) { "   $(@($plan.RemoveIds).Count) to remove" } else { '' }
            $moving = if (@($plan.MoveIds).Count -gt 0) { "   $(@($plan.MoveIds).Count) to move" } else { '' }
            # With both counts there is less room for the hint in 80 columns.
            if ($moving -or $removing) { $hint = $hint -replace '^ +', '  ' -replace 'add everything not installed', 'add missing' }
            $counts = '{0} new   {1} upgrades   {2} needed{3}{4}' -f @($plan.New).Count, @($plan.Upgrade).Count, @($plan.Required).Count, $moving, $removing
            # No hint rather than half of one.
            if (($counts + $hint).Length -gt $Width) { $hint = '' }
            & $add ($counts + $hint) 'White'
        }
        $detail = '? details  Esc cancel'
        if ($State.ShowDetails -and $rows.Count -gt 0) {
            $n = $rows[$State.Cursor].Node
            $detail = switch ($n.Kind) {
                # The description first, then where it comes from (#628).
                'Package'  { if ($n.PSObject.Properties['Description'] -and $n.Description) { "$($n.Description)  [$($n.Package.Installer) $($n.Package.Id)]" } else { "$($n.Package.Installer) $($n.Package.Id)" } }
                'Manifest' { if ($n.PSObject.Properties['Description'] -and $n.Description) { "$($n.Description)  [scoop install $($n.Name)]" } else { "Bare manifest '$($n.Name)' in $($n.Folder); installs with scoop install $($n.Name)." } }
                default    { "$($n.Name): $(@(Get-PickerLeaves -Node $n).Count) items." }
            }
            if ($n.Kind -ne 'Group') {
                # First, so that a long description is what gets cut (#705).
                $about = @(
                    if (Test-PickerInstalledElsewhere -State $State -Identity $n.Identity) { Get-PickerElsewhereReason -State $State -Identity $n.Identity }
                    if (Get-PickerUpdate -State $State -Identity $n.Identity) { "Update: $($State.Detail[$n.Identity].Installed) -> $($State.Detail[$n.Identity].Available)." }
                    if ($cutNote) { $cutNote })
                $detail = (@($about) + $detail) -join ' '
            }
        }
        # Wrapped at word breaks onto two lines; a longer one ends in '~'.
        $first = $detail
        $second = ''
        if ($detail.Length -gt $Width) {
            $cut = $detail.LastIndexOf(' ', [Math]::Min($Width, $detail.Length - 1))
            if ($cut -le 0) { $cut = $Width }
            $first = $detail.Substring(0, $cut)
            $second = $detail.Substring($cut).TrimStart()
        }
        & $add $first 'DarkGray'
        & $add $second 'DarkGray'
    }
    while ($lines.Count -lt $Height - 1) { & $add '' }
    # Never more than the window holds, or the console scrolls under the cursor.
    if ($lines.Count -gt [Math]::Max(1, $Height - 1)) { $lines.RemoveRange([Math]::Max(1, $Height - 1), $lines.Count - [Math]::Max(1, $Height - 1)) }
    , $lines.ToArray()
}

function Invoke-PickerKey {
    <#
    .SYNOPSIS
        Apply one key. Returns 'Continue', 'Cancel', or 'Confirm'.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$State, [Parameter(Mandatory)][System.ConsoleKeyInfo]$Key)

    if ($State.Mode -eq 'Review') {
        # Enter, the key that opened the review, confirms it (#628); y still
        # does. An Enter in the first moments is the opening Enter held or
        # pressed twice, not a decision, so it is ignored. With nothing to
        # install, move or remove there is nothing to confirm.
        # A held Enter repeats about every 30 ms after a delay of up to
        # 1 s (the Windows setting), so each ignored Enter restarts the wait: Enter confirms only
        # once it has been let go.
        $isEnter = $Key.Key -eq [ConsoleKey]::Enter
        if ($isEnter -and ([DateTime]::UtcNow - $State.ReviewOpened) -lt $script:PickerReviewEnterDelay) {
            $State.ReviewOpened = [DateTime]::UtcNow
            return 'Continue'
        }
        if (($isEnter -or $Key.KeyChar -in 'y', 'Y') -and
            ($State.Removed.Count + $State.Moved.Count + $State.Selected.Count + $State.Required.Count -gt 0)) { return 'Confirm' }
        switch ($Key.Key) {
            ([ConsoleKey]::UpArrow)   { $State.ReviewTop -= 1 }
            ([ConsoleKey]::DownArrow) { $State.ReviewTop += 1 }
            ([ConsoleKey]::PageUp)    { $State.ReviewTop -= 10 }
            ([ConsoleKey]::PageDown)  { $State.ReviewTop += 10 }
            ([ConsoleKey]::Home)      { $State.ReviewTop = 0 }
            ([ConsoleKey]::End)       { $State.ReviewTop = 1000000 }   # clamped when drawn
        }
        if ($Key.Key -in [ConsoleKey]::Escape, [ConsoleKey]::Backspace -or $Key.KeyChar -in 'n', 'N') { $State.Mode = 'Tree' }
        return 'Continue'
    }

    if ($State.Mode -eq 'Filter') {
        switch ($Key.Key) {
            ([ConsoleKey]::Enter)     { $State.Mode = 'Tree' }
            ([ConsoleKey]::Escape)    { $State.Filter = ''; $State.Mode = 'Tree' }
            ([ConsoleKey]::Backspace) { if ($State.Filter) { $State.Filter = $State.Filter.Substring(0, $State.Filter.Length - 1) } }
            default { if (-not [char]::IsControl($Key.KeyChar)) { $State.Filter += $Key.KeyChar } }
        }
        $State.Cursor = 0
        $State.Top = 0
        return 'Continue'
    }

    $State.Message = ''
    $rows = Get-PickerRows -State $State
    $row = if ($rows.Count -gt 0) { $rows[[Math]::Min($State.Cursor, $rows.Count - 1)] }
    switch ($Key.Key) {
        ([ConsoleKey]::UpArrow)    { $State.Cursor = [Math]::Max(0, $State.Cursor - 1); return 'Continue' }
        ([ConsoleKey]::DownArrow)  { $State.Cursor = [Math]::Min($rows.Count - 1, $State.Cursor + 1); return 'Continue' }
        ([ConsoleKey]::PageUp)     { $State.Cursor = [Math]::Max(0, $State.Cursor - 10); return 'Continue' }
        ([ConsoleKey]::PageDown)   { $State.Cursor = [Math]::Min($rows.Count - 1, $State.Cursor + 10); return 'Continue' }
        ([ConsoleKey]::Home)       { $State.Cursor = 0; return 'Continue' }
        ([ConsoleKey]::End)        { $State.Cursor = $rows.Count - 1; return 'Continue' }
        ([ConsoleKey]::RightArrow) {
            if ($row -and (Test-PickerOpenable -Node $row.Node)) { [void]$State.Expanded.Add($row.Path) }
            return 'Continue'
        }
        ([ConsoleKey]::LeftArrow) {
            if ($row -and (Test-PickerOpenable -Node $row.Node) -and $State.Expanded.Contains($row.Path)) {
                [void]$State.Expanded.Remove($row.Path)
            } elseif ($row -and $row.Parent) {
                for ($i = 0; $i -lt $rows.Count; $i++) { if ($rows[$i].Path -eq $row.Parent) { $State.Cursor = $i; break } }
            }
            return 'Continue'
        }
        ([ConsoleKey]::Spacebar)   { if ($row) { Switch-PickerNode -State $State -Node $row.Node }; return 'Continue' }
        ([ConsoleKey]::Enter)      { $State.Mode = 'Review'; $State.ReviewTop = 0; $State.ReviewOpened = [DateTime]::UtcNow; return 'Continue' }
        ([ConsoleKey]::Escape) {
            # Esc clears a kept filter first; with no filter it cancels.
            if ($State.Filter) { $State.Filter = ''; $State.Cursor = 0; $State.Top = 0; return 'Continue' }
            return 'Cancel'
        }
    }
    switch -CaseSensitive ([string]$Key.KeyChar) {
        'd' { Set-PickerSelection -State $State -Mode Defaults }
        'a' { Set-PickerSelection -State $State -Mode All }
        'n' { Set-PickerSelection -State $State -Mode None }
        '/' { $State.Mode = 'Filter'; $State.Filter = '' }
        '?' { $State.ShowDetails = -not $State.ShowDetails }
        'm' { Switch-PickerPersonal -State $State }
        { $_ -in 'r', 'R' } { if ($row) { Switch-PickerRemoval -State $State -Node $row.Node } }
    }
    'Continue'
}

function Test-PickerInteractive {
    # The picker needs a real console: keyboard input that is not redirected,
    # in a session not started with -NonInteractive.
    [OutputType([bool])]
    param()
    try {
        [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
            $Host.Name -eq 'ConsoleHost' -and
            -not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^-noni(nteractive)?$' })
    } catch {
        $false
    }
}

function Get-PickerScreenSequence {
    # The picker draws on the terminal's alternate screen (#625), as full-
    # screen console apps do: redraws leave nothing in the scrollback, and the
    # owner's screen comes back when the picker closes. Alternate scroll mode
    # (DECSET 1007) makes the mouse wheel send Up/Down there, so the wheel
    # moves the cursor through the list.
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Enter', 'Exit')][string]$Mode)
    $esc = [char]27
    # Leaving keeps alternate scroll mode: Windows Terminal has it on by
    # default, and turning it off would stop the wheel in less or vim.
    if ($Mode -eq 'Enter') { "$esc[?1049h$esc[?1007h" } else { "$esc[?1049l" }
}

# SGR foreground codes for the console colors the screen uses.
$script:PickerSgr = @{
    Black = 30; DarkRed = 31; DarkGreen = 32; DarkYellow = 33; DarkBlue = 34; DarkMagenta = 35; DarkCyan = 36; Gray = 37
    DarkGray = 90; Red = 91; Green = 92; Yellow = 93; Blue = 94; Magenta = 95; Cyan = 96; White = 97
}

function ConvertTo-PickerFrame {
    <#
    .SYNOPSIS
        One screen of Format-PickerScreen lines as a single string of VT
        sequences, written in one call (#645). A line per Write-Host flashed
        as the console drew each one, and a wheel notch (three keys) drew the
        screen three times.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][object[]]$Lines, [Parameter(Mandatory)][int]$Width)
    $esc = [char]27
    $sgr = { param($color, [int]$offset = 0) $code = $script:PickerSgr[[string]$color]; if (-not $code) { $code = 37 }; "$esc[$($code + $offset)m" }
    $sb = [System.Text.StringBuilder]::new()
    # Synchronized output (DECSET 2026): the terminal shows the frame only
    # when it is complete. A terminal without it ignores the sequence.
    [void]$sb.Append("$esc[?2026h$esc[H")
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]
        if ($line.Highlight) {
            # Black text on the row's color, as the cursor row has always been.
            [void]$sb.Append("$esc[30m").Append((& $sgr $line.Color 10)).Append($line.Text)
        } elseif ($line.PSObject.Properties['Segments'] -and $line.Segments) {
            $used = 0
            foreach ($segment in $line.Segments) {
                $piece = $segment.Text
                if ($used + $piece.Length -gt $Width) { $piece = $piece.Substring(0, [Math]::Max(0, $Width - $used)) }
                [void]$sb.Append((& $sgr $segment.Color)).Append($piece)
                $used += $piece.Length
            }
        } else {
            [void]$sb.Append((& $sgr $line.Color)).Append($line.Text)
        }
        # Reset, then clear to the end of the row; no newline after the last
        # row, which would scroll the screen up by one.
        [void]$sb.Append("$esc[0m$esc[K")
        if ($i -lt $Lines.Count - 1) { [void]$sb.Append("`r`n") }
    }
    # Clear below the last row: a window made taller keeps no stale rows.
    [void]$sb.Append("$esc[J$esc[?2026l")
    $sb.ToString()
}

function Write-PickerScreen {
    <#
    .SYNOPSIS
        Draw the picker's current screen: one write of color codes on the
        alternate screen, or Write-Host lines where the console has none.
    #>
    param(
        [Parameter(Mandatory)][object]$State,
        [Parameter(Mandatory)][int]$Width,
        [Parameter(Mandatory)][int]$Height,
        [Parameter(Mandatory)][bool]$Alternate
    )
    # Not @(Format-PickerScreen ...): it returns its lines as one array, and
    # @( ) would nest that in another, drawn as "System.Object[]" (#689).
    $screen = Format-PickerScreen -State $State -Width $Width -Height $Height
    if ($Alternate) {
        # Straight to the console: the host would strip the color
        # codes under NO_COLOR or PlainText rendering. The console
        # writes UTF-8 while the picker runs (Show-PackagePicker sets it).
        [Console]::Out.Write((ConvertTo-PickerFrame -Lines $screen -Width $Width))
        [Console]::Out.Flush()
        return
    }
    try { [Console]::SetCursorPosition(0, 0) } catch { Clear-Host }
    foreach ($line in $screen) {
        if ($line.Highlight) {
            Write-Host $line.Text -ForegroundColor Black -BackgroundColor $line.Color
        } elseif ($line.PSObject.Properties['Segments'] -and $line.Segments) {
            # A line drawn in several colors (the legend).
            $used = 0
            foreach ($segment in $line.Segments) {
                $piece = $segment.Text
                if ($used + $piece.Length -gt $Width) { $piece = $piece.Substring(0, [Math]::Max(0, $Width - $used)) }
                Write-Host $piece -ForegroundColor $segment.Color -NoNewline
                $used += $piece.Length
            }
            Write-Host (' ' * [Math]::Max(0, $Width - $used))
        } else {
            Write-Host $line.Text -ForegroundColor $line.Color
        }
    }
}

function Get-PickerInstalledMarkerPath {
    # A file under the owner's local app data that records that the picker
    # has installed on this machine, so the next run starts from what is
    # installed (#645). $null when there is no local app data folder.
    [OutputType([string])]
    param()
    if ($script:PickerInstalledMarkerPath) { return $script:PickerInstalledMarkerPath }   # tests
    $local = [Environment]::GetFolderPath('LocalApplicationData')
    if ($local) { Join-Path $local 'MarkMichaelis.ScoopBucket\picker-installed' } else { $null }
}

function Set-PickerInstalledMarker {
    # Record a picker install on this machine. A failure only means the next
    # run starts from the default set again.
    param()
    $marker = Get-PickerInstalledMarkerPath
    if (-not $marker) { return }
    try {
        New-Item -ItemType Directory -Path (Split-Path -Parent $marker) -Force | Out-Null
        Set-Content -LiteralPath $marker -Value (Get-Date -Format o) -Encoding utf8
    } catch { Write-Verbose "Could not record the picker install at ${marker}: $_" }
}

function Show-PackagePicker {
    <#
    .SYNOPSIS
        Run the picker in the console. Returns the plan (Get-PickerPlan), or
        $null when the owner cancels.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Catalog,
        [hashtable]$Installed = @{},
        [hashtable]$Detail = @{}
    )
    $marker = Get-PickerInstalledMarkerPath
    $state = New-PickerState -Catalog $Catalog -Installed $Installed -Detail $Detail -Rerun ([bool]$marker -and (Test-Path -LiteralPath $marker))
    $cursorWasVisible = $true
    try { $cursorWasVisible = [Console]::CursorVisible; [Console]::CursorVisible = $false } catch { }
    $alternate = $false
    try { $alternate = [bool]$Host.UI.SupportsVirtualTerminal } catch { }
    # UTF-8 output for the arrows and checkmarks, restored on the way out;
    # the console's default code page would mangle them.
    $savedEncoding = $null
    if ($alternate) {
        try { $savedEncoding = [Console]::OutputEncoding; [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) } catch { $savedEncoding = $null }
        [Console]::Write((Get-PickerScreenSequence -Mode Enter))
    }
    try {
        Clear-Host
        while ($true) {
            $height = 30; $width = 100
            try { $height = [Console]::WindowHeight; $width = [Console]::WindowWidth - 1 } catch { }
            Write-PickerScreen -State $state -Width $width -Height $height -Alternate $alternate
            # Every key already waiting is applied before the next draw, so a
            # wheel notch or a held arrow costs one redraw, not one per key (#645).
            do {
                $wasReview = $state.Mode -eq 'Review'
                $result = Invoke-PickerKey -State $state -Key ([Console]::ReadKey($true))
                # Keys typed ahead before the review was drawn are dropped (#628).
                if (-not $wasReview -and $state.Mode -eq 'Review') { while ([Console]::KeyAvailable) { $null = [Console]::ReadKey($true) } }
                switch ($result) {
                    'Cancel'  { return $null }
                    'Confirm' { return Get-PickerPlan -State $state }
                }
            } while ([Console]::KeyAvailable)
        }
    } finally {
        try { [Console]::CursorVisible = $cursorWasVisible } catch { }
        if ($alternate) { [Console]::Write((Get-PickerScreenSequence -Mode Exit)) } else { Clear-Host }
        if ($savedEncoding) { try { [Console]::OutputEncoding = $savedEncoding } catch { } }
    }
}
