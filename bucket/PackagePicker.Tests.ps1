#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The hierarchical package picker (#543): `Install-Package` with no arguments
# shows every installable item in the bucket as a tree, pre-checks the default
# set plus what is already installed, and installs what the owner leaves
# checked. The tree is built from the bucket each time -- no list is kept -- so
# a package or manifest added or removed shows up or disappears on its own.
#
# Fixture layout:
#   RootA.ps1  a1, a2 (optional), 'Child bundle' -> MarkMichaelis/Child (link),
#              a3 -> MarkMichaelis/Tool (a package installed by a bare
#              manifest), shared, a4 (optional, DependsOn the Child link);
#              RootA.json depends on Dep
#   RootB.ps1  b1 (DependsOn b2), b2 (optional), shared twin, shared lower
#              (the same Id in other casing);  RootB.json depends on Tool
#   (A top-level bundle installed by another one is covered in
#   PackagePickerSubItems.Tests.ps1, #559.)
#   cat1/Child.ps1  c1, c2    cat1/Dep.ps1  d1        cat1/Tool.json (used by a3)
#   rootb/Loner.ps1 l1 (unused; its folder matches Root B)
#   misc/Tweak.json (unused; its folder matches no top-level bundle)

BeforeAll {
    $script:repoRoot = Split-Path -Parent $PSScriptRoot
    $script:psd1 = Join-Path $script:repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $script:psd1 -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket

    function script:New-FixtureManifest {
        param([string]$Dir, [string]$Name, [string]$Script, [string[]]$Depends)
        $manifest = [ordered]@{
            version   = '1.00.000'
            url       = @('https://example.invalid/placeholder')
            installer = @{ script = @($Script) }
        }
        if ($Depends) { $manifest['depends'] = @($Depends) }
        Set-Content -LiteralPath (Join-Path $Dir "$Name.json") -Value ($manifest | ConvertTo-Json -Depth 4) -Encoding UTF8
    }

    function script:New-FixtureBundle {
        param([string]$Dir, [string]$Bundle, [string]$PackagesText, [string[]]$Depends)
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
        New-FixtureManifest -Dir $Dir -Name $Bundle -Script "& `"`$dir\\$Bundle.ps1`"" -Depends $Depends
    }

    function script:New-PickerFixture {
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-picker-$([guid]::NewGuid().ToString('N'))")
        New-Item -ItemType Directory -Path $root | Out-Null
        New-FixtureBundle -Dir $root -Bundle 'RootA' -Depends 'Dep' -PackagesText @'
    [Package]@{ Name = 'a1';           Installer = 'winget'; Id = 'Test.A1' }
    [Package]@{ Name = 'a2';           Installer = 'winget'; Id = 'Test.A2'; Default = $false }
    [Package]@{ Name = 'Child bundle'; Installer = 'scoop';  Id = 'MarkMichaelis/Child' }
    [Package]@{ Name = 'a3';           Installer = 'scoop';  Id = 'MarkMichaelis/Tool' }
    [Package]@{ Name = 'shared';       Installer = 'winget'; Id = 'Test.Shared' }
    [Package]@{ Name = 'a4';           Installer = 'winget'; Id = 'Test.A4'; Default = $false; DependsOn = @('Child bundle') }
'@
        New-FixtureBundle -Dir $root -Bundle 'RootB' -Depends 'Tool' -PackagesText @'
    [Package]@{ Name = 'b1';           Installer = 'winget'; Id = 'Test.B1'; DependsOn = @('b2') }
    [Package]@{ Name = 'b2';           Installer = 'winget'; Id = 'Test.B2'; Default = $false }
    [Package]@{ Name = 'shared twin';  Installer = 'winget'; Id = 'Test.Shared' }
    [Package]@{ Name = 'shared lower'; Installer = 'winget'; Id = 'test.shared' }
'@
        $cat1 = Join-Path $root 'cat1'
        New-FixtureBundle -Dir $cat1 -Bundle 'Child' -PackagesText "    [Package]@{ Name = 'c1'; Installer = 'winget'; Id = 'Test.C1' }`n    [Package]@{ Name = 'c2'; Installer = 'winget'; Id = 'Test.C2' }"
        New-FixtureBundle -Dir $cat1 -Bundle 'Dep'   -PackagesText "    [Package]@{ Name = 'd1'; Installer = 'winget'; Id = 'Test.D1' }"
        New-FixtureManifest -Dir $cat1 -Name 'Tool' -Script "Write-Host 'tool'"
        # Unused, in a folder named like Root B: shown under Root B.
        New-FixtureBundle -Dir (Join-Path $root 'rootb') -Bundle 'Loner' -PackagesText "    [Package]@{ Name = 'l1'; Installer = 'winget'; Id = 'Test.L1' }"
        # Unused, in a folder no top-level bundle matches: its own group.
        $misc = Join-Path $root 'misc'
        New-Item -ItemType Directory -Path $misc | Out-Null
        New-FixtureManifest -Dir $misc -Name 'Tweak' -Script "Write-Host 'one-shot tweak'"
        $root
    }

    function script:Find-Node {
        param($Nodes, [string]$Name)
        foreach ($n in $Nodes) {
            if ($n.Name -eq $Name) { return $n }
            if ($n.Kind -eq 'Group') {
                $hit = Find-Node -Nodes $n.Children -Name $Name
                if ($hit) { return $hit }
            }
        }
    }

    function script:Key {
        param([System.ConsoleKey]$Key, [char]$Char = [char]0)
        [System.ConsoleKeyInfo]::new($Char, $Key, $false, $false, $false)
    }

    $script:bucket = New-PickerFixture
    $script:catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $script:bucket
    # a2 (optional) is installed; nothing else is.
    $script:installed = @{ 'winget|Test.A2' = $true }
}

AfterAll {
    if ($script:bucket -and (Test-Path $script:bucket)) { Remove-Item -LiteralPath $script:bucket -Recurse -Force -ErrorAction Ignore }
}

Describe 'The picker''s tree is built from the bucket (#543)' -Tag 'Light', 'Module' {
    It 'puts the bundles at the bucket root on top, then folders no bundle matches' {
        $script:catalog.Roots.Name | Should -Be @('Root A', 'Root B', 'Misc')
    }

    It 'nests a bundle that another bundle links to' {
        $rootA = $script:catalog.Roots | Where-Object Name -eq 'Root A'
        $child = $rootA.Children | Where-Object Name -eq 'Child'
        $child.Kind | Should -Be 'Group'
        $child.Children.Name | Should -Be @('c1', 'c2')
    }

    It 'shows a pulled-in bundle with a single package as that package' {
        $rootA = $script:catalog.Roots | Where-Object Name -eq 'Root A'
        $d1 = $rootA.Children | Where-Object Name -eq 'd1'
        $d1.Kind | Should -Be 'Package'
        $rootA.Children.Name | Should -Not -Contain 'Dep'
    }

    It 'names groups for people: <Raw> -> <Shown>' -ForEach @(
        @{ Raw = 'OSBasePackages';     Shown = 'OS Base Packages' }
        @{ Raw = 'AIAgents';           Shown = 'AI Agents' }
        @{ Raw = 'MicrosoftOffice365'; Shown = 'Microsoft Office 365' }
        @{ Raw = 'ChatGPT';            Shown = 'ChatGPT' }
        @{ Raw = 'GitTools';           Shown = 'Git Tools' }
        @{ Raw = 'PowerShell';         Shown = 'PowerShell' }
        @{ Raw = 'RootA';              Shown = 'Root A' }
    ) {
        & $script:M { param($r) ConvertTo-PickerDisplayName $r } $Raw | Should -Be $Shown
    }

    It 'nests what another bundle''s manifest depends on' {
        $rootA = $script:catalog.Roots | Where-Object Name -eq 'Root A'
        $rootA.Children.Name | Should -Contain 'd1'
    }

    It 'shows a package installed through a bare manifest as a package, not a standalone manifest' {
        (Find-Node -Nodes $script:catalog.Roots -Name 'a3').Kind | Should -Be 'Package'
        $misc = $script:catalog.Roots | Where-Object Name -eq 'Misc'
        Find-Node -Nodes $misc.Children -Name 'Tool' | Should -BeNullOrEmpty
    }

    It 'puts what no bundle installs under the top-level group its folder is named after' {
        $rootB = $script:catalog.Roots | Where-Object Name -eq 'Root B'
        $rootB.Children[-1].Name | Should -Be 'l1' -Because 'it follows the items the bundle installs'
        Find-Node -Nodes $script:catalog.Roots -Name 'Also available' | Should -BeNullOrEmpty -Because 'the extra level is gone (#701)'
    }

    It 'gives a folder no top-level group matches a group of its own' {
        $tweak = ($script:catalog.Roots | Where-Object Name -eq 'Misc').Children
        $tweak.Name | Should -Be @('Tweak')
        $tweak.Kind | Should -Be 'Manifest'
    }

    It 'reflects packages and bundles added or removed, with no list to edit' {
        $bucket = New-PickerFixture
        try {
            $rootB = Join-Path $bucket 'RootB.ps1'
            (Get-Content -Raw $rootB) -replace "(?m)^.*'b1'.*\r?\n", '' -replace "DependsOn = @\('b2'\)", '' | Set-Content $rootB
            New-FixtureBundle -Dir $bucket -Bundle 'RootC' -PackagesText "    [Package]@{ Name = 'z1'; Installer = 'winget'; Id = 'Test.Z1' }"

            $catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $bucket

            $catalog.Roots.Name | Should -Contain 'Root C'
            ($catalog.Roots | Where-Object Name -eq 'Root B').Children.Name | Should -Not -Contain 'b1'
        } finally {
            Remove-Item -LiteralPath $bucket -Recurse -Force -ErrorAction Ignore
        }
    }
}

Describe 'What the picker checks (#543)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:state = & $script:M { param($c, $i, $d) New-PickerState -Catalog $c -Installed $i -Detail $d } $script:catalog $script:installed @{ 'winget|Test.A2' = @{ UpdateAvailable = $true; Installed = '1.0'; Available = '1.1' } }
        $script:box = { param($name) & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $script:state (Find-Node -Nodes $script:catalog.Roots -Name $name) }
    }

    It 'starts with the default set plus what is installed' {
        & $script:box 'a1' | Should -Be '[x]'
        & $script:box 'c1' | Should -Be '[x]'
        & $script:box 'l1' | Should -Be '[x]'
        & $script:box 'a2' | Should -Be '[*]'
        & $script:box 'Tweak' | Should -Be '[ ]'
    }

    It 'treats a package that installs through a bare manifest as an ordinary default package' {
        & $script:box 'a3' | Should -Be '[x]'
        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $script:state
        ($plan.ByBundle.Values | Where-Object Bundle -eq 'RootA').Names | Should -Contain 'a3'
    }

    It 'draws an installed item with a different box from a new install' {
        & $script:box 'a2' | Should -Not -Be (& $script:box 'a1')
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state (Find-Node -Nodes $script:catalog.Roots -Name 'a2')
        & $script:box 'a2' | Should -Be '[=]'
    }

    It 'shows a default installed another way as installed, leaves it alone and keeps it out of the plan (#625)' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.A1' = 'Elsewhere' } } $script:catalog
        $a1 = Find-Node -Nodes $script:catalog.Roots -Name 'a1'
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state $a1 | Should -Be '[=]'
        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $state
        ($plan.ByBundle.Values | Where-Object Bundle -eq 'RootA').Names | Should -Not -Contain 'a1'
        $plan.Kept | Should -Contain 'a1'
        $line = @((& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $state).Text | Where-Object { $_ -match '\] a1\b' })[0]
        $line | Should -Match "$([char]0x2713)"
        $line.TrimEnd() | Should -Match '\] a1$' -Because 'the row says no more than any installed row (#705)'
    }

    It 'says at the bottom why an app installed another way cannot be changed (#705)' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.A1' = 'Elsewhere' } } $script:catalog
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $state
        $bottom = { ((& $script:M { param($s) Format-PickerScreen -State $s -Width 79 -Height 30 } $state).Text | Select-Object -Last 2 | ForEach-Object TrimEnd) -join ' ' }
        $state.Cursor = [array]::IndexOf(@($rows.Node.Name), 'a1')
        & $bottom | Should -Match 'Not installed by winget, so this list cannot update or remove it\.'
        $state.Cursor = [array]::IndexOf(@($rows.Node.Name), 'a3')
        & $bottom | Should -Not -Match 'Not installed by'
    }

    It 'leaves an app installed another way alone when Space adds everything not installed in its group (#625)' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.B1' = 'Elsewhere' } } $script:catalog
        $rootB = $script:catalog.Roots | Where-Object Name -eq 'Root B'
        $b1 = Find-Node -Nodes $rootB.Children -Name 'b1'
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $state
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $rootB     # 1: add everything not installed
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state $b1 | Should -Be '[=]'
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state (Find-Node -Nodes $rootB.Children -Name 'shared twin') | Should -Be '[x]'
    }

    It 'never checks an app installed another way, and says why (#699)' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.A1' = 'Elsewhere'; 'winget|Test.B2' = 'Elsewhere' } } $script:catalog
        $a1 = Find-Node -Nodes $script:catalog.Roots -Name 'a1'
        $box = { & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state $args[0] }
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $a1
        & $box $a1 | Should -Be '[=]' -Because 'Space does not check it'
        $state.Message | Should -Match '^a1 is here already; to switch, uninstall it'
        & $script:M { param($s) Set-PickerSelection -State $s -Mode All } $state
        & $box $a1 | Should -Be '[=]' -Because 'neither does "a"'
        $rootA = $script:catalog.Roots | Where-Object Name -eq 'Root A'
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $state
        1..3 | ForEach-Object {
            & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $rootA
            & $box $a1 | Should -Be '[=]' -Because "nor step $_ on its group"
        }
        & $script:M { param($s) Set-PickerSelection -State $s -Mode All } $state
        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $state
        @($plan.ByBundle.Values.Names) | Should -Not -Contain 'a1'
        $plan.Required | Should -Not -Contain 'b2' -Because 'what a checked package needs is here already'
        $plan.Kept | Should -Contain 'b2'
    }

    It 'locks on what a checked package needs' {
        & $script:box 'b2' | Should -Be '[!]'
    }

    It 'cycles a group: add what is not installed, then everything, then only what is installed, then back' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.A2' = $true; 'winget|Test.Shared' = $true } -Detail @{ 'winget|Test.Shared' = @{ UpdateAvailable = $true } } } $script:catalog
        $boxOf = { param($name) & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state (Find-Node -Nodes $script:catalog.Roots -Name $name) }
        $toggle = { param($node) & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $node }
        $rootB = $script:catalog.Roots | Where-Object Name -eq 'Root B'
        # How it was: b1 (new) unchecked, the installed shared package left as it is.
        & $toggle (Find-Node -Nodes $rootB.Children -Name 'b1')
        & $toggle (Find-Node -Nodes $rootB.Children -Name 'shared twin')
        & $boxOf 'shared twin' | Should -Be '[=]'

        & $toggle $rootB                                              # 1: add everything not installed
        & $boxOf 'b1' | Should -Be '[x]'
        & $boxOf 'b2' | Should -Be '[x]'
        & $boxOf 'shared twin' | Should -Be '[=]' -Because 'installed items keep their checkbox in this step'
        & $toggle $rootB                                              # 2: everything, upgrades too
        & $boxOf 'shared twin' | Should -Be '[*]'
        & $toggle $rootB                                              # 3: only what is installed
        & $boxOf 'shared twin' | Should -Be '[*]'
        & $boxOf 'b1' | Should -Be '[ ]'
        & $boxOf 'l1' | Should -Be '[ ]'
        & $toggle $rootB                                              # 4: back to how it was
        & $boxOf 'b1' | Should -Be '[ ]'
        & $boxOf 'shared twin' | Should -Be '[=]'
        & $boxOf 'l1' | Should -Be '[x]'
    }

    It 'skips a step that would change nothing' {
        # Everything in Child is checked and nothing is installed, so steps 1
        # and 2 would change nothing: the first Space goes straight to 3.
        $child = Find-Node -Nodes $script:catalog.Roots -Name 'Child'
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $child
        & $script:box 'c1' | Should -Be '[ ]'
    }

    It 'starts the group cycle over when the filter changes' {
        $rootB = $script:catalog.Roots | Where-Object Name -eq 'Root B'
        # Under 'shared' the first Space unchecks the shared package (steps 1
        # and 2 change nothing), leaving nothing checked among what the filter
        # shows. ('b1' would also show b1's dependency b2, #559.)
        $script:state.Filter = 'shared'
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $rootB
        # Under 'b2' nothing shown is checked either; only the filter tells the
        # two apart, and a new filter is a new cycle.
        $script:state.Filter = 'b2'
        & $script:M { param($s, $n) Get-PickerGroupStep -State $s -Node $n } $script:state $rootB | Should -Be 1
    }

    It 'starts the group cycle over after an item in the group changes' {
        $rootB = $script:catalog.Roots | Where-Object Name -eq 'Root B'
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $rootB             # 1: everything
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state (Find-Node -Nodes $rootB.Children -Name 'b1')
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $rootB             # a new cycle: everything again
        & $script:box 'b1' | Should -Be '[x]'
    }

    It 'shows a partly checked group' {
        $rootA = $script:catalog.Roots | Where-Object Name -eq 'Root A'
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state (Find-Node -Nodes $script:catalog.Roots -Name 'a1')
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $script:state $rootA | Should -Be '[~]'
    }

    # #695: "Also available" (removed in #701) said [ ] 0/9 over nine installed items.
    It 'shows a group whose items are all installed as complete, with nothing checked (#695)' {
        $child = Find-Node -Nodes $script:catalog.Roots -Name 'Child'
        foreach ($c2 in $true, 'Elsewhere') {
            $state = & $script:M { param($c, $i) New-PickerState -Catalog $c -Installed $i } $script:catalog @{ 'winget|Test.C1' = $true; 'winget|Test.C2' = $c2 }
            & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $state
            & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state $child | Should -Be '[=]'
            $line = @((& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 40 } $state).Text | Where-Object { $_ -match '\] Child\b' })[0]
            $line | Should -Match "$([char]0x2713) \+\[=\] Child  2/2"
        }
    }

    It 'shows a group as complete when each item is installed or checked (#695)' {
        $child = Find-Node -Nodes $script:catalog.Roots -Name 'Child'
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.C1' = $true } } $script:catalog
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $state
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state (Find-Node -Nodes $script:catalog.Roots -Name 'c2')
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state $child | Should -Be '[x]'
        $line = @((& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 40 } $state).Text | Where-Object { $_ -match '\] Child\b' })[0]
        $line | Should -Match '\[x\] Child  2/2'
        $line | Should -Not -Match "$([char]0x2713)" -Because 'c2 is not installed yet'
    }

    It 'shows a group with some items installed and the rest missing as partial (#695)' {
        $child = Find-Node -Nodes $script:catalog.Roots -Name 'Child'
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'winget|Test.C1' = $true } } $script:catalog
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $state
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state $child | Should -Be '[~]'
        $line = @((& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 40 } $state).Text | Where-Object { $_ -match '\] Child\b' })[0]
        $line | Should -Match '\[~\] Child  1/2'
    }

    It 'shows a group with nothing installed and nothing checked as empty' {
        $child = Find-Node -Nodes $script:catalog.Roots -Name 'Child'
        & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $script:state
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $script:state $child | Should -Be '[ ]'
    }

    It 'keeps one package declared by two bundles in step' {
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state (Find-Node -Nodes $script:catalog.Roots -Name 'shared twin')
        & $script:box 'shared' | Should -Be '[ ]'
    }

    It 'clears everything with n and restores the defaults with d' {
        $press = { param($k) & $script:M { param($s, $key) Invoke-PickerKey -State $s -Key $key } $script:state $k }
        $null = & $press (Key -Key N -Char 'n')
        & $script:box 'a1' | Should -Be '[ ]'
        & $script:box 'a2' | Should -Be '[=]'
        $null = & $press (Key -Key D -Char 'd')
        & $script:box 'a1' | Should -Be '[x]'
        & $script:box 'a2' | Should -Be '[*]'
    }
}

Describe 'The picker''s screen and keys (#543)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:state = & $script:M { param($c, $i, $d) New-PickerState -Catalog $c -Installed $i -Detail $d } $script:catalog $script:installed @{ 'winget|Test.A2' = @{ UpdateAvailable = $true; Installed = '1.0'; Available = '1.1' } }
        $script:press = { param($k) & $script:M { param($s, $key) Invoke-PickerKey -State $s -Key $key } $script:state $k }
        $script:screen = { (& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state).Text }
        # Puts the cursor on the row named $Name.
        $script:goto = {
            param([string]$Name)
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $script:state
            for ($i = 0; $i -lt $rows.Count; $i++) { if ($rows[$i].Node.Name -eq $Name) { $script:state.Cursor = $i; return } }
            throw "No row named $Name"
        }
    }

    It 'opens one level deep: each top-level group shows its items, with the cursor on the first group (#625)' {
        $lines = & $script:screen
        ($lines | Where-Object { $_ -match '\] Root A\b' }) | Should -Match '^>'
        $lines | Where-Object { $_ -match '\[x\] a1\b' } | Should -Not -BeNullOrEmpty
        $lines | Where-Object { $_ -match '\] b1\b' } | Should -Not -BeNullOrEmpty -Because 'every top-level group starts open'
        $lines | Where-Object { $_ -match '\] c1\b' } | Should -BeNullOrEmpty -Because 'a group inside a group stays folded'
    }

    It 'folds a group with Left and opens it again with Right, showing its items with their boxes' {
        $null = & $script:press (Key -Key LeftArrow)
        (& $script:screen) | Where-Object { $_ -match '\ba1\b' } | Should -BeNullOrEmpty
        $null = & $script:press (Key -Key RightArrow)
        $lines = & $script:screen
        $lines | Where-Object { $_ -match '\[x\] a1\b' } | Should -Not -BeNullOrEmpty
        $lines | Where-Object { $_ -match "$([char]0x2713) [ +-]\[\*\] a2\b" } | Should -Not -BeNullOrEmpty
    }

    # "installed" after the name read as part of it; a checkmark in its own
    # column says the same thing (#563).
    It 'marks an installed package with a checkmark, not a word after its name' {
        $lines = & $script:screen
        $a1 = @($lines | Where-Object { $_ -match '\] a1\b' })[0]
        $a2 = @($lines | Where-Object { $_ -match '\] a2\b' })[0]
        $a2 | Should -Match "$([char]0x2713) [ +-]\["
        $a1 | Should -Not -Match "$([char]0x2713)"
        $a2 | Should -Not -Match 'installed'
        $a1.IndexOf('[') | Should -Be $a2.IndexOf('[') -Because 'the checkmark column keeps the boxes in line'
    }

    It 'explains the checkmark in the legend' {
        (& $script:screen)[1] | Should -Match "$([char]0x2713) installed"
    }

    It 'filters to matching items as you type after /' {
        $null = & $script:press (Key -Key Oem2 -Char '/')
        foreach ($c in 'c1'.ToCharArray()) { $null = & $script:press (Key -Key A -Char $c) }
        $lines = & $script:screen
        $lines | Where-Object { $_ -match '\bc1\b' } | Should -Not -BeNullOrEmpty
        $lines | Where-Object { $_ -match '\ba1\b' } | Should -BeNullOrEmpty
    }

    It 'explains every box in a legend' {
        $legend = (& $script:screen) -join "`n"
        foreach ($box in '\[x\]', '\[\*\]', '\[>\]', '\[=\]', '\[!\]', '\[~\]', '\[R\]') { $legend | Should -Match "$box [a-z]" }
    }

    It 'colors each legend entry like the rows it explains' {
        $lines = & $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state
        $legend = @($lines | Where-Object { $_.Text -match '\[=\] ' -and $_.Segments })[0]
        $legend | Should -Not -BeNullOrEmpty
        foreach ($box in '[x]', '[*]', '[>]', '[=]', '[!]', '[~]', '[R]') {
            $segment = @($legend.Segments | Where-Object { $_.Text.StartsWith($box) })[0]
            $segment.Color | Should -Be (& $script:M { param($b) Get-PickerBoxColor -Box $b } $box) -Because "$box in the legend"
        }
        @('[x]', '[*]', '[>]', '[=]', '[!]' | ForEach-Object { & $script:M { param($b) Get-PickerBoxColor -Box $b } $_ } | Sort-Object -Unique).Count | Should -Be 5
    }

    It 'fits the keys and the legend in an 80-column console' {
        # 79: the picker leaves the last column free.
        $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 79 -Height 30 } $script:state).Text
        $lines[0] | Should -Not -Match '~\s*$' -Because 'a cut line ends in ~'
        $lines[1] | Should -Match '\[~\] some'
        $lines[1] | Should -Match "$([char]0x2713) installed" -Because 'the whole legend fits'
    }

    It 'marks an item that also sits in another top-level group' {
        & $script:goto 'Root B'
        (& $script:screen) | Where-Object { $_ -match 'shared twin' } | Should -Match '\(also in Root A\)'
    }

    It 'dims the "also in" note on a row the cursor is not on' {
        & $script:goto 'Root B'
        $all =& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:state
        $line = @($all | ForEach-Object { $_ } | Where-Object { $_.Text -match 'shared twin' })[0]
        $line | Should -Not -BeNullOrEmpty
        $line.Highlight | Should -BeFalse
        $line.Segments[-1].Text | Should -Match '^\s*\(also in Root A\)\s*$'
        $line.Segments[-1].Color | Should -Be 'DarkGray'
        (-join @($line.Segments | ForEach-Object Text)).TrimEnd() | Should -Be $line.Text.TrimEnd()
    }

    It 'keeps the truncation marker when a narrow window cuts a row with an "also in" note' {
        & $script:goto 'Root B'
        $all = & $script:M { param($s) Format-PickerScreen -State $s -Width 24 -Height 30 } $script:state
        $line = @($all | ForEach-Object { $_ } | Where-Object { $_.Text -match 'shared twin' })[0]
        $line.Text | Should -Match '~$'
        if ($line.PSObject.Properties['Segments'] -and $line.Segments) {
            -join @($line.Segments | ForEach-Object Text) | Should -Be $line.Text
        }
    }

    It 'says what Space will do to the group under the cursor' {
        (& $script:screen) -join "`n" | Should -Match 'Space: add everything not installed'
    }

    It 'cancels with Esc' {
        & $script:press (Key -Key Escape) | Should -Be 'Cancel'
    }

    It 'reviews with Enter and installs with y, sending each package to the bundle that declares it' {
        $null = & $script:press (Key -Key N -Char 'n')                 # clear everything
        & $script:goto 'Root B'
        $null = & $script:press (Key -Key Spacebar)                    # check all of Root B
        & $script:press (Key -Key Enter) | Should -Be 'Continue'
        (& $script:screen) -join "`n" | Should -Match 'b1'
        & $script:press (Key -Key Y -Char 'y') | Should -Be 'Confirm'

        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $script:state
        $rootB = $plan.ByBundle.Values | Where-Object Bundle -eq 'RootB'
        @($rootB.Names) | Should -Contain 'b1'
        @($rootB.Names) | Should -Contain 'b2'
        # The twin is owned by the first bundle that declares it, and the Tool
        # manifest Root B depends on is the package a3 of Root A.
        ($plan.ByBundle.Values | Where-Object Bundle -eq 'RootA').Names | Should -Be @('a3', 'shared')
        @($plan.Manifests).Count | Should -Be 0
    }

    It 'confirms the review with Enter, the key that opened it (#628)' {
        $null = & $script:press (Key -Key Enter)
        $script:state.ReviewOpened = [DateTime]::UtcNow.AddSeconds(-2)
        & $script:press (Key -Key Enter) | Should -Be 'Confirm'
    }

    It 'ignores an Enter right after the review opens, a held or doubled key (#628)' {
        $null = & $script:press (Key -Key Enter)
        & $script:press (Key -Key Enter) | Should -Be 'Continue'
        $script:state.Mode | Should -Be 'Review'
    }

    It 'keeps ignoring a held Enter: each repeat restarts the wait (#628)' {
        $null = & $script:press (Key -Key Enter)
        # The first repeat arrives after the keyboard's repeat delay.
        $script:state.ReviewOpened = [DateTime]::UtcNow.AddMilliseconds(-1000)
        & $script:press (Key -Key Enter) | Should -Be 'Continue'
        (([DateTime]::UtcNow - $script:state.ReviewOpened).TotalMilliseconds -lt 400) | Should -BeTrue
        & $script:press (Key -Key Enter) | Should -Be 'Continue'
    }

    It 'has nothing to confirm when nothing is checked (#628)' {
        $null = & $script:press (Key -Key N -Char 'n')
        $script:state.Required.Clear()
        $null = & $script:press (Key -Key Enter)
        $script:state.ReviewOpened = [DateTime]::UtcNow.AddSeconds(-2)
        & $script:press (Key -Key Enter) | Should -Be 'Continue'
        & $script:press (Key -Key Y -Char 'y') | Should -Be 'Continue'
        $screen = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $script:state).Text
        $screen[-1] | Should -Not -Match 'Enter installs'
    }

    It 'fits the scroll hint in 80 columns (#628)' {
        $null = & $script:press (Key -Key A -Char 'a')
        $null = & $script:press (Key -Key Enter)
        $null = & $script:press (Key -Key DownArrow)
        $last = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 8 } $script:state).Text[-1]
        $last | Should -Match 'above'
        $last | Should -Match 'Up/Down\)'
    }

    It 'leads the review with a highlighted Enter prompt and repeats it at the bottom (#628)' {
        $null = & $script:press (Key -Key N -Char 'n')
        & $script:goto 'Root B'
        $null = & $script:press (Key -Key Spacebar)
        $null = & $script:press (Key -Key Enter)
        $screen = & $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $script:state
        $screen[0].Highlight | Should -BeTrue
        $screen[0].Text | Should -Match 'Press Enter to install or update \d+ items'
        $screen[-1].Text | Should -Match 'Enter installs'
    }

    It 'lays the review out as the tree, each item under its group, once (#628)' {
        $null = & $script:press (Key -Key N -Char 'n')
        & $script:goto 'Root B'
        $null = & $script:press (Key -Key Spacebar)
        $null = & $script:press (Key -Key Enter)
        $text = @((& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 40 } $script:state).Text | ForEach-Object { $_.TrimEnd() })
        $group = [array]::FindIndex([string[]]$text, [Predicate[string]] { param($t) $t -match '^\s+Root B$' })
        $item = [array]::FindIndex([string[]]$text, [Predicate[string]] { param($t) $t -match '^\s+b1$' })
        $indent = { param($i) $text[$i].Length - $text[$i].TrimStart().Length }
        ($group -gt 0) | Should -BeTrue
        ($item -gt $group) | Should -BeTrue
        ((& $indent $item) -gt (& $indent $group)) | Should -BeTrue
        # One package, one line: the twin Root A and Root B both declare.
        @($text | Where-Object { $_ -match '^\s+shared$' }).Count | Should -Be 1
    }

    It 'installs a checked standalone manifest by its manifest name' {
        $null = & $script:press (Key -Key N -Char 'n')
        $tweak = Find-Node -Nodes $script:catalog.Roots -Name 'Tweak'
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $tweak
        (& $script:M { param($s) Get-PickerPlan -State $s } $script:state).Manifests | Should -Be @('Tweak')
    }

    It 'never plans an installed item the owner unchecked' {
        $null = & $script:press (Key -Key N -Char 'n')
        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $script:state
        @($plan.ByBundle.Keys).Count | Should -Be 0
    }
}

Describe 'The picker''s alternate screen (#625)' -Tag 'Light', 'Module' {
    # Leaving does not turn alternate scroll mode off: Windows Terminal has it
    # on by default, and turning it off would stop the wheel in less or vim.
    It 'enters the alternate screen with the mouse wheel sending Up/Down, and leaves the alternate screen' {
        $esc = [char]27
        $enter = & $script:M { Get-PickerScreenSequence -Mode Enter }
        $exit = & $script:M { Get-PickerScreenSequence -Mode Exit }
        $enter | Should -Be "$esc[?1049h$esc[?1007h"
        $exit | Should -Be "$esc[?1049l"
    }
}

Describe 'A second run and one-write drawing (#645)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:newState = { param($installed, $rerun) & $script:M { param($c, $i, $r) New-PickerState -Catalog $c -Installed $i -Rerun $r } $script:catalog $installed $rerun }
    }

    It 'starts from the default set on a new machine' {
        $state = & $script:newState $script:installed $false
        $state.Selected.Contains('winget|Test.A1') | Should -BeTrue
        $state.Selected.Contains('winget|Test.A2') | Should -BeTrue    # installed
    }

    It 'starts from what is installed once the picker has installed here' {
        $state = & $script:newState $script:installed $true
        $state.Selected.Contains('winget|Test.A1') | Should -BeFalse   # a default, not installed
        $state.Selected.Contains('winget|Test.A2') | Should -BeTrue    # installed: offered as an upgrade
    }

    It 'starts from what is installed when most of the default set is installed' {
        $installed = @{ 'winget|Test.A1' = $true; 'winget|Test.Shared' = $true; 'winget|Test.B1' = $true; 'winget|Test.C1' = $true; 'winget|Test.C2' = $true }
        $state = & $script:newState $installed $false
        $state.Selected.Contains('winget|Test.A1') | Should -BeTrue
        $state.Selected.Contains('winget|Test.D1') | Should -BeFalse   # a default, not installed
    }

    It 'records a picker install in the marker, so the next run starts from what is installed' {
        $marker = Join-Path $TestDrive 'picker-installed'
        & $script:M { param($m) $script:PickerInstalledMarkerPath = $m } $marker
        try {
            & $script:M { Set-PickerInstalledMarker }
            Test-Path -LiteralPath $marker | Should -BeTrue
        } finally { & $script:M { $script:PickerInstalledMarkerPath = $null } }
    }

    It 'draws a screen as one string of color codes, ending without a newline' {
        $esc = [char]27
        $lines = @(
            [pscustomobject]@{ Text = 'plain'; Color = 'Green'; Highlight = $false }
            [pscustomobject]@{ Text = 'cursor'; Color = 'Cyan'; Highlight = $true }
            [pscustomobject]@{ Text = 'ab'; Color = 'Gray'; Highlight = $false; Segments = @([pscustomobject]@{ Text = 'a'; Color = 'Magenta' }, [pscustomobject]@{ Text = 'b'; Color = 'White' }) }
        )
        $frame = & $script:M { param($l) ConvertTo-PickerFrame -Lines $l -Width 10 } $lines
        ($frame -is [string]) | Should -BeTrue
        $frame.StartsWith("$esc[?2026h$esc[H") | Should -BeTrue
        $frame.EndsWith("$esc[J$esc[?2026l") | Should -BeTrue
        $frame.Contains("$esc[92mplain") | Should -BeTrue
        $frame.Contains("$esc[30m$esc[106mcursor") | Should -BeTrue
        $frame.Contains("$esc[95ma$esc[97mb") | Should -BeTrue
        ([regex]::Matches($frame, "`r`n")).Count | Should -Be 2
    }
}

Describe 'Drawing the picker''s screen (#689)' -Tag 'Light', 'Module' {
    # The list came up as the single text "System.Object[]": the lines were
    # wrapped in a second array between building the screen and drawing it.
    BeforeAll {
        $script:drawState = & $script:M { param($c, $i) New-PickerState -Catalog $c -Installed $i } $script:catalog $script:installed
        $script:expected = (& $script:M { param($s) Format-PickerScreen -State $s -Width 100 -Height 30 } $script:drawState).Text
    }

    It 'writes every row to a console with an alternate screen' {
        $saved = [Console]::Out
        $writer = [System.IO.StringWriter]::new()
        try {
            [Console]::SetOut($writer)
            & $script:M { param($s) Write-PickerScreen -State $s -Width 100 -Height 30 -Alternate $true } $script:drawState
        } finally { [Console]::SetOut($saved) }
        $drawn = @(($writer.ToString() -replace "$([char]27)\[[?0-9;]*[A-Za-z]", '') -split "`r`n")
        $drawn.Count | Should -Be 29
        $drawn | ForEach-Object { $_.TrimEnd() } | Should -Be @($script:expected | ForEach-Object { $_.TrimEnd() })
        ($drawn -join "`n") | Should -Match '\] a1\b'
    }

    It 'writes every row to a console without one' {
        $script:hostText = [System.Text.StringBuilder]::new()
        Mock -ModuleName MarkMichaelis.ScoopBucket Clear-Host { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Host {
            [void]$script:hostText.Append("$Object")
            if (-not $NoNewline) { [void]$script:hostText.Append("`n") }
        }
        & $script:M { param($s) Write-PickerScreen -State $s -Width 100 -Height 30 -Alternate $false } $script:drawState
        $drawn = @($script:hostText.ToString().TrimEnd("`n") -split "`n")
        $drawn.Count | Should -BeGreaterThan 20
        ($drawn -join "`n") | Should -Match '\] a1\b'
        ($drawn -join "`n") | Should -Not -Match 'System\.Object'
    }
}

Describe 'Items set up for the bucket''s owner (#628)' -Tag 'Light', 'Module' {
    BeforeAll {
        $script:ownerBucket = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-picker-owner-$([guid]::NewGuid().ToString('N'))")
        New-FixtureBundle -Dir $script:ownerBucket -Bundle 'OwnRoot' -PackagesText "    [Package]@{ Name = 'plain'; Installer = 'winget'; Id = 'Test.Plain' }`n    [Package]@{ Name = 'mine'; Installer = 'scoop'; Id = 'MarkMichaelis/Mine' }"
        $cat = Join-Path $script:ownerBucket 'cat'
        New-Item -ItemType Directory -Path $cat | Out-Null
        Set-Content -LiteralPath (Join-Path $cat 'Mine.json') -Encoding UTF8 -Value (@{
                version = '1.00.000'; description = 'Sets up the owner''s things.'; '##' = 'picker: personal (#628)'
                url = @('https://example.invalid/placeholder'); installer = @{ script = @("Write-Host 'mine'") }
            } | ConvertTo-Json -Depth 4)
        Set-Content -LiteralPath (Join-Path $cat 'Hush.json') -Encoding UTF8 -Value (@{
                version = '1.00.000'; '##' = @('A note.', 'picker: hidden (#628)')
                url = @('https://example.invalid/placeholder'); installer = @{ script = @("Write-Host 'hush'") }
            } | ConvertTo-Json -Depth 4)
        $script:ownerCatalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $script:ownerBucket
        $script:newOwnerState = {
            param([string]$Data)
            $saved = $env:Data
            try {
                $env:Data = $Data
                & $script:M { param($c) New-PickerState -Catalog $c } $script:ownerCatalog
            } finally { $env:Data = $saved }
        }
        $script:ownerBox = { param($s, $name) & $script:M { param($st, $n) Get-PickerBox -State $st -Node $n } $s (Find-Node -Nodes $script:ownerCatalog.Roots -Name $name) }
    }
    AfterAll { Remove-Item -LiteralPath $script:ownerBucket -Recurse -Force -ErrorAction Ignore }

    It 'hides a personal item where $env:Data is not set (#649)' {
        $state = & $script:newOwnerState ''
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $state
        @($rows | Where-Object { $_.Node.Name -eq 'mine' }) | Should -BeNullOrEmpty -Because 'it reads from the Data folder, so it cannot work here'
        @($rows | Where-Object { $_.Node.Name -eq 'plain' }).Count | Should -Be 1
        $state.Leaves.Keys | Should -Not -Contain 'scoop|MarkMichaelis/Mine'
    }

    It 'leaves the caller''s catalog whole when it hides a personal item (#649)' {
        $null = & $script:newOwnerState ''
        Find-Node -Nodes $script:ownerCatalog.Roots -Name 'mine' | Should -Not -BeNullOrEmpty
    }

    It 'shows a personal item, checked, where $env:Data is set' {
        $state = & $script:newOwnerState 'D:\Data'
        & $script:ownerBox $state 'mine' | Should -Be '[x]'
        & $script:ownerBox $state 'plain' | Should -Be '[x]'
    }

    It 'checks nothing with m where $env:Data is not set (#649)' {
        $state = & $script:newOwnerState ''
        $m = [System.ConsoleKeyInfo]::new('m', [System.ConsoleKey]::M, $false, $false, $false)
        $null = & $script:M { param($s, $k) Invoke-PickerKey -State $s -Key $k } $state $m
        $state.Selected | Should -Not -Contain 'scoop|MarkMichaelis/Mine'
    }

    It 'leaves an installed personal item unchecked with m or a where $env:Data is not set (#649)' {
        $saved = $env:Data
        try {
            $env:Data = ''
            $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'scoop|MarkMichaelis/Mine' = $true } } $script:ownerCatalog
        } finally { $env:Data = $saved }
        foreach ($key in @(
                [System.ConsoleKeyInfo]::new('m', [System.ConsoleKey]::M, $false, $false, $false),
                [System.ConsoleKeyInfo]::new('a', [System.ConsoleKey]::A, $false, $false, $false))) {
            $null = & $script:M { param($s, $k) Invoke-PickerKey -State $s -Key $k } $state $key
            & $script:ownerBox $state 'mine' | Should -Be '[=]' -Because "$($key.KeyChar) must not re-run an item that needs the Data folder"
        }
        $lines = & $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $state
        $lines[0].Text | Should -Not -Match '\bmine\b' -Because 'the m key is not offered where it does nothing'
    }

    It 'leaves an installed personal item unchecked by Space on it or on its group where $env:Data is not set (#649)' {
        $saved = $env:Data
        try {
            $env:Data = ''
            $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'scoop|MarkMichaelis/Mine' = $true } } $script:ownerCatalog
        } finally { $env:Data = $saved }
        $mineNode = Find-Node -Nodes $script:ownerCatalog.Roots -Name 'mine'
        $null = & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $mineNode
        & $script:ownerBox $state 'mine' | Should -Be '[=]'
        $group = $state.Catalog.Roots | Where-Object Name -eq 'Own Root'
        $plainBoxes = for ($i = 0; $i -lt 4; $i++) {
            $null = & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $state $group
            & $script:ownerBox $state 'mine' | Should -Be '[=]' -Because "group press $($i + 1) must not check it"
            & $script:ownerBox $state 'plain'
        }
        # Steps 1, 3, 4, 1: step 2 (everything, upgrades too) would change
        # nothing but the locked item, so it is skipped rather than spent.
        $plainBoxes | Should -Be @('[x]', '[ ]', '[ ]', '[x]')
    }

    It 'clears every personal item with m, and checks them with m again' {
        $state = & $script:newOwnerState 'D:\Data'
        $m = [System.ConsoleKeyInfo]::new('m', [System.ConsoleKey]::M, $false, $false, $false)
        $null = & $script:M { param($s, $k) Invoke-PickerKey -State $s -Key $k } $state $m
        & $script:ownerBox $state 'mine' | Should -Be '[ ]'
        & $script:ownerBox $state 'plain' | Should -Be '[x]' -Because 'm touches only personal items'
        $null = & $script:M { param($s, $k) Invoke-PickerKey -State $s -Key $k } $state $m
        & $script:ownerBox $state 'mine' | Should -Be '[x]'
        & $script:ownerBox $state 'plain' | Should -Be '[x]'
    }

    It 'draws a personal item''s name in its own color and names the key in that color' {
        $state = & $script:newOwnerState 'D:\Data'
        $lines = & $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $state
        $row = @($lines | Where-Object { $_.Text -match '\] mine\b' })[0]
        $row.Segments | Where-Object { $_.Text -match '^mine' } | ForEach-Object Color | Should -Be 'Magenta'
        $row.Segments[0].Color | Should -Be (& $script:M { Get-PickerBoxColor -Box '[x]' }) -Because 'the box keeps the color of what will happen: mine starts checked where Data is set'
        $plain = @($lines | Where-Object { $_.Text -match '\] plain\b' })[0]
        $plain.PSObject.Properties['Segments'] | Should -BeNullOrEmpty
        ($lines[0].Segments | Where-Object Text -eq 'mine').Color | Should -Be 'Magenta'
        $lines[0].Text | Should -Not -Match '~\s*$' -Because 'the keys line fits 80 columns'
    }

    It 'shows the description of the row under the cursor without pressing ?' {
        $state = & $script:newOwnerState 'D:\Data'
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $state
        for ($i = 0; $i -lt $rows.Count; $i++) { if ($rows[$i].Node.Name -eq 'mine') { $state.Cursor = $i } }
        $text = (& $script:M { param($s) Format-PickerScreen -State $s -Width 120 -Height 20 } $state).Text
        ($text[-2..-1] -join ' ') | Should -Match 'Sets up the owner''s things\.'
    }

    It 'wraps a long description onto the two bottom lines' {
        $state = & $script:newOwnerState 'D:\Data'
        $mine = Find-Node -Nodes $state.Catalog.Roots -Name 'mine'
        $mine.Description = ('word ' * 30).Trim()
        try {
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $state
            for ($i = 0; $i -lt $rows.Count; $i++) { if ($rows[$i].Node.Name -eq 'mine') { $state.Cursor = $i } }
            $text = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $state).Text
            $text[-2].TrimEnd() | Should -Match '^(word ?)+$'
            $text[-1].TrimEnd() | Should -Match '^(word ?)+'
        } finally { $mine.Description = 'Sets up the owner''s things.' }
    }

    It 'keeps a manifest marked hidden out of the list' {
        Find-Node -Nodes $script:ownerCatalog.Roots -Name 'Hush' | Should -BeNullOrEmpty
    }

    It 'leaves an installed personal item alone where $env:Data is not set' {
        $saved = $env:Data
        try {
            $env:Data = ''
            $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'scoop|MarkMichaelis/Mine' = $true } } $script:ownerCatalog
        } finally { $env:Data = $saved }
        & $script:ownerBox $state 'mine' | Should -Be '[=]'
        $rows = & $script:M { param($s) Get-PickerRows -State $s } $state
        @($rows | Where-Object { $_.Node.Name -eq 'mine' }).Count | Should -Be 1 -Because 'an installed item never vanishes from the list (#649)'
    }

    It 'does not show a package''s maintainer notes as its description' {
        $plain = Find-Node -Nodes $script:ownerCatalog.Roots -Name 'plain'
        $plain.Description | Should -BeNullOrEmpty
    }
}

Describe 'Picker edge cases from review (#543)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:state = & $script:M { param($c, $i, $d) New-PickerState -Catalog $c -Installed $i -Detail $d } $script:catalog $script:installed @{ 'winget|Test.A2' = @{ UpdateAvailable = $true; Installed = '1.0'; Available = '1.1' } }
        $script:press = { param($k) & $script:M { param($s, $key) Invoke-PickerKey -State $s -Key $key } $script:state $k }
        $script:box = { param($name) & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $script:state (Find-Node -Nodes $script:catalog.Roots -Name $name) }
        $script:toggle = { param($name) & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state (Find-Node -Nodes $script:catalog.Roots -Name $name) }
    }

    It 'keeps the review screen inside the window and scrolls it' {
        $null = & $script:press (Key -Key A -Char 'a')
        $null = & $script:press (Key -Key Enter)
        $first = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 8 } $script:state).Text
        $first.Count | Should -Be 7
        $first[0] | Should -Match 'Press Enter'
        ($first -join "`n") | Should -Match 'below'
        $null = & $script:press (Key -Key PageDown)
        $next = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 8 } $script:state).Text
        $next[0] | Should -Match 'Press Enter'
        ($next -join "`n") | Should -Not -Be ($first -join "`n")
    }

    It 'toggles only the items a filter shows' {
        $null = & $script:press (Key -Key N -Char 'n')
        $null = & $script:press (Key -Key Oem2 -Char '/')
        foreach ($c in 'b1'.ToCharArray()) { $null = & $script:press (Key -Key A -Char $c) }
        $null = & $script:press (Key -Key Enter)         # keep the filter
        $null = & $script:press (Key -Key Spacebar)      # on Root B, the only group shown
        & $script:box 'b1' | Should -Be '[x]'
        & $script:box 'shared' | Should -Be '[ ]'
    }

    It 'shows and toggles everything in a group whose own name matches the filter' {
        $null = & $script:press (Key -Key N -Char 'n')
        $null = & $script:press (Key -Key Oem2 -Char '/')
        foreach ($c in 'Child'.ToCharArray()) { $null = & $script:press (Key -Key A -Char $c) }
        $null = & $script:press (Key -Key Enter)
        $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $script:state).Text
        $lines | Where-Object { $_ -match '\bc2\b' } | Should -Not -BeNullOrEmpty
        $null = & $script:press (Key -Key Spacebar)      # on Root A, shown for its Child group
        & $script:box 'c1' | Should -Be '[x]'
        & $script:box 'c2' | Should -Be '[x]'
        & $script:box 'a1' | Should -Be '[ ]'
    }

    It 'clears a kept filter with Esc before Esc cancels' {
        $null = & $script:press (Key -Key Oem2 -Char '/')
        $null = & $script:press (Key -Key C -Char 'c')
        $null = & $script:press (Key -Key Enter)
        & $script:press (Key -Key Escape) | Should -Be 'Continue'
        $script:state.Filter | Should -BeNullOrEmpty
        & $script:press (Key -Key Escape) | Should -Be 'Cancel'
    }

    It 'leaves an installed manifest unchecked, as Install-Package -Name * does' {
        $state = & $script:M { param($c) New-PickerState -Catalog $c -Installed @{ 'manifest|Tweak' = $true } } $script:catalog
        & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $state (Find-Node -Nodes $script:catalog.Roots -Name 'Tweak') | Should -Be '[=]'
    }

    It 'treats one Id in different casing as one item' {
        $null = & $script:press (Key -Key N -Char 'n')
        & $script:toggle 'shared lower'
        & $script:box 'shared' | Should -Be '[x]'
    }

    It 'shows the whole bundle a needed link will install as needed' {
        $null = & $script:press (Key -Key N -Char 'n')
        & $script:toggle 'a4'
        & $script:box 'c1' | Should -Be '[!]'
        & $script:box 'c2' | Should -Be '[!]'
        (& $script:M { param($s) Get-PickerPlan -State $s } $script:state).Required | Should -Not -Match 'MarkMichaelis/'
    }

    It 'treats a manifest reached by depends and by a package Id as one item' {
        $null = & $script:press (Key -Key N -Char 'n')
        $rootB = $script:catalog.Roots | Where-Object Name -eq 'Root B'
        $tool = $rootB.Children | Where-Object Name -eq 'Tool'
        & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:state $tool
        & $script:box 'a3' | Should -Be '[x]'
        $plan = & $script:M { param($s) Get-PickerPlan -State $s } $script:state
        @($plan.Manifests).Count | Should -Be 0
        ($plan.ByBundle.Values | Where-Object Bundle -eq 'RootA').Names | Should -Be @('a3')
    }

    It 'brings rows back into view after the tree shrinks' {
        $script:state.Top = 40
        $lines = (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $script:state).Text
        ($lines | Select-Object -Skip 2 -First 1) | Should -Match 'Root A'
    }

    It 'builds a tree with a link cycle and keeps the cycle visible' {
        $bucket = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-picker-cycle-$([guid]::NewGuid().ToString('N'))")
        try {
            New-FixtureBundle -Dir $bucket -Bundle 'CycRoot' -PackagesText "    [Package]@{ Name = 'to x'; Installer = 'scoop'; Id = 'MarkMichaelis/CycX' }`n    [Package]@{ Name = 'r1'; Installer = 'winget'; Id = 'Test.R1' }"
            New-FixtureBundle -Dir (Join-Path $bucket 'cat') -Bundle 'CycX' -PackagesText "    [Package]@{ Name = 'x1'; Installer = 'winget'; Id = 'Test.X1' }`n    [Package]@{ Name = 'to y'; Installer = 'scoop'; Id = 'MarkMichaelis/CycY' }"
            New-FixtureBundle -Dir (Join-Path $bucket 'cat') -Bundle 'CycY' -PackagesText "    [Package]@{ Name = 'to x'; Installer = 'scoop'; Id = 'MarkMichaelis/CycX' }`n    [Package]@{ Name = 'y1'; Installer = 'winget'; Id = 'Test.Y1' }"
            $catalog = & $script:M { param($b) Get-PackageCatalog -BucketPath $b } $bucket
            $x = ($catalog.Roots | Where-Object Name -eq 'Cyc Root').Children | Where-Object Name -eq 'Cyc X'
            $y = $x.Children | Where-Object Name -eq 'Cyc Y'
            $y.Children.Name | Should -Contain 'Cyc X'
            $state = & $script:M { param($c) New-PickerState -Catalog $c } $catalog
            $null = & $script:M { param($s) Invoke-PickerKey -State $s -Key ([ConsoleKeyInfo]::new([char]0, 'RightArrow', $false, $false, $false)) } $state
            (& $script:M { param($s) Format-PickerScreen -State $s -Width 80 -Height 20 } $state).Count | Should -Be 19
        } finally {
            Remove-Item -LiteralPath $bucket -Recurse -Force -ErrorAction Ignore
        }
    }
}

Describe 'Get-InstalledPackageMap (#543)' -Tag 'Light', 'Module' {
    It 'answers from one bulk query per engine' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{ winget = @{ 'test.a1' = @{ Installed = '1.0'; Available = '' } } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop { [pscustomobject]@{ Name = 'Tool'; Version = '1.0' } }
        $map = & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } $script:catalog
        $map['winget|Test.A1']           | Should -Be $true
        $map['winget|Test.A2']           | Should -Be $false
        $map['scoop|MarkMichaelis/Tool'] | Should -Be $true
        $map['manifest|Tweak']           | Should -Be $false
    }

    It 'reports a package winget lists under its exact name, but under another Id, as installed another way (#625)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{ winget = @{
                    'test.a1'    = @{ Id = 'Test.A1'; Name = 'a1'; Installed = '1.0'; Available = '' }
                    'vendor.b1'  = @{ Id = 'Vendor.B1'; Name = 'B1'; Installed = '2.0'; Available = '' }
                    'vendor.b2x' = @{ Id = 'Vendor.B2x'; Name = 'b2 extra'; Installed = '2.0'; Available = '' } } } }
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop { '' }
        $map = & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } $script:catalog
        $map['winget|Test.A1'] | Should -Be $true -Because 'its own engine has it'
        $map['winget|Test.B1'] | Should -BeOfType [string]
        $map['winget|Test.B1'] | Should -BeExactly 'Elsewhere' -Because 'winget lists B1 under another Id; names compare without case'
        $map['winget|Test.B2'] | Should -Be $false -Because 'only an exact name counts'
    }

    It 'reports items of an engine that is not on the machine as not installed' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop { '' }
        $map = & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } $script:catalog
        $map['winget|Test.A1'] | Should -Be $false
    }
}

Describe 'Install-Package with no arguments opens the picker (#543)' -Tag 'Light', 'Module' {
    BeforeEach {
        # Elevated, so no test reaches the real elevation prompt (#691).
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-ElevationContext { [pscustomobject]@{ Elevated = $true; Interactive = $false; Ssh = $false; SudoPath = $null; SudoMode = $null; PwshPath = 'pwsh' } }
    }

    It 'refuses without an interactive console and names the alternatives' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $false }
        { Install-Package -DryRun -SkipCompletion -BucketPath $script:bucket } |
            Should -Throw -ExpectedMessage "*install the default set: Install-Package -Name '``*'*"
    }

    It 'installs what the picker returns' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            # The owner clears everything, then checks b1.
            & (Get-Module MarkMichaelis.ScoopBucket) {
                param($c, $i)
                $state = New-PickerState -Catalog $c -Installed $i
                Set-PickerSelection -State $state -Mode None
                Switch-PickerNode -State $state -Node (($c.Roots | Where-Object Name -eq 'Root B').Children | Where-Object Name -eq 'b1')
                Get-PickerPlan -State $state
            } $Catalog $Installed
        }

        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker { }

        $rows = @(Install-Package -DryRun -SkipCompletion -IncludeUnchanged -BucketPath $script:bucket)

        $rows.Name | Should -Contain 'b1'
        $rows.Name | Should -Contain 'b2'
        $rows.Name | Should -Not -Contain 'a1'
        # A dry run installs nothing, so the next run still starts from the defaults (#645).
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker -Times 0 -Exactly
    }

    It 'records a real picker install, so the next run starts from what is installed (#645)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker {
            & (Get-Module MarkMichaelis.ScoopBucket) {
                param($c, $i)
                $state = New-PickerState -Catalog $c -Installed $i
                Set-PickerSelection -State $state -Mode None
                Switch-PickerNode -State $state -Node (($c.Roots | Where-Object Name -eq 'Root B').Children | Where-Object Name -eq 'b1')
                Get-PickerPlan -State $state
            } $Catalog $Installed
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker { }

        $null = @(Install-Package -SkipCompletion -BucketPath $script:bucket 6>$null)

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Set-PickerInstalledMarker -Times 1 -Exactly
    }

    It 'refuses before reading the bucket, so the answer is immediate' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $false }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages { @() }
        { Install-Package -SkipCompletion -BucketPath $script:bucket } | Should -Throw
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages -Times 0 -Exactly
    }

    It 'rejects an empty list of names instead of opening the picker' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker { throw 'the picker must not open' }
        { Install-Package -Name @() -DryRun -SkipCompletion -BucketPath $script:bucket } | Should -Throw '*empty*'
    }

    It 'installs nothing, and says so, when nothing is checked' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker { [pscustomobject]@{ ByBundle = @{}; Manifests = @() } }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall { }

        $rows = @(Install-Package -SkipCompletion -BucketPath $script:bucket -InformationVariable info 6>$null)

        $rows.Count | Should -Be 0
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall -Times 0 -Exactly
        ($info | ForEach-Object { "$_" }) -join ' ' | Should -Match 'nothing'
    }

    It 'installs nothing when the picker is cancelled' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PickerInteractive { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledPackageMap { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Show-PackagePicker { $null }
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall { }

        $rows = @(Install-Package -SkipCompletion -BucketPath $script:bucket)

        $rows.Count | Should -Be 0
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Invoke-PackageInstall -Times 0 -Exactly
    }
}
