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
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$parseErrors)
    if ($parseErrors) { throw "PowerShellSetup.ps1 does not parse: $($parseErrors[0].Message)" }
    $script:functionText = $null
    $function = $ast.Find({
            param($node)
            $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Set-WindowsTerminalSkillProfileImport'
        }, $true)
    if (-not $function) { throw 'Set-WindowsTerminalSkillProfileImport not found in PowerShellSetup.ps1' }
    $script:functionText = $function.Extent.Text
    . ([scriptblock]::Create($script:functionText))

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

    It 'collapses several unguarded copies into one guarded line, where the first was' {
        Set-Content -LiteralPath $script:profilePath -Value @('# top', $script:unguarded, 'Set-Alias x y', $script:unguarded, $script:unguarded)
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $content = @(Get-Content -LiteralPath $script:profilePath)
        $content.Count | Should -Be 3
        $content[0] | Should -Be '# top'
        $content[1] | Should -Match '\$env:WT_SESSION'
        $content[2] | Should -Be 'Set-Alias x y'
    }

    It 'keeps comments that mention the skill and a line the user commented out' {
        $comment = '# WindowsTerminalSkill.psd1 is loaded below on purpose'
        $disabled = "# $script:unguarded   # disabled by me"
        Set-Content -LiteralPath $script:profilePath -Value @($comment, $disabled, $script:unguarded)
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $content = @(Get-Content -LiteralPath $script:profilePath)
        $content | Should -Contain $comment
        $content | Should -Contain $disabled
        $content | Should -Not -Contain $script:unguarded
    }

    It 'leaves an indented guarded line the user moved where it is' {
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $guarded = @(Get-Content -LiteralPath $script:profilePath)[-1]
        Set-Content -LiteralPath $script:profilePath -Value @('if ($true) {', "    $guarded", '}', 'Set-Alias x y')
        $before = Get-Content -Raw -LiteralPath $script:profilePath
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        Get-Content -Raw -LiteralPath $script:profilePath | Should -BeExactly $before
    }

    It 'keeps a UTF-8 BOM, LF line endings, a missing final newline and non-ASCII text' {
        $text = "# café → ✔`n$script:unguarded`n`$b = 2"
        [IO.File]::WriteAllText($script:profilePath, $text, [Text.UTF8Encoding]::new($true))
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $bytes = [IO.File]::ReadAllBytes($script:profilePath)
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        $after = [IO.File]::ReadAllText($script:profilePath)
        $after | Should -Not -Match "`r"
        $after | Should -Match '^# café → ✔\n'
        $after | Should -Match '\$b = 2$'
    }

    It 'keeps a profile without a BOM BOM-less and CRLF' {
        [IO.File]::WriteAllText($script:profilePath, "# a`r`n$script:unguarded`r`n", [Text.UTF8Encoding]::new($false))
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $bytes = [IO.File]::ReadAllBytes($script:profilePath)
        $bytes[0] | Should -Be ([byte][char]'#')
        [IO.File]::ReadAllText($script:profilePath) | Should -Match "^# a`r`nif .+\}`r`n$"
    }

    It 'keeps an ANSI (Windows-1252) profile ANSI, as Windows PowerShell 5.1 writes it' {
        if ([Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage -ne 1252) {
            Set-ItResult -Skipped -Because 'the fixture is Windows-1252; this culture''s ANSI code page differs'
            return
        }
        $ansi = [Text.Encoding]::GetEncoding(1252)
        [IO.File]::WriteAllText($script:profilePath, "# café`r`n$script:unguarded`r`n", $ansi)
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        $bytes = [IO.File]::ReadAllBytes($script:profilePath)
        $bytes[0..5] | Should -Be ([byte[]](0x23, 0x20, 0x63, 0x61, 0x66, 0xE9))
        [IO.File]::ReadAllText($script:profilePath, $ansi) | Should -Match '^# café\r\nif '
    }

    It 'keeps a UTF-16 profile UTF-16, as Out-File and > write it in Windows PowerShell 5.1' {
        [IO.File]::WriteAllText($script:profilePath, "# café`r`n$script:unguarded`r`n", [Text.Encoding]::Unicode)
        Set-WindowsTerminalSkillProfileImport -ProfilePath $script:profilePath
        [IO.File]::ReadAllBytes($script:profilePath)[0..1] | Should -Be ([byte[]](0xFF, 0xFE))
        [IO.File]::ReadAllText($script:profilePath) | Should -Match '^# café\r\nif '
    }

    It 'keeps non-ASCII text intact under Windows PowerShell 5.1, which runs this script too' {
        $powershell = Get-Command powershell.exe -ErrorAction SilentlyContinue
        if (-not $powershell) { Set-ItResult -Skipped -Because 'Windows PowerShell 5.1 is not installed'; return }
        $text = "# café → ✔`r`n$script:unguarded`r`n"
        [IO.File]::WriteAllText($script:profilePath, $text, [Text.UTF8Encoding]::new($true))
        $runner = Join-Path $TestDrive 'run51.ps1'
        [IO.File]::WriteAllText($runner, "$script:functionText`r`nSet-WindowsTerminalSkillProfileImport -ProfilePath '$script:profilePath'", [Text.UTF8Encoding]::new($true))
        & $powershell.Source -NoProfile -ExecutionPolicy Bypass -File $runner
        $LASTEXITCODE | Should -Be 0
        [IO.File]::ReadAllText($script:profilePath) | Should -Match '^# café → ✔\r\nif '
        [IO.File]::ReadAllBytes($script:profilePath)[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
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
