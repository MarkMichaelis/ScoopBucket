#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# ----------------------------------------------------------------------------
# A completion block must load on every machine that shares the profile (#656).
#
# $PROFILE.CurrentUserAllHosts usually lives in a OneDrive-synced Documents
# folder, and OneDrive sits at a different absolute path on each machine
# (D:\OneDrive on one, C:\Users\<user>\OneDrive - <org> on another). When a
# CLI's completion file could not be written to %ProgramData% it fell back
# beside the profile (#397, #402), and the block named that fallback by its
# absolute path. The block then worked only on the machine that wrote it;
# every other machine warned at each start, and repairing it there broke it on
# the first machine.
#
# These tests play both machines in one process: "machine A" writes the
# profile, OneDrive carries the folder to "machine B" (a move, so A's path no
# longer exists), and B loads it in a child pwsh whose $PROFILE and
# $env:ProgramData point into the sandbox.
# ----------------------------------------------------------------------------

BeforeAll {
    $script:psd1 = Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    Import-Module $script:psd1 -Force
    $script:mod = Get-Module MarkMichaelis.ScoopBucket
    $script:pwsh = (Get-Process -Id $PID).Path
    $script:realProfile = $PROFILE
    $script:realProgramData = $env:ProgramData

    # Point this session's $PROFILE at a sandbox profile, the way a machine
    # whose Documents folder lives at $ProfilePath's folder would see it.
    function script:Set-SessionProfile {
        param([Parameter(Mandatory)][string]$ProfilePath)
        $dir = Split-Path -Parent $ProfilePath
        $machine = Split-Path -Parent $dir
        $value = [psobject]::new((Join-Path $dir 'Microsoft.PowerShell_profile.ps1'))
        $value | Add-Member -NotePropertyName CurrentUserAllHosts -NotePropertyValue $ProfilePath
        $value | Add-Member -NotePropertyName CurrentUserCurrentHost -NotePropertyValue (Join-Path $dir 'Microsoft.PowerShell_profile.ps1')
        $value | Add-Member -NotePropertyName AllUsersAllHosts -NotePropertyValue (Join-Path $machine 'pshome\profile.ps1')
        $value | Add-Member -NotePropertyName AllUsersCurrentHost -NotePropertyValue (Join-Path $machine 'pshome\Microsoft.PowerShell_profile.ps1')
        $global:PROFILE = $value
    }

    # Every test runs as some sandbox machine; put the real session back.
    function script:Restore-Session {
        $global:PROFILE = $script:realProfile
        $env:ProgramData = $script:realProgramData
    }

    # A fresh profile folder for one machine, with an empty profile file.
    function script:New-MachineProfile {
        param([Parameter(Mandatory)][string]$Machine)
        $dir = Join-Path $TestDrive "$Machine\Documents\PowerShell"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $path = Join-Path $dir 'profile.ps1'
        Set-Content -Path $path -Value '' -NoNewline
        $path
    }

    # An empty stand-in for a machine's %ProgramData%.
    function script:New-ProgramData {
        param([Parameter(Mandatory)][string]$Machine)
        $dir = Join-Path $TestDrive "$Machine\ProgramData"
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $dir
    }

    # OneDrive carrying the profile folder to another machine: the folder ends
    # up under a different absolute path and the old one is gone.
    function script:Move-ProfileFolder {
        param([Parameter(Mandatory)][string]$ProfilePath, [Parameter(Mandatory)][string]$Machine)
        $parent = Join-Path $TestDrive "$Machine\OneDrive - Contoso\Documents"
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
        Move-Item -LiteralPath (Split-Path -Parent $ProfilePath) -Destination $parent
        Join-Path $parent 'PowerShell\profile.ps1'
    }

    function script:Get-CompleterPayload {
        param([string]$Cli, [string[]]$Words = @('alpha', 'beta'))
        $list = ($Words | ForEach-Object { "'$_'" }) -join '; '
        "Register-ArgumentCompleter -Native -CommandName $Cli -ScriptBlock { $list }"
    }

    function script:Get-State {
        param([string]$ProfilePath, [string]$Cli)
        & $script:mod { param($c, $n) Get-PackageCompletionBlockState -Content $c -Cli $n } (Get-Content -Raw $ProfilePath) $Cli
    }

    # Load $ProfilePath in a fresh pwsh whose $PROFILE.CurrentUserAllHosts is
    # $ProfilePath and whose %ProgramData% is $ProgramData, then run every
    # PowerShell.OnIdle subscriber's Action (OnIdle never fires in a
    # non-interactive child). Same harness as CompletionMissingSidecar.Tests:
    # running the Action's text keeps its warnings on the warning stream, which
    # is fine because these synthetic sidecars define no helper functions.
    function script:Invoke-ProfileInChild {
        param(
            [Parameter(Mandatory)][string]$ProfilePath,
            [Parameter(Mandatory)][string]$ProgramData,
            [string[]]$Commands = @(),
            [string]$Probe
        )
        $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
        $defs = ($Commands | ForEach-Object { "function global:$_ { }" }) -join "`n"
        $probeLine = if ($Probe) {
            "`$cc = TabExpansion2 -inputScript $(& $q $Probe) -cursorColumn $($Probe.Length); foreach (`$m in `$cc.CompletionMatches) { 'MATCH:' + `$m.CompletionText }"
        } else { '' }
        $script = @"
`$ErrorActionPreference = 'Continue'
`$env:ProgramData = $(& $q $ProgramData)
`$global:PROFILE = [psobject]::new($(& $q $ProfilePath))
`$global:PROFILE | Add-Member -NotePropertyName CurrentUserAllHosts -NotePropertyValue $(& $q $ProfilePath)
$defs
& { . $(& $q $ProfilePath) } 3>&1 | ForEach-Object { if (`$_ -is [System.Management.Automation.WarningRecord]) { 'WARN:' + `$_.Message } }
foreach (`$sub in @(Get-EventSubscriber -SourceIdentifier PowerShell.OnIdle -ErrorAction SilentlyContinue)) {
    & ([scriptblock]::Create(`$sub.Action.Command)) 3>&1 | ForEach-Object {
        if (`$_ -is [System.Management.Automation.WarningRecord]) { 'WARN:' + `$_.Message }
    }
}
$probeLine
"@
        $file = Join-Path $TestDrive ("child-" + [guid]::NewGuid().ToString('N') + '.ps1')
        Set-Content -Path $file -Value $script -Encoding UTF8
        $out = @(& $script:pwsh -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $file 2>&1 | ForEach-Object { "$_" })
        [pscustomobject]@{
            Warnings = @($out | Where-Object { $_ -like 'WARN:*' } | ForEach-Object { $_.Substring(5) })
            Matches  = @($out | Where-Object { $_ -like 'MATCH:*' } | ForEach-Object { $_.Substring(6) })
            Raw      = $out
        }
    }

    # Machine A registers $Cli with its completion file beside its profile
    # (where #397/#402 put it when ProgramData is not writable), then OneDrive
    # moves the folder to machine B. Returns B's profile path.
    function script:New-RoamedRegistration {
        param([Parameter(Mandatory)][string]$Cli)
        $aProfile = script:New-MachineProfile -Machine "$Cli-A"
        $env:ProgramData = script:New-ProgramData -Machine "$Cli-A"
        script:Set-SessionProfile -ProfilePath $aProfile
        $besideProfile = Join-Path (Split-Path -Parent $aProfile) 'completions'
        & $script:mod {
            param($c, $s, $text)
            Register-PackageCompletion -Cli $c -Mode native -SidecarDirectory $s -PreCapturedNative $text -Confirm:$false
        } $Cli $besideProfile (script:Get-CompleterPayload -Cli $Cli) | Out-Null
        Test-Path -LiteralPath (Join-Path $besideProfile "$Cli.ps1") | Should -BeTrue -Because 'the setup must leave the completion file beside the profile'

        $bProfile = script:Move-ProfileFolder -ProfilePath $aProfile -Machine "$Cli-B"
        Test-Path -LiteralPath $aProfile | Should -BeFalse -Because "machine A's folder must not exist on machine B"
        [pscustomobject]@{
            AProfile    = $aProfile
            BProfile    = $bProfile
            BSidecar    = Join-Path (Split-Path -Parent $bProfile) "completions\$Cli.ps1"
            ProgramData = script:New-ProgramData -Machine "$Cli-B"
        }
    }
}

AfterAll {
    $global:PROFILE = $script:realProfile
    $env:ProgramData = $script:realProgramData
}

Describe 'A block whose completion file sits beside the profile roams with it' -Tag 'Light','Completion' {

    AfterEach { script:Restore-Session }

    It 'loads without a warning, and completes, on a machine whose profile folder is elsewhere' {
        $roam = script:New-RoamedRegistration -Cli 'demoroam'

        $r = script:Invoke-ProfileInChild -ProfilePath $roam.BProfile -ProgramData $roam.ProgramData -Commands 'demoroam' -Probe 'demoroam '
        $r.Warnings | Should -BeNullOrEmpty -Because "the completion file is beside machine B's profile, where OneDrive put it. Output: $($r.Raw -join ' | ')"
        $r.Matches | Should -Contain 'alpha'
    }

    It 'reads as Intact on the other machine, so Update-PackageCompletion leaves it alone' {
        $roam = script:New-RoamedRegistration -Cli 'demostate'
        script:Set-SessionProfile -ProfilePath $roam.BProfile
        $env:ProgramData = $roam.ProgramData

        script:Get-State -ProfilePath $roam.BProfile -Cli 'demostate' | Should -Be 'Intact'
        Remove-Item -LiteralPath $roam.BSidecar -Force
        script:Get-State -ProfilePath $roam.BProfile -Cli 'demostate' | Should -Be 'SidecarMissing'
    }

    It 'names the machine''s own paths when the file is in neither place' {
        $roam = script:New-RoamedRegistration -Cli 'demogone'
        Remove-Item -LiteralPath $roam.BSidecar -Force

        $r = script:Invoke-ProfileInChild -ProfilePath $roam.BProfile -ProgramData $roam.ProgramData -Commands 'demogone'
        $r.Warnings.Count | Should -Be 1 -Because "a missing file must still be reported. Output: $($r.Raw -join ' | ')"
        $r.Warnings[0] | Should -Match 'demogone'
        $r.Warnings[0] | Should -Match ([regex]::Escape($roam.BSidecar))
        $r.Warnings[0] | Should -Match ([regex]::Escape((Join-Path $roam.ProgramData 'ScoopBucket\completions\demogone.ps1')))
        $r.Warnings[0] | Should -Match 'Update-PackageCompletion'
        $r.Warnings[0] | Should -Not -Match ([regex]::Escape((Split-Path -Parent $roam.AProfile))) -Because "machine A's path means nothing on machine B"
    }

    It 'lands beside the profile through the real fallback when the shared folder cannot be created, and still roams' {
        $aProfile = script:New-MachineProfile -Machine 'fallback-A'
        script:Set-SessionProfile -ProfilePath $aProfile
        # A file where the ProgramData folder should be: the shared completions
        # folder cannot be written, as it cannot unelevated (#397, #402), so
        # registration takes its own fallback beside the profile.
        $blocked = Join-Path $TestDrive 'fallback-A\ProgramData-is-a-file'
        Set-Content -Path $blocked -Value '' -NoNewline
        $env:ProgramData = $blocked
        $warned = & $script:mod {
            param($text)
            Register-PackageCompletion -Cli 'demofallback' -Mode native -PreCapturedNative $text -Confirm:$false `
                -WarningVariable w -WarningAction SilentlyContinue | Out-Null
            $w
        } (script:Get-CompleterPayload -Cli 'demofallback')
        ($warned -join "`n") | Should -Match 'Falling back'
        Test-Path -LiteralPath (Join-Path (Split-Path -Parent $aProfile) 'completions\demofallback.ps1') | Should -BeTrue

        $bProfile = script:Move-ProfileFolder -ProfilePath $aProfile -Machine 'fallback-B'
        $r = script:Invoke-ProfileInChild -ProfilePath $bProfile -ProgramData (script:New-ProgramData -Machine 'fallback-B') -Commands 'demofallback' -Probe 'demofallback '
        $r.Warnings | Should -BeNullOrEmpty -Because "Output: $($r.Raw -join ' | ')"
        $r.Matches | Should -Contain 'alpha'
    }

    It 'the legacy Register-CliCompletion writes a block that roams too' {
        $aProfile = script:New-MachineProfile -Machine 'legacy-A'
        $env:ProgramData = script:New-ProgramData -Machine 'legacy-A'
        script:Set-SessionProfile -ProfilePath $aProfile
        & $script:mod {
            param($p, $s, $text)
            Register-CliCompletion -Cli 'demolegacyroam' -ProfilePath $p -SidecarDirectory $s -Force -Confirm:$false `
                -NativeCommand ([scriptblock]::Create("'" + $text.Replace("'", "''") + "'"))
        } $aProfile (Join-Path (Split-Path -Parent $aProfile) 'completions') (script:Get-CompleterPayload -Cli 'demolegacyroam') | Out-Null

        $bProfile = script:Move-ProfileFolder -ProfilePath $aProfile -Machine 'legacy-B'
        $r = script:Invoke-ProfileInChild -ProfilePath $bProfile -ProgramData (script:New-ProgramData -Machine 'legacy-B') -Commands 'demolegacyroam' -Probe 'demolegacyroam '
        $r.Warnings | Should -BeNullOrEmpty -Because "Output: $($r.Raw -join ' | ')"
        $r.Matches | Should -Contain 'alpha'
    }
}

Describe 'The block is the same whichever machine wrote it' -Tag 'Light','Completion' {

    AfterEach { script:Restore-Session }

    BeforeEach {
        $script:profilePath = script:New-MachineProfile -Machine ([guid]::NewGuid().ToString('N'))
        $script:machine = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $script:profilePath))
        $env:ProgramData = Join-Path $script:machine 'ProgramData'
        New-Item -ItemType Directory -Path $env:ProgramData -Force | Out-Null
        script:Set-SessionProfile -ProfilePath $script:profilePath
        $script:besideProfile = Join-Path (Split-Path -Parent $script:profilePath) 'completions'
        $script:shared = Join-Path $env:ProgramData 'ScoopBucket\completions'

        function script:Register-Into {
            param([string]$Cli, [string]$Directory, [string[]]$Words = @('alpha', 'beta'))
            & $script:mod {
                param($c, $s, $text)
                Register-PackageCompletion -Cli $c -Mode native -SidecarDirectory $s -PreCapturedNative $text -Confirm:$false
            } $Cli $Directory (script:Get-CompleterPayload -Cli $Cli -Words $Words) | Out-Null
        }
    }

    It 'writes byte-identical profile text for a file in ProgramData and a file beside the profile' {
        # A machine that can write ProgramData must not rewrite the roaming
        # block into a form the machine that fell back cannot load.
        script:Register-Into -Cli 'demosame' -Directory $script:besideProfile
        $besideText = Get-Content -Raw $script:profilePath
        script:Register-Into -Cli 'demosame' -Directory $script:shared
        Get-Content -Raw $script:profilePath | Should -BeExactly $besideText
    }

    It 'loads from ProgramData when nothing sits beside the profile' {
        script:Register-Into -Cli 'demoshared' -Directory $script:shared
        Test-Path -LiteralPath (Join-Path $script:besideProfile 'demoshared.ps1') | Should -BeFalse

        $r = script:Invoke-ProfileInChild -ProfilePath $script:profilePath -ProgramData $env:ProgramData -Commands 'demoshared' -Probe 'demoshared '
        $r.Warnings | Should -BeNullOrEmpty -Because "Output: $($r.Raw -join ' | ')"
        $r.Matches | Should -Contain 'alpha'
    }

    It 'prefers the copy beside the profile, and a later ProgramData write refreshes it' {
        # Beside the profile wins: when a ProgramData file cannot be replaced
        # (#402) the fresh payload is the one beside the profile.
        script:Register-Into -Cli 'demoprefer' -Directory $script:besideProfile -Words 'roaming'
        New-Item -ItemType Directory -Path $script:shared -Force | Out-Null
        Set-Content -Path (Join-Path $script:shared 'demoprefer.ps1') -Encoding UTF8 -Value (script:Get-CompleterPayload -Cli 'demoprefer' -Words 'stale')
        $r =script:Invoke-ProfileInChild -ProfilePath $script:profilePath -ProgramData $env:ProgramData -Commands 'demoprefer' -Probe 'demoprefer '
        $r.Matches | Should -Be @('roaming') -Because "Output: $($r.Raw -join ' | ')"

        # A machine that CAN write ProgramData registers a newer payload. The
        # copy beside the profile must not keep shadowing it.
        script:Register-Into -Cli 'demoprefer' -Directory $script:shared -Words 'fresh'
        Get-Content -Raw (Join-Path $script:besideProfile 'demoprefer.ps1') | Should -Match 'fresh'
        $r = script:Invoke-ProfileInChild -ProfilePath $script:profilePath -ProgramData $env:ProgramData -Commands 'demoprefer' -Probe 'demoprefer '
        $r.Matches | Should -Be @('fresh') -Because "Output: $($r.Raw -join ' | ')"
    }

    It 'uninstalling removes the copy beside the profile too, so it cannot shadow a later registration' {
        script:Register-Into -Cli 'demouninstall' -Directory $script:besideProfile
        script:Register-Into -Cli 'demouninstall' -Directory $script:shared
        Test-Path -LiteralPath (Join-Path $script:besideProfile 'demouninstall.ps1') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $script:shared 'demouninstall.ps1') | Should -BeTrue

        $r = & $script:mod {
            param($p) Remove-PackageCompletionBlock -Cli 'demouninstall' -ProfilePath $p -Confirm:$false
        } $script:profilePath
        $r.Action | Should -Be 'Removed'
        Test-Path -LiteralPath (Join-Path $script:shared 'demouninstall.ps1') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $script:besideProfile 'demouninstall.ps1') | Should -BeFalse
    }

    It 'uninstalling still removes the copy beside the profile when the ProgramData copy cannot be deleted' {
        script:Register-Into -Cli 'demolocked' -Directory $script:besideProfile
        script:Register-Into -Cli 'demolocked' -Directory $script:shared
        # An exclusive handle stands in for a file an unelevated user may not
        # delete (see CompletionSidecarFallback.Tests for why not a Deny ACE).
        $lock = [System.IO.File]::Open((Join-Path $script:shared 'demolocked.ps1'),
            [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
        try {
            $warned = & $script:mod {
                param($p)
                Remove-PackageCompletionBlock -Cli 'demolocked' -ProfilePath $p -Confirm:$false `
                    -WarningVariable w -WarningAction SilentlyContinue | Out-Null
                $w
            } $script:profilePath
        } finally {
            $lock.Dispose()
        }
        Test-Path -LiteralPath (Join-Path $script:besideProfile 'demolocked.ps1') | Should -BeFalse
        ($warned -join "`n") | Should -Match 'failed to remove sidecar'
    }

    It 'keeps a literal path for a sidecar outside both standard places' {
        $elsewhere = Join-Path $script:machine 'elsewhere'
        script:Register-Into -Cli 'demoliteral' -Directory $elsewhere
        Get-Content -Raw $script:profilePath | Should -Match ([regex]::Escape((Join-Path $elsewhere 'demoliteral.ps1')))
    }
}

Describe 'Update-PackageCompletion heals and repairs roaming blocks' -Tag 'Light','Completion' {

    AfterEach { script:Restore-Session }

    BeforeAll {
        # pwsh is always on PATH while these tests run, so the Get-Command gate
        # in Update-PackageCompletion lets it through. An empty bucket has no
        # CompletionCoverage.psd1, so only the mocked declarative walk runs.
        $script:cli = 'pwsh'
        $script:emptyBucket = Join-Path $TestDrive 'empty-bucket'
        New-Item -ItemType Directory -Path $script:emptyBucket -Force | Out-Null
    }

    BeforeEach {
        $cli = $script:cli
        $fakeBundle = [pscustomobject]@{
            Bundle   = 'Test'
            Packages = @(
                [pscustomobject]@{
                    Name = 'TestPkg'; CliCommands = @($cli); Completion = 'native'
                    HasNativeCommandScript = $true
                    NativeCommandOutputs = @{ $cli = "Register-ArgumentCompleter -Native -CommandName $cli -ScriptBlock { } # roam" }
                    NativeCommandScript = $null
                }
            )
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-BundlePackages { @($fakeBundle) }

        $script:profilePath = script:New-MachineProfile -Machine ([guid]::NewGuid().ToString('N'))
        $machine = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $script:profilePath))
        $env:ProgramData = Join-Path $machine 'ProgramData'
        New-Item -ItemType Directory -Path $env:ProgramData -Force | Out-Null
        script:Set-SessionProfile -ProfilePath $script:profilePath
        $script:besideProfile = Join-Path (Split-Path -Parent $script:profilePath) 'completions'

        function script:Invoke-Update {
            $rows = Update-PackageCompletion -BucketPath $script:emptyBucket -ProfilePath $script:profilePath -IncludeUnchanged -Confirm:$false
            $rows | Where-Object Cli -EQ $script:cli
        }
    }

    It 'rewrites, without -Force, a block that names this machine''s profile folder by its full path' {
        # What the previous version wrote on the machine that fell back: a
        # literal path into its own profile folder. The file exists here, so
        # the block works on this machine and nowhere else.
        $sidecar = Join-Path $script:besideProfile "$($script:cli).ps1"
        New-Item -ItemType Directory -Path $script:besideProfile -Force | Out-Null
        Set-Content -Path $sidecar -Value "Register-ArgumentCompleter -Native -CommandName $($script:cli) -ScriptBlock { } # old" -Encoding UTF8
        $q = $sidecar -replace "'", "''"
        $oldInner = @(
            "if (Get-Command $($script:cli) -ErrorAction SilentlyContinue) {"
            "    if (Test-Path -LiteralPath '$q') {"
            "        try { . '$q' }"
            "        catch { Write-Warning ('ScoopBucket: tab completion failed: ' + `$_.Exception.Message) }"
            "    } else {"
            "        Write-Warning 'ScoopBucket: tab completion file is missing.'"
            "    }"
            "}"
        ) -join "`r`n"
        $content = & $script:mod {
            param($c, $inner)
            Set-PackageCompletionProfileBlock -Content '' -Cli $c -Block (Format-DeferredCompletionBlock -InnerCode $inner)
        } $script:cli $oldInner
        Set-Content -Path $script:profilePath -Value $content -NoNewline -Encoding UTF8

        script:Get-State -ProfilePath $script:profilePath -Cli $script:cli | Should -Be 'NotPortable'

        $row = @(script:Invoke-Update)
        $row.Count | Should -Be 1
        $row[0].Action | Should -Be 'Registered' -Because 'a block that loads only on the machine that wrote it must be healed without -Force'
        $row[0].Reason | Should -Match 'full path'
        $text = Get-Content -Raw $script:profilePath
        $text | Should -Not -Match ([regex]::Escape($script:besideProfile))
        $text | Should -Match ([regex]::Escape('$PROFILE.CurrentUserAllHosts'))
        script:Get-State -ProfilePath $script:profilePath -Cli $script:cli | Should -Be 'Intact'

        @(script:Invoke-Update)[0].Action | Should -Be 'Preserved'
    }

    It 'repairs a roaming block whose file is in neither place, then preserves it' {
        @(script:Invoke-Update)[0].Action | Should -Be 'Registered'
        $shared = Join-Path $env:ProgramData "ScoopBucket\completions\$($script:cli).ps1"
        Test-Path -LiteralPath $shared | Should -BeTrue
        Get-Content -Raw $script:profilePath | Should -Match ([regex]::Escape('$PROFILE.CurrentUserAllHosts'))
        Remove-Item -LiteralPath $shared -Force
        script:Get-State -ProfilePath $script:profilePath -Cli $script:cli | Should -Be 'SidecarMissing'

        $row = @(script:Invoke-Update)
        $row[0].Action | Should -Be 'Registered'
        $row[0].Reason | Should -Match 'missing'
        Test-Path -LiteralPath $shared | Should -BeTrue

        @(script:Invoke-Update)[0].Action | Should -Be 'Preserved'
    }
}
