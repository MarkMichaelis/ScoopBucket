Write-Verbose 'Installing and configuring Chocolatey...'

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

Function Install-Chocolatey {
    
    # choco.exe only: the module exports a `choco` wrapper FUNCTION, so a bare
    # Get-Command/Test-Command choco is always true once the module is loaded
    # (#432). Chocolatey is installed on demand since #624, so this guard is
    # what actually installs it.
    $chocoExe = { Get-Command choco.exe -CommandType Application -ErrorAction SilentlyContinue }
    if (-not (& $chocoExe)) {
        $chocoRoot = if ($env:ChocolateyInstall) { $env:ChocolateyInstall } else { Join-Path $env:ProgramData 'chocolatey' }
        $chocoBin = Join-Path $chocoRoot 'bin'
        if (Test-Path -LiteralPath (Join-Path $chocoBin 'choco.exe')) {
            # Installed, only off PATH: repair Machine PATH. Never reinstall or
            # move a working root (#492).
            Write-Warning "Chocolatey is installed at '$chocoRoot' but '$chocoBin' is not on PATH; adding it instead of reinstalling."
        } else {
            if (Test-Path -LiteralPath $chocoRoot) {
                # Leftovers with no choco.exe: the upstream installer refuses any
                # existing root, by returning rather than throwing (#492). A root
                # that still holds installed packages is not a leftover: stop.
                if (Get-ChildItem -LiteralPath (Join-Path $chocoRoot 'lib') -ErrorAction SilentlyContinue | Select-Object -First 1) {
                    throw "'$chocoRoot' has packages under lib\ but no bin\choco.exe. Repair or remove it by hand, then retry."
                }
                $aside = "$chocoRoot.orphaned-$(Get-Date -Format 'yyyyMMddHHmmss')"
                Write-Warning "Moving leftover '$chocoRoot' (no choco.exe) aside to '$aside' so Chocolatey can install."
                Move-Item -LiteralPath $chocoRoot -Destination $aside -ErrorAction Stop
            }
            Write-Output "Installing Chocolatey..."
            [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
            Invoke-WebRequest https://community.chocolatey.org/install.ps1 -UseBasicParsing | Invoke-Expression
        }
        # Persist it too: the caller re-reads PATH from the registry (#624).
        if (Test-Path -LiteralPath $chocoBin) { Add-MachinePath -Path $chocoBin }
        # The upstream installer sets this; the off-PATH branch skips it, and
        # the configuration below needs it.
        if (-not $env:ChocolateyInstall) {
            $env:ChocolateyInstall = $chocoRoot
            [Environment]::SetEnvironmentVariable('ChocolateyInstall', $chocoRoot, 'Machine')
        }
        if (-not (& $chocoExe)) {
            throw "Chocolatey is still not available after running its installer into '$chocoRoot'. See the installer output above."
        }
    }
    Write-Output "Configuring Chocolatey..."
    choco feature enable -n allowglobalconfirmation
    choco feature enable -n allowEmptyChecksums
    choco feature enable -n allowEmptyChecksumsSecure

    #Set environment variables so the above options are true when directly calling Chocolatey functions/commands:
    [Environment]::SetEnvironmentVariable("ChocolateyAllowEmptyChecksums", $true, 'Machine')
    [Environment]::SetEnvironmentVariable("ChocolateyAllowEmptyChecksumsSecure", $true, 'Machine')
    [Environment]::SetEnvironmentVariable("ChocolateyToolsLocation", "$env:ChocolateyInstall\Tools", 'Machine')

    # TODO: Figure repository for API Key
    if (Test-Path C:\data\Profile\ChocolateyAPIKey.txt) {
        Get-Content C:\data\Profile\ChocolateyAPIKey.txt | Foreach-Object { choco setapikey $_ }
    }

    choco install chocolatey-core.extension -y

    choco install au -y # Automatic Chocolatey Package Update

    if (Test-Path C:\Dropbox\Profile\chocolatey.license.xml) {
        [string]$chocolateyLicenseFolder = (Join-Path "$env:ChocolateyInstall" 'License')
        if (-not (Test-Path $chocolateyLicenseFolder)) {
            New-Item -ItemType Directory -Path $chocolateyLicenseFolder -Force | Out-Null
        }
        $licenseLink = Join-Path $chocolateyLicenseFolder 'chocolatey.license.xml'
        if (-not (Test-Path $licenseLink)) {
            New-Item -ItemType SymbolicLink -Path $licenseLink -Target 'C:\Dropbox\Profile\chocolatey.license.xml' | Out-Null
        }
    }

    Import-ChocolateyModule

    # choco tab-completion via Chocolatey's own chocolateyProfile.psm1 (#278).
    # Importing that module registers choco's Register-ArgumentCompleter. There
    # is no `choco completion powershell` subcommand -- the completer ships with
    # Chocolatey itself. Import it for the current session and add an idempotent
    # import to the CurrentUserAllHosts profile so it loads in every host.
    # Best-effort.
    try {
        $chocoProfileModule = Join-Path $env:ChocolateyInstall 'helpers\chocolateyProfile.psm1'
        if (Test-Path $chocoProfileModule) {
            Import-Module $chocoProfileModule -ErrorAction Stop
            $allHostsProfile = $PROFILE.CurrentUserAllHosts
            if (-not (Test-Path $allHostsProfile)) {
                $profileDir = Split-Path -Parent $allHostsProfile
                if ($profileDir -and -not (Test-Path $profileDir)) {
                    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
                }
                New-Item -ItemType File -Path $allHostsProfile -Force | Out-Null
            }
            if (-not (Select-String -Path $allHostsProfile -Pattern 'Import-Module.*chocolateyProfile\.psm1' -Quiet)) {
                Add-Content -Path $allHostsProfile -Value 'Import-Module "$env:ChocolateyInstall\helpers\chocolateyProfile.psm1" -ErrorAction SilentlyContinue'
            }
        }
    } catch {
        Write-Warning "Skipping choco tab-completion activation: $($_.Exception.Message)"
    }
}
Install-Chocolatey
