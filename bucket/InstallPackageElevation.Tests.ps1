#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Install-Package elevates only the admin steps (#630).

.DESCRIPTION
    From an elevated window nothing changes. From a normal window the plan is
    split: admin packages (scoop/winget machine scope, choco, bare manifests)
    go to one elevated child first; the rest install in place. A session that
    cannot show the Windows prompt (non-interactive, SSH) stops before
    installing anything.
#>

BeforeAll {
    $script:repoRoot = Split-Path -Parent $PSScriptRoot
    $script:psd1 = Join-Path $script:repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $script:psd1 -Force

    # One bundle with machine-scope, user-scope and custom packages. 'userTool'
    # depends on 'machineApp', and 'machineApp' depends on 'helper' (custom), so
    # both cross-batch dependency directions are covered.
    $script:tmpBucket = Join-Path ([System.IO.Path]::GetTempPath()) "ScoopBucket-elev-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory -Path $script:tmpBucket | Out-Null
    $escapedPsd1 = $script:psd1 -replace "'", "''"
    Set-Content -LiteralPath (Join-Path $script:tmpBucket 'MixBundle.ps1') -Encoding UTF8 -Value @"
Import-Module '$escapedPsd1' -Force

`$Packages = [Package[]]@(
    [Package]@{ Name = 'helper';     Installer = 'custom'; CustomInstallScript = { } }
    [Package]@{ Name = 'machineApp'; Installer = 'winget'; Id = 'Test.MachineApp'; DependsOn = @('helper') }
    [Package]@{ Name = 'userApp';    Installer = 'winget'; Id = 'Test.UserApp'; Scope = 'user' }
    [Package]@{ Name = 'userTool';   Installer = 'npmGlobal'; Id = 'user-tool'; DependsOn = @('machineApp') }
    [Package]@{ Name = 'storeApp';   Installer = 'winget'; Id = '9NTEST'; Source = 'msstore' }
)

Invoke-PackageInstall -Packages `$Packages -Bundle 'MixBundle'
"@
}

AfterAll {
    if ($script:tmpBucket -and (Test-Path $script:tmpBucket)) {
        Remove-Item -LiteralPath $script:tmpBucket -Recurse -Force -ErrorAction Ignore
    }
}

Describe 'Test-PackageNeedsAdmin' -Tag 'Light', 'Module' {
    It 'is <Expected> for <Installer>/<Scope>/<Source>' -ForEach @(
        @{ Installer = 'scoop';      Scope = 'global'; Source = '';        Expected = $true }
        @{ Installer = 'scoop';      Scope = 'user';   Source = '';        Expected = $false }
        @{ Installer = 'winget';     Scope = 'global'; Source = '';        Expected = $true }
        @{ Installer = 'winget';     Scope = 'machine'; Source = '';       Expected = $true }
        @{ Installer = 'winget';     Scope = 'user';   Source = '';        Expected = $false }
        @{ Installer = 'winget';     Scope = 'global'; Source = 'msstore'; Expected = $false }
        @{ Installer = 'choco';      Scope = 'user';   Source = '';        Expected = $true }
        @{ Installer = 'npmGlobal';  Scope = 'global'; Source = '';        Expected = $false }
        @{ Installer = 'dotnetTool'; Scope = 'global'; Source = '';        Expected = $false }
        @{ Installer = 'custom';     Scope = 'global'; Source = '';        Expected = $false }
    ) {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters $_ {
            Test-PackageNeedsAdmin -Package ([pscustomobject]@{ Installer = $Installer; Scope = $Scope; Source = $Source }) |
                Should -Be $Expected
        }
    }
}

Describe 'Install-Package elevation split' -Tag 'Light', 'Module' {

    BeforeEach {
        $script:calls = [System.Collections.Generic.List[object]]::new()
        $script:elevatedAdmin = $null
        Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -MockWith {
            $script:calls.Add([pscustomobject]@{ Names = @($Name); Skip = @($Skip) })
            foreach ($n in @($Name)) {
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n; Bundle = $Bundle }
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -MockWith {
            $script:elevatedAdmin = $Admin
            foreach ($n in @($Admin.Labels)) {
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n; Bundle = 'MixBundle' }
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -MockWith { 'Y' }
    }

    Context 'from an elevated window' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Get-ElevationContext -MockWith {
                [pscustomobject]@{ Elevated = $true; Interactive = $true; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' }
            }
        }

        It 'installs everything in place without asking or elevating' {
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -Times 1 -Exactly
        }
    }

    Context 'from a normal interactive window' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Get-ElevationContext -MockWith {
                [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
            }
        }

        It 'asks once and sends the admin packages, plus what they depend on, to the elevated batch' {
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 1 -Exactly
            @($script:elevatedAdmin.Entries[0].Names) | Should -Be @('helper', 'machineApp')
        }

        It 'installs the remaining packages here, skipping the elevated ones' {
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            $script:calls.Count | Should -Be 1
            @($script:calls[0].Names) | Sort-Object | Should -Be @('storeApp', 'userApp', 'userTool')
            @($script:calls[0].Skip) | Should -Contain 'machineApp'
            @($script:calls[0].Skip) | Should -Contain 'helper'
        }

        It 'elevates before installing the user packages' {
            $script:order = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -MockWith { $script:order.Add('admin') }
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -MockWith { $script:order.Add('user') }
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket
            @($script:order) | Should -Be @('admin', 'user')
        }

        It 'reports both batches in one result set' {
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged)
            @($result.Name) | Sort-Object | Should -Be @('helper', 'machineApp', 'storeApp', 'userApp', 'userTool')
        }

        It 'does not ask when nothing needs admin' {
            $null = Install-Package -Name 'userApp' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
        }

        It 'skips the admin packages when the answer is S' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -MockWith { 'S' }
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged)
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
            @($result | Where-Object Status -eq 'Skipped' | ForEach-Object Name) | Sort-Object | Should -Be @('helper', 'machineApp')
            @($script:calls[0].Names) | Sort-Object | Should -Be @('storeApp', 'userApp', 'userTool')
        }

        It 'installs nothing when the answer is N' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -MockWith { 'N' }
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -Times 0 -Exactly
        }

        It 'reports a failed elevated package as an error' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -MockWith {
                [PackageResult]@{ Operation = 'Install'; Status = 'Failed'; Name = 'machineApp'; Reason = 'the Windows admin prompt was cancelled' }
            }
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket `
                -ErrorAction SilentlyContinue -ErrorVariable errs -WarningAction SilentlyContinue
            @($errs | Where-Object { $_.FullyQualifiedErrorId -like 'PackageInstallFailed*' }).Count | Should -BeGreaterThan 0
        }

        It 'only lists the admin packages under -DryRun, without asking or elevating' {
            $null = Install-Package -Name 'MixBundle' -DryRun -SkipCompletion -BucketPath $script:tmpBucket -InformationVariable info
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
            ($info | Out-String) | Should -Match 'need admin.*machineApp'
        }
    }

    Context 'when the session cannot show the Windows prompt' {
        It 'stops before installing anything when not interactive, naming the fix' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Get-ElevationContext -MockWith {
                [pscustomobject]@{ Elevated = $false; Interactive = $false; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' }
            }
            { Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket } |
                Should -Throw -ExpectedMessage '*need admin*elevated shell*Nothing was installed*'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 0 -Exactly
        }

        It 'stops before installing anything over SSH, pointing at sudo' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Get-ElevationContext -MockWith {
                [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $true; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
            }
            { Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket } |
                Should -Throw -ExpectedMessage '*SSH*sudo*Nothing was installed*'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -Times 0 -Exactly
        }
    }
}

Describe 'Invoke-ElevatedInstallBatch' -Tag 'Light', 'Module' {
    It 'runs through inline sudo when it is on, and turns a cancelled prompt into Failed rows' {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-ElevatedProcess -MockWith { $script:usedSudo = [bool]$UseSudo; 1223 }
            Mock Enable-InlineSudo -MockWith { $false }
            $ctx = [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
            $admin = [pscustomobject]@{ Entries = @(); First = @(); Manifests = @('OpenSSHServer'); Labels = @('OpenSSHServer') }
            $rows = @(Invoke-ElevatedInstallBatch -Context $ctx -Admin $admin)
            $script:usedSudo | Should -BeTrue
            Should -Invoke Enable-InlineSudo -Times 0 -Exactly
            $rows.Count | Should -Be 1
            $rows[0].Status | Should -Be 'Failed'
            $rows[0].Reason | Should -Match 'cancelled'
        }
    }

    It 'offers to turn sudo on when it is off, and uses an admin window when declined' {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-ElevatedProcess -MockWith { $script:usedSudo = [bool]$UseSudo; 0 }
            Mock Enable-InlineSudo -MockWith { $false }
            $ctx = [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = 'sudo.exe'; SudoMode = 0; PwshPath = 'pwsh' }
            $admin = [pscustomobject]@{ Entries = @(); First = @(); Manifests = @('OpenSSHServer'); Labels = @('OpenSSHServer') }
            $null = @(Invoke-ElevatedInstallBatch -Context $ctx -Admin $admin)
            Should -Invoke Enable-InlineSudo -Times 1 -Exactly
            $script:usedSudo | Should -BeFalse
        }
    }

    It 'goes straight to an admin window when sudo is missing' {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-ElevatedProcess -MockWith { $script:usedSudo = [bool]$UseSudo; 0 }
            Mock Enable-InlineSudo -MockWith { $true }
            $ctx = [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' }
            $admin = [pscustomobject]@{ Entries = @(); First = @(); Manifests = @('OpenSSHServer'); Labels = @('OpenSSHServer') }
            $null = @(Invoke-ElevatedInstallBatch -Context $ctx -Admin $admin)
            Should -Invoke Enable-InlineSudo -Times 0 -Exactly
            $script:usedSudo | Should -BeFalse
        }
    }

    It 'returns the elevated child''s results as PackageResult rows' {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-ElevatedProcess -MockWith {
                # Stand in for the child: find the result path in the command and write it.
                $cmd = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($EncodedCommand))
                $resultPath = [regex]::Matches($cmd, "'([^']+result\.xml)'")[0].Groups[1].Value
                @([pscustomobject]@{ Operation = 'Install'; Status = 'Installed'; Name = 'OpenSSHServer'; Installer = 'scoop'; Scope = ''; Id = ''; Bundle = '(manifest)'; VersionFrom = ''; VersionTo = '1.0'; Reason = '' }) |
                    Export-Clixml -LiteralPath $resultPath
                0
            }
            $ctx = [pscustomobject]@{ Elevated = $false; Interactive = $true; Ssh = $false; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
            $admin = [pscustomobject]@{ Entries = @(); First = @(); Manifests = @('OpenSSHServer'); Labels = @('OpenSSHServer') }
            $rows = @(Invoke-ElevatedInstallBatch -Context $ctx -Admin $admin)
            $rows.Count | Should -Be 1
            $rows[0].GetType().Name | Should -Be 'PackageResult'
            $rows[0].Status | Should -Be 'Installed'
        }
    }
}
