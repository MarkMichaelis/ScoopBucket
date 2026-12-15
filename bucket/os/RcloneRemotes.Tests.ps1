#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for bucket/os/RcloneRemotes.ps1 (#665): signs rclone in to the
    owner's OneDrive and Google Drive accounts.

.DESCRIPTION
    Light tests never sign in or touch the real rclone config. The account
    check is tested by dot-sourcing (the script runs its main function only
    when not dot-sourced). The whole script runs in a child pwsh with a fake
    rclone first on PATH and USERPROFILE pointed at a temp folder.
#>

BeforeAll {
    $script:Script = Join-Path $PSScriptRoot 'RcloneRemotes.ps1'
    . $script:Script
    $script:Pwsh = (Get-Process -Id $PID).Path

    function New-FakeRclone([string]$Root, [string[]]$Remotes) {
        # rclone.cmd -> fake.ps1: answers listremotes from remotes.txt and
        # logs every call, so a test can see that no sign-in started.
        $bin = Join-Path $Root 'bin'
        New-Item -ItemType Directory -Path $bin -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $Root 'remotes.txt') -Value ($Remotes | ForEach-Object { "${_}:" })
        $fake = @"
Add-Content -LiteralPath '$Root\calls.txt' -Value (`$args -join ' ')
if (`$args[0] -eq 'listremotes') { Get-Content -LiteralPath '$Root\remotes.txt' }
exit 0
"@
        Set-Content -LiteralPath (Join-Path $bin 'fake.ps1') -Value $fake
        Set-Content -LiteralPath (Join-Path $bin 'rclone.cmd') -Value "@`"$script:Pwsh`" -NoProfile -File `"%~dp0fake.ps1`" %*"
        $bin
    }

    function Invoke-RemotesScript([string]$Root, [string]$Bin, [string]$Data = $Root, [switch]$AllowPrompt) {
        $saved = @{ Path = $env:Path; UserProfile = $env:USERPROFILE; Data = $env:Data; Claude = $env:CLAUDE_CONFIG_DIR }
        $env:Path = "$Bin;$env:Path"
        $env:USERPROFILE = Join-Path $Root 'home'
        $env:Data = $Data
        $env:CLAUDE_CONFIG_DIR = $null
        $flags = @(if (-not $AllowPrompt) { '-NonInteractive' })
        # CI alone makes the script non-interactive; clear it so the
        # captured-output check is what the -AllowPrompt case tests.
        $saved.CI = $env:CI
        if ($AllowPrompt) { $env:CI = $null }
        try {
            $out = & $script:Pwsh -NoProfile @flags -File $script:Script *>&1 | Out-String
            [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $out }
        } finally {
            $env:Path = $saved.Path
            $env:USERPROFILE = $saved.UserProfile
            $env:Data = $saved.Data
            $env:CLAUDE_CONFIG_DIR = $saved.Claude
            $env:CI = $saved.CI
        }
    }
}

Describe 'RcloneRemotes remote list' -Tag 'Light' {
    It 'declares the five owner accounts' {
        $script:remotes.Name | Should -Be @('onedrive-michaelis', 'onedrive-michaelis-work', 'onedrive-intellitect', 'gdrive-michaelis', 'gdrive-enable')
        ($script:remotes | Where-Object Name -eq 'onedrive-michaelis-work').Kind | Should -Be 'business'
    }
}

Describe 'Test-SignedInAccount' -Tag 'Light' {
    BeforeAll {
        $script:Personal = $script:remotes | Where-Object Name -eq 'onedrive-intellitect'
        $script:Google = $script:remotes | Where-Object Name -eq 'gdrive-enable'
    }

    It 'accepts a OneDrive of the expected type that no other remote uses' {
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'b' }
                  'onedrive-michaelis'   = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' } }
        Test-SignedInAccount -Remote $script:Personal -AllConfig $all | Should -BeExactly ''
    }

    It 'rejects a business drive where a personal one is expected' {
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'business'; drive_id = 'b' } }
        Test-SignedInAccount -Remote $script:Personal -AllConfig $all | Should -Match 'business OneDrive, not personal'
    }

    It 'rejects a drive another remote already uses (the browser reused that account)' {
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' }
                  'onedrive-michaelis'   = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' } }
        Test-SignedInAccount -Remote $script:Personal -AllConfig $all | Should -Match "same drive as remote 'onedrive-michaelis'"
    }

    It 'ignores a remote outside this list that has the same drive' {
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' }
                  'my-old-onedrive'      = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' } }
        Test-SignedInAccount -Remote $script:Personal -AllConfig $all | Should -BeExactly ''
    }

    It 'does not count two remotes without a drive id as the same drive' {
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal' }
                  'onedrive-michaelis'   = @{ type = 'onedrive'; drive_type = 'personal' } }
        Test-SignedInAccount -Remote $script:Personal -AllConfig $all | Should -BeExactly ''
    }

    It 'reports a remote rclone did not save' {
        Test-SignedInAccount -Remote $script:Personal -AllConfig $null | Should -Match 'did not save'
        Test-SignedInAccount -Remote $script:Personal -AllConfig @{} | Should -Match 'did not save'
    }

    It 'accepts a Google Drive signed in as the expected address, in any case' {
        Mock Invoke-RestMethod { [pscustomobject]@{ user = [pscustomobject]@{ emailAddress = 'Mark@Enable.org' } } }
        $all = @{ 'gdrive-enable' = @{ type = 'drive'; token = '{"access_token":"t"}' } }
        Test-SignedInAccount -Remote $script:Google -AllConfig $all | Should -BeExactly ''
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Headers.Authorization -eq 'Bearer t' }
    }

    It 'rejects a Google Drive signed in as another address' {
        Mock Invoke-RestMethod { [pscustomobject]@{ user = [pscustomobject]@{ emailAddress = 'mark@michaelis.net' } } }
        $all = @{ 'gdrive-enable' = @{ type = 'drive'; token = '{"access_token":"t"}' } }
        Test-SignedInAccount -Remote $script:Google -AllConfig $all | Should -Match 'signed in as mark@michaelis.net'
    }
}

Describe 'RcloneRemotes script run' -Tag 'Light' {
    BeforeEach {
        $script:Root = Join-Path ([IO.Path]::GetTempPath()) "rclone-remotes-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
        New-Item -ItemType Directory -Path (Join-Path $script:Root 'home') -Force | Out-Null
    }
    AfterEach {
        Remove-Item -LiteralPath $script:Root -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'starts no sign-in in a non-interactive run and names what is not signed in' -Skip:(-not $IsWindows) {
        $bin = New-FakeRclone -Root $script:Root -Remotes @('onedrive-michaelis')
        $r = Invoke-RemotesScript -Root $script:Root -Bin $bin
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'cannot show a prompt'
        $r.Output | Should -Match ([regex]::Escape('scoop prefix RcloneRemotes'))
        $r.Output | Should -Match 'onedrive-michaelis-work, onedrive-intellitect, gdrive-michaelis, gdrive-enable'
        Get-Content (Join-Path $script:Root 'calls.txt') | Should -Not -Match 'config create'
    }

    It 'starts no sign-in when its output is captured, as Install-Package does, even without -NonInteractive' -Skip:(-not $IsWindows) {
        $bin = New-FakeRclone -Root $script:Root -Remotes @()
        $r = Invoke-RemotesScript -Root $script:Root -Bin $bin -AllowPrompt
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'cannot show a prompt'
        Get-Content (Join-Path $script:Root 'calls.txt') | Should -Not -Match 'config create'
    }

    It 'does nothing on a PC without $env:Data (not the owner''s)' -Skip:(-not $IsWindows) {
        $bin = New-FakeRclone -Root $script:Root -Remotes @()
        $r = Invoke-RemotesScript -Root $script:Root -Bin $bin -Data ''
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'Data is not set'
        Join-Path $script:Root 'calls.txt' | Should -Not -Exist
        Join-Path $script:Root 'home\.claude' | Should -Not -Exist
    }

    It 'changes nothing when every remote exists' -Skip:(-not $IsWindows) {
        $bin = New-FakeRclone -Root $script:Root -Remotes $script:remotes.Name
        $r = Invoke-RemotesScript -Root $script:Root -Bin $bin
        $r.ExitCode | Should -Be 0
        $r.Output | Should -Match 'every remote is already signed in'
        Get-Content (Join-Path $script:Root 'calls.txt') | Should -Not -Match 'config'
    }

    It 'tells Claude Code agents about every remote, and a second run leaves the note as it is' -Skip:(-not $IsWindows) {
        $bin = New-FakeRclone -Root $script:Root -Remotes $script:remotes.Name
        (Invoke-RemotesScript -Root $script:Root -Bin $bin).ExitCode | Should -Be 0
        $note = Join-Path $script:Root 'home\.claude\rules\rclone-remotes.md'
        $text = Get-Content -Raw -LiteralPath $note
        foreach ($name in $script:remotes.Name) { $text | Should -Match ([regex]::Escape("$name`:")) }
        $text | Should -Match 'rclone about <remote>:'
        $written = (Get-Item -LiteralPath $note).LastWriteTimeUtc

        Start-Sleep -Milliseconds 50
        $second = Invoke-RemotesScript -Root $script:Root -Bin $bin
        $second.ExitCode | Should -Be 0
        $second.Output | Should -Not -Match 'told Claude Code agents'
        (Get-Item -LiteralPath $note).LastWriteTimeUtc | Should -Be $written
    }
}
