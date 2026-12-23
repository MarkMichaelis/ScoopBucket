#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.2.0' }

<#
.SYNOPSIS
    Update-Package says so when the bucket refresh did not work (#703).
#>

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Update-Package reports a bucket refresh that failed (#703)' -Tag 'Light', 'Module' {

    BeforeEach {
        # Two clones, made from one source. scoop is a stand-in that exits 0
        # whatever happens, as the real one does.
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:src = Join-Path $script:root 'src'
        $script:id = '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'commit.gpgsign=false'
        git init -q $script:src
        git -C $script:src @id commit -q --allow-empty -m one
        foreach ($name in 'main', 'Mine') { git clone -q $script:src (Join-Path $script:root 'buckets' $name) }
        # Not a clone, so scoop does not pull it.
        New-Item -ItemType Directory -Path (Join-Path $script:root 'buckets' 'plain') | Out-Null
        git -C $script:src @id commit -q --allow-empty -m two
        $script:pull = @('main', 'Mine')

        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-ScoopRoot { $script:root }
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-BucketPath { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-ScoopQuietUpdate { }
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
            foreach ($name in $script:pull) { git -C (Join-Path $script:root 'buckets' $name) pull -q }
            $global:LASTEXITCODE = 0
            'Update failed.'
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedBucketRefresh {
            foreach ($name in $script:pull) { git -C (Join-Path $script:root 'buckets' $name) pull -q }
            @{ State = 'Refreshed'; Reason = '' }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages {
            [pscustomobject]@{ Bundle = 'S'; BundlePath = 'C:\fake\S.ps1'; Packages = @([Package]@{ Name = 's1'; Installer = 'scoop'; Id = 'main/s1' }) }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackageObjects { [Package]@{ Name = 's1'; Installer = 'scoop'; Id = 'main/s1' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageUpdate { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-UpdateStatus { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-GitCloneWritable { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { '' }
        $script:interactive = $true
        $script:ssh = $false
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext {
            [pscustomobject]@{ Elevated = $false; Interactive = $script:interactive; Ssh = $script:ssh; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
        }

        function Invoke-Update([hashtable]$With = @{}) {
            Update-Package -Name 's1' -SkipCompletion @With -WarningVariable warned -WarningAction SilentlyContinue | Out-Null
            $script:warnings = $warned -join "`n"
        }
    }

    AfterEach {
        # Whatever happened to the refresh, the updates still ran.
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageUpdate -Times 1 -Exactly
    }

    It 'warns when scoop exits 0 and updated nothing' {
        $script:pull = @()
        Invoke-Update
        $script:warnings | Should -Match 'did not bring these buckets up to date: main, Mine\.'
    }

    It 'names only the bucket that was left behind' {
        $script:pull = @('main')
        Invoke-Update
        $script:warnings | Should -Match 'up to date: Mine\.'
    }

    It 'does not warn when every clone was updated' {
        Invoke-Update
        $script:warnings | Should -BeNullOrEmpty
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
    }

    It 'does not count a folder whose .git is a file as a clone' {
        Set-Content -LiteralPath (Join-Path $script:root 'buckets' 'plain' '.git') -Value 'gitdir: elsewhere'
        Invoke-Update
        $script:warnings | Should -BeNullOrEmpty
    }

    It 'warns that it could not check when <Why>' -ForEach @(
        @{ Why = 'the scoop root is not found';          Root = { throw 'no scoop root' } }
        @{ Why = 'the bucket folders cannot be listed'; Root = { Join-Path $TestDrive 'missing' } }
    ) {
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-ScoopRoot $Root
        Invoke-Update
        $script:warnings | Should -Match 'could not be checked'
    }

    Context 'when a normal window cannot write to a clone' {
        BeforeEach {
            # Only one of them, so every clone has to be checked.
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-GitCloneWritable { (Split-Path -Leaf $Path) -ne 'Mine' }
        }

        It 'asks, refreshes elevated, and does not warn' {
            Invoke-Update
            $script:warnings | Should -BeNullOrEmpty
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 1 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedBucketRefresh -Times 1 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket scoop -Times 0 -Exactly
        }

        It 'warns when the elevated refresh left a bucket behind' {
            $script:pull = @('main')
            Invoke-Update
            $script:warnings | Should -Match 'up to date: Mine\..*in an elevated window'
        }

        It 'warns when the answer is no, and does not elevate' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { 'n' }
            Invoke-Update
            $script:warnings | Should -Match 'refresh was not run'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedBucketRefresh -Times 0 -Exactly
        }

        It 'warns without asking when nobody can answer (<Why>)' -ForEach @(
            @{ Why = 'not interactive'; Interactive = $false; Ssh = $false; With = @{} }
            @{ Why = 'SSH';             Interactive = $true;  Ssh = $true;  With = @{} }
            @{ Why = '-Confirm:$false'; Interactive = $true;  Ssh = $false; With = @{ Confirm = $false } }
        ) {
            $script:interactive = $Interactive
            $script:ssh = $Ssh
            Invoke-Update $With
            $script:warnings | Should -Match "needs admin.*Run 'scoop update' in an elevated window"
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedBucketRefresh -Times 0 -Exactly
        }

        It 'warns with the reason when the Windows prompt is cancelled' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedBucketRefresh { @{ State = 'Failed'; Reason = 'the Windows admin prompt was cancelled' } }
            Invoke-Update
            $script:warnings | Should -Match 'admin prompt was cancelled'
        }
    }
}
