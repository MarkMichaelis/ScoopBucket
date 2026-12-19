#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the Claude Office add-in entries in MicrosoftOffice365
    (#663).

.DESCRIPTION
    Anthropic ships the Claude Office add-ins through Microsoft AppSource:

      - "Claude for Microsoft 365" (WA200010725): one listing, Excel +
        PowerPoint + Word.
      - "Claude for Outlook" (WA200010724).

    There is no silent install, so the entries open the listing and detect
    the result. Detection is the behavior worth pinning. On a real PC
    (DAKAR, 2026-12-15) the WEF registry held only add-in ids -- no
    "Claude"/"Anthropic" text -- so the old registry-text check never saw an
    installed add-in. The real signals are in Office's per-user add-in cache
    (%LOCALAPPDATA%\Microsoft\Office\16.0\Wef):

      - ExtendedManifest\<id>_<version>_<locale>: names the app domain
        pivot.claude.ai (binary / UTF-16 content).
      - AppCommands\18.0\<id>18.0<App><locale>: one file per Office app.

    These tests build that cache layout in TestDrive, point LOCALAPPDATA at
    it, and run the real VerifyScript.

    Tagged 'Light' -- no install side effects.
#>

BeforeAll {
    $script:moduleRoot = Resolve-Path (Join-Path $PSScriptRoot '..\..\module\MarkMichaelis.ScoopBucket')
    $script:psd1       = Join-Path $script:moduleRoot 'MarkMichaelis.ScoopBucket.psd1'
    if (Test-Path $script:psd1) { Import-Module $script:psd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }
    . (Join-Path $script:moduleRoot 'Classes\Package.ps1')
    . (Join-Path $script:moduleRoot 'Private\Get-BundlePackageObjects.ps1')

    $script:officePkgs = @(Get-BundlePackageObjects -BundlePath (Join-Path $PSScriptRoot 'MicrosoftOffice365.ps1'))
    $script:m365 = $script:officePkgs | Where-Object Name -EQ 'Claude for Excel, PowerPoint and Word'
    $script:outlook = $script:officePkgs | Where-Object Name -EQ 'Claude for Outlook'

    $script:claudeGuid = '29673e3c-d826-4f00-92ee-162334a52b1a'

    function script:New-FakeWef {
        # Builds an Office add-in cache under $Root for one add-in id.
        param(
            [string]$Root,
            [string]$Id,
            [string[]]$Apps,
            [string]$AppDomain = 'https://pivot.claude.ai',
            [string]$ManifestHost = 'Workbook',
            [string]$ManifestFolder = 'ExtendedManifest'
        )
        $wef = Join-Path $Root 'Microsoft\Office\16.0\Wef'
        $manifestDir = Join-Path $wef "{1E5551C8-7902-47DA-9E85-4589DDFB27CE}\abc==\$ManifestFolder"
        $commandsDir = Join-Path $wef 'AppCommands\18.0'
        New-Item -ItemType Directory -Path $manifestDir, $commandsDir -Force | Out-Null
        # UTF-16, as the real cache files are.
        $manifest = Join-Path $manifestDir "$($Id)_1.0.0.8_en-US"
        $script:lastManifest = $manifest
        [IO.File]::WriteAllText($manifest, "{`"AppDomains`":[`"$AppDomain`"],`"Hosts`":[`"$ManifestHost`"]}", [Text.Encoding]::Unicode)
        foreach ($app in $Apps) {
            Set-Content -LiteralPath (Join-Path $commandsDir "$($Id)18.0$($app)en-US") -Value 'x'
        }
    }
}

Describe 'MicrosoftOffice365: Claude add-in entries' -Tag 'Light','Bundle' {

    It 'replaces the Excel-only entry with one for Excel, PowerPoint and Word' {
        $script:m365 | Should -Not -BeNullOrEmpty
        $script:officePkgs.Name | Should -Not -Contain 'Claude for Excel'
    }

    It 'opens the Claude for Microsoft 365 listing (WA200010725)' {
        $script:m365.CustomInstallScript.ToString() | Should -Match 'WA200010725'
    }

    It 'has a Claude for Outlook entry that opens its own listing (WA200010724)' {
        $script:outlook | Should -Not -BeNullOrEmpty
        $script:outlook.CustomInstallScript.ToString() | Should -Match 'WA200010724'
    }

    It 'does not make Outlook''s add-in pull in desktop Office (it also runs in Outlook on the web)' {
        @($script:outlook.DependsOn) | Should -BeNullOrEmpty
    }
}

Describe 'Claude for Excel, PowerPoint and Word: detection' -Tag 'Light','Bundle' {

    BeforeEach {
        $script:savedLocalAppData = $env:LOCALAPPDATA
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null
        $env:LOCALAPPDATA = $script:root
    }
    AfterEach { $env:LOCALAPPDATA = $script:savedLocalAppData }

    It 'is not installed when Office has no add-in cache' {
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }

    It 'is installed when the Claude add-in is in Excel, PowerPoint and Word' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel','Word','PowerPoint'
        & $script:m365.VerifyScript $script:m365 | Should -BeTrue
    }

    It 'is not installed when only Excel has it (the DAKAR state)' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel'
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }

    It 'matches by app domain, not by a known id (AppSource asset ids differ per listing)' {
        New-FakeWef -Root $script:root -Id 'wa200010725' -Apps 'Excel','Word','PowerPoint'
        & $script:m365.VerifyScript $script:m365 | Should -BeTrue
    }

    It 'finds the manifest in a classic "Manifests" cache folder too' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel','Word','PowerPoint' -ManifestFolder 'Manifests'
        & $script:m365.VerifyScript $script:m365 | Should -BeTrue
    }

    It 'reads a manifest that a running Office app holds open for writing' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel','Word','PowerPoint'
        $held = [IO.File]::Open($script:lastManifest, 'Open', 'ReadWrite', 'Read')
        try { & $script:m365.VerifyScript $script:m365 | Should -BeTrue }
        finally { $held.Dispose() }
    }

    It 'does not throw on a cache file it cannot open' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel','Word','PowerPoint'
        $held = [IO.File]::Open($script:lastManifest, 'Open', 'ReadWrite', 'None')
        try { { & $script:m365.VerifyScript $script:m365 } | Should -Not -Throw }
        finally { $held.Dispose() }
    }

    It 'ignores another add-in in all three apps' {
        New-FakeWef -Root $script:root -Id 'some-other-addin' -Apps 'Excel','Word','PowerPoint' -AppDomain 'https://example.com'
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }
}

Describe 'Claude for Outlook: detection' -Tag 'Light','Bundle' {

    BeforeEach {
        $script:savedLocalAppData = $env:LOCALAPPDATA
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null
        $env:LOCALAPPDATA = $script:root
    }
    AfterEach { $env:LOCALAPPDATA = $script:savedLocalAppData }

    It 'is not installed when nothing is cached' {
        & $script:outlook.VerifyScript $script:outlook | Should -BeFalse
    }

    It 'is not installed when only the Excel, PowerPoint and Word add-in is cached' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel','Word','PowerPoint'
        & $script:outlook.VerifyScript $script:outlook | Should -BeFalse
    }

    It 'is installed when classic Outlook cached a Claude manifest for the Mailbox host' {
        New-FakeWef -Root $script:root -Id 'wa200010724' -Apps @() -ManifestHost 'Mailbox'
        & $script:outlook.VerifyScript $script:outlook | Should -BeTrue
    }

    It 'is installed when classic Outlook has a Claude AppCommands file' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Outlook'
        & $script:outlook.VerifyScript $script:outlook | Should -BeTrue
    }

    It 'is installed when new Outlook cached the Claude app domain' {
        $cache = Join-Path $script:root 'Packages\Microsoft.OutlookForWindows_8wekyb3d8bbwe\LocalCache\addins'
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $cache 'addins.json') -Value '{"url":"https://pivot.claude.ai/?m=outlook-1.0.0.5"}'
        & $script:outlook.VerifyScript $script:outlook | Should -BeTrue
    }

    It 'ignores another add-in in new Outlook' {
        $cache = Join-Path $script:root 'Packages\Microsoft.OutlookForWindows_8wekyb3d8bbwe\LocalCache\addins'
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $cache 'addins.json') -Value '{"url":"https://example.com/addin"}'
        & $script:outlook.VerifyScript $script:outlook | Should -BeFalse
    }
}

Describe 'Claude add-ins: the browser step' -Tag 'Light','Bundle' {

    BeforeEach {
        $script:savedLocalAppData = $env:LOCALAPPDATA
        $script:savedCI = $env:CI
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null
        $env:LOCALAPPDATA = $script:root
        Mock Start-Process {}
        Mock Start-Sleep {}
    }
    AfterEach {
        $env:LOCALAPPDATA = $script:savedLocalAppData
        $env:CI = $script:savedCI
    }

    It '<Name> never opens a browser or waits in a non-interactive run' -ForEach @(
        @{ Name = 'Claude for Excel, PowerPoint and Word' }
        @{ Name = 'Claude for Outlook' }
    ) {
        $env:CI = 'true'
        $pkg = $script:officePkgs | Where-Object Name -EQ $Name
        & $pkg.CustomInstallScript $pkg 3>$null
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }

    It '<Name> does not open the page again once it was opened on this PC' -ForEach @(
        @{ Name = 'Claude for Excel, PowerPoint and Word'; Marker = 'ClaudeForMicrosoft365.opened' }
        @{ Name = 'Claude for Outlook';                    Marker = 'ClaudeForOutlook.opened' }
    ) {
        # The marker branch runs before the non-interactive guard, so it is
        # reachable in CI; its warning text tells the two apart.
        $env:CI = 'true'
        $markerDir = Join-Path $script:root 'MarkMichaelis.ScoopBucket'
        New-Item -ItemType Directory -Path $markerDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $markerDir $Marker) -Value 'opened'
        $pkg = $script:officePkgs | Where-Object Name -EQ $Name
        $warned = & $pkg.CustomInstallScript $pkg 3>&1 | Out-String
        $warned | Should -Match 'not detected'
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }
}
