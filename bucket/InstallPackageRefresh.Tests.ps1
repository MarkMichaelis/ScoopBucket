#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.2.0' }

<#
.SYNOPSIS
    Install-Package refreshes the bucket once when it cannot find a name (#684).
#>

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Install-Package refreshes the bucket when a name is missing (#684)' -Tag 'Light', 'Module' {

    BeforeEach {
        # A Scoop root whose clone gains the package 'fresh' when refreshed.
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:bucket = Join-Path $script:root 'buckets' 'Mine' 'bucket'
        New-Item -ItemType Directory -Path $script:bucket -Force | Out-Null
        New-Item -ItemType File -Path (Join-Path $script:bucket 'Alpha.ps1') | Out-Null
        $script:refreshed = $false
        $script:installed = [System.Collections.Generic.List[string]]::new()

        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-ScoopRoot { $script:root }
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-ScoopEntryScript { Join-Path $script:root 'scoop.ps1' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages {
            $names = @('old') + @(if ($script:refreshed) { 'fresh' })
            [pscustomobject]@{
                Bundle = 'Alpha'; BundlePath = (Join-Path $script:bucket 'Alpha.ps1')
                Packages = @($names | ForEach-Object { [Package]@{ Name = $_; Installer = 'custom' } })
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackageObjects {
            [Package]@{ Name = 'old'; Installer = 'custom' }
            [Package]@{ Name = 'fresh'; Installer = 'custom' }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall {
            foreach ($n in $Name) {
                $script:installed.Add($n)
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n; Bundle = $Bundle }
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Import-PackageCompletion { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Host { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket { $script:refreshed = $true; @{ State = 'Refreshed'; Reason = $null } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedProcess { $script:encoded = $EncodedCommand; $script:refreshed = $true; 0 }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ModuleChangedOnDisk { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-CloneUpdated { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-UpdateStatus { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-GitCloneWritable { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { '' }
        $script:interactive = $true
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext {
            [pscustomobject]@{ Elevated = $false; Interactive = $script:interactive; Ssh = $false; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
        }
    }

    It 'refreshes once, finds the package and installs it' {
        $null = Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket
        $script:installed | Should -Be @('fresh')
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
    }

    It 'does not refresh for a name it finds' {
        $null = Install-Package -Name 'old' -SkipCompletion -BucketPath $script:bucket
        $script:installed | Should -Be @('old')
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket -Times 0 -Exactly
    }

    It 'refreshes only once and fails when the name is still missing, installing nothing' {
        { Install-Package -Name 'old', 'typo1', 'typo2' -SkipCompletion -BucketPath $script:bucket } |
            Should -Throw -ExpectedMessage "*no bundle declares a package named 'typo1'*The bucket was refreshed*"
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket -Times 1 -Exactly
        $script:installed.Count | Should -Be 0
    }

    It 'installs nothing and asks for a new window when the refresh changed the module' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ModuleChangedOnDisk { $script:refreshed }
        { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } |
            Should -Throw -ExpectedMessage '*has fresh*Open a new PowerShell window*'
        $script:installed.Count | Should -Be 0
    }

    It 'warns and carries on when the module changed before this run' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ModuleChangedOnDisk { $true }
        $null = Install-Package -Name 'old' -SkipCompletion -BucketPath $script:bucket -WarningVariable w -WarningAction SilentlyContinue
        $script:installed | Should -Be @('old')
        ($w -join "`n") | Should -Match 'open a new PowerShell window'
    }

    It 'does not refresh under -DryRun, and says the copy may be out of date' {
        { Install-Package -Name 'fresh' -DryRun -SkipCompletion -BucketPath $script:bucket } |
            Should -Throw -ExpectedMessage "*named 'fresh'*may be out of date*"
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket -Times 0 -Exactly
    }

    It 'does not refresh for a bucket folder that Scoop does not manage' {
        $checkout = Join-Path $TestDrive 'checkout'
        New-Item -ItemType Directory -Path $checkout -Force | Out-Null
        { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $checkout } | Should -Throw -ExpectedMessage "*named 'fresh'*"
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket -Times 0 -Exactly
    }

    It 'closes the live status bar before it stops' {
        { Install-Package -Name 'typo' -SkipCompletion -BucketPath $script:bucket } | Should -Throw
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-UpdateStatus -ParameterFilter { $Completed } -Times 1 -Exactly
    }

    It 'does not claim a refresh when Scoop left the clone behind' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-CloneUpdated { $false }
        { Install-Package -Name 'typo' -SkipCompletion -BucketPath $script:bucket } |
            Should -Throw -ExpectedMessage '*was not brought up to date*'
    }

    It 'recognizes the Scoop clone from a relative -BucketPath' {
        Push-Location (Split-Path $script:bucket)
        try { $null = Install-Package -Name 'fresh' -SkipCompletion -BucketPath (Join-Path '.' 'bucket') } finally { Pop-Location }
        $script:installed | Should -Be @('fresh')
    }

    It 'reports why when the refresh fails' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket { @{ State = 'Failed'; Reason = 'no network' } }
        { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } |
            Should -Throw -ExpectedMessage '*Refreshing the bucket failed*no network*'
    }

    It 'turns off the commit list in the elevated account before it updates (<State>) (#701)' -ForEach @(
        @{ State = 'not set';       Reply = "'show_update_log' is not set"; Expected = @('config show_update_log', 'config show_update_log false', 'update') }
        @{ State = 'set by owner';  Reply = 'True';                         Expected = @('config show_update_log', 'update') }
    ) {
        $log = Join-Path $script:root 'calls.txt'
        Set-Content -LiteralPath (Join-Path $script:root 'scoop.ps1') -Value @"
Add-Content -LiteralPath '$log' -Value (`$args -join ' ')
if (`$args.Count -eq 2) { Write-Host "$Reply" }
exit 0
"@
        $null = & (Get-Module MarkMichaelis.ScoopBucket) { Invoke-ElevatedBucketRefresh -Context (Get-ElevationContext) }
        # Runs the real command, in a process that has no module, as elevated.
        $null = & (Get-Process -Id $PID).Path -NoProfile -EncodedCommand $script:encoded
        $LASTEXITCODE | Should -Be 0
        Get-Content -LiteralPath $log | Should -Be $Expected
    }

    Context 'when a normal window cannot write to the Scoop clones (#517)' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-GitCloneWritable { $false }
        }

        It 'asks, refreshes elevated, then installs' {
            $null = Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket
            $script:installed | Should -Be @('fresh')
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 1 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Update-ScoopBucket -Times 0 -Exactly
            $command = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($script:encoded))
            $command | Should -BeLike "*scoop.ps1' update; exit `$LASTEXITCODE"
            { [scriptblock]::Create($command) } | Should -Not -Throw
        }

        It 'does not elevate when the answer is no' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { 'n' }
            { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } | Should -Throw -ExpectedMessage '*was not refreshed*'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedProcess -Times 0 -Exactly
        }

        It 'never asks when nobody can answer, and says how to refresh' {
            $script:interactive = $false
            { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } |
                Should -Throw -ExpectedMessage "*Run 'scoop update' in an elevated window*"
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedProcess -Times 0 -Exactly
        }

        It 'says how to refresh when the host turns out to be unable to ask' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { throw 'no prompt here' }
            { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } |
                Should -Throw -ExpectedMessage "*Run 'scoop update' in an elevated window*"
        }

        It 'keeps the reason when a separate admin window fails' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext {
                [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' }
            }
            # Run the real command, unelevated, against a scoop that fails.
            Set-Content -LiteralPath (Join-Path $script:root 'scoop.ps1') -Value "Write-Host 'Update failed.'; exit 1"
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedProcess {
                $null = & (Get-Process -Id $PID).Path -NoProfile -EncodedCommand $EncodedCommand
                $LASTEXITCODE
            }
            { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } |
                Should -Throw -ExpectedMessage '*exited with 1*Update failed.*'
        }

        It 'names an elevated window when the elevated refresh left the clone behind' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-CloneUpdated { $false }
            { Install-Package -Name 'typo' -SkipCompletion -BucketPath $script:bucket } |
                Should -Throw -ExpectedMessage "*Run 'git pull' there in an elevated window*"
        }

        It 'says so when the Windows prompt is cancelled' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedProcess { 1223 }
            { Install-Package -Name 'fresh' -SkipCompletion -BucketPath $script:bucket } |
                Should -Throw -ExpectedMessage '*admin prompt was cancelled*'
        }
    }
}

Describe 'Refresh helpers (#684)' -Tag 'Light', 'Module' {
    It 'sees no module change right after import, and one when the loaded files differ' {
        InModuleScope MarkMichaelis.ScoopBucket {
            Test-ModuleChangedOnDisk | Should -BeFalse
            $saved = $script:LoadedModuleSignature
            try {
                $script:LoadedModuleSignature = 'older'
                Test-ModuleChangedOnDisk | Should -BeTrue
            } finally { $script:LoadedModuleSignature = $saved }
        }
    }

    It 'changes the signature for module code, but not for a test file' {
        $dir = Join-Path $TestDrive 'mod'
        New-Item -ItemType Directory -Path (Join-Path $dir 'Public') -Force | Out-Null
        $file = Join-Path $dir 'Public' 'A.ps1'
        Set-Content -LiteralPath $file -Value 'one'
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ dir = $dir; file = $file } {
            $before = Get-ModuleFileSignature -Path $dir
            Set-Content -LiteralPath (Join-Path $dir 'Public' 'A.Tests.ps1') -Value 'test'
            Get-ModuleFileSignature -Path $dir | Should -BeExactly $before
            Set-Content -LiteralPath $file -Value 'longer'
            Get-ModuleFileSignature -Path $dir | Should -Not -BeExactly $before
        }
    }

    It 'tells a clone that was updated from one that was not' {
        $src = Join-Path $TestDrive 'src'; $dst = Join-Path $TestDrive 'dst'
        $id = '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false'
        git init -q $src
        git -C $src @id commit -q --allow-empty -m one
        git clone -q $src $dst
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ src = $src; dst = $dst; id = $id } {
            Test-CloneUpdated -Path $dst -Since $null | Should -BeFalse   # never fetched
            git -C $src @id commit -q --allow-empty -m two
            git -C $dst fetch -q
            Test-CloneUpdated -Path $dst -Since $null | Should -BeFalse   # fetched, not merged
            git -C $dst pull -q
            Test-CloneUpdated -Path $dst -Since $null | Should -BeTrue
            Test-CloneUpdated -Path $dst -Since (Get-CloneFetchTime -Path $dst) | Should -BeFalse   # not fetched again
        }
    }

    It 'reports a clone whose FETCH_HEAD is read-only as not writable' {
        $git = Join-Path $TestDrive 'clone' '.git'
        New-Item -ItemType Directory -Path $git -Force | Out-Null
        $file = New-Item -ItemType File -Path (Join-Path $git 'FETCH_HEAD') -Force
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ clone = (Split-Path $git) } {
            Test-GitCloneWritable -Path $clone | Should -BeTrue
        }
        if (-not $IsWindows) { return }   # root ignores the read-only bit
        $file.IsReadOnly = $true
        try {
            InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ clone = (Split-Path $git) } {
                Test-GitCloneWritable -Path $clone | Should -BeFalse
            }
        } finally { $file.IsReadOnly = $false }
    }
}
