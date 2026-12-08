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

    It '<Name> depends on Chocolatey because it still runs choco' -ForEach @(
        Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.json' -File -Recurse |
            Where-Object Name -ne 'Chocolatey.json' |
            ForEach-Object {
                $json = Get-Content -Raw -LiteralPath $_.FullName | ConvertFrom-Json -ErrorAction SilentlyContinue
                if ((@($json.installer.script) + @($json.pre_install) + @($json.post_install)) -match '\bchoco(\.exe)?\s') {
                    @{ Name = $_.BaseName; Depends = @($json.depends) }
                }
            }
    ) {
        $Depends | Should -Contain 'Chocolatey'
    }

    It 'GeoSetter runs the vendor installer silently and can uninstall it' {
        $json = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'client\GeoSetter.json') | ConvertFrom-Json
        $json.url | Should -Match 'geosetter_setup\.exe$'
        $json.installer.args | Should -Match '/VERYSILENT'
        ($json.uninstaller.script -join "`n") | Should -Match 'unins000\.exe'
    }
}
