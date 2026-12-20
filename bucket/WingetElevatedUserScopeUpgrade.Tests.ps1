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

    It 'runs the quoted command with its output captured, then records the exit code on its own line' {
        $text = & $script:Build -FilePath 'winget' -ArgumentList 'upgrade', '--id', 'Anthropic.ClaudeCode' -OutputPath 'C:\t\out.txt' -ExitCodePath 'C:\t\exit.txt'
        $lines = $text -split "`r`n"
        $lines[0] | Should -Be '@echo off'
        $lines[1] | Should -Be '"winget" "upgrade" "--id" "Anthropic.ClaudeCode" > "C:\t\out.txt" 2>&1'
        $lines[2] | Should -Be 'echo %ERRORLEVEL%> "C:\t\exit.txt"'
    }

    It 'refuses an argument that cmd.exe would expand or split' {
        { & $script:Build -FilePath 'winget' -ArgumentList '%PATH%' -OutputPath 'o' -ExitCodePath 'e' } | Should -Throw '*percent*'
        { & $script:Build -FilePath 'winget' -ArgumentList 'a"b' -OutputPath 'o' -ExitCodePath 'e' } | Should -Throw '*double quote*'
    }
}
