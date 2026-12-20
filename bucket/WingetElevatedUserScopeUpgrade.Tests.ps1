#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    winget refuses to upgrade a per-user install from an elevated process
    (exit -1978335107, "not permitted from an administrator context on
    packages installed within the user scope"). Update-WingetPackage then
    runs the same upgrade once more as the signed-in user without elevation
    (#672). Seen for Claude Code CLI and GitHub Copilot CLI on a real run.
#>

BeforeAll {
    $script:moduleManifest = Resolve-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1')
    Import-Module $script:moduleManifest -Force
    $script:Engine = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Update-WingetPackage }
    $script:AdminContextExit = -1978335107
}

Describe 'Update-WingetPackage: per-user install, elevated window (#672)' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-WingetPackageInstalled {
            @{ Installed = $true; Id = 'Anthropic.ClaudeCode'; Reason = 'found' }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-WithTimeout {
            @{ ExitCode = $script:AdminContextExit; TimedOut = $false; Output = 'The requested operation is not permitted from an administrator context on packages installed within the user scope.' }
        }
        $script:pkg = [Package]@{ Name = 'Claude Code CLI'; Installer = 'winget'; Id = 'Anthropic.ClaudeCode'; Scope = 'user' }
    }

    It 'runs the same upgrade as the signed-in user and reports Updated when that succeeds' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser {
            @{ Ran = $true; ExitCode = 0; Output = 'Successfully installed'; Reason = $null }
        }
        $r = & $script:Engine -Package $script:pkg -TimeoutMinutes 5
        $r.State  | Should -Be 'Updated'
        $r.Reason | Should -Match 'without elevation'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'winget' -and $ArgumentList[0] -eq 'upgrade' -and ($ArgumentList -contains 'Anthropic.ClaudeCode') -and $TimeoutSeconds -eq 300
        }
    }

    It 'maps "no applicable upgrade" from the signed-in user run to AlreadyLatest' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser {
            @{ Ran = $true; ExitCode = -1978335212; Output = 'No available upgrade found.'; Reason = $null }
        }
        $r = & $script:Engine -Package $script:pkg -TimeoutMinutes 5
        $r.State | Should -Be 'AlreadyLatest'
    }

    It 'fails with the winget output tail when the signed-in user run fails' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser {
            @{ Ran = $true; ExitCode = 5; Output = 'download failed'; Reason = $null }
        }
        $r = & $script:Engine -Package $script:pkg -TimeoutMinutes 5
        $r.State  | Should -Be 'Failed'
        $r.Reason | Should -Match 'download failed'
    }

    It 'fails with what to do when the command cannot run as the signed-in user (for example over SSH)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser {
            @{ Ran = $false; ExitCode = $null; Output = ''; Reason = 'the task did not run' }
        }
        $r = & $script:Engine -Package $script:pkg -TimeoutMinutes 5
        $r.State  | Should -Be 'Failed'
        $r.Reason | Should -Match 'the task did not run'
        $r.Reason | Should -Match "Update-Package 'Claude Code CLI' from a normal"
    }

    It 'does not retry when the process is not elevated' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser { throw 'must not be called' }
        $r = & $script:Engine -Package $script:pkg -TimeoutMinutes 5
        $r.State  | Should -Be 'Failed'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 0 -Exactly
    }

    It 'does not retry other failures' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-WithTimeout { @{ ExitCode = 7; TimedOut = $false; Output = 'oops' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-IsElevated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser { throw 'must not be called' }
        $r = & $script:Engine -Package $script:pkg -TimeoutMinutes 5
        $r.State | Should -Be 'Failed'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-AsSignedInUser -Times 0 -Exactly
    }
}

Describe 'Get-SignedInUserCommandScript (#672)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:Build = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Get-SignedInUserCommandScript }
    }

    It 'runs the quoted command from its own folder, then records the exit code on its own line' {
        $text = & $script:Build -FilePath 'winget' -ArgumentList 'upgrade', '--id', 'Anthropic.ClaudeCode'
        $lines = $text -split "`r`n"
        $lines[0] | Should -Be '@echo off'
        # Relative file names: no profile path (maybe non-ASCII) in the script.
        $lines[1] | Should -Be 'cd /d "%~dp0"'
        $lines[2] | Should -Be '"winget" "upgrade" "--id" "Anthropic.ClaudeCode" > "output.txt" 2>&1'
        # Redirection first: `echo 0> file` makes cmd.exe read 0 as a handle
        # number, so a successful exit (0) would never reach the file.
        $lines[3] | Should -Be '> "exitcode.txt" echo %ERRORLEVEL%'
    }

    It 'refuses an argument that cmd.exe would expand or split' {
        { & $script:Build -FilePath 'winget' -ArgumentList '%PATH%' } | Should -Throw '*percent*'
        { & $script:Build -FilePath 'winget' -ArgumentList 'a"b' } | Should -Throw '*double quote*'
    }
}

Describe 'Invoke-AsSignedInUser (#672)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:Run = & (Get-Module MarkMichaelis.ScoopBucket) { Get-Command Invoke-AsSignedInUser }
    }

    BeforeEach {
        # Stand in for Task Scheduler. The New-ScheduledTask* cmdlets only
        # build objects, so they run for real; registering and starting are
        # mocked, and "starting" writes what run.cmd would write.
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask {
            $script:ActionArgument = [string]$Action[0].Arguments
            $script:ActionFolder = [string]$Action[0].WorkingDirectory
            $script:PrincipalArgs = @{ LogonType = [string]$Principal.LogonType; RunLevel = [string]$Principal.RunLevel }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Unregister-ScheduledTask { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Start-ScheduledTask {
            $script:StartedScript = Join-Path $script:ActionFolder 'run.cmd'
            if (-not (Test-Path -LiteralPath $script:StartedScript)) { throw "run.cmd is not in the task's working directory" }
            $folder = Split-Path -Parent $script:StartedScript
            Set-Content -LiteralPath (Join-Path $folder 'output.txt') -Value 'No available upgrade found.'
            Set-Content -LiteralPath (Join-Path $folder 'exitcode.txt') -Value $script:FakeExit
        }
    }

    It 'returns the exit code and output, runs at the Limited level, and cleans up' {
        $script:FakeExit = '0'
        $r = & $script:Run -FilePath 'winget' -ArgumentList 'upgrade', '--id', 'X.Y' -TimeoutSeconds 30
        $r.Ran      | Should -BeTrue
        $r.ExitCode | Should -Be 0
        $r.Output   | Should -Match 'No available upgrade'
        $script:PrincipalArgs.RunLevel  | Should -Be 'Limited'
        $script:PrincipalArgs.LogonType | Should -Be 'Interactive'
        $script:ActionArgument | Should -Match '^--headless '
        # No path on the command line: conhost re-quotes arguments, which breaks
        # a profile path with a space.
        $script:ActionArgument | Should -Match '/d /c run\.cmd$'
        Test-Path -LiteralPath (Split-Path -Parent $script:StartedScript) | Should -BeFalse
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Unregister-ScheduledTask -Times 1 -Exactly
    }

    It 'parses a negative winget exit code' {
        $script:FakeExit = '-1978335212'
        $r = & $script:Run -FilePath 'winget' -ArgumentList 'upgrade' -TimeoutSeconds 30
        $r.ExitCode | Should -Be -1978335212
    }

    It 'reports Ran = false, not a throw, when the task cannot be registered' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask { throw 'Access is denied.' }
        $r = & $script:Run -FilePath 'winget' -ArgumentList 'upgrade' -TimeoutSeconds 30
        $r.Ran    | Should -BeFalse
        $r.Reason | Should -Match 'Access is denied'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Unregister-ScheduledTask -Times 0 -Exactly
    }
}
