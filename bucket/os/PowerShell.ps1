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
    # Azure PowerShell (#582): a companion of both PowerShell 7 editions. On by
    # default (owner's call), and can be turned off on its own. Installed for
    # all users into every PowerShell host: PowerShell 7 and 7-preview share
    # $env:ProgramFiles\PowerShell\Modules; Windows PowerShell 5.1 reads
    # $env:ProgramFiles\WindowsPowerShell\Modules.
    [Package]@{
        Name        = 'Az PowerShell module'
        Installer   = 'custom'
        UpdateMode  = 'Reinstall'  # the install script installs or upgrades; VerifyScript gates it.
        Notes       = 'The Az rollup (Az.Accounts, Az.Compute, Az.Resources, ... about 80 modules) from the PowerShell Gallery, -Scope AllUsers, so it needs an elevated session. Installed into each PowerShell host on the machine, by running that host: PowerShell 7 (one install serves 7 and 7-preview, which share $env:ProgramFiles\PowerShell\Modules) and Windows PowerShell 5.1 ($env:ProgramFiles\WindowsPowerShell\Modules). Moved out of developer\PowerShellSetup.ps1 so it can be deselected (#582). Each host installs only when the gallery has a newer Az than the newest one in its all-users folder, so a second run downloads nothing; older versions stay side by side, as Install-Module leaves them.'
        CustomInstallScript = {
            if (-not (Test-IsElevated)) {
                throw 'Az PowerShell module installs for all users (-Scope AllUsers) and needs an elevated session. Re-run Install-Package from an elevated PowerShell.'
            }
            # Runs inside each host, so Install-Module writes that host's own
            # all-users folder.
            $perHost = {
                $ErrorActionPreference = 'Stop'
                $ProgressPreference = 'SilentlyContinue'
                if ($PSVersionTable.PSEdition -eq 'Desktop') {
                    # Launched from pwsh, Windows PowerShell inherits pwsh's
                    # module paths; drop them so 5.1 loads its own PowerShellGet.
                    $env:PSModulePath = (($env:PSModulePath -split ';') | Where-Object { $_ -and ($_ -notmatch '\\PowerShell\\' -or $_ -match '\\WindowsPowerShell\\') }) -join ';'
                    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                    if (-not (Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue)) {
                        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope AllUsers -Force | Out-Null
                    }
                    $modules = Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules'
                } else {
                    $modules = Join-Path $env:ProgramFiles 'PowerShell\Modules'
                }
                $installed = Get-ChildItem -Path (Join-Path $modules 'Az') -Directory -ErrorAction SilentlyContinue |
                    ForEach-Object { $_.Name -as [version] } | Where-Object { $_ } | Sort-Object -Descending | Select-Object -First 1
                $latest = Find-Module -Name Az -Repository PSGallery
                if (-not $installed -or [version]$latest.Version -gt $installed) {
                    Write-Host "  Installing Az $($latest.Version) for $($PSVersionTable.PSEdition) PowerShell $($PSVersionTable.PSVersion) (all users)"
                    # -Force only suppresses the untrusted-repository and NuGet
                    # prompts so an unattended run never blocks; the version
                    # check above is what keeps a re-run from reinstalling.
                    Install-Module -Name Az -RequiredVersion $latest.Version -Repository PSGallery -Scope AllUsers -AllowClobber -Force
                }
            }
            $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($perHost.ToString()))
            # PowerShell 7 and 7-preview share one folder, so the first one found
            # installs for both.
            $pwsh = @('PowerShell\7\pwsh.exe', 'PowerShell\7-preview\pwsh.exe') |
                ForEach-Object { Join-Path $env:ProgramFiles $_ } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
            $hostsFound = @($pwsh, $windowsPowerShell | Where-Object { $_ -and (Test-Path -LiteralPath $_) })
            if (-not $hostsFound) { throw 'Az PowerShell module: no PowerShell host found to install into.' }
            foreach ($exe in $hostsFound) {
                & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded
                if ($LASTEXITCODE -ne 0) { throw "Az PowerShell module: install under $exe exited with code $LASTEXITCODE." }
            }
        }
        # Every host present must have Az in its all-users folder.
        VerifyScript = {
            $folders = @('PowerShell\Modules\Az')
            if (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')) { $folders += 'WindowsPowerShell\Modules\Az' }
            -not @($folders | Where-Object { -not (Get-ChildItem -Path (Join-Path $env:ProgramFiles $_) -Directory -ErrorAction SilentlyContinue) })
        }
    }
    # Windows ships PowerShell 5.1; this sets up its modules and profile.
    [Package]@{ Name = 'Windows PowerShell 5.1 modules'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShellWindows'; Default = $false }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'PowerShell'
