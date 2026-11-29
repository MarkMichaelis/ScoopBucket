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
    # share the AllUsers module folder, so one install serves both. On by
    # default (owner's call), and can be turned off on its own.
    [Package]@{
        Name        = 'Az PowerShell module'
        Installer   = 'custom'
        UpdateMode  = 'Reinstall'  # the install script installs or upgrades; VerifyScript gates it.
        Notes       = 'The Az rollup (Az.Accounts, Az.Compute, Az.Resources, ... about 80 modules) from the PowerShell Gallery, for all users. Installed under PowerShell 7, so it lands in $env:ProgramFiles\PowerShell\Modules, which PowerShell 7 and 7-preview both load from (Windows PowerShell 5.1 does not). Moved out of developer\PowerShellSetup.ps1 so it can be deselected (#582). Re-runs install only when the gallery has a newer version than the newest installed one, so a second run downloads nothing; older versions stay side by side, as Install-Module leaves them.'
        CustomInstallScript = {
            $installed = Get-Module -ListAvailable -Name Az | Sort-Object Version -Descending | Select-Object -First 1
            $latest = Find-Module -Name Az -Repository PSGallery -ErrorAction Stop
            if (-not $installed -or [version]$latest.Version -gt $installed.Version) {
                # -Force only suppresses the untrusted-repository and NuGet
                # provider prompts (#582: never block unattended); the version
                # check above is what keeps a re-run from reinstalling.
                Install-Module -Name Az -RequiredVersion $latest.Version -Repository PSGallery -Scope AllUsers -AllowClobber -Force -ErrorAction Stop
            }
        }
        VerifyScript = { [bool](Get-Module -ListAvailable -Name Az) }
    }
    # Windows ships PowerShell 5.1; this sets up its modules and profile.
    [Package]@{ Name = 'Windows PowerShell 5.1 modules'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShellWindows'; Default = $false }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'PowerShell'
