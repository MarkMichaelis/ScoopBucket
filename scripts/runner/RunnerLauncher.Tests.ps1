#Requires -Modules Pester
# Run: Invoke-Pester .\scripts\runner\RunnerLauncher.Tests.ps1

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot 'RunnerLauncher.psm1') -Force
}

Describe 'New-RunnerDockerArgument' -Tag 'Light' {
    BeforeAll {
        $script:argList = New-RunnerDockerArgument -Image 'scoop-runner:ltsc2025' -Memory '8g' -Cpus 4
    }

    It 'starts a throw-away container' {
        $argList[0] | Should -Be 'run'
        $argList | Should -Contain '--rm'
    }

    It 'uses Hyper-V isolation' {
        $argList | Should -Contain '--isolation=hyperv'
    }

    It 'passes the JIT config by name only so the secret never appears on the command line' {
        $i = [array]::IndexOf($argList, '--env')
        $argList[$i + 1] | Should -BeExactly 'ACTIONS_RUNNER_INPUT_JITCONFIG'
    }

    It 'sets memory and CPU limits' {
        $argList[[array]::IndexOf($argList, '--memory') + 1] | Should -Be '8g'
        $argList[[array]::IndexOf($argList, '--cpus') + 1] | Should -Be '4'
    }

    It 'labels the container so setup can find it whatever image it came from' {
        $argList[[array]::IndexOf($argList, '--label') + 1] | Should -Be 'scoop-runner=1'
    }

    It 'names the image last' {
        $argList[-1] | Should -Be 'scoop-runner:ltsc2025'
    }
}

Describe 'Get-RunnerJitConfig' -Tag 'Light' {
    BeforeAll {
        Mock -ModuleName RunnerLauncher Invoke-RestMethod {
            [pscustomobject]@{ encoded_jit_config = 'ENCODED'; runner = @{ id = 7 } }
        }
        $script:result = Get-RunnerJitConfig -Owner 'o' -Repo 'r' -Token 'tok' -Name 'dakar-1' -Label 'a', 'b'
    }

    It 'returns the encoded JIT config' {
        $result | Should -Be 'ENCODED'
    }

    It 'posts to the repository generate-jitconfig endpoint with the token' {
        Should -Invoke -ModuleName RunnerLauncher Invoke-RestMethod -Times 1 -Scope Describe -ParameterFilter {
            $Method -eq 'Post' -and
            $Uri -eq 'https://api.github.com/repos/o/r/actions/runners/generate-jitconfig' -and
            $Headers.Authorization -eq 'Bearer tok'
        }
    }

    It 'sends the runner name, default group and labels' {
        Should -Invoke -ModuleName RunnerLauncher Invoke-RestMethod -Times 1 -Scope Describe -ParameterFilter {
            $b = $Body | ConvertFrom-Json
            $b.name -eq 'dakar-1' -and $b.runner_group_id -eq 1 -and
            (@($b.labels) -join ',') -eq 'a,b'
        }
    }
}

Describe 'New-RunnerName' -Tag 'Light' {
    It 'is unique per call and carries the prefix' {
        $a = New-RunnerName -Prefix 'dakar'
        $b = New-RunnerName -Prefix 'dakar'
        $a | Should -Match '^dakar-\d{8}-\d{6}-[0-9a-f]{4}$'
        $a | Should -Not -Be $b
    }
}

Describe 'Stored runner token' -Tag 'Light' {
    It 'round-trips through the protected file' {
        $path = Join-Path $TestDrive 'token.bin'
        Set-StoredRunnerToken -Path $path -Token 'github_pat_example'
        Get-StoredRunnerToken -Path $path | Should -BeExactly 'github_pat_example'
    }

    It 'does not store the token in clear text' {
        $path = Join-Path $TestDrive 'token2.bin'
        Set-StoredRunnerToken -Path $path -Token 'github_pat_example'
        [IO.File]::ReadAllText($path) | Should -Not -Match 'github_pat_example'
    }

    It 'overwrites an existing token (twice-runnable)' {
        $path = Join-Path $TestDrive 'token3.bin'
        Set-StoredRunnerToken -Path $path -Token 'one'
        Set-StoredRunnerToken -Path $path -Token 'two'
        Get-StoredRunnerToken -Path $path | Should -BeExactly 'two'
    }
}

Describe 'Test-RunnerRunFailed' -Tag 'Light' {
    # run.cmd exits 0 even when the listener rejects its config, so a container
    # that only lived a few seconds counts as a failure and must back off.
    It 'fails a non-zero exit' {
        Test-RunnerRunFailed -ExitCode 1 -Duration ([TimeSpan]::FromMinutes(10)) | Should -BeTrue
    }
    It 'fails a zero exit that ended too quickly to have run a job' {
        Test-RunnerRunFailed -ExitCode 0 -Duration ([TimeSpan]::FromSeconds(20)) | Should -BeTrue
    }
    It 'passes a quick zero exit when the runner reported running a job' {
        Test-RunnerRunFailed -ExitCode 0 -Duration ([TimeSpan]::FromSeconds(20)) -RanJob | Should -BeFalse
    }
    It 'passes a zero exit after a real job' {
        Test-RunnerRunFailed -ExitCode 0 -Duration ([TimeSpan]::FromMinutes(3)) | Should -BeFalse
    }
}