<#
.SYNOPSIS
    Light-suite coverage for the version-probe helpers behind #283: the pure
    CLI-output parsers (winget/choco/npm/scoop) and Resolve-PackageVersionInfo.

.DESCRIPTION
    These helpers make `Update-Package -WhatIf` accurate (Updated only when a
    newer version really exists) and feed the `from -> to` version column. The
    parsers are pure (text/JSON/objects -> hashtable) and pinned here against canned
    CLI fixtures so a winget/choco/scoop output-format tweak is caught by a
    failing test rather than a silently-wrong summary.
#>

BeforeAll {
    $script:moduleManifest = Resolve-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1')
    Import-Module $script:moduleManifest -Force

    function script:InModule {
        param([scriptblock]$Block, [object[]]$ArgumentList)
        & (Get-Module MarkMichaelis.ScoopBucket) $Block @ArgumentList
    }
}

Describe 'ConvertFrom-WingetVersionTable' -Tag 'Light', 'Module' {
    It 'extracts Installed and Available for an upgradable row and leaves Available empty for a current row' {
        $fixture = @(
            'Name              Id                       Version      Available    Source',
            '-----------------------------------------------------------------------------',
            'Claude            Anthropic.Claude         1.9659.2     1.9712.0     winget',
            'Warp              Warp.Warp                0.2026.05.27              winget'
        )
        $map = InModule { param($l) ConvertFrom-WingetVersionTable $l } @(, $fixture)

        $map['anthropic.claude'].Installed | Should -Be '1.9659.2'
        $map['anthropic.claude'].Available | Should -Be '1.9712.0'
        $map['warp.warp'].Installed        | Should -Be '0.2026.05.27'
        $map['warp.warp'].Available        | Should -Be ''
    }

    It 'strips a truncation ellipsis / non-ASCII mojibake from a version cell so it never leaks into the transition' {
        $ellipsis = [char]0x2026
        $fixture = @(
            'Name              Id                       Version          Available        Source',
            '---------------------------------------------------------------------------------------',
            ("Warp              Warp.Warp                v0.2026.05.27.15 v0.2026.05.27.15$ellipsis winget")
        )
        $map = InModule { param($l) ConvertFrom-WingetVersionTable $l } @(, $fixture)

        $map['warp.warp'].Available | Should -Not -Match '[^\x20-\x7E]'
        $map['warp.warp'].Available | Should -Be 'v0.2026.05.27.15'
    }

    It 'keeps each row''s Name, so an app installed another way can be found by name (#625)' {
        $fixture = @(
            'Name              Id                       Version      Available    Source',
            '-----------------------------------------------------------------------------',
            'Spotify           Spotify.Spotify          1.3.10       1.3.12       winget'
        )
        $map = InModule { param($l) ConvertFrom-WingetVersionTable $l } @(, $fixture)
        $map['spotify.spotify'].Name | Should -Be 'Spotify'
    }

    It 'returns an empty map when no header row is present' {
        $map = InModule { param($l) ConvertFrom-WingetVersionTable $l } @(, @('no table here'))
        $map.Keys.Count | Should -Be 0
    }
}

Describe 'ConvertFrom-ChocoOutdated' -Tag 'Light', 'Module' {
    It 'parses the pipe-delimited machine-readable rows' {
        $fixture = @(
            'nodejs|22.14.0|22.15.0|false',
            'exiftool|13.10|13.11|false'
        )
        $map = InModule { param($l) ConvertFrom-ChocoOutdated $l } @(, $fixture)

        $map['nodejs'].Installed   | Should -Be '22.14.0'
        $map['nodejs'].Available   | Should -Be '22.15.0'
        $map['exiftool'].Available | Should -Be '13.11'
    }
}

Describe 'ConvertFrom-NpmOutdated' -Tag 'Light', 'Module' {
    It 'maps current and latest from the JSON object' {
        $json = '{ "typescript": { "current": "5.3.0", "wanted": "5.3.3", "latest": "5.4.2" } }'
        $map = InModule { param($j) ConvertFrom-NpmOutdated $j } @($json)

        $map['typescript'].Installed | Should -Be '5.3.0'
        $map['typescript'].Available | Should -Be '5.4.2'
    }

    It 'returns an empty map for malformed JSON instead of throwing' {
        $map = InModule { param($j) ConvertFrom-NpmOutdated $j } @('not json')
        $map.Keys.Count | Should -Be 0
    }
}

Describe 'Outdated scoop apps are read from what scoop status returns (#711)' -Tag 'Light', 'Module' {
    BeforeAll {
        # Rows as scoop builds them, after a message it writes to the host.
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
            Write-Host "WARN  Scoop bucket(s) out of date. Run 'scoop update' to get the latest changes."
            foreach ($row in $script:rows) {
                [pscustomobject][ordered]@{ Name = $row[0]; 'Installed Version' = $row[1]; 'Latest Version' = $row[2]; 'Missing Dependencies' = ''; Info = $row[3] } |
                    Add-Member -TypeName ScoopStatus -PassThru
            }
        }
        $script:GetIndex = { InModule { (Get-PackageUpdateIndex -Installers 'scoop')['scoop'] } }
    }

    It 'finds each outdated app with both versions, whatever the length of its name' {
        $script:rows = @(@('ripgrep', '14.1.0', '14.1.1', ''), @('VisualStudio2026Enterprise', '1.106.000', '1.107.000', ''))
        $map = & $script:GetIndex
        $map.Keys.Count | Should -Be 2
        $map['ripgrep'].Installed | Should -Be '14.1.0'
        $map['ripgrep'].Available | Should -Be '14.1.1'
        $map['visualstudio2026enterprise'].Available | Should -Be '1.107.000'
    }

    It 'counts an app once when it is listed as a global and as a user install, even if only one is outdated' {
        $script:rows = @(@('adb', '36.0.0', '37.0.0', ''), @('adb', '37.0.0', '', 'Install failed'))
        $map = & $script:GetIndex
        $map.Keys.Count | Should -Be 1
        $map['adb'].Available | Should -Be '37.0.0'
    }

    It 'leaves out an app that has nothing to update: <Info>' -ForEach @(
        @{ Latest = ''; Info = 'Install failed, Manifest removed' }
        @{ Latest = '2.0'; Info = 'Held package' }
    ) {
        $script:rows = @(, @('tool', '1.0', $Latest, $Info))
        (& $script:GetIndex).Keys.Count | Should -Be 0
    }

    It 'is empty when scoop has only a message' {
        $script:rows = @()
        (& $script:GetIndex).Keys.Count | Should -Be 0
    }

    It 'Update-Package previews the update instead of calling the app up to date' {
        $script:rows = @(, @('ripgrep', '14.1.0', '14.1.1', ''))
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-OtherInstall { }
        $packages = @([Package]@{ Name = 'ripgrep'; Installer = 'scoop'; Id = 'main/ripgrep' }, [Package]@{ Name = 'jq'; Installer = 'scoop'; Id = 'main/jq' })
        $results = InModule { param($p) Invoke-PackageUpdate -Packages $p -Bundle 'T' -WhatIf 6>$null } @(, $packages)
        $outdated = $results | Where-Object Name -EQ 'ripgrep'
        $outdated.Status | Should -Be 'Updated'
        $outdated.VersionFrom | Should -Be '14.1.0'
        $outdated.VersionTo | Should -Be '14.1.1'
        ($results | Where-Object Name -EQ 'jq').Status | Should -Be 'AlreadyLatest'
    }
}

Describe 'Resolve-PackageVersionInfo' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:index = @{
            winget = @{
                'anthropic.claude' = @{ Installed = '1.9659.2'; Available = '1.9712.0' }
                'warp.warp'        = @{ Installed = '0.2026.05.27'; Available = '' }
            }
            scoop = @{
                'ripgrep' = @{ Installed = '14.1.0'; Available = '14.1.1' }
            }
            dotnetTool = @{
                'aspire.cli' = @{ Installed = '9.0.0'; Available = '' }
            }
        }
    }

    It 'reports UpdateAvailable=true with both versions when a newer version exists' {
        $pkg = [pscustomobject]@{ Installer = 'winget'; Id = 'Anthropic.Claude' }
        $info = InModule { param($p, $i) Resolve-PackageVersionInfo -Package $p -Index $i } @($pkg, $script:index)

        $info.Present         | Should -BeTrue
        $info.UpdateAvailable | Should -BeTrue
        $info.Installed       | Should -Be '1.9659.2'
        $info.Available       | Should -Be '1.9712.0'
    }

    It 'reports UpdateAvailable=false when the installed version is already current' {
        $pkg = [pscustomobject]@{ Installer = 'winget'; Id = 'Warp.Warp' }
        $info = InModule { param($p, $i) Resolve-PackageVersionInfo -Package $p -Index $i } @($pkg, $script:index)

        $info.Present         | Should -BeTrue
        $info.UpdateAvailable | Should -BeFalse
    }

    It 'reports Present=false for a package absent from a winget map' {
        $pkg = [pscustomobject]@{ Installer = 'winget'; Id = 'Not.Installed' }
        $info = InModule { param($p, $i) Resolve-PackageVersionInfo -Package $p -Index $i } @($pkg, $script:index)

        $info.Present | Should -BeFalse
    }

    It 'keys scoop by the bare app name (strips the bucket prefix)' {
        $pkg = [pscustomobject]@{ Installer = 'scoop'; Id = 'MarkMichaelis/ripgrep' }
        # rename the map key to the bare app so the lookup must strip the prefix
        $info = InModule { param($p, $i) Resolve-PackageVersionInfo -Package $p -Index $i } @($pkg, $script:index)

        $info.UpdateAvailable | Should -BeTrue
        $info.Available       | Should -Be '14.1.1'
    }

    It 'returns UpdateAvailable=null (unknown) for dotnetTool' {
        $pkg = [pscustomobject]@{ Installer = 'dotnetTool'; Id = 'Aspire.Cli' }
        $info = InModule { param($p, $i) Resolve-PackageVersionInfo -Package $p -Index $i } @($pkg, $script:index)

        $info.Present         | Should -BeTrue
        $info.UpdateAvailable | Should -BeNullOrEmpty
    }

    It 'returns all-unknown when the installer was not probed at all' {
        $pkg = [pscustomobject]@{ Installer = 'choco'; Id = 'nodejs' }
        $info = InModule { param($p, $i) Resolve-PackageVersionInfo -Package $p -Index $i } @($pkg, $script:index)

        $info.Present         | Should -BeNullOrEmpty
        $info.UpdateAvailable | Should -BeNullOrEmpty
    }
}

Describe 'An engine that cannot answer is not one with nothing to update (#727)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:made = @('scoop', 'npm.cmd' | Where-Object { -not (Get-Command $_ -ErrorAction Ignore) })
        foreach ($name in $script:made) { Set-Item "function:global:$name" { } }
    }
    AfterAll { foreach ($name in $script:made) { Remove-Item "function:global:$name" -ErrorAction Ignore } }

    It 'leaves scoop out when scoop status fails' {
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop { throw 'broken' }
        (InModule { Get-PackageUpdateIndex -Installers 'scoop' }).ContainsKey('scoop') | Should -BeFalse
    }

    It 'does not call a held or broken scoop app current' {
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop {
            [pscustomobject]@{ Name = 'held'; 'Installed Version' = '1'; 'Latest Version' = '2'; Info = 'Held package' }
            [pscustomobject]@{ Name = 'broken'; 'Installed Version' = '1'; 'Latest Version' = ''; Info = 'Install failed' }
            [pscustomobject]@{ Name = 'old'; 'Installed Version' = '1'; 'Latest Version' = '2'; Info = '' }
        }
        $unsure = (InModule { Get-PackageUpdateIndex -Installers 'scoop' }).Unsure
        $unsure.Keys | Sort-Object | Should -Be 'scoop|broken', 'scoop|held'
    }

    It 'does not call a package current that choco could not look up' {
        $made = if (-not (Get-Command choco -ErrorAction Ignore)) { function global:choco { } $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ChocoLocalOnlyArgument { }
        Mock -ModuleName MarkMichaelis.ScoopBucket choco { $global:LASTEXITCODE = 0; if ($args[0] -eq 'list') { 'a|1'; 'b|1' } else { 'a|1|1|false' } }
        $unsure = (InModule { Get-PackageUpdateIndex -Installers 'choco' }).Unsure
        if ($made) { Remove-Item function:global:choco }
        $unsure.Keys | Should -Be 'choco|a'
    }

    It 'leaves npm out when it answers with an error, and keeps an empty answer' {
        Mock -ModuleName MarkMichaelis.ScoopBucket npm.cmd { '{ "error": { "code": "ENOTFOUND" } }' }
        (InModule { Get-PackageUpdateIndex -Installers 'npmGlobal' }).ContainsKey('npmGlobal') | Should -BeFalse
        Mock -ModuleName MarkMichaelis.ScoopBucket npm.cmd { '{}' }
        (InModule { Get-PackageUpdateIndex -Installers 'npmGlobal' }).ContainsKey('npmGlobal') | Should -BeTrue
    }
}
