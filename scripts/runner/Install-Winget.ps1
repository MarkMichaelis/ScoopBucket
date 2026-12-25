#requires -Version 7.0
<#
.SYNOPSIS
    Puts winget on the PATH of the runner's Windows Server container.
.DESCRIPTION
    The image has no App Installer. The winget.exe inside that package runs from
    a plain folder, when the DLLs of the packages that it depends on lie beside
    it. It needs the full Windows Server image: on Server Core it finds packages
    but cannot install one. (#730)
#>
[CmdletBinding()]
param()

# It replaces the settings of winget, so it must not run on a workstation.
if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Install-Winget.ps1 runs only in a job of GitHub Actions.' }

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$target = Join-Path $env:ProgramFiles 'winget-portable'
$winget = Join-Path $target 'winget.exe'
if (-not (Test-Path -LiteralPath $winget)) {
    $work = Join-Path ([IO.Path]::GetTempPath()) "winget-$([guid]::NewGuid().ToString('N'))"
    $release = 'https://github.com/microsoft/winget-cli/releases/download/v1.30.320'
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
        foreach ($file in 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle', 'DesktopAppInstaller_Dependencies.zip') {
            Invoke-WebRequest "$release/$file" -OutFile "$work/$file" -MaximumRetryCount 6 -RetryIntervalSec 15
        }
        [IO.Compression.ZipFile]::ExtractToDirectory("$work/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle", "$work/bundle")
        [IO.Compression.ZipFile]::ExtractToDirectory("$work/DesktopAppInstaller_Dependencies.zip", "$work/dependencies")
        [IO.Compression.ZipFile]::ExtractToDirectory("$work/bundle/AppInstaller_x64.msix", "$work/app")
        foreach ($package in Get-ChildItem "$work/dependencies/x64" -File) {
            $folder = "$work/$($package.BaseName)"
            [IO.Compression.ZipFile]::ExtractToDirectory($package.FullName, $folder)
            Get-ChildItem $folder -Filter *.dll | Where-Object { -not (Test-Path "$work/app/$($_.Name)") } |
                Copy-Item -Destination "$work/app"
        }
        # Outside a package, winget looks for its texts under its own name.
        Copy-Item "$work/app/resources.pri" "$work/app/winget.pri"
        Move-Item "$work/app" $target
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore
    }
}

# The registry too: the module rebuilds its PATH from there after an install.
$links = Join-Path $env:ProgramFiles 'WinGet\Links'
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
$missing = @($target, $links | Where-Object { $_ -notin ($machinePath -split ';') })
if ($missing) {
    [Environment]::SetEnvironmentVariable('Path', (($missing + $machinePath) -join ';'), 'Machine')
}
$env:Path = "$target;$links;$env:Path"
if ($env:GITHUB_PATH) { $target, $links | Out-File -FilePath $env:GITHUB_PATH -Append }

# By default winget unpacks a zip with the Windows shell, which fails in a
# container: "Failed to extract the contents of the archive".
$settings = (& $winget settings export --disable-interactivity | ConvertFrom-Json).userSettingsFile
if (-not $settings) { throw 'winget does not say where its settings file is.' }
New-Item -ItemType Directory -Path (Split-Path $settings) -Force | Out-Null
'{ "installBehavior": { "archiveExtractionMethod": "tar" } }' | Set-Content -LiteralPath $settings

& $winget search --id 7zip.7zip --exact --accept-source-agreements --disable-interactivity
if ($LASTEXITCODE -ne 0) { throw "winget does not find a package: exit $LASTEXITCODE" }
