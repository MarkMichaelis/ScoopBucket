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

    It 'elevates Send to Kindle with the other admin packages, so Windows asks once (#732)' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Path = Join-Path $PSScriptRoot 'ClientBasePackages.ps1' } {
            $package = Get-BundlePackageObjects -BundlePath $Path | Where-Object Name -EQ 'Send to Kindle'
            Test-PackageNeedsAdmin -Package $package | Should -BeTrue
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

    It 'keeps a per-user companion of an admin package out of the admin batch (#663)' {
        InModuleScope MarkMichaelis.ScoopBucket {
            $pkgs = @(
                [Package]@{ Name = 'suite'; Installer = 'choco'; Id = 'Test.Suite'; Companions = @('addin') }
                [Package]@{ Name = 'addin'; Installer = 'custom'; Scope = 'user'; DependsOn = @('suite'); CustomInstallScript = { } }
            )
            $entry = [pscustomobject]@{ BundlePath = 'x'; Bundle = 'B'; Names = @('suite'); Skip = @(); Packages = $pkgs }
            $split = Split-InstallPlanByElevation -Entry @($entry)
            @($split.Admin.Labels) | Should -Be @('suite')
            @($split.User.Entries[0].Names) | Should -Be @('addin')
        }
    }

    It 'still elevates a custom companion of an admin package that does not declare Scope user (the Az module)' {
        InModuleScope MarkMichaelis.ScoopBucket {
            $pkgs = @(
                [Package]@{ Name = 'shell'; Installer = 'scoop'; Id = 'main/shell'; Companions = @('module') }
                [Package]@{ Name = 'module'; Installer = 'custom'; CustomInstallScript = { } }
            )
            $entry = [pscustomobject]@{ BundlePath = 'x'; Bundle = 'B'; Names = @('shell'); Skip = @(); Packages = $pkgs }
            $split = Split-InstallPlanByElevation -Entry @($entry)
            @($split.Admin.Labels) | Sort-Object | Should -Be @('module', 'shell')
            @($split.User.Entries) | Should -BeNullOrEmpty
        }
    }

    It 'keeps the real Claude add-ins out of the admin batch and Office in it (#663)' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Bundle = (Join-Path $script:repoRoot 'bucket\client\MicrosoftOffice365.ps1') } {
            param($Bundle)
            $pkgs = @(Get-BundlePackageObjects -BundlePath $Bundle)
            $entry = [pscustomobject]@{ BundlePath = $Bundle; Bundle = 'MicrosoftOffice365'; Packages = $pkgs
                Skip = @(Get-OptionalCompanionSkip -Packages $pkgs -Name 'Microsoft 365 Apps for Enterprise')
                Names = @('Microsoft 365 Apps for Enterprise') }
            $split = Split-InstallPlanByElevation -Entry @($entry)
            @($split.Admin.Labels) | Should -Be @('Microsoft 365 Apps for Enterprise')
            @($split.User.Entries[0].Names) | Sort-Object | Should -Be @('Claude for Excel, PowerPoint and Word', 'Claude for Outlook')
        }
    }

    It 'keeps the real Az module companion in the admin batch' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Bundle = (Join-Path $script:repoRoot 'bucket\os\PowerShell.ps1') } {
            param($Bundle)
            $pkgs = @(Get-BundlePackageObjects -BundlePath $Bundle)
            $entry = [pscustomobject]@{ BundlePath = $Bundle; Bundle = 'PowerShell'; Skip = @(); Packages = $pkgs; Names = @('PowerShellCore') }
            $split = Split-InstallPlanByElevation -Entry @($entry)
            @($split.Admin.Labels) | Should -Contain 'Az PowerShell module'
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
