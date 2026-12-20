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
if (`$args -contains 'listremotes') { Get-Content -LiteralPath '$Root\remotes.txt' }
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
        $script:Work = $script:remotes | Where-Object Name -eq 'onedrive-michaelis-work'
        $script:Google = $script:remotes | Where-Object Name -eq 'gdrive-enable'
    }

    It 'accepts a OneDrive signed in as the expected address' {
        Mock Get-SignedInAddress { 'mark@intellitect.com' }
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'b' } }
        $r = Test-SignedInAccount -Remote $script:Personal -AllConfig $all
        $r.Problem | Should -BeExactly ''
        $r.Verified | Should -BeTrue
    }

    It 'rejects a work OneDrive signed in to another tenant' {
        Mock Get-SignedInAddress { @('someone@contoso.example', 'someone@contoso.example') }
        $all = @{ 'onedrive-michaelis-work' = @{ type = 'onedrive'; drive_type = 'business'; drive_id = 'w' } }
        (Test-SignedInAccount -Remote $script:Work -AllConfig $all).Problem | Should -Match 'signed in as someone@contoso.example'
    }

    It 'rejects a business drive where a personal one is expected' {
        Mock Get-SignedInAddress { 'mark@intellitect.com' }
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'business'; drive_id = 'b' } }
        (Test-SignedInAccount -Remote $script:Personal -AllConfig $all).Problem | Should -Match 'business OneDrive, not personal'
    }

    It 'without a readable address, flags a drive another of these remotes has' {
        Mock Get-SignedInAddress { $null }
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' }
                  'onedrive-michaelis'   = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'a' } }
        (Test-SignedInAccount -Remote $script:Personal -AllConfig $all).Problem | Should -Match "same OneDrive as remote 'onedrive-michaelis'.*Check 'onedrive-michaelis' too"
    }

    It 'without a readable address, keeps a remote unverified when nothing contradicts it' {
        Mock Get-SignedInAddress { $null }
        $all = @{ 'onedrive-intellitect' = @{ type = 'onedrive'; drive_type = 'personal' }
                  'onedrive-michaelis'   = @{ type = 'onedrive'; drive_type = 'personal' }
                  'my-old-onedrive'      = @{ type = 'onedrive'; drive_type = 'personal'; drive_id = 'x' } }
        $r = Test-SignedInAccount -Remote $script:Personal -AllConfig $all
        $r.Problem | Should -BeExactly ''
        $r.Verified | Should -BeFalse
    }

    It 'reports a remote rclone did not save' {
        (Test-SignedInAccount -Remote $script:Personal -AllConfig $null).Problem | Should -Match 'did not save'
        (Test-SignedInAccount -Remote $script:Personal -AllConfig @{}).Problem | Should -Match 'did not save'
    }

    It 'accepts a Google Drive signed in as the expected address, in any case' {
        Mock Get-SignedInAddress { 'Mark@Enable.org' }
        $all = @{ 'gdrive-enable' = @{ type = 'drive'; token = '{"access_token":"t"}' } }
        (Test-SignedInAccount -Remote $script:Google -AllConfig $all).Problem | Should -BeExactly ''
    }

    It 'accepts a Google Drive signed in as one of its aliases' {
        Mock Get-SignedInAddress { 'mark@enabl.org' }
        $all = @{ 'gdrive-enable' = @{ type = 'drive'; token = '{"access_token":"t"}' } }
        (Test-SignedInAccount -Remote $script:Google -AllConfig $all).Problem | Should -BeExactly ''
    }

    It 'rejects a Google Drive signed in as another address' {
        Mock Get-SignedInAddress { 'mark@michaelis.net' }
        $all = @{ 'gdrive-enable' = @{ type = 'drive'; token = '{"access_token":"t"}' } }
        (Test-SignedInAccount -Remote $script:Google -AllConfig $all).Problem | Should -Match 'signed in as mark@michaelis.net'
    }
}

Describe 'Get-SignedInAddress' -Tag 'Light' {
    It 'reads the Microsoft address from Graph /me with the saved token' {
        Mock Invoke-RestMethod { [pscustomobject]@{ mail = $null; userPrincipalName = 'mark@intellitect.com' } }
        $remote = $script:remotes | Where-Object Name -eq 'onedrive-intellitect'
        Get-SignedInAddress -Remote $remote -Config @{ token = '{"access_token":"t"}' } | Should -Be 'mark@intellitect.com'
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Uri -like 'https://graph.microsoft.com/v1.0/me*' -and $Headers.Authorization -eq 'Bearer t' }
    }

    It 'reads the Google address from the Drive about call' {
        Mock Invoke-RestMethod { [pscustomobject]@{ user = [pscustomobject]@{ emailAddress = 'mark@enable.org' } } }
        $remote = $script:remotes | Where-Object Name -eq 'gdrive-enable'
        Get-SignedInAddress -Remote $remote -Config @{ token = '{"access_token":"t"}' } | Should -Be 'mark@enable.org'
    }

    It 'returns nothing when the call fails' {
        Mock Invoke-RestMethod { throw '403' }
        $remote = $script:remotes | Where-Object Name -eq 'onedrive-intellitect'
        Get-SignedInAddress -Remote $remote -Config @{ token = '{"access_token":"t"}' } | Should -BeNullOrEmpty
    }
}

Describe 'Test-CanPrompt' -Tag 'Light' {
    BeforeAll {
        $script:Yes = @{ UserInteractive = $true; InputRedirected = $false; OutputRedirected = $false; HostName = 'ConsoleHost'; CI = ''; SshConnection = ''; CommandLine = @('pwsh') }
    }
    It 'prompts in a plain console' {
        Test-CanPrompt @script:Yes | Should -BeTrue
    }
    It 'does not prompt when <Why>' -ForEach @(
        @{ Why = 'not user-interactive'; Key = 'UserInteractive'; Value = $false }
        @{ Why = 'input is redirected'; Key = 'InputRedirected'; Value = $true }
        @{ Why = 'output is captured (Install-Package)'; Key = 'OutputRedirected'; Value = $true }
        @{ Why = 'the host is not a console'; Key = 'HostName'; Value = 'ServerRemoteHost' }
        @{ Why = 'CI is set'; Key = 'CI'; Value = 'true' }
        @{ Why = 'the session is over SSH'; Key = 'SshConnection'; Value = '10.0.0.2 5000 10.0.0.1 22' }
        @{ Why = 'pwsh runs -NonInteractive'; Key = 'CommandLine'; Value = @('pwsh', '-NonInteractive') }
        @{ Why = 'pwsh runs -noni'; Key = 'CommandLine'; Value = @('pwsh', '-noni') }
    ) {
        $facts = $script:Yes.Clone(); $facts[$Key] = $Value
        Test-CanPrompt @facts | Should -BeFalse
    }
    It 'still prompts when CI is <CI>' -ForEach @(@{ CI = 'false' }, @{ CI = '0' }) {
        $facts = $script:Yes.Clone(); $facts.CI = $CI
        Test-CanPrompt @facts | Should -BeTrue
    }
}

Describe 'Invoke-Rclone' -Tag 'Light' {
    It 'never lets rclone ask for a config password' {
        function rclone { $script:RcloneArgs = $args }
        Invoke-Rclone listremotes
        $script:RcloneArgs | Should -Be @('--ask-password=false', 'listremotes')
    }
}

Describe 'Invoke-RemoteSignIn' -Tag 'Light' {
    BeforeAll {
        $script:One = @($script:remotes | Where-Object Name -eq 'gdrive-enable')
        $script:Drive = $script:remotes | Where-Object Name -eq 'onedrive-intellitect'
        $script:GoodDump = '{"gdrive-enable":{"type":"drive","token":"{\"access_token\":\"t\"}"},"onedrive-intellitect":{"type":"onedrive","drive_type":"personal","drive_id":"d","token":"{\"access_token\":\"t\"}"}}'
    }
    BeforeEach {
        $script:Calls = [System.Collections.Generic.List[string]]::new()
        $script:CreateExit = 0
        $script:DeleteExit = 0
        Mock Read-Host { '' }
        Mock Invoke-Rclone {
            $script:Calls.Add($args -join ' ')
            switch ($args[1]) {
                'create' { $global:LASTEXITCODE = $script:CreateExit; '[gdrive-enable]'; 'token = {"refresh_token":"SECRET"}' }
                'dump'   { $global:LASTEXITCODE = 0; $script:GoodDump }
                'delete' { $global:LASTEXITCODE = $script:DeleteExit }
                default  { $global:LASTEXITCODE = 0; 'Total: 15 GiB' }
            }
        }
    }

    It 'signs in with the account named on the page, keeps tokens off the screen, and reports nothing failed' {
        Mock Get-SignedInAddress { 'mark@enable.org' }
        $all = @(Invoke-RemoteSignIn -Missing $script:One 6>&1)
        $out = $all | Out-String
        ($all | Where-Object { $_.PSObject.Properties['Failed'] }).Failed | Should -BeNullOrEmpty
        $script:Calls | Should -Contain ('config create gdrive-enable drive scope=drive auth_url=https://accounts.google.com/o/oauth2/auth?login_hint=mark%40enable.org')
        $script:Calls | Should -Contain 'about gdrive-enable:'
        $out | Should -Not -Match 'SECRET'
    }

    It 'asks OneDrive for User.Read so the address can be checked' {
        Mock Get-SignedInAddress { 'mark@intellitect.com' }
        $null = Invoke-RemoteSignIn -Missing @($script:Drive) 6>&1
        ($script:Calls | Where-Object { $_ -like 'config create onedrive-intellitect onedrive *' }) | Should -Match 'prompt=select_account&login_hint=mark%40intellitect.com.*access_scopes=.*User\.Read'
    }

    It 'skips a remote when the owner types s' {
        Mock Read-Host { 's' }
        $r = Invoke-RemoteSignIn -Missing $script:One 6>$null
        @($script:Calls | Where-Object { $_ -like 'config create*' }).Count | Should -Be 0
        $r.Failed | Should -Be @('gdrive-enable')
    }

    It 'removes a remote whose sign-in failed' {
        $script:CreateExit = 1
        $r = Invoke-RemoteSignIn -Missing $script:One 6>$null 3>$null
        $script:Calls | Should -Contain 'config delete gdrive-enable'
        $r.Failed | Should -Be @('gdrive-enable')
    }

    It 'removes a remote signed in to the wrong account, and warns when removing fails' {
        Mock Get-SignedInAddress { 'someone@else.example' }
        $script:DeleteExit = 1
        $warnings = Invoke-RemoteSignIn -Missing $script:One 6>$null 3>&1 | Where-Object { $_ -is [System.Management.Automation.WarningRecord] } | ForEach-Object Message | Out-String
        $script:Calls | Should -Contain 'config delete gdrive-enable'
        $warnings | Should -Match 'failed the account check'
        $warnings | Should -Match 'may be half made'
    }

    It 'keeps a remote it could not check, and lists it as unverified' {
        Mock Get-SignedInAddress { $null }
        $r = Invoke-RemoteSignIn -Missing $script:One 6>$null
        $script:Calls | Should -Not -Contain 'config delete gdrive-enable'
        $r.Unverified | Should -Be @('gdrive-enable')
        $r.Failed | Should -BeNullOrEmpty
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
