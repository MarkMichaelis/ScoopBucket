<#
.SYNOPSIS
    Decides what "Validate Package Installs" installs, in which job, and when
    it must stop. Dot-source it; it only defines data and functions.
.DESCRIPTION
    Shared by Test-Installs.ps1, Get-PackageCommands.ps1, the workflow and the
    tests that run after the installs, so that they all agree on which packages
    belong to a job (#578).
#>

# ============================================================================
# CI Skip List -- packages that cannot install on a headless Windows Server
# ============================================================================
# Key = package id. These are marked 'untested' instead of 'fail' so the build
# stays green while still documenting coverage gaps. A package can also carry its
# own reason in its bundle (CISkip); use this list only when the reason is about
# the runner and not about the package.
#
# Reasons a package ends up here:
#   - winget "No applicable installer found" -- only user-scope MSIX/APPX available
#   - Requires GUI session, license activation, or interactive prompts
#   - winget resolves a machine-context MSIX -- winget finds AND hash-verifies an
#     applicable installer, but provisioning needs runFullTrust on an interactive
#     desktop with sideloading, so headless runners return
#     APPINSTALLER_CLI_ERROR_INSTALL_SYSTEM_NOT_SUPPORTED (-1978334957). See #85, #465.

$script:CISkipPackages = @{
    # winget: user-scope-only MSIX apps (no machine-scope MSI/EXE installer)
    'Pushbullet.Pushbullet'         = 'User-scope MSIX only -- no machine installer; no msstore/scoop/choco alternative (#8)'
    # winget: GUI app requiring VCRedist + an interactive/desktop session
    'Warp.Warp'                     = 'GUI terminal; pulls a VCRedist dependency and expects a desktop session -- installer returns -1/0xFFFFFFFF on the headless Server runner (persistently flaky). Revisit if upstream ships a headless-clean installer (#322)'
    # choco: CI-incompatible
    'Office365ProPlus'              = 'Requires GUI session and license activation (exit 17004)'
    # scoop: wraps a user-scope winget nullsoft app not yet validated headless
    'MarkMichaelis/Gemini'          = 'Wraps winget Google.GeminiDesktop, a user-scope nullsoft installer (#534) not yet validated on a headless Server runner. It replaced the browser-watch installer that needed an interactive Download click (#25, #26). Drop this skip, together with the AIAgents Gemini CISkip, once a validate-installs run proves it installs headless.'
    # winget: machine-scope MSIX, same provisioning shape as Claude Desktop (#85) --
    # runFullTrust requires an interactive desktop with sideloading enabled;
    # fails headless Server runners with APPINSTALLER_CLI_ERROR_INSTALL_SYSTEM_NOT_SUPPORTED
    'Notion.Notion'                 = 'Machine-scope winget install resolves an MSIX (unscoped default is nullsoft/per-user); same #85 shape as Claude Desktop on a headless runner (#465). Do NOT "fix" this with Scope=user -- that silently changes the installed artifact to the per-user nullsoft build; see the Notion Notes in bucket/ClientBasePackages.ps1'
    'Microsoft.Teams'               = 'MSIX-only client (no EXE fallback available via Scope=user); same #85 shape as Claude Desktop on a headless runner (#465)'
    # scoop: its installer is a wizard, started with no arguments
    'MarkMichaelis/McAfeeUninstall' = 'Starts the McAfee removal wizard (MCPR.exe), which opens a window and waits for a person; it has no silent mode (#578)'
}

# ============================================================================
# Limits
# ============================================================================
# The install budget plus one package that runs into its own time limit must fit
# in the job's timeout-minutes, with time left for the checks and the uploads.
# InstallValidation.Tests.ps1 compares these with the workflow.
$script:InstallBudgetMinutes = 60
$script:MinimumFreeGB        = 5     # below this the runner cannot write its own log

# Bundles that are big enough for a machine of their own. All the others share
# one, so a new bundle is always in a job.
$script:OwnJobBundles = @('AIAgents', 'ClientBasePackages', 'DeveloperBasePackages', 'OSBasePackages')

function Get-InstallPlan {
    <#
    .SYNOPSIS
        Says for each package of Get-Package which bundle installs it (Owner), and
        why it is not installed at all (SkipReason; empty = install it).
    #>
    param([Parameter(Mandatory)][object[]]$Package)

    $bundles = @($Package.Bundle | Select-Object -Unique)
    $plan = foreach ($p in $Package) {
        $installerType = switch ($p.Installer) {
            'winget'    { if ($p.Source -eq 'msstore') { 'winget-store' } else { 'winget' } }
            'npmGlobal' { 'npm' }
            default     { $p.Installer }
        }
        # Custom packages can have no id; the name is unique within a bundle.
        $id = if ($p.Id) { [string]$p.Id } else { [string]$p.Name }
        $nested = if ($installerType -eq 'scoop' -and $id -match '^MarkMichaelis/(.+)$') { $Matches[1] }

        $reason = if ($nested -and $nested -in $bundles) { "Bundle; its packages are tested as part of $nested" }
            elseif (-not $p.Default) { 'Not installed by default' }
            elseif ($p.CISkip) { [string]$p.CISkip }
            elseif ($script:CISkipPackages.ContainsKey($id)) { $script:CISkipPackages[$id] }
            elseif ($installerType -eq 'winget-store') { 'Microsoft Store auth unavailable in CI' }
            elseif ($installerType -notin 'winget', 'scoop', 'choco') { "Not tested: this check cannot install '$installerType' packages" }
            else { '' }

        [pscustomobject]@{
            Name            = $p.Name
            PackageId       = $id
            InstallerType   = $installerType
            Scope           = if ($p.Scope) { $p.Scope } else { 'machine' }
            SourceScript    = "$($p.Bundle).ps1"
            AdditionalArgs  = ''
            WingetExtraArgs = @($p.WingetExtraArgs)
            Bundle          = $p.Bundle
            Owner           = $p.Bundle
            SkipReason      = $reason
        }
    }

    # A package that several bundles list is installed by one of them only: the
    # first by name that really installs it.
    foreach ($same in ($plan | Group-Object InstallerType, PackageId)) {
        $owner = $same.Group | Sort-Object @{ e = { [bool]$_.SkipReason } }, Bundle | Select-Object -First 1
        foreach ($entry in $same.Group) { $entry.Owner = $owner.Bundle }
    }
    return $plan
}

function Get-InstallJobs {
    <#
    .SYNOPSIS
        Groups the bundles into jobs, in the shape of a workflow matrix.
    #>
    param([Parameter(Mandatory)][string[]]$Bundle)

    $all = @($Bundle | Sort-Object -Unique)
    foreach ($b in $all | Where-Object { $_ -in $script:OwnJobBundles }) {
        [pscustomobject]@{ name = $b; bundles = $b }
    }
    $rest = @($all | Where-Object { $_ -notin $script:OwnJobBundles })
    if ($rest) { [pscustomobject]@{ name = 'Others'; bundles = $rest -join ',' } }
}

function Get-FreeSpaceGB {
    $drive = if ($env:SystemDrive) { $env:SystemDrive } else { '/' }
    [math]::Round([IO.DriveInfo]::new($drive).AvailableFreeSpace / 1GB, 1)
}

function Get-InstallStopReason {
    <#
    .SYNOPSIS
        Returns why no further package may be installed, or nothing.
    #>
    param(
        [Parameter(Mandatory)][double]$ElapsedMinutes,
        [Parameter(Mandatory)][double]$FreeGB
    )
    if ($FreeGB -lt $script:MinimumFreeGB) {
        return "Only $FreeGB GB is free on the system drive; at least $script:MinimumFreeGB GB must stay free."
    }
    if ($ElapsedMinutes -ge $script:InstallBudgetMinutes) {
        return "The time budget of $script:InstallBudgetMinutes minutes for installs is used up."
    }
}

function Test-InThisJob {
    <#
    .SYNOPSIS
        True when this job must judge the package: Test-Installs.ps1 has a result
        for it. Without results every package counts, so that a missing file
        cannot hide a failure.
    .DESCRIPTION
        Leaves out packages that were not reached. Their job already fails, with
        the reason, and a second failure would point at the wrong cause.
    #>
    param([Parameter(Mandatory)][string]$PackageId)

    $path = Join-Path $env:TEMP 'ScoopBucket\test-results\latest.json'
    if (-not (Test-Path -LiteralPath $path)) { return $true }
    $ids = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json |
        Where-Object { $_.InstallerType -ne 'verification' -and $_.Status -ne 'not-reached' } |
        ForEach-Object PackageId
    return (@($ids) -contains $PackageId)
}
