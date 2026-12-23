#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Really uninstalls one app through the package list (#697): fzf, installed
# here first. The list is opened as the owner opens it, in a real console, and
# driven by keys: N, a filter, R, Enter, Y.
#
# It runs only on GitHub's throwaway machines, never on an owner's PC.

BeforeDiscovery {
    # RUNNER_ENVIRONMENT tells GitHub's own machines from a self-hosted runner.
    $script:notThrowaway = -not ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted')
}

Describe 'R in the package list really uninstalls (#697)' -Tag 'Install' -Skip:$script:notThrowaway {
    BeforeAll {
        if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'This test uninstalls an app. It runs only on a machine GitHub hosts.' }
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $psd1 = Join-Path $repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
        $quote = { param($text) "'" + ($text -replace "'", "''") + "'" }
        $script:isInstalled = {
            $null = winget list --id junegunn.fzf --exact --source winget --accept-source-agreements --disable-interactivity 2>&1
            $LASTEXITCODE -eq 0
        }
        $output = winget install --id junegunn.fzf --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        $script:before = & $script:isInstalled
        if (-not $script:before) { throw "Setup could not install fzf: $($output -join "`n")" }
        $script:gitBefore = git --version

        $prompt = '(?m)^PS .*>$'
        $step = { param($WaitFor, $Key, $Seconds = 30) @{ WaitFor = $WaitFor; GiveUpOn = $prompt; TimeoutSeconds = $Seconds; Key = $Key } }
        $plan = @{
            Command = "Import-Module $(& $quote $psd1) -Force; MarkMichaelis.ScoopBucket\Install-Package -BucketPath $(& $quote $PSScriptRoot)"
            Steps   = @(
                (& $step '(?m)^> .*\[.\] ' 'N' 240)
                (& $step '0 new   0 upgrades' 'Oem2')
                (& $step 'Filter: _' 'F')
                (& $step 'Filter: f_' 'Z')
                (& $step 'Filter: fz_' 'F')
                (& $step 'Filter: fzf_' 'Enter')
                (& $step '(?m)^> .*OS Base Packages(?s:.*)Space: ' 'DownArrow')
                (& $step '(?m)^> .*\[=\] fzf' 'R')
                (& $step '(?m)^> .*\[R\] fzf' 'Enter')
                (& $step 'WILL BE UNINSTALLED \(1\)' 'Y')
                @{ WaitFor = $prompt; TimeoutSeconds = 300 }
            )
        }
        $planPath = Join-Path $TestDrive 'plan.json'
        $resultPath = Join-Path $TestDrive 'result.json'
        $plan | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $planPath -Encoding utf8
        $output = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'scripts\Invoke-InConsole.ps1') -PlanPath $planPath -ResultPath $resultPath 2>&1
        if (-not (Test-Path -LiteralPath $resultPath)) { throw "The console helper wrote no result: $($output -join "`n")" }
        $result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        $script:steps = @($result.Steps)
        $script:seen = "step $($script:steps.Count) of $($plan.Steps.Count) showed:`n$(if ($script:steps) { $script:steps[-1].Screen -join "`n" })`nhelper error: $($result.Error)"
        # The run's log is the evidence: what was confirmed, and what followed.
        foreach ($s in $script:steps | Select-Object -Last 2) { Write-Host ('-' * 79); Write-Host (($s.Screen -join "`n").TrimEnd()) }
    }

    It 'asks to uninstall fzf and nothing else' {
        $script:steps.Count | Should -Be 11 -Because $script:seen
        $review = $script:steps[9].Screen -join "`n"
        $review | Should -Match 'Press Enter to UNINSTALL 1 item' -Because $script:seen
        $review | Should -Match '(?m)^\s+fzf\s*$' -Because $script:seen
    }

    It 'uninstalls it after the confirmation' {
        $script:steps[-1].Matched | Should -BeTrue -Because $script:seen
        & $script:isInstalled | Should -BeFalse -Because $script:seen
    }

    It 'leaves Git as it was' {
        git --version | Should -Be $script:gitBefore
    }
}
