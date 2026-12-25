<#
.SYNOPSIS
    Keep one ephemeral GitHub Actions runner available, each job in a fresh
    Hyper-V isolated Windows Server container.

.DESCRIPTION
    Forever: check Docker can start the image, ask GitHub for a just-in-time
    (single-use) runner config, then `docker run --rm` the runner image with it.
    The container takes exactly one job, exits, and is deleted; the loop then
    starts the next one.

    Runs unattended (a scheduled task at startup, as SYSTEM -- see
    Install-RunnerHost.ps1). It never prompts. Errors, and containers that exit
    too soon to have run a job, are logged and retried with a capped back-off.

.PARAMETER MaxIterations
    Stop after this many containers. 0 (default) runs forever. For testing.
#>
[CmdletBinding()]
param(
    [string]$Owner = 'MarkMichaelis',
    [string]$Repo = 'ScoopBucket',
    [string]$Image = 'scoop-runner:ltsc2025',
    [string[]]$Label = @('self-hosted', 'Windows', 'X64', 'servercore-ltsc2025'),
    [string]$NamePrefix = $env:COMPUTERNAME.ToLowerInvariant(),
    [string]$TokenPath = (Join-Path $env:ProgramData 'scoop-runner\token.bin'),
    [string]$LogPath = (Join-Path $env:ProgramData 'scoop-runner\launcher.log'),
    [string]$DockerPath = (Join-Path $env:ProgramFiles 'Docker\docker.exe'),
    [string]$Memory = '8g',
    [int]$Cpus = 4,
    [int]$MaxIterations = 0
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'RunnerLauncher.psm1') -Force

# Always the Docker Engine service installed by Install-RunnerHost.ps1, never
# whatever docker.exe or context comes first on PATH.
$env:DOCKER_HOST = 'npipe:////./pipe/docker_engine'
Remove-Item Env:DOCKER_CONTEXT -ErrorAction SilentlyContinue

function Write-LauncherLog([string]$Message) {
    $line = '{0:u} {1}' -f (Get-Date).ToUniversalTime(), $Message
    Write-Host $line
    Add-Content -LiteralPath $LogPath -Value $line
}

$logDir = Split-Path -Parent $LogPath
if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Path $logDir -Force | Out-Null }

$delay = 15
$iteration = 0
while ($MaxIterations -eq 0 -or $iteration -lt $MaxIterations) {
    $iteration++
    # Keep one previous log; cap each at 10 MB.
    if ((Test-Path -LiteralPath $LogPath) -and (Get-Item -LiteralPath $LogPath).Length -gt 10MB) {
        Move-Item -LiteralPath $LogPath -Destination "$LogPath.1" -Force
    }
    try {
        # Probe Docker before asking GitHub, so a Docker outage (or the task
        # beating the docker service at boot) does not leave offline runners.
        if (-not (Test-Path -LiteralPath $DockerPath)) { throw "docker not found at $DockerPath" }
        $imageId = & $DockerPath image ls -q $Image 2>&1
        if ($LASTEXITCODE -ne 0) { throw "docker is not answering: $imageId" }
        if (-not $imageId) { throw "image $Image is missing; run Install-RunnerHost.ps1" }

        $token = Get-StoredRunnerToken -Path $TokenPath
        $name = New-RunnerName -Prefix $NamePrefix
        $env:ACTIONS_RUNNER_INPUT_JITCONFIG = Get-RunnerJitConfig -Owner $Owner -Repo $Repo -Token $token -Name $name -Label $Label
        $token = $null
        Write-LauncherLog "Starting $name"
        $dockerArgs = New-RunnerDockerArgument -Image $Image -Memory $Memory -Cpus $Cpus
        $started = Get-Date
        $ranJob = $false
        & $DockerPath @dockerArgs 2>&1 | ForEach-Object {
            if ("$_" -match 'Running job:') { $ranJob = $true }
            Add-Content -LiteralPath $LogPath -Value "  $_"
        }
        $exitCode = $LASTEXITCODE
        $elapsed = (Get-Date) - $started
        if (Test-RunnerRunFailed -ExitCode $exitCode -Duration $elapsed -RanJob:$ranJob) {
            throw ('{0} exited with {1} after {2:N0} s' -f $name, $exitCode, $elapsed.TotalSeconds)
        }
        Write-LauncherLog "$name finished"
        $delay = 15
    }
    catch {
        Write-LauncherLog "Error: $($_.Exception.Message); retrying in $delay s"
        Start-Sleep -Seconds $delay
        $delay = [Math]::Min($delay * 2, 600)
    }
    finally {
        Remove-Item Env:ACTIONS_RUNNER_INPUT_JITCONFIG -ErrorAction SilentlyContinue
    }
}
