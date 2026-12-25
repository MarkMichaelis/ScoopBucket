# escape=`
# Ephemeral GitHub Actions runner on Windows Server LTSC 2025.
# Build:  docker build -t scoop-runner:ltsc2025 scripts\runner
# The launcher (Start-EphemeralRunnerLoop.ps1) runs it with a JIT config in
# ACTIONS_RUNNER_INPUT_JITCONFIG; the runner takes one job and the container is removed.
#
# Versions resolve to the latest release at build time. Pin with
#   --build-arg RUNNER_VERSION=2.x.y  PWSH_VERSION=7.x.y  GIT_VERSION=v2.x.y.windows.N
#
# RUN lines use single quotes only: docker hands shell-form RUN to
# powershell -Command as one command line, where double quotes get stripped.

# The full Server image, not servercore: winget picks an installer with the
# Windows.Globalization classes, which Server Core does not have, so there every
# "winget install" stops with 0x80040154 (class not registered). (#730)
FROM mcr.microsoft.com/windows/server:ltsc2025

ARG RUNNER_VERSION=latest
ARG PWSH_VERSION=latest
ARG GIT_VERSION=latest

SHELL ["powershell", "-NoLogo", "-NoProfile", "-Command", "$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'; [Net.ServicePointManager]::SecurityProtocol = 'Tls12';"]

# PowerShell 7 (workflows here use `shell: pwsh`). From the win-x64 zip: 7.7+
# no longer ships an MSI, and the zip exists for every release. Not in Program
# Files\PowerShell\7: a job that installs PowerShell there would close the one
# that runs the container, and with it the runner. (#730)
RUN $tag = if ($env:PWSH_VERSION -eq 'latest') { 'latest' } else { 'tags/v' + $env:PWSH_VERSION }; `
    $rel = Invoke-RestMethod ('https://api.github.com/repos/PowerShell/PowerShell/releases/' + $tag) -Headers @{ 'User-Agent' = 'scoop-runner-build' }; `
    $asset = $rel.assets | Where-Object { $_.name -match '^PowerShell-[\d.]+-win-x64\.zip$' } | Select-Object -First 1; `
    if (-not $asset) { throw ('no matching release asset in ' + $rel.tag_name) }; `
    Invoke-WebRequest $asset.browser_download_url -OutFile C:\pwsh.zip; `
    Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::ExtractToDirectory('C:\pwsh.zip', 'C:\pwsh'); Remove-Item C:\pwsh.zip; `
    & 'C:\pwsh\pwsh.exe' -NoLogo -NoProfile -Command '$PSVersionTable.PSVersion.ToString()'; `
    if ($LASTEXITCODE -ne 0) { throw ('pwsh does not start: ' + $LASTEXITCODE) }; `
    $path = [Environment]::GetEnvironmentVariable('Path', 'Machine'); `
    [Environment]::SetEnvironmentVariable('Path', $path + ';C:\pwsh', 'Machine')

# Git (MinGit: no installer, no UI, and no bash -- shell: bash steps will not work).
RUN $tag = if ($env:GIT_VERSION -eq 'latest') { 'latest' } else { 'tags/' + $env:GIT_VERSION }; `
    $rel = Invoke-RestMethod ('https://api.github.com/repos/git-for-windows/git/releases/' + $tag) -Headers @{ 'User-Agent' = 'scoop-runner-build' }; `
    $asset = $rel.assets | Where-Object { $_.name -match '^MinGit-[\d.]+-64-bit\.zip$' } | Select-Object -First 1; `
    if (-not $asset) { throw ('no matching release asset in ' + $rel.tag_name) }; `
    Invoke-WebRequest $asset.browser_download_url -OutFile C:\mingit.zip; `
    Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::ExtractToDirectory('C:\mingit.zip', 'C:\git'); Remove-Item C:\mingit.zip; `
    $path = [Environment]::GetEnvironmentVariable('Path', 'Machine'); `
    [Environment]::SetEnvironmentVariable('Path', $path + ';C:\git\cmd', 'Machine')

# Actions runner.
RUN $tag = if ($env:RUNNER_VERSION -eq 'latest') { 'latest' } else { 'tags/v' + $env:RUNNER_VERSION }; `
    $rel = Invoke-RestMethod ('https://api.github.com/repos/actions/runner/releases/' + $tag) -Headers @{ 'User-Agent' = 'scoop-runner-build' }; `
    $asset = $rel.assets | Where-Object { $_.name -match '^actions-runner-win-x64-[\d.]+\.zip$' } | Select-Object -First 1; `
    if (-not $asset) { throw ('no matching release asset in ' + $rel.tag_name) }; `
    Invoke-WebRequest $asset.browser_download_url -OutFile C:\runner.zip; `
    Add-Type -AssemblyName System.IO.Compression.FileSystem; [IO.Compression.ZipFile]::ExtractToDirectory('C:\runner.zip', 'C:\actions-runner'); Remove-Item C:\runner.zip

COPY entrypoint.ps1 C:/actions-runner/entrypoint.ps1
WORKDIR C:/actions-runner

ENTRYPOINT ["C:\\pwsh\\pwsh.exe", "-NoLogo", "-NoProfile", "-File", "C:\\actions-runner\\entrypoint.ps1"]
