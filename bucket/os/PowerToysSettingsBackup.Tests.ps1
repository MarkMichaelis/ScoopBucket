#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for bucket/os/PowerToysSettingsBackup.ps1.
.DESCRIPTION
    The pure decision helpers (settings/backup path resolution, exclusion
    filtering) are unit-tested directly, and the imperative backup/restore
    copy is exercised against TestDrive folders so the behaviour -- which
    files travel and which volatile files are skipped -- is verified without
    a real PowerToys install. Process control (Stop/Start-PowerToysProcess)
    is mocked.

    The bundle script gates its main orchestration on
    $MyInvocation.InvocationName -ne '.', so dot-sourcing only defines the
    functions without running a backup.
#>

# Discovery-time dot-source so helpers are visible to It blocks.
. "$PSScriptRoot\PowerToysSettingsBackup.ps1"

BeforeAll {
    . "$PSScriptRoot\PowerToysSettingsBackup.ps1"
}

Describe 'Get-PowerToysSettingsRoot' -Tag 'Light' {
    It 'returns the explicit override when supplied' {
        Get-PowerToysSettingsRoot -Override 'X:\custom\PowerToys' -LocalAppData 'C:\Users\me\AppData\Local' |
            Should -Be 'X:\custom\PowerToys'
    }

    It 'defaults to <LocalAppData>\Microsoft\PowerToys' {
        Get-PowerToysSettingsRoot -LocalAppData 'C:\Users\me\AppData\Local' |
            Should -Be 'C:\Users\me\AppData\Local\Microsoft\PowerToys'
    }
}

Describe 'Resolve-PowerToysBackupRoot' -Tag 'Light' {
    It 'returns the explicit override when supplied' {
        Resolve-PowerToysBackupRoot -Override 'D:\backups\pt' -OneDrive 'C:\Users\me\OneDrive' -UserProfile 'C:\Users\me' |
            Should -Be 'D:\backups\pt'
    }

    It 'uses a OneDrive-synced folder when OneDrive is configured' {
        Resolve-PowerToysBackupRoot -OneDrive 'C:\Users\me\OneDrive' -UserProfile 'C:\Users\me' |
            Should -Be 'C:\Users\me\OneDrive\Backups\PowerToys'
    }

    It 'falls back to the user profile when OneDrive is not configured' {
        Resolve-PowerToysBackupRoot -OneDrive '' -UserProfile 'C:\Users\me' -WarningAction SilentlyContinue |
            Should -Be 'C:\Users\me\PowerToys-SettingsBackup'
    }

    It 'defaults to the personal OneDrive, not $env:OneDrive (#601)' {
        Mock Get-PersonalOneDriveRoot { 'D:\OneDrive\OneDrive - Personal' }
        $saved = $env:OneDrive
        $env:OneDrive = 'D:\OneDrive\OneDrive - Work'
        try {
            Resolve-PowerToysBackupRoot -UserProfile 'C:\Users\me' | Should -Be 'D:\OneDrive\OneDrive - Personal\Backups\PowerToys'
        } finally { $env:OneDrive = $saved }
    }

    It 'falls back to the user profile, not $env:OneDrive, and warns it is unsynced, when the profile is in no OneDrive (#601)' {
        Mock Get-PersonalOneDriveRoot { $null }
        $saved = $env:OneDrive
        $env:OneDrive = 'D:\OneDrive\OneDrive - Work'
        try {
            Resolve-PowerToysBackupRoot -UserProfile 'C:\Users\me' -WarningVariable warnings -WarningAction SilentlyContinue |
                Should -Be 'C:\Users\me\PowerToys-SettingsBackup'
        } finally { $env:OneDrive = $saved }
        ($warnings -join "`n") | Should -Match 'not synced'
    }

    It 'does not warn when an explicit override is given' {
        Resolve-PowerToysBackupRoot -Override 'D:\backups\pt' -OneDrive '' -WarningVariable warnings -WarningAction SilentlyContinue | Out-Null
        $warnings | Should -BeNullOrEmpty
    }
}

Describe 'Get-PersonalOneDriveRoot (#601)' -Tag 'Light' {
    BeforeAll {
        $script:accounts = @('D:\OneDrive\OneDrive - Michaelis', 'D:\OneDrive\OneDrive - IntelliTect')
    }

    It 'picks the OneDrive account whose folder holds the PowerShell profile' {
        Get-PersonalOneDriveRoot -ProfilePath 'D:\OneDrive\OneDrive - Michaelis\Documents\PowerShell\profile.ps1' -AccountFolder $script:accounts |
            Should -Be 'D:\OneDrive\OneDrive - Michaelis'
    }

    It 'matches case-insensitively' {
        Get-PersonalOneDriveRoot -ProfilePath 'd:\onedrive\onedrive - michaelis\Documents\PowerShell\profile.ps1' -AccountFolder $script:accounts |
            Should -Be 'D:\OneDrive\OneDrive - Michaelis'
    }

    It 'does not match a folder that only shares a name prefix' {
        Get-PersonalOneDriveRoot -ProfilePath 'D:\OneDrive\OneDrive - Michaelis2\Documents\profile.ps1' -AccountFolder $script:accounts |
            Should -BeNullOrEmpty
    }

    It 'returns nothing when the profile is in no OneDrive' {
        Get-PersonalOneDriveRoot -ProfilePath 'C:\Users\me\Documents\PowerShell\profile.ps1' -AccountFolder $script:accounts |
            Should -BeNullOrEmpty
    }

    It 'returns the folder without a trailing backslash the registry may carry' {
        Get-PersonalOneDriveRoot -ProfilePath 'D:\OneDrive\OneDrive - Michaelis\Documents\profile.ps1' -AccountFolder @('D:\OneDrive\OneDrive - Michaelis\') |
            Should -Be 'D:\OneDrive\OneDrive - Michaelis'
    }

    It 'returns nothing when there are no OneDrive accounts' {
        Get-PersonalOneDriveRoot -ProfilePath 'D:\OneDrive\OneDrive - Michaelis\Documents\profile.ps1' -AccountFolder @() |
            Should -BeNullOrEmpty
    }

    It 'ignores OneDrive accounts with no folder' {
        Get-PersonalOneDriveRoot -ProfilePath 'C:\Users\me\Documents\profile.ps1' -AccountFolder @('', $null) |
            Should -BeNullOrEmpty
    }
}

Describe 'Select-PowerToysBackupRelativePath' -Tag 'Light' {
    It 'keeps general and per-module settings files' {
        $paths = @('settings.json', 'FancyZones\settings.json', 'Keyboard Manager\default.json')
        $kept = Select-PowerToysBackupRelativePath -RelativePath $paths
        $kept | Should -Be $paths
    }

    It 'drops volatile log, etw, and update-state files' {
        $paths = @(
            'settings.json'
            'Logs\backend.log'
            'etw\trace.etl'
            'UpdateState.json'
            'last_version_run.json'
            'FancyZones\settings.json'
        )
        $kept = Select-PowerToysBackupRelativePath -RelativePath $paths
        $kept | Should -Be @('settings.json', 'FancyZones\settings.json')
    }

    It 'drops lock files PowerToys holds open while running (#596)' {
        # Modules whose names contain "Lock" are real settings and stay.
        $settings = @('settings.json', 'FancyZones\settings.json', 'MouseButtonLock\settings.json', 'CropAndLock\settings.json', 'File Locksmith\file-locksmith-settings.json')
        $kept = Select-PowerToysBackupRelativePath -RelativePath ($settings + 'settings.json.cli-lock', 'FancyZones\settings.json.lock')
        $kept | Should -Be $settings
    }

    It 'matches exclusion patterns case-insensitively' {
        $kept = Select-PowerToysBackupRelativePath -RelativePath @('LOGS\x.txt', 'keep.json')
        $kept | Should -Be @('keep.json')
    }

    It 'matches a forward-slash separated path the same as a backslash one' {
        $kept = Select-PowerToysBackupRelativePath -RelativePath @('Logs/app.log', 'PowerRename/settings.json')
        $kept | Should -Be @('PowerRename/settings.json')
    }
}

Describe 'Backup-PowerToysSettings' -Tag 'Light' {
    BeforeEach {
        $script:src = Join-Path $TestDrive 'src'
        $script:dst = Join-Path $TestDrive ('dst-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Path (Join-Path $script:src 'FancyZones') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $script:src 'Logs') -Force | Out-Null
        Set-Content -Path (Join-Path $script:src 'settings.json') -Value '{"enabled":{"FancyZones":true}}'
        Set-Content -Path (Join-Path $script:src 'FancyZones\settings.json') -Value '{"zones":1}'
        Set-Content -Path (Join-Path $script:src 'Logs\backend.log') -Value 'noise'
        Set-Content -Path (Join-Path $script:src 'UpdateState.json') -Value '{}'
    }

    It 'mirrors the kept setting files to the backup root' {
        $result = Backup-PowerToysSettings -SettingsRoot $script:src -BackupRoot $script:dst
        Test-Path (Join-Path $script:dst 'settings.json')             | Should -BeTrue
        Test-Path (Join-Path $script:dst 'FancyZones\settings.json')  | Should -BeTrue
        (Get-Content (Join-Path $script:dst 'FancyZones\settings.json') -Raw).Trim() | Should -Be '{"zones":1}'
        $result.FileCount | Should -Be 2
    }

    It 'does not copy volatile log or update-state files' {
        Backup-PowerToysSettings -SettingsRoot $script:src -BackupRoot $script:dst | Out-Null
        Test-Path (Join-Path $script:dst 'Logs\backend.log') | Should -BeFalse
        Test-Path (Join-Path $script:dst 'UpdateState.json') | Should -BeFalse
    }

    It 'throws when the settings folder does not exist' {
        { Backup-PowerToysSettings -SettingsRoot (Join-Path $TestDrive 'missing') -BackupRoot $script:dst } |
            Should -Throw '*not found*'
    }

    It 'copies nothing under -WhatIf' {
        Backup-PowerToysSettings -SettingsRoot $script:src -BackupRoot $script:dst -WhatIf | Out-Null
        Test-Path (Join-Path $script:dst 'settings.json') | Should -BeFalse
    }

    It 'skips a file another process holds open, warns, reports it, and copies the rest (#596)' {
        $locked = Join-Path $script:src 'FancyZones\in-use.json'
        Set-Content -Path $locked -Value '{}'
        $handle = [System.IO.File]::Open($locked, 'Open', 'Read', 'None')
        try {
            $result = Backup-PowerToysSettings -SettingsRoot $script:src -BackupRoot $script:dst -WarningVariable warnings -WarningAction SilentlyContinue
        } finally {
            $handle.Dispose()
        }
        $result.Skipped | Should -Be @('FancyZones\in-use.json')
        $result.FileCount | Should -Be 2
        $result.Files | Should -Not -Contain 'FancyZones\in-use.json'
        Test-Path (Join-Path $script:dst 'FancyZones\settings.json') | Should -BeTrue
        ($warnings -join "`n") | Should -Match 'in-use\.json'
    }

    It 'skips a file in use even when the caller''s ErrorActionPreference is Continue' {
        $locked = Join-Path $script:src 'FancyZones\in-use.json'
        Set-Content -Path $locked -Value '{}'
        $handle = [System.IO.File]::Open($locked, 'Open', 'Read', 'None')
        try {
            $result = & {
                $ErrorActionPreference = 'Continue'
                Backup-PowerToysSettings -SettingsRoot $script:src -BackupRoot $script:dst -WarningAction SilentlyContinue 2>$null
            }
        } finally {
            $handle.Dispose()
        }
        $result.Skipped | Should -Be @('FancyZones\in-use.json')
        $result.Files | Should -Not -Contain 'FancyZones\in-use.json'
    }

    It 'does not back up the PowerToys installers in Updates' {
        New-Item -ItemType Directory -Path (Join-Path $script:src 'Updates') -Force | Out-Null
        Set-Content -Path (Join-Path $script:src 'Updates\powertoysusersetup-x64.exe') -Value 'big'
        Backup-PowerToysSettings -SettingsRoot $script:src -BackupRoot $script:dst | Out-Null
        Test-Path (Join-Path $script:dst 'Updates') | Should -BeFalse
    }
}

Describe 'Restore-PowerToysSettings' -Tag 'Light' {
    BeforeEach {
        $script:backup = Join-Path $TestDrive 'backup'
        $script:live = Join-Path $TestDrive 'live'
        New-Item -ItemType Directory -Path (Join-Path $script:backup 'FancyZones') -Force | Out-Null
        New-Item -ItemType Directory -Path $script:live -Force | Out-Null
        Set-Content -Path (Join-Path $script:backup 'settings.json') -Value '{"restored":true}'
        Set-Content -Path (Join-Path $script:backup 'FancyZones\settings.json') -Value '{"zones":2}'
        Mock Stop-PowerToysProcess { }
        Mock Start-PowerToysProcess { }
    }

    It 'restores backup files into the live settings folder and stops PowerToys first' {
        $result = Restore-PowerToysSettings -BackupRoot $script:backup -SettingsRoot $script:live
        Test-Path (Join-Path $script:live 'settings.json')            | Should -BeTrue
        Test-Path (Join-Path $script:live 'FancyZones\settings.json') | Should -BeTrue
        $result.FileCount | Should -Be 2
        Should -Invoke Stop-PowerToysProcess -Times 1 -Exactly
    }

    It 'restarts PowerToys by default but not with -NoRestart' {
        Restore-PowerToysSettings -BackupRoot $script:backup -SettingsRoot $script:live | Out-Null
        Should -Invoke Start-PowerToysProcess -Times 1 -Exactly

        Restore-PowerToysSettings -BackupRoot $script:backup -SettingsRoot $script:live -NoRestart | Out-Null
        Should -Invoke Start-PowerToysProcess -Times 1 -Exactly
    }

    It 'throws when the backup folder does not exist' {
        { Restore-PowerToysSettings -BackupRoot (Join-Path $TestDrive 'nope') -SettingsRoot $script:live } |
            Should -Throw '*No PowerToys backup*'
    }

    It 'points at a backup an earlier version left under $env:OneDrive (#601)' {
        $legacyOneDrive = Join-Path $TestDrive 'WorkOneDrive'
        New-Item -ItemType Directory -Path (Join-Path $legacyOneDrive 'Backups\PowerToys') -Force | Out-Null
        $saved = $env:OneDrive
        $env:OneDrive = $legacyOneDrive
        try {
            { Restore-PowerToysSettings -BackupRoot (Join-Path $TestDrive 'nope') -SettingsRoot $script:live } |
                Should -Throw "*earlier version*$([WildcardPattern]::Escape((Join-Path $legacyOneDrive 'Backups\PowerToys')))*-BackupRoot*"
        } finally { $env:OneDrive = $saved }
    }
}

Describe 'Stop-PowerToysProcess' -Tag 'Light' {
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
        # default: the kill succeeded. Any other lookup finds nothing.
        $script:listings = 0
        $script:remaining = { @() }
        Mock Get-Process { @() }
        Mock Get-Process {
            $script:listings++
            if ($script:listings -eq 1) { $script:fakeProcs } else { & $script:remaining }
        } -ParameterFilter { $Name }
        Mock Stop-Process { }
        Mock Start-Sleep { }
    }

    It 'stops the runner and its PowerToys.* helpers by id but leaves unrelated processes alone' {
        Stop-PowerToysProcess

        Should -Invoke Stop-Process -ParameterFilter { $Id -eq 100 } -Times 1 -Exactly
        Should -Invoke Stop-Process -ParameterFilter { $Id -eq 101 } -Times 1 -Exactly
        Should -Invoke Stop-Process -ParameterFilter { $Id -eq 102 } -Times 1 -Exactly
        Should -Invoke Stop-Process -ParameterFilter { $Id -eq 200 } -Times 0 -Exactly
    }

    It 'returns only once the killed processes are gone, even when they take a moment to exit (#604)' {
        # Killed helpers are still listed for a moment; a restart in that
        # window saw them and left PowerToys off.
        $script:remaining = {
            if ($script:listings -le 3) { @([pscustomobject]@{ Id = 101; ProcessName = 'PowerToys.Settings' }; [pscustomobject]@{ Id = 300; ProcessName = 'PowerToys.New' }) }
            else { @([pscustomobject]@{ Id = 300; ProcessName = 'PowerToys.New' }) }
        }
        Mock Write-Warning { }

        Stop-PowerToysProcess

        $script:listings | Should -Be 4
        Should -Invoke Write-Warning -Times 0 -Exactly
    }

    It 'warns when a PowerToys process survives the stop (an elevated kill refusal)' {
        # Every later listing still finds the runner -- the kill was refused.
        $script:remaining = { @([pscustomobject]@{ Id = 100; ProcessName = 'PowerToys' }) }
        Mock Write-Warning { }

        Stop-PowerToysProcess

        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*could not be fully stopped*' } -Times 1 -Exactly
    }
}

Describe 'Start-PowerToysProcess' -Tag 'Light' {
    BeforeEach {
        Mock Start-Process { }
        Mock Test-Path { $true }
        Mock Write-Warning { }
    }

    It 'does not launch a second instance when PowerToys is already running' {
        Mock Get-Process { @([pscustomobject]@{ Id = 100; ProcessName = 'PowerToys' }) }

        Start-PowerToysProcess

        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*already running*' } -Times 1 -Exactly
    }

    It 'launches PowerToys once when none is running and the exe exists' {
        Mock Get-Process { @() }
        Mock Test-PowerToysElevated { $false }

        Start-PowerToysProcess

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -like '*PowerToys.exe' }
    }

    It 'launches PowerToys as the signed-in user, not elevated, from an elevated session (#604)' {
        Mock Get-Process { @() }
        Mock Test-PowerToysElevated { $true }

        Start-PowerToysProcess

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter { $FilePath -eq 'explorer.exe' -and "$ArgumentList" -like '*PowerToys.exe*' }
    }

    It 'does not warn when PowerToys.exe is not found (best-effort, non-actionable)' {
        Mock Get-Process { @() }
        Mock Test-Path { $false }

        Start-PowerToysProcess

        Should -Invoke Start-Process -Times 0 -Exactly
        Should -Invoke Write-Warning -Times 0 -Exactly
    }
}
