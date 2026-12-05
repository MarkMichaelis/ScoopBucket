<#
.SYNOPSIS
    Light-suite Pester coverage for the PowerToys settings snapshot feature
    (Export-PowerToysSettings / Import-PowerToysSettings and their private
    scrub/exclude/write-set/guard helpers).

.DESCRIPTION
    Pins the security-critical behavior:

      * Secret + machine-identity values (MouseWithoutBorders SecurityKey,
        MachineID, etc.) are neutralized, while every shortcut / hotkey and the
        enabled-module list are preserved verbatim.
      * The residual-secret guard fails the export if a secret survives.
      * Volatile files (Logs, telemetry, update-state) are excluded.
      * The write-set projection refuses path-traversal entries.
      * Export captures a real tree and Import re-applies it, stopping PowerToys
        first.
#>

BeforeAll {
    $script:moduleManifest = Resolve-Path (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1')
    Import-Module $script:moduleManifest -Force
    $script:mod = Get-Module MarkMichaelis.ScoopBucket
}

Describe 'Get-PowerToysScrubbedObject' -Tag 'Light', 'Module' {
    It 'neutralizes the MouseWithoutBorders SecurityKey but keeps its hotkeys and switches' {
        $obj = '{"properties":{"SecurityKey":{"value":"qF7$gU9"},"HotKeySwitchMachine":{"value":112},"ShareClipboard":{"value":true}}}' | ConvertFrom-Json
        $scrubbed = & $script:mod { param($o) Get-PowerToysScrubbedObject -InputObject $o } $obj

        $scrubbed.properties.SecurityKey.value          | Should -Be ''
        $scrubbed.properties.HotKeySwitchMachine.value  | Should -Be 112
        $scrubbed.properties.ShareClipboard.value       | Should -BeTrue
    }

    It 'does not touch shortcut/hotkey property names that merely contain "key"' {
        $obj = '{"advanced-paste-ui-hotkey":{"win":true,"code":86},"paste-as-plain-hotkey":{"code":86}}' | ConvertFrom-Json
        $scrubbed = & $script:mod { param($o) Get-PowerToysScrubbedObject -InputObject $o } $obj

        $scrubbed.'advanced-paste-ui-hotkey'.code | Should -Be 86
        $scrubbed.'paste-as-plain-hotkey'.code    | Should -Be 86
    }

    It 'neutralizes machine-identity fields inside the value wrapper, keeping the shape' {
        $obj = '{"MachineID":{"value":1097481455},"MachineMatrixString":[],"Name2IP":{"value":"host"}}' | ConvertFrom-Json
        $scrubbed = & $script:mod { param($o) Get-PowerToysScrubbedObject -InputObject $o } $obj

        $scrubbed.MachineID.value     | Should -Be 0
        $scrubbed.Name2IP.value       | Should -Be ''
        @($scrubbed.MachineMatrixString).Count | Should -Be 0
    }
}

Describe 'Get-PowerToysSnapshotViolation' -Tag 'Light', 'Module' {
    It 'reports a residual non-empty secret value (wrapper shape)' {
        $obj = '{"properties":{"SecurityKey":{"value":"leak"},"HotKeySwitchMachine":{"value":112}}}' | ConvertFrom-Json
        $violations = & $script:mod { param($o) Get-PowerToysSnapshotViolation -InputObject $o } $obj
        $violations.Count | Should -BeGreaterThan 0
        $violations -join ' ' | Should -Match 'SecurityKey'
    }

    It 'returns nothing for a scrubbed object' {
        $obj = '{"properties":{"SecurityKey":{"value":""},"HotKeySwitchMachine":{"value":112}}}' | ConvertFrom-Json
        $violations = & $script:mod { param($o) Get-PowerToysSnapshotViolation -InputObject $o } $obj
        @($violations).Count | Should -Be 0
    }
}

Describe 'Test-PowerToysPathExcluded' -Tag 'Light', 'Module' {
    It 'excludes volatile log/telemetry/update-state paths but keeps real settings' {
        $cases = @{
            'Logs\backend.log'              = $true
            'RunnerLogs\x.txt'              = $true
            'etw\trace.etl'                 = $true
            'UpdateState.json'              = $true
            'last_version_run.json'         = $true
            'settings-telemetry.json'       = $true
            'settings.json'                 = $false
            'FancyZones\settings.json'      = $false
            'Keyboard Manager\default.json' = $false
        }
        foreach ($path in $cases.Keys) {
            $actual = & $script:mod { param($p) Test-PowerToysPathExcluded -RelativePath $p } $path
            $actual | Should -Be $cases[$path] -Because "path '$path'"
        }
    }
}

Describe 'ConvertTo-PowerToysWriteSet' -Tag 'Light', 'Module' {
    It 'projects each snapshot file to a target path and JSON' {
        $snap = '{"files":{"settings.json":{"enabled":{"FancyZones":true}},"FancyZones/settings.json":{"zones":1}}}' | ConvertFrom-Json
        $set = & $script:mod { param($s) ConvertTo-PowerToysWriteSet -Snapshot $s -SettingsRoot 'C:\pt' } $snap

        @($set).Count | Should -Be 2
        ($set | Where-Object RelativePath -eq 'settings.json').FullPath | Should -Be 'C:\pt\settings.json'
        ($set | Where-Object RelativePath -eq 'settings.json').Json     | Should -Match 'FancyZones'
    }

    It 'refuses a path-traversal entry' {
        $snap = '{"files":{"../evil.json":{"x":1}}}' | ConvertFrom-Json
        { & $script:mod { param($s) ConvertTo-PowerToysWriteSet -Snapshot $s -SettingsRoot 'C:\pt' } $snap } |
            Should -Throw '*unsafe path*'
    }
}

Describe 'Export-PowerToysSettings' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:src = Join-Path $TestDrive ('pt-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path (Join-Path $script:src 'MouseWithoutBorders') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:src 'FancyZones') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:src 'Logs') -Force | Out-Null
        Set-Content -Path (Join-Path $script:src 'settings.json') -Value '{"enabled":{"FancyZones":true,"MouseWithoutBorders":true}}'
        Set-Content -Path (Join-Path $script:src 'MouseWithoutBorders\settings.json') -Value '{"properties":{"SecurityKey":{"value":"qF7$gU9"},"HotKeySwitchMachine":{"value":112}}}'
        Set-Content -Path (Join-Path $script:src 'FancyZones\settings.json') -Value '{"zones":3}'
        Set-Content -Path (Join-Path $script:src 'Logs\backend.log') -Value 'noise'
    }

    It 'captures enabled modules and shortcuts but scrubs the SecurityKey' {
        $snap = Export-PowerToysSettings -SettingsRoot $script:src
        $snap.files.'settings.json'.enabled.MouseWithoutBorders               | Should -BeTrue
        $snap.files.'MouseWithoutBorders/settings.json'.properties.HotKeySwitchMachine.value | Should -Be 112
        $snap.files.'MouseWithoutBorders/settings.json'.properties.SecurityKey.value         | Should -Be ''
        $snap.files.'FancyZones/settings.json'.zones                          | Should -Be 3
    }

    It 'excludes volatile log files from the snapshot' {
        $snap = Export-PowerToysSettings -SettingsRoot $script:src
        $names = $snap.files.PSObject.Properties.Name
        $names | Should -Not -Contain 'Logs/backend.log'
    }

    It 'writes indented JSON when -Path is given and the written file carries no SecurityKey value' {
        $out = Join-Path $TestDrive 'snapshot.json'
        Export-PowerToysSettings -SettingsRoot $script:src -Path $out | Out-Null
        Test-Path $out | Should -BeTrue
        $raw = Get-Content $out -Raw
        $raw | Should -Not -Match 'qF7'
    }
}

Describe 'Import-PowerToysSettings' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:snapshotPath = Join-Path $TestDrive 'snap.json'
        $script:live = Join-Path $TestDrive ('live-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $script:live -Force | Out-Null
        @'
{
  "schema": 1,
  "files": {
    "settings.json": { "enabled": { "FancyZones": true } },
    "FancyZones/settings.json": { "zones": 5 }
  }
}
'@ | Set-Content -Path $script:snapshotPath
        Mock -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess { }
    }

    It 'writes each snapshot file into the live settings folder and stops PowerToys first' {
        $result = Import-PowerToysSettings -SnapshotPath $script:snapshotPath -SettingsRoot $script:live
        Test-Path (Join-Path $script:live 'settings.json')            | Should -BeTrue
        Test-Path (Join-Path $script:live 'FancyZones\settings.json') | Should -BeTrue
        (Get-Content (Join-Path $script:live 'FancyZones\settings.json') -Raw) | Should -Match '"zones": 5'
        $result.FileCount | Should -Be 2
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess -Times 1 -Exactly
    }

    It 'restarts PowerToys by default but not with -NoRestart' {
        Import-PowerToysSettings -SnapshotPath $script:snapshotPath -SettingsRoot $script:live | Out-Null
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 1 -Exactly

        Import-PowerToysSettings -SnapshotPath $script:snapshotPath -SettingsRoot $script:live -NoRestart | Out-Null
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 1 -Exactly
    }

    It 'writes nothing under -WhatIf' {
        Import-PowerToysSettings -SnapshotPath $script:snapshotPath -SettingsRoot $script:live -WhatIf | Out-Null
        Test-Path (Join-Path $script:live 'settings.json') | Should -BeFalse
    }

    It 'throws when the snapshot file is missing' {
        { Import-PowerToysSettings -SnapshotPath (Join-Path $TestDrive 'nope.json') -SettingsRoot $script:live } |
            Should -Throw '*snapshot not found*'
    }

    It 'leaves a module folder linked to shared settings alone (#604)' {
        $shared = Join-Path $TestDrive ('shared-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path $shared -Force | Out-Null
        Set-Content -Path (Join-Path $shared 'settings.json') -Value '{"zones":1}'
        New-Item -ItemType Junction -Path (Join-Path $script:live 'FancyZones') -Target $shared | Out-Null

        $result = Import-PowerToysSettings -SnapshotPath $script:snapshotPath -SettingsRoot $script:live

        (Get-Content (Join-Path $shared 'settings.json') -Raw).Trim() | Should -Be '{"zones":1}'
        $result.Files | Should -Not -Contain 'FancyZones/settings.json'
        Test-Path (Join-Path $script:live 'settings.json') | Should -BeTrue
    }
}

Describe 'Connect-PowerToysSharedSettings (#604)' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid())
        $script:live = Join-Path $script:root 'live'
        # <Dropbox>\Profile\PowerToys: the Profile folder exists once Dropbox has synced.
        $script:shared = Join-Path $script:root 'Profile\PowerToys'
        $script:backups = Join-Path $script:root 'backups'
        New-Item -ItemType Directory -Path $script:live -Force | Out-Null
        New-Item -ItemType Directory -Path (Split-Path $script:shared) -Force | Out-Null
        # Nothing PowerToys is left running once it has been stopped.
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @() } -ParameterFilter { $Name -eq 'PowerToys*' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Host { }

        function script:New-LiveModule([string]$Text) {
            $dir = Join-Path $script:live 'Keyboard Manager'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            Set-Content -Path (Join-Path $dir 'default.json') -Value $Text
        }
        function script:Connect { Connect-PowerToysSharedSettings -SettingsRoot $script:live -SharedRoot $script:shared -BackupRoot $script:backups }
        function script:LinkTarget { $item = Get-Item -LiteralPath (Join-Path $script:live 'Keyboard Manager') -Force; if ($item.LinkType -eq 'Junction') { @($item.Target)[0] } }
    }

    It 'seeds the shared folder from this machine when it is the first, then links' {
        New-LiveModule 'local remap'
        Connect
        LinkTarget | Should -Be (Join-Path $script:shared 'Keyboard Manager')
        (Get-Content (Join-Path $script:shared 'Keyboard Manager\default.json') -Raw).Trim() | Should -Be 'local remap'
    }

    It 'lets the shared settings win on a new machine, keeping a backup of the local ones' {
        New-Item -ItemType Directory -Path (Join-Path $script:shared 'Keyboard Manager') -Force | Out-Null
        Set-Content -Path (Join-Path $script:shared 'Keyboard Manager\default.json') -Value 'shared remap'
        New-LiveModule 'fresh default'
        Connect
        LinkTarget | Should -Be (Join-Path $script:shared 'Keyboard Manager')
        (Get-Content (Join-Path $script:shared 'Keyboard Manager\default.json') -Raw).Trim() | Should -Be 'shared remap'
        $backup = Get-ChildItem -Path $script:backups -Recurse -Filter default.json
        (Get-Content $backup.FullName -Raw).Trim() | Should -Be 'fresh default'
    }

    It 'links a module PowerToys has not created yet' {
        Connect
        LinkTarget | Should -Be (Join-Path $script:shared 'Keyboard Manager')
        Test-Path (Join-Path $script:shared 'Keyboard Manager') -PathType Container | Should -BeTrue
    }

    It 'changes nothing, and does not stop PowerToys, when already linked' {
        New-LiveModule 'local remap'
        Connect
        Connect
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess -Times 1 -Exactly
        (Get-Content (Join-Path $script:shared 'Keyboard Manager\default.json') -Raw).Trim() | Should -Be 'local remap'
    }

    It 'starts PowerToys on every path, since the import before it does not (#604)' {
        New-LiveModule 'local remap'
        Connect                                  # links
        Connect                                  # already linked
        Connect-PowerToysSharedSettings -SettingsRoot $script:live -SharedRoot '' -BackupRoot $script:backups   # no Dropbox
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 3 -Exactly
    }

    It 'moves a link to another folder (the #603 experiment) to the shared folder, carrying its settings' {
        $old = Join-Path $script:root 'old-test'
        New-Item -ItemType Directory -Path $old -Force | Out-Null
        Set-Content -Path (Join-Path $old 'default.json') -Value 'experiment remap'
        New-Item -ItemType Junction -Path (Join-Path $script:live 'Keyboard Manager') -Target $old | Out-Null
        Connect
        LinkTarget | Should -Be (Join-Path $script:shared 'Keyboard Manager')
        (Get-Content (Join-Path $script:shared 'Keyboard Manager\default.json') -Raw).Trim() | Should -Be 'experiment remap'
        Test-Path (Join-Path $old 'default.json') | Should -BeTrue
    }

    It 'stops PowerToys before swapping a folder and starts it again after' {
        New-LiveModule 'local remap'
        Connect
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 1 -Exactly
    }

    It 'waits, linking nothing, while Dropbox has not synced the Profile folder yet' {
        Remove-Item -LiteralPath (Split-Path $script:shared) -Recurse -Force
        New-LiveModule 'fresh default'
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }
        Connect
        LinkTarget | Should -BeNullOrEmpty
        Test-Path $script:shared | Should -BeFalse
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess -Times 0 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -ParameterFilter { $Message -match 'not synced' }
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 1 -Exactly
    }

    It 'warns, naming it, when an old link''s folder is superseded by the existing shared one' {
        $old = Join-Path $script:root 'old-test'
        New-Item -ItemType Directory -Path $old -Force | Out-Null
        Set-Content -Path (Join-Path $old 'default.json') -Value 'experiment remap'
        New-Item -ItemType Directory -Path (Join-Path $script:shared 'Keyboard Manager') -Force | Out-Null
        Set-Content -Path (Join-Path $script:shared 'Keyboard Manager\default.json') -Value 'shared remap'
        New-Item -ItemType Junction -Path (Join-Path $script:live 'Keyboard Manager') -Target $old | Out-Null
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }
        Connect
        LinkTarget | Should -Be (Join-Path $script:shared 'Keyboard Manager')
        (Get-Content (Join-Path $script:shared 'Keyboard Manager\default.json') -Raw).Trim() | Should -Be 'shared remap'
        (Get-Content (Join-Path $old 'default.json') -Raw).Trim() | Should -Be 'experiment remap'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -ParameterFilter { $Message -like "*$old*" }
    }

    It 'touches no folder when PowerToys could not be fully stopped' {
        New-LiveModule 'local remap'
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @([pscustomobject]@{ Id = 5; ProcessName = 'PowerToys.KeyboardManagerEngine' }) } -ParameterFilter { $Name -eq 'PowerToys*' }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }
        Connect
        LinkTarget | Should -BeNullOrEmpty
        (Get-Content (Join-Path $script:live 'Keyboard Manager\default.json') -Raw).Trim() | Should -Be 'local remap'
        Test-Path $script:shared | Should -BeFalse
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 1 -Exactly
    }

    It 'does nothing without Dropbox' {
        New-LiveModule 'local remap'
        Connect-PowerToysSharedSettings -SettingsRoot $script:live -SharedRoot '' -BackupRoot $script:backups
        LinkTarget | Should -BeNullOrEmpty
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess -Times 0 -Exactly
    }

    Context 'keeping logs and lock files out of Dropbox (#608)' {
        BeforeEach {
            $script:km = Join-Path $script:shared 'Keyboard Manager'
            foreach ($dir in 'Engine\Logs\v1', 'ModuleInterface\Logs\v1', 'WinUI3Editor\Logs\v1') {
                New-Item -ItemType Directory -Path (Join-Path $script:km $dir) -Force | Out-Null
            }
            foreach ($file in 'default.json', 'settings.json', 'editorSettings.json', 'editorTransaction.lock', 'Engine\Logs\v1\log.log') {
                Set-Content -Path (Join-Path $script:km $file) -Value 'x'
            }
            function script:Ignored([string]$RelativePath) {
                [bool](Get-Content -LiteralPath (Join-Path $script:km $RelativePath) -Stream 'com.dropbox.ignored' -ErrorAction SilentlyContinue)
            }
        }

        It 'marks every Logs folder and lock file ignored, and no settings file' {
            Connect
            Ignored 'Engine\Logs' | Should -BeTrue
            Ignored 'ModuleInterface\Logs' | Should -BeTrue
            Ignored 'WinUI3Editor\Logs' | Should -BeTrue
            Ignored 'editorTransaction.lock' | Should -BeTrue
            Ignored 'default.json' | Should -BeFalse
            Ignored 'settings.json' | Should -BeFalse
            Ignored 'editorSettings.json' | Should -BeFalse
            Ignored 'Engine' | Should -BeFalse
        }

        It 'marks a module-level Logs folder and Dropbox''s renamed copies of a Logs folder' {
            foreach ($dir in 'Logs', 'Engine\Logs (1)', 'Engine\Logs (DAKAR''s conflicted copy 2026-12-05)', 'Engine\LogsArchive') {
                New-Item -ItemType Directory -Path (Join-Path $script:km $dir) -Force | Out-Null
            }
            Connect
            Ignored 'Logs' | Should -BeTrue
            Ignored 'Engine\Logs (1)' | Should -BeTrue
            Ignored 'Engine\Logs (DAKAR''s conflicted copy 2026-12-05)' | Should -BeTrue
            Ignored 'Engine\LogsArchive' | Should -BeFalse
        }

        It 'marks them when the module is already linked, and a second run changes nothing' {
            Connect
            # PowerToys recreates a Logs folder Dropbox removed; the new one is unmarked.
            Remove-Item -LiteralPath (Join-Path $script:km 'Engine\Logs') -Recurse -Force
            New-Item -ItemType Directory -Path (Join-Path $script:km 'Engine\Logs') | Out-Null
            Connect
            Ignored 'Engine\Logs' | Should -BeTrue
            $before = (Get-Item -LiteralPath (Join-Path $script:km 'editorTransaction.lock')).LastWriteTimeUtc
            Connect
            (Get-Item -LiteralPath (Join-Path $script:km 'editorTransaction.lock')).LastWriteTimeUtc | Should -Be $before
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-PowerToysProcess -Times 1 -Exactly
        }

        It 'warns and still starts PowerToys when an item cannot be marked' {
            Connect
            Mock -ModuleName MarkMichaelis.ScoopBucket Set-Content { throw 'no streams on this drive' } -ParameterFilter { $Stream -eq 'com.dropbox.ignored' }
            Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }
            New-Item -ItemType Directory -Path (Join-Path $script:km 'NewPart\Logs') -Force | Out-Null
            { Connect } | Should -Not -Throw
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -ParameterFilter { $Message -match 'no streams on this drive' }
            Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-PowerToysProcess -Times 2 -Exactly
        }
    }
}

Describe 'Get-PowerToysSharedSettingsRoot (#604)' -Tag 'Light', 'Module' {
    It 'is Profile\PowerToys in the personal Dropbox named by info.json, even on a drive not connected now' {
        $info = Join-Path $TestDrive 'info.json'
        Set-Content -Path $info -Value '{"personal":{"path":"Q:\\Dropbox","host":1}}'
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Info = $info } {
            param($Info)
            Get-PowerToysSharedSettingsRoot -DropboxInfoPath $Info | Should -Be 'Q:\Dropbox\Profile\PowerToys'
        }
    }

    It 'is nothing, with a warning, when info.json is unreadable' {
        $info = Join-Path $TestDrive 'bad-info.json'
        Set-Content -Path $info -Value '{ not json'
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Info = $info } {
            param($Info)
            Get-PowerToysSharedSettingsRoot -DropboxInfoPath $Info -WarningAction SilentlyContinue | Should -BeNullOrEmpty
        }
    }

    It 'is nothing when Dropbox is not installed' {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Info = (Join-Path $TestDrive 'missing.json') } {
            param($Info)
            Get-PowerToysSharedSettingsRoot -DropboxInfoPath $Info | Should -BeNullOrEmpty
        }
    }
}

Describe 'Stop-PowerToysProcess' -Tag 'Light', 'Module' {
    BeforeEach {
        # Runner + two PowerToys.* helpers that hold the Global single-instance
        # object, plus an unrelated process that must never be touched.
        $script:fakeProcs = @(
            [pscustomobject]@{ Id = 100; ProcessName = 'PowerToys' }
            [pscustomobject]@{ Id = 101; ProcessName = 'PowerToys.Settings' }
            [pscustomobject]@{ Id = 102; ProcessName = 'PowerToys.FancyZones' }
            [pscustomobject]@{ Id = 200; ProcessName = 'Notepad' }
        )
        # The first listing (by name) sees the whole family; later listings
        # (the wait) see whatever $script:remaining holds -- nothing by
        # default: the kill succeeded.
        $script:listings = 0
        $script:remaining = { @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process {
            $script:listings++
            if ($script:listings -eq 1) { $script:fakeProcs } else { & $script:remaining }
        } -ParameterFilter { $Name }
        Mock -ModuleName MarkMichaelis.ScoopBucket Stop-Process { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Start-Sleep { }
        # Any other lookup (e.g. by id) finds nothing, so a revert to it fails
        # on the assertions rather than on an unmatched mock.
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @() }
    }

    It 'stops the runner and its PowerToys.* helpers by id but leaves unrelated processes alone' {
        & $script:mod { Stop-PowerToysProcess }

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-Process -ParameterFilter { $Id -eq 100 } -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-Process -ParameterFilter { $Id -eq 101 } -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-Process -ParameterFilter { $Id -eq 102 } -Times 1 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Stop-Process -ParameterFilter { $Id -eq 200 } -Times 0 -Exactly
    }

    It 'returns only once the killed processes are gone, even when they take a moment to exit (#604)' {
        # Killed helpers are still listed for a moment after Stop-Process; a
        # restart in that window saw them and refused to launch PowerToys.
        # The helper is still listed for two checks, then gone. An unrelated
        # process that was never killed must not hold the wait.
        $script:remaining = {
            if ($script:listings -le 3) { @([pscustomobject]@{ Id = 101; ProcessName = 'PowerToys.Settings' }; [pscustomobject]@{ Id = 300; ProcessName = 'PowerToys.New' }) }
            else { @([pscustomobject]@{ Id = 300; ProcessName = 'PowerToys.New' }) }
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }

        & $script:mod { Stop-PowerToysProcess }

        $script:listings | Should -Be 4
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -Times 0 -Exactly
    }

    It 'warns when a PowerToys process survives the stop (an elevated kill refusal)' {
        # Every later listing still finds the runner -- the kill was refused.
        $script:remaining = { @([pscustomobject]@{ Id = 100; ProcessName = 'PowerToys' }) }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }

        & $script:mod { Stop-PowerToysProcess }

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -ParameterFilter { $Message -like '*could not be fully stopped*' } -Times 1 -Exactly
    }
}

Describe 'Start-PowerToysProcess' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket Start-Process { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-Path { $true }
        Mock -ModuleName MarkMichaelis.ScoopBucket Write-Warning { }
    }

    It 'does not launch a second instance when PowerToys is already running' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @([pscustomobject]@{ Id = 100; ProcessName = 'PowerToys' }) }

        & $script:mod { Start-PowerToysProcess }

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-Process -Times 0 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -ParameterFilter { $Message -like '*already running*' } -Times 1 -Exactly
    }

    It 'launches PowerToys once when none is running and the exe exists' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PowerToysElevated { $false }

        & $script:mod { Start-PowerToysProcess }

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -like '*PowerToys.exe' }
    }

    It 'launches PowerToys as the signed-in user, not elevated, from an elevated session (#604)' {
        # Client Base runs elevated; PowerToys started straight from it would
        # run as administrator. Explorer starts it with the user's own token.
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-PowerToysElevated { $true }

        & $script:mod { Start-PowerToysProcess }

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -eq 'explorer.exe' -and "$ArgumentList" -like '*PowerToys.exe*'
        }
    }

    It 'does not warn when PowerToys.exe is not found (best-effort, non-actionable)' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-Process { @() }
        Mock -ModuleName MarkMichaelis.ScoopBucket Test-Path { $false }

        & $script:mod { Start-PowerToysProcess }

        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Start-Process -Times 0 -Exactly
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Write-Warning -Times 0 -Exactly
    }
}
