#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the IntelliSDLC.ai package (#715).

.DESCRIPTION
    Nothing here clones the repository or registers a task. The install script
    runs for real once, against a fake git.
#>

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Install-IntelliSdlcUpdater' -Tag 'Light' {

    BeforeEach {
        $script:installed = $false
        $script:elevated = $true
        $script:onDesktop = $true
        $script:missing = @()
        $script:run = @{ Ran = $true; ExitCode = 0; Output = ''; Reason = $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IntelliSdlcUpdaterInstalled { $script:installed }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $script:elevated }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-SignedInOnDesktop { $script:onDesktop }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command {
            if (@($Name)[0] -notin $script:missing) { [pscustomobject]@{ Name = @($Name)[0] } }
        } -ParameterFilter { @($Name)[0] -in 'git', 'claude' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser { $script:run }
    }

    It 'runs the install as the signed-in user, without elevation, from an elevated window' -Skip:(-not $IsWindows) {
        Install-IntelliSdlcUpdater
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 1 -Exactly -ParameterFilter {
            $ArgumentList -contains '-NonInteractive' -and (Test-Path -LiteralPath $ArgumentList[-1]) -and
            $ArgumentList[-1] -like '*Install-IntelliSdlcUpdater.ps1'
        }
    }

    It 'does nothing when the updater is installed, because it keeps itself current' {
        $script:installed = $true
        Install-IntelliSdlcUpdater -WarningAction Stop
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 0 -Exactly
        Test-IntelliSdlcUpdaterPackage | Should -BeTrue
    }

    It 'skips with a message, and still verifies, when <Tool> is missing' -Skip:(-not $IsWindows) -ForEach @(
        @{ Tool = 'git'; Label = 'git' }
        @{ Tool = 'claude'; Label = 'Claude Code' }
    ) {
        $script:missing = @($Tool)
        Install-IntelliSdlcUpdater -WarningVariable warnings -WarningAction SilentlyContinue
        $warnings.Message | Should -Match "does not have $Label\..*Install-Package IntelliSDLC\.ai"
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 0 -Exactly
        Test-IntelliSdlcUpdaterPackage | Should -BeTrue
    }

    It 'skips in an elevated window whose account is not signed in on the desktop' -Skip:(-not $IsWindows) {
        $script:onDesktop = $false
        Install-IntelliSdlcUpdater -WarningVariable warnings -WarningAction SilentlyContinue
        $warnings.Message | Should -Match 'not signed in on the desktop'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 0 -Exactly
    }

    It 'fails, with the reason, when <Why>' -Skip:(-not $IsWindows) -ForEach @(
        @{ Why = 'the install fails'; Run = @{ Ran = $true; ExitCode = 1; Output = 'git clone exited 128'; Reason = $null }; Expected = '*exited 1*git clone exited 128*' }
        @{ Why = 'it cannot start'; Run = @{ Ran = $false; ExitCode = $null; Output = ''; Reason = 'it did not finish within 900 seconds.' }; Expected = '*900 seconds*' }
    ) {
        $script:run = $Run
        { Install-IntelliSdlcUpdater } | Should -Throw $Expected
        Test-IntelliSdlcUpdaterPackage | Should -BeFalse
    }

    It 'only warns when a step of the updater failed but its task is registered' -Skip:(-not $IsWindows) {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser {
            $script:installed = $true
            @{ Ran = $true; ExitCode = 1; Output = 'plugin: Failed'; Reason = $null }
        }
        Install-IntelliSdlcUpdater -WarningVariable warnings -WarningAction SilentlyContinue
        $warnings.Message | Should -Match 'plugin: Failed.*tries again'
    }

    It 'runs the install in a child process of a normal window, and fails with its output' -Skip:(-not $IsWindows) {
        $script:elevated = $false
        $script:stub = Join-Path $TestDrive 'stub.ps1'
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-IntelliSdlcUpdaterInstallScript { $script:stub }
        Set-Content -LiteralPath $script:stub -Value "Set-Content -LiteralPath '$TestDrive/ran.txt' -Value yes"
        Install-IntelliSdlcUpdater
        Join-Path $TestDrive 'ran.txt' | Should -Exist
        Set-Content -LiteralPath $script:stub -Value "[Console]::Error.WriteLine('no network'); exit 3"
        { Install-IntelliSdlcUpdater } | Should -Throw '*exited 3*no network*'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 0 -Exactly
    }
}

Describe 'Test-IntelliSdlcUpdaterInstalled' -Tag 'Light' {
    It 'needs both the updater script and its scheduled task' -Skip:(-not $IsWindows) {
        $saved = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = Join-Path $TestDrive 'local'
            $script:task = [pscustomobject]@{ TaskName = 'Update' }
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-ScheduledTask { $script:task }
            $check = { InModuleScope MarkMichaelis.ScoopBucket { Test-IntelliSdlcUpdaterInstalled } }
            & $check | Should -BeFalse
            New-Item -ItemType File -Force -Path (Join-Path $env:LOCALAPPDATA 'IntelliSDLC.ai' 'Update-IntelliSDLC.ps1') | Out-Null
            & $check | Should -BeTrue
            $script:task = $null
            & $check | Should -BeFalse
        } finally { $env:LOCALAPPDATA = $saved }
    }
}

Describe 'Scripts\Install-IntelliSdlcUpdater.ps1' -Tag 'Light' {
    # A fake git that "clones" a folder whose updater exits with $env:FAKE_EXIT.
    BeforeAll {
        $script:bin = Join-Path $TestDrive 'bin'
        New-Item -ItemType Directory -Path $script:bin | Out-Null
        Set-Content -LiteralPath (Join-Path $script:bin 'git.ps1') -Value @'
$args -join ' ' | Set-Content -LiteralPath $env:FAKE_LOG
New-Item -ItemType Directory -Path $args[-1] | Out-Null
Set-Content -LiteralPath (Join-Path $args[-1] 'Update-IntelliSDLC.ps1') -Value "exit $env:FAKE_EXIT"
$global:LASTEXITCODE = 0
'@
        $script:script = Join-Path $PSScriptRoot '..\Scripts\Install-IntelliSdlcUpdater.ps1'
        function script:Invoke-Install([int]$ExitCode) {
            try {
                $env:FAKE_LOG = Join-Path $TestDrive 'git.txt'
                $env:FAKE_EXIT = $ExitCode
                $output = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command "Set-Alias git '$script:bin/git.ps1'; & '$script:script'; exit 0" 2>&1 | Out-String
                [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $output; Clone = ((Get-Content -LiteralPath $env:FAKE_LOG) -split ' ')[-1] }
            } finally {
                Remove-Item Env:FAKE_LOG, Env:FAKE_EXIT
            }
        }
    }

    It 'installs from the deployed branch and removes its clone' {
        $r = Invoke-Install 0
        $r.ExitCode | Should -Be 0
        Get-Content -LiteralPath (Join-Path $TestDrive 'git.txt') | Should -Match '--branch deployed https://github\.com/IntelliTect-Samples/IntelliSDLC\.ai\.git'
        $r.Clone | Should -Not -Exist
    }

    It 'fails, and still removes its clone, when the updater fails' {
        $r = Invoke-Install 1
        $r.ExitCode | Should -Not -Be 0
        $r.Output | Should -Match 'exited 1'
        $r.Clone | Should -Not -Exist
    }
}
