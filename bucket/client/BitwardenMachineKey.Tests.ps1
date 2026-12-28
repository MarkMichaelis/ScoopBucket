#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the owner's Bitwarden machine key (#764).

.DESCRIPTION
    Windows Credential Manager and the sign-in box are replaced by fakes, except
    in the last Describe, which saves and removes an entry with a random name.
    No test reads or writes the real entry. Every id and token here is made up.
#>

BeforeAll {
    $script:ScriptPath = Join-Path $PSScriptRoot 'BitwardenMachineKey.ps1'
    . $script:ScriptPath
    $script:Org = '11111111-2222-3333-4444-555555555555'
    $script:Project = '66666666-7777-8888-9999-aaaaaaaaaaaa'
    # Put together here, so that no text in the file looks like a real token.
    $script:Token = '0.' + $script:Project + '.' + ('x' * 30) + ':' + ('A' * 22) + '=='
    function New-Entry([string]$UserName = $script:Org, [string]$Secret = $script:Token, [int]$Persist = 2) {
        [pscustomobject]@{ UserName = $UserName; Secret = $Secret; Persist = $Persist }
    }
}

Describe 'Bitwarden machine key (#764)' -Tag 'Light' {

    BeforeEach {
        $script:Store = [System.Collections.Generic.List[object]]::new()
        $script:Answers = [System.Collections.Generic.Queue[object]]::new()
        $script:Messages = [System.Collections.Generic.List[string]]::new()
        Mock Get-KeyEntry { $script:Store.ToArray() }
        Mock Save-KeyEntry { $script:Store.Add((New-Entry $Scope $Token)) }
        Mock Read-KeyEntry { $script:Messages.Add($Message); $script:Answers.Dequeue() }
        Mock Test-CanAsk { $true }
    }

    It 'asks for the key and saves it when there is none' {
        $script:Answers.Enqueue((New-Entry " $($script:Org.ToUpper()) " " $($script:Token) "))

        $out = Set-BitwardenMachineKey 6>&1 | Out-String

        $script:Store.Count | Should -Be 1
        $script:Store[0].UserName | Should -BeExactly $script:Org
        $script:Store[0].Secret | Should -BeExactly $script:Token
        $out | Should -Match 'saved'
        $out | Should -Not -Match ('x' * 30) -Because 'the token must not be printed'
    }

    It 'accepts a project id after the organization id' {
        $script:Answers.Enqueue((New-Entry "$($script:Org)/$($script:Project)"))
        Set-BitwardenMachineKey 6>$null
        $script:Store[0].UserName | Should -BeExactly "$($script:Org)/$($script:Project)"
    }

    It 'keeps a good entry without asking, also on a second run' {
        $script:Store.Add((New-Entry))
        Set-BitwardenMachineKey 6>$null
        Set-BitwardenMachineKey 6>$null
        Should -Invoke Read-KeyEntry -Times 0 -Exactly
        Should -Invoke Save-KeyEntry -Times 0 -Exactly
    }

    It 'asks again, and says why, when the organization id is given as the token' {
        $script:Answers.Enqueue((New-Entry $script:Org $script:Org))
        $script:Answers.Enqueue((New-Entry))
        Set-BitwardenMachineKey 6>$null
        $script:Messages.Count | Should -Be 2
        $script:Messages[1] | Should -Match 'not the organization id'
        # The box joins lines that end in a line feed only.
        $script:Messages[1] | Should -Not -Match '(?<!\r)\n'
        $script:Store[0].Secret | Should -BeExactly $script:Token
    }

    It 'saves nothing when the box is cancelled' {
        $script:Answers.Enqueue($null)
        { Set-BitwardenMachineKey 6>$null } | Should -Throw '*cancelled*'
        $script:Store.Count | Should -Be 0
    }

    It 'changes nothing, and does not ask, when <Case>' -ForEach @(
        @{ Case = 'the entry has another user name'; Entries = { New-Entry 'someone' }; Says = '*organization id*' }
        @{ Case = 'the project id is not an id'; Entries = { New-Entry "$($script:Org)/project" }; Says = '*organization id*' }
        @{ Case = 'the project id is missing after the slash'; Entries = { New-Entry "$($script:Org)/" }; Says = '*organization id*' }
        @{ Case = 'the user name has three ids'; Entries = { New-Entry "$($script:Org)/$($script:Project)/$($script:Project)" }; Says = '*organization id*' }
        @{ Case = 'the organization id is all zeros'; Entries = { New-Entry ([guid]::Empty.ToString()) }; Says = '*organization id*' }
        @{ Case = 'the entry holds the organization id as its token'; Entries = { New-Entry $script:Org $script:Org }; Says = '*access token*' }
        @{ Case = 'there are two entries with the name'; Entries = { (New-Entry), (New-Entry $script:Org 'other-secret' 3) }; Says = '*2 entries*this PC only, right form*roaming, wrong form*' }
    ) {
        foreach ($e in & $Entries) { $script:Store.Add($e) }
        $before = $script:Store.ToArray() | ConvertTo-Json

        $caught = { Set-BitwardenMachineKey 6>$null } | Should -Throw $Says -PassThru

        "$caught" | Should -Not -Match "other-secret|$('x' * 30)"
        $script:Store.ToArray() | ConvertTo-Json | Should -BeExactly $before
        Should -Invoke Read-KeyEntry -Times 0 -Exactly
        Should -Invoke Save-KeyEntry -Times 0 -Exactly
    }

    It 'says that a kept entry is roaming, and that Windows can hide a second one' {
        $script:Store.Add((New-Entry -Persist 3))
        $out = Set-BitwardenMachineKey 6>&1 | Out-String
        $out | Should -Match '\(roaming\)'
        $out -replace '\s+', ' ' | Should -Match 'hide a second entry'
    }

    It 'does not replace an entry that appears while the box is open' {
        Mock Read-KeyEntry { $script:Store.Add((New-Entry -Persist 3)); New-Entry }
        { Set-BitwardenMachineKey 6>$null } | Should -Throw '*while the box was open*'
        Should -Invoke Save-KeyEntry -Times 0 -Exactly
    }

    It 'fails at once, with the command to use, when nobody can answer' {
        Mock Test-CanAsk { $false }
        { Set-BitwardenMachineKey 6>$null } | Should -Throw '*cmdkey /generic:Multiplex:BitwardenSecretsManager*'
        Should -Invoke Read-KeyEntry -Times 0 -Exactly
    }

    It 'fails when Windows returns something else than was saved' {
        Mock Save-KeyEntry { $script:Store.Add((New-Entry $Scope 'stale')) }
        $script:Answers.Enqueue((New-Entry))
        { Set-BitwardenMachineKey 6>$null } | Should -Throw '*did not return*'
    }
}

Describe 'Bitwarden machine key: when it can ask' -Tag 'Light' {
    It 'opens a window: <Expected>, with <Name> set' -ForEach @(
        @{ Name = 'CI'; Expected = $false }
        @{ Name = 'SSH_CONNECTION'; Expected = $false }
        @{ Name = 'SCOOPBUCKET_TEST_NOTHING'; Expected = $true }
    ) {
        Mock Test-InteractiveSession { $true }
        $saved = @{ CI = $env:CI; SSH_CONNECTION = $env:SSH_CONNECTION; SSH_CLIENT = $env:SSH_CLIENT; SCOOPBUCKET_TEST_NOTHING = $null }
        try {
            # Only the one under test, or a CI run would pass for the other.
            $env:CI = $env:SSH_CONNECTION = $env:SSH_CLIENT = $null
            Set-Item "env:$Name" 'true'
            Test-CanAsk | Should -Be $Expected
        } finally { foreach ($key in $saved.Keys) { Set-Item "env:$key" $saved[$key] } }
    }

    It 'knows that nobody can answer in a -NonInteractive run' {
        $out = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command ". '$($script:ScriptPath)'; Test-InteractiveSession"
        $out | Should -Be 'False'
    }

    It 'does nothing while $env:Data is not set' {
        $saved = $env:Data
        try {
            $env:Data = ''
            $out = & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $script:ScriptPath *>&1 | Out-String
            $LASTEXITCODE | Should -Be 0 -Because $out
            $out | Should -Match 'is not set'
        } finally { $env:Data = $saved }
    }
}

Describe 'Bitwarden machine key in the bucket' -Tag 'Light', 'Bundle' {
    It 'is the owner''s own item, off by default, and runs the script it ships' {
        $manifest = Get-Content -Raw (Join-Path $PSScriptRoot 'BitwardenMachineKey.json') | ConvertFrom-Json
        $manifest.'##' | Should -Match '^picker: personal'
        $manifest.installer.script | Should -Be '& "$dir\BitwardenMachineKey.ps1"'
        @($manifest.url) | Should -Match '/bucket/client/BitwardenMachineKey\.ps1$'

        Import-Module (Join-Path $PSScriptRoot '../../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
        $package = Get-Package -BucketPath (Split-Path $PSScriptRoot) | Where-Object Name -EQ 'Bitwarden machine key'
        $package.Id | Should -Be 'MarkMichaelis/BitwardenMachineKey'
        $package.Default | Should -BeFalse
    }
}

Describe 'Bitwarden machine key in the real Credential Manager' -Tag 'Light' -Skip:(-not $IsWindows) {
    BeforeAll { $script:Target = "ScoopBucket-test:$([guid]::NewGuid())" }
    AfterAll {
        if ($script:Written) {
            cmdkey.exe "/delete:$($script:Target)" | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "The test entry $($script:Target) could not be removed." }
        }
    }

    It 'saves an entry that Windows returns unchanged, and finds only the exact name' {
        $before = try { @(Get-KeyEntry $script:Target) } catch {
            if ("$_" -notmatch 'no access to Credential Manager') { throw }
            Set-ItResult -Skipped -Because 'this session has no Credential Manager'
            return
        }
        $before.Count | Should -Be 0

        Save-KeyEntry $script:Target $script:Org $script:Token
        $script:Written = $true

        $found = @(Get-KeyEntry $script:Target)
        $found.Count | Should -Be 1
        $found[0].UserName | Should -BeExactly $script:Org
        $found[0].Secret | Should -BeExactly $script:Token
        $found[0].Persist | Should -Be 2
        @(Get-KeyEntry $script:Target.Substring(0, 30)).Count | Should -Be 0

        Mock Read-KeyEntry { throw 'must not ask' }
        { Set-BitwardenMachineKey -Target $script:Target 6>$null } | Should -Not -Throw
    }
}
