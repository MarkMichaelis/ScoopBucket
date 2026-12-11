#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Behavior-first tests for the Todoist desktop entry in ClientBasePackages.

    The sachaos/todoist CLI companion (winget 'Sachaos.Todoist') was removed
    in #326 because the package was delisted from winget upstream -- confirmed
    on a clean CI runner in #325 (winget search/show/install all return
    -1978335212 "No package found"). The guards below lock in that removal:
    re-adding the dead CLI entry or its companion link fails them.
#>

BeforeAll {
    $scoopBucketPsd1 = Join-Path $PSScriptRoot '..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
    if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }
    $script:pkgs = @(Get-Package -BucketPath $PSScriptRoot)
}

Describe 'ClientBasePackages: Todoist desktop entry' -Tag 'Light','Bundle' {

    It 'declares the existing Todoist desktop entry (regression guard)' {
        $desktop = @($script:pkgs | Where-Object Name -EQ 'Todoist')
        $desktop.Count        | Should -Be 1
        $desktop[0].Installer | Should -Be 'winget'
        $desktop[0].Id        | Should -Be '9MWF2DWS5Z9N'
        $desktop[0].Source    | Should -Be 'msstore'
        $desktop[0].Bundle    | Should -Be 'ClientBasePackages'
    }

    It 'no longer declares a Todoist CLI package (Sachaos.Todoist delisted from winget, #326)' {
        @($script:pkgs | Where-Object Name -EQ 'Todoist CLI').Count | Should -Be 0
        @($script:pkgs | Where-Object Id -EQ 'Sachaos.Todoist').Count | Should -Be 0
    }

    It 'Todoist desktop no longer lists a Todoist CLI companion (#326)' {
        $desktop = @($script:pkgs | Where-Object Name -EQ 'Todoist')[0]
        @($desktop.Companions) | Should -Not -Contain 'Todoist CLI'
    }

    It 'Bitwarden desktop declares Companions=@(Bitwarden CLI) (auto-install CLI with app)' {
        $desktop = @($script:pkgs | Where-Object Name -EQ 'Bitwarden')[0]
        @($desktop.Companions) | Should -Contain 'Bitwarden CLI'
    }
}

Describe 'ClientBasePackages: Amazon Kindle Store migration (#394)' -Tag 'Light','Bundle' {

    It 'declares Kindle as the Microsoft Store package' {
        $kindle = @($script:pkgs | Where-Object Name -EQ 'Amazon Kindle')
        $kindle.Count        | Should -Be 1
        $kindle[0].Installer | Should -Be 'winget'
        $kindle[0].Id        | Should -Be '9P8JQ0JJSTLL'
        $kindle[0].Source    | Should -Be 'msstore'
        $kindle[0].Bundle    | Should -Be 'ClientBasePackages'
    }

    It 'no longer declares the legacy Kindle for PC package (discontinued 2026-06-30)' {
        # Amazon.Kindle still resolves in the winget default source and its
        # installer URL is still live, so a regression here would install
        # silently and pass CI while placing dead software on the machine.
        @($script:pkgs | Where-Object Id -EQ 'Amazon.Kindle').Count | Should -Be 0
    }

    It 'records why the Kindle version cannot be pinned' {
        $kindle = @($script:pkgs | Where-Object Name -EQ 'Amazon Kindle')[0]
        $kindle.Notes | Should -Match 'Epubor'
    }
}

Describe 'ClientBasePackages: Epubor manifest (#394)' -Tag 'Light','Bundle' {

    BeforeAll {
        $script:epuborPath = Join-Path $PSScriptRoot 'client\Epubor.json'
        $script:epubor     = Get-Content -Raw -Path $script:epuborPath | ConvertFrom-Json
    }

    It 'declares a real upstream version rather than the 1.00.001 placeholder' {
        $script:epubor.version | Should -Not -Be '1.00.001'
        $script:epubor.version | Should -Match '^\d+\.\d+\.\d+\.\d+$'
    }

    It 'still downloads from the floating latest URL' {
        # Epubor publishes versioned URLs only for select archived builds, so
        # the floating URL stays the install source and `version` is a record
        # of what latest was when the manifest was last refreshed.
        @($script:epubor.url) | Should -Contain 'https://download.epubor.com/epubor_ultimate.exe'
    }
}

Describe 'ClientBasePackages: Signal user-scope declaration (#433)' -Tag 'Light','Bundle' {

    # Signal's current releases ship a per-user NSIS installer with no
    # machine-applicable variant. With no Scope declared, the schema default
    # 'global' makes Install-WingetPackage pass `--scope machine`, and winget
    # then walks backwards through manifest versions hunting for one that is
    # machine-applicable. It silently lands on 6.1.0 -- released 2022-12-15 --
    # and runs it with /S /ALLUSERS, so `Install-Package -Name Signal` puts a
    # years-stale build of a security-focused messenger on the machine while
    # 8.28.0 is current. Verified against live winget: `winget show --id
    # OpenWhisperSystems.Signal --version 8.28.0 --scope machine` reports
    # "No applicable installer found", while 6.1.0 resolves fine.
    #
    # Scope='user' is the fix, and these guards keep it from silently
    # regressing -- dropping the property restores the default 'global' and
    # the stale-version walk comes back with no other visible symptom.

    It 'declares Scope=user so winget cannot walk back to a stale machine-scope build' {
        $signal = @($script:pkgs | Where-Object Name -EQ 'Signal')
        $signal.Count     | Should -Be 1
        $signal[0].Id     | Should -Be 'OpenWhisperSystems.Signal'
        $signal[0].Scope  | Should -Be 'user'
    }

    It 'records why Signal is pinned to user scope' {
        $signal = @($script:pkgs | Where-Object Name -EQ 'Signal')[0]
        $signal.Notes | Should -Match 'user'
        $signal.Notes | Should -Match '#433'
    }
}

Describe 'ClientBasePackages: Pushover desktop app (#654)' -Tag 'Light','Bundle' {
    # No package source carries a Pushover client, so the entry adds a per-user
    # Start Menu shortcut that opens client.pushover.net in its own Edge window.

    BeforeAll {
        $script:pushover = @($script:pkgs | Where-Object Name -EQ 'Pushover')
        # Get-Package's view omits the scriptblocks; the install driver reads the declaration itself.
        $script:pushoverDecl = & (Get-Module MarkMichaelis.ScoopBucket) {
            param($BundlePath)
            Get-BundlePackageObjects -BundlePath $BundlePath | Where-Object Name -EQ 'Pushover'
        } (Join-Path $PSScriptRoot 'ClientBasePackages.ps1')
    }

    It 'declares one per-user custom Pushover entry in ClientBasePackages' {
        $script:pushover.Count        | Should -Be 1
        $script:pushover[0].Installer | Should -Be 'custom'
        $script:pushover[0].Scope     | Should -Be 'user'
        $script:pushover[0].Bundle    | Should -Be 'ClientBasePackages'
        $script:pushover[0].Default   | Should -BeTrue
    }

    Context 'on Windows, with the Start Menu redirected to TestDrive' {
        BeforeAll {
            $script:savedAppData = $env:APPDATA
            $env:APPDATA = Join-Path $TestDrive 'AppData'
            $script:lnk = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Pushover.lnk'
        }
        AfterAll { $env:APPDATA = $script:savedAppData }

        It 'creates an Edge --app shortcut to client.pushover.net, twice in a row, and removes it' -Skip:(-not $IsWindows -or [Security.Principal.WindowsIdentity]::GetCurrent().IsSystem) {
            $p = $script:pushoverDecl
            $p | Should -Not -BeNullOrEmpty
            & $p.VerifyScript $p | Should -BeFalse

            & $p.CustomInstallScript $p
            & $p.CustomInstallScript $p   # twice-runnable

            & $p.VerifyScript $p | Should -BeTrue
            $shell = New-Object -ComObject WScript.Shell
            $link = $shell.CreateShortcut($script:lnk)
            $link.TargetPath | Should -Match '\\msedge\.exe$'
            $link.Arguments  | Should -Be '--app=https://client.pushover.net/'
            $null = [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
            @(Get-ChildItem -LiteralPath (Split-Path $script:lnk) -Filter 'Pushover*.lnk').Count | Should -Be 1

            & $p.CustomUninstallScript $p
            & $p.VerifyScript $p | Should -BeFalse
            { & $p.CustomUninstallScript $p } | Should -Not -Throw
        }
    }
}
