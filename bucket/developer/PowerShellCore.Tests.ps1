#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# ----------------------------------------------------------------------------
# PowerShellCore install-source policy (#281).
#
# The Microsoft Store / MSIX build of PowerShell 7 installs into a sealed
# TrustedInstaller-owned WindowsApps directory whose AllUsersAllHosts profile
# can't be written even when elevated, breaking machine-wide completion
# registration. The bucket must therefore install the first-party signed MSI
# via the winget *default* source -- never `choco install powershell-core`
# (which let the Store build shadow it) and never the `msstore` source.
#
# Tagged 'Light' -- parses the manifest JSON only; no install side effects.
# ----------------------------------------------------------------------------

BeforeDiscovery {
    $script:ManifestPath = Join-Path $PSScriptRoot 'PowerShellCore.json'
}

Describe 'PowerShellCore install source policy' -Tag 'Light' {
    BeforeAll {
        $script:ManifestPath = Join-Path $PSScriptRoot 'PowerShellCore.json'
        $script:Manifest = Get-Content -Raw -LiteralPath $script:ManifestPath | ConvertFrom-Json
        $script:Script = ($script:Manifest.installer.script -join "`n")
    }

    It 'installs PowerShell from the winget default source' {
        $script:Script | Should -Match '(?i)winget\s+install\b' `
            -Because 'PowerShell must be installed as the first-party signed MSI via winget'
        $script:Script | Should -Match '(?i)--id\s+Microsoft\.PowerShell\b' `
            -Because 'the winget package id pins the official PowerShell package'
        $script:Script | Should -Match '(?i)--source\s+winget\b' `
            -Because 'the winget source serves the MSI; the msstore source serves the sealed MSIX'
    }

    It 'upgrades PowerShell on subsequent runs (winget install alone is a no-op when installed)' {
        # #339: scoop only re-runs the installer when the manifest version bumps,
        # and `winget install` on an installed package is a no-op. Without an
        # explicit `winget upgrade`, the manifest can ship a version bump and
        # still leave the underlying Microsoft.PowerShell package on an old
        # release. The installer must invoke `winget upgrade` for the same id.
        $script:Script | Should -Match '(?i)winget\s+upgrade\b[^\r\n]*--id\s+Microsoft\.PowerShell\b' `
            -Because 'winget install is idempotent; only winget upgrade moves an installed package to a newer version'
    }

    It 'installs and upgrades only to the 7.6 MSI line, since 7.7 ships no MSI (#622)' {
        $script:Script | Should -Match '\[regex\]::Escape\(\$series\)' `
            -Because 'the version filter must use the same release line as the pin; only 7.6 (LTS) still ships the MSI'
        $script:Script | Should -Match '(?i)winget\s+install\b[^;]*--version\s+\$pwshVersion\b[^;]*--installer-type\s+wix\b' `
            -Because 'the 7.6 manifest lists the MSIX too, so the install must ask for the MSI'
        $script:Script | Should -Match '(?i)winget\s+upgrade\b[^;]*--version\s+\$pwshVersion\b' `
            -Because 'a plain upgrade would move to the newest release, the MSIX-only 7.7'
    }

    It 'pins winget to 7.6.* so Update-Package (winget upgrade --all) keeps the MSI (#622)' {
        $script:Script | Should -Match '(?i)winget\s+pin\s+add\b[^;]*--id\s+Microsoft\.PowerShell\b[^;]*--version\s+"\$series\.\*"' `
            -Because 'without a gating pin, winget upgrade --all offers 7.7'
        $script:Script | Should -Match '\$series = ''7\.6''' -Because 'the pin and the version filter name the same release line'
    }

    It 'does not install PowerShell via choco (which let the Store build shadow the MSI)' {
        $script:Script | Should -Not -Match '(?i)choco\s+install\s+powershell-core' `
            -Because 'choco install powershell-core regressed to a Store-shadowed pwsh'
    }

    It 'never sources PowerShell from msstore' {
        $script:Script | Should -Not -Match '(?i)--source\s+msstore' `
            -Because 'msstore serves the sealed MSIX build with an unwritable AllUsers profile'
        $script:Script | Should -Not -Match '(?i)\bmsstore\b' `
            -Because 'msstore is the last-resort source and must not be used for PowerShell'
    }
}
