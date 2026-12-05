#Requires -Version 7
<#
.SYNOPSIS
    Set up this machine to host the ephemeral Windows GitHub Actions runner.

.DESCRIPTION
    Idempotent and safe to rerun; each step is skipped when already done.

      1. Enable the Windows "Containers" feature (with -NoRestart).
         If that leaves a reboot pending, the script STOPS and says so. It
         never reboots and never schedules a reboot. Reboot when convenient,
         then run it again.
      2. Install Docker Engine (static binaries, Windows-containers mode) as
         the "docker" service.
      3. Store the GitHub token (DPAPI, machine scope; folder ACL'd to SYSTEM
         and Administrators).
      4. Build the runner image from the Dockerfile beside this script.
      5. Copy the launcher to %ProgramData%\scoop-runner\bin and register the
         "ScoopBucket ephemeral runner" scheduled task (at startup, as SYSTEM),
         then start it.

    Must run elevated. Never prompts: when the token is needed and missing it
    fails, naming -Token / $env:SCOOP_RUNNER_TOKEN.

.PARAMETER Token
    Fine-grained PAT for MarkMichaelis/ScoopBucket with repository permission
    "Administration: read and write" (needed to create JIT runners). Only
    required the first time, or to replace the stored token. Defaults to
    $env:SCOOP_RUNNER_TOKEN.
#>
[CmdletBinding()]
param(
    [string]$Token = $env:SCOOP_RUNNER_TOKEN,
    [string]$Image = 'scoop-runner:ltsc2025',
    [string]$DataRoot = 'D:\docker'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Run Install-RunnerHost.ps1 from an elevated PowerShell.' }

$root = Join-Path $env:ProgramData 'scoop-runner'
$tokenPath = Join-Path $root 'token.bin'
$taskName = 'ScoopBucket ephemeral runner'

# --- 1. Containers feature --------------------------------------------------
$containers = Get-WindowsOptionalFeature -Online -FeatureName Containers
if ($containers.State -ne 'Enabled') {
    Write-Host 'Enabling the Containers feature (no restart)...'
    $result = Enable-WindowsOptionalFeature -Online -FeatureName Containers -All -NoRestart
    if ($result.RestartNeeded) {
        Write-Warning 'The Containers feature needs a reboot to finish. This script does not reboot. Reboot when convenient, then run Install-RunnerHost.ps1 again.'
        return
    }
}
$hyperV = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Hyper-V
if ($hyperV.State -ne 'Enabled') {
    throw 'Hyper-V is not enabled; it is needed for --isolation=hyperv. Enable it (it needs a reboot) and rerun.'
}

# --- 2. Docker Engine ---------------------------------------------------------
$dockerDir = Join-Path $env:ProgramFiles 'Docker'
$dockerd = Join-Path $dockerDir 'dockerd.exe'
if (-not (Test-Path -LiteralPath $dockerd)) {
    $index = 'https://download.docker.com/win/static/stable/x86_64/'
    $latest = (Invoke-WebRequest $index -UseBasicParsing).Links.href |
        Where-Object { $_ -match '^docker-(\d+\.\d+\.\d+)\.zip$' } |
        Sort-Object { [version]($_ -replace '^docker-|\.zip$') } |
        Select-Object -Last 1
    if (-not $latest) { throw "No docker-*.zip found at $index" }
    Write-Host "Installing Docker Engine from $latest..."
    $zip = Join-Path $env:TEMP $latest
    Invoke-WebRequest ($index + $latest) -OutFile $zip -UseBasicParsing
    Expand-Archive $zip -DestinationPath $env:ProgramFiles -Force   # zip holds a docker\ folder
    Remove-Item $zip
}
$machinePath = [Environment]::GetEnvironmentVariable('Path', 'Machine')
if (($machinePath -split ';') -notcontains $dockerDir) {
    [Environment]::SetEnvironmentVariable('Path', "$machinePath;$dockerDir", 'Machine')
}
if (($env:Path -split ';') -notcontains $dockerDir) { $env:Path += ";$dockerDir" }
# Images live on the data drive, not C:. Merge into any existing daemon.json.
$configDir = Join-Path $env:ProgramData 'docker\config'
$configPath = Join-Path $configDir 'daemon.json'
if (-not (Test-Path -LiteralPath $configDir)) { New-Item -ItemType Directory -Path $configDir -Force | Out-Null }
$config = if (Test-Path -LiteralPath $configPath) { Get-Content -Raw $configPath | ConvertFrom-Json -AsHashtable } else { @{} }
if ($config['data-root'] -ne $DataRoot) {
    $config['data-root'] = $DataRoot
    $config | ConvertTo-Json | Set-Content -LiteralPath $configPath -Encoding utf8NoBOM
    if ((Get-Service docker -ErrorAction SilentlyContinue).Status -eq 'Running') { Restart-Service docker }
}
if (-not (Get-Service docker -ErrorAction SilentlyContinue)) {
    & $dockerd --register-service
    if ($LASTEXITCODE -ne 0) { throw "dockerd --register-service failed ($LASTEXITCODE)" }
}
Set-Service docker -StartupType Automatic
if ((Get-Service docker).Status -ne 'Running') { Start-Service docker }
& docker version
if ($LASTEXITCODE -ne 0) { throw 'docker is installed but not answering.' }

# --- 3. Token -----------------------------------------------------------------
if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root | Out-Null }
& icacls $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw "icacls failed on $root ($LASTEXITCODE)" }
Import-Module (Join-Path $PSScriptRoot 'RunnerLauncher.psm1') -Force
if ($Token) {
    Set-StoredRunnerToken -Path $tokenPath -Token $Token
    Write-Host "Stored the runner token in $tokenPath"
}
elseif (-not (Test-Path -LiteralPath $tokenPath)) {
    throw 'No runner token stored. Rerun with -Token <PAT> or set $env:SCOOP_RUNNER_TOKEN (fine-grained PAT, Administration: read and write on the repo).'
}

# --- 4. Runner image ----------------------------------------------------------
& docker image inspect $Image *> $null
if ($LASTEXITCODE -ne 0) {
    Write-Host "Building $Image (pulls servercore:ltsc2025, several GB)..."
    & docker build --isolation=hyperv -t $Image $PSScriptRoot
    if ($LASTEXITCODE -ne 0) { throw "docker build failed ($LASTEXITCODE)" }
}

# --- 5. Launcher task ---------------------------------------------------------
$bin = Join-Path $root 'bin'
if (-not (Test-Path -LiteralPath $bin)) { New-Item -ItemType Directory -Path $bin | Out-Null }
Copy-Item (Join-Path $PSScriptRoot 'RunnerLauncher.psm1'), (Join-Path $PSScriptRoot 'Start-EphemeralRunnerLoop.ps1') $bin -Force

$pwsh = (Get-Command pwsh -ErrorAction Stop).Source
$action = New-ScheduledTaskAction -Execute $pwsh `
    -Argument ('-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $bin 'Start-EphemeralRunnerLoop.ps1'))
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1) -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings `
    -Principal $principal -Force | Out-Null

if ((Get-ScheduledTask -TaskName $taskName).State -ne 'Running') { Start-ScheduledTask -TaskName $taskName }
Write-Host "Done. '$taskName' is running; log: $(Join-Path $root 'launcher.log')"
