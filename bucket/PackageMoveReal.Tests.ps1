#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Really moves three apps through the package list (#727), one for each way
# there is. Each is first installed the way the bucket does not declare:
#   Zoom             winget      -> scoop    uninstalled, then installed
#   fzf              scoop       -> winget   uninstalled, then installed
#   Total Commander  Chocolatey  -> winget   installed over the old copy
# The list is opened as the owner opens it, in a real console, and driven by
# keys: N, then a filter and Space for each app, Enter, Y.
#
# It runs only on GitHub's throwaway machines, never on an owner's PC.

BeforeDiscovery {
    # RUNNER_ENVIRONMENT tells GitHub's own machines from a self-hosted runner.
    $script:notThrowaway = -not ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted')
}

Describe 'Space in the package list really moves an app (#727)' -Tag 'Install' -Skip:$script:notThrowaway {
    BeforeAll {
        if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'This test installs and uninstalls apps. It runs only on a machine GitHub hosts.' }
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $psd1 = Join-Path $repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
        $quote = { param($text) "'" + ($text -replace "'", "''") + "'" }
        $script:inWinget = {
            param($Id)
            $null = winget list --id $Id --exact --source winget --accept-source-agreements --disable-interactivity 2>&1
            $LASTEXITCODE -eq 0
        }
        $script:inScoop = { param($App) (scoop list $App 6>$null).Name -contains $App }
        $script:inChoco = { param($Id) [bool](choco list $Id --exact --limit-output | Where-Object { $_ -like "$Id|*" }) }
        $script:programs = {
            param($Like)
            @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction Ignore |
                    Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName -like $Like } | ForEach-Object { $_.DisplayName })
        }
        $output = winget install --id Zoom.Zoom --exact --source winget --scope machine --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        if (-not (& $script:programs 'Zoom*')) { throw "Setup could not install Zoom: $($output -join "`n")" }
        $output = scoop install main/fzf *>&1
        if (-not (& $script:inScoop 'fzf')) { throw "Setup could not install fzf: $($output -join "`n")" }
        $output = choco install totalcommander -y --no-progress 2>&1
        if (-not (& $script:programs 'Total Commander*')) { throw "Setup could not install Total Commander: $($output -join "`n")" }

        $prompt = '(?m)^PS .*>$'
        $step = { param($WaitFor, $Key, $Seconds = 30) @{ WaitFor = $WaitFor; GiveUpOn = $prompt; TimeoutSeconds = $Seconds; Key = $Key } }
        $mark = {
            # Filter to one app, mark it, and clear the filter again.
            param([string]$Filter, [string]$Name)
            & $step '(?m)^\d+ new   ' 'Oem2'
            $typed = ''
            foreach ($c in $Filter.ToCharArray()) { & $step "Filter: ${typed}_" ([string]$c).ToUpperInvariant(); $typed += $c }
            & $step "Filter: ${typed}_" 'Enter'
            & $step '(?m)^> .* Base Packages(?s:.*)Space: ' 'DownArrow'
            & $step "(?m)^> .*\[=\] $Name  \(from " 'Spacebar'
            & $step "(?m)^> .*\[>\] $Name" 'Escape'
        }
        $plan = @{
            Command = "Import-Module $(& $quote $psd1) -Force; MarkMichaelis.ScoopBucket\Install-Package -BucketPath $(& $quote $PSScriptRoot)"
            Steps   = @(
                (& $step '(?m)^> .*\[.\] ' 'N' 240)
                (& $mark 'zoom' 'Zoom')
                (& $mark 'fzf' 'fzf')
                (& $mark 'totalc' 'TotalCommander')
                (& $step '3 to move' 'Enter')
                (& $step 'WILL MOVE to the installer this bucket uses \(3\)' 'Y')
                @{ WaitFor = $prompt; TimeoutSeconds = 900 }
            ) | ForEach-Object { $_ }
        }
        $planPath = Join-Path $TestDrive 'plan.json'
        $resultPath = Join-Path $TestDrive 'result.json'
        $plan | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $planPath -Encoding utf8
        $output = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'scripts\Invoke-InConsole.ps1') -PlanPath $planPath -ResultPath $resultPath 2>&1
        if (-not (Test-Path -LiteralPath $resultPath)) { throw "The console helper wrote no result: $($output -join "`n")" }
        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        $script:steps = @($result.Steps)
        $script:seen = "step $($script:steps.Count) of $($plan.Steps.Count) showed:`n$(if ($script:steps) { $script:steps[-1].Screen -join "`n" })`nhelper error: $($result.Error)"
        # The run's log is the evidence: the marks, what was confirmed, and what followed.
        foreach ($s in $script:steps | Select-Object -Last 3) { Write-Host ('-' * 79); Write-Host (($s.Screen -join "`n").TrimEnd()) }
    }

    It 'finishes' { $script:steps[-1].Matched | Should -BeTrue -Because $script:seen }

    It 'moves Zoom to Scoop, and leaves no other copy' {
        & $script:inScoop 'zoom' | Should -BeTrue -Because $script:seen
        & $script:programs 'Zoom*' | Should -BeNullOrEmpty -Because $script:seen
    }

    It 'moves fzf to winget, and leaves no other copy' {
        & $script:inWinget 'junegunn.fzf' | Should -BeTrue -Because $script:seen
        & $script:inScoop 'fzf' | Should -BeFalse -Because $script:seen
    }

    It 'moves Total Commander to winget: one copy, and nothing left for Chocolatey to bring back' {
        & $script:inWinget 'Ghisler.TotalCommander' | Should -BeTrue -Because $script:seen
        @(& $script:programs 'Total Commander*').Count | Should -Be 1 -Because $script:seen
        & $script:inChoco 'totalcommander' | Should -BeFalse -Because $script:seen
    }
}
