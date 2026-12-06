#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for bucket/os/OpenSSHServer.ps1 (#584): the opt-in package that
    installs and runs the Windows OpenSSH Server.

.DESCRIPTION
    Light tests never touch the machine: the state probe, elevation check,
    Windows capability, service, firewall and registry calls are all mocked.

    The real install is covered by ManifestInstall.Tests.ps1 (hint in
    ManifestTestHints.ps1, tagged Manual), which opens inbound TCP 22, so it
    runs only by hand on a machine meant to accept SSH.

    The script gates its main orchestration on
    $MyInvocation.InvocationName -ne '.', so dot-sourcing only defines the
    functions.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'OpenSSHServer.ps1')
    # The firewall cmdlets must resolve for Mock to stand in for them.
    Add-WindowsPowerShellModulePath

    $script:Pwsh = 'C:\Program Files\PowerShell\7\pwsh.exe'

    function New-TestState {
        param(
            [bool]$ServiceInstalled = $true,
            [string]$StartType = 'Automatic',
            [string]$Status = 'Running',
            [bool]$FirewallRule = $true,
            [bool]$FirewallRuleEnabled = $true,
            [string]$DefaultShell = $script:Pwsh,
            [string[]]$RemoteAddress = @('Any')
        )
        [pscustomobject]@{
            ServiceInstalled    = $ServiceInstalled
            StartType           = if ($ServiceInstalled) { $StartType }
            Status              = if ($ServiceInstalled) { $Status }
            FirewallRule        = $FirewallRule
            FirewallRuleEnabled = $FirewallRule -and $FirewallRuleEnabled
            DefaultShell        = $DefaultShell
            RemoteAddress       = if ($FirewallRule) { $RemoteAddress } else { @() }
        }
    }
}

Describe 'Add-WindowsPowerShellModulePath' -Tag 'Light' {
    # On a PC whose PSModulePath was replaced, PowerShell 7 cannot find the
    # Windows modules (NetSecurity's Get-NetFirewallRule, Dism's
    # Add-WindowsCapability): "not recognized" / "Class not registered" (#611).
    BeforeEach { $script:saved = $env:PSModulePath }
    AfterEach { $env:PSModulePath = $script:saved }

    It 'adds the Windows PowerShell module folder when it is missing' {
        $env:PSModulePath = 'C:\Program Files\PowerShell\Modules'
        Add-WindowsPowerShellModulePath
        $env:PSModulePath -split ';' | Should -Contain (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules')
    }

    It 'adds it only once, however often it runs' {
        $env:PSModulePath = 'C:\Program Files\PowerShell\Modules'
        Add-WindowsPowerShellModulePath
        Add-WindowsPowerShellModulePath
        @($env:PSModulePath -split ';' | Where-Object { $_ -ieq (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\Modules') }).Count | Should -Be 1
    }
}

Describe 'ConvertTo-FirewallAddress' -Tag 'Light' {
    # Windows stores an IPv4 prefix as address/mask: the rule reads back
    # 100.64.0.0/255.192.0.0 after being given 100.64.0.0/10.
    It 'writes an IPv4 prefix the way the firewall reads it back' {
        ConvertTo-FirewallAddress '100.64.0.0/10' | Should -Be '100.64.0.0/255.192.0.0'
        ConvertTo-FirewallAddress '192.168.1.0/24' | Should -Be '192.168.1.0/255.255.255.0'
    }

    It 'leaves a single address, a keyword and an IPv6 prefix as they are' {
        ConvertTo-FirewallAddress '10.1.2.3' | Should -Be '10.1.2.3'
        ConvertTo-FirewallAddress '10.1.2.3/32' | Should -Be '10.1.2.3'
        ConvertTo-FirewallAddress 'LocalSubnet' | Should -Be 'LocalSubnet'
        ConvertTo-FirewallAddress 'fd7a:115c:a1e0::/48' | Should -Be 'fd7a:115c:a1e0::/48'
    }
}

Describe 'Get-OpenSSHServerState' -Tag 'Light' {
    BeforeAll {
        # The real NetSecurity enum, not a string: its False is a non-zero
        # value, so [bool]$rule.Enabled is $true for a DISABLED rule.
        Import-Module NetSecurity
        $script:EnabledType = [Microsoft.PowerShell.Cmdletization.GeneratedTypes.NetSecurity.Enabled]
    }

    It 'reads a running, automatic sshd, an enabled rule and the default shell' {
        Mock Get-Service { [pscustomobject]@{ StartType = [System.ServiceProcess.ServiceStartMode]::Automatic; Status = 'Running' } }
        Mock Get-NetFirewallRule { [pscustomobject]@{ Enabled = $script:EnabledType::True } }
        Mock Get-FirewallRuleRemoteAddress { '100.64.0.0/255.192.0.0' }
        Mock Get-ItemProperty { [pscustomobject]@{ DefaultShell = $script:Pwsh } }

        $state = Get-OpenSSHServerState
        $state.ServiceInstalled | Should -BeTrue
        $state.StartType | Should -Be 'Automatic'
        $state.Status | Should -Be 'Running'
        $state.FirewallRule | Should -BeTrue
        $state.FirewallRuleEnabled | Should -BeTrue
        $state.DefaultShell | Should -Be $script:Pwsh
        $state.RemoteAddress | Should -Be @('100.64.0.0/255.192.0.0')
    }

    It 'reads a disabled firewall rule as disabled' {
        Mock Get-Service { $null }
        Mock Get-NetFirewallRule { [pscustomobject]@{ Enabled = $script:EnabledType::False } }
        Mock Get-FirewallRuleRemoteAddress { 'Any' }
        Mock Get-ItemProperty { $null }

        $state = Get-OpenSSHServerState
        $state.FirewallRule | Should -BeTrue
        $state.FirewallRuleEnabled | Should -BeFalse
    }

    It 'reads a machine with no sshd, no rule and no OpenSSH key as having nothing' {
        Mock Get-Service { $null }
        Mock Get-NetFirewallRule { $null }
        Mock Get-ItemProperty { $null }

        $state = Get-OpenSSHServerState
        $state.ServiceInstalled | Should -BeFalse
        $state.FirewallRule | Should -BeFalse
        $state.FirewallRuleEnabled | Should -BeFalse
        $state.DefaultShell | Should -BeNullOrEmpty
    }
}

Describe 'Get-SshServerShellPath' -Tag 'Light' {
    It 'returns the machine-wide pwsh when it exists' {
        $pwsh = Join-Path $TestDrive 'PowerShell\7\pwsh.exe'
        New-Item -ItemType File -Path $pwsh -Force | Out-Null
        Mock Get-SshServerShellCandidate { $pwsh }
        Get-SshServerShellPath | Should -Be $pwsh
    }

    It 'returns nothing when it does not, so sessions keep cmd.exe' {
        Mock Get-SshServerShellCandidate { Join-Path $TestDrive 'missing\pwsh.exe' }
        Get-SshServerShellPath | Should -BeNullOrEmpty
    }

    It 'points at PowerShell 7 under Program Files, never a Store or per-user copy' {
        Get-SshServerShellCandidate | Should -Be (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe')
    }
}

Describe 'Set-SshServerDefaultShell / Remove-SshServerDefaultShell' -Tag 'Light' {
    BeforeEach {
        Mock Test-Path { $false }
        Mock New-Item { }
        Mock New-ItemProperty { }
        Mock Remove-ItemProperty { }
    }

    It 'creates the OpenSSH key when missing and writes DefaultShell as a string' {
        Set-SshServerDefaultShell -Path $script:Pwsh
        Should -Invoke New-Item -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\OpenSSH' }
        Should -Invoke New-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $Path -eq 'HKLM:\SOFTWARE\OpenSSH' -and $Name -eq 'DefaultShell' -and $Value -eq $script:Pwsh -and $PropertyType -eq 'String'
        }
    }

    It 'removes only the DefaultShell value' {
        Remove-SshServerDefaultShell
        Should -Invoke Remove-ItemProperty -Times 1 -Exactly -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\OpenSSH' -and $Name -eq 'DefaultShell' }
    }
}

Describe 'Get-OpenSSHServerInstallChange' -Tag 'Light' {
    It 'asks for nothing when sshd runs automatically, port 22 is open and pwsh is the shell' {
        Get-OpenSSHServerInstallChange -State (New-TestState) -ShellPath $script:Pwsh | Should -BeNullOrEmpty
    }

    It 'adds the Windows feature first when there is no sshd service' {
        $state = New-TestState -ServiceInstalled $false -FirewallRule $false -DefaultShell ''
        $changes = @(Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh)
        $changes[0] | Should -Be 'Capability'
        # Service and firewall are re-read once the feature is in; only the
        # shell, which the feature does not touch, is planned now.
        $changes | Should -Not -Contain 'StartType'
        $changes | Should -Not -Contain 'FirewallRule'
        $changes | Should -Contain 'DefaultShell'
    }

    It 'sets automatic start, starts sshd, adds the firewall rule and sets the shell on a fresh feature' {
        $state = New-TestState -StartType 'Manual' -Status 'Stopped' -FirewallRule $false -DefaultShell ''
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh |
            Should -Be @('StartType', 'Start', 'FirewallRule', 'DefaultShell')
    }

    It 'turns a disabled sshd back on' {
        $state = New-TestState -StartType 'Disabled' -Status 'Stopped'
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh | Should -Be @('StartType', 'Start')
    }

    It 'accepts a delayed automatic start as automatic' {
        $state = New-TestState -StartType 'AutomaticDelayedStart'
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh | Should -BeNullOrEmpty
    }

    It 'enables a firewall rule that exists but is disabled, rather than adding a second one' {
        $state = New-TestState -FirewallRuleEnabled $false
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh | Should -Be @('FirewallEnable')
    }

    It 'leaves the shell alone when pwsh is not installed, so sessions use cmd.exe' {
        $state = New-TestState -DefaultShell ''
        Get-OpenSSHServerInstallChange -State $state -ShellPath $null | Should -BeNullOrEmpty
    }

    It 'limits the rule to the requested range when it accepts every address' {
        Get-OpenSSHServerInstallChange -State (New-TestState) -ShellPath $script:Pwsh -RemoteAddress '100.64.0.0/10' |
            Should -Be @('FirewallScope')
    }

    It 'asks for nothing when the rule already has the requested range, however it was written' {
        $state = New-TestState -RemoteAddress '100.64.0.0/255.192.0.0'
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh -RemoteAddress '100.64.0.0/10' | Should -BeNullOrEmpty
    }

    It 'keeps whatever range the rule has when no range is requested' {
        $state = New-TestState -RemoteAddress '100.64.0.0/255.192.0.0'
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh | Should -BeNullOrEmpty
    }

    It 'adds a missing rule with the requested range, with no separate range change' {
        $state = New-TestState -FirewallRule $false
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh -RemoteAddress '100.64.0.0/10' | Should -Be @('FirewallRule')
    }

    It 'compares the shell path case-insensitively' {
        $state = New-TestState -DefaultShell $script:Pwsh.ToUpperInvariant()
        Get-OpenSSHServerInstallChange -State $state -ShellPath $script:Pwsh | Should -BeNullOrEmpty
    }
}

Describe 'Install-OpenSSHServer' -Tag 'Light' {
    BeforeEach {
        Mock Get-SshServerShellPath { $script:Pwsh }
        Mock Invoke-DismAddCapability { 0 }
        Mock Add-WindowsPowerShellModulePath { }
        Mock Set-Service { }
        Mock Set-NetFirewallRule { }
        Mock Start-Service { }
        Mock New-NetFirewallRule { }
        Mock Enable-NetFirewallRule { }
        Mock Set-SshServerDefaultShell { }
        Mock Write-Host { }
    }

    It 'changes nothing, and needs no elevation, on a machine that is already set up' {
        Mock Get-OpenSSHServerState { New-TestState }
        Mock Test-IsElevated { $false }
        { Install-OpenSSHServer } | Should -Not -Throw
        Should -Invoke Invoke-DismAddCapability -Times 0 -Exactly
        Should -Invoke Set-Service -Times 0 -Exactly
        Should -Invoke Start-Service -Times 0 -Exactly
        Should -Invoke New-NetFirewallRule -Times 0 -Exactly
        Should -Invoke Set-SshServerDefaultShell -Times 0 -Exactly
    }

    It 'refuses to run unelevated when something must change, naming the change and the fix' {
        Mock Get-OpenSSHServerState { New-TestState -Status 'Stopped' }
        Mock Test-IsElevated { $false }
        { Install-OpenSSHServer } | Should -Throw -ExpectedMessage '*start the sshd service*elevated*sudo scoop install MarkMichaelis/OpenSSHServer*'
        Should -Invoke Start-Service -Times 0 -Exactly
    }

    It 'adds the feature, then sets up what the fresh feature left: start type, service and shell' {
        $script:probe = 0
        Mock Get-OpenSSHServerState {
            $script:probe++
            if ($script:probe -eq 1) { New-TestState -ServiceInstalled $false -FirewallRule $false -DefaultShell '' }
            # The feature creates the service (manual, stopped) and its own
            # firewall rule.
            else { New-TestState -StartType 'Manual' -Status 'Stopped' -DefaultShell '' }
        }
        Mock Test-IsElevated { $true }

        Install-OpenSSHServer

        Should -Invoke Invoke-DismAddCapability -Times 1 -Exactly -ParameterFilter { $Name -eq 'OpenSSH.Server~~~~0.0.1.0' }
        Should -Invoke Set-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'sshd' -and $StartupType -eq 'Automatic' }
        Should -Invoke Start-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'sshd' }
        # The feature's own rule exists after the re-read: no second rule.
        Should -Invoke New-NetFirewallRule -Times 0 -Exactly
        Should -Invoke Set-SshServerDefaultShell -Times 1 -Exactly -ParameterFilter { $Path -eq $script:Pwsh }
    }

    It 'fails, so scoop does not record it as installed, when the feature leaves no sshd service' {
        Mock Get-OpenSSHServerState { New-TestState -ServiceInstalled $false -FirewallRule $false }
        Mock Test-IsElevated { $true }
        Mock Invoke-DismAddCapability { 3010 }
        { Install-OpenSSHServer } | Should -Throw -ExpectedMessage '*restart*install*again*'
        Should -Invoke Start-Service -Times 0 -Exactly
    }

    It 'treats dism exit code 3010 (added, restart pending) as success' {
        $script:probe = 0
        Mock Get-OpenSSHServerState {
            $script:probe++
            if ($script:probe -eq 1) { New-TestState -ServiceInstalled $false -FirewallRule $false }
            else { New-TestState }
        }
        Mock Test-IsElevated { $true }
        Mock Invoke-DismAddCapability { 3010 }
        { Install-OpenSSHServer } | Should -Not -Throw
    }

    It 'fails, naming the dism exit code, when the feature cannot be added' {
        Mock Get-OpenSSHServerState { New-TestState -ServiceInstalled $false -FirewallRule $false }
        Mock Test-IsElevated { $true }
        Mock Invoke-DismAddCapability { 87 }
        { Install-OpenSSHServer } | Should -Throw -ExpectedMessage '*dism*87*'
        Should -Invoke Start-Service -Times 0 -Exactly
    }

    It 'loads the Windows PowerShell modules before reading the firewall' {
        Mock Get-OpenSSHServerState { New-TestState }
        Mock Test-IsElevated { $false }
        Install-OpenSSHServer
        Should -Invoke Add-WindowsPowerShellModulePath -Times 1 -Exactly
    }

    It 'limits an existing rule to the requested range' {
        Mock Get-OpenSSHServerState { New-TestState }
        Mock Test-IsElevated { $true }

        Install-OpenSSHServer -RemoteAddress '100.64.0.0/10'

        Should -Invoke Set-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'OpenSSH-Server-In-TCP' -and (@($RemoteAddress) -join ',') -eq '100.64.0.0/10'
        }
    }

    It 'adds a missing rule already limited to the requested range' {
        Mock Get-OpenSSHServerState { New-TestState -FirewallRule $false }
        Mock Test-IsElevated { $true }

        Install-OpenSSHServer -RemoteAddress '100.64.0.0/10'

        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter { (@($RemoteAddress) -join ',') -eq '100.64.0.0/10' }
        Should -Invoke Set-NetFirewallRule -Times 0 -Exactly
    }

    It 'opens inbound TCP 22 when the firewall rule is missing' {
        Mock Get-OpenSSHServerState { New-TestState -FirewallRule $false }
        Mock Test-IsElevated { $true }

        Install-OpenSSHServer

        Should -Invoke New-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'OpenSSH-Server-In-TCP' -and $Direction -eq 'Inbound' -and $Protocol -eq 'TCP' -and
            $LocalPort -eq 22 -and $Action -eq 'Allow' -and $Enabled -eq 'True'
        }
    }

    It 'writes no DefaultShell when pwsh is not installed' {
        Mock Get-SshServerShellPath { $null }
        Mock Get-OpenSSHServerState { New-TestState -Status 'Stopped' -DefaultShell '' }
        Mock Test-IsElevated { $true }

        Install-OpenSSHServer

        Should -Invoke Start-Service -Times 1 -Exactly
        Should -Invoke Set-SshServerDefaultShell -Times 0 -Exactly
    }

    It 'enables the existing firewall rule when it is disabled' {
        Mock Get-OpenSSHServerState { New-TestState -FirewallRuleEnabled $false }
        Mock Test-IsElevated { $true }

        Install-OpenSSHServer

        Should -Invoke Enable-NetFirewallRule -Times 1 -Exactly -ParameterFilter { $Name -eq 'OpenSSH-Server-In-TCP' }
        Should -Invoke New-NetFirewallRule -Times 0 -Exactly
    }
}

Describe 'Get-OpenSSHServerUninstallChange' -Tag 'Light' {
    It 'closes the firewall rule, disables sshd and removes the shell it set, and stops sshd last' {
        # Stopping sshd can end the SSH session an uninstall runs in, so
        # everything that keeps port 22 shut across a reboot comes first.
        Get-OpenSSHServerUninstallChange -State (New-TestState) -ShellPath $script:Pwsh |
            Should -Be @('FirewallDisable', 'Disable', 'RemoveDefaultShell', 'Stop')
    }

    It 'asks for nothing when there is no sshd and no rule' {
        $state = New-TestState -ServiceInstalled $false -FirewallRule $false -DefaultShell ''
        Get-OpenSSHServerUninstallChange -State $state -ShellPath $script:Pwsh | Should -BeNullOrEmpty
    }

    It 'asks for nothing a second time, once sshd is stopped and disabled and the rule is off' {
        $state = New-TestState -StartType 'Disabled' -Status 'Stopped' -FirewallRuleEnabled $false -DefaultShell ''
        Get-OpenSSHServerUninstallChange -State $state -ShellPath $script:Pwsh | Should -BeNullOrEmpty
    }

    It 'keeps a default shell this package did not set' {
        $state = New-TestState -DefaultShell 'C:\Program Files\Git\bin\bash.exe'
        Get-OpenSSHServerUninstallChange -State $state -ShellPath $script:Pwsh | Should -Not -Contain 'RemoveDefaultShell'
    }
}

Describe 'Uninstall-OpenSSHServer' -Tag 'Light' {
    BeforeEach {
        Mock Get-SshServerShellCandidate { $script:Pwsh }
        Mock Stop-Service { }
        Mock Set-Service { }
        Mock Disable-NetFirewallRule { }
        Mock Remove-SshServerDefaultShell { }
        Mock Add-WindowsPowerShellModulePath { }
        Mock Write-Host { }
    }

    It 'closes port 22: stops sshd, disables it and the firewall rule, and removes the shell' {
        Mock Get-OpenSSHServerState { New-TestState }
        Mock Test-IsElevated { $true }

        Uninstall-OpenSSHServer

        Should -Invoke Stop-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'sshd' }
        Should -Invoke Set-Service -Times 1 -Exactly -ParameterFilter { $Name -eq 'sshd' -and $StartupType -eq 'Disabled' }
        Should -Invoke Disable-NetFirewallRule -Times 1 -Exactly -ParameterFilter { $Name -eq 'OpenSSH-Server-In-TCP' }
        Should -Invoke Remove-SshServerDefaultShell -Times 1 -Exactly
    }

    It 'stops sshd only after the firewall rule and the start type are shut' {
        $script:calls = [System.Collections.Generic.List[string]]::new()
        Mock Disable-NetFirewallRule { $script:calls.Add('FirewallDisable') }
        Mock Set-Service { $script:calls.Add('Disable') }
        Mock Remove-SshServerDefaultShell { $script:calls.Add('RemoveDefaultShell') }
        Mock Stop-Service { $script:calls.Add('Stop') }
        Mock Get-OpenSSHServerState { New-TestState }
        Mock Test-IsElevated { $true }

        Uninstall-OpenSSHServer

        $script:calls[-1] | Should -Be 'Stop'
        $script:calls.IndexOf('Stop') | Should -BeGreaterThan $script:calls.IndexOf('FirewallDisable')
        $script:calls.IndexOf('Stop') | Should -BeGreaterThan $script:calls.IndexOf('Disable')
    }

    It 'is a no-op, needing no elevation, when nothing is left to undo' {
        Mock Get-OpenSSHServerState { New-TestState -ServiceInstalled $false -FirewallRule $false -DefaultShell '' }
        Mock Test-IsElevated { $false }
        { Uninstall-OpenSSHServer } | Should -Not -Throw
        Should -Invoke Stop-Service -Times 0 -Exactly
    }

    It 'refuses to run unelevated when sshd is still running, naming the fix' {
        Mock Get-OpenSSHServerState { New-TestState }
        Mock Test-IsElevated { $false }
        { Uninstall-OpenSSHServer } | Should -Throw -ExpectedMessage '*elevated*sudo scoop uninstall OpenSSHServer*'
        Should -Invoke Stop-Service -Times 0 -Exactly
    }
}

Describe 'OpenSSHServer manifest' -Tag 'Light' {
    BeforeAll {
        $script:manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'OpenSSHServer.json') | ConvertFrom-Json
    }

    It 'ships the script it runs' {
        @($script:manifest.url) | Should -Contain 'https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/bucket/os/OpenSSHServer.ps1'
        ($script:manifest.installer.script -join "`n") | Should -Match ([regex]::Escape('OpenSSHServer.ps1'))
    }

    It 'tells a work (Entra) account that key sign-in will not work for it (#611)' {
        ($script:manifest.notes -join "`n") | Should -Match 'Win32-OpenSSH#1787|Win32-OpenSSH/issues/1787'
        $script:manifest.description | Should -Match 'work'
    }

    It 'uninstalls by closing the server, but not while scoop is updating it (#401)' {
        $uninstaller = $script:manifest.uninstaller.script -join "`n"
        $uninstaller | Should -Match ([regex]::Escape('OpenSSHServer.ps1" -Uninstall'))
        # An update runs the uninstaller before the installer; stopping sshd
        # there would cut off an update run over SSH.
        $uninstaller | Should -Match 'update_app'
        $uninstaller.IndexOf('update_app') | Should -BeLessThan $uninstaller.IndexOf('-Uninstall')
    }
}
