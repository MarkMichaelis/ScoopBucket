#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Chocolatey is installed on demand, not by the bootstrap (#624).

.DESCRIPTION
    Static checks on the pieces the on-demand path relies on: the Chocolatey
    manifest must probe choco.exe (the module exports a `choco` wrapper
    FUNCTION that always resolves, #432) and keep #492's handling of a root
    that is off PATH or left over; and every manifest that still runs choco
    must depend on the Chocolatey manifest.
#>

Describe 'Chocolatey on demand (#624)' -Tag 'Light', 'Bucket' {
    BeforeAll {
        $script:chocoScript = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'developer\Chocolatey.ps1')
    }

    It 'Chocolatey.ps1 probes choco.exe, not the module''s choco function' {
        $script:chocoScript | Should -Match 'Get-Command choco\.exe -CommandType Application'
        $script:chocoScript | Should -Not -Match '\(Test-Command choco\)'
    }

    It 'Chocolatey.ps1 repairs PATH for an installed root instead of reinstalling (#492)' {
        $script:chocoScript | Should -Match 'Add-MachinePath -Path \$chocoBin'
    }

    It 'Chocolatey.ps1 moves a leftover root aside before installing (#492)' {
        $script:chocoScript | Should -Match 'Move-Item -LiteralPath \$chocoRoot'
    }

    # One test over every manifest, not one per choco manifest: since #636 no
    # manifest runs choco, and Pester 6 fails a file whose -ForEach list is
    # empty (#647). The rule still catches a choco manifest added later.
    It 'every manifest that still runs choco depends on Chocolatey' {
        $missing = @(
            Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.json' -File -Recurse |
                Where-Object Name -ne 'Chocolatey.json' |
                ForEach-Object {
                    $json = Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json -ErrorAction SilentlyContinue
                    if ((@($json.installer.script) + @($json.pre_install) + @($json.post_install)) -match '\bchoco(\.exe)?\s' -and
                        @($json.depends) -notcontains 'Chocolatey') { $_.BaseName }
                })
        $missing | Should -BeNullOrEmpty -Because 'a manifest that runs choco must depend on the Chocolatey manifest'
    }

    It 'GeoSetter runs the vendor installer silently and can uninstall it' {
        $json = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'client\GeoSetter.json') | ConvertFrom-Json
        $json.url | Should -Match 'geosetter_setup\.exe$'
        $json.installer.args | Should -Match '/VERYSILENT'
        ($json.uninstaller.script -join "`n") | Should -Match 'unins000\.exe'
    }
}

Describe 'Visual Studio 2026 and PowerShell Preview install without Chocolatey (#636)' -Tag 'Light', 'Bucket' {
    BeforeAll {
        $read = { param($rel) Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot $rel) | ConvertFrom-Json }
        $script:vs = & $read 'developer\VisualStudio2026Enterprise.json'
        $script:vsScript = $script:vs.installer.script -join "`n"
        $script:preview = & $read 'developer\PowerShellCorePreview.json'
        $script:previewScript = $script:preview.installer.script -join "`n"
    }

    It 'Visual Studio installs from winget Microsoft.VisualStudio.Enterprise' {
        $script:vsScript | Should -Not -Match '\bchoco\b'
        $script:vsScript | Should -Match 'winget install --id Microsoft\.VisualStudio\.Enterprise -e --source winget'
        @($script:vs.depends) | Should -Not -Contain 'Chocolatey'
    }

    It 'Visual Studio keeps every workload the choco install added' {
        foreach ($w in 'Azure', 'Data', 'DataScience', 'ManagedDesktop', 'NativeCrossPlat', 'NativeDesktop',
                       'NetCrossPlat', 'NetWeb', 'Node', 'Office', 'Python', 'VisualStudioExtension', 'Universal') {
            $script:vsScript | Should -Match "--add Microsoft\.VisualStudio\.Workload\.$w\b"
        }
        $script:vsScript | Should -Match '--override "--wait --quiet --norestart --includeRecommended '
    }

    It 'Visual Studio checks vswhere for VS 2026 Enterprise before installing (twice-runnable)' {
        $script:vsScript | Should -Match "-products Microsoft\.VisualStudio\.Product\.Enterprise -version '\[18\.0,19\.0\)'"
        $script:vsScript | Should -Match 'if \(\$existing\)'
    }

    It 'Visual Studio finds vswhere in the Visual Studio Installer folder, not Chocolatey' {
        $script:vsScript | Should -Not -Match 'chocolatey'
        $script:vsScript | Should -Match 'Microsoft Visual Studio\\\\Installer\\\\vswhere\.exe|Microsoft Visual Studio\\Installer\\vswhere\.exe'
    }

    It 'PowerShell Preview installs from winget, per user (MSIX has no machine scope)' {
        $script:previewScript | Should -Not -Match '\bchoco\b'
        $script:previewScript | Should -Match 'winget install --id Microsoft\.PowerShell\.Preview -e --source winget'
        $script:previewScript | Should -Not -Match '--scope machine'
        @($script:preview.depends) | Should -Not -Contain 'Chocolatey'
    }

    It 'PowerShell Preview upgrades on later runs' {
        $script:previewScript | Should -Match 'winget upgrade --id Microsoft\.PowerShell\.Preview'
    }

    It 'leaves Chocolatey to Microsoft 365 Apps only: no manifest runs choco except Chocolatey.json' {
        $runners = Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.json' -File -Recurse |
            Where-Object Name -ne 'Chocolatey.json' |
            Where-Object {
                $json = Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json -ErrorAction SilentlyContinue
                (@($json.installer.script) + @($json.pre_install) + @($json.post_install)) -match '\bchoco(\.exe)?\s'
            }
        @($runners).Name | Should -BeNullOrEmpty
    }
}

Describe 'Review follow-ups for #636' -Tag 'Light', 'Bucket' {
    BeforeAll {
        $script:previewScript = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'developer\PowerShellCorePreview.json') | ConvertFrom-Json).installer.script -join "`n"
        $script:vsScript = (Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'developer\VisualStudio2026Enterprise.json') | ConvertFrom-Json).installer.script -join "`n"
    }

    It 'PowerShell Preview chooses upgrade vs install from the MSIX, so a choco MSI still gets the MSIX' {
        # winget list would match a choco-installed Preview MSI and take the
        # upgrade path, which never installs the MSIX. The script is one line,
        # so it cannot carry this reason as a # comment.
        $script:previewScript | Should -Match "\`$listed = Get-AppxPackage -Name 'Microsoft\.PowerShellPreview\*'"
        $script:previewScript | Should -Not -Match 'winget list'
        $script:previewScript | Should -Not -Match '^\s*#' -Because 'a leading # comments out the whole one-line script'
    }

    It 'PowerShell Preview fails loudly when an upgrade fails' {
        $script:previewScript | Should -Match 'throw "winget upgrade Microsoft\.PowerShell\.Preview failed'
    }

    It 'Visual Studio upgrades an existing VS 2026 Enterprise instead of reinstalling it' {
        $script:vsScript | Should -Match 'if \(\$existing\) \{[^}]*winget upgrade --id Microsoft\.VisualStudio\.Enterprise'
    }
}
