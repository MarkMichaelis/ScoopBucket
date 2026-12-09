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
            @($result | Where-Object Status -eq 'Skipped' | ForEach-Object Name) | Sort-Object | Should -Be @('helper', 'machineApp', 'userTool')
            @($script:calls[0].Names) | Sort-Object | Should -Be @('storeApp', 'userApp')
        }

        It 'skips the user packages that depend on an admin package that failed' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -MockWith {
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = 'helper' }
                [PackageResult]@{ Operation = 'Install'; Status = 'Failed'; Name = 'machineApp'; Reason = 'cancelled' }
            }
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged `
                    -ErrorAction SilentlyContinue -WarningAction SilentlyContinue)
            ($result | Where-Object Name -eq 'userTool').Status | Should -Be 'Skipped'
            @($script:calls[0].Names) | Sort-Object | Should -Be @('storeApp', 'userApp')
            @($script:calls[0].Skip) | Should -Contain 'userTool'
        }

        It 'runs a bundle once when it is named in full and one of its packages is named too' {
            $null = Install-Package -Name 'MixBundle', 'userApp' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            $script:calls.Count | Should -Be 1
            @($script:elevatedAdmin.Entries).Count | Should -Be 1
            @($script:elevatedAdmin.Labels) | Sort-Object | Should -Be @('helper', 'machineApp')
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

        It 'still installs the rest and returns the failed row when no -ErrorAction is given' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -MockWith {
                [PackageResult]@{ Operation = 'Install'; Status = 'Failed'; Name = 'helper'; Reason = 'boom' }
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = 'machineApp' }
            }
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged 2>$null 3>$null)
            ($result | Where-Object Name -eq 'helper').Status | Should -Be 'Failed'
            $script:calls.Count | Should -Be 1 -Because 'a failed elevated package must not stop the user batch'
        }

        It 'only lists the admin packages under -DryRun, without asking or elevating' {
            $null = Install-Package -Name 'MixBundle' -DryRun -SkipCompletion -BucketPath $script:tmpBucket -InformationVariable info
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
            ($info | Out-String) | Should -Match 'need admin.*machineApp'
        }
    }

    Context 'from a window elevated as another account' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Get-ElevationContext -MockWith {
                [pscustomobject]@{ Elevated = $true; Interactive = $true; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh'
                    CurrentUser = 'PC\admin'; SignedInUser = 'PC\anthe'; OtherAccount = $true }
            }
            $script:handoff = $null
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-SignedInUserInstallBatch -MockWith {
                $script:handoff = $Batch
                foreach ($n in @($Batch.Labels)) {
                    [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n; Bundle = 'MixBundle' }
                }
            }
        }

        It 'installs the admin packages here and hands the per-user ones to the signed-in user, without asking' {
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged)
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Read-Host -Times 0 -Exactly
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-ElevatedInstallBatch -Times 0 -Exactly
            $script:calls.Count | Should -Be 1
            @($script:calls[0].Names) | Sort-Object | Should -Be @('helper', 'machineApp')
            @($script:handoff.Labels) | Sort-Object | Should -Be @('storeApp', 'userApp', 'userTool')
            @($result.Name) | Sort-Object | Should -Be @('helper', 'machineApp', 'storeApp', 'userApp', 'userTool')
        }

        It 'installs the admin packages before handing off the per-user ones' {
            $script:order = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -MockWith { $script:order.Add('admin') }
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-SignedInUserInstallBatch -MockWith { $script:order.Add('user') }
            $null = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket
            @($script:order) | Should -Be @('admin', 'user')
        }

        It 'skips the per-user packages that depend on an admin package that failed' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-PackageInstall -MockWith {
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = 'helper'; Bundle = $Bundle }
                [PackageResult]@{ Operation = 'Install'; Status = 'Failed'; Name = 'machineApp'; Bundle = $Bundle; Reason = 'boom' }
            }
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged `
                    -ErrorAction SilentlyContinue -WarningAction SilentlyContinue)
            ($result | Where-Object Name -eq 'userTool').Status | Should -Be 'Skipped'
            @($script:handoff.Labels) | Sort-Object | Should -Be @('storeApp', 'userApp')
        }

        It 'reports a failed hand-off row as an error and keeps the other rows' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-SignedInUserInstallBatch -MockWith {
                [PackageResult]@{ Operation = 'Install'; Status = 'Failed'; Name = 'userApp'; Reason = 'did not finish' }
            }
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged `
                    -ErrorAction SilentlyContinue -ErrorVariable errs -WarningAction SilentlyContinue)
            ($result | Where-Object Name -eq 'userApp').Status | Should -Be 'Failed'
            @($errs | Where-Object { $_.FullyQualifiedErrorId -like 'PackageInstallFailed*' }).Count | Should -BeGreaterThan 0
        }

        It 'keeps the admin rows and reports the per-user packages as failed when the hand-off throws' {
            Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-SignedInUserInstallBatch -MockWith { throw 'no task scheduler' }
            $result = @(Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged `
                    -ErrorAction SilentlyContinue -ErrorVariable errs -WarningAction SilentlyContinue)
            @($result | Where-Object Status -eq 'Installed' | ForEach-Object { $_.Name }) | Sort-Object | Should -Be @('helper', 'machineApp')
            @($result | Where-Object Status -eq 'Failed' | ForEach-Object { $_.Name }) | Sort-Object | Should -Be @('storeApp', 'userApp', 'userTool')
            ($result | Where-Object Name -eq 'userApp').Reason | Should -Match 'no task scheduler'
        }

        It 'still reports a bundle whose file is gone, next to the hand-off' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
            Mock -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker { }
            Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
                $mix = Join-Path $script:tmpBucket 'MixBundle.ps1'
                $gone = Join-Path $TestDrive 'gone\RootC.ps1'
                [pscustomobject]@{
                    ByBundle  = @{
                        $mix  = [pscustomobject]@{ BundlePath = $mix; Bundle = 'MixBundle'; Names = @('machineApp', 'userApp'); Skip = @() }
                        $gone = [pscustomobject]@{ BundlePath = $gone; Bundle = 'RootC'; Names = @('app'); Skip = @() }
                    }
                    Manifests = @()
                }
            }
            $result = @(Install-Package -SkipCompletion -IncludeUnchanged -BucketPath $script:tmpBucket `
                    -ErrorAction SilentlyContinue -ErrorVariable errs -WarningAction SilentlyContinue)
            ($result | Where-Object Bundle -eq 'RootC').Status | Should -Be 'Failed'
            (($result | Where-Object Bundle -eq 'RootC').Reason + ' ' + ($errs -join ' ')) | Should -Match 'not found'
            @($script:handoff.Labels) | Should -Be @('userApp')
        }

        It 'does not hand off when nothing is per-user' {
            $null = Install-Package -Name 'machineApp' -SkipCompletion -BucketPath $script:tmpBucket -IncludeUnchanged
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-SignedInUserInstallBatch -Times 0 -Exactly
        }

        It 'only names the per-user packages under -WhatIf' {
            $out = Install-Package -Name 'MixBundle' -SkipCompletion -BucketPath $script:tmpBucket -WhatIf 6>&1 | Out-String
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket -CommandName Invoke-SignedInUserInstallBatch -Times 0 -Exactly
            $out | Should -Match 'PC\\anthe.*userApp'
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

Describe 'Split-InstallPlanByElevation' -Tag 'Light', 'Module' {
    It 'sends every bare manifest to the admin batch and keeps the run-first ones first' {
        InModuleScope MarkMichaelis.ScoopBucket {
            $split = Split-InstallPlanByElevation -Entry @() -Manifest @('Chocolatey', 'OpenSSHServer') -First @('Chocolatey')
            @($split.Admin.First) | Should -Be @('Chocolatey')
            @($split.Admin.Manifests) | Should -Be @('OpenSSHServer')
            @($split.Admin.Labels) | Sort-Object | Should -Be @('Chocolatey', 'OpenSSHServer')
            $split.Total | Should -Be 2
        }
    }
}

Describe 'Invoke-InstallSpec (the elevated child)' -Tag 'Light', 'Module' {
    It 'installs the run-first manifests, then the bundle entries, then the other manifests, and saves every row' {
        InModuleScope MarkMichaelis.ScoopBucket {
            $script:order = [System.Collections.Generic.List[string]]::new()
            Mock Install-Package -MockWith {
                $script:order.Add("manifest:$($Name -join ',')")
                'scoop says: installing'
                foreach ($n in $Name) { [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n } }
            }
            Mock Get-BundlePackageObjects -MockWith { [Package]@{ Name = 'choco-app'; Installer = 'choco'; Id = 'choco-app' } }
            Mock Invoke-PackageInstall -MockWith {
                $script:order.Add("bundle:$($Name -join ','):skip=$($Skip -join ',')")
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = 'choco-app'; Bundle = $Bundle }
            }
            $work = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $work | Out-Null
            try {
                [pscustomobject]@{
                    Entries = @([pscustomobject]@{ BundlePath = 'x.ps1'; Bundle = 'B'; Names = @('choco-app'); Skip = @('userThing') })
                    First = @('Chocolatey'); Manifests = @('OpenSSHServer')
                    BucketPath = $null; NoUpgrade = $false; SkipCompletion = $true
                } | Export-Clixml -LiteralPath (Join-Path $work 'spec.xml')
                Invoke-InstallSpec -SpecPath (Join-Path $work 'spec.xml') -ResultPath (Join-Path $work 'result.xml')
                @($script:order) | Should -Be @('manifest:Chocolatey', 'bundle:choco-app:skip=userThing', 'manifest:OpenSSHServer')
                $rows = @(Import-Clixml -LiteralPath (Join-Path $work 'result.xml'))
                @($rows.Name) | Should -Be @('Chocolatey', 'choco-app', 'OpenSSHServer') -Because 'engine output is shown, not saved as blank rows'
            } finally {
                Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore
            }
        }
    }
}

Describe 'Get-ElevationContext (another account)' -Tag 'Light', 'Module' {
    It 'is <Expected> when elevated=<Elevated>, ssh=<Ssh>, console=<Console>, signed in as <SignedIn>' -Skip:($IsWindows -eq $false) -ForEach @(
        @{ Elevated = $true;  Ssh = $false; Console = $true;  SignedIn = 'PC\someoneelse'; Expected = $true }
        @{ Elevated = $true;  Ssh = $false; Console = $true;  SignedIn = 'SELF';           Expected = $false }
        @{ Elevated = $true;  Ssh = $true;  Console = $true;  SignedIn = 'PC\someoneelse'; Expected = $false }
        @{ Elevated = $true;  Ssh = $false; Console = $false; SignedIn = 'PC\someoneelse'; Expected = $false }
        @{ Elevated = $false; Ssh = $false; Console = $true;  SignedIn = 'PC\someoneelse'; Expected = $false }
        @{ Elevated = $true;  Ssh = $false; Console = $true;  SignedIn = $null;            Expected = $false }
    ) {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters $_ {
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $who = if ($SignedIn -eq 'SELF') { $me.ToUpperInvariant() } else { $SignedIn }
            Mock Test-IsElevated -MockWith { $Elevated }
            Mock Test-ConsoleSession -MockWith { $Console }
            Mock Get-SignedInUser -MockWith { $who }
            $savedConn = $env:SSH_CONNECTION; $savedClient = $env:SSH_CLIENT
            try {
                $env:SSH_CONNECTION = if ($Ssh) { '1.2.3.4 5 6.7.8.9 22' } else { $null }
                $env:SSH_CLIENT = $null
                (Get-ElevationContext).OtherAccount | Should -Be $Expected
                if (-not ($Elevated -and -not $Ssh -and $Console)) {
                    Should -Invoke Get-SignedInUser -Times 0 -Exactly -Because 'the console query only runs where it can matter'
                }
            } finally {
                $env:SSH_CONNECTION = $savedConn; $env:SSH_CLIENT = $savedClient
            }
        }
    }
}

Describe 'Invoke-SignedInUserInstallBatch' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket -CommandName Get-HandoffRoot -MockWith { Join-Path $TestDrive 'handoff' }
    }

    It 'returns the child''s rows and passes the per-user entries in the spec' -Skip:($IsWindows -eq $false) {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-AsSignedInUser -MockWith {
                $cmd = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($EncodedCommand))
                $specPath = [regex]::Matches($cmd, "'([^']+spec\.xml)'")[0].Groups[1].Value
                $resultPath = [regex]::Matches($cmd, "'([^']+result\.xml)'")[0].Groups[1].Value
                $script:spec = Import-Clixml -LiteralPath $specPath
                $script:user = $User
                @([pscustomobject]@{ Operation = 'Install'; Status = 'Installed'; Name = 'userApp'; Installer = 'winget'; Scope = 'user'; Id = ''; Bundle = 'B'; VersionFrom = ''; VersionTo = '1.0'; Reason = '' }) |
                    Export-Clixml -LiteralPath $resultPath
                0
            }
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $ctx = [pscustomobject]@{ CurrentUser = 'PC\admin'; SignedInUser = $me; PwshPath = 'pwsh' }
            $batch = [pscustomobject]@{
                Entries = @([pscustomobject]@{ BundlePath = 'x.ps1'; Bundle = 'B'; Names = @('userApp'); Skip = @('machineApp'); Packages = @('big') })
                Labels = @('userApp')
            }
            $rows = @(Invoke-SignedInUserInstallBatch -Context $ctx -Batch $batch 6>$null)
            $script:user | Should -Be $me
            @($script:spec.Entries[0].Names) | Should -Be @('userApp')
            @($script:spec.Manifests).Count | Should -Be 0
            $script:spec.Entries[0].PSObject.Properties['Packages'] | Should -BeNullOrEmpty -Because 'the child reads the bundle itself'
            $rows.Count | Should -Be 1
            $rows[0].GetType().Name | Should -Be 'PackageResult'
            $rows[0].Status | Should -Be 'Installed'
        }
    }

    It 'turns a run that left no results into Failed rows' -Skip:($IsWindows -eq $false) {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-AsSignedInUser -MockWith { 1 }
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $ctx = [pscustomobject]@{ CurrentUser = 'PC\admin'; SignedInUser = $me; PwshPath = 'pwsh' }
            $batch = [pscustomobject]@{ Entries = @(); Labels = @('userApp', 'userTool') }
            $rows = @(Invoke-SignedInUserInstallBatch -Context $ctx -Batch $batch 6>$null)
            @($rows | Where-Object Status -eq 'Failed').Count | Should -Be 2
            $rows[0].Reason | Should -Match 'exit code 1'
        }
    }

    It 'shows a Task Scheduler HRESULT in hex' -Skip:($IsWindows -eq $false) {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-AsSignedInUser -MockWith { [long]2147942402 }
            $me = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
            $ctx = [pscustomobject]@{ CurrentUser = 'PC\admin'; SignedInUser = $me; PwshPath = 'pwsh' }
            $rows = @(Invoke-SignedInUserInstallBatch -Context $ctx -Batch ([pscustomobject]@{ Entries = @(); Labels = @('userApp') }) 6>$null)
            $rows[0].Reason | Should -Match '0x80070002'
        }
    }
}

Describe 'Get-ScheduledTaskRunStatus' -Tag 'Light', 'Module' {
    It '<Case>' -ForEach @(
        @{ Case = 'still running';                     State = 'Running'; Ran = $true;  Result = 267009;     Elapsed = 5;   TimedOut = $false; Done = $false; Exit = $null }
        @{ Case = 'finished with 0';                   State = 'Ready';   Ran = $true;  Result = 0;          Elapsed = 5;   TimedOut = $false; Done = $true;  Exit = 0 }
        @{ Case = 'finished with an HRESULT';          State = 'Ready';   Ran = $true;  Result = 2147942402; Elapsed = 5;   TimedOut = $false; Done = $true;  Exit = 2147942402 }
        @{ Case = 'ended but result not yet written';  State = 'Ready';   Ran = $true;  Result = 267009;     Elapsed = 5;   TimedOut = $false; Done = $false; Exit = $null }
        @{ Case = 'not started yet';                   State = 'Ready';   Ran = $false; Result = 267011;     Elapsed = 5;   TimedOut = $false; Done = $false; Exit = $null }
        @{ Case = 'queued, never started';             State = 'Queued';  Ran = $false; Result = 267011;     Elapsed = 61;  TimedOut = $false; Done = $true;  Exit = -1 }
        @{ Case = 'queued again after a run';          State = 'Queued';  Ran = $true;  Result = 0;          Elapsed = 61;  TimedOut = $false; Done = $false; Exit = $null }
        @{ Case = 'never started';                     State = 'Ready';   Ran = $false; Result = 267011;     Elapsed = 61;  TimedOut = $false; Done = $true;  Exit = -1 }
        @{ Case = 'timed out while running';           State = 'Running'; Ran = $true;  Result = 267009;     Elapsed = 999; TimedOut = $true;  Done = $true;  Exit = -2 }
    ) {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters $_ {
            $last = if ($Ran) { Get-Date } else { [datetime]'1999-11-30' }
            $r = Get-ScheduledTaskRunStatus -State $State -LastRunTime $last -LastTaskResult $Result -ElapsedSeconds $Elapsed -TimedOut:$TimedOut
            $r.Done | Should -Be $Done
            $r.ExitCode | Should -Be $Exit
        }
    }

    It 'formats <Code> as <Text>' -ForEach @(
        @{ Code = 0; Text = 'exit code 0' }
        @{ Code = 2147942402; Text = 'exit code 0x80070002' }
        @{ Code = -1; Text = 'the task did not start' }
        @{ Code = -2; Text = 'timed out' }
    ) {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters $_ { Format-TaskExitCode $Code | Should -Be $Text }
    }
}

Describe 'Register-BucketModuleForSignedInUser' -Tag 'Light', 'Module' {
    BeforeAll {
        # A stand-in for Register-BucketModule.ps1 that records how it was called.
        $script:fakeDir = Join-Path ([System.IO.Path]::GetTempPath()) "ScoopBucket-reg-$([guid]::NewGuid().ToString('N'))"
        New-Item -ItemType Directory -Path $script:fakeDir | Out-Null
        $script:fakeLog = Join-Path $script:fakeDir 'calls.txt'
        $script:fakeScript = Join-Path $script:fakeDir 'Register-BucketModule.ps1'
        Set-Content -LiteralPath $script:fakeScript -Value @"
param([string]`$ScoopRoot, [string]`$ProfilePath)
Add-Content -LiteralPath '$($script:fakeLog -replace "'", "''")' -Value "root=`$ScoopRoot profile=`$ProfilePath"
"@
    }
    AfterAll { Remove-Item -LiteralPath $script:fakeDir -Recurse -Force -ErrorAction Ignore }
    BeforeEach { Remove-Item -LiteralPath $script:fakeLog -ErrorAction Ignore }

    It 'runs the script here, for this profile, when the signed-in user is this account' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ S = $script:fakeScript; L = $script:fakeLog } {
            Mock Get-ElevationContext -MockWith { [pscustomobject]@{ OtherAccount = $false } }
            Mock Invoke-AsSignedInUser -MockWith { 0 }
            Register-BucketModuleForSignedInUser -ScriptPath $S -ScoopRoot 'C:\scoop'
            @(Get-Content -LiteralPath $L) | Should -Be @('root=C:\scoop profile=')
            Should -Invoke Invoke-AsSignedInUser -Times 0 -Exactly
        }
    }

    It 'links the module here with a throw-away profile, then writes the profile as the signed-in user' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ S = $script:fakeScript; L = $script:fakeLog } {
            Mock Get-ElevationContext -MockWith { [pscustomobject]@{ OtherAccount = $true; SignedInUser = 'PC\anthe'; PwshPath = 'pwsh' } }
            Mock Invoke-AsSignedInUser -MockWith {
                $script:asUser = $User
                $script:asCmd = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($EncodedCommand))
                0
            }
            Register-BucketModuleForSignedInUser -ScriptPath $S -ScoopRoot 'C:\scoop' 6>$null
            $line = @(Get-Content -LiteralPath $L)
            $line.Count | Should -Be 1
            $line[0] | Should -Match '^root=C:\\scoop profile=.+ScoopBucket-profile-'
            $script:asUser | Should -Be 'PC\anthe'
            $script:asCmd | Should -Match ([regex]::Escape("& '$S' -ScoopRoot 'C:\scoop'"))
            $script:asCmd | Should -Not -Match 'ProfilePath'
        }
    }

    It 'warns, without throwing, when the run as the signed-in user fails' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ S = $script:fakeScript } {
            Mock Get-ElevationContext -MockWith { [pscustomobject]@{ OtherAccount = $true; SignedInUser = 'PC\anthe'; PwshPath = 'pwsh' } }
            Mock Invoke-AsSignedInUser -MockWith { 5 }
            Register-BucketModuleForSignedInUser -ScriptPath $S -ScoopRoot 'C:\scoop' 6>$null -WarningVariable w -WarningAction SilentlyContinue
            ($w | Out-String) | Should -Match 'PC\\anthe.*exit code 5'
        }
    }
}
