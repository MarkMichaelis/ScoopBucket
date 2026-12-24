#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    The picker shows the owner's outline of the three base bundles (#563).

.DESCRIPTION
    Built from this bucket, not a fixture: the tree Install-Package -DryRun
    opens, with its default selection. Checks the shape and defaults the
    owner's outline and decisions in #563 settled -- not every row.
#>

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket
    # The outline is the owner's machine, where $env:Data is set: without it
    # the owner's personal items start unchecked (#628).
    $savedData = $env:Data
    # McAfeeUninstall is offered only where McAfee is installed (#701).
    Mock -ModuleName MarkMichaelis.ScoopBucket Get-Program { [pscustomobject]@{ Name = 'McAfee LiveSafe' } }
    try {
        $env:Data = 'C:\Data'
        $script:State = & $script:M {
            param($bucket)
            New-PickerState -Catalog (Get-PackageCatalog -BucketPath $bucket)
        } $PSScriptRoot
        $env:Data = ''
        $script:StateNoData = & $script:M { param($c) New-PickerState -Catalog $c } $script:State.Catalog
    } finally { $env:Data = $savedData }
    $script:Roots = $script:State.Catalog.Roots

    function script:Get-Child([object]$Node, [string]$Name) {
        $children = if ($Node.Kind -eq 'Group') { $Node.Children } else { & $script:M { param($n) Get-PickerSubItems -Node $n } $Node }
        @($children | Where-Object Name -eq $Name) | Select-Object -First 1
    }
    function script:Get-Root([string]$Name) { $script:Roots | Where-Object Name -eq $Name }
    function script:Test-Checked([object]$Node) { $script:State.Selected.Contains($Node.Identity) }
    function script:Get-AllNames {
        $names = [System.Collections.Generic.List[string]]::new()
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        $walk = {
            param($n)
            if (-not $seen.Add("$($n.Key)|$($n.Role)")) { return }
            $names.Add($n.Name)
            $kids = if ($n.Kind -eq 'Group') { $n.Children } else { & $script:M { param($x) Get-PickerSubItems -Node $x } $n }
            foreach ($c in @($kids)) { if ($c) { & $walk $c } }
        }
        foreach ($r in $script:Roots) { & $walk $r }
        $names
    }
}

Describe 'The picker shows the owner''s outline (#563)' -Tag 'Light', 'Picker' {
    Context 'Developer Base' {
        BeforeAll {
            $script:Dev = Get-Root 'Developer Base Packages'
            $script:GitTools = Get-Child $script:Dev 'Git Tools'
        }

        It 'starts with the Git Tools group, which is shown only there' {
            $script:Dev.Children[0].Name | Should -Be 'Git Tools'
            $script:GitTools.Kind | Should -Be 'Group'
            $script:Roots.Name | Should -Not -Contain 'Git Tools'
        }

        It 'lists Git Tools'' items in the outline''s order' {
            $script:GitTools.Children.Name | Should -Be @('Git', 'posh-git', 'Commit identity', 'GitHub CLI', 'GitKraken', 'Git Extensions', 'Lazygit')
        }

        It 'shows Git, required, with its set-up items under it' {
            $git = Get-Child $script:GitTools 'Git'
            $git.Package.Required | Should -BeTrue
            @(& $script:M { param($n) Get-PickerSubItems -Node $n } $git).Name |
                Should -Be @('ssh-agent', 'Global Git settings', 'Debug diff tools', 'Share Git settings from Data', 'Link ~\.ssh to Data')
        }

        It 'turns on every Git set-up item except linking ~\.ssh to Data' {
            $git = Get-Child $script:GitTools 'Git'
            foreach ($n in 'ssh-agent', 'Global Git settings', 'Debug diff tools', 'Share Git settings from Data') {
                Test-Checked (Get-Child $git $n) | Should -BeTrue -Because "$n is on in the outline"
            }
            Test-Checked (Get-Child $git 'Link ~\.ssh to Data') | Should -BeFalse
        }

        It 'leaves the owner''s personal items unchecked on a PC without $env:Data (#628)' {
            $git = Get-Child $script:GitTools 'Git'
            foreach ($node in (Get-Child $git 'Share Git settings from Data'), (Get-Child $script:GitTools 'Commit identity')) {
                $script:StateNoData.Selected.Contains($node.Identity) | Should -BeFalse -Because "$($node.Name) is personal"
            }
            $script:StateNoData.Selected.Contains((Get-Child $git 'ssh-agent').Identity) | Should -BeTrue
        }

        It 'shows each Git client''s companion under it' {
            (Get-Child (Get-Child $script:GitTools 'GitHub CLI') 'GitHub CLI settings').Role | Should -Be 'Companion'
            (Get-Child (Get-Child $script:GitTools 'GitKraken') 'GitKraken CLI').Role | Should -Be 'Companion'
        }

        It 'lists Node.js as an item of its own' {
            $script:Dev.Children.Name | Should -Contain 'Node.js'
        }

        It 'leaves Visual Studio and Android Platform Tools off' {
            Test-Checked (Get-Child $script:Dev 'Visual Studio') | Should -BeFalse
            Test-Checked (Get-Child $script:Dev 'Android Platform Tools') | Should -BeFalse
        }

        It 'leaves Visual Studio''s Git settings off while Visual Studio is off, and turns them on with it' {
            $vs = Get-Child $script:Dev 'Visual Studio'
            $settings = Get-Child $vs 'Git settings for Visual Studio'
            $settings.Role | Should -Be 'Companion'
            Test-Checked $settings | Should -BeFalse
            & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:State $vs
            try {
                Test-Checked $settings | Should -BeTrue
            } finally {
                & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $script:State $vs
            }
        }
    }

    Context 'OS Base' {
        BeforeAll { $script:OS = Get-Root 'OS Base Packages' }

        It 'shows the same Git and VS Code as Developer Base: one checkbox each' {
            $dev = Get-Root 'Developer Base Packages'
            (Get-Child $script:OS 'Git').Identity | Should -Be (Get-Child (Get-Child $dev 'Git Tools') 'Git').Identity
            (Get-Child $script:OS 'Visual Studio Code').Identity | Should -Be (Get-Child $dev 'Visual Studio Code').Identity
            @(& $script:M { param($n) Get-PickerSubItems -Node $n } (Get-Child $script:OS 'Git')).Count | Should -Be 5
        }

        It 'groups PowerShell after Windows Terminal: PowerShellCore on, the other two off' {
            $script:OS.Children[1].Name | Should -Be 'PowerShell'
            $ps = $script:OS.Children[1]
            $ps.Children.Name | Should -Be @('PowerShellCore', 'PowerShellCorePreview', 'Windows PowerShell 5.1 modules')
            Test-Checked $ps.Children[0] | Should -BeTrue
            Test-Checked $ps.Children[1] | Should -BeFalse
            Test-Checked $ps.Children[2] | Should -BeFalse
        }

        It 'shows the Az module under both PowerShell 7 editions only, on with PowerShellCore (#582)' {
            $ps = $script:OS.Children[1]
            $az = $null
            foreach ($edition in 'PowerShellCore', 'PowerShellCorePreview') {
                $sub = Get-Child (Get-Child $ps $edition) 'Az PowerShell module'
                $sub | Should -Not -BeNullOrEmpty -Because "$edition lists Az as a sub-item"
                $sub.Role | Should -Be 'Companion'
                if ($az) { $sub.Identity | Should -Be $az.Identity -Because 'one Az install serves both editions' }
                $az = $sub
            }
            @(& $script:M { param($n) Get-PickerSubItems -Node $n } (Get-Child $ps 'Windows PowerShell 5.1 modules')).Name |
                Should -Not -Contain 'Az PowerShell module' -Because 'Az is not installed for Windows PowerShell 5.1 (owner, #582)'
            Test-Checked $az | Should -BeTrue -Because 'Az is on by default (owner, #582)'
        }

        It 'turns on <_>' -ForEach @('TotalCommander', 'McAfeeUninstall') {
            Test-Checked (Get-Child $script:OS $_) | Should -BeTrue
        }
    }

    Context 'McAfeeUninstall on a PC without McAfee (#701)' {
        BeforeAll {
            Mock -ModuleName MarkMichaelis.ScoopBucket Get-Program { }
            $catalog = $script:State.Catalog
            $script:StateNoMcAfee = & $script:M { param($c) New-PickerState -Catalog $c } $catalog
            $id = 'scoop|MarkMichaelis/McAfeeUninstall'
            $script:StateToolInstalled = & $script:M { param($c, $i) New-PickerState -Catalog $c -Installed $i } $catalog @{ $id = $true }
        }

        It 'does not list it, and d and a do not check it' {
            $os = $script:StateNoMcAfee.Catalog.Roots | Where-Object Name -eq 'OS Base Packages'
            $os.Children.Name | Should -Contain 'EnableSudo'
            $os.Children.Name | Should -Not -Contain 'McAfeeUninstall'
            foreach ($mode in 'Defaults', 'All') {
                & $script:M { param($s, $m) Set-PickerSelection -State $s -Mode $m } $script:StateNoMcAfee $mode
                $script:StateNoMcAfee.Selected | Should -Not -Contain 'scoop|MarkMichaelis/McAfeeUninstall'
            }
        }

        It 'does not list it after it has run and McAfee is gone' {
            $os = $script:StateToolInstalled.Catalog.Roots | Where-Object Name -eq 'OS Base Packages'
            $os.Children.Name | Should -Not -Contain 'McAfeeUninstall'
        }
    }

    Context 'What no bundle installs (#701)' {
        It 'is listed directly in its group, with no "Also available" level' {
            Get-AllNames | Should -Not -Contain 'Also available'
            (Get-Root 'OS Base Packages').Children.Name | Should -Contain 'OpenSSHServer'
            (Get-Root 'Developer Base Packages').Children.Name | Should -Contain 'Avalonia Developer Tools'
        }
    }

    Context 'Client Base' {
        BeforeAll { $script:Client = Get-Root 'Client Base Packages' }

        It 'turns on <_>' -ForEach @('AdobeLightroomClassic', 'Epubor', 'SmugMug') {
            Test-Checked (Get-Child $script:Client $_) | Should -BeTrue
        }

        It 'leaves <_> off' -ForEach @('Handy', 'eSpeak NG') {
            Test-Checked (Get-Child $script:Client $_) | Should -BeFalse
        }

        It 'shows Node.js inside AI Agents only under the agents that need it' {
            (Get-Child $script:Client 'AI Agents').Children.Name | Should -Not -Contain 'Node.js'
        }
    }

    Context 'Prerequisites (#709)' {
        BeforeAll {
            $script:PlaywrightId = 'custom|playwright'
            $script:NodeId = 'winget|OpenJS.NodeJS.LTS'
            # The whole catalog: a state's own is already without the hidden items.
            $script:Whole = & $script:M { param($bucket) Get-PackageCatalog -BucketPath $bucket } $PSScriptRoot
            $script:NewState = {
                param([hashtable]$Installed = @{})
                $s = & $script:M { param($c, $i) New-PickerState -Catalog $c -Installed $i } $script:Whole $Installed
                & $script:M { param($s) Set-PickerSelection -State $s -Mode None } $s
                $s
            }
            $script:GetPlan = { param($s) & $script:M { param($s) Get-PickerPlan -State $s } $s }
            $script:Check = { param($s, $n) & $script:M { param($s, $n) Switch-PickerNode -State $s -Node $n } $s $n }
            $script:Mcp = Get-Child (Get-Child (Get-Root 'Client Base Packages') 'AI Agents') 'MCP Server Configuration'
        }

        It 'does not list Playwright anywhere, even when it is installed' {
            Get-AllNames | Should -Not -Contain 'Playwright'
            $s = & $script:NewState @{ $script:PlaywrightId = $true }
            $s.Leaves.Keys | Should -Not -Contain $script:PlaywrightId
        }

        It 'lists Node.js once, in Developer Base Packages' {
            @(Get-AllNames | Where-Object { $_ -eq 'Node.js' }).Count | Should -Be 1
            $s = & $script:NewState
            $s.Filter = 'Node.js'
            $rows = & $script:M { param($s) Get-PickerRows -State $s } $s
            $found = @($rows | Where-Object { $_.Node.Name -eq 'Node.js' })
            $found.Count | Should -Be 1
            $found[0].Parent | Should -Be '/bundle:DeveloperBasePackages'
        }

        It 'still installs both with MCP Server Configuration, and names them in the review' {
            $s = & $script:NewState
            & $script:Check $s $script:Mcp
            $plan = & $script:GetPlan $s
            $plan.Required | Should -Contain 'Node.js'
            $plan.Required | Should -Contain 'Playwright'
            $entry = @($plan.ByBundle.Values | Where-Object { $_.Names -contains 'MCP Server Configuration' })[0]
            $entry.Skip | Should -Not -Contain 'Playwright'
            $entry.Skip | Should -Not -Contain 'Node.js'
            $tree = & $script:M { param($s, $i) Get-PickerReviewTree -State $s -Identity $i } $s $plan.RequiredIds
            $tree.Text | Should -Contain 'Playwright'
        }

        It 'lists the MCP servers under MCP Server Configuration; GoDaddy only with gddy (#721)' {
            $names = { param($node) @(& $script:M { param($n) Get-PickerSubItems -Node $n } $node).Name }
            $always = 'Context7 MCP server', 'Playwright MCP server', 'File system MCP server', 'GitHub MCP server', 'PowerShell MCP server'
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-PackageTargetPresent { $false } -ParameterFilter { $Name -eq 'GoDaddy DNS MCP server' }
            $s = & $script:NewState
            & $names $s.Leaves['AIAgents|MCP Server Configuration'] | Should -Be $always
            Mock -ModuleName MarkMichaelis.ScoopBucket Test-PackageTargetPresent { $true } -ParameterFilter { $Name -eq 'GoDaddy DNS MCP server' }
            $s = & $script:NewState
            & $names $s.Leaves['AIAgents|MCP Server Configuration'] | Should -Be ($always + 'GoDaddy DNS MCP server')
        }

        It 'leaves out a server that is turned off, and then Playwright too (#721)' {
            $s = & $script:NewState
            & $script:Check $s $script:Mcp
            & $script:Check $s $s.Leaves['AIAgents|Playwright MCP server']
            $plan = & $script:GetPlan $s
            $plan.New | Should -Contain 'GitHub MCP server'
            $plan.New | Should -Not -Contain 'Playwright MCP server'
            $plan.Required | Should -Not -Contain 'Playwright'
            @($plan.ByBundle.Values | Where-Object Bundle -EQ 'AIAgents')[0].Skip | Should -Contain 'Playwright MCP server'
        }

        It 'starts a second run with the row and its installed servers checked (#721)' {
            $installed = & $script:M {
                param($c)
                Mock Get-PackageUpdateIndex { @{} }
                Mock Get-ScoopInstalledAppName { }
                Mock Get-InstalledAppRow { }
                Mock Get-OtherInstall { }
                # Only the GitHub server is in an agent's config file.
                Mock Get-PackagePresence {
                    if (-not $Package.VerifyScript -and -not @($Package.CliCommands).Count) { return @{ Present = $null } }
                    @{ Present = $Package.Name -eq 'GitHub MCP server' }
                }
                Get-InstalledPackageMap -Catalog $c
            } $script:Whole
            $s = & $script:M { param($c, $i) New-PickerState -Catalog $c -Installed $i -Rerun $true } $script:Whole $installed
            $s.Selected | Should -Contain 'AIAgents|MCP Server Configuration'
            $s.Selected | Should -Contain 'AIAgents|GitHub MCP server'
            $s.Selected | Should -Not -Contain 'AIAgents|PowerShell MCP server'
        }

        It 'marks the one Node.js row as needed when an agent is checked' {
            $s = & $script:NewState
            & $script:Check $s (Get-Child (Get-Child (Get-Root 'Client Base Packages') 'AI Agents') 'Codex CLI')
            $node = Get-Child (Get-Root 'Developer Base Packages') 'Node.js'
            & $script:M { param($s, $n) Get-PickerBox -State $s -Node $n } $s $node | Should -Be '[!]'
        }

        It 'warns that an installed Playwright still needs Node.js when Node.js is marked for removal' {
            $s = & $script:NewState @{ $script:NodeId = $true; $script:PlaywrightId = $true }
            $notes = & $script:M { param($s, $i) Get-PickerRemovalNotes -State $s -Identity $i } $s $script:NodeId
            $notes | Should -Contain 'Still needed by Playwright, which stays installed.'
        }
    }

    It 'no longer offers <_>' -ForEach @('Overdrive', 'WindowsPowerShell', 'WSL-Ubuntu-1804', 'WSL-Ubuntu-2004', 'GitConfigure') {
        Get-AllNames | Should -Not -Contain $_
    }

    It 'offers one WSL Ubuntu item, off' {
        $names = Get-AllNames
        $names | Should -Contain 'WSLUbuntu'
    }
}
