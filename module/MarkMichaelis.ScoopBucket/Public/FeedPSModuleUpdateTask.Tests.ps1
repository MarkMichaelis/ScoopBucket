#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the daily update of the PSModules modules (#683).

.DESCRIPTION
    Light tests never touch Task Scheduler, the network, or the real module
    folder. The Heavy test registers a REAL task under a throwaway name, runs
    a harmless script through it, and removes it. It must also pass in a
    window that is not elevated, because that is how Install-Package runs.
#>

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1') -Force
    $script:goodList = '{ "feeds": [ { "name": "MarkMichaelis", "url": "https://nuget.pkg.github.com/MarkMichaelis/index.json" } ], "modules": [ { "name": "Alpha", "feed": "MarkMichaelis" } ] }'
}

Describe 'Register-FeedPSModuleUpdateTask' -Tag 'Light' {

    BeforeEach {
        $script:existing = $null
        $script:scriptPath = 'C:\ProgramData\scoop\buckets\MarkMichaelis\module\MarkMichaelis.ScoopBucket\Scripts\Update-FeedPSModule.ps1'
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleInstalled { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-FeedPSModuleUpdateScript { $script:scriptPath }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ScheduledTask { $script:existing }
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask {
            $script:existing = [pscustomobject]@{
                State = 'Ready'; Description = $Description; Actions = @($Action)
                Triggers = @($Trigger); Settings = $Settings; Principal = $Principal
            }
        }
    }

    It 'registers a daily task that runs as the user, not elevated, and catches up a missed start' {
        Register-FeedPSModuleUpdateTask

        $script:existing.Triggers[0].DaysInterval | Should -Be 1
        $script:existing.Triggers[0].StartBoundary | Should -Match 'T08:00:00$'
        $script:existing.Settings.StartWhenAvailable | Should -BeTrue
        [string]$script:existing.Principal.RunLevel | Should -Be 'Limited'
        [string]$script:existing.Principal.LogonType | Should -Be 'Interactive'
        $script:existing.Actions[0].Execute | Should -Match 'conhost\.exe$'
        $script:existing.Actions[0].Arguments | Should -Match ([regex]::Escape("-File `"$script:scriptPath`""))
    }

    It 'is twice-runnable: the second run registers nothing' {
        Register-FeedPSModuleUpdateTask
        Register-FeedPSModuleUpdateTask
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask -Times 1 -Exactly
    }

    It 'repairs a task that points at another script' {
        Register-FeedPSModuleUpdateTask
        $script:scriptPath = 'D:\scoop\buckets\MarkMichaelis\module\MarkMichaelis.ScoopBucket\Scripts\Update-FeedPSModule.ps1'
        Register-FeedPSModuleUpdateTask
        $script:existing.Actions[0].Arguments | Should -Match 'D:\\scoop'
    }

    It 'leaves a task the user disabled alone' {
        $script:existing = [pscustomobject]@{ State = 'Disabled'; Description = 'old'; Actions = @() }
        Register-FeedPSModuleUpdateTask
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask -Times 0 -Exactly
    }

    It 'registers nothing while no listed module is installed (no access to the feeds)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleInstalled { $false }
        Register-FeedPSModuleUpdateTask
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask -Times 0 -Exactly
    }

    It 'registers nothing under SYSTEM' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $true }
        Register-FeedPSModuleUpdateTask
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask -Times 0 -Exactly
    }

    It 'warns, and does not fail the package, when Windows refuses the task' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask { throw 'Access is denied.' }
        Register-FeedPSModuleUpdateTask -WarningVariable warnings -WarningAction SilentlyContinue
        ($warnings.Message -join "`n") | Should -Match 'Access is denied'
    }

    It 'warns when the bucket clone is too old to hold the script' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-FeedPSModuleUpdateScript { }
        Register-FeedPSModuleUpdateTask -WarningVariable warnings -WarningAction SilentlyContinue
        ($warnings.Message -join "`n") | Should -Match 'scoop update'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Register-ScheduledTask -Times 0 -Exactly
    }
}

Describe 'Resolve-FeedPSModuleUpdateScript' -Tag 'Light' {
    BeforeAll {
        function script:New-Clone([string]$Root, [string]$Bucket) {
            $file = Join-Path $Root 'buckets' $Bucket 'module' 'MarkMichaelis.ScoopBucket' 'Scripts' 'Update-FeedPSModule.ps1'
            New-Item -ItemType File -Path $file -Force | Out-Null
            $file
        }
    }

    It 'finds the script in the bucket clone, and prefers the MarkMichaelis bucket' {
        $root = Join-Path $TestDrive 'scoopA'
        New-Clone $root 'LocalRepo' | Out-Null
        $expected = New-Clone $root 'MarkMichaelis'
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ roots = @((Join-Path $TestDrive 'absent'), $root) } {
            Resolve-FeedPSModuleUpdateScript -ScoopRoot $roots
        } | Should -Be $expected
    }

    It 'returns nothing without a clone, rather than the copy beside this module' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ root = (Join-Path $TestDrive 'absent') } {
            Resolve-FeedPSModuleUpdateScript -ScoopRoot $root
        } | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-FeedPSModuleDailyUpdate' -Tag 'Light' {

    BeforeEach {
        $script:logRoot = Join-Path $TestDrive ([guid]::NewGuid())
        $script:usedList = $null
        $script:download = $script:goodList
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value $script:download }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-FeedPSModule {
            $script:usedList = $ListPath
            Write-Host 'Installed Alpha 1.2.3.'
            Write-Warning 'one warning'
        }
        function script:Invoke-Daily {
            InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ root = $script:logRoot } { Invoke-FeedPSModuleDailyUpdate -LogRoot $root }
        }
        function script:Get-Log { Get-Content -LiteralPath (Join-Path $script:logRoot 'PSModules.log') -Raw }
    }

    It 'updates from the newest list on GitHub, logs what happened, and returns 0' {
        Invoke-Daily | Should -Be 0
        $script:usedList | Should -Be (Join-Path $script:logRoot 'FeedPSModules.json')
        Get-Log | Should -Match 'Installed Alpha 1\.2\.3\.'
        Get-Log | Should -Match 'WARNING: one warning'
        Get-Log | Should -Match 'Finished \(exit 0\)'
    }

    It 'uses the bucket copy when the download fails' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest { throw 'No such host is known.' }
        Invoke-Daily | Should -Be 0
        (Resolve-Path $script:usedList).Path | Should -Be (Resolve-Path (Join-Path $PSScriptRoot '..\FeedPSModules.json')).Path
        Get-Log | Should -Match 'WARNING: .*No such host'
    }

    It 'refuses a downloaded list that <Why>' -ForEach @(
        @{ Why = 'sends the token to another host'; Old = 'https://nuget.pkg.github.com/MarkMichaelis/index.json'; New = 'https://nuget.pkg.github.com.evil.invalid/index.json' }
        @{ Why = 'repoints PSGallery'; Old = '"MarkMichaelis"'; New = '"PSGallery"' }
        @{ Why = 'names an unknown owner'; Old = 'MarkMichaelis'; New = 'Stranger' }
        @{ Why = 'names a module outside the folder'; Old = '"name": "Alpha"'; New = '"name": "..\\..\\Alpha"' }
        @{ Why = 'names an unknown feed'; Old = '"feed": "MarkMichaelis"'; New = '"feed": "FeedZ"' }
        @{ Why = 'has no modules'; Old = '{ "name": "Alpha", "feed": "MarkMichaelis" }'; New = '' }
        @{ Why = 'is not JSON'; Old = '{ "feeds"'; New = '<html>' }
    ) {
        $script:download = $script:goodList.Replace($Old, $New)
        $script:download | Should -Not -Be $script:goodList
        Invoke-Daily | Should -Be 0
        $script:usedList | Should -Not -Be (Join-Path $script:logRoot 'FeedPSModules.json')
        $script:usedList | Should -Not -BeNullOrEmpty
    }

    It 'accepts the list this repository ships' {
        $shipped = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\FeedPSModules.json') -Raw | ConvertFrom-Json
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ list = $shipped } { Test-FeedPSModuleList $list } | Should -BeTrue
    }

    It 'logs a failure and returns 1' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-FeedPSModule { throw 'No GitHub token' }
        Invoke-Daily | Should -Be 1
        Get-Log | Should -Match 'ERROR: No GitHub token'
        Get-Log | Should -Match 'Finished \(exit 1\)'
    }

    It 'still updates when the log cannot be written' {
        New-Item -ItemType Directory -Path $script:logRoot | Out-Null
        $held = [IO.File]::Open((Join-Path $script:logRoot 'PSModules.log'), 'Create', 'Write', 'None')
        try {
            $held.SetLength(1MB + 1)
            Invoke-Daily | Should -Be 0
        } finally { $held.Dispose() }
        $script:usedList | Should -Not -BeNullOrEmpty
    }

    It 'rotates a log past the size cap' {
        New-Item -ItemType Directory -Path $script:logRoot | Out-Null
        [IO.File]::WriteAllText((Join-Path $script:logRoot 'PSModules.log'), 'x' * (1MB + 1))
        Invoke-Daily | Out-Null
        Join-Path $script:logRoot 'PSModules.log.1' | Should -Exist
        (Get-Item (Join-Path $script:logRoot 'PSModules.log')).Length | Should -BeLessThan 1MB
    }
}

Describe 'The registered task (real Task Scheduler)' -Tag 'Heavy' {
    It 'registers without elevation, runs its script, and survives a second registration' {
        $name = "ScoopBucket-Test-$([guid]::NewGuid().ToString('N'))"
        $path = '\MarkMichaelis.ScoopBucket\'
        $dir = Join-Path $TestDrive 'with space'
        New-Item -ItemType Directory -Path $dir | Out-Null
        $proof = Join-Path $dir 'ran.txt'
        $script:probe = Join-Path $dir 'probe.ps1'
        Set-Content -LiteralPath $script:probe -Value "Set-Content -LiteralPath '$proof' -Value ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)"
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleInstalled { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-FeedPSModuleUpdateScript { $script:probe }
        try {
            Register-FeedPSModuleUpdateTask -TaskName $name -TaskPath $path -WarningAction Stop 6>&1 | Should -Match '^Registered the task'
            # Windows gives the task back as registered, so nothing to repair.
            Register-FeedPSModuleUpdateTask -TaskName $name -TaskPath $path -WarningAction Stop 6>&1 | Should -BeNullOrEmpty

            Start-ScheduledTask -TaskName $name -TaskPath $path
            $deadline = (Get-Date).AddMinutes(2)
            while (-not (Test-Path $proof) -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 500 }
            $proof | Should -Exist
            Start-Sleep -Seconds 1
            # With UAC off, every process of an administrator holds the full token.
            if ((Get-ItemPropertyValue 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System' EnableLUA) -ne 0) {
                (Get-Content -LiteralPath $proof -Raw).Trim() | Should -Be 'False'
            }
        } finally {
            Unregister-ScheduledTask -TaskName $name -TaskPath $path -Confirm:$false -ErrorAction SilentlyContinue
        }
    }
}
