#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the PSModules status file (#714).

.DESCRIPTION
    Each test runs the real Install-FeedPSModule against a fake feed, with
    LOCALAPPDATA inside $TestDrive, and reads the file it leaves behind.
#>

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'The PSModules status file' -Tag 'Light' {

    BeforeEach {
        $script:savedLocal = $env:LOCALAPPDATA
        $env:LOCALAPPDATA = Join-Path $TestDrive ([guid]::NewGuid())
        $script:statusPath = Join-Path $env:LOCALAPPDATA 'MachineUpdaters' 'psmodules.json'
        $script:modules = Join-Path $env:LOCALAPPDATA 'PowerShell\Modules'
        $script:listPath = Join-Path $TestDrive 'list.json'
        Set-Content -LiteralPath $script:listPath -Value '{ "feeds": [ { "name": "FeedA", "url": "https://nuget.example.invalid/FeedA/index.json" } ], "modules": [ { "name": "Alpha", "feed": "FeedA" }, { "name": "Beta", "feed": "FeedA" } ] }'
        $script:disabled = $false

        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleTaskDisabled { $script:disabled }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { 'test-token-not-real' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-FeedPSModuleRepository { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { [pscustomobject]@{ Name = @($Name)[0]; Version = [version]'1.2.3' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource { New-Version $Path @($Name)[0] $Version }

        function script:New-Version([string]$Root, [string]$Name, [string]$Version) {
            $dir = Join-Path $Root $Name $Version
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $dir "$Name.psd1") -Value '@{}'
        }
        function script:Install { Install-FeedPSModule -ListPath $script:listPath -WarningAction SilentlyContinue 6>$null }
        function script:Get-Status { Get-Content -LiteralPath $script:statusPath -Raw | ConvertFrom-Json -DateKind String }
        # An earlier run's file, so that lastSuccess has something to keep.
        function script:Set-OldStatus {
            New-Item -ItemType Directory -Path (Split-Path -Parent $script:statusPath) -Force | Out-Null
            Set-Content -LiteralPath $script:statusPath -Value '{ "schema": 1, "result": "ok", "lastAttempt": "2026-01-02T03:04:05Z", "lastSuccess": "2026-01-02T03:04:05Z" }'
        }
        function script:Set-Unreachable([string]$Module) {
            $script:unreachable = $Module
            Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'No such host is known.' } -ParameterFilter { @($Name)[0] -eq $script:unreachable }
        }
    }
    AfterEach { $env:LOCALAPPDATA = $script:savedLocal }

    It 'records a good run as ok, with every required field of the contract' {
        Install
        $status = Get-Status
        $status.schema | Should -Be 1
        $status.result | Should -BeExactly 'ok'
        $status.lastAttempt | Should -MatchExactly '^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$'
        ([datetimeoffset]::UtcNow - [datetimeoffset]$status.lastAttempt).TotalMinutes | Should -BeLessThan 5
        $status.lastSuccess | Should -Be $status.lastAttempt
        $status.staleAfterHours | Should -Be 48
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $script:statusPath)).Name | Should -Be 'psmodules.json'
    }

    It 'writes the time the same way in a culture with other separators and another calendar' {
        $saved = [cultureinfo]::CurrentCulture
        try {
            [cultureinfo]::CurrentCulture = 'th-TH'
            Install
        } finally { [cultureinfo]::CurrentCulture = $saved }
        ([datetimeoffset]::UtcNow - [datetimeoffset](Get-Status).lastAttempt).TotalMinutes | Should -BeLessThan 5
    }

    It 'records kept, and keeps lastSuccess, when a feed is unreachable' {
        New-Version $script:modules 'Alpha' '1.0.0'
        Set-OldStatus
        Set-Unreachable 'Alpha'
        Install
        $status = Get-Status
        $status.result | Should -BeExactly 'kept'
        $status.lastSuccess | Should -Be '2026-01-02T03:04:05Z'
        $status.lastAttempt | Should -Not -Be '2026-01-02T03:04:05Z'
        $status.message | Should -Be "Could not reach feed 'FeedA'; kept Alpha 1.0.0."
    }

    It 'records failed when one module failed and another was kept, and still throws' {
        New-Version $script:modules 'Alpha' '1.0.0'
        Set-OldStatus
        Set-Unreachable 'Alpha'
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource { throw "Bad download`nfrom https://me:secret@blob.example.invalid/beta?sig=secret now" }
        { Install } | Should -Throw '*Beta*'
        $status = Get-Status
        $status.result | Should -BeExactly 'failed'
        $status.lastSuccess | Should -Be '2026-01-02T03:04:05Z'
        $status.message | Should -Match 'Beta.*Bad download from https://blob\.example\.invalid/beta now'
        $status.message | Should -Not -Match 'secret'
    }

    It 'writes lastSuccess as null when no run ever ended ok' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw ('x' * 1000) }
        { Install } | Should -Throw
        $status = Get-Status
        $status.PSObject.Properties.Name | Should -Contain 'lastSuccess'
        $status.lastSuccess | Should -BeNullOrEmpty
        $status.message.Length | Should -BeLessOrEqual 300
    }

    It 'records kept when the run works from the local module list' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ list = $script:listPath } {
            Invoke-FeedPSModuleRun -ListPath $list -KeptMessage 'Old list.' -Log 'C:\some.log' 6>$null
        }
        $status = Get-Status
        $status.result | Should -BeExactly 'kept'
        $status.message | Should -Be 'Old list.'
        $status.log | Should -Be 'C:\some.log'
    }

    It 'has no file on a machine without feed access and modules, and removes an old one' {
        Set-OldStatus
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { }
        Install
        $script:statusPath | Should -Not -Exist
    }

    It 'removes the file when the user disabled the daily task' {
        Set-OldStatus
        $script:disabled = $true
        Install
        $script:statusPath | Should -Not -Exist
    }

    It 'leaves the file alone for another module folder, and under SYSTEM' {
        Set-OldStatus
        $before = Get-Content -LiteralPath $script:statusPath -Raw
        Install-FeedPSModule -ListPath $script:listPath -ModulesRoot (Join-Path $TestDrive 'other') 6>$null
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $true }
        Install
        Get-Content -LiteralPath $script:statusPath -Raw | Should -Be $before
    }

    It 'does not fail the update when the file cannot be written' {
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA | Out-Null
        Set-Content -LiteralPath (Join-Path $env:LOCALAPPDATA 'MachineUpdaters') -Value 'a file where the folder should be'
        { Install } | Should -Not -Throw
        Join-Path $script:modules 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist
    }
}

Describe 'Test-FeedPSModuleTaskDisabled' -Tag 'Light' {
    It 'is <Expected> for a task that is <State>' -Skip:(-not $IsWindows) -ForEach @(
        @{ State = 'Disabled'; Expected = $true }
        @{ State = 'Ready'; Expected = $false }
        @{ State = 'absent'; Expected = $false }
    ) {
        $script:task = if ($State -ne 'absent') { [pscustomobject]@{ State = $State } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ScheduledTask { $script:task }
        InModuleScope MarkMichaelis.ScoopBucket { Test-FeedPSModuleTaskDisabled } | Should -Be $Expected
    }
}
