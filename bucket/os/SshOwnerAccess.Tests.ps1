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

    function New-Admin {
        param([string]$Name, [bool]$Disabled = $false, [string]$Rid = '1001')
        [pscustomobject]@{ Name = $Name; Disabled = $Disabled; SID = "S-1-5-21-1-2-3-$Rid" }
    }

    function New-SharedSsh {
        # A Data folder with the shared key and config, as Dropbox syncs it.
        param([string]$Config = '')
        $env:Data = Join-Path $TestDrive 'Data'
        $ssh = Join-Path $env:Data 'Profile\.ssh'
        New-Item -ItemType Directory -Path $ssh -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $ssh 'id_ed25519') -Value 'PRIVATE' -NoNewline
        Set-Content -LiteralPath (Join-Path $ssh 'id_ed25519.pub') -Value "$script:KeyBody owner@laptop" -NoNewline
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

Describe 'Install-SshOwnerAccess' -Tag 'Light' {
    BeforeEach {
        $script:savedData = $env:Data
        $script:keys = Join-Path $TestDrive 'administrators_authorized_keys'
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        Mock Get-AdministratorsAuthorizedKeysPath { $script:keys }
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Administrator' -Disabled $true -Rid '500'; New-Admin 'Mark'; New-Admin 'markadmin' -Rid '1011') }
        Mock Set-AuthorizedKeysAcl { }
        Mock Test-AuthorizedKeysAcl { $true }
        Mock Get-Acl { }
        Mock Get-WantedSafeDirectory { @('D:/Git/*') }
        Mock Get-AccountSafeDirectory { @('D:/Git/*') }
        Mock Add-AccountSafeDirectory { }
        Mock Test-SshSignIn { $true }
        Mock Write-Host { }
        $script:computer = $env:COMPUTERNAME
        $env:COMPUTERNAME = 'DAKAR'
    }
    AfterEach {
        $env:Data = $script:savedData
        $env:COMPUTERNAME = $script:computer
    }

    It 'changes nothing, and needs no elevation, on DAKAR as it was set up by hand' {
        $ssh = New-SharedSsh -Config "Host dakar DAKAR`n  HostName dakar`n  User mark`n  IdentityFile ~/.ssh/id_ed25519`n"
        $before = [IO.File]::ReadAllText((Join-Path $ssh 'config'))
        Mock Test-IsElevated { $false }

        { Install-SshOwnerAccess } | Should -Not -Throw

        [IO.File]::ReadAllText((Join-Path $ssh 'config')) | Should -Be $before
        Should -Invoke Set-AuthorizedKeysAcl -Times 0 -Exactly
        Should -Invoke Add-AccountSafeDirectory -Times 0 -Exactly
        Test-Path -LiteralPath $script:keys | Should -BeFalse
    }

    It 'changes nothing elevated either, when the key is already trusted under another tag' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "$script:KeyBody hand-added")
        $before = [IO.File]::ReadAllText($script:keys)
        Mock Test-IsElevated { $true }

        Install-SshOwnerAccess

        [IO.File]::ReadAllText($script:keys) | Should -Be $before
        Should -Invoke Set-AuthorizedKeysAcl -Times 0 -Exactly
    }

    It 'sets up a new PC: config entry, trusted key with its tag, safe access list, git folders' {
        $ssh = New-SharedSsh -Config "Host diskstation`n  HostName diskstation`n"
        $env:COMPUTERNAME = 'GLOBETROTTER'
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Administrator' -Disabled $true -Rid '500'; New-Admin 'Owner') }
        Mock Test-IsElevated { $true }
        Mock Get-AccountSafeDirectory { @() }

        Install-SshOwnerAccess

        [IO.File]::ReadAllText((Join-Path $ssh 'config')) |
            Should -Be "Host diskstation`n  HostName diskstation`n`nHost globetrotter GLOBETROTTER`n  HostName globetrotter`n  User owner`n  IdentityFile ~/.ssh/id_ed25519`n"
        (Get-Content -LiteralPath $script:keys) | Should -Contain "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Should -Invoke Set-AuthorizedKeysAcl -Times 1 -Exactly
        Should -Invoke Add-AccountSafeDirectory -Times 1 -Exactly -ParameterFilter { $Account -eq 'Owner' -and $Directory -contains 'D:/Git/*' }
    }

    It 'keeps the keys already trusted when it adds the shared one' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        [IO.File]::WriteAllText($script:keys, "$script:OtherKey globetrotter")
        Mock Test-IsElevated { $true }

        Install-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter", "$script:KeyBody MarkMichaelis-Dropbox-shared")
    }

    It 'only fixes the access list when the key is there but others can read the file' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Mock Test-IsElevated { $true }
        Mock Test-AuthorizedKeysAcl { $false }

        Install-SshOwnerAccess

        Should -Invoke Set-AuthorizedKeysAcl -Times 1 -Exactly
        (Get-Content -LiteralPath $script:keys).Count | Should -Be 1
    }

    It 'refuses to run unelevated when the key is not trusted yet, changing nothing' {
        $ssh = New-SharedSsh -Config ''
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Mark') }
        Mock Test-IsElevated { $false }
        Mock Test-SshSignIn { $false }

        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*nothing was changed*trust the shared SSH key*elevated*'
        Test-Path -LiteralPath (Join-Path $ssh 'config') | Should -BeFalse
        Should -Invoke Add-AccountSafeDirectory -Times 0 -Exactly
    }

    It 'adds the config entry unelevated when that is all that is missing' {
        $ssh = New-SharedSsh -Config ''
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Mark') }
        Mock Test-IsElevated { $false }

        Install-SshOwnerAccess

        Get-Content -LiteralPath (Join-Path $ssh 'config') | Should -Contain 'Host dakar DAKAR'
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

    It 'warns with ssh''s own reason, keeping the trusted key, when git cannot be set up over SSH' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $true }
        Mock Write-Warning { }
        Mock Get-AccountSafeDirectory { throw "SSH sign-in as Mark failed: Permission denied (publickey)." }
        { Install-SshOwnerAccess } | Should -Not -Throw
        Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -like '*Permission denied*' }
        (Get-Content -LiteralPath $script:keys) | Should -Contain "$script:KeyBody MarkMichaelis-Dropbox-shared"
    }

    It 'fails, naming the account, when the key is trusted but still does not sign in' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Mock Test-IsElevated { $true }
        Mock Test-SshSignIn { $false }
        { Install-SshOwnerAccess } | Should -Throw -ExpectedMessage '*trusted*signing in as Mark still fails*'
        Should -Invoke Add-AccountSafeDirectory -Times 0 -Exactly
    }

    It 'does not claim nothing changed after git could not be checked' {
        New-SharedSsh -Config "Host dakar DAKAR`n  User mark`n" | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Mock Test-IsElevated { $true }
        Mock Write-Warning { }
        Mock Get-AccountSafeDirectory { throw 'git is not on the PATH' }
        Install-SshOwnerAccess
        Should -Invoke Write-Host -Times 0 -Exactly -ParameterFilter { $Object -like '*nothing to change*' }
    }

    It 'sets the safe access list on a new key file before the key goes in' {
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
        Mock Get-AdministratorsAuthorizedKeysPath { $script:keys }
        Mock Get-LocalAdministratorAccount { @(New-Admin 'Mark') }
        Mock Write-Host { }
    }
    AfterEach { $env:Data = $script:savedData }

    It 'stops trusting the shared key and keeps every other key' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "$script:KeyBody MarkMichaelis-Dropbox-shared")
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter")
    }

    It 'is a no-op, needing no elevation, when there is no key file at all' {
        New-SharedSsh | Out-Null
        Remove-Item -LiteralPath $script:keys -ErrorAction SilentlyContinue
        Mock Test-IsElevated { $false }
        { Uninstall-SshOwnerAccess } | Should -Not -Throw
    }

    It 'refuses to run unelevated while the key file exists, since it cannot be read' {
        # A failed sign-in proves nothing: sshd may just be stopped.
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
        Mock Test-IsElevated { $false }
        Mock Test-SshSignIn { $false }
        { Uninstall-SshOwnerAccess } | Should -Throw -ExpectedMessage '*elevated*'
        Get-Content -LiteralPath $script:keys | Should -Be "$script:KeyBody MarkMichaelis-Dropbox-shared"
    }

    It 'removes the key file once no key is left, so a later run is a no-op' {
        New-SharedSsh | Out-Null
        Set-Content -LiteralPath $script:keys -Value "$script:KeyBody MarkMichaelis-Dropbox-shared"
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

    It 'removes the tagged line even when the shared key is gone from Dropbox' {
        $env:Data = Join-Path $TestDrive 'NoData'
        Set-Content -LiteralPath $script:keys -Value @("$script:OtherKey globetrotter", "ssh-ed25519 AAAAold MarkMichaelis-Dropbox-shared")
        Mock Test-IsElevated { $true }

        Uninstall-SshOwnerAccess

        Get-Content -LiteralPath $script:keys | Should -Be @("$script:OtherKey globetrotter")
    }
}

Describe 'SshOwnerAccess manifest' -Tag 'Light' {
    BeforeAll {
        $script:manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'SshOwnerAccess.json') | ConvertFrom-Json
    }

    It 'ships the script it runs' {
        @($script:manifest.url) | Should -Contain 'https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/bucket/os/SshOwnerAccess.ps1'
        ($script:manifest.installer.script -join "`n") | Should -Match ([regex]::Escape('SshOwnerAccess.ps1'))
    }

    It 'brings in the OpenSSH Server it needs' {
        @($script:manifest.depends) | Should -Contain 'OpenSSHServer'
    }

    It 'does not stop trusting the key while scoop is updating it (#401)' {
        $uninstaller = $script:manifest.uninstaller.script -join "`n"
        $uninstaller | Should -Match 'update_app'
        $uninstaller.IndexOf('update_app') | Should -BeLessThan $uninstaller.IndexOf('-Uninstall')
    }
}
