#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    The Git set-up items GitConfigure was split into (#563), run against a
    throw-away global git config and profile folder.

.DESCRIPTION
    Each script runs in a child pwsh with GIT_CONFIG_GLOBAL, USERPROFILE and
    Data pointed at a temp folder, so nothing touches the real machine. Every
    script is run twice: the second run must change nothing (README's
    twice-runnable contract).
#>

BeforeAll {
    $script:Dir = $PSScriptRoot
    $script:Pwsh = (Get-Process -Id $PID).Path

    function Invoke-SetupScript {
        param([string]$Name, [string]$Root, [string]$Data)
        $env:GIT_CONFIG_GLOBAL = Join-Path $Root '.gitconfig'
        $env:USERPROFILE = Join-Path $Root 'home'
        $env:Data = $Data
        try {
            $out = & $script:Pwsh -NoProfile -NonInteractive -File (Join-Path $script:Dir "$Name.ps1") *>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
        } finally {
            $env:GIT_CONFIG_GLOBAL = $script:SavedGitConfig
            $env:USERPROFILE = $script:SavedProfile
            $env:Data = $script:SavedData
        }
    }
    function Get-GlobalConfig([string]$Root, [string[]]$Arguments) {
        $env:GIT_CONFIG_GLOBAL = Join-Path $Root '.gitconfig'
        try { git config --global @Arguments } finally { $env:GIT_CONFIG_GLOBAL = $script:SavedGitConfig }
    }
}

Describe 'Git set-up scripts (#563)' -Tag 'Light', 'Git' {
    BeforeEach {
        $script:SavedGitConfig = $env:GIT_CONFIG_GLOBAL
        $script:SavedProfile = $env:USERPROFILE
        $script:SavedData = $env:Data
        $script:Root = Join-Path ([IO.Path]::GetTempPath()) "git-setup-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'home') -Force | Out-Null
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'Global Git settings sets push.default and core.autocrlf, and a second run changes nothing' {
        (Invoke-SetupScript -Name 'GitGlobalSettings' -Root $script:Root).ExitCode | Should -Be 0
        $first = Get-Content -Raw (Join-Path $script:Root '.gitconfig')
        (Invoke-SetupScript -Name 'GitGlobalSettings' -Root $script:Root).ExitCode | Should -Be 0
        Get-GlobalConfig $script:Root '--get', 'push.default' | Should -Be 'simple'
        Get-GlobalConfig $script:Root '--get', 'core.autocrlf' | Should -Be 'input'
        Get-Content -Raw (Join-Path $script:Root '.gitconfig') | Should -BeExactly $first
    }

    It 'Debug diff tools registers both difftools' {
        (Invoke-SetupScript -Name 'GitDebugDiffTools' -Root $script:Root).ExitCode | Should -Be 0
        (Invoke-SetupScript -Name 'GitDebugDiffTools' -Root $script:Root).ExitCode | Should -Be 0
        Get-GlobalConfig $script:Root '--get', 'difftool.debug-powershell.cmd' | Should -Match 'REMOTE='
        Get-GlobalConfig $script:Root '--get', 'difftool.debug-cmd.exe.cmd' | Should -Match 'REMOTE='
    }

    It 'Commit identity fills an unset identity' {
        (Invoke-SetupScript -Name 'GitCommitIdentity' -Root $script:Root).ExitCode | Should -Be 0
        Get-GlobalConfig $script:Root '--get', 'user.name' | Should -Be 'Mark Michaelis'
    }

    It 'Commit identity never replaces an identity already set' {
        Get-GlobalConfig $script:Root 'user.email', 'someone@example.test'
        (Invoke-SetupScript -Name 'GitCommitIdentity' -Root $script:Root).ExitCode | Should -Be 0
        Get-GlobalConfig $script:Root '--get', 'user.email' | Should -Be 'someone@example.test'
    }

    Context 'Share Git settings from Data' {
        It 'does nothing while $env:Data is not set' {
            $r = Invoke-SetupScript -Name 'GitShareDataSettings' -Root $script:Root -Data ''
            $r.ExitCode | Should -Be 0
            Get-GlobalConfig $script:Root '--get-all', 'include.path' | Should -BeNullOrEmpty
            $r.Output | Should -Match 'Data is not set'
        }

        It 'includes Data\Profile\.gitconfig once, however often it runs' {
            $data = Join-Path $script:Root 'Data'
            New-Item -ItemType Directory -Path (Join-Path $data 'Profile') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $data 'Profile\.gitconfig') -Value "[alias]`n    shared-alias = status"
            (Invoke-SetupScript -Name 'GitShareDataSettings' -Root $script:Root -Data $data).ExitCode | Should -Be 0
            (Invoke-SetupScript -Name 'GitShareDataSettings' -Root $script:Root -Data $data).ExitCode | Should -Be 0
            @(Get-GlobalConfig $script:Root '--get-all', 'include.path') | Should -Be @((Join-Path $data 'Profile\.gitconfig'))
            # The include works: the shared alias resolves through it.
            Get-GlobalConfig $script:Root '--includes', '--get', 'alias.shared-alias' | Should -Be 'status'
        }

        It 'refuses to include the global config itself (the old hard link), which would recurse' {
            $data = Join-Path $script:Root 'Data'
            New-Item -ItemType Directory -Path (Join-Path $data 'Profile') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Root '.gitconfig') -Value "[core]`n    autocrlf = input"
            New-Item -ItemType HardLink -Path (Join-Path $data 'Profile\.gitconfig') -Target (Join-Path $script:Root '.gitconfig') | Out-Null
            $r = Invoke-SetupScript -Name 'GitShareDataSettings' -Root $script:Root -Data $data
            $r.ExitCode | Should -Be 0
            $r.Output | Should -Match 'hard link'
            Get-GlobalConfig $script:Root '--get-all', 'include.path' | Should -BeNullOrEmpty
        }
    }

    Context 'Link ~\.ssh to Data' {
        It 'does nothing while $env:Data is not set' {
            $r = Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data ''
            $r.ExitCode | Should -Be 0
            Test-Path (Join-Path $script:Root 'home\.ssh') | Should -BeFalse
        }

        It 'links ~\.ssh to Data\Profile\.ssh, and a second run keeps the link' {
            $data = Join-Path $script:Root 'Data'
            New-Item -ItemType Directory -Path (Join-Path $data 'Profile\.ssh') -Force | Out-Null
            (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $data).ExitCode | Should -Be 0
            (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $data).ExitCode | Should -Be 0
            $link = Get-Item -LiteralPath (Join-Path $script:Root 'home\.ssh')
            $link.LinkType | Should -Be 'Junction'
            $link.Target | Should -Be ([IO.Path]::GetFullPath((Join-Path $data 'Profile\.ssh')))
        }

        Context 'when ~\.ssh already exists' {
            BeforeEach {
                $script:Data = Join-Path $script:Root 'Data'
                $script:Target = Join-Path $script:Data 'Profile\.ssh'
                $script:Link = Join-Path $script:Root 'home\.ssh'
                New-Item -ItemType Directory -Path $script:Target, $script:Link -Force | Out-Null
                Set-Content -LiteralPath (Join-Path $script:Target 'config') -Value 'shared'
                Set-Content -LiteralPath (Join-Path $script:Link 'config') -Value 'local'
                function Get-Backup { @(Get-ChildItem -LiteralPath (Join-Path $script:Root 'home') -Force -Filter '.ssh.before-data-*') }
            }

            It 'sets the folder aside, links, and a second run changes nothing' {
                $r = Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data
                $r.ExitCode | Should -Be 0
                $r.Output | Should -Match 'Copy over any key you still need'
                (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data).ExitCode | Should -Be 0
                Get-Content -LiteralPath (Join-Path $script:Link 'config') | Should -Be 'shared'
                Get-Backup | Should -HaveCount 1
                Get-Content -LiteralPath (Join-Path (Get-Backup)[0].FullName 'config') | Should -Be 'local'
            }

            It 'keeps an earlier backup from the same day' {
                $earlier = "$($script:Link).before-data-$(Get-Date -Format 'yyyy-MM-dd')"
                New-Item -ItemType Directory -Path $earlier | Out-Null
                (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data).ExitCode | Should -Be 0
                Get-ChildItem -LiteralPath $earlier | Should -BeNullOrEmpty
                Get-Content -LiteralPath (Join-Path "$earlier-2" 'config') | Should -Be 'local'
            }

            It 'replaces a link to another folder without touching that folder' {
                $other = Join-Path $script:Root 'other'
                Move-Item -LiteralPath $script:Link -Destination $other
                New-Item -ItemType Junction -Path $script:Link -Target $other | Out-Null
                $r = Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data
                $r.ExitCode | Should -Be 0
                $r.Output | Should -Match "the earlier link, to $([regex]::Escape($other)), is now"
                Get-Content -LiteralPath (Join-Path $script:Link 'config') | Should -Be 'shared'
                Get-Content -LiteralPath (Join-Path $other 'config') | Should -Be 'local'
            }

            It 'keeps a link that is already right when Data is written another way' {
                $data = "$($script:Root)/home/../Data"
                (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $data).ExitCode | Should -Be 0
                (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $data).ExitCode | Should -Be 0
                Get-Backup | Should -HaveCount 1
            }

            It 'keeps a symbolic link to the Data folder' {
                Remove-Item -LiteralPath $script:Link -Recurse
                try { New-Item -ItemType SymbolicLink -Path $script:Link -Target '..\Data\Profile\.ssh' -ErrorAction Stop | Out-Null }
                catch { Set-ItResult -Skipped -Because 'this account may not make symbolic links'; return }
                (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data).ExitCode | Should -Be 0
                (Get-Item -LiteralPath $script:Link -Force).LinkType | Should -Be 'SymbolicLink'
                Get-Backup | Should -BeNullOrEmpty
            }

            It 'puts the folder back when the Data folder is the same folder by another path' {
                Remove-Item -LiteralPath (Join-Path $script:Data 'Profile') -Recurse
                New-Item -ItemType Junction -Path (Join-Path $script:Data 'Profile') -Target (Join-Path $script:Root 'home') | Out-Null
                (Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data).ExitCode | Should -Not -Be 0
                Get-Content -LiteralPath (Join-Path $script:Link 'config') | Should -Be 'local'
                (Get-Item -LiteralPath $script:Link -Force).LinkType | Should -BeNullOrEmpty
                Get-Backup | Should -BeNullOrEmpty
            }

            Context 'and the link cannot be made' {
                BeforeEach {
                    # Runs the script with a New-Item that runs $Body.
                    function Invoke-FailingLink([string]$Body) {
                        $path = Join-Path $script:Dir 'GitLinkSshToData.ps1'
                        $env:USERPROFILE = Join-Path $script:Root 'home'
                        $env:Data = $script:Data
                        try {
                            $out = & $script:Pwsh -NoProfile -NonInteractive -Command "function New-Item { $Body }; & '$path'" *>&1 | Out-String
                            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
                        } finally {
                            $env:USERPROFILE = $script:SavedProfile
                            $env:Data = $script:SavedData
                        }
                    }
                }

                It 'puts the folder back when <Case>' -ForEach @(
                    @{ Case = 'making the link fails'; Body = "[IO.Directory]::CreateDirectory('{0}') | Out-Null; throw 'no link'" }
                    # As for a network path: no error, but the link does not open.
                    @{ Case = 'the new link does not open'; Body = "`$n = Get-Command New-Item -CommandType Cmdlet; & `$n -ItemType Directory '{0}.gone' | Out-Null; & `$n -ItemType Junction -Path '{0}' -Target '{0}.gone' | Out-Null; [IO.Directory]::Delete('{0}.gone')" }
                ) {
                    (Invoke-FailingLink ($Body -replace '\{0\}', $script:Link)).ExitCode | Should -Not -Be 0
                    (Get-Item -LiteralPath $script:Link -Force).LinkType | Should -BeNullOrEmpty
                    Get-Content -LiteralPath (Join-Path $script:Link 'config') | Should -Be 'local'
                    Get-Backup | Should -BeNullOrEmpty
                }

                It 'says where the files are when it cannot put the folder back' {
                    $r = Invoke-FailingLink "[IO.Directory]::CreateDirectory('$($script:Link)') | Out-Null; [IO.File]::WriteAllText('$(Join-Path $script:Link 'known_hosts')', 'new'); throw 'no link'"
                    $r.ExitCode | Should -Not -Be 0
                    ($r.Output -replace '\e\[[\d;]*m|[\s|]') | Should -Match 'YourSSHfilesaresafein'
                    Get-Content -LiteralPath (Join-Path (Get-Backup)[0].FullName 'config') | Should -Be 'local'
                }
            }

            It 'leaves the folder alone while the Data folder <Case>' -ForEach @(
                @{ Case = 'holds no files'; Setup = { Remove-Item -LiteralPath (Join-Path $script:Target 'config') } }
                @{ Case = 'does not exist'; Setup = { Remove-Item -LiteralPath $script:Target -Recurse } }
                @{ Case = 'is a link to it'; Setup = {
                        Remove-Item -LiteralPath $script:Target -Recurse
                        New-Item -ItemType Junction -Path $script:Target -Target $script:Link | Out-Null
                    } }
            ) {
                & $Setup
                $r = Invoke-SetupScript -Name 'GitLinkSshToData' -Root $script:Root -Data $script:Data
                $r.ExitCode | Should -Be 0
                $r.Output | Should -Match 'WARNING'
                (Get-Item -LiteralPath $script:Link -Force).LinkType | Should -BeNullOrEmpty
                Get-Content -LiteralPath (Join-Path $script:Link 'config') | Should -Be 'local'
                Get-Backup | Should -BeNullOrEmpty
            }
        }
    }
}
