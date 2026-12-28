#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior tests for the Claude and ChatGPT Office add-in entries in
    MicrosoftOffice365 (#663, #766).

.DESCRIPTION
    Anthropic ships the Claude Office add-ins through Microsoft AppSource:

      - "Claude for Microsoft 365" (WA200010725): one listing, Excel +
        PowerPoint + Word.
      - "Claude for Outlook" (WA200010724).

    OpenAI ships one, "ChatGPT" (WA200010215): Excel + PowerPoint + Word. It
    shares the Claude entry's install and detection scripts and is optional.

    There is no silent install, so the entries open the listing and detect
    the result. Detection is the behavior worth pinning. On a real PC
    (DAKAR, 2026-12-15) the WEF registry held only add-in ids -- no
    "Claude"/"Anthropic" text -- so the old registry-text check never saw an
    installed add-in. The real signals are in Office's per-user add-in cache
    (%LOCALAPPDATA%\Microsoft\Office\16.0\Wef):

      - ExtendedManifest\<id>_<version>_<locale>: names the app domain
        pivot.claude.ai (binary / UTF-16 content).
      - AppCommands\18.0\<id>18.0<App><locale>: one file per Office app.
        Its contents name pivot.claude.ai too.

    A second DAKAR run (2026-12-19) showed the ExtendedManifest files can be
    253-byte stubs that do NOT name the domain, while the AppCommands files
    do. The -StubManifest cases pin that real layout.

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

    $script:chatgpt = $script:officePkgs | Where-Object Name -EQ 'ChatGPT for Excel, PowerPoint and Word'

    $script:claudeGuid = '29673e3c-d826-4f00-92ee-162334a52b1a'

    function script:New-FakeWef {
        # Builds an Office add-in cache under $Root for one add-in id.
        param(
            [string]$Root,
            [string]$Id,
            [string[]]$Apps,
            [string]$AppDomain = 'https://pivot.claude.ai',
            [string]$ManifestHost = 'Workbook',
            [string]$ManifestFolder = 'ExtendedManifest',
            # A stub manifest without the app domain, as seen on DAKAR; the
            # AppCommands files then carry the domain instead.
            [switch]$StubManifest
        )
        $wef = Join-Path $Root 'Microsoft\Office\16.0\Wef'
        $manifestDir = Join-Path $wef "{1E5551C8-7902-47DA-9E85-4589DDFB27CE}\abc==\$ManifestFolder"
        $commandsDir = Join-Path $wef 'AppCommands\18.0'
        New-Item -ItemType Directory -Path $manifestDir, $commandsDir -Force | Out-Null
        # UTF-16, as the real cache files are.
        $manifest = Join-Path $manifestDir "$($Id)_1.0.0.8_en-US"
        $script:lastManifest = $manifest
        $manifestText = if ($StubManifest) { '{"DisplayName":"Claude"}' } else { "{`"AppDomains`":[`"$AppDomain`"],`"Hosts`":[`"$ManifestHost`"]}" }
        [IO.File]::WriteAllText($manifest, $manifestText, [Text.Encoding]::Unicode)
        $commandText = if ($StubManifest) { "{`"SourceLocation`":`"$AppDomain/taskpane`"}" } else { 'x' }
        foreach ($app in $Apps) {
            [IO.File]::WriteAllText((Join-Path $commandsDir "$($Id)18.0$($app)en-US"), $commandText, [Text.Encoding]::Unicode)
        }
    }
}

Describe 'MicrosoftOffice365: Claude add-in entries' -Tag 'Light','Bundle' {

    It 'replaces the Excel-only entry with one for Excel, PowerPoint and Word' {
        $script:m365 | Should -Not -BeNullOrEmpty
        $script:officePkgs.Name | Should -Not -Contain 'Claude for Excel'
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

    It 'matches an add-in id that ends in digits by its manifest' {
        New-FakeWef -Root $script:root -Id '29673e3c-d826-4f00-92ee-162334a52b15' -Apps 'Excel','Word','PowerPoint'
        & $script:m365.VerifyScript $script:m365 | Should -BeTrue
    }

    It 'is installed when the manifests are stubs and the AppCommands files name the app domain (the real DAKAR layout)' {
        New-FakeWef -Root $script:root -Id 'wa200010725' -Apps 'Excel','Word','PowerPoint' -StubManifest
        & $script:m365.VerifyScript $script:m365 | Should -BeTrue
    }

    It 'is not installed when, with stub manifests, only Excel has it' {
        New-FakeWef -Root $script:root -Id 'wa200009404' -Apps 'Excel' -StubManifest
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }

    It 'ignores another add-in''s AppCommands files when the manifests are stubs' {
        New-FakeWef -Root $script:root -Id 'some-other-addin' -Apps 'Excel','Word','PowerPoint' -AppDomain 'https://example.com' -StubManifest
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }

    It 'does not count an app''s shared ribbon cache file as that app having the add-in' {
        New-FakeWef -Root $script:root -Id 'wa200010725' -Apps 'Excel','Word' -StubManifest
        $commandsDir = Join-Path $script:root 'Microsoft\Office\16.0\Wef\AppCommands\18.0'
        Set-Content -LiteralPath (Join-Path $commandsDir 'PowerPoint.RibbonCache') -Value 'https://pivot.claude.ai'
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }
}

Describe 'ChatGPT for Excel, PowerPoint and Word: detection (#766)' -Tag 'Light','Bundle' {

    BeforeEach {
        $script:savedLocalAppData = $env:LOCALAPPDATA
        $script:root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:root | Out-Null
        $env:LOCALAPPDATA = $script:root
        $script:chatgptCache = @{ Root = $script:root; Id = 'cba9fc06-6fc9-492e-9525-923870a3b909'; AppDomain = 'https://bps.openai.com' }
    }
    AfterEach { $env:LOCALAPPDATA = $script:savedLocalAppData }

    It 'is installed when ChatGPT is in all three apps, which does not make Claude installed' {
        New-FakeWef @script:chatgptCache -Apps 'Excel','Word','PowerPoint' -StubManifest
        & $script:chatgpt.VerifyScript $script:chatgpt | Should -BeTrue
        & $script:m365.VerifyScript $script:m365 | Should -BeFalse
    }

    It 'is not installed when only Claude is in all three apps' {
        New-FakeWef -Root $script:root -Id $script:claudeGuid -Apps 'Excel','Word','PowerPoint' -StubManifest
        & $script:chatgpt.VerifyScript $script:chatgpt | Should -BeFalse
    }

    It 'is not installed when Word lacks it' {
        New-FakeWef @script:chatgptCache -Apps 'Excel','PowerPoint' -StubManifest
        & $script:chatgpt.VerifyScript $script:chatgpt | Should -BeFalse
    }

    It 'ignores another publisher''s add-in that calls OpenAI' {
        New-FakeWef -Root $script:root -Id 'some-other-addin' -Apps 'Excel','Word','PowerPoint' -AppDomain 'https://api.openai.com' -StubManifest
        & $script:chatgpt.VerifyScript $script:chatgpt | Should -BeFalse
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

    It 'is installed when an AppSource-id manifest names the domain and the Outlook AppCommands file does not' {
        New-FakeWef -Root $script:root -Id 'wa200010724' -Apps 'Outlook' -ManifestHost 'MailApp'
        & $script:outlook.VerifyScript $script:outlook | Should -BeTrue
    }

    It 'is installed when the manifest is a stub and the Outlook AppCommands file names the app domain' {
        New-FakeWef -Root $script:root -Id 'wa200010724' -Apps 'Outlook' -StubManifest
        & $script:outlook.VerifyScript $script:outlook | Should -BeTrue
    }

    It 'is not installed when, with a stub manifest, only Excel has a Claude AppCommands file' {
        New-FakeWef -Root $script:root -Id 'wa200009404' -Apps 'Excel' -StubManifest
        & $script:outlook.VerifyScript $script:outlook | Should -BeFalse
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

Describe 'Office add-ins: the browser step' -Tag 'Light','Bundle' {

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
        @{ Name = 'Claude for Excel, PowerPoint and Word'; Listing = 'WA200010725' }
        @{ Name = 'Claude for Outlook'; Listing = 'WA200010724' }
        @{ Name = 'ChatGPT for Excel, PowerPoint and Word'; Listing = 'WA200010215' }
    ) {
        $env:CI = 'true'
        $pkg = $script:officePkgs | Where-Object Name -EQ $Name
        $warned = & $pkg.CustomInstallScript $pkg 3>&1 | Out-String -Width 500
        # It names its own listing, and only that one.
        [regex]::Matches($warned, 'WA\d+').Value | Should -Be $Listing
        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Start-Sleep -Times 0 -Exactly
    }

    It '<Name> does not open the page again once it was opened on this PC' -ForEach @(
        @{ Name = 'Claude for Excel, PowerPoint and Word'; Marker = 'ClaudeForMicrosoft365.opened' }
        @{ Name = 'Claude for Outlook';                    Marker = 'ClaudeForOutlook.opened' }
        @{ Name = 'ChatGPT for Excel, PowerPoint and Word'; Marker = 'ChatGPTForMicrosoft365.opened' }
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

Describe 'Office add-ins in the install list (#663, #766)' -Tag 'Light','Bundle' {
    # Built from this bucket, as Install-Package -DryRun opens it.
    BeforeAll {
        $bucket = Split-Path -Parent $PSScriptRoot
        $script:M = Get-Module MarkMichaelis.ScoopBucket
        $savedData = $env:Data
        try {
            $env:Data = 'C:\Data'
            $script:State = & $script:M {
                param($b)
                New-PickerState -Catalog (Get-PackageCatalog -BucketPath $b)
            } $bucket
        } finally { $env:Data = $savedData }

        function script:Get-SubNodes([object]$Node) {
            if ($Node.Kind -eq 'Group') { @($Node.Children) }
            else { @(& $script:M { param($n) Get-PickerSubItems -Node $n } $Node) }
        }
        # Every node with this name, anywhere in the tree.
        function script:Find-Node([string]$Name) {
            $found = [System.Collections.Generic.List[object]]::new()
            $seen = [System.Collections.Generic.HashSet[string]]::new()
            $queue = [System.Collections.Generic.Queue[object]]::new()
            foreach ($r in $script:State.Catalog.Roots) { $queue.Enqueue($r) }
            while ($queue.Count -gt 0) {
                $n = $queue.Dequeue()
                if (-not $seen.Add([string][Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($n))) { continue }
                if ($n.Name -eq $Name) { $found.Add($n) }
                foreach ($c in (Get-SubNodes $n)) { if ($c) { $queue.Enqueue($c) } }
            }
            $found
        }
        $script:office  = @(Find-Node 'Microsoft 365 Apps for Enterprise') | Select-Object -First 1
        $script:claude  = @(Find-Node 'Claude Desktop') | Select-Object -First 1
        $script:chatApp = @(Find-Node 'ChatGPT') | Select-Object -First 1
        $script:addins  = @(Find-Node 'Microsoft 365 Add-in Apps') | Select-Object -First 1
        $script:toggle  = { param($state, $node) & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $node }
    }

    It 'finds Office and Claude Desktop in the list' {
        $script:office | Should -Not -BeNullOrEmpty
        $script:claude | Should -Not -BeNullOrEmpty
    }

    It 'shows the add-ins in one group of the Office 365 group, not under Office or the CLI shims (#695)' {
        @(Find-Node 'Microsoft 365 Add-in Apps').Count | Should -Be 1
        $script:addins.Kind | Should -Be 'Group'
        $script:addins.Children.Name | Should -Be @('Claude for Excel, PowerPoint and Word', 'Claude for Outlook', 'ChatGPT for Excel, PowerPoint and Word')
        $group = @(Find-Node 'Microsoft Office 365') | Select-Object -First 1
        $group.Children.Name | Should -Contain 'Microsoft 365 Add-in Apps'
        $all = @(Find-Node 'Microsoft 365 Apps for Enterprise')
        $all.Count | Should -BeGreaterThan 1 -Because 'the CLI shims show Office as what they need'
        foreach ($office in $all) { @(Get-SubNodes $office).Name | Should -Be @('Chocolatey') }
    }

    It 'checks and unchecks the default add-ins with Office, and lets one be turned off alone (#695)' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c } $script:State.Catalog
        $ids = @($script:addins.Children | Where-Object Default | ForEach-Object Identity)
        $ids.Count | Should -Be 2
        & $script:toggle $state $script:office
        foreach ($id in $ids) { $state.Selected.Contains($id) | Should -BeFalse }
        & $script:toggle $state $script:office
        foreach ($id in $ids) { $state.Selected.Contains($id) | Should -BeTrue }
        & $script:toggle $state $script:addins.Children[1]
        $state.Selected.Contains($script:office.Identity) | Should -BeTrue
        @(& $script:M { param($s) Get-PickerSkippedCompanions -State $s -Bundle 'MicrosoftOffice365' } $state) | Sort-Object | Should -Be @('ChatGPT for Excel, PowerPoint and Word', 'Claude for Outlook')
    }

    It 'offers the ChatGPT add-in unchecked, under Office and under ChatGPT, the same checkbox (#766)' {
        $underOffice = @(Get-SubNodes $script:addins) | Where-Object Name -EQ 'ChatGPT for Excel, PowerPoint and Word'
        $underChat   = @(Get-SubNodes $script:chatApp) | Where-Object Name -EQ 'ChatGPT for Excel, PowerPoint and Word'
        $underChat.Role | Should -Be 'Companion'
        $underChat.Identity | Should -Be $underOffice.Identity
        $script:State.Selected.Contains($underOffice.Identity) | Should -BeFalse
    }

    It 'leaves the ChatGPT add-in unchecked when <App> is turned off and on, and skips it (#766)' -ForEach @(
        @{ App = 'Office';  Bundle = 'MicrosoftOffice365' }
        @{ App = 'ChatGPT'; Bundle = 'AIAgents' }
    ) {
        $state = & $script:M { param($c) New-PickerState -Catalog $c } $script:State.Catalog
        $node = if ($App -eq 'Office') { $script:office } else { $script:chatApp }
        $id = (@(Get-SubNodes $script:addins) | Where-Object Name -EQ 'ChatGPT for Excel, PowerPoint and Word').Identity
        & $script:toggle $state $node
        & $script:toggle $state $node
        $state.Selected.Contains($node.Identity) | Should -BeTrue
        $state.Selected.Contains($id) | Should -BeFalse
        @(& $script:M { param($s, $b) Get-PickerSkippedCompanions -State $s -Bundle $b } $state $Bundle) | Should -Contain 'ChatGPT for Excel, PowerPoint and Word'
    }

    It 'installing <Name> by name leaves the ChatGPT add-in out (#766)' -ForEach @(
        @{ Name = 'Microsoft 365 Apps for Enterprise'; Bundle = 'client/MicrosoftOffice365.ps1' }
        @{ Name = 'ChatGPT'; Bundle = 'AIAgents.ps1' }
    ) {
        $pkgs = @(Get-BundlePackageObjects -BundlePath (Join-Path (Split-Path -Parent $PSScriptRoot) $Bundle))
        @(& $script:M { param($p, $n) Get-OptionalCompanionSkip -Packages $p -Name $n } $pkgs @($Name)) | Should -Contain 'ChatGPT for Excel, PowerPoint and Word'
    }

    It '<Name> is a companion of Office, on by default' -ForEach @(
        @{ Name = 'Claude for Excel, PowerPoint and Word' }
        @{ Name = 'Claude for Outlook' }
    ) {
        $sub = @(Get-SubNodes $script:addins) | Where-Object Name -EQ $Name
        $sub | Should -Not -BeNullOrEmpty
        $sub.Role | Should -Be 'Companion'
        $script:State.Selected.Contains($sub.Identity) | Should -BeTrue
    }

    It '<Name> is also a sub-item of Claude Desktop, the same checkbox' -ForEach @(
        @{ Name = 'Claude for Excel, PowerPoint and Word' }
        @{ Name = 'Claude for Outlook' }
    ) {
        $underClaude = @(Get-SubNodes $script:claude) | Where-Object Name -EQ $Name
        $underOffice = @(Get-SubNodes $script:addins) | Where-Object Name -EQ $Name
        $underClaude | Should -Not -BeNullOrEmpty
        $underClaude.Role | Should -Be 'Companion'
        $underClaude.Identity | Should -Be $underOffice.Identity
    }

    It 'shows Office as the dependency of the Excel, PowerPoint and Word add-in under Claude Desktop' {
        $addin = @(Get-SubNodes $script:claude) | Where-Object Name -EQ 'Claude for Excel, PowerPoint and Word'
        $dep = @(Get-SubNodes $addin) | Where-Object Name -EQ 'Microsoft 365 Apps for Enterprise'
        $dep | Should -Not -BeNullOrEmpty
        $dep.Role | Should -Be 'Dependency'
        $dep.Identity | Should -Be $script:office.Identity
    }

    It 'lists Office as an item of its own in the Office group, not in AI Agents' {
        $aiAgents = @(Find-Node 'AI Agents') | Where-Object Kind -EQ 'Group' | Select-Object -First 1
        $aiAgents | Should -Not -BeNullOrEmpty
        @($aiAgents.Children).Name | Should -Not -Contain 'Microsoft 365 Apps for Enterprise'
        @(Find-Node 'Microsoft 365 Apps for Enterprise' | Where-Object { -not $_.Role }).Count | Should -BeGreaterThan 0
    }

    It 'leaves unchecked add-ins out of the Office install even when the Office CLI shims need Office' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c } $script:State.Catalog
        $names = 'Claude for Excel, PowerPoint and Word', 'Claude for Outlook'
        foreach ($name in $names) {
            $node = @(Get-SubNodes $script:addins) | Where-Object Name -EQ $name
            [void]$state.Selected.Remove($node.Identity)
        }
        $skip = @(& $script:M { param($s) Get-PickerSkippedCompanions -State $s -Bundle 'MicrosoftOffice365' } $state)
        foreach ($name in $names) { $skip | Should -Contain $name }
    }

    It 'does not install Office for Claude Desktop when the add-ins and Office are unchecked' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c } $script:State.Catalog
        $officeId = $script:office.Identity
        $shims = @(Find-Node 'Microsoft Office CLI shims') | Select-Object -First 1
        foreach ($id in @($officeId, $shims.Identity) + @(Get-SubNodes $script:addins | ForEach-Object Identity)) { [void]$state.Selected.Remove($id) }
        $state.Selected.Contains($script:claude.Identity) | Should -BeTrue
        & $script:M { param($s) Update-PickerRequired -State $s } $state
        $state.Required.Contains($officeId) | Should -BeFalse
    }

    It 'does not list the add-ins as top-level items of a group' {
        foreach ($name in 'Claude for Excel, PowerPoint and Word', 'Claude for Outlook', 'ChatGPT for Excel, PowerPoint and Word') {
            foreach ($n in (Find-Node $name)) { $n.Role | Should -Not -BeNullOrEmpty -Because "$name is only ever a sub-item" }
        }
    }
}
