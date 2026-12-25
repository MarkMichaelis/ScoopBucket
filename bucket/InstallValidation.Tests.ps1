<#
.SYNOPSIS
    Tests of how "Validate Package Installs" divides, limits and judges its work
    (#578). Nothing is installed.
#>

Describe 'Validate Package Installs' -Tag 'Light' {

    BeforeAll {
        $script:repoRoot = Split-Path -Parent $PSScriptRoot
        $script:scripts  = Join-Path $repoRoot '.github\scripts'
        . (Join-Path $scripts 'InstallPlan.ps1')
        Import-Module (Join-Path $repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
        $script:packages = @(Get-Package -BucketPath $PSScriptRoot)
        $script:plan     = @(Get-InstallPlan -Package $packages)
        $script:jobs     = @(Get-InstallJobs -Bundle $packages.Bundle)
        $script:workflow = Get-Content (Join-Path $repoRoot '.github\workflows\validate-installs.yml') -Raw

        function New-TestPackage {
            param($Bundle, $Id, $Installer = 'winget', $Name = $Id, $Default = $true, $CISkip = '', $Source = '')
            [pscustomobject]@{
                Bundle = $Bundle; Id = $Id; Name = $Name; Installer = $Installer; Source = $Source
                Default = $Default; CISkip = $CISkip; Scope = ''; WingetExtraArgs = @()
            }
        }
    }

    Context 'Division into jobs' {
        It 'puts every bundle in exactly one job' {
            $inJobs = @($jobs.bundles | ForEach-Object { $_ -split ',' })
            ($inJobs | Sort-Object) | Should -Be ($packages.Bundle | Sort-Object -Unique)
        }

        It 'puts a bundle it does not know in the shared job' {
            $others = Get-InstallJobs -Bundle 'AIAgents', 'BrandNew' | Where-Object name -eq 'Others'
            $others.bundles | Should -Be 'BrandNew'
        }

        It 'gives each large bundle a job of its own' {
            foreach ($b in 'AIAgents', 'ClientBasePackages', 'DeveloperBasePackages', 'OSBasePackages') {
                ($jobs | Where-Object name -eq $b).bundles | Should -Be $b
            }
        }

        It 'installs a package that several bundles list only once' {
            $installed = @($plan | Where-Object { -not $_.SkipReason -and $_.Owner -eq $_.Bundle })
            $twice = $installed | Group-Object InstallerType, PackageId | Where-Object Count -gt 1
            $twice.Name | Should -BeNullOrEmpty
        }

        It 'lets a bundle that installs the package own it, not one that skips it' {
            $two = Get-InstallPlan -Package @(
                New-TestPackage -Bundle 'A' -Id 'Some.App' -Default $false
                New-TestPackage -Bundle 'B' -Id 'Some.App'
            )
            $two.Owner | Should -Be 'B', 'B'
        }

        It 'never installs a bundle from inside another bundle' {
            $bundles = $packages.Bundle | Sort-Object -Unique
            $nested = $plan | Where-Object { -not $_.SkipReason -and $_.PackageId -replace '^MarkMichaelis/' -in $bundles }
            $nested.PackageId | Should -BeNullOrEmpty
            ($plan | Where-Object PackageId -eq 'MarkMichaelis/AIAgents').SkipReason | Should -Match 'Bundle'
        }
    }

    Context 'What is not installed, and why' {
        It 'gives the reason for <Case>' -ForEach @(
            @{ Case = 'a package that is off by default'; Splat = @{ Default = $false };                   Expected = '^Not installed by default$' }
            @{ Case = 'a package with its own CISkip';    Splat = @{ CISkip = 'needs a window' };          Expected = '^needs a window$' }
            @{ Case = 'a custom installer';               Splat = @{ Installer = 'custom' };               Expected = '^Not tested' }
            @{ Case = 'a dotnet tool';                    Splat = @{ Installer = 'dotnetTool' };           Expected = '^Not tested' }
            @{ Case = 'a Store app';                      Splat = @{ Source = 'msstore' };                 Expected = 'Store' }
        ) {
            (Get-InstallPlan -Package (New-TestPackage -Bundle 'A' -Id 'Some.App' @Splat)).SkipReason | Should -Match $Expected
        }

        It 'skips Office, whose choco entry has a display name that differs from its id (#471)' {
            # Without its own CISkip, the list of the runner has to catch it.
            $office = New-TestPackage -Bundle 'A' -Id 'Office365ProPlus' -Name 'Microsoft 365 Apps' -Installer 'choco'
            (Get-InstallPlan -Package $office).SkipReason | Should -Match 'license activation'
        }

        It 'skips Lightroom Classic, whose installer waits for an Adobe sign-in' {
            (Get-InstallPlan -Package $packages | Where-Object PackageId -Like '*AdobeLightroomClassic').SkipReason |
                Should -Match 'sign-in'
        }

        It 'has no skip entry for a package that no bundle declares' {
            $dead = $script:CISkipPackages.Keys | Where-Object { $_ -notin $packages.Id }
            $dead | Should -BeNullOrEmpty
        }

        It 'gives a custom package without an id its name as id' {
            (Get-InstallPlan -Package (New-TestPackage -Bundle 'A' -Id '' -Name 'My Setup' -Installer 'custom')).PackageId | Should -Be 'My Setup'
        }
    }

    Context 'Limits' {
        It 'keeps installing while there is time and space' {
            Get-InstallStopReason -ElapsedMinutes 1 -FreeGB 50 | Should -BeNullOrEmpty
        }

        It 'stops when the disk is nearly full' {
            Get-InstallStopReason -ElapsedMinutes 1 -FreeGB 4.9 | Should -Match 'free'
        }

        It 'stops when the time budget is used up' {
            Get-InstallStopReason -ElapsedMinutes $InstallBudgetMinutes -FreeGB 50 | Should -Match 'time budget'
        }

        It 'leaves room in the install step for one package that times out' {
            $source = Get-Content (Join-Path $scripts 'Test-Installs.ps1') -Raw
            $limits = [regex]::Matches($source, '\$script:(?:Default|Scoop)TimeoutSec\s*=\s*(\d+)') | ForEach-Object { [int]$_.Groups[1].Value / 60 }
            $limits.Count | Should -Be 2
            $longest = ($limits | Measure-Object -Maximum).Maximum
            $workflow -match '(?s)id: test\r?\n.*?timeout-minutes: (\d+)' | Should -BeTrue
            [int]$Matches[1] | Should -BeGreaterThan ($InstallBudgetMinutes + $longest)
        }

        It 'lets no step run into the limit of the job, because that is not reported' {
            $workflow -match '(?s)\n  validate-installs:(.+?)\n  # One job files' | Should -BeTrue
            $job = $Matches[1]
            $steps = @($job -split '(?m)^      - name: ' | Select-Object -Skip 1)
            $minutes = foreach ($step in $steps) {
                $step -match '(?m)^        timeout-minutes: (\d+)' | Should -BeTrue -Because "'$(($step -split "`n")[0])' needs a limit"
                [int]$Matches[1]
            }
            $job -match '(?m)^    timeout-minutes: (\d+)' | Should -BeTrue
            [int]$Matches[1] | Should -BeGreaterThan ($minutes | Measure-Object -Sum).Sum
        }

        It 'kills everything that a package started when it runs out of time' {
            $marker = "578$(Get-Random -Minimum 100000 -Maximum 999999)"
            $module = Get-Module MarkMichaelis.ScoopBucket
            $result = & $module {
                param($m)
                Invoke-WithTimeout -FilePath 'cmd' -Arguments '/c', "cmd /c ping -n 60 127.0.0.1 -w $m" -TimeoutSeconds 2 -CaptureOutput
            } $marker
            $result.TimedOut | Should -BeTrue
            Start-Sleep -Milliseconds 500
            Get-CimInstance Win32_Process -Filter "CommandLine LIKE '%-w $marker%' AND NOT Name LIKE 'pwsh%'" | Should -BeNullOrEmpty
        }
    }

    Context 'What an installer waited for' {
        BeforeAll {
            $source = (Get-Content (Join-Path $scripts 'Test-Installs.ps1') -Raw) -replace "`r"
            if ($source -notmatch '(?ms)(function Invoke-WithTimeout\s*\{.+?\n\})') { throw 'Invoke-WithTimeout not found' }
            . ([scriptblock]::Create($Matches[1]))
            function Get-OpenWindow { 'Set-up: Please sign in' }
            function Save-WindowPicture {
                param($Folder)
                $null = New-Item -ItemType Directory $Folder -Force
                Set-Content (Join-Path $Folder 'Set-up.png') 'picture'
            }
            $script:savedRunner = $env:GITHUB_ACTIONS; $script:savedTemp = $env:TEMP
        }
        BeforeEach { $env:TEMP = Join-Path $TestDrive ([guid]::NewGuid()); $null = New-Item -ItemType Directory $env:TEMP }
        AfterEach { $env:GITHUB_ACTIONS = $savedRunner; $env:TEMP = $savedTemp }

        It 'names and pictures the open windows when a package runs out of time on a runner' {
            $env:GITHUB_ACTIONS = 'true'
            $result = Invoke-WithTimeout -Command 'ping -n 30 127.0.0.1' -TimeoutSeconds 3
            $result.TimedOut | Should -BeTrue
            $result.Output   | Should -Match 'Open windows before the time-out: Set-up: Please sign in'
            Join-Path $env:TEMP 'ScoopBucket\windows\Set-up.png' | Should -Exist
        }

        It 'says nothing about windows when the package finishes, and leaves no job behind' {
            $env:GITHUB_ACTIONS = 'true'
            $before = @(Get-Job).Count
            $result = Invoke-WithTimeout -Command 'exit 3' -TimeoutSeconds 60
            $result.ExitCode | Should -Be 3
            $result.Output   | Should -Not -Match 'Open windows'
            @(Get-Job).Count | Should -Be $before
        }

        It 'goes on with the next package when a window does not answer' {
            $env:GITHUB_ACTIONS = 'true'
            function Save-WindowPicture { [Threading.Thread]::Sleep(25000) }
            $before = @(Get-Job).Count
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $result = Invoke-WithTimeout -Command 'ping -n 30 127.0.0.1' -TimeoutSeconds 3
            $clock.Elapsed.TotalSeconds | Should -BeLessThan 18
            @(Get-Job).Count | Should -Be $before -Because 'a job left behind keeps the script from ending'
            $result.Output | Should -Match 'Open windows before the time-out: Set-up: Please sign in'
        }

        It 'uploads the pictures from the folder where the install step saves them' {
            $workflow | Should -Match '(?m)^\s+\$\{\{ env\.ARTIFACT_DIR \}\}/windows/\*\.png'
        }

        It 'does not look at the windows on a workstation' {
            $env:GITHUB_ACTIONS = $null
            (Invoke-WithTimeout -Command 'ping -n 30 127.0.0.1' -TimeoutSeconds 2).Output | Should -Not -Match 'Open windows'
            Join-Path $env:TEMP 'ScoopBucket\windows' | Should -Not -Exist
        }
    }

    Context 'A run of the install script, with the installers replaced' {
        BeforeAll {
            $source = (Get-Content (Join-Path $scripts 'Test-Installs.ps1') -Raw) -replace "`r"
            $functions = foreach ($name in 'Add-Result', 'Skip-Package', 'Get-AllPackages', 'Get-PackagesFromScript',
                'Find-HashTableBlocks', 'Get-IterationInstaller') {
                if ($source -match "(?ms)(function\s+$name\s*\{.+?\n\})") { $Matches[1] } else { throw "$name not found" }
            }
            # From the discovery to the end of the loop. The loop is inside a try.
            $from = $source.IndexOf('$packages = Get-AllPackages')
            $to   = $source.IndexOf("# ====", $source.IndexOf('# Execute installs grouped'))
            $script:body = [scriptblock]::Create(($functions -join "`n") + "`n" + $source.Substring($from, $to - $from) + '} finally {}')

            function Invoke-InstallRun {
                param([string[]]$Bundle, [double[]]$FreeGB = 50)
                $savedTemp = $env:TEMP; $savedActions = $env:GITHUB_ACTIONS
                $env:TEMP = Join-Path $TestDrive ([guid]::NewGuid()); $env:GITHUB_ACTIONS = $null
                New-Item -ItemType Directory $env:TEMP | Out-Null
                $bucketPath = $PSScriptRoot
                $script:Results = [Collections.ArrayList]::new()
                $script:installed = [Collections.Generic.List[string]]::new()
                $script:space = [Collections.Generic.Queue[double]]::new($FreeGB)
                function Install-Fake {
                    param($Name, $PackageId, $SourceScript, $Scope, $ExtraArgs)
                    $script:installed.Add($PackageId)
                    Add-Result -Name $Name -PackageId $PackageId -InstallerType 'fake' -SourceScript $SourceScript -Status 'pass'
                }
                # The real one takes seconds per call.
                $declared = $script:packages
                function Get-Package { $declared }
                Set-Alias Install-WingetPackage Install-Fake
                Set-Alias Install-ScoopPackage Install-Fake
                Set-Alias Install-ChocoPackage Install-Fake
                function Get-FreeSpaceGB { if ($script:space.Count -gt 1) { $script:space.Dequeue() } else { $script:space.Peek() } }
                try { . $body 6>$null } finally { $env:TEMP = $savedTemp; $env:GITHUB_ACTIONS = $savedActions }
            }
        }

        It 'installs only the packages of the bundle, and records what it skips' {
            Invoke-InstallRun -Bundle 'GitTools'
            $installed | Should -Contain 'GitHub.cli'
            $installed | Should -Not -Contain '7Zip.7Zip'
            $installed | Should -Not -Contain 'MarkMichaelis/GitLinkSshToData'
            ($Results | Where-Object PackageId -eq 'MarkMichaelis/GitLinkSshToData').Command |
                Should -Be 'SKIPPED: Not installed by default'
        }

        It 'records how long each package took and the free space around it' {
            Invoke-InstallRun -Bundle 'GitTools'
            $row = $Results | Where-Object PackageId -eq 'GitHub.cli'
            $row.StartedAt    | Should -Not -BeNullOrEmpty
            $row.Minutes      | Should -BeGreaterOrEqual 0
            $row.FreeGBBefore | Should -Be 50
            $row.FreeGBAfter  | Should -Be 50
        }

        It 'stops on a nearly full disk and lists the rest as not reached' {
            # Checked before each package, then measured before and after it.
            Invoke-InstallRun -Bundle 'GitTools' -FreeGB 50, 50, 3
            $installed.Count | Should -Be 1
            $rest = @($Results | Where-Object Status -eq 'not-reached')
            $rest.Count | Should -BeGreaterThan 5
            $rest[0].Command | Should -Match '^NOT REACHED: Only 3 GB'
        }

        It 'refuses a bundle that does not exist' {
            { Invoke-InstallRun -Bundle 'NoSuchBundle' } | Should -Throw '*NoSuchBundle*'
        }

        It 'installs all bundles without the option' {
            Invoke-InstallRun
            $installed | Should -Contain 'GitHub.cli'
            $installed | Should -Contain '7Zip.7Zip'
            ($installed | Group-Object | Where-Object Count -gt 1).Name | Should -BeNullOrEmpty
        }
    }

    Context 'Which job judges a package' {
        BeforeEach {
            $script:savedTemp = $env:TEMP
            $env:TEMP = Join-Path $TestDrive ([guid]::NewGuid())
            $script:resultDir = Join-Path $env:TEMP 'ScoopBucket\test-results'
        }
        AfterEach { $env:TEMP = $script:savedTemp }

        It 'judges every package when there are no results' {
            Test-InThisJob -PackageId 'Any.App' | Should -BeTrue
        }

        It 'judges packages of this job, also failed ones, and no others' {
            New-Item -ItemType Directory $resultDir -Force | Out-Null
            @(
                @{ PackageId = 'Good.App'; InstallerType = 'winget'; Status = 'pass' }
                @{ PackageId = 'Bad.App'; InstallerType = 'winget'; Status = 'fail' }
                @{ PackageId = 'Late.App'; InstallerType = 'winget'; Status = 'not-reached' }
            ) | ConvertTo-Json | Set-Content (Join-Path $resultDir 'latest.json')
            Test-InThisJob -PackageId 'Good.App'  | Should -BeTrue
            Test-InThisJob -PackageId 'Bad.App'   | Should -BeTrue
            Test-InThisJob -PackageId 'Late.App'  | Should -BeFalse
            Test-InThisJob -PackageId 'Other.App' | Should -BeFalse
        }

        It 'judges nothing when no package was reached' {
            New-Item -ItemType Directory $resultDir -Force | Out-Null
            ConvertTo-Json @(@{ PackageId = 'Late.App'; InstallerType = 'winget'; Status = 'not-reached' }) |
                Set-Content (Join-Path $resultDir 'latest.json')
            Test-InThisJob -PackageId 'Late.App' | Should -BeFalse
        }

        It 'has a job for every pinned command' {
            # A package that no job installs would switch its pinned check off.
            $ids = foreach ($file in 'CliAvailabilityPinned', 'CliCompletionOutput') {
                $source = Get-Content (Join-Path $PSScriptRoot "$file.Tests.ps1") -Raw
                [regex]::Matches($source, "PackageId\s*=?\s*'([^']+)'") | ForEach-Object { $_.Groups[1].Value }
            }
            $ids = @($ids | Sort-Object -Unique)
            $ids.Count | Should -BeGreaterThan 12
            # No job installs Visual Studio. The devenv tests below cover our shortcut to it.
            $expected = $ids | Where-Object { $_ -ne 'MarkMichaelis/VisualStudio2026Enterprise' }
            foreach ($id in $expected) {
                $owners = @($plan | Where-Object { $_.PackageId -eq $id -and -not $_.SkipReason -and $_.Owner -eq $_.Bundle })
                $owners.Count | Should -Be 1 -Because "'$id' must be installed by one job"
            }
            $plan.PackageId | Should -Contain 'MarkMichaelis/VisualStudio2026Enterprise'
        }
    }

    Context 'What the container can install (#730)' {
        It 'installs Warp' {
            ($plan | Where-Object PackageId -eq 'Warp.Warp').SkipReason | Should -BeNullOrEmpty
            $plan.PackageId | Should -Contain 'Warp.Warp'
        }

        It 'skips Tailscale, whose service does not start there' {
            ($plan | Where-Object PackageId -eq 'Tailscale.Tailscale').SkipReason | Should -Match 'service'
        }

        It 'finds an installed program and an app package, and reports a missing one' {
            $source = (Get-Content (Join-Path $scripts 'Test-Installs.ps1') -Raw) -replace "`r"
            $source -match '(?ms)^    foreach \(\$r in \$spotCheck\) \{\n.+?^    \}' | Should -BeTrue
            $loop = [scriptblock]::Create($Matches[0])
            $found = @{}
            function Test-Verification { param($Name, $Description, $Test) $found[$Name] = [bool](& $Test) }
            # winget shows an app package for all users only when asked for the
            # machine. That look misses an id whose case differs from winget's.
            function cmd { if ("$args" -match 'Org\.Program') { 'Program Org.Program 1.0' } else { 'No installed package found matching input criteria.' } }
            function Test-WingetInstalled { param($PackageId, $Scope) "$PackageId $Scope" -eq 'Org.Msix machine' }
            $packages = foreach ($id in 'Msix', 'Program', 'Gone') { @{ Name = $id; InstallerType = 'winget'; PackageId = "Org.$id" } }
            $spotCheck = $packages
            & $loop
            $found['winget-installed:Msix'] | Should -BeTrue
            $found['winget-installed:Program'] | Should -BeTrue
            $found['winget-installed:Gone'] | Should -BeFalse
        }
    }

    Context 'Search for commands' {
        BeforeAll {
            $script:savedTemp2 = $env:TEMP
            $script:savedSummary = $env:GITHUB_STEP_SUMMARY
            $env:GITHUB_STEP_SUMMARY = $null
            $env:TEMP = Join-Path $TestDrive 'discovery'
            $dir = Join-Path $env:TEMP 'ScoopBucket\test-results'
            New-Item -ItemType Directory $dir -Force | Out-Null
            # One package with a command that does not exist here, one with no
            # command, and a custom one without an id.
            @(
                @{ PackageId = 'Google.PlatformTools'; InstallerType = 'winget'; Status = 'pass' }
                @{ PackageId = 'Tailscale.Tailscale'; InstallerType = 'winget'; Status = 'pass' }
                @{ PackageId = 'Parsec'; InstallerType = 'custom'; Status = 'untested' }
            ) | ConvertTo-Json | Set-Content (Join-Path $dir 'latest.json')
            $script:found = @(& (Join-Path $scripts 'Get-PackageCommands.ps1') -Quiet 3>&1)
        }
        AfterAll {
            $env:TEMP = $script:savedTemp2
            $env:GITHUB_STEP_SUMMARY = $script:savedSummary
        }

        It 'looks only at the packages of this job' {
            ($found.PackageId | Sort-Object -Unique) | Should -Be 'Google.PlatformTools', 'Parsec', 'Tailscale.Tailscale'
        }

        It 'looks for the declared commands, not for one guessed from the id' {
            ($found | Where-Object PackageId -eq 'Google.PlatformTools').ExpectedCli | Sort-Object | Should -Be 'adb', 'fastboot'
            ($found | Where-Object PackageId -eq 'Tailscale.Tailscale').ExpectedCli | Should -BeNullOrEmpty
        }
    }

    Context 'Search on disk' {
        It 'reads the disk once for many missing commands, and finds the ones there' {
            . (Join-Path $scripts 'Find-PackageBinary.ps1')
            $root = Join-Path $TestDrive 'apps'
            New-Item -ItemType Directory (Join-Path $root 'one\bin') -Force | Out-Null
            Set-Content (Join-Path $root 'one\bin\tool578.cmd') '@echo hi'
            $index = New-BinaryIndex -SearchRoots $root
            (Find-PackageBinary -Name 'TOOL578' -Index $index) | Should -Be (Join-Path $root 'one\bin\tool578.cmd')
            Remove-Item $root -Recurse -Force
            # Still answers without the disk: the index is all it needs.
            (Find-PackageBinary -Name 'tool578' -Index $index) | Should -Not -BeNullOrEmpty
            (Find-PackageBinary -Name 'absent578' -Index $index) | Should -BeNullOrEmpty
        }
    }

    Context 'The devenv shim (#730)' {
        BeforeAll {
            $hooks = (Get-Content (Join-Path $scripts 'Invoke-PostInstallHooks.ps1') -Raw) -replace "`r"
            if ($hooks -notmatch "(?ms)^Invoke-Hook -Name 'devenv shim via vswhere' -Block \{\n(.+?)^\}") { throw 'The devenv hook was not found' }
            # A command file takes the place of vswhere.exe.
            $script:hook = [scriptblock]::Create($Matches[1].Replace('vswhere.exe', 'vswhere.cmd'))
            function scoop { $script:scoopRan = $args -join ' ' }
            $script:savedChoco = $env:ChocolateyInstall
            $env:ChocolateyInstall = "$TestDrive"
            $null = New-Item -ItemType Directory "$TestDrive\bin" -Force
        }
        BeforeEach { $script:scoopRan = $null }
        AfterAll { $env:ChocolateyInstall = $savedChoco }

        It 'points the shim at the Visual Studio that vswhere finds' {
            $null = New-Item "$TestDrive\devenv.exe" -Force
            Set-Content "$TestDrive\bin\vswhere.cmd" "@echo $TestDrive\devenv.exe"
            . $hook 6>$null
            $scoopRan | Should -Be "shim add devenv $TestDrive\devenv.exe"
        }

        It 'makes no shim when the program is not there' {
            Set-Content "$TestDrive\bin\vswhere.cmd" "@echo $TestDrive\absent.exe"
            . $hook 3>$null 6>$null
            $scoopRan | Should -BeNullOrEmpty
        }
    }

    Context 'Workflow' {
        It 'files issues only for runs on main' {
            $workflow -match '(?s)\n  report-failures:.+' | Should -BeTrue
            $Matches[0] | Should -Match "github\.ref == 'refs/heads/main'"
            # No other job may create one.
            ($workflow -replace '(?s)\n  report-failures:.+') | Should -Not -Match 'gh issue'
        }

        It 'lets a newer push cancel the installs but not the version fix' {
            $workflow -match '(?s)\n  validate-installs:.+?\n    steps:' | Should -BeTrue
            $Matches[0] | Should -Match 'cancel-in-progress: true'
            $Matches[0] | Should -Match 'fail-fast: false'
            $workflow -match '(?s)\n  verify-versions:.+?\n    steps:' | Should -BeTrue
            $Matches[0] | Should -Match 'cancel-in-progress: false'
        }

        It 'uploads the results of every job, also after a failure' {
            $uploads = [regex]::Matches($workflow, '(?s)if: always\(\)(?:(?!- name:).)*?upload-artifact@[0-9a-f]{40} # v4.*?name: ([^\r\n]+)')
            $uploads.Count | Should -Be 2
            foreach ($u in $uploads) { $u.Groups[1].Value | Should -Match 'matrix\.name' }
        }

        It 'installs in the throwaway container and nowhere else (#730)' {
            foreach ($name in 'plan', 'validate-installs') {
                $workflow -match "(?s)\n  ${name}:.+?\n    steps:" | Should -BeTrue
                $Matches[0] | Should -Match 'runs-on: \[self-hosted, servercore-ltsc2025\]'
            }
        }

        It 'gives the container no way to write to the repository, and no fork code (#730)' {
            $workflow | Should -Not -Match '(?m)^  pull_request(_target)?:'
            $workflow -match '(?s)\n  plan:.+?(?=\n  # One job files)' | Should -BeTrue
            $container = $Matches[0]
            $container | Should -Not -Match 'permissions:|: write|secrets\.|github\.token'
            $workflow | Should -Match '(?m)^permissions:\r?\n  contents: read\r?\n\r?\n'
            $checkouts = [regex]::Matches($container, 'uses: actions/checkout@').Count
            $checkouts | Should -Be 2
            [regex]::Matches($container, 'persist-credentials: false').Count | Should -Be $checkouts
            # A tag can be moved to other code; a commit cannot.
            foreach ($use in [regex]::Matches($container, 'uses: (\S+)')) { $use.Groups[1].Value | Should -Match '@[0-9a-f]{40}$' }
        }

        It 'changes no branch but main, and stops the installs of older commits (#730)' {
            $workflow -match '(?s)\n  verify-versions:.+?(?=\n  plan:)' | Should -BeTrue
            $Matches[0] | Should -Match "(?m)^    if: github\.ref == 'refs/heads/main'"
            $Matches[0] | Should -Match 'gh run cancel'
        }

        It 'installs also when GitHub refuses to start its own machines (#730)' {
            $workflow -match '(?s)\n  plan:.+?\n    steps:' | Should -BeTrue
            $Matches[0] | Should -Match 'if: \$\{\{ !cancelled\(\) \}\}'
            $workflow -match '(?s)\n  validate-installs:.+?\n    steps:' | Should -BeTrue
            $Matches[0] | Should -Match "if: \$\{\{ !cancelled\(\) && needs\.plan\.result == 'success' \}\}"
        }

        It 'lets winget unpack zip files without the Windows shell (#730)' {
            Get-Content (Join-Path $repoRoot 'scripts\runner\Install-Winget.ps1') -Raw |
                Should -Match '"archiveExtractionMethod": "tar"'
        }

        It 'keeps an installer from closing the runner (#730)' {
            $workflow | Should -Match '(?s)DisableAutomaticApplicationShutdown 1.+?name: Run install validation'
        }

        It 'gives the fallback every command that the Light suite mocks (#730)' {
            $fallback = Get-Content (Join-Path $repoRoot '.github\workflows\fallback-ci.yml') -Raw
            $fallback | Should -Match 'community\.chocolatey\.org/install\.ps1'
            $fallback | Should -Match 'Get-Command gh, npm\.cmd, dotnet, choco\.exe, winget'
        }

        It 'does not retry a job that filled the disk' {
            $retry = Get-Content (Join-Path $repoRoot '.github\workflows\retry-validate-installs.yml') -Raw
            $retry | Should -Match 'not enough space on the disk'
            $retry | Should -Match 'checks: read'
        }
    }
}
