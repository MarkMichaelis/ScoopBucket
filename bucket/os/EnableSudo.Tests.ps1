#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for bucket/os/EnableSudo.ps1 (#590): the OS Base package that turns
    on Windows sudo in inline mode.

.DESCRIPTION
    Light tests never touch the machine: the sudo.exe probe, the registry
    read, the elevation check and `sudo config` are all mocked.

    The script gates its main orchestration on
    $MyInvocation.InvocationName -ne '.', so dot-sourcing only defines the
    functions.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot 'EnableSudo.ps1')
    $script:Sudo = 'C:\Windows\System32\sudo.exe'
}

Describe 'Get-SudoMode' -Tag 'Light' {
    It 'reads the Enabled value' {
        Mock Get-ItemProperty { [pscustomobject]@{ Enabled = 3 } }
        Get-SudoMode | Should -Be 3
        Should -Invoke Get-ItemProperty -ParameterFilter { $Path -eq 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' -and $Name -eq 'Enabled' }
    }

    It 'reads a missing setting as disabled, as sudo.exe does' {
        Mock Get-ItemProperty { $null }
        Get-SudoMode | Should -Be 0
    }
}

Describe 'Get-SudoPath' -Tag 'Light' {
    It 'returns sudo.exe under System32 when Windows ships it' {
        Mock Test-Path { $true }
        Get-SudoPath | Should -Be (Join-Path $env:SystemRoot 'System32\sudo.exe')
    }

    It 'returns nothing on a Windows build without it' {
        Mock Test-Path { $false }
        Get-SudoPath | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-SudoConfig' -Tag 'Light' {
    It 'runs sudo with "config --enable" and the mode, and leaves its exit code in $LASTEXITCODE' {
        $stub = Join-Path $TestDrive 'sudo.cmd'
        $log = Join-Path $TestDrive 'args.txt'
        Set-Content -LiteralPath $stub -Value "@echo %*> `"$log`"`r`n@exit /b 7"

        Invoke-SudoConfig -Path $stub -Mode 'normal'

        $LASTEXITCODE | Should -Be 7
        (Get-Content -LiteralPath $log).Trim() | Should -Be 'config --enable normal'
    }
}

Describe 'Install-EnableSudo' -Tag 'Light' {
    BeforeEach {
        Mock Get-SudoPath { $script:Sudo }
        Mock Invoke-SudoConfig { $global:LASTEXITCODE = 0 }
        Mock Write-Host { }
    }

    It 'changes nothing, and needs no elevation, when sudo is already inline' {
        Mock Get-SudoMode { 3 }
        Mock Test-IsElevated { $false }
        { Install-EnableSudo } | Should -Not -Throw
        Should -Invoke Invoke-SudoConfig -Times 0 -Exactly
    }

    It 'turns sudo on inline when it is disabled' {
        $script:reads = 0
        Mock Get-SudoMode { $script:reads++; if ($script:reads -eq 1) { 0 } else { 3 } }
        Mock Test-IsElevated { $true }

        Install-EnableSudo

        Should -Invoke Invoke-SudoConfig -Times 1 -Exactly -ParameterFilter { $Path -eq $script:Sudo -and $Mode -eq 'normal' }
    }

    It 'keeps a mode chosen on purpose (<Mode>), even unelevated' -ForEach @(@{ Mode = 1 }, @{ Mode = 2 }) {
        Mock Get-SudoMode { $Mode }
        Mock Test-IsElevated { $false }
        { Install-EnableSudo } | Should -Not -Throw
        Should -Invoke Invoke-SudoConfig -Times 0 -Exactly
        Should -Invoke Write-Host -ParameterFilter { "$Object" -match "already on \(mode $Mode\)" }
    }

    It 'refuses to run unelevated, pointing at an administrator window rather than sudo' {
        Mock Get-SudoMode { 0 }
        Mock Test-IsElevated { $false }
        { Install-EnableSudo } | Should -Throw -ExpectedMessage '*nothing was changed*Run as administrator*scoop install MarkMichaelis/EnableSudo*'
        Should -Invoke Invoke-SudoConfig -Times 0 -Exactly
    }

    It 'fails, so scoop does not record it as installed, when sudo config fails (e.g. a policy caps the mode)' {
        Mock Get-SudoMode { 0 }
        Mock Test-IsElevated { $true }
        Mock Invoke-SudoConfig { $global:LASTEXITCODE = -1 }
        { Install-EnableSudo } | Should -Throw -ExpectedMessage '*sudo config --enable normal*'
    }

    It 'fails when sudo config reports success but the setting is not inline' {
        Mock Get-SudoMode { 0 }
        Mock Test-IsElevated { $true }
        { Install-EnableSudo } | Should -Throw -ExpectedMessage '*still*'
    }

    It 'skips, without failing the bundle, on a Windows build without sudo' {
        Mock Get-SudoPath { $null }
        Mock Get-SudoMode { 0 }
        Mock Test-IsElevated { $false }
        { Install-EnableSudo } | Should -Not -Throw
        Should -Invoke Invoke-SudoConfig -Times 0 -Exactly
        Should -Invoke Write-Host -ParameterFilter { "$Object" -match '24H2' }
    }
}

Describe 'EnableSudo manifest' -Tag 'Light' {
    BeforeAll {
        $script:manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'EnableSudo.json') | ConvertFrom-Json
    }

    It 'ships the script it runs' {
        @($script:manifest.url) | Should -Contain 'https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/bucket/os/EnableSudo.ps1'
        ($script:manifest.installer.script -join "`n") | Should -Match ([regex]::Escape('EnableSudo.ps1'))
    }
}

Describe 'OSBasePackages: EnableSudo' -Tag 'Light', 'Bundle' {
    BeforeAll {
        $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
        if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }
        $script:package = Get-Package -BucketPath (Split-Path $PSScriptRoot) -Name 'EnableSudo'
    }

    It 'is declared once, in OS Base, from this bucket' {
        @($script:package | Where-Object { $_ }).Count | Should -Be 1
        $script:package.Bundle | Should -Be 'OSBasePackages'
        $script:package.Installer | Should -Be 'scoop'
        $script:package.Id | Should -Be 'MarkMichaelis/EnableSudo'
    }

    It 'installs by default (owner, #590)' {
        $script:package.Default | Should -BeTrue
    }
}
