#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the PSModules package hooks (issue #676).

.DESCRIPTION
    Install-FeedPSModule installs the modules listed in FeedPSModules.json
    from the private GitHub Packages feeds into a local module root;
    Set-FeedPSModuleProfile puts that root first on PSModulePath. Both run on
    every install and every update, so the behavior that matters is that a
    rerun changes nothing.

    Every test writes under $TestDrive. PSResourceGet, the GitHub CLI and the
    feeds are mocked, so nothing here touches the network, the real profile
    or the real repository registrations.
#>

BeforeAll {
    $moduleManifest = Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $moduleManifest -Force

    $script:token = 'test-token-not-real'

    function script:New-FeedList([string]$Path) {
        @{
            feeds   = @(
                @{ name = 'FeedA'; url = 'https://nuget.example.invalid/FeedA/index.json' }
                @{ name = 'FeedB'; url = 'https://nuget.example.invalid/FeedB/index.json' }
            )
            modules = @(
                @{ name = 'Alpha'; feed = 'FeedA' }
                @{ name = 'Beta'; feed = 'FeedB' }
            )
        } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $Path -Encoding utf8
        $Path
    }

    # What the fake feed holds: module name -> newest version.
    $script:feedVersions = @{}

    function script:Install-FakeVersion([string]$Root, [string]$Name, [string]$Version) {
        $dir = Join-Path $Root $Name $Version
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dir "$Name.psd1") -Value "@{ ModuleVersion = '$Version' }"
    }
}

Describe 'Install-FeedPSModule' -Tag 'Light' {

    BeforeEach {
        $script:modulesRoot = Join-Path $TestDrive ([guid]::NewGuid())
        $script:listPath = New-FeedList (Join-Path $TestDrive "list-$([guid]::NewGuid()).json")
        $script:feedVersions = @{ Alpha = '1.2.3'; Beta = '0.4.7' }
        $script:registered = @{}

        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $script:token }

        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PSResourceRepository {
            $n = @($Name)[0]
            if ($script:registered.ContainsKey($n)) { $script:registered[$n] }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-PSResourceRepository {
            $script:registered[$Name] = [pscustomobject]@{ Name = $Name; Uri = [uri]$Uri; Trusted = [bool]$Trusted; Priority = $Priority }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PSResourceRepository {
            $script:registered[$Name] = [pscustomobject]@{ Name = $Name; Uri = [uri]$Uri; Trusted = [bool]$Trusted; Priority = $Priority }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource {
            # The real cmdlets take -Name as string[].
            $n = @($Name)[0]
            [pscustomobject]@{ Name = $n; Version = [version]$script:feedVersions[$n]; Repository = @($Repository)[0] }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource {
            # The real cmdlet refuses a -Path that does not exist.
            if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw "Cannot find path '$Path' because it does not exist." }
            Install-FakeVersion -Root $Path -Name @($Name)[0] -Version $Version
        }
    }

    It 'saves each listed module into <ModulesRoot>\<Name>\<Version>' {
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Join-Path $script:modulesRoot 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist
        Join-Path $script:modulesRoot 'Beta' '0.4.7' 'Beta.psd1' | Should -Exist
    }

    It 'looks each module up in its own feed, with the token as the credential' {
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Find-PSResource -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Alpha' -and $Repository -eq 'FeedA' -and
            $Credential.GetNetworkCredential().Password -eq $script:token
        }
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Find-PSResource -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'Beta' -and $Repository -eq 'FeedB'
        }
    }

    It 'registers every feed as trusted at priority 10' {
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        $script:registered.Keys | Sort-Object | Should -Be @('FeedA', 'FeedB')
        $script:registered['FeedA'].Trusted | Should -BeTrue
        $script:registered['FeedA'].Priority | Should -Be 10
        $script:registered['FeedB'].Uri.AbsoluteUri | Should -Be 'https://nuget.example.invalid/FeedB/index.json'
    }

    It 'is twice-runnable: the second run saves nothing and registers nothing' {
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Save-PSResource -Times 2 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Register-PSResourceRepository -Times 2 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Set-PSResourceRepository -Times 0 -Exactly
    }

    It 'repoints a feed that is registered with another URL or priority' {
        $script:registered['FeedA'] = [pscustomobject]@{ Name = 'FeedA'; Uri = [uri]'https://old.example.invalid/index.json'; Trusted = $false; Priority = 50 }

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Set-PSResourceRepository -Times 1 -Exactly -ParameterFilter { $Name -eq 'FeedA' }
        $script:registered['FeedA'].Uri.AbsoluteUri | Should -Be 'https://nuget.example.invalid/FeedA/index.json'
        $script:registered['FeedA'].Priority | Should -Be 10
        $script:registered['FeedA'].Trusted | Should -BeTrue
    }

    It 'installs a newer version beside the older one' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version '1.2.2'

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Join-Path $script:modulesRoot 'Alpha' '1.2.2' 'Alpha.psd1' | Should -Exist
        Join-Path $script:modulesRoot 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist
    }

    It 'keeps only the newest two versions, compared as versions, not text' {
        foreach ($v in '1.2.9', '1.2.10', '1.2.2') { Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version $v }
        $script:feedVersions['Alpha'] = '1.2.11'

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        (Get-ChildItem -LiteralPath (Join-Path $script:modulesRoot 'Alpha') -Directory).Name |
            Sort-Object { [version]$_ } | Should -Be @('1.2.10', '1.2.11')
    }

    It 'leaves a version an open shell holds whole, and removes it on a later run' {
        foreach ($v in '1.0.1', '1.0.2') { Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version $v }
        # Windows refuses to rename a folder while a file in it is loaded.
        Mock -ModuleName MarkMichaelis.ScoopBucket Move-FeedPSModuleFolder { throw 'Access to the path is denied.' } -ParameterFilter { $Path -like '*1.0.1' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue } |
            Should -Not -Throw
        Join-Path $script:modulesRoot 'Alpha' '1.0.1' 'Alpha.psd1' | Should -Exist
        Join-Path $script:modulesRoot 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist

        Mock -ModuleName MarkMichaelis.ScoopBucket Move-FeedPSModuleFolder { [IO.Directory]::Move($Path, $Destination) } -ParameterFilter { $Path -like '*1.0.1' }
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        (Get-ChildItem -LiteralPath (Join-Path $script:modulesRoot 'Alpha') -Directory -Force).Name |
            Sort-Object { [version]$_ } | Should -Be @('1.0.2', '1.2.3')
        @(Get-ChildItem -LiteralPath $script:modulesRoot -Directory -Force | Where-Object Name -like '.trash-*') | Should -BeNullOrEmpty
    }

    It 'sweeps trash and staging folders an earlier run left behind' {
        New-Item -ItemType Directory -Path (Join-Path $script:modulesRoot '.trash-old' 'x') -Force | Out-Null
        (New-Item -ItemType Directory -Path (Join-Path $script:modulesRoot '.staging-old') -Force).CreationTimeUtc = [datetime]::UtcNow.AddHours(-2)

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        @(Get-ChildItem -LiteralPath $script:modulesRoot -Directory -Force | Where-Object Name -like '.*') | Should -BeNullOrEmpty
    }

    It 'leaves the staging folder of a run in progress alone' {
        New-Item -ItemType Directory -Path (Join-Path $script:modulesRoot '.staging-other') -Force | Out-Null

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Join-Path $script:modulesRoot '.staging-other' | Should -Exist
    }

    It 'ignores a version folder without a manifest (a leftover of a failed install) and replaces it' {
        New-Item -ItemType Directory -Path (Join-Path $script:modulesRoot 'Alpha' '1.2.3') -Force | Out-Null

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Save-PSResource -Times 1 -Exactly -ParameterFilter { $Name -eq 'Alpha' }
        Join-Path $script:modulesRoot 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist
    }

    It 'leaves no staging folder behind when a save fails, and still installs the other modules' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource { throw 'feed said 500' } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } |
            Should -Throw '*Alpha*feed said 500*'

        Join-Path $script:modulesRoot 'Beta' '0.4.7' 'Beta.psd1' | Should -Exist
        @(Get-ChildItem -LiteralPath $script:modulesRoot -Directory -Force | Where-Object Name -like '.staging-*') | Should -BeNullOrEmpty
        Join-Path $script:modulesRoot 'Alpha' | Should -Not -Exist
    }

    It 'keeps the installed version and only warns when the feed cannot be reached' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version '1.2.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'No such host is known.' } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue } |
            Should -Not -Throw
        Join-Path $script:modulesRoot 'Alpha' '1.2.0' 'Alpha.psd1' | Should -Exist
    }

    It 'fails, not just warns, when the feed refuses the token for an installed module' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version '1.2.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'Response status code does not indicate success: 401 (Unauthorized).' } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } |
            Should -Throw '*Alpha*401*'
    }

    It 'fails when an installed module is no longer on its feed' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version '1.2.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw "Package with name 'Alpha' could not be found in repository 'FeedA'." } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } |
            Should -Throw '*Alpha*could not be found*'
    }

    It 'only warns, naming the command to run, when there is no token and nothing is installed yet' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $null }

        # Called directly: a throw fails the test, and -WarningVariable must be set in this scope.
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningVariable warnings -WarningAction SilentlyContinue
        ($warnings.Message -join "`n") | Should -Match 'gh auth refresh -s read:packages'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Find-PSResource -Times 0 -Exactly
    }

    It 'only warns without access when DbxProvider, from its public release, is the only listed module installed' {
        @{ feeds = @(@{ name = 'FeedA'; url = 'https://nuget.example.invalid/FeedA/index.json' })
           modules = @(@{ name = 'Alpha'; feed = 'FeedA' }, @{ name = 'DbxProvider'; feed = 'FeedA' }) } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:listPath -Encoding utf8
        Install-FakeVersion -Root $script:modulesRoot -Name 'DbxProvider' -Version '1.1.0'

        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $null }
        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue } | Should -Not -Throw

        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $script:token }
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'Response status code does not indicate success: 403 (Forbidden).' }
        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue } | Should -Not -Throw
        Join-Path $script:modulesRoot 'DbxProvider' '1.1.0' 'DbxProvider.psd1' | Should -Exist
    }

    It 'fails with the command to run when there is no token but modules are installed' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version '1.2.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $null }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } |
            Should -Throw '*gh auth refresh -s read:packages*'
    }

    It 'only warns when the feeds refuse access and nothing is installed yet (a machine without access)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'Response status code does not indicate success: 403 (Forbidden).' }

        # Called directly: a throw fails the test, and -WarningVariable must be set in this scope.
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningVariable warnings -WarningAction SilentlyContinue
        ($warnings.Message -join "`n") | Should -Match 'read:packages'
    }

    It 'only warns when a private package reads as not found and nothing is installed yet' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw "Package with name '$(@($Name)[0])' could not be found in repository." }

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningVariable warnings -WarningAction SilentlyContinue
        ($warnings.Message -join "`n") | Should -Match 'read:packages'
    }

    It 'fails, and records no lack of access, when one module installs and another is refused' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'Response status code does not indicate success: 403 (Forbidden).' } -ParameterFilter { $Name -eq 'Beta' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } | Should -Throw '*Beta*403*'
        Join-Path $script:modulesRoot '.no-access' | Should -Not -Exist
    }

    It 'treats a proxy that refuses the tunnel as unreachable, not as a refused token' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Alpha' -Version '1.2.0'
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw "The proxy tunnel request to proxy 'http://127.0.0.1:1/' failed with status code '403'." } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue } | Should -Not -Throw
    }

    It 'treats a version another run installed meanwhile as installed' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource {
            Install-FakeVersion -Root $Path -Name @($Name)[0] -Version $Version
            # A concurrent run finishes first.
            Install-FakeVersion -Root $script:modulesRoot -Name @($Name)[0] -Version $Version
        }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } | Should -Not -Throw
        Join-Path $script:modulesRoot 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist
    }

    It 'fails rather than drop a dependency the save brought along' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource {
            Install-FakeVersion -Root $Path -Name @($Name)[0] -Version $Version
            Install-FakeVersion -Root $Path -Name 'Dep' -Version '1.0.0'
        } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } | Should -Throw '*Alpha*Dep*'
    }

    It 'accepts a dependency the list also names, and installs it from its own entry' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource {
            Install-FakeVersion -Root $Path -Name @($Name)[0] -Version $Version
            Install-FakeVersion -Root $Path -Name 'Beta' -Version '0.0.1'
        } -ParameterFilter { $Name -eq 'Alpha' }

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } | Should -Not -Throw

        Join-Path $script:modulesRoot 'Alpha' '1.2.3' 'Alpha.psd1' | Should -Exist
        (Get-ChildItem -LiteralPath (Join-Path $script:modulesRoot 'Beta') -Directory).Name | Should -Be '0.4.7'
    }

    It 'skips with a warning under the SYSTEM account' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $true }

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Find-PSResource -Times 0 -Exactly
        $script:modulesRoot | Should -Not -Exist
    }

    It 'rejects a module whose feed is not in the list' {
        @{ feeds = @(@{ name = 'FeedA'; url = 'https://nuget.example.invalid/FeedA/index.json' }); modules = @(@{ name = 'Alpha'; feed = 'Nope' }) } |
            ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $script:listPath -Encoding utf8

        { Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath } |
            Should -Throw "*Alpha*'Nope'*"
    }
}

Describe 'Test-FeedPSModulePackage (the package VerifyScript)' -Tag 'Light' {

    BeforeEach {
        $script:modulesRoot = Join-Path $TestDrive ([guid]::NewGuid())
        $script:listPath = New-FeedList (Join-Path $TestDrive "list-$([guid]::NewGuid()).json")
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PSResourceRepository { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Register-PSResourceRepository { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PSResourceRepository { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Save-PSResource {
            Install-FakeVersion -Root $Path -Name @($Name)[0] -Version $Version
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource {
            [pscustomobject]@{ Name = @($Name)[0]; Version = [version]'1.0.0' }
        }
    }

    It 'is false when no listed module is installed, even with other modules in the folder' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Unlisted' -Version '1.0.0'
        Test-FeedPSModulePackage -ModulesRoot $script:modulesRoot -ListPath $script:listPath | Should -BeFalse
    }

    It 'is true when any listed module is installed' {
        Install-FakeVersion -Root $script:modulesRoot -Name 'Beta' -Version '0.4.7'
        Test-FeedPSModulePackage -ModulesRoot $script:modulesRoot -ListPath $script:listPath | Should -BeTrue
    }

    It 'passes after an install that found no token, so Update-Package does not fail every run' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $null }

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue

        Test-FeedPSModulePackage -ModulesRoot $script:modulesRoot -ListPath $script:listPath | Should -BeTrue
    }

    It 'passes after an install the feeds refused' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { 'no-access-token' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Find-PSResource { throw 'Response status code does not indicate success: 403 (Forbidden).' }

        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue

        Test-FeedPSModulePackage -ModulesRoot $script:modulesRoot -ListPath $script:listPath | Should -BeTrue
    }

    It 'clears the no-access record once a later run has access' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { $null }
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath -WarningAction SilentlyContinue

        Mock -ModuleName MarkMichaelis.ScoopBucket Get-FeedPSModuleToken { 'good-token' }
        Install-FeedPSModule -ModulesRoot $script:modulesRoot -ListPath $script:listPath

        Join-Path $script:modulesRoot '.no-access' | Should -Not -Exist
        Join-Path $script:modulesRoot 'Alpha' '1.0.0' 'Alpha.psd1' | Should -Exist
    }
}

Describe 'Get-FeedPSModuleToken' -Tag 'Light' {

    BeforeEach {
        $script:savedGitHubToken = $env:GITHUB_TOKEN
        $script:savedGhToken = $env:GH_TOKEN
        $env:GITHUB_TOKEN = $null
        $env:GH_TOKEN = $null
    }
    AfterEach {
        $env:GITHUB_TOKEN = $script:savedGitHubToken
        $env:GH_TOKEN = $script:savedGhToken
    }

    It 'prefers the GitHub CLI token' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-GhAuthToken { 'from-gh' }
        $env:GITHUB_TOKEN = 'from-env'

        InModuleScope MarkMichaelis.ScoopBucket { Get-FeedPSModuleToken } | Should -Be 'from-gh'
    }

    It 'falls back to GITHUB_TOKEN, then GH_TOKEN' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-GhAuthToken { $null }
        $env:GH_TOKEN = 'from-gh-token'
        InModuleScope MarkMichaelis.ScoopBucket { Get-FeedPSModuleToken } | Should -Be 'from-gh-token'

        $env:GITHUB_TOKEN = 'from-github-token'
        InModuleScope MarkMichaelis.ScoopBucket { Get-FeedPSModuleToken } | Should -Be 'from-github-token'
    }

    It 'returns nothing when no source has a token' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-GhAuthToken { $null }

        InModuleScope MarkMichaelis.ScoopBucket { Get-FeedPSModuleToken } | Should -BeNullOrEmpty
    }
}

Describe 'FeedPSModules.json' -Tag 'Light' {

    BeforeAll {
        $script:list = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\FeedPSModules.json') -Raw | ConvertFrom-Json
    }

    It 'names a feed for every module, and every feed is a GitHub Packages NuGet v3 URL' {
        $feedNames = @($script:list.feeds.name)
        foreach ($module in $script:list.modules) { $feedNames | Should -Contain $module.feed }
        foreach ($feed in $script:list.feeds) { $feed.url | Should -Match '^https://nuget\.pkg\.github\.com/[^/]+/index\.json$' }
    }

    It 'lists the Multiplex modules from the IntelliTect-dev feed' {
        $multiplex = @($script:list.modules | Where-Object feed -eq 'IntelliTect-dev').name
        foreach ($name in 'Amazon', 'Delta', 'GoogleFlights', 'GoogleMaps', 'Grammarly', 'Pushover', 'Trakt', 'TripIt') { $multiplex | Should -Contain $name }
    }

    It 'lists DbxProvider and the IntelliTect modules from their own feeds' {
        @($script:list.modules | Where-Object feed -eq 'MarkMichaelis').name | Should -Contain 'DbxProvider'
        $intelliTect = @($script:list.modules | Where-Object feed -eq 'IntelliTect').name
        foreach ($name in 'IntelliTect.Common', 'IntelliTect.File', 'IntelliTect.Git') { $intelliTect | Should -Contain $name }
    }
}

Describe 'Set-FeedPSModuleProfile' -Tag 'Light' {

    BeforeEach {
        $script:profilePath = Join-Path $TestDrive "$([guid]::NewGuid())\profile.ps1"
        $script:sessionModulePath = $env:PSModulePath
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-FeedPSModuleRunningAsSystem { $false }
    }
    AfterEach { $env:PSModulePath = $script:sessionModulePath }

    It 'puts the module root first on PSModulePath in this session too, once' {
        $root = Join-Path $env:LOCALAPPDATA 'PowerShell\Modules'
        $env:PSModulePath = 'X:\one'
        Set-FeedPSModuleProfile -ProfilePath $script:profilePath
        Set-FeedPSModuleProfile -ProfilePath $script:profilePath
        $env:PSModulePath | Should -Be ($root + [IO.Path]::PathSeparator + 'X:\one')
    }

    It 'creates the profile with a block that puts the module root first on PSModulePath' {
        Set-FeedPSModuleProfile -ProfilePath $script:profilePath

        $content = Get-Content -LiteralPath $script:profilePath -Raw
        $content | Should -Match '(?m)^# ScoopBucket:FeedPSModules:BEGIN v1'
        $content | Should -Match '(?m)^# ScoopBucket:FeedPSModules:END'
        $content | Should -Match ([regex]::Escape("Join-Path `$env:LOCALAPPDATA 'PowerShell\Modules'"))
    }

    It 'writes a block that does nothing, without an error, where LOCALAPPDATA is not set' {
        Set-FeedPSModuleProfile -ProfilePath $script:profilePath
        $saved = $env:PSModulePath
        $savedLocal = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = $null
            $env:PSModulePath = 'X:\one'
            $Error.Clear()
            . $script:profilePath
            $Error.Count | Should -Be 0
            $env:PSModulePath | Should -Be 'X:\one'
        } finally {
            $env:PSModulePath = $saved
            $env:LOCALAPPDATA = $savedLocal
        }
    }

    It 'is twice-runnable: a second run leaves the file byte-identical' {
        Set-Content -LiteralPath (New-Item -ItemType File -Path $script:profilePath -Force) -Value "Write-Host 'mine'" -NoNewline
        Set-FeedPSModuleProfile -ProfilePath $script:profilePath
        $first = [IO.File]::ReadAllBytes($script:profilePath)

        Set-FeedPSModuleProfile -ProfilePath $script:profilePath

        [IO.File]::ReadAllBytes($script:profilePath) | Should -Be $first
        (Get-Content -LiteralPath $script:profilePath -Raw) | Should -Match "Write-Host 'mine'"
    }

    It 'writes a block that adds the root once, in front, and only when missing' {
        Set-FeedPSModuleProfile -ProfilePath $script:profilePath
        $saved = $env:PSModulePath
        $savedLocal = $env:LOCALAPPDATA
        try {
            $env:LOCALAPPDATA = Join-Path $TestDrive 'lad'
            $root = Join-Path $env:LOCALAPPDATA 'PowerShell\Modules'
            $env:PSModulePath = 'X:\one'
            . $script:profilePath
            . $script:profilePath
            $env:PSModulePath | Should -Be ($root + [IO.Path]::PathSeparator + 'X:\one')
        } finally {
            $env:PSModulePath = $saved
            $env:LOCALAPPDATA = $savedLocal
        }
    }
}
