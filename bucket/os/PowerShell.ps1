#requires -Version 7.0
# See OSBasePackages.ps1: stops scoop recording a failed install (#504).

#region MarkMichaelis.ScoopBucket bundle module import (scoop-portable; see README)
$scoopBucketModule = 'MarkMichaelis.ScoopBucket'
$scoopBucketPsd1 = Join-Path $PSScriptRoot "..\..\module\$scoopBucketModule\$scoopBucketModule.psd1"
if (-not (Test-Path $scoopBucketPsd1)) {
    $scoopBucketRoot = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $PSScriptRoot '..\..\..' }
    $scoopBucketFound = Get-ChildItem -Path (Join-Path $scoopBucketRoot "buckets\*\module\$scoopBucketModule\$scoopBucketModule.psd1") -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($scoopBucketFound) { $scoopBucketPsd1 = $scoopBucketFound.FullName }
}
if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module $scoopBucketModule -Force }
#endregion MarkMichaelis.ScoopBucket bundle module import

# PowerShell (#563): the PowerShell editions and their module set-up, shown as
# one group inside OS Base, which installs it. Each item is a manifest of
# this bucket that runs developer\PowerShellSetup.ps1 under that edition.

$Packages = [Package[]]@(
    # PowerShell 7, the default pwsh.
    [Package]@{ Name = 'PowerShellCore'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShellCore'; Companions = @('Az PowerShell module') }
    # Installs side by side with PowerShellCore; making it the default pwsh
    # is #570.
    [Package]@{ Name = 'PowerShellCorePreview'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShellCorePreview'; Default = $false; Companions = @('Az PowerShell module') }
    # Azure PowerShell (#582): a companion of both PowerShell 7 editions, which
    # share $env:ProgramFiles\PowerShell\Modules, so one install serves both. On
    # by default (owner's call), and can be turned off on its own. Not installed
    # for Windows PowerShell 5.1 (owner's call).
    [Package]@{
        Name        = 'Az PowerShell module'
        Installer   = 'custom'
        Notes       = 'The Az rollup (Az.Accounts, Az.Compute, Az.Resources, ... about 80 modules) from the PowerShell Gallery, -Scope AllUsers, so it needs an elevated session. Installed by the bundle''s own PowerShell 7 into $env:ProgramFiles\PowerShell\Modules, which PowerShell 7 and 7-preview share. Windows PowerShell 5.1 is deliberately not a target (#582). Moved out of developer\PowerShellSetup.ps1 so it can be deselected. Installs when that folder has no Az or the gallery has a newer one, so a second run downloads nothing; older versions stay side by side, as Install-Module leaves them. Update-Package reruns the install only where Az is already installed, and warns rather than fails when it is not elevated.'
        CustomInstallScript = {
            # A version folder counts only with its Az.psd1, so a partial
            # (interrupted) install is repaired rather than taken as current.
            $installed = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PowerShell\Modules\Az') -Directory -ErrorAction SilentlyContinue |
                Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'Az.psd1') } |
                ForEach-Object { $_.Name -as [version] } | Where-Object { $_ } | Sort-Object -Descending | Select-Object -First 1
            try {
                $latest = Find-Module -Name Az -Repository PSGallery -ErrorAction Stop
            } catch {
                # Offline with Az already installed: keep it rather than fail.
                if ($installed) {
                    Write-Warning "Az PowerShell module: could not reach the PowerShell Gallery ($($_.Exception.Message)); keeping Az $installed."
                    return
                }
                throw
            }
            if ($installed -and [version]$latest.Version -le $installed) {
                Write-Host "  Az $installed is current"
                return
            }
            # Elevation is needed only to write: a normal-window run with a
            # current Az has nothing to do and must not fail.
            if (-not (Test-IsElevated)) {
                throw "Az PowerShell module: Az $($latest.Version) installs for all users (-Scope AllUsers) and needs an elevated session. Re-run Install-Package from an elevated PowerShell."
            }
            Write-Host "  Installing Az $($latest.Version) for all users (PowerShell 7)"
            # -Force only suppresses the untrusted-repository and NuGet prompts
            # so an unattended run never blocks; the version check above is
            # what keeps a re-run from reinstalling.
            Install-Module -Name Az -RequiredVersion $latest.Version -Repository PSGallery -Scope AllUsers -AllowClobber -Force -ErrorAction Stop
        }
        # Update only where Az is installed: a machine where it was deselected
        # or never installed stays that way, and a routine unelevated update
        # warns instead of failing. Update-Package reports this package as
        # Updated whenever this runs, even when it changed nothing.
        PostUpdateScript = {
            $package = $args[0]
            $present = Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PowerShell\Modules\Az') -Directory -ErrorAction SilentlyContinue |
                Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'Az.psd1') }
            if (-not $present) { return }
            if (-not (Test-IsElevated)) {
                Write-Warning 'Az PowerShell module: not updated -- it is installed for all users, so updating needs an elevated session.'
                return
            }
            & $package.CustomInstallScript $package
        }
        VerifyScript = {
            [bool](Get-ChildItem -Path (Join-Path $env:ProgramFiles 'PowerShell\Modules\Az') -Directory -ErrorAction SilentlyContinue |
                Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'Az.psd1') })
        }
    }
    # Windows ships PowerShell 5.1; this sets up its modules and profile.
    [Package]@{ Name = 'Windows PowerShell 5.1 modules'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShellWindows'; Default = $false }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'PowerShell'
