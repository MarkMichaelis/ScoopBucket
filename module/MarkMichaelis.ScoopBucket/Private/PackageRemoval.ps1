# Uninstalls what the package picker marked with R (#697).
#
# Uninstall-Package is not used here: it resolves a name again, and it removes
# a package's companions too. The picker already knows which bundle owns each
# item, and removes only what the owner marked.

function Split-RemovalPlanByElevation {
    <#
    .SYNOPSIS
        Split the picker's removals into an admin batch and a user batch.
    .DESCRIPTION
        The same rule as installing (Test-PackageNeedsAdmin), except that a
        custom package needs admin unless it declares Scope 'user': its
        uninstall script commonly deletes machine-wide files. Bare manifests
        always need admin, as they do to install.
    #>
    [OutputType([pscustomobject])]
    param([object[]]$Entry = @(), [string[]]$Manifest = @())

    $admin = [System.Collections.Generic.List[object]]::new()
    $user = [System.Collections.Generic.List[object]]::new()
    $labels = [System.Collections.Generic.List[string]]::new()
    $total = 0
    foreach ($e in @($Entry | Where-Object { $_ })) {
        $packages = @(Get-BundlePackageObjects -BundlePath $e.BundlePath)
        $needsAdmin = @($packages | Where-Object {
                (Test-PackageNeedsAdmin -Package $_) -or ($_.Installer -eq 'custom' -and [string]$_.Scope -ne 'user')
            } | ForEach-Object { $_.Name })
        $total += @($e.Names).Count
        $batch = { param($names) [pscustomobject]@{ BundlePath = $e.BundlePath; Bundle = $e.Bundle; Names = @($names) } }
        $adminNames = @($e.Names | Where-Object { $needsAdmin -contains $_ })
        $userNames = @($e.Names | Where-Object { $needsAdmin -notcontains $_ })
        if ($adminNames) { $admin.Add((& $batch $adminNames)); $labels.AddRange([string[]]$adminNames) }
        if ($userNames) { $user.Add((& $batch $userNames)) }
    }
    $manifests = @($Manifest | Where-Object { $_ })
    if ($manifests) { $labels.AddRange([string[]]$manifests) }
    [pscustomobject]@{
        Admin = [pscustomobject]@{ Entries = $admin.ToArray(); Manifests = $manifests; Labels = $labels.ToArray() }
        User  = [pscustomobject]@{ Entries = $user.ToArray(); Manifests = @(); Labels = @() }
        Total = $total + $manifests.Count
    }
}

function Get-ScoopAppScope {
    # Where scoop holds an app: 'global' (uninstalled with -g) or 'user'.
    # Global first, as Get-ScoopScopeRoot explains.
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Name)
    foreach ($root in @((Get-ScoopScopeRoot).Global)) {
        if ($root -and (Test-Path -LiteralPath (Join-Path $root "apps\$Name"))) { return 'global' }
    }
    'user'
}

function Invoke-RemovalBatch {
    <#
    .SYNOPSIS
        Uninstall one batch of the picker's removals. Returns a [PackageResult]
        row for each item; a failure is a Failed row, and the rest carry on.
    #>
    [OutputType([PackageResult])]
    param([Parameter(Mandatory)][object]$Batch, [switch]$DryRun, [switch]$SkipCompletion)

    $run = {
        param([object[]]$Packages, [string]$Bundle, [string[]]$Names)
        # No names would mean the whole bundle to Invoke-PackageUninstall, and
        # it says nothing about a name that it does not know.
        $known = @($Names | Where-Object { $_ -and $Packages.Name -contains $_ })
        foreach ($n in @($Names | Where-Object { $_ -and $known -notcontains $_ })) {
            New-BundleDispatchFailure -Bundle $Bundle -Name $n -Operation 'Uninstall' -Message "bundle '$Bundle' does not declare it"
        }
        if ($known.Count -eq 0) { return }
        try {
            # Silent: the caller reports each Failed row as an error, once.
            Invoke-PackageUninstall -Packages $Packages -Bundle $Bundle -Name $known -DryRun:$DryRun -SkipCompletion:$SkipCompletion -ErrorAction SilentlyContinue |
                ForEach-Object { if ($_ -and $_.GetType().Name -eq 'PackageResult') { $_ } else { $_ | Out-Host } }
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            foreach ($n in $known) { New-BundleDispatchFailure -Bundle $Bundle -Name $n -Operation 'Uninstall' -Message $_.Exception.Message }
        }
    }
    foreach ($e in @($Batch.Entries | Where-Object { $_ })) {
        & $run @(Get-BundlePackageObjects -BundlePath $e.BundlePath) $e.Bundle @($e.Names)
    }
    # A bare manifest is a scoop app of this bucket.
    foreach ($m in @($Batch.Manifests | Where-Object { $_ })) {
        & $run @([Package]@{ Name = $m; Installer = 'scoop'; Id = "MarkMichaelis/$m"; Scope = (Get-ScoopAppScope -Name $m) }) '(manifest)' @($m)
    }
}
