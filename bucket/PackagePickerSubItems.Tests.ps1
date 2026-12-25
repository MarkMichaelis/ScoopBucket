#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Sub-items in the package picker (#559). A package's Companions and
# DependsOn are shown under it:
#   - a companion is on by default (its own Default), checked and unchecked
#     with its package, and can be turned off on its own; it is never a
#     top-level item of its group.
#   - a dependency is locked on ([!]) while a package that needs it is
#     checked. It stays a top-level item of its group unless another
#     top-level group lists it as an item of its own.
#   - every choco package needs Chocolatey, shown as a locked sub-item.
#   - a package declared Required is always installed and cannot be unchecked.
#
# Fixture layout:
#   RootC.ps1  app (Companions 'app cfg', 'app cli'), app cfg, app cli
#              (optional), agent (DependsOn runtime), runtime (choco),
#              core (Required)
#   RootD.ps1  runtime (the same package, a top-level item here)
#              svc (Companions 'svc cfg', installed by this bucket's own
#              manifest SvcCfg), kit user (DependsOn 'Kit bundle', a link)
#   RootD.ps1  also links 'Kit bundle'
#   dev/Chocolatey.json  the bare manifest that installs choco
#   dev/SvcCfg.json, dev/Kit.ps1 (k1)

BeforeAll {
    $script:repoRoot = Split-Path -Parent $PSScriptRoot
    $script:psd1 = Join-Path $script:repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $script:psd1 -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket

    function script:New-FixtureManifest {
        param([string]$Dir, [string]$Name, [string]$Script)
        $manifest = [ordered]@{
            version   = '1.00.000'
            url       = @('https://example.invalid/placeholder')
            installer = @{ script = @($Script) }
        }
        Set-Content -LiteralPath (Join-Path $Dir "$Name.json") -Value ($manifest | ConvertTo-Json -Depth 4) -Encoding UTF8
    }

    function script:New-FixtureBundle {
        param([string]$Dir, [string]$Bundle, [string]$PackagesText)
        New-Item -ItemType Directory -Path $Dir -Force | Out-Null
        $text = @"
`$scoopBucketPsd1 = '$($script:psd1 -replace "'","''")'
if (Test-Path `$scoopBucketPsd1) { Import-Module `$scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }

`$Packages = [Package[]]@(
$PackagesText
)

Invoke-PackageInstall -Packages `$Packages -Bundle '$Bundle'
"@
        Set-Content -LiteralPath (Join-Path $Dir "$Bundle.ps1") -Value $text -Encoding UTF8
        New-FixtureManifest -Dir $Dir -Name $Bundle -Script "& `"`$dir\\$Bundle.ps1`""
    }

    $script:bucket = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-subitems-$([guid]::NewGuid().ToString('N'))")
    New-Item -ItemType Directory -Path $script:bucket | Out-Null
    New-FixtureBundle -Dir $script:bucket -Bundle 'RootC' -PackagesText @'
    [Package]@{ Name = 'app';     Installer = 'winget'; Id = 'Test.App'; Companions = @('app cfg', 'app cli') }
    [Package]@{ Name = 'app cfg'; Installer = 'winget'; Id = 'Test.AppCfg' }
    [Package]@{ Name = 'app cli'; Installer = 'winget'; Id = 'Test.AppCli'; Default = $false }
    [Package]@{ Name = 'agent';   Installer = 'winget'; Id = 'Test.Agent'; DependsOn = @('runtime') }
    [Package]@{ Name = 'runtime'; Installer = 'choco';  Id = 'test-runtime' }
    [Package]@{ Name = 'core';    Installer = 'winget'; Id = 'Test.Core'; Required = $true }
    [Package]@{ Name = 'svc';     Installer = 'winget'; Id = 'Test.Svc'; Companions = @('svc cfg') }
    [Package]@{ Name = 'svc cfg'; Installer = 'scoop';  Id = 'MarkMichaelis/SvcCfg' }
    [Package]@{ Name = 'needer';  Installer = 'winget'; Id = 'Test.Needer'; Default = $false; DependsOn = @('app cli') }
    [Package]@{ Name = 'kit user';    Installer = 'winget'; Id = 'Test.KitUser'; DependsOn = @('Kit bundle') }
    [Package]@{ Name = 'Kit bundle';  Installer = 'scoop';  Id = 'MarkMichaelis/Kit' }
'@
    New-FixtureBundle -Dir $script:bucket -Bundle 'RootD' -PackagesText @'
    [Package]@{ Name = 'runtime'; Installer = 'choco';  Id = 'test-runtime' }
    [Package]@{ Name = 'Kit bundle';  Installer = 'scoop';  Id = 'MarkMichaelis/Kit' }
'@
    # Outer installs Inner, both bundles at the bucket root: Inner is shown
    # only inside Outer. Ping and Pong install each other: both stay on top.
    New-FixtureBundle -Dir $script:bucket -Bundle 'Outer' -PackagesText "    [Package]@{ Name = 'o1'; Installer = 'winget'; Id = 'Test.O1' }`n    [Package]@{ Name = 'Inner bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Inner' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Inner' -PackagesText "    [Package]@{ Name = 'i1'; Installer = 'winget'; Id = 'Test.I1' }`n    [Package]@{ Name = 'i2'; Installer = 'winget'; Id = 'Test.I2' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Ping' -PackagesText "    [Package]@{ Name = 'p1'; Installer = 'winget'; Id = 'Test.P1' }`n    [Package]@{ Name = 'Pong bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Pong' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Pong' -PackagesText "    [Package]@{ Name = 'q1'; Installer = 'winget'; Id = 'Test.Q1' }`n    [Package]@{ Name = 'Ping bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Ping' }"
    # A chain: Chain1 installs Chain2, which installs Chain3. And Shared is
    # installed by both Left and Right.
    New-FixtureBundle -Dir $script:bucket -Bundle 'Chain1' -PackagesText "    [Package]@{ Name = 'x1'; Installer = 'winget'; Id = 'Test.X1' }`n    [Package]@{ Name = 'Chain2 bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Chain2' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Chain2' -PackagesText "    [Package]@{ Name = 'x2'; Installer = 'winget'; Id = 'Test.X2' }`n    [Package]@{ Name = 'Chain3 bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Chain3' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Chain3' -PackagesText "    [Package]@{ Name = 'x3'; Installer = 'winget'; Id = 'Test.X3' }`n    [Package]@{ Name = 'x4'; Installer = 'winget'; Id = 'Test.X4' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Left' -PackagesText "    [Package]@{ Name = 'left1'; Installer = 'winget'; Id = 'Test.Left1' }`n    [Package]@{ Name = 'Shared bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Shared' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Right' -PackagesText "    [Package]@{ Name = 'right1'; Installer = 'winget'; Id = 'Test.Right1' }`n    [Package]@{ Name = 'Shared bundle'; Installer = 'scoop'; Id = 'MarkMichaelis/Shared' }"
    New-FixtureBundle -Dir $script:bucket -Bundle 'Shared' -PackagesText "    [Package]@{ Name = 's1'; Installer = 'winget'; Id = 'Test.S1' }`n    [Package]@{ Name = 's2'; Installer = 'winget'; Id = 'Test.S2' }"
    $dev = Join-Path $script:bucket 'dev'
    New-Item -ItemType Directory -Path $dev | Out-Null
    New-FixtureManifest -Dir $dev -Name 'Chocolatey' -Script "Write-Host 'choco'"
    New-FixtureManifest -Dir $dev -Name 'SvcCfg' -Script "Write-Host 'svc cfg'"
    # Unused, but the same package RootC already lists: not offered again.
    New-FixtureBundle -Dir $dev -Bundle 'ZAppAgain' -PackagesText "    [Package]@{ Name = 'app again'; Installer = 'winget'; Id = 'Test.App' }"
    New-FixtureBundle -Dir $dev -Bundle 'Kit' -PackagesText "    [Package]@{ Name = 'k1'; Installer = 'winget'; Id = 'Test.K1' }"

    $script:catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $script:bucket
    $script:rootC = $script:catalog.Roots | Where-Object Name -eq 'Root C'
    $script:rootD = $script:catalog.Roots | Where-Object Name -eq 'Root D'
    function script:Get-RowsOf {
        # Every row of one app, with the whole tree open.
        param([object]$State, [string]$Id)
        do {
            $before = $State.Expanded.Count
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $State
            foreach ($r in $rows) { if (& $script:M { param($n) Test-PickerOpenable -Node $n } $r.Node) { [void]$State.Expanded.Add($r.Path) } }
        } while ($State.Expanded.Count -gt $before)
        foreach ($r in $rows) { if ($r.Node.Kind -ne 'Group' -and $r.Node.Identity -like "*|$Id") { $r } }
    }

    $script:child = { param($parent, $name) $parent.Children | Where-Object Name -eq $name }
}

AfterAll {
    if ($script:bucket -and (Test-Path $script:bucket)) { Remove-Item -LiteralPath $script:bucket -Recurse -Force -ErrorAction Ignore }
}

Describe 'An app listed in several places (#705)' -Tag 'Light', 'Module' {
    BeforeEach {
        # 'app cli' sits under app and under needer, both in Root C.
        $script:state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.AppCli' = $true } } $script:catalog
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $script:state
        $script:twins = @(Get-RowsOf $script:state 'Test.AppCli')
        $script:boxes = { foreach ($t in $script:twins) { & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $script:state $t.Node } }
        $script:line = {
            param([int]$Width)
            @((& $script:M { param($s, $w) Format-PickerScreen -State $s -Width $w -Height 80 } $script:state $Width).Text | Where-Object { $_ -match '\] app cli' } | ForEach-Object TrimEnd)
        }
    }

    It 'changes on every row, whichever row gets Space or R' {
        $script:twins.Count | Should -Be 2
        foreach ($row in $script:twins) {
            foreach ($step in @(@('Switch-PickerNode', '[x]'), @('Switch-PickerNode', '[=]'), @('Switch-PickerRemoval', '[R]'), @('Switch-PickerRemoval', '[=]'))) {
                & $script:M { param($s, $n, $f) & $f -State $s -Node $n } $script:state $row.Node $step[0]
                & $script:boxes | Should -Be @($step[1], $step[1]) -Because "$($step[0]) on $($row.Path)"
            }
        }
    }

    It 'says on each row where the other one is, inside one top-level group too' {
        $lines = & $script:line 100
        $lines[0] | Should -Match '\(also in needer\)$'
        $lines[1] | Should -Match '\(also in app\)$'
    }

    It 'shortens the note in a narrow window, and keeps it whole at the bottom' {
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        $script:state.Cursor = [array]::IndexOf(@($rows.Path), $script:twins[0].Path)
        $bottom = { param([int]$Width) ((& $script:M { param($s, $w) Format-PickerScreen -State $s -Width $w -Height 80 } $script:state $Width).Text | Select-Object -Last 2) -join ' ' }
        & $bottom 100 | Should -Not -Match 'Also in' -Because 'the row has it'
        $width = (& $script:line 100)[0].Length - 1
        (& $script:line $width)[0] | Should -Match '\(duplicate\)$'
        & $bottom $width | Should -Match 'Also in needer\.'
    }

    It 'names the first place and counts the rest when they do not all fit' {
        $script:state.AlsoIn[$script:twins[0].Path] = @('First', 'Second', 'Third')
        $width = (& $script:line 100)[0].Length - 1
        (& $script:line $width)[0] | Should -Match '\(also in First and 2 more\)$'
    }

    It 'names each other place once, the least nested first' {
        # x is in Top, twice in Top > Mid (once in other casing), and in Top >
        # Mid > Low, so one place can lie on the way to another.
        $app = { param($key, $id) [pscustomobject]@{ Kind = 'Package'; Name = $key; Key = $key; Identity = $id; Children = [System.Collections.Generic.List[object]]::new() } }
        $group = { param($name, $children) [pscustomobject]@{ Kind = 'Group'; Name = $name; Key = $name; Children = [System.Collections.Generic.List[object]]@($children) } }
        $low = & $group 'Low' @(& $app 'x4' 'winget|X')
        $mid = & $group 'Mid' @($low, (& $app 'x2' 'winget|X'), (& $app 'x3' 'winget|x'))
        $catalog = [pscustomobject]@{ Roots = @((& $group 'Top' @($mid, (& $app 'x1' 'winget|X'))), (& $group 'Side' @(& $app 'x5' 'winget|X'))) }
        $alsoIn = & $script:M { param($c) Get-PickerAlsoIn -Catalog $c } $catalog
        $alsoIn['/Top/x1'] | Should -Be @('Side', 'Mid')
        $alsoIn['/Top/Mid/x2'] | Should -Be @('Top', 'Side', 'Low')
        $alsoIn['/Top/Mid/x3'] | Should -Be @('Top', 'Side', 'Low')
        $alsoIn['/Top/Mid/Low/x4'] | Should -Be @('Top', 'Side', 'Mid')
        $alsoIn['/Side/x5'] | Should -Be @('Top')
    }

    It 'has no note on an app listed once' {
        $script:state.AlsoIn.ContainsKey((Get-RowsOf $script:state 'Test.Agent')[0].Path) | Should -BeFalse
    }

    It 'has one checkbox per app in the real bucket' {
        # Two declarations of an app with different engines or ids would be two
        # checkboxes, which change apart from each other.
        $catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $PSScriptRoot
        $state = & $script:M { param($c) New-PickerState -Catalog $c } $catalog
        $rows = @(Get-RowsOf $state '*')
        $rows.Count | Should -BeGreaterThan 100
        $split = @($rows.Node | Group-Object Name | Where-Object { @($_.Group.Identity | Sort-Object -Unique).Count -gt 1 })
        $split.Name | Should -BeNullOrEmpty
    }
}

Describe 'A top-level bundle another one installs (#559)' -Tag 'Light', 'Module' {
    It 'is shown only inside the bundle that installs it' {
        $script:catalog.Roots.Name | Should -Not -Contain 'Inner'
        $inner = ($script:catalog.Roots | Where-Object Name -eq 'Outer').Children | Where-Object Name -eq 'Inner'
        $inner.Kind | Should -Be 'Group'
        $inner.Children.Name | Should -Be @('i1', 'i2')
    }

    It 'nests a whole chain: each bundle inside the one that installs it' {
        # Display names split a trailing digit: Chain2 shows as 'Chain 2'.
        $script:catalog.Roots.Name | Should -Contain 'Chain 1'
        $script:catalog.Roots.Name | Should -Not -Contain 'Chain 2'
        $script:catalog.Roots.Name | Should -Not -Contain 'Chain 3'
        $chain2 = ($script:catalog.Roots | Where-Object Name -eq 'Chain 1').Children | Where-Object Name -eq 'Chain 2'
        $chain3 = $chain2.Children | Where-Object Name -eq 'Chain 3'
        $chain3.Children.Name | Should -Be @('x3', 'x4')
    }

    It 'shows a bundle installed by two bundles inside both, as one set of checkboxes' {
        $script:catalog.Roots.Name | Should -Not -Contain 'Shared'
        foreach ($parent in 'Left', 'Right') {
            (($script:catalog.Roots | Where-Object Name -eq $parent).Children | Where-Object Name -eq 'Shared').Children.Name | Should -Be @('s1', 's2')
        }
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{} } $script:catalog
        $rows = @(Get-RowsOf $state 'Test.S1')
        $rows.Count | Should -Be 2
        $state.AlsoIn[$rows[0].Path] | Should -Be 'Right'
        $state.AlsoIn[$rows[1].Path] | Should -Be 'Left'
    }

    It 'stays on top when two bundles install each other, so neither disappears' {
        $script:catalog.Roots.Name | Should -Contain 'Ping'
        $script:catalog.Roots.Name | Should -Contain 'Pong'
        ($script:catalog.Roots | Where-Object Name -eq 'Ping').Children.Name | Should -Not -Contain 'Pong'
    }
}

Describe 'Picker sub-items in the tree (#559)' -Tag 'Light', 'Module' {
    It 'lists a package''s companions under it, not as items of the group' {
        $app = & $script:child $script:rootC 'app'
        $app.Children.Name | Should -Be @('app cfg', 'app cli')
        $app.Children | ForEach-Object { $_.Role | Should -Be 'Companion' }
        $script:rootC.Children.Name | Should -Not -Contain 'app cfg'
        $script:rootC.Children.Name | Should -Not -Contain 'app cli'
    }

    It 'lists a companion installed by one of this bucket''s manifests' {
        $svc = & $script:child $script:rootC 'svc'
        (& $script:child $svc 'svc cfg').Role | Should -Be 'Companion'
        $script:rootC.Children.Name | Should -Not -Contain 'svc cfg'
    }

    It 'lists a dependency that is another bundle under the package that needs it' {
        $kitUser = & $script:child $script:rootC 'kit user'
        (& $script:child $kitUser 'k1').Role | Should -Be 'Dependency'
        $script:rootC.Children.Name | Should -Not -Contain 'k1'
        $script:rootD.Children.Name | Should -Contain 'k1'
        (& $script:child $script:rootD 'k1').Role | Should -BeNullOrEmpty -Because 'the copy under kit user carries the role, not the shared node'
    }

    It 'lists a dependency under the package that needs it' {
        $agent = & $script:child $script:rootC 'agent'
        $runtime = & $script:child $agent 'runtime'
        $runtime.Role | Should -Be 'Dependency'
    }

    It 'keeps a dependency out of the group''s items when another group lists it as its own' {
        $script:rootC.Children.Name | Should -Not -Contain 'runtime'
        $script:rootD.Children.Name | Should -Contain 'runtime'
    }

    It 'shows Chocolatey as a locked sub-item of every choco package' {
        $runtime = & $script:child $script:rootD 'runtime'
        $choco = & $script:child $runtime 'Chocolatey'
        $choco.Role | Should -Be 'Dependency'
        $choco.Kind | Should -Be 'Manifest'
    }

    It 'does not offer an unused bundle again when its package is already listed' {
        $all = [System.Collections.Generic.List[string]]::new()
        $walk = { param($n) $all.Add($n.Name); foreach ($c in @($n.Children)) { if ($c) { & $walk $c } } }
        foreach ($r in $script:catalog.Roots) { & $walk $r }
        $all | Should -Not -Contain 'app again'
    }

    It 'does not offer Chocolatey again as an item no bundle installs' {
        $script:catalog.Roots.Name | Should -Not -Contain 'Dev'
    }
}

Describe 'The picker knows Chocolatey is installed however it got there (#559)' -Tag 'Light', 'Module' {
    It 'counts choco on PATH as an installed Chocolatey' {
        # No scoop, no npm: only choco is on PATH.
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-ChocolateyAvailable { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{} }
        $map = & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } $script:catalog
        $map['manifest|Chocolatey'] | Should -BeTrue
        $map.ContainsKey('winget|Test.AppCfg') | Should -BeTrue -Because 'sub-items are items too'
    }

    It 'does not count the module''s own choco wrapper function as Chocolatey (#624)' {
        # Only choco.exe is absent; the module's `choco` function still resolves.
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Command { $null } -ParameterFilter { $Name -ne 'choco' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{} }
        $map = & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } $script:catalog
        $map['manifest|Chocolatey'] | Should -BeFalse
    }
}

Describe 'Install-Package names a bundle file that is gone (#559)' -Tag 'Light', 'Module' {
    It 'reports the missing file instead of an empty-array binding error' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            $gone = Join-Path $TestDrive 'gone\RootC.ps1'
            [pscustomobject]@{
                ByBundle  = @{ $gone = [pscustomobject]@{ BundlePath = $gone; Bundle = 'RootC'; Names = @('app'); Skip = @() } }
                Manifests = @()
            }
        }

        $rows = @(Install-Package -DryRun -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket -ErrorAction SilentlyContinue -ErrorVariable errs)

        $failed = $rows | Where-Object Status -eq 'Failed'
        $failed | Should -Not -BeNullOrEmpty
        ($failed.Reason + ' ' + ($errs -join ' ')) | Should -Match 'not found'
        ($errs -join ' ') | Should -Not -Match 'empty array'
    }
}

Describe 'Picker sub-item behaviour (#559)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{} } $script:catalog
        $script:box = { param($node) & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $script:state $node }
        $script:toggle = { param($node) & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $node }
        $script:plan = { & $script:M { param($s) Get-PickerPlan -State $s } $script:state }
        $script:app = & $script:child $script:rootC 'app'
        $script:cfg = & $script:child $script:app 'app cfg'
        $script:cli = & $script:child $script:app 'app cli'
    }

    It 'checks a companion by its own default' {
        & $script:box $script:cfg | Should -Be '[x]'
        & $script:box $script:cli | Should -Be '[ ]'
    }

    It 'lets a companion be turned off while its package stays checked' {
        & $script:toggle $script:cfg
        & $script:box $script:cfg | Should -Be '[ ]'
        & $script:box $script:app | Should -Be '[x]'
    }

    It 'leaves an unchecked companion out of the install' {
        & $script:toggle $script:cfg
        $rootC = (& $script:plan).ByBundle.Values | Where-Object Bundle -eq 'RootC'
        $rootC.Names | Should -Contain 'app'
        $rootC.Skip | Should -Contain 'app cfg'
        $rootC.Skip | Should -Contain 'app cli'
    }

    It 'unchecks a package''s companions with it, and checks the default ones again with it' {
        & $script:toggle $script:app
        & $script:box $script:cfg | Should -Be '[ ]'
        & $script:toggle $script:app
        & $script:box $script:cfg | Should -Be '[x]'
        & $script:box $script:cli | Should -Be '[ ]'
    }

    It 'keeps a dependency installed when it is unchecked while a package that needs it is checked' {
        $runtime = & $script:child (& $script:child $script:rootC 'agent') 'runtime'
        & $script:box $runtime | Should -Be '[x]'
        & $script:toggle $runtime
        & $script:box $runtime | Should -Be '[!]'
    }

    It 'locks Chocolatey on while a choco package is needed' {
        $runtime = & $script:child (& $script:child $script:rootC 'agent') 'runtime'
        & $script:box (& $script:child $runtime 'Chocolatey') | Should -Be '[!]'
        (& $script:plan).First | Should -Contain 'Chocolatey'
    }

    It 'keeps a Required package on even when everything is unchecked' {
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $script:state
        & $script:box (& $script:child $script:rootC 'core') | Should -Be '[!]'
        ((& $script:plan).ByBundle.Values | Where-Object Bundle -eq 'RootC').Names | Should -Contain 'core'
    }

    It 'does not install a companion the owner unchecked' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            & (Get-Module MarkMichaelis.ScoopBucket) {
                param($c, $i)
                $state = New-PickerState -Catalog $c -Installed $i
                Set-PickerSelection -State $state -Mode None
                $app = ($c.Roots | Where-Object Name -eq 'Root C').Children | Where-Object Name -eq 'app'
                Switch-PickerNode -State $state -Node $app
                Switch-PickerNode -State $state -Node ($app.Children | Where-Object Name -eq 'app cfg')
                Get-PickerPlan -State $state
            } $Catalog $Installed
        }

        $rows = @(Install-Package -DryRun -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket)

        $rows.Name | Should -Contain 'app'
        $rows.Name | Should -Not -Contain 'app cfg'
        $rows.Name | Should -Not -Contain 'app cli'
    }

    It 'does not skip a companion that another checked package needs' {
        $needer = & $script:child $script:rootC 'needer'
        & $script:toggle $needer
        $rootC = (& $script:plan).ByBundle.Values | Where-Object Bundle -eq 'RootC'
        $rootC.Skip | Should -Not -Contain 'app cli'
        & $script:box (& $script:child $needer 'app cli') | Should -Be '[!]'
    }

    It 'installs a needed Chocolatey before the bundles that use it' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            & (Get-Module MarkMichaelis.ScoopBucket) {
                param($c, $i)
                $state = New-PickerState -Catalog $c -Installed $i
                Set-PickerSelection -State $state -Mode None
                Switch-PickerNode -State $state -Node (($c.Roots | Where-Object Name -eq 'Root D').Children | Where-Object Name -eq 'runtime')
                Get-PickerPlan -State $state
            } $Catalog $Installed
        }
        $script:order = [System.Collections.Generic.List[string]]::new()
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall { $script:order.Add("bundle:$Bundle"); @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-UpdateStatus { if ($Status -match "dispatching manifest '([^']+)'") { $script:order.Add("manifest:$($Matches[1])") } }

        $null = Install-Package -DryRun -SkipCompletion -BucketPath $script:bucket

        $script:order | Should -Contain 'manifest:Chocolatey'
        $firstBundle = @($script:order | Where-Object { $_ -like 'bundle:*' })[0]
        $firstBundle | Should -Not -BeNullOrEmpty
        $script:order.IndexOf('manifest:Chocolatey') | Should -BeLessThan ($script:order.IndexOf($firstBundle))
    }

    It 'opens a package with sub-items like a group' {
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        [void]$script:state.Expanded.Add(($rows | Where-Object { $_.Node.Name -eq 'Root C' }).Path)
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        $appRow = $rows | Where-Object { $_.Node.Name -eq 'app' } | Select-Object -First 1
        $appRow | Should -Not -BeNullOrEmpty
        $rows.Node.Name | Should -Not -Contain 'app cfg'
        [void]$script:state.Expanded.Add($appRow.Path)
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        ($rows | Where-Object { $_.Node.Name -eq 'app cfg' }).Depth | Should -Be ($appRow.Depth + 1)
    }

    # The fold marker sits against the box, +[x]: after the name, a '+'
    # or '-' next to "installed" read as add / remove (#563).
    It 'marks a package row that unfolds, the way a group row is marked, before its box' {
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        [void]$script:state.Expanded.Add(($rows | Where-Object { $_.Node.Name -eq 'Root C' }).Path)
        $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state).Text
        # the installed-checkmark column, then the fold marker against the box: +[x] (#563)
        ($lines | Where-Object { $_ -match '\] Root C\b' }) | Should -Match ' -\[.\] Root C'
        ($lines | Where-Object { $_ -match '\] app\b' }) | Should -Match ' \+\[.\] app\b'
        ($lines | Where-Object { $_ -match '\] core\b' }) | Should -Not -Match '[+-]'
        foreach ($l in @($lines | Where-Object { $_ -match '\] (app|core|Root C)\b' })) {
            ($l -replace '\s+$', '') | Should -Not -Match '\]\s.*\s[+-](\s|$)' -Because 'nothing after the name looks like a sign'
        }
    }

    It 'shows a row with sub-items as open while a filter is on' {
        $script:state.Filter = 'app'
        try {
            $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state).Text
            ($lines | Where-Object { $_ -match '\] app\b' } | Select-Object -First 1) | Should -Match ' -\[.\] app\b'
        } finally { $script:state.Filter = '' }
    }

    It 'lines up the boxes of rows that fold and rows that do not' {
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        [void]$script:state.Expanded.Add(($rows | Where-Object { $_.Node.Name -eq 'Root C' }).Path)
        $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state).Text
        $app  = @($lines | Where-Object { $_ -match '\] app\b' })[0]
        $core = @($lines | Where-Object { $_ -match '\] core\b' })[0]
        $app.IndexOf('[') | Should -Be $core.IndexOf('[')
    }

    It 'says a Required package is required' {
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
        [void]$script:state.Expanded.Add(($rows | Where-Object { $_.Node.Name -eq 'Root C' }).Path)
        $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state).Text
        ($lines | Where-Object { $_ -match '\] core\b' }) | Should -Match 'required'
        ($lines | Where-Object { $_ -match '\] agent\b' }) | Should -Not -Match 'required'
    }
}

Describe 'A personal companion on a PC without the Data folder (#649)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:pcBucket = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-personal-companion-$([guid]::NewGuid().ToString('N'))")
        New-FixtureBundle -Dir $script:pcBucket -Bundle 'HostRoot' -PackagesText @'
    [Package]@{ Name = 'host';      Installer = 'winget'; Id = 'Test.Host'; Companions = @('host data') }
    [Package]@{ Name = 'host data'; Installer = 'scoop';  Id = 'MarkMichaelis/HostData' }
'@
        $dev = Join-Path $script:pcBucket 'dev'
        New-Item -ItemType Directory -Path $dev | Out-Null
        Set-Content -LiteralPath (Join-Path $dev 'HostData.json') -Encoding UTF8 -Value (@{
                version = '1.00.000'; '##' = 'picker: personal (#649)'
                url = @('https://example.invalid/placeholder'); installer = @{ script = @("Write-Host 'host data'") }
            } | ConvertTo-Json -Depth 4)
        $script:pcCatalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $script:pcBucket
        $script:pcPlan = {
            param([string]$Data)
            $saved = $env:Data
            try {
                $env:Data = $Data
                $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{} } $script:pcCatalog
            } finally { $env:Data = $saved }
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $state
            foreach ($r in $rows) { if ($r.Node.Name -eq 'host') { [void]$state.Expanded.Add($r.Path) } }
            [pscustomobject]@{
                Rows = & $script:M { param($s) Get-PickerRows -State $s } $state
                Plan = & $script:M { param($s) Get-PickerPlan -State $s } $state
            }
        }
    }
    AfterAll { Remove-Item -LiteralPath $script:pcBucket -Recurse -Force -ErrorAction Ignore }

    It 'hides the companion and leaves it out of its package''s install' {
        $r = & $script:pcPlan ''
        @($r.Rows | Where-Object { $_.Node.Name -eq 'host data' }) | Should -BeNullOrEmpty
        $hostRoot = $r.Plan.ByBundle.Values | Where-Object Bundle -eq 'HostRoot'
        $hostRoot.Names | Should -Contain 'host'
        $hostRoot.Skip | Should -Contain 'host data' -Because 'installing host must not pull in an item that needs the Data folder'
    }

    It 'shows the companion and installs it with its package where Data is set' {
        $r = & $script:pcPlan 'D:\Data'
        @($r.Rows | Where-Object { $_.Node.Name -eq 'host data' }).Count | Should -Be 1
        $hostRoot = $r.Plan.ByBundle.Values | Where-Object Bundle -eq 'HostRoot'
        @($hostRoot.Skip) | Should -Not -Contain 'host data'
    }
}
