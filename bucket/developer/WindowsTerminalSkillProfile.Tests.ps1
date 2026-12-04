#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for Set-WindowsTerminalSkillProfileImport in PowerShellSetup.ps1
    (#595): the profile line that loads the Windows Terminal Copilot skill.

.DESCRIPTION
    The profile is shared (OneDrive) across accounts and machines, but the
    skill is cloned per account and only does anything inside Windows
    Terminal. So the line must load it only in a Windows Terminal session
    ($env:WT_SESSION) when it is installed for this account, and an older
    unguarded line must be replaced rather than duplicated.

    PowerShellSetup.ps1 runs top to bottom, so the function is extracted
    from its AST instead of dot-sourcing the script.
#>

BeforeAll {
    $scriptPath = Join-Path $PSScriptRoot 'PowerShellSetup.ps1'
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$null)
    $function = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Set-WindowsTerminalSkillProfileImport'
        }, $true)
    if (-not $function) { throw 'Set-WindowsTerminalSkillProfileImport not found in PowerShellSetup.ps1' }
    . ([scriptblock]::Create($function.Extent.Text))

    $script:unguarded = 'Import-Module "$env:USERPROFILE\.copilot\skills\windows-terminal\WindowsTerminalSkill.psd1"'
}

Describe 'Set-WindowsTerminalSkillProfileImport (#595)' -Tag 'Light' {
    BeforeEach {
        $script:profilePath = Join-Path $TestDrive 'profile.ps1'
        Remove-Item -LiteralPath $script:profilePath -ErrorAction SilentlyContinue
    }

    It 'adds one guarded line to a new profile' {
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $lines = @(Get-Content -LiteralPath $script:profilePath | Where-Object { $_ -match 'WindowsTerminalSkill' })
        $lines.Count | Should -Be 1
        $lines[0] | Should -Match '\$env:WT_SESSION'
        $lines[0] | Should -Match 'Test-Path'
    }

    It 'replaces an older unguarded line and keeps the rest of the profile' {
        Set-Content -LiteralPath $script:profilePath -Value @('# mine', $script:unguarded, 'Set-Alias x y')
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $content = @(Get-Content -LiteralPath $script:profilePath)
        $content | Should -Not -Contain $script:unguarded
        @($content | Where-Object { $_ -match 'WindowsTerminalSkill' }).Count | Should -Be 1
        $content | Should -Contain '# mine'
        $content | Should -Contain 'Set-Alias x y'
    }

    It 'changes nothing on a second run' {
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $first = Get-Content -Raw -LiteralPath $script:profilePath
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        Get-Content -Raw -LiteralPath $script:profilePath | Should -BeExactly $first
    }

    Context 'the written line, run as a profile would' {
        BeforeEach {
            Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
            $script:line = @(Get-Content -LiteralPath $script:profilePath | Where-Object { $_ -match 'WindowsTerminalSkill' })[0]
            $script:savedProfile = $env:USERPROFILE
            $script:savedWt = $env:WT_SESSION
            $env:USERPROFILE = Join-Path $TestDrive 'home'
        }
        AfterEach {
            $env:USERPROFILE = $script:savedProfile
            $env:WT_SESSION = $script:savedWt
        }

        It 'does nothing, without an error, when the skill is not installed for this account' {
            $env:WT_SESSION = 'test'
            Mock Import-Module { }
            { Invoke-Expression $script:line } | Should -Not -Throw
            Should -Invoke Import-Module -Times 0 -Exactly
        }

        It 'does nothing outside Windows Terminal (e.g. an SSH session)' {
            $env:WT_SESSION = $null
            New-Item -ItemType File -Path (Join-Path $env:USERPROFILE '.copilot\skills\windows-terminal\WindowsTerminalSkill.psd1') -Force | Out-Null
            Mock Import-Module { }
            Invoke-Expression $script:line
            Should -Invoke Import-Module -Times 0 -Exactly
        }

        It 'imports the skill in Windows Terminal when it is installed' {
            $env:WT_SESSION = 'test'
            New-Item -ItemType File -Path (Join-Path $env:USERPROFILE '.copilot\skills\windows-terminal\WindowsTerminalSkill.psd1') -Force | Out-Null
            Mock Import-Module { }
            Invoke-Expression $script:line
            Should -Invoke Import-Module -Times 1 -Exactly -ParameterFilter { "$Name" -like '*WindowsTerminalSkill.psd1' }
        }
    }
}
