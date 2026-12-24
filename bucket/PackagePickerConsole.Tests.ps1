#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Opens the package list the way the owner does -- `Install-Package` with no
# name, over this bucket, in a real console -- and reads what the console shows
# (#693). The other picker tests call its parts or replace it, which is how a
# list that showed only "System.Object[]" passed them all (#689).
#
# Nothing is installed or removed: the run is -DryRun, and the only keys sent
# are Down, R and Esc.

BeforeDiscovery {
    # The list refuses to open in a session with no desktop, such as SSH or the
    # DAKAR container (#719). On a machine GitHub hosts that would be a failure,
    # never a skip.
    $script:noDesktop = -not [Environment]::UserInteractive -and $env:RUNNER_ENVIRONMENT -ne 'github-hosted'
}

Describe 'The package list in a real console (#693)' -Tag 'Light', 'Module' -Skip:$script:noDesktop {
    BeforeAll {
        $repoRoot = Split-Path -Parent $PSScriptRoot
        $psd1 = Join-Path $repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
        $quote = { param($text) "'" + ($text -replace "'", "''") + "'" }
        # Back at the prompt without a list, or the list drawn as an object's name.
        $gaveUp = '(?m)^PS .*>$|System\.Object'
        $plan = @{
            Command = "Import-Module $(& $quote $psd1) -Force; MarkMichaelis.ScoopBucket\Install-Package -DryRun -BucketPath $(& $quote $PSScriptRoot)"
            Steps   = @(
                # The list, with the cursor on its first row. Reading the bucket
                # and asking winget what is installed takes a while first.
                @{ WaitFor = '(?m)^> .*\[.\] '; GiveUpOn = $gaveUp; TimeoutSeconds = 240; Key = 'DownArrow' }
                # The cursor on a later row: a list row now stands above it.
                @{ WaitFor = '(?m)^  .*\[.\] .*\n> .*\[.\] '; TimeoutSeconds = 30; Key = 'R' }
                # R marked the row, or said why it cannot (#697).
                @{ WaitFor = '\[R\] (?!remove)|one app at a time|is not installed|cannot be removed|Windows Settings|first: it needs'; TimeoutSeconds = 30; Key = 'Escape' }
                @{ WaitFor = 'cancelled; nothing was installed'; TimeoutSeconds = 30 }
            )
        }
        $planPath = Join-Path $TestDrive 'plan.json'
        $resultPath = Join-Path $TestDrive 'result.json'
        $plan | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $planPath -Encoding utf8
        $output = & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File (Join-Path $repoRoot 'scripts\Invoke-InConsole.ps1') -PlanPath $planPath -ResultPath $resultPath 2>&1
        if (-not (Test-Path -LiteralPath $resultPath)) { throw "The console helper wrote no result: $($output -join "`n")" }
        $script:result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
        $script:steps = @($script:result.Steps)
        # What the console showed last, for a failure's message.
        $script:seen = "the console showed:`n$(if ($script:steps) { $script:steps[-1].Screen -join "`n" })`nhelper error: $($script:result.Error)"
        # A list row: cursor, checkmark, fold marker, box, name.
        $script:listRow = '^[> ] .*\[[x*=!~R ]\] \S'
    }

    It 'shows the packages, with the cursor on the first one' {
        $script:steps.Count | Should -BeGreaterThan 0 -Because $script:seen
        $script:steps[0].Matched | Should -BeTrue -Because $script:seen
        $screen = @($script:steps[0].Screen)
        @($screen -match $script:listRow).Count | Should -BeGreaterThan 9 -Because $script:seen
        ($screen -join "`n") | Should -Match 'Client Base Packages'
        ($screen -join "`n") | Should -Not -Match 'System\.Object'
    }

    It 'moves the cursor one row on Down' {
        $script:steps.Count | Should -BeGreaterThan 1 -Because $script:seen
        $script:steps[1].Matched | Should -BeTrue -Because $script:seen
        $cursorRow = { param($screen) for ($i = 0; $i -lt $screen.Count; $i++) { if ($screen[$i] -match '^> ') { return $i } } }
        (& $cursorRow $script:steps[1].Screen) - (& $cursorRow $script:steps[0].Screen) | Should -Be 1 -Because $script:seen
    }

    It 'answers R, by marking the app or saying why it cannot (#697)' {
        $script:steps.Count | Should -BeGreaterThan 2 -Because $script:seen
        $script:steps[2].Matched | Should -BeTrue -Because $script:seen
    }

    It 'closes on Esc and installs nothing' {
        $script:steps.Count | Should -Be 4 -Because $script:seen
        $script:steps[3].Matched | Should -BeTrue -Because $script:seen
        # The list is gone, and the owner's own screen is back.
        @(@($script:steps[3].Screen) -match $script:listRow).Count | Should -Be 0 -Because $script:seen
    }
}
