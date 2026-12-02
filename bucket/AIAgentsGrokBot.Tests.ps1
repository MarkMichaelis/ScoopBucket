#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior-first tests for the AIAgents Grok Bot entry (#588).

.DESCRIPTION
    Grok Bot is xAI's Windows desktop agent app and, since xAI ships no
    Windows Grok chat app, the only xAI desktop app. It installs from winget
    (README rule 1) as xAI.GrokBot. Its manifest declares a nullsoft installer
    with Scope: user and no machine variant, so the package must say
    Scope='user' or winget walks back to a stale machine-applicable version
    (#433). It sits beside Grok CLI (xAI.GrokBuild), which it does not replace.
#>

BeforeAll {
    $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    if (Test-Path $scoopBucketPsd1) {
        Import-Module $scoopBucketPsd1 -Force
    } else {
        Import-Module MarkMichaelis.ScoopBucket -Force
    }
    $script:allPkgs = @(Get-Package -BucketPath $PSScriptRoot)
    $script:bot     = @($script:allPkgs | Where-Object Name -EQ 'Grok Bot')
}

Describe 'AIAgents: Grok Bot desktop app' -Tag 'Light','Bundle' {

    It 'is declared exactly once, in the AIAgents bundle' {
        $script:bot.Count     | Should -Be 1
        $script:bot[0].Bundle | Should -Be 'AIAgents'
    }

    It 'installs from winget as xAI.GrokBot, user scope (the only scope the manifest offers)' {
        $script:bot[0].Installer | Should -Be 'winget'
        $script:bot[0].Id        | Should -Be 'xAI.GrokBot'
        $script:bot[0].Scope     | Should -Be 'user'
    }

    It 'is a desktop app with no CLI commands' {
        @($script:bot[0].CliCommands | Where-Object { $_ }) | Should -BeNullOrEmpty
    }

    It 'does not replace Grok CLI' {
        @($script:allPkgs | Where-Object Id -EQ 'xAI.GrokBuild').Count | Should -Be 1
    }
}
