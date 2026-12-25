#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The exported helpers in Private/Legacy.ps1 that decide whether a package is
# already installed (#734). A wrong "yes" skips an install without an error.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'Test-ChocolateyPackageInstalled' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoLocalOnlyArgument { }
        # What Chocolatey 2 prints: `choco list <text>` lists every id that contains the text.
        Mock -ModuleName MarkMichaelis.ScoopBucket choco {
            'Chocolatey v2.4.1'
            'posh-git 1.1.0'
            'git.install 2.47.0'
            'NodeJS 22.1.0'
            '3 packages installed.'
        }
    }

    It 'answers <Expected> for <Id>' -ForEach @(
        @{ Id = 'posh-git'; Expected = $true }
        @{ Id = 'git.install'; Expected = $true }
        @{ Id = 'nodejs'; Expected = $true }
        @{ Id = 'git'; Expected = $false }
        @{ Id = 'install'; Expected = $false }
        @{ Id = 'gitxinstall'; Expected = $false }
        @{ Id = 'packages'; Expected = $false }
    ) {
        Test-ChocolateyPackageInstalled $Id | Should -Be $Expected
    }
}

Describe 'The choco wrapper' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:ran = $null
        Mock -ModuleName MarkMichaelis.ScoopBucket choco.exe { $script:ran = $args -join ' ' }
    }

    It 'installs a package that is not installed' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyPackageInstalled { $false }
        choco install git -y
        $script:ran | Should -Be 'install git -y'
    }

    It 'skips a package that is installed, and says so' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyPackageInstalled { $true }
        choco install git -y -WarningVariable said 3>&1 | Should -Match 'git is already installed'
        $script:ran | Should -BeNullOrEmpty
    }

    It 'installs again with <Force>' -ForEach @(@{ Force = '-f' }, @{ Force = '--force' }) {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyPackageInstalled { $true }
        choco install git $Force
        $script:ran | Should -Be "install git $Force"
    }

    It 'passes every other command through' {
        choco uninstall git -y
        $script:ran | Should -Be 'uninstall git -y'
    }
}

Describe 'Test-ScoopPackageInstalled' -Tag 'Light', 'Module' {
    BeforeEach {
        # `scoop list <text>` returns every app whose name contains the text.
        # `scoop export` prints JSON, which holds no "<name> <version>" line (#592).
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
            if ($args[0] -eq 'export') { return '{ "apps": [ { "Name": "mingit", "Version": "2.47.0" } ] }' }
            [pscustomobject]@{ Name = 'mingit'; Version = '2.47.0' }
            [pscustomobject]@{ Name = 'EnableSudo'; Version = '1.00.000' }
        }
    }

    It 'answers <Expected> for <Name>' -ForEach @(
        @{ Name = 'mingit'; Expected = $true }
        @{ Name = 'enablesudo'; Expected = $true }
        @{ Name = 'git'; Expected = $false }
    ) {
        Test-ScoopPackageInstalled $Name | Should -Be $Expected
    }
}

Describe 'Update-LocalManifestInstallMetadata: which addresses it restores' -Tag 'Light', 'Module' {
    It 'keeps the category folder, and leaves a download from another site alone' {
        $current = Join-Path $TestDrive 'apps\Sample\current'
        $null = New-Item -ItemType Directory -Path $current -Force
        @{ url = @('file:///D:/Git/ScoopBucket/bucket/os/Sample.ps1', 'https://download.example.com/tools/Setup.exe#/setup.exe') } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $current 'manifest.json')

        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Root = "$TestDrive" } {
            param($Root)
            Update-LocalManifestInstallMetadata -AppName 'Sample' -BucketName 'MarkMichaelis' -ScoopRoot $Root
        }

        @((Get-Content (Join-Path $current 'manifest.json') -Raw | ConvertFrom-Json).url) | Should -Be @(
            'https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/bucket/os/Sample.ps1'
            'https://download.example.com/tools/Setup.exe#/setup.exe'
        )
    }
}

Describe 'Install-BucketApp' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:savedRepo = $env:SCOOPBUCKET_LOCAL_REPO
        $null = New-Item (Join-Path $TestDrive 'bucket') -ItemType Directory -Force
        # The function joins with a backslash, so on Linux that is one file name.
        Set-Content -LiteralPath (Join-Path $TestDrive 'bucket\Working.json') -Value '{}'
        Mock -ModuleName MarkMichaelis.ScoopBucket Install-LocalManifest { }
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop { }
    }
    AfterEach { $env:SCOOPBUCKET_LOCAL_REPO = $script:savedRepo }

    It 'installs the working copy when there is one, so a local test never installs the published version' {
        $env:SCOOPBUCKET_LOCAL_REPO = $TestDrive
        Install-BucketApp -Name 'Working'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-LocalManifest -Exactly 1 -ParameterFilter { $ManifestName -eq 'Working' }
        Should -Not -Invoke -ModuleName MarkMichaelis.ScoopBucket scoop
    }

    It 'installs from the published bucket <When>' -ForEach @(
        @{ When = 'outside a local test'; UseRepo = $false; Name = 'Working' }
        @{ When = 'when the working copy lacks the app'; UseRepo = $true; Name = 'Missing' }
    ) {
        $env:SCOOPBUCKET_LOCAL_REPO = if ($UseRepo) { $TestDrive } else { $null }
        Install-BucketApp -Name $Name
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket scoop -Exactly 1 -ParameterFilter { "$args" -eq "install MarkMichaelis/$Name" }
        Should -Not -Invoke -ModuleName MarkMichaelis.ScoopBucket Install-LocalManifest
    }
}

Describe 'The scoop wrapper: install' -Tag 'Light', 'Module' {
    BeforeAll {
        # A scoop folder in which this bucket has two apps, one in a subfolder.
        $script:root = Join-Path $TestDrive 'scoop'
        $bucket = Join-Path $script:root 'buckets/MarkMichaelis/bucket'
        $null = New-Item (Join-Path $bucket 'os') -ItemType Directory -Force
        Set-Content (Join-Path $bucket 'Ours.json') '{}'
        Set-Content (Join-Path $bucket 'os/Nested.json') '{}'
    }
    BeforeEach {
        $script:ran = $null
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-ScoopRoot { $script:root }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand { $script:ran = $ArgumentList -join ' ' }
    }

    It 'runs "<Expected>" for "<Given>" (#737)' -ForEach @(
        @{ Given = 'install Ours'; Expected = 'install MarkMichaelis/Ours' }
        @{ Given = 'install ours'; Expected = 'install MarkMichaelis/ours' }
        @{ Given = 'install -g Nested'; Expected = 'install -g MarkMichaelis/Nested' }
        @{ Given = 'install git Ours'; Expected = 'install git MarkMichaelis/Ours' }
        @{ Given = 'install Ours@1.2'; Expected = 'install MarkMichaelis/Ours@1.2' }
        @{ Given = 'install git'; Expected = 'install git' }
        @{ Given = 'install extras/Ours'; Expected = 'install extras/Ours' }
        @{ Given = 'install C:\apps\Ours.json'; Expected = 'install C:\apps\Ours.json' }
        @{ Given = 'uninstall Ours'; Expected = 'uninstall Ours' }
    ) {
        $words = -split $Given
        scoop @words
        $script:ran | Should -BeExactly $Expected
    }

    It 'passes the name on unchanged when scoop is not found' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Resolve-ScoopRoot { }
        scoop install Ours
        $script:ran | Should -BeExactly 'install Ours'
    }
}
