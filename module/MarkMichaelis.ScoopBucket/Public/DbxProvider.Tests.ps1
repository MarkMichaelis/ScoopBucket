#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the DbxProvider package hooks (issue #509).

.DESCRIPTION
    Install-DbxProviderModule puts the latest DbxProvider GitHub release into
    the user's module path; Set-DbxDriveProfile writes the lazy `Dbx:` block
    into the profile. Both run on every install and every update, so the
    behavior that matters is that a rerun changes nothing.

    Every test writes under $TestDrive. The GitHub release lookup and the
    download are mocked, so nothing here touches the network or the real
    profile.
#>

BeforeAll {
    $moduleManifest = Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $moduleManifest -Force

    function script:New-FakeRelease([string]$Version) {
        [pscustomobject]@{
            tag_name = "v$Version"
            assets   = @([pscustomobject]@{
                name                 = "DbxProvider-$Version.zip"
                browser_download_url = "https://example.invalid/DbxProvider-$Version.zip"
            })
        }
    }
}

Describe 'Install-DbxProviderModule' -Tag 'Light' {

    BeforeEach {
        $script:modulesRoot = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:modulesRoot | Out-Null

        # The "download" writes a real zip holding a module manifest, so the
        # extract step runs for real.
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest {
            $src = Join-Path $TestDrive ([guid]::NewGuid())
            New-Item -ItemType Directory -Path $src | Out-Null
            Set-Content -Path (Join-Path $src 'DbxProvider.psd1') -Value "@{ ModuleVersion = '9.9.9' }"
            Compress-Archive -Path (Join-Path $src '*') -DestinationPath $OutFile -Force
        }
    }

    It 'extracts the release zip into <ModulesRoot>\DbxProvider\<version>' {
        Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.2.3')

        Join-Path $script:modulesRoot 'DbxProvider\1.2.3\DbxProvider.psd1' | Should -Exist
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest -Times 1 -Exactly
    }

    It 'installs by default into the local folder the PSModules package uses, not Documents' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleDefaultRoot { $script:modulesRoot }

        Install-DbxProviderModule -Release (New-FakeRelease '1.2.3')

        Join-Path $script:modulesRoot 'DbxProvider\1.2.3\DbxProvider.psd1' | Should -Exist
    }

    It 'downloads nothing when that version is already installed' {
        $existing = Join-Path $script:modulesRoot 'DbxProvider\1.2.3'
        New-Item -ItemType Directory -Path $existing -Force | Out-Null
        Set-Content -Path (Join-Path $existing 'DbxProvider.psd1') -Value "@{ ModuleVersion = '1.2.3' }"

        Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.2.3')

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest -Times 0 -Exactly
    }

    It 'is twice-runnable: the second run downloads nothing' {
        Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.2.3')
        Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.2.3')

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest -Times 1 -Exactly
    }

    It 'installs a newer release beside the older one' {
        Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.2.3')
        Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.3.0')

        Join-Path $script:modulesRoot 'DbxProvider\1.3.0\DbxProvider.psd1' | Should -Exist
        Join-Path $script:modulesRoot 'DbxProvider\1.2.3\DbxProvider.psd1' | Should -Exist
    }

    It 'throws when the release has no module zip' {
        $release = [pscustomobject]@{ tag_name = 'v1.2.3'; assets = @() }

        { Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release $release } |
            Should -Throw '*DbxProvider-1.2.3.zip*'
        Join-Path $script:modulesRoot 'DbxProvider\1.2.3' | Should -Not -Exist
    }

    It 'keeps the installed version and only warns when GitHub cannot be reached' {
        $existing = Join-Path $script:modulesRoot 'DbxProvider\1.2.3'
        New-Item -ItemType Directory -Path $existing -Force | Out-Null
        Set-Content -Path (Join-Path $existing 'DbxProvider.psd1') -Value "@{ ModuleVersion = '1.2.3' }"
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-RestMethod { throw 'API rate limit exceeded' }

        { Install-DbxProviderModule -ModulesRoot $script:modulesRoot -WarningVariable warn -WarningAction SilentlyContinue } |
            Should -Not -Throw
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest -Times 0 -Exactly
    }

    It 'throws when GitHub cannot be reached and nothing is installed' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-RestMethod { throw 'API rate limit exceeded' }

        { Install-DbxProviderModule -ModulesRoot $script:modulesRoot } | Should -Throw '*rate limit*'
    }

    It 'rejects a release tag that is not a version' {
        $release = [pscustomobject]@{ tag_name = 'release-3'; assets = @() }

        { Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release $release } |
            Should -Throw '*release-3*'
        Join-Path $script:modulesRoot 'DbxProvider\release-3' | Should -Not -Exist
    }

    It 'keeps the installed version and only warns when the latest tag is not a version' {
        $existing = Join-Path $script:modulesRoot 'DbxProvider\1.2.3'
        New-Item -ItemType Directory -Path $existing -Force | Out-Null
        Set-Content -Path (Join-Path $existing 'DbxProvider.psd1') -Value "@{ ModuleVersion = '1.2.3' }"
        $release = [pscustomobject]@{ tag_name = 'release-3'; assets = @() }

        { Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release $release -WarningAction SilentlyContinue } |
            Should -Not -Throw
    }

    It 'leaves no partial version folder when the zip holds no manifest' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-WebRequest {
            $src = Join-Path $TestDrive ([guid]::NewGuid())
            New-Item -ItemType Directory -Path $src | Out-Null
            Set-Content -Path (Join-Path $src 'readme.txt') -Value 'not a module'
            Compress-Archive -Path (Join-Path $src '*') -DestinationPath $OutFile -Force
        }

        { Install-DbxProviderModule -ModulesRoot $script:modulesRoot -Release (New-FakeRelease '1.2.3') } |
            Should -Throw '*DbxProvider.psd1*'
        Join-Path $script:modulesRoot 'DbxProvider\1.2.3' | Should -Not -Exist
    }
}

Describe 'Test-DbxProviderInstalled (the package VerifyScript)' -Tag 'Light' {

    BeforeEach {
        $script:modulesRoot = Join-Path $TestDrive ([guid]::NewGuid())
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-DbxRunningAsSystem { $false }
    }

    It 'is true once a version is in the local folder, without a new shell' {
        $version = Join-Path $script:modulesRoot 'DbxProvider\1.2.3'
        New-Item -ItemType Directory -Path $version -Force | Out-Null
        Set-Content -Path (Join-Path $version 'DbxProvider.psd1') -Value "@{ ModuleVersion = '1.2.3' }"

        Test-DbxProviderInstalled -ModulesRoot $script:modulesRoot | Should -BeTrue
    }

    It 'is false when the local folder has none, so an old copy in Documents does not pass' {
        Test-DbxProviderInstalled -ModulesRoot $script:modulesRoot | Should -BeFalse
    }
}

Describe 'Set-DbxDriveProfile' -Tag 'Light' {

    BeforeEach {
        $script:profilePath = Join-Path $TestDrive "$([guid]::NewGuid())\profile.ps1"
        $script:credentialPath = Join-Path $TestDrive "$([guid]::NewGuid())\credentials.json"
    }

    It 'creates the profile (and its folder) when missing' {
        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        $script:profilePath | Should -Exist
        $content = Get-Content -Raw $script:profilePath
        $content | Should -Match '(?m)^# ScoopBucket:DbxDrive:BEGIN v1'
        $content | Should -Match '(?m)^# ScoopBucket:DbxDrive:END'
    }

    It 'keeps existing profile content and appends the block once' {
        New-Item -ItemType Directory -Path (Split-Path $script:profilePath) -Force | Out-Null
        Set-Content -Path $script:profilePath -Value '$existing = 1'

        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        $content = Get-Content -Raw $script:profilePath
        $content | Should -Match '^\$existing = 1'
        ([regex]::Matches($content, 'ScoopBucket:DbxDrive:BEGIN')).Count | Should -Be 1
    }

    It 'is twice-runnable: a second run leaves the file byte-identical' {
        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null
        $first = Get-Content -Raw $script:profilePath

        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        Get-Content -Raw $script:profilePath | Should -BeExactly $first
    }

    It 'replaces an older block in place instead of adding a second one' {
        New-Item -ItemType Directory -Path (Split-Path $script:profilePath) -Force | Out-Null
        Set-Content -Path $script:profilePath -Value @(
            '$before = 1'
            '# ScoopBucket:DbxDrive:BEGIN v0'
            'old body'
            '# ScoopBucket:DbxDrive:END'
            '$after = 2'
        )

        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        $content = Get-Content -Raw $script:profilePath
        $content | Should -Not -Match 'old body'
        $content | Should -Match '(?m)^# ScoopBucket:DbxDrive:BEGIN v1'
        ([regex]::Matches($content, 'ScoopBucket:DbxDrive:BEGIN')).Count | Should -Be 1
        $content.IndexOf('$before') | Should -BeLessThan $content.IndexOf('DbxDrive:BEGIN')
        $content.IndexOf('DbxDrive:END') | Should -BeLessThan $content.IndexOf('$after')
    }

    It 'keeps a UTF-8 BOM the profile already had' {
        New-Item -ItemType Directory -Path (Split-Path $script:profilePath) -Force | Out-Null
        [IO.File]::WriteAllText($script:profilePath, "`$x = 'café'`r`n", [Text.UTF8Encoding]::new($true))

        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        $bytes = [IO.File]::ReadAllBytes($script:profilePath)
        $bytes[0..2] | Should -Be @(0xEF, 0xBB, 0xBF)
        [IO.File]::ReadAllText($script:profilePath) | Should -Match "café"
    }

    It 'matches the line endings of an LF-only profile' {
        New-Item -ItemType Directory -Path (Split-Path $script:profilePath) -Force | Out-Null
        [IO.File]::WriteAllText($script:profilePath, "`$a = 1`n`$b = 2`n")

        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        [IO.File]::ReadAllText($script:profilePath) | Should -Not -Match "`r"
    }

    It 'leaves the profile alone when a BEGIN marker has no END' {
        New-Item -ItemType Directory -Path (Split-Path $script:profilePath) -Force | Out-Null
        Set-Content -Path $script:profilePath -Value @(
            '# ScoopBucket:DbxDrive:BEGIN v1'
            '$userEdit = 1'
        )
        $before = Get-Content -Raw $script:profilePath

        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath -WarningVariable warn -WarningAction SilentlyContinue 6>$null

        Get-Content -Raw $script:profilePath | Should -BeExactly $before
        # Match on .Message, not Out-String: table formatting truncates the
        # message to the console width (CI's is narrow).
        ($warn.Message -join "`n") | Should -Match 'without a matching END'
    }

    It 'writes a block that connects lazily, not at profile load' {
        Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>$null

        # Dot-sourcing the profile must only define Dbx: -- importing the
        # module or calling Connect-Dropbox here would put a network call on
        # every shell start.
        $result = pwsh -NoProfile -Command "
            . '$($script:profilePath)'
            [pscustomobject]@{
                HasFunction  = [bool](Get-Command 'Dbx:' -CommandType Function -ErrorAction Ignore)
                ModuleLoaded = [bool](Get-Module DbxProvider)
            } | ConvertTo-Json -Compress
        " | ConvertFrom-Json

        $result.HasFunction  | Should -BeTrue
        $result.ModuleLoaded | Should -BeFalse
    }

    It 'reminds the user to sign in once when no saved credential exists' {
        $info = Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>&1

        ($info | Out-String) | Should -Match 'Connect-Dropbox -DriveName Dbx'
    }

    It 'says nothing about signing in when a saved credential exists' {
        New-Item -ItemType Directory -Path (Split-Path $script:credentialPath) -Force | Out-Null
        Set-Content -Path $script:credentialPath -Value '{}'

        $info = Set-DbxDriveProfile -ProfilePath $script:profilePath -CredentialPath $script:credentialPath 6>&1

        ($info | Out-String) | Should -Not -Match 'Connect-Dropbox'
    }
}
