#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Really installs two apps another way, then asks Install-Package for them
# (#699): Zoom from winget where the bucket declares scoop (found by its name),
# and fzf from scoop where the bucket declares winget (found by its command).
#
# It runs only on GitHub's throwaway machines, never on an owner's PC.

BeforeDiscovery {
    # RUNNER_ENVIRONMENT tells GitHub's own machines from a self-hosted runner.
    $script:notThrowaway = -not ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -eq 'github-hosted')
}

Describe 'Install-Package does not install an app twice (#699)' -Tag 'Install' -Skip:$script:notThrowaway {
    BeforeAll {
        if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'This test installs apps. It runs only on a machine GitHub hosts.' }
        $psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
        Import-Module $psd1 -Force
        $script:inWinget = {
            param($Id)
            $null = winget list --id $Id --exact --source winget --accept-source-agreements --disable-interactivity 2>&1
            $LASTEXITCODE -eq 0
        }
        $script:inScoop = { param($App) [bool]((scoop list $App 6>$null | Out-String) -match "(?im)^\s*$App\s+\S+") }
        $output = winget install --id Zoom.Zoom --exact --source winget --scope machine --silent --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1
        if (-not (& $script:inWinget 'Zoom.Zoom')) { throw "Setup could not install Zoom: $($output -join "`n")" }
        $output = scoop install main/fzf *>&1
        if (-not (& $script:inScoop 'fzf')) { throw "Setup could not install fzf: $($output -join "`n")" }

        $script:rows = @(Install-Package -Name 'Zoom', 'fzf' -BucketPath $PSScriptRoot -IncludeUnchanged)
        $script:rows | Format-List Status, Name, Installer, Id, Reason | Out-String | Write-Host
    }

    It 'reports <_> as installed another way' -ForEach 'Zoom', 'fzf' {
        $row = $script:rows | Where-Object Name -EQ $_
        $row.Status | Should -Be 'AlreadyInstalled'
        $row.Reason | Should -Match '^Installed another way'
    }

    It 'adds no second copy' {
        & $script:inScoop 'zoom' | Should -BeFalse
        & $script:inWinget 'junegunn.fzf' | Should -BeFalse
    }
}
