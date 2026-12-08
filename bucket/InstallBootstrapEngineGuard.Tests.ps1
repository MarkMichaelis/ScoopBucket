#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Bootstrap engine-probe tests for install.ps1 (issue #432).

.DESCRIPTION
    install.ps1 used to probe for an engine with
    `Get-Command scoop -ErrorAction Ignore`. That guard is satisfied by the
    `scoop` / `choco` wrapper FUNCTIONS this repo's module exports -- and
    Get-Command's module auto-discovery finds them through PSModulePath even
    in a shell that never imported the module. The bootstrap therefore
    reported "scoop is installed" on machines with no scoop at all and
    silently skipped the install, leaving a half-populated scoop root.

    The decision logic lives in pure, parameterized helpers inside
    install.ps1. These tests extract those helpers from the script's AST and
    exercise them directly, so nothing here touches a real install, a real
    PATH registry hive, or C:\ProgramData\scoop.
#>

BeforeAll {
    $script:repoRoot    = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:installPath = Join-Path $script:repoRoot 'install.ps1'
    $script:installPath | Should -Exist

    $tokens = $null
    $errors = $null
    $script:installAst = [System.Management.Automation.Language.Parser]::ParseFile(
        $script:installPath, [ref]$tokens, [ref]$errors)
    $errors | Should -BeNullOrEmpty -Because 'install.ps1 must parse'

    $script:installFunctions = $script:installAst.FindAll({
            param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst]
        }, $false)

    # Dot-source only the helper functions -- never the imperative body,
    # which would install Chocolatey and scoop on the test machine.
    $wanted = @(
        'Test-EngineInstalled'
        'Select-EngineCommandPath'
        'Resolve-ScoopRoot'
        'Get-EngineInstallState'
        'Get-EngineRootBackupPath'
        'Merge-PathValue'
        'Test-DirectoryEmpty'
        'Update-PathFromRegistry'
        'Move-OrphanedEngineRoot'
        'Install-ScoopEngine'
        'Add-MachinePathEntry'
        'Install-ChocolateyEngine'
        'Invoke-ChocolateyInstaller'
        'Install-BootstrapGit'
        'Resolve-EnginePath'
        'Resolve-PowerShellPath'
        'Select-PowerShellMsiVersion'
        'Install-BootstrapPowerShell'
        'Get-BootstrapModulePath'
        'Get-BootstrapPickerArgument'
        'Get-BootstrapRegisterArgument'
        'Invoke-BootstrapPicker'
        'Resolve-BootstrapScoopRoot'
    )
    foreach ($fn in $script:installFunctions) {
        if ($fn.Name -in $wanted) { . ([scriptblock]::Create($fn.Extent.Text)) }
    }
}

Describe 'install.ps1 -- Test-EngineInstalled' -Tag 'Light', 'Meta' {

    It 'is not satisfied by a PowerShell function named scoop' {
        # THE regression this issue is about: module/.../Private/Legacy.ps1
        # defines and exports `function scoop`, and Get-Command finds it via
        # module auto-discovery even in a shell that never imported the
        # module. A wrapper must never count as an installed engine.
        #
        # PATH is emptied for the duration so the assertion holds on a
        # machine that also has a real scoop on PATH (like CI).
        function scoop { 'wrapper' }

        $savedPath = $env:Path
        try {
            $env:Path = ''
            (Get-Command scoop -ErrorAction Ignore) |
                Should -Not -BeNullOrEmpty -Because 'the wrapper function is in scope'
            Test-EngineInstalled -Name 'scoop' |
                Should -BeFalse -Because 'a Function is not an installed engine'
        } finally {
            $env:Path = $savedPath
        }
    }

    It 'is not satisfied by an alias named after the engine' {
        $name = 'choco_alias_probe_432'
        Set-Alias -Name $name -Value Get-Date -Scope Local
        (Get-Command $name -ErrorAction Ignore) | Should -Not -BeNullOrEmpty
        Test-EngineInstalled -Name $name | Should -BeFalse
    }

    It 'is satisfied by a real executable on PATH' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("engine432_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $savedPath = $env:Path
        try {
            Set-Content -LiteralPath (Join-Path $dir 'fakeengine432.cmd') -Value '@echo off' -Encoding ascii
            $env:Path = "$dir;$env:Path"
            Test-EngineInstalled -Name 'fakeengine432' | Should -BeTrue
        } finally {
            $env:Path = $savedPath
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'is satisfied by an external script on PATH (scoop.ps1 shim)' {
        $dir = Join-Path ([System.IO.Path]::GetTempPath()) ("engine432_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $savedPath = $env:Path
        try {
            Set-Content -LiteralPath (Join-Path $dir 'scriptengine432.ps1') -Value '"hi"' -Encoding ascii
            $env:Path = "$dir;$env:Path"
            Test-EngineInstalled -Name 'scriptengine432' | Should -BeTrue
        } finally {
            $env:Path = $savedPath
            Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'install.ps1 -- Select-EngineCommandPath' -Tag 'Light', 'Meta' {

    It 'prefers the ExternalScript shim so the engine keeps emitting objects' {
        $candidates = @(
            [pscustomobject]@{ CommandType = 'Application';    Source = 'C:\scoop\shims\scoop.cmd' }
            [pscustomobject]@{ CommandType = 'ExternalScript'; Source = 'C:\scoop\shims\scoop.ps1' }
        )
        Select-EngineCommandPath -Candidate $candidates | Should -Be 'C:\scoop\shims\scoop.ps1'
    }

    It 'falls back to an Application when no script shim resolved' {
        $candidates = @([pscustomobject]@{ CommandType = 'Application'; Source = 'C:\ProgramData\chocolatey\bin\choco.exe' })
        Select-EngineCommandPath -Candidate $candidates | Should -Be 'C:\ProgramData\chocolatey\bin\choco.exe'
    }

    It 'returns nothing when the engine did not resolve' {
        Select-EngineCommandPath -Candidate @() | Should -BeNullOrEmpty
        Select-EngineCommandPath -Candidate $null | Should -BeNullOrEmpty
    }
}

Describe 'install.ps1 -- Resolve-ScoopRoot' -Tag 'Light', 'Meta' {

    It 'honors an existing SCOOP value' {
        Resolve-ScoopRoot -ScoopEnvValue 'D:\myscoop' -ProgramDataPath 'C:\ProgramData' |
            Should -Be 'D:\myscoop'
    }

    It 'falls back to the ProgramData scoop root when SCOOP is unset' {
        Resolve-ScoopRoot -ScoopEnvValue '' -ProgramDataPath 'C:\ProgramData' |
            Should -Be 'C:\ProgramData\scoop'
        Resolve-ScoopRoot -ScoopEnvValue $null -ProgramDataPath 'C:\ProgramData' |
            Should -Be 'C:\ProgramData\scoop'
    }
}

Describe 'install.ps1 -- Get-EngineInstallState' -Tag 'Light', 'Meta' {

    It 'reports Installed only when the engine resolves AND apps\scoop exists' {
        Get-EngineInstallState -CommandFound $true -PayloadExists $true -RootExists $true -RootIsEmpty $false |
            Should -Be 'Installed'
    }

    It 'reports Orphaned when the root is populated but apps\scoop is missing' {
        # The state seen in the wild: leftover apps\ + shims\, no apps\scoop.
        # The upstream installer hard-fails here with Deny-Install
        # "exists and is not empty", so the bootstrap must move it aside.
        Get-EngineInstallState -CommandFound $false -PayloadExists $false -RootExists $true -RootIsEmpty $false |
            Should -Be 'Orphaned'
    }

    It 'reports Orphaned when a stale shim resolves but the app dir is gone' {
        Get-EngineInstallState -CommandFound $true -PayloadExists $false -RootExists $true -RootIsEmpty $false |
            Should -Be 'Orphaned'
    }

    It 'reports Unlinked -- never Orphaned -- when apps\scoop exists but PATH does not resolve scoop' {
        # A shell opened before scoop landed on Machine PATH has a stale
        # $env:Path, so the command probe says "missing" for a perfectly good
        # install. Classifying that as Orphaned would move a working scoop
        # root -- global apps, persist\, buckets and all -- aside and
        # reinstall from scratch. Never do that.
        Get-EngineInstallState -CommandFound $false -PayloadExists $true -RootExists $true -RootIsEmpty $false |
            Should -Be 'Unlinked'
    }

    It 'reports Missing when the root is absent or empty' {
        Get-EngineInstallState -CommandFound $false -PayloadExists $false -RootExists $false -RootIsEmpty $true |
            Should -Be 'Missing'
        Get-EngineInstallState -CommandFound $false -PayloadExists $false -RootExists $true -RootIsEmpty $true |
            Should -Be 'Missing'
    }
}

Describe 'install.ps1 -- Get-EngineRootBackupPath' -Tag 'Light', 'Meta' {

    It 'derives a sibling backup path stamped with the supplied timestamp' {
        Get-EngineRootBackupPath -Root 'C:\ProgramData\scoop' -Timestamp '20260101-120000' |
            Should -Be 'C:\ProgramData\scoop.orphaned-20260101-120000'
    }

    It 'ignores a trailing separator on the root' {
        Get-EngineRootBackupPath -Root 'C:\ProgramData\scoop\' -Timestamp '20260101-120000' |
            Should -Be 'C:\ProgramData\scoop.orphaned-20260101-120000'
    }
}

Describe 'install.ps1 -- Merge-PathValue' -Tag 'Light', 'Meta' {

    It 'concatenates Machine then User PATH' {
        Merge-PathValue -MachinePath 'C:\a;C:\b' -UserPath 'C:\c' | Should -Be 'C:\a;C:\b;C:\c'
    }

    It 'de-dupes case-insensitively while preserving order' {
        Merge-PathValue -MachinePath 'C:\a;C:\b' -UserPath 'c:\A;C:\d' | Should -Be 'C:\a;C:\b;C:\d'
    }

    It 'tolerates empty hives and empty segments' {
        Merge-PathValue -MachinePath $null -UserPath 'C:\c' | Should -Be 'C:\c'
        Merge-PathValue -MachinePath 'C:\a;;C:\b' -UserPath '' | Should -Be 'C:\a;C:\b'
    }
}

Describe 'install.ps1 -- Test-DirectoryEmpty' -Tag 'Light', 'Meta' {

    BeforeEach {
        $script:probeDir = Join-Path ([System.IO.Path]::GetTempPath()) ("empty432_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:probeDir -Force | Out-Null
    }

    AfterEach {
        icacls $script:probeDir /reset /t /q 2>&1 | Out-Null
        Remove-Item -LiteralPath $script:probeDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'reports a missing path as empty' {
        Test-DirectoryEmpty -Path (Join-Path $script:probeDir 'nope') | Should -BeTrue
    }

    It 'reports an empty directory as empty' {
        Test-DirectoryEmpty -Path $script:probeDir | Should -BeTrue
    }

    It 'reports a populated directory as not empty, hidden entries included' {
        $file = Join-Path $script:probeDir '.hidden'
        Set-Content -LiteralPath $file -Value 'x' -Encoding ascii
        (Get-Item -LiteralPath $file -Force).Attributes = 'Hidden'
        Test-DirectoryEmpty -Path $script:probeDir | Should -BeFalse
    }

    It 'fails closed: an unreadable directory is not reported as empty' {
        # Swallowing the access-denied error and reading the resulting empty
        # collection as "empty" would route a populated-but-locked-down scoop
        # root straight past the orphan handling.
        Set-Content -LiteralPath (Join-Path $script:probeDir 'payload.txt') -Value 'x' -Encoding ascii
        icacls $script:probeDir /deny "$([Environment]::UserName):(OI)(CI)(RX)" 2>&1 | Out-Null
        $probe = @(Get-ChildItem -LiteralPath $script:probeDir -Force -ErrorAction SilentlyContinue)
        if ($probe.Count -gt 0) {
            Set-ItResult -Skipped -Because 'this process can still enumerate the directory despite the deny ACE'
            return
        }
        Test-DirectoryEmpty -Path $script:probeDir -WarningAction SilentlyContinue | Should -BeFalse
    }
}

Describe 'install.ps1 -- Install-ScoopEngine' -Tag 'Light', 'Meta' {

    BeforeEach {
        $script:fakeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("scooproot432_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:fakeRoot -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') -Value 'x' -Encoding ascii
        $script:savedPath = $env:Path
        $script:savedScoop = $env:SCOOP
    }

    AfterEach {
        $env:Path = $script:savedPath
        $env:SCOOP = $script:savedScoop
        Remove-Item -LiteralPath $script:fakeRoot -Recurse -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'scooproot432_*' -ErrorAction SilentlyContinue |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'leaves an Installed root completely alone' {
        Install-ScoopEngine -Root $script:fakeRoot -State 'Installed'
        Test-Path -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') | Should -BeTrue
        $env:SCOOP | Should -Be $script:savedScoop
    }

    It 'never moves or reinstalls an Unlinked root' {
        # No -WhatIf here on purpose: the real code path must be
        # non-destructive, not merely previewable.
        Install-ScoopEngine -Root $script:fakeRoot -State 'Unlinked' -WarningAction SilentlyContinue
        Test-Path -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') | Should -BeTrue
        @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter "$(Split-Path $script:fakeRoot -Leaf).orphaned-*" -ErrorAction SilentlyContinue).Count |
            Should -Be 0
    }

    It 'moves nothing for an Orphaned root under -WhatIf' {
        Install-ScoopEngine -Root $script:fakeRoot -State 'Orphaned' -WhatIf -WarningAction SilentlyContinue
        Test-Path -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') | Should -BeTrue
    }

    It 'skips the install when the orphaned root was not moved aside' {
        # Declining (or -WhatIf-ing) the move must not fall through into the
        # installer, which would hit Deny-Install on the populated root.
        Move-OrphanedEngineRoot -Root $script:fakeRoot -WhatIf | Should -BeFalse
        Test-Path -LiteralPath $script:fakeRoot | Should -BeTrue
    }

    It 'moves an orphaned root to the timestamped sibling path' {
        Move-OrphanedEngineRoot -Root $script:fakeRoot -WarningAction SilentlyContinue | Should -BeTrue
        Test-Path -LiteralPath $script:fakeRoot | Should -BeFalse
        @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter "$(Split-Path $script:fakeRoot -Leaf).orphaned-*" -ErrorAction SilentlyContinue).Count |
            Should -Be 1
    }
}

Describe 'install.ps1 -- Install-ChocolateyEngine (issue #492)' -Tag 'Light', 'Meta' {

    BeforeEach {
        $script:fakeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("chocoroot492_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:fakeRoot -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') -Value 'x' -Encoding ascii
        $script:savedPath = $env:Path
        Mock Invoke-ChocolateyInstaller { }
        Mock Update-PathFromRegistry { }
        Mock Add-MachinePathEntry { }
    }

    AfterEach {
        $env:Path = $script:savedPath
        Remove-Item -LiteralPath $script:fakeRoot -Recurse -Force -ErrorAction SilentlyContinue
        Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter 'chocoroot492_*' -ErrorAction SilentlyContinue |
            Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'classifies a root with no choco.exe as Orphaned, not Installed' {
        Get-EngineInstallState -CommandFound $false -PayloadExists $false -RootExists $true -RootIsEmpty $false |
            Should -Be 'Orphaned'
    }

    It 'classifies choco.exe off PATH as Unlinked' {
        Get-EngineInstallState -CommandFound $false -PayloadExists $true -RootExists $true -RootIsEmpty $false |
            Should -Be 'Unlinked'
    }

    It 'leaves an Installed root completely alone' {
        Install-ChocolateyEngine -Root $script:fakeRoot -State 'Installed'
        Test-Path -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') | Should -BeTrue
        Should -Invoke Invoke-ChocolateyInstaller -Times 0 -Exactly
    }

    It 'repairs PATH for an Unlinked root without moving or reinstalling' {
        Install-ChocolateyEngine -Root $script:fakeRoot -State 'Unlinked' -WarningAction SilentlyContinue
        $env:Path -split ';' | Should -Contain (Join-Path $script:fakeRoot 'bin')
        Should -Invoke Add-MachinePathEntry -Times 1 -Exactly -ParameterFilter { $Entry -eq (Join-Path $script:fakeRoot 'bin') }
        Test-Path -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') | Should -BeTrue
        Should -Invoke Invoke-ChocolateyInstaller -Times 0 -Exactly
    }

    It 'skips the install when the orphaned root was not moved aside' {
        Mock Move-OrphanedEngineRoot { $false }
        Install-ChocolateyEngine -Root $script:fakeRoot -State 'Orphaned' -WarningAction SilentlyContinue
        Test-Path -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt') | Should -BeTrue
        Should -Invoke Invoke-ChocolateyInstaller -Times 0 -Exactly
    }

    It 'moves an orphaned root aside so the upstream installer can run' {
        Install-ChocolateyEngine -Root $script:fakeRoot -State 'Orphaned' -WarningAction SilentlyContinue
        Test-Path -LiteralPath $script:fakeRoot | Should -BeFalse
        @(Get-ChildItem -LiteralPath ([System.IO.Path]::GetTempPath()) -Filter "$(Split-Path $script:fakeRoot -Leaf).orphaned-*" -ErrorAction SilentlyContinue).Count |
            Should -Be 1
        Should -Invoke Invoke-ChocolateyInstaller -Times 1 -Exactly
    }

    It 'removes an empty root, which the upstream installer also refuses' {
        Remove-Item -LiteralPath (Join-Path $script:fakeRoot 'keepme.txt')
        Install-ChocolateyEngine -Root $script:fakeRoot -State 'Missing'
        Test-Path -LiteralPath $script:fakeRoot | Should -BeFalse
        Should -Invoke Invoke-ChocolateyInstaller -Times 1 -Exactly
    }
}

Describe 'install.ps1 -- Install-BootstrapGit (issue #498)' -Tag 'Light', 'Meta' {

    BeforeEach {
        $script:scoopCalls = [System.Collections.Generic.List[string]]::new()
        $script:fakeScoop = { $script:scoopCalls.Add($args -join ' ') }
        Mock Update-PathFromRegistry { }
    }

    It 'leaves a machine that already has git alone' {
        Mock Test-EngineInstalled { $true }
        Install-BootstrapGit -ScoopPath 'scoop.ps1'
        Should -Invoke Update-PathFromRegistry -Times 0 -Exactly
    }

    It 'installs main/mingit through scoop when git is missing' {
        $script:probes = 0
        Mock Test-EngineInstalled { $script:probes++; $script:probes -gt 1 }
        Set-Item -Path Function:\Invoke-FakeScoop -Value $script:fakeScoop
        Install-BootstrapGit -ScoopPath 'Invoke-FakeScoop'
        $script:scoopCalls | Should -Be @('install -g --no-update-scoop main/mingit') -Because 'a fresh scoop is outdated and its self-update needs the git this installs, which prints a red error (#622)'
        Should -Invoke Update-PathFromRegistry -Times 1 -Exactly
    }

    It 'stops with a clear error when git still does not resolve' {
        Mock Test-EngineInstalled { $false }
        Set-Item -Path Function:\Invoke-FakeScoop -Value $script:fakeScoop
        { Install-BootstrapGit -ScoopPath 'Invoke-FakeScoop' } | Should -Throw '*main/mingit*'
    }

    It 'no longer installs git through Chocolatey' {
        (Get-Content -LiteralPath $script:installPath -Raw) | Should -Not -Match 'choco.*install git'
    }
}

Describe 'install.ps1 -- PowerShell 7 for bundles (issue #504)' -Tag 'Light', 'Meta' {

    BeforeEach {
        Mock Update-PathFromRegistry { }
        $script:wingetCalls = [System.Collections.Generic.List[string]]::new()
        $script:wingetVersions = @('Found PowerShell [Microsoft.PowerShell]', 'Version', '-------', '7.7.0.0', '7.6.10.0', '7.6.9.0', '7.5.4.0')
        $script:wingetExit = @{}
        function script:Invoke-FakeWinget {
            $call = $args -join ' '
            $script:wingetCalls.Add($call)
            if ($args[0] -eq 'show') { $script:wingetVersions }
            $verb = if ($args[0] -eq 'pin') { 'pin' } else { [string]$args[0] }
            $global:LASTEXITCODE = if ($script:wingetExit.ContainsKey($verb)) { $script:wingetExit[$verb] } else { 0 }
        }
        Mock Resolve-EnginePath { 'Invoke-FakeWinget' }
    }

    It 'prefers the MSI build when it exists' {
        $saved = $env:ProgramFiles
        $root = Join-Path ([System.IO.Path]::GetTempPath()) ("pwsh504_" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path (Join-Path $root 'PowerShell\7') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'PowerShell\7\pwsh.exe') -Value 'x' -Encoding ascii
        Mock Resolve-EnginePath { 'D:\store\pwsh.exe' }
        try {
            $env:ProgramFiles = $root
            Resolve-PowerShellPath | Should -Be (Join-Path $root 'PowerShell\7\pwsh.exe')
        } finally {
            $env:ProgramFiles = $saved
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Context 'when the MSI build is absent' {

        BeforeEach {
            $script:savedProgramFiles = $env:ProgramFiles
            $script:emptyRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("pwsh504_" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:emptyRoot -Force | Out-Null
            $env:ProgramFiles = $script:emptyRoot
        }

        AfterEach {
            $env:ProgramFiles = $script:savedProgramFiles
            Remove-Item -LiteralPath $script:emptyRoot -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'does not take a Store pwsh under WindowsApps in its place (#281)' {
            Mock Resolve-EnginePath { 'C:\Users\u\AppData\Local\Microsoft\WindowsApps\pwsh.exe' }
            Resolve-PowerShellPath | Should -BeNullOrEmpty -Because 'the sealed MSIX build is what #281 avoids, so the MSI must still be installed'
        }

        It 'accepts a pwsh on PATH outside WindowsApps' {
            Mock Resolve-EnginePath { 'D:\tools\pwsh\pwsh.exe' }
            Resolve-PowerShellPath | Should -Be 'D:\tools\pwsh\pwsh.exe'
        }
    }

    It 'installs nothing when PowerShell 7 already exists' {
        Mock Resolve-PowerShellPath { 'D:\p7\pwsh.exe' }
        Install-BootstrapPowerShell | Should -Be 'D:\p7\pwsh.exe'
        Should -Invoke Resolve-EnginePath -Times 0 -Exactly
    }

    It 'installs the MSI from the winget default source when missing' {
        $script:probes = 0
        Mock Resolve-PowerShellPath { $script:probes++; if ($script:probes -gt 1) { 'D:\p7\pwsh.exe' } }
        Install-BootstrapPowerShell | Should -Be 'D:\p7\pwsh.exe'
        $install = $script:wingetCalls | Where-Object { $_ -like 'install *' }
        $install | Should -Match '--id Microsoft\.PowerShell --exact --source winget --scope machine'
    }

    It 'installs the newest 7.6 MSI, not the MSIX-only 7.7 (#622)' {
        $script:probes = 0
        Mock Resolve-PowerShellPath { $script:probes++; if ($script:probes -gt 1) { 'D:\p7\pwsh.exe' } }
        Install-BootstrapPowerShell | Out-Null
        $install = $script:wingetCalls | Where-Object { $_ -like 'install *' }
        $install | Should -Match '--version 7\.6\.10\.0\b' -Because '7.7 ships no MSI, so the newest 7.6 is the newest MSI'
        $install | Should -Match '--installer-type wix\b' -Because 'the 7.6 manifest lists the MSIX too, and only the MSI has a writable machine-wide profile (#281)'
    }

    It 'pins winget to 7.6.* so upgrade --all keeps the MSI (#622)' {
        $script:probes = 0
        Mock Resolve-PowerShellPath { $script:probes++; if ($script:probes -gt 1) { 'D:\p7\pwsh.exe' } }
        Install-BootstrapPowerShell | Out-Null
        $pin = $script:wingetCalls | Where-Object { $_ -like 'pin add *' }
        $pin | Should -Match '--id Microsoft\.PowerShell --exact --source winget --version 7\.6\.\* --force\b' -Because '--force replaces a pin left by an earlier run'
    }

    It 'warns but still returns PowerShell 7 when the pin fails (#622)' {
        $script:probes = 0
        Mock Resolve-PowerShellPath { $script:probes++; if ($script:probes -gt 1) { 'D:\p7\pwsh.exe' } }
        $script:wingetExit['pin'] = 1
        $result = Install-BootstrapPowerShell -WarningVariable warned -WarningAction SilentlyContinue
        $result | Should -Be 'D:\p7\pwsh.exe'
        ($warned -join ' ') | Should -Match 'pin PowerShell to 7\.6\.\*'
    }

    It 'stops with the exit code when winget cannot list the versions (#622)' {
        Mock Resolve-PowerShellPath { $null }
        $script:wingetExit['show'] = -1978335212
        { Install-BootstrapPowerShell } | Should -Throw '*winget show*-1978335212*'
        $script:wingetCalls | Where-Object { $_ -like 'install *' } | Should -BeNullOrEmpty
    }

    It 'does not pin, and names the exit code, when the install leaves no PowerShell 7 (#622)' {
        Mock Resolve-PowerShellPath { $null }
        $script:wingetExit['install'] = 5
        { Install-BootstrapPowerShell } | Should -Throw '*still not available*exit code 5*'
        $script:wingetCalls | Where-Object { $_ -like 'pin *' } | Should -BeNullOrEmpty
    }

    It 'stops before installing when winget lists no 7.6 release (#622)' {
        Mock Resolve-PowerShellPath { $null }
        $script:wingetVersions = @('Version', '-------', '7.7.0.0')
        { Install-BootstrapPowerShell } | Should -Throw '*7.6*MSI*'
        $script:wingetCalls | Where-Object { $_ -like 'install *' } | Should -BeNullOrEmpty
    }

    It 'names App Installer when winget is what is missing' {
        Mock Resolve-PowerShellPath { $null }
        Mock Resolve-EnginePath { $null }
        { Install-BootstrapPowerShell } | Should -Throw '*App Installer*'
    }

    It 'stops with a clear error when PowerShell 7 still does not resolve' {
        Mock Resolve-PowerShellPath { $null }
        { Install-BootstrapPowerShell } | Should -Throw '*still not available*'
    }

    It 'opens the package picker instead of installing a fixed bundle (#543)' {
        $body = Get-Content -LiteralPath $script:installPath -Raw
        $body | Should -Match 'Invoke-BootstrapPicker -ScoopPath \$scoopPath -PwshPath \$pwshPath -ModulePath \(Get-BootstrapModulePath -ScoopRoot \(Resolve-BootstrapScoopRoot -ScoopPath \$scoopPath -Fallback \$scoopRoot\)\)'
        $body | Should -Not -Match "'OSBasePackages' \| ForEach-Object"
        $body | Should -Not -Match '& \$scoopPath (install -g|update) \$(app|Name)\b' -Because 'a bundle run by scoop in this host would run under Windows PowerShell'
    }

    It 'finds the bucket''s module in the bucket clone' {
        Get-BootstrapModulePath -ScoopRoot 'C:\ProgramData\scoop' |
            Should -Be 'C:\ProgramData\scoop\buckets\MarkMichaelis\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    }

    It 'takes the scoop root from where scoop actually is' {
        function script:Invoke-PrefixScoop { 'D:\Tools\scoop\apps\scoop\current' }
        Resolve-BootstrapScoopRoot -ScoopPath 'Invoke-PrefixScoop' -Fallback 'C:\ProgramData\scoop' | Should -Be 'D:\Tools\scoop'
    }

    It 'falls back to the expected scoop root when scoop cannot say' {
        function script:Invoke-SilentScoop { }
        function script:Invoke-ThrowingScoop { throw 'scoop is broken' }
        Resolve-BootstrapScoopRoot -ScoopPath 'Invoke-SilentScoop' -Fallback 'C:\ProgramData\scoop' | Should -Be 'C:\ProgramData\scoop'
        Resolve-BootstrapScoopRoot -ScoopPath 'Invoke-ThrowingScoop' -Fallback 'C:\ProgramData\scoop' | Should -Be 'C:\ProgramData\scoop'
    }

    It 'registers the module from the bucket clone into PowerShell 7''s all-users profile (#628)' {
        $argv = @(Get-BootstrapRegisterArgument -ModulePath 'C:\s\buckets\MarkMichaelis\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1' -PwshPath 'C:\Program Files\PowerShell\7\pwsh.exe' -ScoopRoot 'C:\s')
        $argv[$argv.IndexOf('-File') + 1] | Should -Be (Join-Path 'C:\s\buckets\MarkMichaelis' 'Register-BucketModule.ps1')
        $argv[$argv.IndexOf('-ProfilePath') + 1] | Should -Be (Join-Path 'C:\Program Files\PowerShell\7' 'profile.ps1')
        $argv[$argv.IndexOf('-ScoopRoot') + 1] | Should -Be 'C:\s'
    }

    It 'runs Install-Package interactively' {
        $argv = @(Get-BootstrapPickerArgument -ModulePath 'C:\m\M.psd1')
        $argv | Should -Not -Contain '-NonInteractive'
        $argv | Should -Contain '-Command'
    }

    It 'loads the module from a folder with <Label> and exits 1 only when an install failed' -ForEach @(
        @{ Label = 'spaces and an apostrophe'; Folder = "it's here" }
        @{ Label = 'a typographic apostrophe'; Folder = "it$([char]0x2019)s here" }
    ) {
        # A stand-in module with the real name, so the module-qualified call resolves.
        $dir = Join-Path (Join-Path $TestDrive $Folder) 'MarkMichaelis.ScoopBucket'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $psm1 = Join-Path $dir 'MarkMichaelis.ScoopBucket.psm1'
        Set-Content -LiteralPath $psm1 -Value 'function Install-Package { [pscustomobject]@{ Name = "x"; Status = $env:BOOTSTRAP_STUB_STATUS } }'
        $argv = @(Get-BootstrapPickerArgument -ModulePath $psm1)
        $pwsh = (Get-Process -Id $PID).Path
        $saved = $global:LASTEXITCODE
        try {
            $env:BOOTSTRAP_STUB_STATUS = 'Installed'
            $null = & $pwsh @argv
            $LASTEXITCODE | Should -Be 0
            $env:BOOTSTRAP_STUB_STATUS = 'Failed'
            $null = & $pwsh @argv
            $LASTEXITCODE | Should -Be 1
        } finally {
            Remove-Item Env:\BOOTSTRAP_STUB_STATUS -ErrorAction Ignore
            $global:LASTEXITCODE = $saved
        }
    }

    It 'refuses to run <_> below PowerShell 7' -ForEach @('OSBasePackages', 'DeveloperBasePackages', 'ClientBasePackages', 'AIAgents') {
        (Get-Content -LiteralPath (Join-Path $PSScriptRoot "$_.ps1") -TotalCount 1) |
            Should -Be '#requires -Version 7.0'
    }

    Context 'Invoke-BootstrapPicker (#543)' {

        BeforeEach {
            $script:savedExitCode = $global:LASTEXITCODE
            $script:pwshCalls = [System.Collections.Generic.List[string]]::new()
            $script:fakeExitCode = 0
            function script:Invoke-FakePwsh { $script:pwshCalls.Add($args -join ' '); $global:LASTEXITCODE = $script:fakeExitCode }
            $script:modulePath = (New-Item -ItemType File -Path (Join-Path $TestDrive 'M.psd1') -Force).FullName
        }

        AfterEach {
            $global:LASTEXITCODE = $script:savedExitCode
        }

        It 'refreshes the buckets, then opens the picker under PowerShell 7' {
            Invoke-BootstrapPicker -ScoopPath 'Invoke-FakeScoop' -PwshPath 'Invoke-FakePwsh' -ModulePath $script:modulePath
            $script:pwshCalls | Should -HaveCount 2
            $script:pwshCalls[0] | Should -Match '-File Invoke-FakeScoop update$'
            $script:pwshCalls[1] | Should -Match '-Command Import-Module .*MarkMichaelis\.ScoopBucket\\Install-Package'
        }

        It 'warns, rather than stops, when Install-Package reports a failure' {
            $script:fakeExitCode = 1
            Invoke-BootstrapPicker -ScoopPath 'Invoke-FakeScoop' -PwshPath 'Invoke-FakePwsh' -ModulePath $script:modulePath -WarningVariable warned 3>$null
            $warned | Should -Not -BeNullOrEmpty
        }

        It 'says nothing more when the picker succeeds' {
            Invoke-BootstrapPicker -ScoopPath 'Invoke-FakeScoop' -PwshPath 'Invoke-FakePwsh' -ModulePath $script:modulePath -WarningVariable warned 3>$null
            $warned | Should -BeNullOrEmpty
        }

        It 'stops with a clear error when the bucket''s module is missing' {
            { Invoke-BootstrapPicker -ScoopPath 'Invoke-FakeScoop' -PwshPath 'Invoke-FakePwsh' -ModulePath (Join-Path $TestDrive 'missing.psd1') } |
                Should -Throw '*module*'
            $script:pwshCalls | Should -HaveCount 1 -Because 'the buckets are refreshed first, then the module is looked for'
        }
    }
}

Describe 'install.ps1 -- Select-PowerShellMsiVersion (issue #622)' -Tag 'Light', 'Meta' {

    It 'picks the newest 7.6 version, by version and not by text' {
        Select-PowerShellMsiVersion -Version @('7.6.9.0', '7.6.10.0', '7.6.2.0') | Should -Be '7.6.10.0'
    }

    It 'ignores 7.7 and later, which ship only the MSIX' {
        Select-PowerShellMsiVersion -Version @('7.7.0.0', '7.6.10.0', '7.8.0.0') | Should -Be '7.6.10.0'
    }

    It 'ignores the header lines and padding of winget show --versions' {
        Select-PowerShellMsiVersion -Version @('Found PowerShell [Microsoft.PowerShell]', 'Version', '--------', '  7.6.10.0  ') | Should -Be '7.6.10.0'
    }

    It 'does not take 7.60 for the 7.6 line' {
        Select-PowerShellMsiVersion -Version @('7.60.0.0', '7.6.1.0') | Should -Be '7.6.1.0'
    }

    It 'returns nothing when no 7.6 version is listed' {
        Select-PowerShellMsiVersion -Version @('7.7.0.0') | Should -BeNullOrEmpty
        Select-PowerShellMsiVersion -Version @() | Should -BeNullOrEmpty
    }
}

Describe 'install.ps1 -- engine guards' -Tag 'Light', 'Meta' {

    It 'never calls Get-Command without restricting -CommandType' {
        $bare = $script:installAst.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -eq 'Get-Command'
            }, $true) | Where-Object {
            $_.Extent.Text -notmatch '-CommandType'
        }
        ($bare | ForEach-Object { $_.Extent.Text }) | Should -BeNullOrEmpty `
            -Because 'an unrestricted Get-Command matches the module''s scoop/choco wrapper functions'
    }

    It 'probes choco, scoop and git through Test-EngineInstalled' {
        $probed = $script:installAst.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -eq 'Test-EngineInstalled'
            }, $true) | ForEach-Object { $_.Extent.Text }

        foreach ($engine in 'choco', 'scoop', 'git') {
            ($probed -join "`n") | Should -Match "'$engine'"
        }
    }

    It 'invokes the resolved scoop executable rather than the bare wrapper name' {
        $addBucket = $script:installFunctions | Where-Object Name -EQ 'Add-ScoopBucket'
        $addBucket | Should -Not -BeNullOrEmpty

        $bareEngineCalls = $addBucket.FindAll({
                param($n)
                $n -is [System.Management.Automation.Language.CommandAst] -and
                $n.GetCommandName() -in @('scoop', 'choco')
            }, $true) | ForEach-Object { $_.Extent.Text }

        $bareEngineCalls | Should -BeNullOrEmpty -Because 'Add-ScoopBucket must not depend on the module wrapper'
    }

    It 'refreshes PATH before probing whether scoop is installed' {
        # A stale $env:Path makes the command probe say "missing" for a good
        # install, which used to classify the root as orphaned.
        function Get-ScriptBodyCalls {
            param([string]$Name, [type[]]$Forbidden)
            $script:installAst.FindAll({
                    param($n)
                    $n -is [System.Management.Automation.Language.CommandAst] -and
                    $n.GetCommandName() -eq $Name
                }, $true) | Where-Object {
                $nested = $false
                $p = $_.Parent
                while ($p) {
                    if ($Forbidden | Where-Object { $p -is $_ }) { $nested = $true; break }
                    $p = $p.Parent
                }
                -not $nested
            }
        }

        $inFunction = [System.Management.Automation.Language.FunctionDefinitionAst]
        $conditional = [System.Management.Automation.Language.IfStatementAst]

        # The refresh must be unconditional: the one inside the choco `if`
        # only runs when choco was missing.
        $refresh = @(Get-ScriptBodyCalls -Name 'Update-PathFromRegistry' -Forbidden $inFunction, $conditional)
        $probe = @(Get-ScriptBodyCalls -Name 'Test-EngineInstalled' -Forbidden @($inFunction) |
                Where-Object { $_.Extent.Text -match "'scoop'" })
        $probe.Count | Should -Be 1
        $refresh.Count | Should -BeGreaterThan 0
        ($refresh | ForEach-Object { $_.Extent.StartOffset } | Measure-Object -Minimum).Minimum |
            Should -BeLessThan $probe[0].Extent.StartOffset
    }

    It 'refreshes PATH after installing an engine' {
        ($script:installFunctions | Where-Object Name -EQ 'Update-PathFromRegistry') |
            Should -Not -BeNullOrEmpty
        (Get-Content -LiteralPath $script:installPath -Raw) |
            Should -Match 'Update-PathFromRegistry'
    }
}
