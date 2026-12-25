#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# R in the package list marks an installed app for removal (#697). Nothing here
# uninstalls anything: the engines are mocked, or the run is -DryRun.
#
# Fixture: Main.ps1 at the bucket root, and five bare manifests in main\ that
# differ in whether scoop can undo them.
#   runtime   winget            tool      npm, DependsOn runtime
#   suite     winget, Companions addin    addin     npm, DependsOn suite
#   settings  a manifest with an install script and no uninstaller
#   git       Required          scripted  custom, no uninstall script
#   undoable  custom, with an uninstall script

BeforeAll {
    $script:repoRoot = Split-Path -Parent $PSScriptRoot
    $script:psd1 = Join-Path $script:repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $script:psd1 -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket

    $script:bucket = Join-Path ([System.IO.Path]::GetTempPath()) "ScoopBucket-removal-$([guid]::NewGuid().ToString('N'))"
    $folder = Join-Path $script:bucket 'main'
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    Set-Content -LiteralPath (Join-Path $script:bucket 'Main.ps1') -Encoding UTF8 -Value @"
Import-Module '$($script:psd1 -replace "'", "''")' -Force

`$Packages = [Package[]]@(
    [Package]@{ Name = 'runtime';  Installer = 'winget';    Id = 'Test.Runtime' }
    [Package]@{ Name = 'tool';     Installer = 'npmGlobal'; Id = 'tool'; DependsOn = @('runtime') }
    [Package]@{ Name = 'addin';    Installer = 'npmGlobal'; Id = 'addin'; DependsOn = @('suite') }
    [Package]@{ Name = 'suite';    Installer = 'winget';    Id = 'Test.Suite'; Companions = @('addin') }
    [Package]@{ Name = 'settings'; Installer = 'scoop';     Id = 'MarkMichaelis/Settings' }
    [Package]@{ Name = 'git';      Installer = 'winget';    Id = 'Test.Git'; Required = `$true }
    [Package]@{ Name = 'scripted'; Installer = 'custom'; CustomInstallScript = { } }
    [Package]@{ Name = 'undoable'; Installer = 'custom'; CustomInstallScript = { }; CustomUninstallScript = { } }
)

Invoke-PackageInstall -Packages `$Packages -Bundle 'Main'
"@
    $manifest = {
        param([string]$Path, [hashtable]$Extra)
        @{ version = '1.0'; url = @('https://example.invalid/x') } + $Extra | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $Path -Encoding UTF8
    }
    $script = @{ script = @("Write-Host 'x'") }
    & $manifest (Join-Path $script:bucket 'Main.json') @{ installer = $script }
    & $manifest (Join-Path $folder 'Settings.json') @{ installer = $script }
    & $manifest (Join-Path $folder 'OneWay.json') @{ installer = $script }
    & $manifest (Join-Path $folder 'Portable.json') @{ bin = 'x.exe' }
    & $manifest (Join-Path $folder 'OpenSSHServer.json') @{ installer = $script; uninstaller = $script }

    & $manifest (Join-Path $folder 'NeedsSsh.json') @{ installer = $script; depends = @('OpenSSHServer') }

    $script:catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $script:bucket
    $script:allInstalled = @{
        'winget|Test.Runtime' = $true; 'npmGlobal|tool' = $true; 'npmGlobal|addin' = $true; 'winget|Test.Suite' = $true
        'scoop|MarkMichaelis/Settings' = $true; 'winget|Test.Git' = $true; 'Main|scripted' = $true; 'Main|undoable' = $true
        'manifest|OneWay' = $true; 'manifest|Portable' = $true; 'manifest|OpenSSHServer' = $true
    }

    function script:New-State {
        # Everything installed and nothing checked, unless $Installed says otherwise.
        param([hashtable]$Installed = $script:allInstalled)
        $state = & $script:M { param($c, $i) New-PickerState -Catalog $c -Installed $i } $script:catalog $Installed
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $state
        # Open every row, so any item can be under the cursor.
        for ($n = -1; ($rows = & $script:M { param($s) Get-PickerRows -State $s } $state).Count -ne $n;) {
            $n = $rows.Count
            foreach ($r in $rows) { [void]$state.Expanded.Add($r.Path) }
        }
        $state
    }
    function script:Send-Key {
        # Puts the cursor on $On, then presses the key.
        param($State, [ConsoleKey]$Key, [char]$Char = [char]0, [string]$On)
        if ($On) {
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $State
            $State.Cursor = [array]::FindIndex([object[]]$rows, [Predicate[object]] { param($r) $r.Node.Name -eq $On })
            if ($State.Cursor -lt 0) { throw "No row named $On" }
        }
        & $script:M { param($s, $k) Invoke-PickerKey -State $s -Key $k } $State ([ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false))
    }
    function script:Get-Box {
        param($State, [string]$Name)
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $State
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $State (@($rows | Where-Object { $_.Node.Name -eq $Name })[0].Node)
    }
    function script:Get-Screen { param($State, [int]$Width = 79, [int]$Height = 40) & $script:M { param($s, $w, $h) Format-PickerScreen -State $s -Width $w -Height $h } $State $Width $Height }
    function script:Get-Plan { param($State) & $script:M { param($s) Get-PickerPlan -State $s } $State }
}

AfterAll {
    if ($script:bucket -and (Test-Path $script:bucket)) { Remove-Item -LiteralPath $script:bucket -Recurse -Force -ErrorAction Ignore }
}

Describe 'R marks an installed app for removal (#697)' -Tag 'Light', 'Module' {
    BeforeEach { $script:state = New-State }

    It 'marks with <Char> and keeps with a second press' -ForEach @(@{ Char = 'r' }, @{ Char = 'R' }) {
        $null = Send-Key $script:state R $Char -On 'suite'
        Get-Box $script:state 'suite' | Should -BeExactly '[R]'
        (Get-Plan $script:state).RemoveIds | Should -Be @('winget|Test.Suite')
        $null = Send-Key $script:state R $Char -On 'suite'
        Get-Box $script:state 'suite' | Should -Be '[=]'
        (Get-Plan $script:state).RemoveIds | Should -BeNullOrEmpty
    }

    It 'never marks with Space, or by unchecking' {
        $null = Send-Key $script:state Spacebar -On 'suite'
        $null = Send-Key $script:state Spacebar -On 'suite'
        Get-Box $script:state 'suite' | Should -Be '[=]'
        (Get-Plan $script:state).RemoveIds | Should -BeNullOrEmpty
    }

    It 'takes the mark off when Space checks the app' {
        $null = Send-Key $script:state R 'r' -On 'suite'
        $null = Send-Key $script:state Spacebar -On 'suite'
        Get-Box $script:state 'suite' | Should -Be '[x]'
        (Get-Plan $script:state).RemoveIds | Should -BeNullOrEmpty
    }

    It 'takes every mark off with <Char>, which starts over' -ForEach @(@{ Char = 'd' }, @{ Char = 'a' }, @{ Char = 'n' }) {
        $null = Send-Key $script:state R 'r' -On 'suite'
        $null = Send-Key $script:state ([ConsoleKey]$Char.ToUpper()) $Char
        (Get-Plan $script:state).RemoveIds | Should -BeNullOrEmpty
    }

    It 'keeps the mark while Space steps through its group' {
        $null = Send-Key $script:state R 'r' -On 'undoable'
        foreach ($press in 1..4) {
            $null = Send-Key $script:state Spacebar -On 'Main'
            Get-Box $script:state 'undoable' | Should -BeExactly '[R]' -Because "after press $press"
        }
    }

    It 'refuses <On> and says why' -ForEach @(
        @{ On = 'Main';     Why = 'one app at a time' }
        @{ On = 'git';      Why = 'is required' }
        @{ On = 'settings'; Why = 'no uninstaller' }
        @{ On = 'scripted'; Why = 'no uninstaller' }
        @{ On = 'OneWay';   Why = 'no uninstaller' }
    ) {
        $null = Send-Key $script:state R 'r' -On $On
        (Get-Plan $script:state).RemoveIds | Should -BeNullOrEmpty
        ((Get-Screen $script:state).Text -join "`n") | Should -Match $Why
        $null = Send-Key $script:state DownArrow
        ((Get-Screen $script:state).Text -join "`n") | Should -Not -Match $Why -Because 'the message goes with the next key'
    }

    It 'accepts <On>, which has an uninstaller or is only files' -ForEach @(@{ On = 'undoable' }, @{ On = 'Portable' }, @{ On = 'OpenSSHServer' }) {
        $null = Send-Key $script:state R 'r' -On $On
        Get-Box $script:state $On | Should -BeExactly '[R]'
    }

    It 'refuses an app that is not installed, or was installed another way' {
        $state = New-State @{ 'winget|Test.Suite' = 'Elsewhere' }
        $null = Send-Key $state R 'r' -On 'suite'
        $state.Message | Should -Match 'remove it in Windows Settings'
        $null = Send-Key $state R 'r' -On 'runtime'
        $state.Message | Should -Match 'not installed'
        $state.Removed.Count | Should -Be 0
    }

    It 'refuses what a checked app needs, names that app, and leaves the checks alone' {
        $null = Send-Key $script:state Spacebar -On 'tool'
        $null = Send-Key $script:state Spacebar -On 'runtime'
        $null = Send-Key $script:state R 'r' -On 'runtime'
        $script:state.Message | Should -Match 'Uncheck tool first'
        Get-Box $script:state 'runtime' | Should -Be '[x]'
        Get-Box $script:state 'tool' | Should -Be '[x]'
    }

    It 'takes the mark off, and says so, when something checked later needs the app' {
        $null = Send-Key $script:state R 'r' -On 'runtime'
        $null = Send-Key $script:state Spacebar -On 'tool'
        $script:state.Removed.Count | Should -Be 0
        $script:state.Message | Should -Match 'Not removing runtime:'
    }

    It 'never removes what scoop installs for a checked manifest (depends), whichever key comes first' {
        $null = Send-Key $script:state R 'r' -On 'OpenSSHServer'
        $null = Send-Key $script:state Spacebar -On 'NeedsSsh'
        $script:state.Removed.Count | Should -Be 0
        $script:state.Message | Should -Match 'Not removing OpenSSHServer:'
        $null = Send-Key $script:state R 'r' -On 'OpenSSHServer'
        $script:state.Removed.Count | Should -Be 0
        $script:state.Message | Should -Match 'Uncheck NeedsSsh first'
    }

    It 'names every mark that one check takes off' {
        $null = Send-Key $script:state R 'r' -On 'runtime'
        $null = Send-Key $script:state R 'r' -On 'suite'
        $null = & $script:M { param($s) foreach ($n in 'tool', 'addin') { [void]$s.Selected.Add("npmGlobal|$n") }; Update-PickerRequired -State $s } $script:state
        $script:state.Message | Should -Match 'runtime'
        $script:state.Message | Should -Match 'suite'
    }

    It 'unchecks the companions of a marked app but does not remove them' {
        $null = Send-Key $script:state Spacebar -On 'suite'
        Get-Box $script:state 'addin' | Should -Be '[x]'
        $null = Send-Key $script:state R 'r' -On 'suite'
        Get-Box $script:state 'suite' | Should -BeExactly '[R]'
        Get-Box $script:state 'addin' | Should -Be '[=]'
        (Get-Plan $script:state).RemoveIds | Should -Be @('winget|Test.Suite')
    }

    It 'no longer counts a marked app as done in its group' {
        $done = { (& $script:M { param($s) Get-PickerGroupCount -State $s -Node $s.Catalog.Roots[0] } $script:state).Done }
        $before = & $done
        $null = Send-Key $script:state R 'r' -On 'suite'
        & $done | Should -Be ($before - 1)
        Get-Box $script:state 'Main' | Should -Be '[~]'
    }

    It 'leaves the installed required app alone when the run only uninstalls' {
        Get-Box $script:state 'git' | Should -Be '[x]'
        $null = Send-Key $script:state R 'r' -On 'suite'
        Get-Box $script:state 'git' | Should -Be '[=]'
        $plan = Get-Plan $script:state
        $plan.ByBundle.Count | Should -Be 0
        $plan.Required | Should -BeNullOrEmpty
        $plan.Kept | Should -Contain 'git'
    }

    It 'updates the required app again once <Case>' -ForEach @(
        @{ Case = 'something is checked too';  Key = 'Spacebar'; Char = ' '; On = 'undoable' }
        @{ Case = 'the last mark is taken off'; Key = 'R';        Char = 'r'; On = 'suite' }
    ) {
        $null = Send-Key $script:state R 'r' -On 'suite'
        $null = Send-Key $script:state ([ConsoleKey]$Key) $Char -On $On
        Get-Box $script:state 'git' | Should -Be '[x]'
        (Get-Plan $script:state).ByBundle.Values.Names | Should -Contain 'git'
    }

    It 'still installs the required app when it is missing' {
        $state = New-State @{ 'winget|Test.Suite' = $true }
        $null = Send-Key $state R 'r' -On 'suite'
        (Get-Plan $state).ByBundle.Values.Names | Should -Be @('git')
    }

    It 'keeps removals out of everything the plan installs or keeps' {
        $null = Send-Key $script:state R 'r' -On 'suite'
        $null = Send-Key $script:state R 'r' -On 'Portable'
        $plan = Get-Plan $script:state
        $plan.RemoveByBundle.Bundle | Should -Be @('Main')
        $plan.RemoveByBundle.Names | Should -Be @('suite')
        $plan.RemoveManifests | Should -Be @('Portable')
        $plan.Kept | Should -Not -Contain 'suite'
        $plan.Manifests | Should -Not -Contain 'Portable'
        $plan.ByBundle.Values.Names | Should -Not -Contain 'suite'
    }
}

Describe 'The review lists removals before anything is uninstalled (#697)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:state = New-State
        $null = Send-Key $script:state R 'r' -On 'runtime'
        $null = Send-Key $script:state R 'r' -On 'OpenSSHServer'
        $null = Send-Key $script:state Enter
        $script:screen = Get-Screen $script:state
        $script:text = @($script:screen.Text | ForEach-Object { $_.TrimEnd() })
    }

    It 'puts them first, in red, by name' {
        $script:text[1] | Should -Match 'WILL BE UNINSTALLED \(2\)'
        foreach ($name in 'runtime', 'OpenSSHServer') {
            @($script:screen | Where-Object { $_.Text.Trim() -eq $name })[0].Color | Should -Be 'Red' -Because $name
        }
        $script:screen[0].Text | Should -Match 'UNINSTALL 2 items'
        $script:screen[0].Color | Should -Be 'Red'
        $script:text[-1] | Should -Match 'Enter confirms'
    }

    It 'warns about an app that stays but needs a removed one, and about SSH' {
        $script:text -join "`n" | Should -Match 'Still needed by tool,'
        $script:text -join "`n" | Should -Match 'over SSH'
    }

    It 'warns only about items the bucket has' {
        $names = @(& $script:M { $script:PickerRemovalWarnings.Keys })
        $names.Count | Should -BeGreaterThan 0
        foreach ($name in $names) {
            $declared = Select-String -Path (Join-Path $PSScriptRoot '*.ps1') -Pattern "Name\s*=\s*'$([regex]::Escape($name))'" -List
            $manifest = Get-ChildItem -LiteralPath $PSScriptRoot -Recurse -Filter "$name.json"
            [bool]($declared -or $manifest) | Should -BeTrue -Because $name
        }
    }

    It 'warns about an installed manifest that depends on a removed one' {
        $state = New-State ($script:allInstalled + @{ 'manifest|NeedsSsh' = $true })
        $null = Send-Key $state R 'r' -On 'OpenSSHServer'
        $null = Send-Key $state Enter
        (Get-Screen $state).Text -join "`n" | Should -Match 'Still needed by NeedsSsh,'
    }

    It 'does not warn about an app that is removed too' {
        $null = Send-Key $script:state Escape
        $null = Send-Key $script:state R 'r' -On 'tool'
        $null = Send-Key $script:state Enter
        (Get-Screen $script:state).Text -join "`n" | Should -Not -Match 'Still needed by'
    }

    It 'can be confirmed with removals alone, after the held-Enter wait' {
        $state = New-State
        $null = Send-Key $state R 'r' -On 'suite'
        $null = Send-Key $state Enter
        Send-Key $state Enter | Should -Be 'Continue'
        $state.ReviewOpened = [DateTime]::UtcNow.AddSeconds(-2)
        Send-Key $state Enter | Should -Be 'Confirm'
        (Get-Screen $state).Text[0] | Should -Match 'Press Enter to UNINSTALL 1 item --'
    }

    It 'goes back with Esc, the marks still there' {
        $null = Send-Key $script:state Escape
        Get-Box $script:state 'runtime' | Should -BeExactly '[R]'
    }
}

Describe 'Install-Package uninstalls what the picker marked (#697)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:elevated = $true
        $script:log = [System.Collections.Generic.List[string]]::new()
        $script:handed = $null
        $script:answer = 'Y'
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext { [pscustomobject]@{ Elevated = $script:elevated; Interactive = $true; Ssh = $false; SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Read-Host { $script:log.Add("ask: $(@($Prompt).Count)"); $script:answer }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ScoopAppScope { 'global' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker { $script:plan }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall { $script:log.Add("install $($Name -join ',')") }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageUninstall {
            $script:log.Add("uninstall $($Name -join ',') dry=$([bool]$DryRun)")
            foreach ($n in $Name) { [PackageResult]@{ Operation = 'Uninstall'; Status = 'Uninstalled'; Name = $n; Bundle = $Bundle } }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ElevatedInstallBatch {
            $script:handed = $Admin
            $script:log.Add('elevated batch')
            foreach ($n in $Admin.Removals.Labels) { [PackageResult]@{ Operation = 'Uninstall'; Status = 'Uninstalled'; Name = $n } }
        }
        $main = Join-Path $script:bucket 'Main.ps1'
        $script:plan = [pscustomobject]@{
            ByBundle = @{ $main = [pscustomobject]@{ BundlePath = $main; Bundle = 'Main'; Names = @('addin'); Skip = @('suite') } }
            First = @(); Manifests = @()
            RemoveByBundle = @([pscustomobject]@{ BundlePath = $main; Bundle = 'Main'; Names = @('runtime', 'tool') })
            RemoveManifests = @('Portable')
        }
        $script:run = { param([hashtable]$With = @{}) @(Install-Package -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket @With 6>$null) }
    }

    It 'removes in place from an elevated window: user apps, then admin ones, then installs' {
        $rows = & $script:run
        @($script:log) | Should -Be @('uninstall tool dry=False', 'uninstall runtime dry=False', 'uninstall Portable dry=False', 'install addin')
        @($rows | Where-Object Status -eq 'Uninstalled').Name | Should -Be @('tool', 'runtime', 'Portable')
    }

    It 'asks before removing anything from a normal window, then hands over the admin removals' {
        $script:elevated = $false
        $null = & $script:run
        @($script:log) | Should -Be @('ask: 1', 'uninstall tool dry=False', 'elevated batch', 'install addin')
        $script:handed.Removals.Entries.Names | Should -Be @('runtime')
        $script:handed.Removals.Manifests | Should -Be @('Portable')
    }

    It 'removes nothing when the owner cancels at the admin question' {
        $script:elevated = $false
        $script:answer = 'N'
        $null = & $script:run
        @($script:log) | Should -Be @('ask: 1')
    }

    It 'reports the admin removals as skipped when the owner skips them' {
        $script:elevated = $false
        $script:answer = 'S'
        $rows = & $script:run
        $script:log | Should -Not -Contain 'elevated batch'
        @($rows | Where-Object Status -eq 'Skipped').Name | Should -Be @('runtime', 'Portable')
    }

    It 'only previews with -DryRun' {
        $null = & $script:run @{ DryRun = $true }
        @($script:log | Where-Object { $_ -like 'uninstall*' }) | Should -Be @('uninstall tool dry=True', 'uninstall runtime dry=True', 'uninstall Portable dry=True')
    }

    It 'runs with removals alone' {
        $script:plan.ByBundle = @{}
        $rows = & $script:run
        @($rows).Name | Should -Be @('tool', 'runtime', 'Portable')
    }

    It 'reports a failed removal and still installs' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageUninstall { throw 'engine broke' }
        $rows = @(Install-Package -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket -ErrorAction SilentlyContinue -ErrorVariable errs -WarningAction SilentlyContinue 6>$null)
        @($rows | Where-Object Status -eq 'Failed').Name | Should -Be @('tool', 'runtime', 'Portable')
        @($errs | Where-Object { $_.FullyQualifiedErrorId -like 'PackageUninstallFailed*' }).Count | Should -BeGreaterOrEqual 3
        $script:log | Should -Contain 'install addin'
    }
}

Describe 'The removal batch (#697)' -Tag 'Light', 'Module' {
    It 'removes only the named package, not its companions, and a bare manifest through scoop' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Main = (Join-Path $script:bucket 'Main.ps1') } {
            param($Main)
            Mock Get-ScoopAppScope { 'user' }
            Mock Uninstall-WingetPackage { @{ State = 'Uninstalled'; Reason = $Package.Id } }
            Mock Uninstall-NpmGlobalPackage { throw 'the companion must stay' }
            Mock Uninstall-ScoopPackage { @{ State = 'Uninstalled'; Reason = "$($Package.Id) $($Package.Scope)" } }
            $batch = [pscustomobject]@{ Entries = @([pscustomobject]@{ BundlePath = $Main; Bundle = 'Main'; Names = @('suite') }); Manifests = @('Portable') }
            $rows = @(Invoke-RemovalBatch -Batch $batch -SkipCompletion 6>$null)
            $rows.Name | Should -Be @('suite', 'Portable')
            $rows.Reason | Should -Be @('Test.Suite', 'MarkMichaelis/Portable user')
        }
    }

    It 'uninstalls nothing for an empty list of names, and reports a name the bundle lacks' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Main = (Join-Path $script:bucket 'Main.ps1') } {
            param($Main)
            Mock Invoke-PackageUninstall { throw 'must not run' }
            $batch = { param($names) [pscustomobject]@{ Entries = @([pscustomobject]@{ BundlePath = $Main; Bundle = 'Main'; Names = $names }); Manifests = @() } }
            @(Invoke-RemovalBatch -Batch (& $batch @())).Count | Should -Be 0
            $rows = @(Invoke-RemovalBatch -Batch (& $batch @('gone')))
            $rows.Status | Should -Be @('Failed')
            $rows.Name | Should -Be @('gone')
        }
    }

    It 'sends a custom package to the admin batch, and an npm one to the user batch' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Main = (Join-Path $script:bucket 'Main.ps1') } {
            param($Main)
            $split = Split-RemovalPlanByElevation -Entry @([pscustomobject]@{ BundlePath = $Main; Bundle = 'Main'; Names = @('undoable', 'tool') }) -Manifest @('Portable')
            $split.Admin.Labels | Should -Be @('undoable', 'Portable')
            $split.User.Entries.Names | Should -Be @('tool')
            $split.Total | Should -Be 3
        }
    }

    It 'reaches the elevated child whole, and runs there before the installs' {
        InModuleScope MarkMichaelis.ScoopBucket {
            $script:seen = [System.Collections.Generic.List[string]]::new()
            Mock Invoke-RemovalBatch { $script:seen.Add("remove $($Batch.Entries[0].Bundle)/$($Batch.Entries[0].Names -join ',')+$($Batch.Manifests -join ',')"); [PackageResult]@{ Operation = 'Uninstall'; Status = 'Uninstalled'; Name = 'x' } }
            Mock Install-Package { $script:seen.Add("install $Name") }
            Mock Invoke-ElevatedProcess {
                # Stand in for the child: run its side on the files named in the command.
                $command = [System.Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($EncodedCommand))
                $paths = [regex]::Matches($command, "'([^']+(?:spec|result)\.xml)'") | ForEach-Object { $_.Groups[1].Value }
                Invoke-InstallSpec -SpecPath $paths[0] -ResultPath $paths[1]
                0
            }
            $context = [pscustomobject]@{ SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
            $removals = [pscustomobject]@{ Entries = @([pscustomobject]@{ BundlePath = 'x'; Bundle = 'B'; Names = @('a', 'b') }); Manifests = @('M'); Labels = @('a', 'b', 'M') }
            $admin = [pscustomobject]@{ Entries = @(); First = @(); Manifests = @('New'); Labels = @('New'); Removals = $removals }
            $rows = @(Invoke-ElevatedInstallBatch -Context $context -Admin $admin 6>$null)
            $script:seen | Should -Be @('remove B/a,b+M', 'install New')
            $rows.Operation | Should -Be @('Uninstall')
        }
    }

    It 'reports each removal as failed when the Windows prompt is cancelled' {
        InModuleScope MarkMichaelis.ScoopBucket {
            Mock Invoke-ElevatedProcess { 1223 }
            $context = [pscustomobject]@{ SudoPath = 'sudo.exe'; SudoMode = 3; PwshPath = 'pwsh' }
            $admin = [pscustomobject]@{ Entries = @(); First = @(); Manifests = @(); Labels = @(); Removals = [pscustomobject]@{ Entries = @(); Manifests = @('M'); Labels = @('M') } }
            $rows = @(Invoke-ElevatedInstallBatch -Context $context -Admin $admin 6>$null)
            $rows.Count | Should -Be 1
            $rows[0].Operation | Should -Be 'Uninstall'
            $rows[0].Status | Should -Be 'Failed'
        }
    }
}
