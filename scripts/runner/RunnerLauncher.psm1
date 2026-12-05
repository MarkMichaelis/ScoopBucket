Set-StrictMode -Version Latest

# Helpers for the ephemeral GitHub Actions runner launcher. Kept free of side
# effects (other than the token file and the REST call) so they can be tested
# without Docker.

function New-RunnerName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Prefix)
    $suffix = -join ((1..4) | ForEach-Object { '{0:x}' -f (Get-Random -Maximum 16) })
    '{0}-{1:yyyyMMdd-HHmmss}-{2}' -f $Prefix, (Get-Date), $suffix
}

function Get-RunnerJitConfig {
    # Asks GitHub for a just-in-time runner configuration. A JIT runner is
    # single-use by construction: it takes one job and unregisters itself.
    # The token needs repository "Administration: read and write".
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Owner,
        [Parameter(Mandatory)][string]$Repo,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string[]]$Label,
        [int]$RunnerGroupId = 1
    )
    $body = @{
        name            = $Name
        runner_group_id = $RunnerGroupId
        labels          = @($Label)
        work_folder     = '_work'
    } | ConvertTo-Json -Compress
    $response = Invoke-RestMethod -Method Post `
        -Uri "https://api.github.com/repos/$Owner/$Repo/actions/runners/generate-jitconfig" `
        -Headers @{
            Authorization          = "Bearer $Token"
            Accept                 = 'application/vnd.github+json'
            'X-GitHub-Api-Version' = '2022-11-28'
        } `
        -ContentType 'application/json' -Body $body
    $response.encoded_jit_config
}

function New-RunnerDockerArgument {
    # The JIT config is passed as "--env ACTIONS_RUNNER_INPUT_JITCONFIG" (name
    # only): docker copies the value from its own environment, so it is never on
    # a command line. Inside the container the runner reads that variable
    # natively and removes it from its environment before any job step runs.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Image,
        [string]$Memory = '8g',
        [int]$Cpus = 4
    )
    @(
        'run', '--rm',
        '--isolation=hyperv',
        '--memory', $Memory,
        '--cpus', "$Cpus",
        '--label', 'scoop-runner=1',
        '--env', 'ACTIONS_RUNNER_INPUT_JITCONFIG',
        $Image
    )
}

function Test-RunnerRunFailed {
    # run.cmd exits 0 on nearly every path, including a rejected JIT config or a
    # listener that cannot reach GitHub. A container that lived less than
    # MinimumDuration did not run a job: treat it as a failure so the loop backs
    # off instead of minting runners in a tight loop.
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][int]$ExitCode,
        [Parameter(Mandatory)][TimeSpan]$Duration,
        [TimeSpan]$MinimumDuration = [TimeSpan]::FromSeconds(60),
        # The runner printed 'Running job:' -- a quick job, not a failed start.
        [switch]$RanJob
    )
    $ExitCode -ne 0 -or (-not $RanJob -and $Duration -lt $MinimumDuration)
}

function Set-StoredRunnerToken {
    # DPAPI, machine scope: any process on this machine can decrypt, nothing off
    # it can. The launcher runs as SYSTEM, so user scope would not work. Callers
    # restrict the file's ACL (Install-RunnerHost.ps1 does).
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Token
    )
    Add-Type -AssemblyName System.Security
    $bytes = [Text.Encoding]::UTF8.GetBytes($Token)
    $protected = [Security.Cryptography.ProtectedData]::Protect(
        $bytes, $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllBytes($Path, $protected)
}

function Get-StoredRunnerToken {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)
    Add-Type -AssemblyName System.Security
    $bytes = [Security.Cryptography.ProtectedData]::Unprotect(
        [IO.File]::ReadAllBytes($Path), $null, [Security.Cryptography.DataProtectionScope]::LocalMachine)
    [Text.Encoding]::UTF8.GetString($bytes)
}

Export-ModuleMember -Function New-RunnerName, Get-RunnerJitConfig, New-RunnerDockerArgument, Test-RunnerRunFailed,
    Set-StoredRunnerToken, Get-StoredRunnerToken
