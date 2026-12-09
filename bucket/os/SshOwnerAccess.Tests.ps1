#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for bucket/os/SshOwnerAccess.ps1 (#615): the opt-in package that
    makes each of the owner's PCs reachable over SSH from the others, as a
    local administrator account, with the Dropbox-shared key and config.

.DESCRIPTION
    Light tests never touch the machine's SSH setup: elevation, the local
    account list, the SSH probe and the remote git calls are mocked, and
    files live under $TestDrive. The one real-ACL test sets the access list
    of a file this test creates.

    The real run is covered by ManifestInstall.Tests.ps1 (hint in
    ManifestTestHints.ps1, tagged Manual): it trusts a key for an
    administrator account, so it runs only by hand on one of the owner's PCs.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'SshOwnerAccess.ps1')

    $script:KeyBody = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK7shared0000000000000000000000000000000000'
    $script:OtherKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOtherkey000000000000000000000000000000000'
    $script:SudoKey = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAISudokey0000000000000000000000000000000000'

    function New-Admin {
        param([string]$Name, [bool]$Disabled = $false, [string]$Rid = '1001')
        [pscustomobject]@{ Name = $Name; Disabled = $Disabled; SID = "S-1-5-21-1-2-3-$Rid" }
    }

    function New-SharedSsh {
        # A Data folder with the shared keys and config, as Dropbox syncs it.
        param([string]$Config = '', [switch]$NoSudoKey)
        $env:Data = Join-Path $TestDrive 'Data'
        $ssh = Join-Path $env:Data 'Profile\.ssh'
        New-Item -ItemType Directory -Path $ssh -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $ssh 'id_ed25519') -Value 'PRIVATE' -NoNewline
        Set-Content -LiteralPath (Join-Path $ssh 'id_ed25519.pub') -Value "$script:KeyBody owner@laptop" -NoNewline
        Remove-Item -LiteralPath (Join-Path $ssh 'id_ed25519_sudo'), (Join-Path $ssh 'id_ed25519_sudo.pub') -ErrorAction SilentlyContinue
        if (-not $NoSudoKey) {
            Set-Content -LiteralPath (Join-Path $ssh 'id_ed25519_sudo') -Value 'PRIVATE' -NoNewline
            Set-Content -LiteralPath (Join-Path $ssh 'id_ed25519_sudo.pub') -Value "$script:SudoKey MarkMichaelis-Dropbox-sudo" -NoNewline
        }
        Remove-Item -LiteralPath (Join-Path $ssh 'config') -ErrorAction SilentlyContinue
        if ($Config) { [IO.File]::WriteAllText((Join-Path $ssh 'config'), $Config) }
        return $ssh
    }
}

Describe 'Get-SshKeyBody' -Tag 'Light' {
    It 'returns the key type and key, without the comment' {
        Get-SshKeyBody "$script:KeyBody MarkMichaelis-Dropbox-shared" | Should -Be $script:KeyBody
    }

    It 'skips options in front of the key' {
        Get-SshKeyBody "from=`"100.64.0.0/10`",no-pty $script:KeyBody c" | Should -Be $script:KeyBody
    }

    It 'returns nothing for a comment or a blank line' {
        Get-SshKeyBody '# a comment' | Should -BeNullOrEmpty
        Get-SshKeyBody '   ' | Should -BeNullOrEmpty
    }
}

Describe 'Find-SshConfigHost' -Tag 'Light' {
    BeforeAll {
        $script:config = @(
            'Host diskstation'
            '  HostName diskstation'
            ''
            '# DAKAR: only the local account Mark can sign in over SSH'
            'Host dakar DAKAR'
            '  HostName dakar'
            '  User mark'
            '  IdentityFile ~/.ssh/id_ed25519'
            'Host *'
            '  User nobody'
        )
    }

    It 'finds the entry naming this PC, whatever the case, and its user' {
        $found = Find-SshConfigHost -Line $script:config -Name 'DAKAR'
        $found.Found | Should -BeTrue
        $found.User | Should -Be 'mark'
    }

    It 'does not count a wildcard entry as naming this PC' {
        (Find-SshConfigHost -Line $script:config -Name 'GLOBETROTTER').Found | Should -BeFalse
    }

    It 'finds nothing in an empty config' {
        (Find-SshConfigHost -Line @() -Name 'DAKAR').Found | Should -BeFalse
    }
}

Describe 'New-SshConfigHostEntry' -Tag 'Light' {
    It 'writes the entry the way the hand-made DAKAR one reads' {
        New-SshConfigHostEntry -Computer 'DAKAR' -Account 'Mark' | Should -Be @(
            'Host dakar DAKAR'
            '  HostName dakar'
            '  User mark'
            '  IdentityFile ~/.ssh/id_ed25519'
        )
    }
}

Describe 'Add-SshConfigHostEntry' -Tag 'Light' {
    It 'appends the entry after a blank line, keeping the file''s CRLF line ends' {
        $path = Join-Path $TestDrive 'config-crlf'
        [IO.File]::WriteAllText($path, "Host a`r`n  HostName a`r`n")
        Add-SshConfigHostEntry -Path $path -Entry @('Host b B', '  HostName b')
        [IO.File]::ReadAllText($path) | Should -Be "Host a`r`n  HostName a`r`n`r`nHost b B`r`n  HostName b`r`n"
    }

    It 'adds a line end first when the file does not end with one' {
        $path = Join-Path $TestDrive 'config-lf'
        [IO.File]::WriteAllText($path, "Host a`n  HostName a")
        Add-SshConfigHostEntry -Path $path -Entry @('Host b B')
        [IO.File]::ReadAllText($path) | Should -Be "Host a`n  HostName a`n`nHost b B`n"
    }

    It 'creates the config when there is none, without a byte-order mark' {
        $path = Join-Path $TestDrive 'config-new'
        Add-SshConfigHostEntry -Path $path -Entry @('Host b B')
        [IO.File]::ReadAllBytes($path)[0] | Should -Be ([byte][char]'H')
    }
}

Describe 'Resolve-SshAccount' -Tag 'Light' {
    BeforeAll {
        $script:admins = @(
            New-Admin 'Administrator' -Disabled $true -Rid '500'
            New-Admin 'Mark' -Rid '1001'
            New-Admin 'markadmin' -Rid '1011'
        )
    }

    It 'signs in as the user the shared config already names for this PC' {
        Resolve-SshAccount -ConfigUser 'mark' -Administrator $script:admins | Should -Be 'Mark'
    }

    It 'accepts a configured user written as PC\user' {
        $saved = $env:COMPUTERNAME
        $env:COMPUTERNAME = 'DAKAR'
        try { Resolve-SshAccount -ConfigUser 'dakar\mark' -Administrator $script:admins | Should -Be 'Mark' }
        finally { $env:COMPUTERNAME = $saved }
    }

    It 'refuses a configured user that is not an enabled local administrator here' {
        { Resolve-SshAccount -ConfigUser 'nobody' -Administrator $script:admins } |
            Should -Throw -ExpectedMessage "*'nobody'*not an enabled local administrator*"
    }

    It 'uses the only enabled local administrator when the config names none' {
        $one = @(New-Admin 'Administrator' -Disabled $true -Rid '500'; New-Admin 'Owner' -Rid '1002')
        Resolve-SshAccount -ConfigUser '' -Administrator $one | Should -Be 'Owner'
    }

    It 'never picks the built-in Administrator, even when it is enabled' {
        $one = @(New-Admin 'Administrator' -Rid '500'; New-Admin 'Owner' -Rid '1002')
        Resolve-SshAccount -ConfigUser '' -Administrator $one | Should -Be 'Owner'
    }

    It 'stops, naming the candidates, when several could be the one' {
        { Resolve-SshAccount -ConfigUser '' -Administrator $script:admins } |
            Should -Throw -ExpectedMessage '*Mark*markadmin*'
    }

    It 'stops, saying to add one, when there is no local administrator to sign in as' {
        { Resolve-SshAccount -ConfigUser '' -Administrator @(New-Admin 'Administrator' -Disabled $true -Rid '500') } |
            Should -Throw -ExpectedMessage '*no local administrator*work (Entra)*'
    }
}

Describe 'Test-AuthorizedKeysAcl / Set-AuthorizedKeysAcl' -Tag 'Light' {
    It 'accepts SYSTEM and Administrators only, not inherited' {
        $sec = [System.Security.AccessControl.FileSecurity]::new()
        $sec.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)')
        Test-AuthorizedKeysAcl -Acl $sec | Should -BeTrue
    }

    It 'rejects an access list that also lets users in' {
        $sec = [System.Security.AccessControl.FileSecurity]::new()
        $sec.SetSecurityDescriptorSddlForm('D:P(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;BU)')
        Test-AuthorizedKeysAcl -Acl $sec | Should -BeFalse
    }

    It 'rejects an inherited access list' {
        $sec = [System.Security.AccessControl.FileSecurity]::new()
        $sec.SetSecurityDescriptorSddlForm('D:(A;;FA;;;SY)(A;;FA;;;BA)')
        Test-AuthorizedKeysAcl -Acl $sec | Should -BeFalse
    }

    It 'sets a real file to SYSTEM and Administrators only' {
        $path = Join-Path $TestDrive 'administrators_authorized_keys'
        Set-Content -LiteralPath $path -Value 'x'
        Set-AuthorizedKeysAcl -Path $path
        Test-AuthorizedKeysAcl -Acl (Get-Acl -LiteralPath $path) | Should -BeTrue
    }
}

Describe 'Get-SafeDirectoryToAdd' -Tag 'Light' {
    It 'adds only the git folders the account does not trust yet' {
        Get-SafeDirectoryToAdd -Have @('C:/Users/Mark/scoop/buckets/MarkMichaelis', 'D:/Git/*') -Want @('D:/Git/*', 'C:/Git/*') |
            Should -Be @('C:/Git/*')
    }

    It 'adds nothing a second time' {
        Get-SafeDirectoryToAdd -Have @('D:/Git/*', 'C:/Git/*') -Want @('D:/Git/*', 'C:/Git/*') | Should -BeNullOrEmpty
    }
}

Describe 'Get-WantedSafeDirectory' -Tag 'Light' {
    It 'trusts each git folder that exists, in git''s forward-slash form' {
        $d = Join-Path $TestDrive 'D-Git'
        New-Item -ItemType Directory -Path $d -Force | Out-Null
        Get-WantedSafeDirectory -Folder @($d, (Join-Path $TestDrive 'missing')) |
            Should -Be @("$($d -replace '\\', '/')/*")
    }
}

Describe 'Update-AuthorizedKeyLine' -Tag 'Light' {
    BeforeAll {
        $script:want = "command=`"C:\ProgramData\ssh\bin\SshNormalSession.exe`" $script:KeyBody MarkMichaelis-Dropbox-shared"
    }

    It 'turns the #615 line for the shared key into the forced-command line, in place' {
        Update-AuthorizedKeyLine -Line @("$script:OtherKey globetrotter", "$script:KeyBody MarkMichaelis-Dropbox-shared", '# end') -Want $script:want |
            Should -Be @("$script:OtherKey globetrotter", $script:want, '# end')
    }

    It 'keeps one line for the key when it was trusted twice' {
        Update-AuthorizedKeyLine -Line @("$script:KeyBody hand-added", "$script:KeyBody MarkMichaelis-Dropbox-shared") -Want $script:want |
            Should -Be @($script:want)
    }

    It 'appends the line when the key is not trusted yet' {
        Update-AuthorizedKeyLine -Line @("$script:OtherKey globetrotter") -Want "$script:SudoKey MarkMichaelis-Dropbox-sudo" |
            Should -Be @("$script:OtherKey globetrotter", "$script:SudoKey MarkMichaelis-Dropbox-sudo")
    }

    It 'changes nothing when the line is already exactly as wanted' {
        $lines = @("$script:OtherKey globetrotter", $script:want)
        Update-AuthorizedKeyLine -Line $lines -Want $script:want | Should -Be $lines
    }
}

Describe 'Get-NormalKeyLine / Get-SudoKeyLine' -Tag 'Light' {
    BeforeEach {
        Mock Get-SshDefaultShell { 'C:\Windows\System32\cmd.exe' }
    }

    It 'forces every shared-key session through the launcher in the admin-only bin folder' {
        Mock Get-SshBinPath { 'C:\ProgramData\ssh\bin' }
        Get-NormalKeyLine $script:KeyBody |
            Should -Be "command=`"C:\ProgramData\ssh\bin\SshNormalSession.exe`" $script:KeyBody MarkMichaelis-Dropbox-shared"
    }

    It 'hands the launcher''s exit code on itself when sshd''s shell is <Shell>' -ForEach @(
        @{ Shell = 'C:\Program Files\PowerShell\7\pwsh.exe' }
        @{ Shell = 'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe' }
    ) {
        Mock Get-SshBinPath { 'C:\ProgramData\ssh\bin' }
        $script:wantShell = $Shell
        Mock Get-SshDefaultShell { $script:wantShell }
        Get-NormalKeyLine $script:KeyBody |
            Should -Be "command=`"& 'C:\ProgramData\ssh\bin\SshNormalSession.exe'; exit `$(if (`$null -eq `$LASTEXITCODE) { 255 } else { `$LASTEXITCODE })`" $script:KeyBody MarkMichaelis-Dropbox-shared"
    }

    It 'leaves the key itself readable behind a PowerShell forced command' {
        Mock Get-SshBinPath { 'C:\ProgramData\ssh\bin' }
        Mock Get-SshDefaultShell { 'C:\Program Files\PowerShell\7\pwsh.exe' }
        Get-SshKeyBody (Get-NormalKeyLine $script:KeyBody) | Should -Be $script:KeyBody
    }

    It 'gives the sudo key no forced command, so its sessions are elevated' {
        Get-SudoKeyLine $script:SudoKey | Should -Be "$script:SudoKey MarkMichaelis-Dropbox-sudo"
    }

    It 'leaves the key itself readable behind the forced command' {
        Mock Get-SshBinPath { 'C:\ProgramData\ssh\bin' }
        Get-SshKeyBody (Get-NormalKeyLine $script:KeyBody) | Should -Be $script:KeyBody
    }
}

Describe 'Update-TextBlock / Get-SudoProfileBlock' -Tag 'Light' {
    BeforeAll {
        $script:block = @('# >>> b >>>', 'x', '# <<< b <<<')
        $script:tb = @{ Begin = '# >>> b >>>'; End = '# <<< b <<<' }
    }

    It 'appends the block after a blank line, in the text''s own line ends' {
        Update-TextBlock -Text "a`r`n" -Block $script:block @script:tb | Should -Be "a`r`n`r`n# >>> b >>>`r`nx`r`n# <<< b <<<`r`n"
    }

    It 'replaces the block in place and leaves the rest' {
        Update-TextBlock -Text "a`n# >>> b >>>`nold`n# <<< b <<<`nz`n" -Block $script:block @script:tb |
            Should -Be "a`n# >>> b >>>`nx`n# <<< b <<<`nz`n"
    }

    It 'changes nothing on a second run' {
        $once = Update-TextBlock -Text "a`n" -Block $script:block @script:tb
        Update-TextBlock -Text $once -Block $script:block @script:tb | Should -Be $once
    }

    It 'removes the block, and the blank line it added, leaving the text as it was' {
        $once = Update-TextBlock -Text "a`n" -Block $script:block @script:tb
        Update-TextBlock -Text $once -Block @() @script:tb | Should -Be "a`n"
    }

    It 'writes a new profile from nothing and empties it again' {
        $once = Update-TextBlock -Text '' -Block $script:block @script:tb
        $once | Should -Be "# >>> b >>>`r`nx`r`n# <<< b <<<`r`n"
        Update-TextBlock -Text $once -Block @() @script:tb | Should -Be ''
    }

    It 'treats a $null block as no block, not as one empty line' {
        $once = Update-TextBlock -Text "a`n" -Block $script:block @script:tb
        Update-TextBlock -Text $once -Block $null @script:tb | Should -Be "a`n"
    }

    It 'stops rather than duplicate a block whose end line is missing' {
        { Update-TextBlock -Text "a`n# >>> b >>>`nmine`n" -Block $script:block @script:tb } |
            Should -Throw -ExpectedMessage '*without*by hand*'
    }

    It 'defines sudo only in SSH sessions, so the desktop keeps sudo.exe' {
        Mock Get-SshBinPath { 'C:\ProgramData\ssh\bin' }
        $text = (Get-SudoProfileBlock) -join "`n"
        $text | Should -Match ([regex]::Escape('if ($env:SSH_CONNECTION'))
        $text | Should -Match ([regex]::Escape("function sudo { & 'C:\ProgramData\ssh\bin\SshSudo.ps1' @args }"))
    }
}

Describe 'Install-SshOwnerAccess' -Tag 'Light' {
    BeforeEach {
        $script:savedData = $env:Data
        $script:keys = Join-Path $TestDrive 'administrators_authorized_keys'
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        $script:normalLine = "command=`"C:\ProgramData\ssh\bin\SshNormalSession.exe`" $script:KeyBody MarkMichaelis-Dropbox-shared"
        $script:sudoLine = "$script:SudoKey MarkMichaelis-Dropbox-sudo"
        Mock Get-SshBinPath { 'C:\ProgramData\ssh\bin' }
        Mock Get-AdministratorsAuthorizedKeysPath { $script:keys }
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Administrator' -Disabled $true -Rid '500'; New-Admin 'Mark'; New-Admin 'markadmin' -Rid '1011') }
        Mock Set-AuthorizedKeysAcl { }
        Mock Test-AuthorizedKeysAcl { $true }
        Mock Get-Acl { }
        Mock Get-WantedSafeDirectory { @('D:/Git/*') }
        Mock Get-AccountSafeDirectory { @('D:/Git/*') }
        Mock Add-AccountSafeDirectory { }
        # As a set-up PC answers: the shared key non-elevated, the sudo key elevated.
        Mock Get-SshSessionElevation { $KeyPath -like '*_sudo' }
        Mock Test-SudoFromNormalSession { $true }
        Mock Test-SshExitCode { $true }
        Mock Get-SshDefaultShell { 'C:\Windows\System32\cmd.exe' }
        Mock Test-SshBinCurrent { $true }
        Mock Install-SshBin { }
        Mock Remove-SudoKeyGrant { }
        Mock Get-SudoKeyCopyPath { Join-Path $TestDrive "sudo\id_ed25519_sudo-$Account" }
        Mock Test-SudoKeyCopyCurrent { $true }
        Mock Install-SudoKeyCopy { }
        Mock Test-SudoProfileCurrent { $true }
        Mock Set-SudoProfileBlock { }
        Mock New-SudoKeyPair { Set-Content -LiteralPath $Path -Value 'PRIVATE'; Set-Content -LiteralPath "$Path.pub" -Value "$script:SudoKey MarkMichaelis-Dropbox-sudo" }
        Mock Write-Host { }
        $script:computer = $env:COMPUTERNAME
        $env:COMPUTERNAME = 'DAKAR'
    }
    AfterEach {
        $env:Data = $script:savedData
        $env:COMPUTERNAME = $script:computer
    }

    It 'changes nothing, and needs no elevation, on a PC already set up' {
        $ssh = New-SharedSsh -Config "Host dakar DAKAR`n  HostName dakar`n  User mark`n  IdentityFile ~/.ssh/id_ed25519`n"
        $before = [IO.File]::ReadAllText((Join-Path $ssh 'config'))
        Mock Test-IsElevated { $false }

        { Install-SshOwnerAccess } | Should -Not -Throw

        [IO.File]::ReadAllText((Join-Path $ssh 'config')) | Should -Be $before
        Should -Invoke Set-AuthorizedKeysAcl -Times 0 -Exactly
        Should -Invoke Install-SshBin -Times 0 -Exactly
        Should -Invoke New-SudoKeyPair -Times 0 -Exactly
        Should -Invoke Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*nothing to change*not elevated*sudo*' }
        Test-Path -LiteralPath $script:keys | Should -BeFalse
    }

    It 'changes nothing elevated either, when both lines are already as wanted' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", $script:sudoLine, $script:normalLine)
        $before = [IO.File]::ReadAllText($script:keys)
        Mock Test-IsElevated { $true }

        Install-SshOwnerAccess

        [IO.File]::ReadAllText($script:keys) | Should -Be $before
        Should -Invoke Set-AuthorizedKeysAcl -Times 0 -Exactly
    }

    It 'moves a #615 PC over: sudo key trusted and proven elevated before the shared key gets its forced command' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "$script:KeyBody MarkMichaelis-Dropbox-shared")
        Mock Test-IsElevated { $true }
        $script:order = [System.Collections.Generic.List[string]]::new()
        Mock Get-SshSessionElevation {
            $script:order.Add("$(Split-Path $KeyPath -Leaf):$([IO.File]::ReadAllText($script:keys) -match 'command=')")
            $KeyPath -like '*_sudo'
        }

        Install-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter", $script:normalLine, $script:sudoLine)
        # The sudo key was proven while the shared key's line was still plain.
        $script:order[0] | Should -Be 'id_ed25519_sudo:False'
        $script:order[-1] | Should -Be 'id_ed25519:True'
    }

    It 'records that it added the shared key only when the key was not trusted before (#651)' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $true }
        $marker = Get-AddedSharedKeyMarkerPath
        Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue

        # Already trusted before this run (by hand, another script, or an
        # install from before #651): no record that this run added it.
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "$script:KeyBody MarkMichaelis-Dropbox-shared")
        Install-SshOwnerAccess
        Test-Path -LiteralPath $marker | Should -BeFalse

        # Not trusted before: this install added it.
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter")
        Install-SshOwnerAccess
        Test-Path -LiteralPath $marker | Should -BeTrue
        Get-Content -LiteralPath $script:keys | Should -Contain $script:normalLine

        # A rerun changes nothing and keeps the record.
        Install-SshOwnerAccess
        Test-Path -LiteralPath $marker | Should -BeTrue
        Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue
    }

    It 'records nothing when the shared key it added is rolled back (#651)' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter")
        Mock Test-IsElevated { $true }
        Mock Get-SshSessionElevation { if ($KeyPath -like '*_sudo') { $true } else { $null } }
        $marker = Get-AddedSharedKeyMarkerPath
        Remove-Item -LiteralPath $marker -ErrorAction SilentlyContinue

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*put back*'

        Test-Path -LiteralPath $marker | Should -BeFalse
        (Get-Content -LiteralPath $script:keys) -match [regex]::Escape(($script:KeyBody -split ' ')[1]) | Should -BeNullOrEmpty
    }

    It 'leaves the shared key''s line alone when the sudo key does not open an elevated session' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Mock Test-IsElevated { $true }
        Mock Get-SshSessionElevation { $null }

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*sudo key*does not open an elevated session*shared key was left as it was*'
        Get-Content -LiteralPath $script:keys | Should -Contain "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Get-Content -LiteralPath $script:keys | Should -Not -Contain $script:normalLine
    }

    It 'puts the shared key''s line back when it then fails to sign in' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @($script:sudoLine, "$script:KeyBody MarkMichaelis-Dropbox-shared")
        Mock Test-IsElevated { $true }
        Mock Get-SshSessionElevation { if ($KeyPath -like '*_sudo') { $true } else { $null } }

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*shared key does not sign in*put back*'
        Get-Content -LiteralPath $script:keys | Should -Be @($script:sudoLine, "$script:KeyBody MarkMichaelis-Dropbox-shared")
    }

    It 'sets up a new PC: config entry, sudo key, launcher, profile, both keys, git folders' {
        $ssh = New-SharedSsh -Config "Host diskstation`n  HostName diskstation`n" -NoSudoKey
        $env:COMPUTERNAME = 'GLOBETROTTER'
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Administrator' -Disabled $true -Rid '500'; New-Admin 'Owner') }
        Mock Test-IsElevated { $true }
        Mock Test-SshBinCurrent { $false }
        Mock Test-SudoProfileCurrent { $false }
        Mock Get-AccountSafeDirectory { @() }

        Install-SshOwnerAccess

        [IO.File]::ReadAllText((Join-Path $ssh 'config')) |
            Should -Be "Host diskstation`n  HostName diskstation`n`nHost globetrotter GLOBETROTTER`n  HostName globetrotter`n  User owner`n  IdentityFile ~/.ssh/id_ed25519`n"
        Should -Invoke New-SudoKeyPair -Times 1 -Exactly
        Should -Invoke Install-SshBin -Times 1 -Exactly
        Should -Invoke Install-SudoKeyCopy -Times 1 -Exactly -ParameterFilter { $Account -eq 'Owner' }
        Should -Invoke Set-SudoProfileBlock -Times 1 -Exactly -ParameterFilter { -not $Remove }
        Get-Content -LiteralPath $script:keys | Should -Be @($script:sudoLine, $script:normalLine)
        Should -Invoke Add-AccountSafeDirectory -Times 1 -Exactly -ParameterFilter { $Account -eq 'Owner' -and $Directory -contains 'D:/Git/*' }
    }

    It 'refuses to run unelevated while the shared key still opens an elevated session, changing nothing' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $false }
        Mock Get-SshSessionElevation { $true }

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*nothing was changed*non-elevated sessions*elevated*'
        Should -Invoke Install-SshBin -Times 0 -Exactly
        Should -Invoke Add-AccountSafeDirectory -Times 0 -Exactly
    }

    It 'refuses to run unelevated when the launcher is out of date' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $false }
        Mock Test-SshBinCurrent { $false }

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*nothing was changed*launcher*'
    }

    It 'refuses to run unelevated when this PC''s copy of the sudo key is not current' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $false }
        Mock Test-SudoKeyCopyCurrent { $false }

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*nothing was changed*own copy of the sudo key*'
    }

    It 'takes back a grant on the shared sudo key that made ssh refuse it' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $false }

        Install-SshOwnerAccess

        Should -Invoke Remove-SudoKeyGrant -Times 1 -Exactly -ParameterFilter { $Account -eq 'Mark' -and $Path -like '*id_ed25519_sudo' }
    }

    It 'adds the config entry unelevated when that is all that is missing' {
        $ssh = New-SharedSsh -Config ''
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Mark') }
        Mock Test-IsElevated { $false }

        Install-SshOwnerAccess

        Get-Content -LiteralPath (Join-Path $ssh 'config') | Should -Contain 'Host dakar DAKAR'
    }

    It 'warns when a command''s exit code does not come back over SSH' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @($script:sudoLine, $script:normalLine)
        Mock Test-IsElevated { $true }
        Mock Test-SshExitCode { $false }
        Mock Write-Warning { }

        { Install-SshOwnerAccess } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like "*exit code does not come back*'exit 7'*" }
    }

    It 'only warns, without asking for elevation, when exit codes are lost on an unelevated run' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $false }
        Mock Test-SshExitCode { $false }
        Mock Write-Warning { }

        { Install-SshOwnerAccess } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*exit code does not come back*sudo scoop install*' }
    }

    It 'does not blame exit codes when ssh itself fails' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @($script:sudoLine, $script:normalLine)
        Mock Test-IsElevated { $true }
        Mock Test-SshExitCode { $null }
        Mock Write-Warning { }

        { Install-SshOwnerAccess } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 0 -Exactly -ParameterFilter { $Message -like '*exit code does not come back*' }
    }

    It 'warns when sudo does not run elevated from a non-elevated session' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @($script:sudoLine, $script:normalLine)
        Mock Test-IsElevated { $true }
        Mock Test-SudoFromNormalSession { $false }
        Mock Write-Warning { }

        { Install-SshOwnerAccess } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*sudo did not run elevated*id_ed25519_sudo*' }
        Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { $Object -like '*nothing to change*' }
    }

    It 'stops, naming the fix, when the shared key is missing' {
        $ssh = New-SharedSsh -Config ''
        Remove-Item -LiteralPath (Join-Path $ssh 'id_ed25519.pub')
        Mock Test-IsElevated { $true }
        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*id_ed25519.pub*'
    }

    It 'stops when $env:Data is not set, since the shared key lives there' {
        $env:Data = ''
        Mock Test-IsElevated { $true }
        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*$env:Data*'
    }

    It 'warns with ssh''s own reason, keeping the trusted keys, when git cannot be set up over SSH' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $true }
        Mock Write-Warning { }
        Mock Get-AccountSafeDirectory { throw "SSH sign-in as Mark failed: Permission denied (publickey)." }
        { Install-SshOwnerAccess } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Permission denied*' }
        (Get-Content -LiteralPath $script:keys) | Should -Contain $script:normalLine
    }

    It 'sets the safe access list on a new key file before any key goes in' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $true }
        $script:order = [System.Collections.Generic.List[string]]::new()
        Mock Set-AuthorizedKeysAcl { $script:order.Add("acl:$(Test-Path -LiteralPath $script:keys):$([IO.File]::ReadAllText($script:keys))") }

        Install-SshOwnerAccess

        $script:order[0] | Should -Be 'acl:True:'
    }
}

Describe 'Uninstall-SshOwnerAccess' -Tag 'Light' {
    BeforeEach {
        $script:savedData = $env:Data
        $script:keys = Join-Path $TestDrive 'administrators_authorized_keys'
        $script:bin = Join-Path $TestDrive 'bin'
        $script:profilePath = Join-Path $TestDrive 'profile.ps1'
        Remove-Item -LiteralPath $script:bin -Recurse -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $script:profilePath -ErrorAction SilentlyContinue
        Mock Get-AdministratorsAuthorizedKeysPath { $script:keys }
        Mock Get-SshBinPath { $script:bin }
        Mock Get-SudoProfilePath { $script:profilePath }
        $script:sudoCopies = Join-Path $TestDrive 'sudo'
        Remove-Item -LiteralPath $script:sudoCopies -Recurse -ErrorAction SilentlyContinue
        Mock Get-SudoKeyCopyPath { Join-Path $script:sudoCopies "id_ed25519_sudo-$Account" }
        Mock Set-AuthorizedKeysAcl { }
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Mark') }
        Mock Write-Host { }
        Remove-Item -LiteralPath (Join-Path $TestDrive 'SshOwnerAccess.added-shared-key') -ErrorAction SilentlyContinue
    }
    AfterEach { $env:Data = $script:savedData }

    It 'stops trusting both keys it added and keeps every other key (#651)' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "command=`"x`" $script:KeyBody MarkMichaelis-Dropbox-shared", "$script:SudoKey MarkMichaelis-Dropbox-sudo")
        Set-Content -LiteralPath (Get-AddedSharedKeyMarkerPath) -Value 'added'
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter")
        Test-Path -LiteralPath (Get-AddedSharedKeyMarkerPath) | Should -BeFalse
    }

    It 'keeps a shared key it did not add, dropping only its own forced command (#651)' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "command=`"$(Join-Path $script:bin 'SshNormalSession.exe')`" $script:KeyBody MarkMichaelis-Dropbox-shared", "$script:SudoKey MarkMichaelis-Dropbox-sudo")
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter", "$script:KeyBody MarkMichaelis-Dropbox-shared") -Because 'the launcher it ran is removed, but the owner keeps their way in'
    }

    It 'keeps a shared key''s own options, set by hand, as they are (#651)' {
        New-SharedSsh | Out-Null
        $lines = @("from=`"100.64.0.0/10`",no-pty $script:KeyBody support", "$script:SudoKey MarkMichaelis-Dropbox-sudo")
        Set-Content -LiteralPath $script:keys -Value $lines
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @($lines[0])
    }

    It 'drops only the launcher''s forced command from a shared key with options set by hand (#651)' {
        New-SharedSsh | Out-Null
        $launcher = Join-Path $script:bin 'SshNormalSession.exe'
        Set-Content -LiteralPath $script:keys -Value @("from=`"100.64.0.0/10`",command=`"$launcher`",no-pty $script:KeyBody MarkMichaelis-Dropbox-shared", "$script:SudoKey MarkMichaelis-Dropbox-sudo")
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("from=`"100.64.0.0/10`",no-pty $script:KeyBody MarkMichaelis-Dropbox-shared") -Because 'a dead forced command would lock the owner out, and from= and no-pty were set by hand'
    }

    It 'drops the launcher''s PowerShell forced command beside a hand-set option, from a hand-spaced line (#651)' {
        New-SharedSsh | Out-Null
        $launcher = Join-Path $script:bin 'SshNormalSession.exe'
        $type, $key = $script:KeyBody -split ' ', 2
        Set-Content -LiteralPath $script:keys -Value @("no-pty,command=`"& '$launcher'; exit `$LASTEXITCODE`" $type`t$key MarkMichaelis-Dropbox-shared")
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("no-pty $type`t$key MarkMichaelis-Dropbox-shared")
        Should -Invoke Write-Host -ParameterFilter { $Object -like '*stays trusted, without the launcher*' }
    }

    It 'says nothing of the launcher when a kept shared key never had it (#651)' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:KeyBody MarkMichaelis-Dropbox-shared", "$script:SudoKey MarkMichaelis-Dropbox-sudo")
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Should -Invoke Write-Host -ParameterFilter { $Object -like '*stays trusted: no record*' }
        Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { $Object -like '*without the launcher*' }
    }

    It 'removes its record even when the key file is gone (#651)' {
        New-SharedSsh | Out-Null
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        Set-Content -LiteralPath (Get-AddedSharedKeyMarkerPath) -Value 'added'
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Test-Path -LiteralPath (Get-AddedSharedKeyMarkerPath) | Should -BeFalse -Because 'a key added by hand later must not be taken for one this install added'
    }

    It 'changes no key after a failed install that added nothing (#651)' {
        $env:Data = Join-Path $TestDrive 'NoData'
        $lines = @("$script:OtherKey anthea", "$script:KeyBody MarkMichaelis-Dropbox-shared")
        Set-Content -LiteralPath $script:keys -Value $lines
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be $lines -Because 'the owner''s support key was added by someone else'
    }

    It 'removes the launcher folder and the profile block, keeping the rest of the profile' {
        New-SharedSsh | Out-Null
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Path $script:bin | Out-Null
        Set-Content -LiteralPath (Join-Path $script:bin 'SshNormalSession.exe') -Value 'exe'
        $mine = "Set-Alias ll Get-ChildItem`n"
        [IO.File]::WriteAllText($script:profilePath, (Update-TextBlock -Text $mine -Block (Get-SudoProfileBlock) -Begin $script:ProfileBegin -End $script:ProfileEnd))
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Test-Path -LiteralPath $script:bin | Should -BeFalse
        [IO.File]::ReadAllText($script:profilePath) | Should -Be $mine
    }

    It 'removes this PC''s copies of the sudo key' {
        New-SharedSsh | Out-Null
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        New-Item -ItemType Directory -Path $script:sudoCopies | Out-Null
        Set-Content -LiteralPath (Join-Path $script:sudoCopies 'id_ed25519_sudo-mark') -Value 'PRIVATE'
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Test-Path -LiteralPath $script:sudoCopies | Should -BeFalse
    }

    It 'is a no-op, needing no elevation, when nothing is installed' {
        New-SharedSsh | Out-Null
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        Mock Test-IsElevated { $false }
        { Uninstall-SshOwnerAccess } | Should -Not -Throw
    }

    It 'refuses to run unelevated while the key file exists, since it cannot be read' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Mock Test-IsElevated { $false }
        { Uninstall-SshOwnerAccess } | Should -Throw -ExpectedMessage '*elevated*'
        Get-Content -LiteralPath $script:keys | Should -Be "$script:KeyBody MarkMichaelis-Dropbox-shared"
    }

    It 'removes the key file once no key is left, so a later run is a no-op' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Set-Content -LiteralPath (Get-AddedSharedKeyMarkerPath) -Value 'added'
        Mock Test-IsElevated { $true }
        Uninstall-SshOwnerAccess
        Test-Path -LiteralPath $script:keys | Should -BeFalse
        Mock Test-IsElevated { $false }
        { Uninstall-SshOwnerAccess } | Should -Not -Throw
    }

    It 'removes an empty key file an interrupted install left' {
        New-SharedSsh | Out-Null
        [IO.File]::WriteAllText($script:keys, '')
        Mock Test-IsElevated { $true }
        Uninstall-SshOwnerAccess
        Test-Path -LiteralPath $script:keys | Should -BeFalse
    }

    It 'removes the tagged lines even when the keys are gone from Dropbox' {
        $env:Data = Join-Path $TestDrive 'NoData'
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", 'ssh-ed25519 AAAAold MarkMichaelis-Dropbox-shared', 'ssh-ed25519 AAAAoldsudo MarkMichaelis-Dropbox-sudo')
        Set-Content -LiteralPath (Get-AddedSharedKeyMarkerPath) -Value 'added'
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter")
    }
}

Describe 'SshSudo' -Tag 'Light' {
    BeforeAll {
        . (Join-Path $PSScriptRoot 'SshSudo.ps1')
    }
    BeforeEach {
        $script:computer = $env:COMPUTERNAME
        $script:user = $env:USERNAME
        $env:COMPUTERNAME = 'DAKAR'
        $env:USERNAME = 'mark'
    }
    AfterEach {
        $env:COMPUTERNAME = $script:computer
        $env:USERNAME = $script:user
    }

    It 'quotes only arguments that are not plain words' {
        ConvertTo-PowerShellArgument 'MarkMichaelis/SshOwnerAccess' | Should -Be 'MarkMichaelis/SshOwnerAccess'
        ConvertTo-PowerShellArgument '-g' | Should -Be '-g'
        ConvertTo-PowerShellArgument 'C:\Program Files' | Should -Be "'C:\Program Files'"
        ConvertTo-PowerShellArgument "it's" | Should -Be "'it''s'"
        ConvertTo-PowerShellArgument '$env:x' | Should -Be "'`$env:x'"
    }

    It 'quotes a comma or a leading @, which PowerShell would read as an array or a splat' {
        ConvertTo-PowerShellArgument 'a,b' | Should -Be "'a,b'"
        ConvertTo-PowerShellArgument '@x' | Should -Be "'@x'"
    }

    It 'calls the command with &, so a quoted program path runs' {
        New-SshSudoScript -Command @('C:\Program Files\x.exe', '/s') -Location 'C:\' |
            Should -Match ([regex]::Escape("& 'C:\Program Files\x.exe' /s"))
    }

    It 'runs the command in the caller''s folder and exits with its result' {
        $script = New-SshSudoScript -Command @('scoop', 'install', 'a b') -Location "D:\it's"
        $script | Should -Match ([regex]::Escape("Set-Location -LiteralPath 'D:\it''s'"))
        $script | Should -Match ([regex]::Escape("scoop install 'a b'"))
        $script | Should -Match 'exit \$LASTEXITCODE'
    }

    It 'signs in to this PC as this account with the sudo key' {
        $sshArgs = Get-SshSudoArgument -KeyPath 'C:\k\id_ed25519_sudo' -Command @('whoami') -Location 'C:\' -Interactive $false
        $sshArgs | Should -Contain 'HostKeyAlias=dakar'
        $sshArgs[($sshArgs.IndexOf('-i') + 1)] | Should -Be 'C:\k\id_ed25519_sudo'
        $sshArgs[($sshArgs.IndexOf('-l') + 1)] | Should -Be ([Environment]::UserName)
        $sshArgs | Should -Contain 'localhost'
        $sshArgs[-1] | Should -Match '^pwsh -NoLogo -EncodedCommand '
    }

    It 'asks for a terminal for a bare sudo and an interactive command, not for a piped one' {
        (Get-SshSudoArgument -KeyPath 'k' -Interactive $true)[0] | Should -Be '-t'
        (Get-SshSudoArgument -KeyPath 'k' -Command @('x') -Location 'C:\' -Interactive $true)[0] | Should -Be '-t'
        (Get-SshSudoArgument -KeyPath 'k' -Command @('x') -Location 'C:\' -Interactive $false)[0] | Should -Be '-T'
    }

    It 'uses this PC''s copy of the sudo key for this account first' {
        $saved = $env:ProgramData
        try {
            $env:ProgramData = Join-Path $TestDrive 'pd'
            $copy = Join-Path $env:ProgramData "ssh\sudo\id_ed25519_sudo-$([Environment]::UserName.ToLowerInvariant())"
            New-Item -ItemType Directory -Path (Split-Path $copy -Parent) -Force | Out-Null
            Set-Content -LiteralPath $copy -Value 'PRIVATE'
            Get-SshSudoKeyPath | Should -Be $copy
        } finally { $env:ProgramData = $saved }
    }

    It 'opens an elevated shell when given no command' {
        (Get-SshSudoArgument -KeyPath 'k' -Interactive $true)[-1] | Should -Be 'localhost'
    }
}

Describe 'SshOwnerAccess manifest' -Tag 'Light' {
    BeforeAll {
        $script:manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'SshOwnerAccess.json') | ConvertFrom-Json
    }

    It 'ships the script it runs, the launcher source and sudo' {
        foreach ($file in 'SshOwnerAccess.ps1', 'SshNormalSession.cs', 'SshSudo.ps1') {
            @($script:manifest.url) | Should -Contain "https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/bucket/os/$file"
        }
        ($script:manifest.installer.script -join "`n") | Should -Match ([regex]::Escape('SshOwnerAccess.ps1'))
    }

    It 'brings in the OpenSSH Server it needs' {
        @($script:manifest.depends) | Should -Contain 'OpenSSHServer'
    }

    It 'does not stop trusting the keys while scoop is updating it (#401)' {
        $uninstaller = $script:manifest.uninstaller.script -join "`n"
        $uninstaller | Should -Match 'update_app'
        $uninstaller.IndexOf('update_app') | Should -BeLessThan $uninstaller.IndexOf('-Uninstall')
    }
}

Describe 'SshNormalSession.cs' -Tag 'Light' {
    BeforeAll {
        $script:source = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'SshNormalSession.cs')
    }

    It 'drops to Safer''s normal-user level at Medium integrity' {
        $script:source | Should -Match 'SAFER_LEVELID_NORMALUSER = 0x20000'
        $script:source | Should -Match '"S-1-16-8192"'
    }

    It 'never falls back to the elevated token' {
        $script:source | Should -Match 'return 255;'
        $script:source | Should -Not -Match 'Process\.Start'
    }

    It 'compiles as one console program and runs it as described' -Skip:(-not $IsWindows) {
        $exe = Join-Path $TestDrive 'SshNormalSession.exe'
        Invoke-LauncherCompile -Source (Join-Path $PSScriptRoot 'SshNormalSession.cs') -Output $exe
        Test-Path -LiteralPath $exe | Should -BeTrue
        $env:SSH_ORIGINAL_COMMAND = 'exit 7'
        try {
            & $exe | Out-Null
            $LASTEXITCODE | Should -Be 7
        } finally { Remove-Item Env:SSH_ORIGINAL_COMMAND }
    }

    It 'keeps the exit code of <Command> when the shell is PowerShell' -Skip:(-not $IsWindows) -ForEach @(
        @{ Command = 'cmd /c exit 7'; Code = 7 }
        @{ Command = 'cmd /c exit 0 # a trailing comment'; Code = 0 }
        @{ Command = 'Write-Error nope -ErrorAction Continue'; Code = 1 }
        @{ Command = 'exit 3'; Code = 3 }
    ) {
        if (-not ('SshNormalSession' -as [type])) {
            Add-Type -TypeDefinition (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'SshNormalSession.cs'))
        }
        $shell = (Get-Process -Id $PID).Path
        $line = [SshNormalSession]::CommandLine($Command, $shell, '-c')
        $prefix = "`"$shell`" "
        $line.StartsWith($prefix) | Should -BeTrue
        $start = [Diagnostics.ProcessStartInfo]::new($shell, '-NoProfile ' + $line.Substring($prefix.Length))
        $start.UseShellExecute = $false
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
        $process = [Diagnostics.Process]::Start($start)
        $null = $process.StandardOutput.ReadToEnd(); $null = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $process.ExitCode | Should -Be $Code
    }
}
