<#
.SYNOPSIS
    Measure which code the Light tests run, per file.

.DESCRIPTION
    Runs the Light tests with Pester's code coverage and writes coverage.csv:
    one row per production file, with the commands analyzed, the commands
    executed, the percentage and the lines that no test runs. Pester measures
    commands, not branches.

    Run it on Windows. Elsewhere many tests skip or fail, and the numbers are
    too low. Code that a test runs in a separate PowerShell process is not
    counted, so a low number means "look here", not "untested".

.EXAMPLE
    ./scripts/Measure-TestCoverage.ps1
#>
[CmdletBinding()]
param(
    # Folder for the reports. Keep it outside the repository.
    [string]$OutputPath = (Join-Path ([IO.Path]::GetTempPath()) 'ScoopBucket-coverage')
)

$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 5.0.0
$repoRoot = Split-Path -Parent $PSScriptRoot
$null = New-Item -ItemType Directory -Force -Path $OutputPath

$production = @(
    'bucket', 'module', 'scripts', '.github/scripts' |
        ForEach-Object { Get-ChildItem -Path (Join-Path $repoRoot $_) -Recurse -File -Include '*.ps1', '*.psm1' }
    Get-ChildItem -Path $repoRoot -File -Filter '*.ps1'
) | Where-Object { $_.Name -notlike '*.Tests.ps1' } | ForEach-Object FullName

$config = New-PesterConfiguration
$config.Run.Path = (& (Join-Path $repoRoot 'bucket/Invoke-Tests.ps1') -ListOnly).FullName
$config.Run.PassThru = $true
$config.Filter.Tag = 'Light'
$config.CodeCoverage.Enabled = $true
$config.CodeCoverage.Path = $production
$config.CodeCoverage.OutputPath = Join-Path $OutputPath 'coverage.xml'
$run = Invoke-Pester -Configuration $config

$missedByFile = $run.CodeCoverage.CommandsMissed | Group-Object -Property File -AsHashTable -AsString
$executedByFile = $run.CodeCoverage.CommandsExecuted | Group-Object -Property File -AsHashTable -AsString
$rows = foreach ($file in $production) {
    $missed = if ($missedByFile) { @($missedByFile[$file]) -ne $null }
    $executed = if ($executedByFile) { @($executedByFile[$file]) -ne $null }
    $total = @($missed).Count + @($executed).Count
    if ($total -eq 0) { continue }
    [pscustomobject]@{
        File        = [IO.Path]::GetRelativePath($repoRoot, $file) -replace '\\', '/'
        Commands    = $total
        Executed    = @($executed).Count
        Percent     = [math]::Round(100 * @($executed).Count / $total, 1)
        MissedLines = ($missed.Line | Sort-Object -Unique) -join ' '
    }
}
$rows | Sort-Object Percent, File |
    Export-Csv -LiteralPath (Join-Path $OutputPath 'coverage.csv') -NoTypeInformation

[pscustomobject]@{
    Passed   = $run.PassedCount
    Failed   = $run.FailedCount
    Skipped  = $run.SkippedCount
    Commands = $run.CodeCoverage.CommandsAnalyzedCount
    Executed = $run.CodeCoverage.CommandsExecutedCount
    Percent  = [math]::Round($run.CodeCoverage.CoveragePercent, 1)
    Report   = Join-Path $OutputPath 'coverage.csv'
}
