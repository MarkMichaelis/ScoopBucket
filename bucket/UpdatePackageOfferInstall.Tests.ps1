#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.2.0' }

<#
.SYNOPSIS
    Update-Package offers to install a named package that is not installed (#681).

.DESCRIPTION
    A package named individually is offered: the user is asked in an interactive
    window, and it is installed without asking when nobody can answer. '*' and
    bundle names keep skipping what is not installed, and a preview installs
    nothing.
#>

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Update-Package offers to install a named package that is missing (#681)' -Tag 'Light', 'Module' {

    BeforeEach {
        # Alpha declares two missing packages and one that is up to date.
        $script:alpha = @(
            [Package]@{ Name = 'gone';  Installer = 'winget'; Id = 'T.Gone' }
            [Package]@{ Name = 'gone2'; Installer = 'winget'; Id = 'T.Gone2' }
            [Package]@{ Name = 'here';  Installer = 'winget'; Id = 'T.Here' }
        )
        $script:hostText = [System.Collections.Generic.List[string]]::new()
        $script:installed = [System.Collections.Generic.List[string]]::new()

        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages {
            [pscustomobject]@{ Bundle = 'Alpha'; BundlePath = 'C:\fake\Alpha.ps1'; Packages = $script:alpha }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackageObjects { $script:alpha }
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-BucketPath { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageUpdate {
            foreach ($n in @(if ($PesterBoundParameters.ContainsKey('Name')) { $Name } else { $Packages.Name })) {
                $status = if ($n -like 'gone*') { 'NotInstalled' } else { 'AlreadyLatest' }
                [PackageResult]@{ Operation = 'Update'; Status = $status; Name = $n; Bundle = $Bundle }
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-Package {
            foreach ($n in $Name) {
                $script:installed.Add($n)
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $n; Bundle = 'Alpha' }
            }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Host { $script:hostText.Add([string]$Object) }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ElevationPromptAvailable { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { 'n' }
    }

    Context 'in an interactive window' {
        It 'installs it when the answer is <Label>, and reports the install instead of "not installed"' -ForEach @(
            @{ Label = 'Enter'; Answer = '' }
            @{ Label = 'y';     Answer = 'y' }
        ) {
            $script:answer = $Answer
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { $script:answer }

            $r = @(Update-Package -Name 'gone' -IncludeUnchanged)

            $script:installed | Should -Be @('gone')
            @($r | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Should -Be @('gone=Installed')
        }

        It 'installs nothing when the answer is no, and shows the command to install it later' {
            $r = @(Update-Package -Name 'gone' -IncludeUnchanged)

            $script:installed.Count | Should -Be 0
            $r.Status | Should -Be 'NotInstalled'
            ($script:hostText -join "`n") | Should -Match "Install-Package -Name 'gone'"
        }

        It 'names every missing package in one question, and leaves the installed one alone' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { 'y' }

            $r = @(Update-Package -Name 'gone', 'here', 'gone2' -IncludeUnchanged)

            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 1 -Exactly
            ($script:hostText -join "`n") | Should -Match 'Not installed: gone, gone2'
            $script:installed | Should -Be @('gone', 'gone2')
            @($r | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Sort-Object |
                Should -Be @('gone=Installed', 'gone2=Installed', 'here=AlreadyLatest')
        }

        It 'asks nothing when every named package is installed' {
            $null = Update-Package -Name 'here'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
        }

        It 'asks nothing and installs with -Confirm:$false' {
            $null = Update-Package -Name 'gone' -Confirm:$false
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
            $script:installed | Should -Be @('gone')
        }
    }

    Context 'unattended' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ElevationPromptAvailable { $false }
        }

        It 'installs it without asking' {
            $null = Update-Package -Name 'gone'
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Read-Host -Times 0 -Exactly
            $script:installed | Should -Be @('gone')
        }

        It 'reports a Failed row, and keeps the other results, when Install-Package refuses' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-Package { throw 'needs admin' }

            $r = @(Update-Package -Name 'gone', 'here' -IncludeUnchanged -ErrorAction SilentlyContinue -ErrorVariable errs)

            @($r | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Sort-Object |
                Should -Be @('gone=Failed', 'here=AlreadyLatest')
            ($r | Where-Object Name -EQ 'gone').Reason | Should -Match 'needs admin'
            @($errs | Where-Object { $_.FullyQualifiedErrorId -like 'PackageInstallFailed*' }).Count | Should -BeGreaterThan 0
        }

        It 'carries on past a refused install by default, and leaves $? false' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-Package { throw 'needs admin' }

            $r = Update-Package -Name 'gone', 'here' -IncludeUnchanged 2>$null
            $ok = $?

            $ok | Should -BeFalse
            @($r | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Sort-Object |
                Should -Be @('gone=Failed', 'here=AlreadyLatest')
        }
    }

    Context 'when the prompt or the install does not complete' {
        It 'installs, and keeps the other results, when the host turns out to be unable to prompt' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { throw 'PowerShell is in NonInteractive mode.' }

            $r = @(Update-Package -Name 'gone', 'here' -IncludeUnchanged)

            @($r | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Sort-Object |
                Should -Be @('gone=Installed', 'here=AlreadyLatest')
        }

        It 'still reports it as not installed when the admin prompt is cancelled' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { 'y' }
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-Package { }

            $r = @(Update-Package -Name 'gone' -IncludeUnchanged)
            $r.Status | Should -Be 'NotInstalled'
        }

        It 'reports a named dependency once' {
            Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { 'y' }
            Mock -ModuleName MarkMichaelis.ScoopBucket Install-Package {
                [PackageResult]@{ Operation = 'Install'; Status = 'AlreadyInstalled'; Name = 'here'; Bundle = 'Alpha' }
                [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = 'gone'; Bundle = 'Alpha' }
            }

            $r = @(Update-Package -Name 'gone', 'here' -IncludeUnchanged)
            @($r | ForEach-Object { "$($_.Name)=$($_.Status)" }) | Sort-Object |
                Should -Be @('gone=Installed', 'here=AlreadyLatest')
        }
    }

    Context 'what is never installed' {
        BeforeEach {
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-ElevationPromptAvailable { $false }
        }

        It 'skips missing packages for <Label>' -ForEach @(
            @{ Label = "'*'";         Names = @('*') }
            @{ Label = 'a bundle name'; Names = @('Alpha') }
        ) {
            $null = Update-Package -Name $Names
            $script:installed.Count | Should -Be 0
        }

        It 'offers only the package that was also named beside ''*''' {
            $null = Update-Package -Name '*', 'gone'
            $script:installed | Should -Be @('gone')
        }

        It 'installs nothing under -<Flag>, and says a real run would' -ForEach @(
            @{ Flag = 'WhatIf' }
            @{ Flag = 'DryRun' }
        ) {
            $preview = @{ $Flag = $true }
            $null = Update-Package -Name 'gone' @preview
            $script:installed.Count | Should -Be 0
            ($script:hostText -join "`n") | Should -Match 'Not installed: gone.*real run'
        }
    }
}

Describe 'Test-CIRun (#681)' -Tag 'Light', 'Module' {
    BeforeEach { $script:savedCi = $env:CI }
    AfterEach { $env:CI = $script:savedCi }

    It 'is <Expected> when CI is "<Value>"' -ForEach @(
        @{ Value = '';      Expected = $false }
        @{ Value = 'false'; Expected = $false }
        @{ Value = '0';     Expected = $false }
        @{ Value = 'true';  Expected = $true }
        @{ Value = '1';     Expected = $true }
    ) {
        $env:CI = $Value
        & (Get-Module MarkMichaelis.ScoopBucket) { Test-CIRun } | Should -Be $Expected
    }
}

Describe 'Test-NonInteractiveArgument (#681)' -Tag 'Light', 'Module' {
    It 'is <Expected> for "<Value>"' -ForEach @(
        @{ Value = '-NonInteractive'; Expected = $true }
        @{ Value = '-noni';           Expected = $true }
        @{ Value = '-NonInt';         Expected = $true }
        @{ Value = '-NoNightly';      Expected = $false }
        @{ Value = '-NoProfile';      Expected = $false }
        @{ Value = '';                Expected = $false }
    ) {
        $actual = & (Get-Module MarkMichaelis.ScoopBucket) { param($a) Test-NonInteractiveArgument $a } $Value
        $actual | Should -Be $Expected
    }
}
