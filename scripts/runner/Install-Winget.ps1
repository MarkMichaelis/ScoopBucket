#requires -Version 7.0
<#
.SYNOPSIS
    Puts a working winget on the PATH of the Server Core container.
.DESCRIPTION
    App Installer cannot be installed there, because Server Core cannot deploy
    app packages. The winget.exe inside it runs from a plain folder, when the
    DLLs of the packages that it depends on lie beside it. (#730)

    What does not work this way: packages in the MSIX format, and the Microsoft
    Store source, which is removed because it makes every other search fail.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$target = Join-Path $env:ProgramFiles 'winget-portable'
$winget = Join-Path $target 'winget.exe'
if (-not (Test-Path -LiteralPath $winget)) {
    $work = Join-Path ([IO.Path]::GetTempPath()) "winget-$([guid]::NewGuid().ToString('N'))"
    $release = 'https://github.com/microsoft/winget-cli/releases/latest/download'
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

if ((& $winget source list --disable-interactivity) -match '^msstore\s') {
    & $winget source remove --name msstore --disable-interactivity
    if ($LASTEXITCODE -ne 0) { throw "winget could not remove the msstore source: exit $LASTEXITCODE" }
}
& $winget search --id 7zip.7zip --exact --accept-source-agreements --disable-interactivity
if ($LASTEXITCODE -ne 0) { throw "winget does not find a package: exit $LASTEXITCODE" }
