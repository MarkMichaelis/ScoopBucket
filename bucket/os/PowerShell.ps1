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
    # Azure PowerShell (#582): a companion of every PowerShell edition here. On
    # by default (owner's call), and can be turned off on its own. Installed for
    # all users into every PowerShell host: PowerShell 7 and 7-preview share
    # $env:ProgramFiles\PowerShell\Modules; Windows PowerShell 5.1 reads
    # $env:ProgramFiles\WindowsPowerShell\Modules.
    [Package]@{
        Name        = 'Az PowerShell module'
        Installer   = 'custom'
        Notes       = 'The Az rollup (Az.Accounts, Az.Compute, Az.Resources, ... about 80 modules) from the PowerShell Gallery, -Scope AllUsers, so it needs an elevated session. Installed into each PowerShell host on the machine, by running that host: PowerShell 7 (one install serves 7 and 7-preview, which share $env:ProgramFiles\PowerShell\Modules) and Windows PowerShell 5.1 ($env:ProgramFiles\WindowsPowerShell\Modules). Moved out of developer\PowerShellSetup.ps1 so it can be deselected (#582). A host installs when it has no Az in its all-users folder or the gallery has a newer one, so a second run downloads nothing; older versions stay side by side, as Install-Module leaves them. Update-Package reruns the install only where Az is already present, and warns rather than fails when it is not elevated. A future Az that drops Windows PowerShell 5.1 support would fail the 5.1 host; the error names that host.'
        CustomInstallScript = {
            if (-not (Test-IsElevated)) {
                throw 'Az PowerShell module installs for all users (-Scope AllUsers) and needs an elevated session. Re-run Install-Package from an elevated PowerShell.'
            }
            # Runs inside each host, so Install-Module writes that host's own
            # all-users folder.
            # Every command is module-qualified: Windows PowerShell 5.1 started
            # -NoProfile autoloads even Join-Path, and another module exporting a
            # command of the same name (IntelliTect.File) can win that lookup.
            $perHost = {
                $ErrorActionPreference = 'Stop'
                $ProgressPreference = 'SilentlyContinue'
                if ($PSVersionTable.PSEdition -eq 'Desktop') {
                    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
                    if (-not (PackageManagement\Get-PackageProvider -ListAvailable -Name NuGet -ErrorAction SilentlyContinue)) {
                        PackageManagement\Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Scope AllUsers -Force | Microsoft.PowerShell.Core\Out-Null
                    }
                    $modules = Microsoft.PowerShell.Management\Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules'
                } else {
                    $modules = Microsoft.PowerShell.Management\Join-Path $env:ProgramFiles 'PowerShell\Modules'
                }
                $installed = Microsoft.PowerShell.Management\Get-ChildItem -Path (Microsoft.PowerShell.Management\Join-Path $modules 'Az') -Directory -ErrorAction SilentlyContinue |
                    Microsoft.PowerShell.Core\ForEach-Object { $_.Name -as [version] } | Microsoft.PowerShell.Core\Where-Object { $_ } | Microsoft.PowerShell.Utility\Sort-Object -Descending | Microsoft.PowerShell.Utility\Select-Object -First 1
                $latest = PowerShellGet\Find-Module -Name Az -Repository PSGallery
                if (-not $installed -or [version]$latest.Version -gt $installed) {
                    "Installing Az $($latest.Version) for $($PSVersionTable.PSEdition) PowerShell $($PSVersionTable.PSVersion) (all users)"
                    # -Force only suppresses the untrusted-repository and NuGet
                    # prompts so an unattended run never blocks; the version
                    # check above is what keeps a re-run from reinstalling.
                    PowerShellGet\Install-Module -Name Az -RequiredVersion $latest.Version -Repository PSGallery -Scope AllUsers -AllowClobber -Force
                } else {
                    "Az $installed is current for $($PSVersionTable.PSEdition) PowerShell $($PSVersionTable.PSVersion)"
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
                $savedModulePath = $env:PSModulePath
                try {
                    # Launched from pwsh, Windows PowerShell would inherit pwsh's
                    # module paths and load its PowerShellGet; start it from the
                    # machine value so it builds its own.
                    if ($exe -eq $windowsPowerShell) { $env:PSModulePath = [Environment]::GetEnvironmentVariable('PSModulePath', 'Machine') }
                    # The caller discards stderr, so fold it in: the host's own
                    # error is what explains a failure.
                    $output = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand $encoded 2>&1 | Out-String
                } finally {
                    $env:PSModulePath = $savedModulePath
                }
                if ($LASTEXITCODE -ne 0) { throw "Az PowerShell module: install under $exe exited with code $LASTEXITCODE.`n$output" }
                Write-Host $output.TrimEnd()
            }
        }
        # Update only where Az already is: a machine where it was deselected or
        # never installed stays that way, and a routine unelevated update warns
        # instead of failing.
        PostUpdateScript = {
            $package = $args[0]
            $present = @('PowerShell\Modules\Az', 'WindowsPowerShell\Modules\Az' |
                Where-Object { Get-ChildItem -Path (Join-Path $env:ProgramFiles $_) -Directory -ErrorAction SilentlyContinue })
            if (-not $present) { return }
            if (-not (Test-IsElevated)) {
                Write-Warning 'Az PowerShell module: not updated -- it is installed for all users, so updating needs an elevated session.'
                return
            }
            & $package.CustomInstallScript $package
        }
        # Every host present must have Az in its all-users folder.
        VerifyScript = {
            $folders = @()
            if (@('PowerShell\7\pwsh.exe', 'PowerShell\7-preview\pwsh.exe' | Where-Object { Test-Path -LiteralPath (Join-Path $env:ProgramFiles $_) })) { $folders += 'PowerShell\Modules\Az' }
            if (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')) { $folders += 'WindowsPowerShell\Modules\Az' }
            $folders.Count -gt 0 -and -not @($folders | Where-Object { -not (Get-ChildItem -Path (Join-Path $env:ProgramFiles $_) -Directory -ErrorAction SilentlyContinue) })
        }
    }
    # Windows ships PowerShell 5.1; this sets up its modules and profile.
    [Package]@{ Name = 'Windows PowerShell 5.1 modules'; Installer = 'scoop'; Id = 'MarkMichaelis/PowerShellWindows'; Default = $false; Companions = @('Az PowerShell module') }
)

Invoke-PackageInstall -Packages $Packages -Bundle 'PowerShell'
