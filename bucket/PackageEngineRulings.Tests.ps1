#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior-first tests for the owner rulings on the #465 engine audit.

.DESCRIPTION
    #465 audited every package against the README's installation engine
    preference (winget > scoop > choco) and left four entries for the owner to
    rule on rather than guessing. The rulings are now declarations, and this
    file pins them -- including the one that says "stay where you are", because
    an undefended exception is exactly how `rclone` went wrong in #462/#463:
    the next auditor sees choco, applies rule 1, and silently downgrades.

    exiftool -> winget (OliverBetz.ExifTool 13.59)
        Same software and the same version as choco's 13.59.0, with a
        machine-scope inno installer, so rule 3 (choco = last resort) no
        longer applies. The two packages come from different repackagers of
        Phil Harvey's ExifTool, which is why this needed a ruling.

    Notion -> winget (Notion.Notion 7.36.1)
        Same version as scoop's extras/notion. The owner accepted the MSIX
        packaging shape at machine scope, which is the thing that differs from
        the scoop install it replaces:

            PS> winget show --id Notion.Notion --exact --scope machine
            Installer Type: msix

    Node.js -> winget (OpenJS.NodeJS.LTS), #632
        It stayed on choco while winget lagged it (choco 26.10.0 against
        winget OpenJS.NodeJS 26.7.0 / LTS 24.19.0, observed 2026-10-03). That
        exception expired when winget caught up: on 2026-12-08 choco nodejs
        and winget OpenJS.NodeJS.LTS were both 26.14.0. The LTS id, because
        winget's Current id was behind (26.12.1) the same day. Every npx-based
        MCP server in AIAgents depends on this entry.

    GitKraken -> scoop (extras/gitkraken), #632
        winget's Axosoft.GitKraken is per-user only. This bucket installs Scoop
        packages globally, so extras/gitkraken is the machine-wide install
        that choco used to provide (README rule 2 before rule 3).

    Tagged 'Light' -- harvests declarative [Package] entries; no install side
    effects.
#>

BeforeAll {
    $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }
    $script:pkgs = @(Get-Package -BucketPath $PSScriptRoot)

    $script:exiftool = @($script:pkgs | Where-Object Name -EQ 'exiftool')
    $script:notion   = @($script:pkgs | Where-Object Name -EQ 'Notion')
    $script:node     = @($script:pkgs | Where-Object Name -EQ 'Node.js')
    $script:gitkraken = @($script:pkgs | Where-Object Name -EQ 'GitKraken')
}

Describe 'Engine ruling: exiftool moves to winget' -Tag 'Light','Bundle' {

    It 'declares exactly one exiftool entry, in ClientBasePackages' {
        $script:exiftool.Count     | Should -Be 1
        $script:exiftool[0].Bundle | Should -Be 'ClientBasePackages'
    }

    It 'installs from winget as OliverBetz.ExifTool' {
        $script:exiftool[0].Installer | Should -Be 'winget'
        $script:exiftool[0].Id        | Should -Be 'OliverBetz.ExifTool'
    }

    It 'installs machine-scope (the inno installer resolves at --scope machine)' {
        "$($script:exiftool[0].Scope)" | Should -Not -Be 'user'
    }

    It 'keeps exiftool as its CliCommand with a curated completer' {
        @($script:exiftool[0].CliCommands)          | Should -Be @('exiftool')
        $script:exiftool[0].HasNativeCommandScript  | Should -BeTrue
    }

    It 'records the engine rationale in Notes' {
        $script:exiftool[0].Notes | Should -Match 'winget'
    }
}

Describe 'Engine ruling: Notion moves to winget' -Tag 'Light','Bundle' {

    It 'declares exactly one Notion entry, in ClientBasePackages' {
        $script:notion.Count     | Should -Be 1
        $script:notion[0].Bundle | Should -Be 'ClientBasePackages'
    }

    It 'installs from winget as Notion.Notion' {
        $script:notion[0].Installer | Should -Be 'winget'
        $script:notion[0].Id        | Should -Be 'Notion.Notion'
    }

    It 'installs machine-scope, which is the scope the MSIX installer requires' {
        "$($script:notion[0].Scope)" | Should -Not -Be 'user'
    }

    It 'records the MSIX packaging shape in Notes, since it differs from the scoop install it replaces' {
        $script:notion[0].Notes | Should -Not -BeNullOrEmpty
        $script:notion[0].Notes | Should -Match 'MSIX|msix'
    }
}

Describe 'Engine ruling: Node.js moves to winget once it caught up (#632)' -Tag 'Light','Bundle' {

    It 'declares Node.js once, shared by AIAgents and DeveloperBasePackages' {
        # One declaration in SharedPackages.ps1 (#563), so both bundles write
        # the same node/npm/npx completion block (#222) and cannot drift.
        @($script:node.Bundle | Sort-Object) | Should -Be @('AIAgents', 'DeveloperBasePackages')
        @($script:node | ForEach-Object { "$($_.Installer)|$($_.Id)|$($_.Completion)" } | Sort-Object -Unique) | Should -HaveCount 1
        $script:node = @($script:node | Where-Object Bundle -eq 'AIAgents')
    }

    It 'installs from winget as OpenJS.NodeJS.LTS' {
        # The #465 choco exception expired when winget caught up (#632). Do
        # not move it back without a re-checked version lag in Notes.
        $script:node[0].Installer | Should -Be 'winget'
        $script:node[0].Id        | Should -Be 'OpenJS.NodeJS.LTS'
        $script:node[0].Scope     | Should -Be 'global'
    }

    It 'documents why the choco exception expired, with versions and dates' {
        # The next reader must be able to re-check the claim, not re-derive it.
        $script:node[0].Notes | Should -Match '26\.14\.0'
        $script:node[0].Notes | Should -Match '2026-12-08'
        $script:node[0].Notes | Should -Match '2026-10-03'
    }

    It 'still owns node/npm/npx completion' {
        foreach ($cli in 'node','npm','npx') {
            @($script:node[0].CliCommands) | Should -Contain $cli
        }
        $script:node[0].HasNativeCommandScript | Should -BeTrue
    }
}

Describe 'Engine ruling: GitKraken moves to Scoop, not winget (#632)' -Tag 'Light','Bundle' {

    It 'installs from scoop as extras/gitkraken' {
        $script:gitkraken.Count        | Should -Be 1
        $script:gitkraken[0].Installer | Should -Be 'scoop'
        $script:gitkraken[0].Id        | Should -Be 'extras/gitkraken'
        # Global scope is the reason Scoop beats winget's per-user install.
        $script:gitkraken[0].Scope     | Should -Be 'global'
    }

    It 'documents why winget was not used' {
        # winget's Axosoft.GitKraken is per-user only; record it so the next
        # audit does not apply rule 1 and lose the machine-wide install.
        $script:gitkraken[0].Notes | Should -Match 'Axosoft\.GitKraken'
        $script:gitkraken[0].Notes | Should -Match 'per-user'
    }

    It 'keeps the GitKraken CLI as its companion' {
        @($script:gitkraken[0].Companions) | Should -Contain 'GitKraken CLI'
    }
}
