#requires -Version 7.0
# ----------------------------------------------------------------------------
# Part C behavior tests (Pester v5, Light): Register-BucketModule.ps1 is the
# opt-in, per-machine helper that makes the bare `Install-Package <x>` wrapper
# resolve to OUR module. "Installing the module" is two idempotent steps:
#   1. a junction <scoopRoot>\modules\MarkMichaelis.ScoopBucket -> the module
#      source (bucket clone, an explicit path, or the local repo checkout);
#   2. exactly one import of that junction, by path, in $PROFILE (#638).
# Every case runs against TestDrive via the -ScoopRoot/-ProfilePath/-ModulePath
# seams, so the host machine is never touched. See #390 (Part C).
# ----------------------------------------------------------------------------

Set-StrictMode -Version Latest

Describe 'Register-BucketModule' -Tag 'Light', 'Admin' {

    BeforeAll {
        # bucket\admin -> bucket -> repo root
        $script:Script = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) 'Register-BucketModule.ps1'

        function New-FakeModuleSource {
            param([Parameter(Mandatory)][string]$Path, [string]$Marker = ([guid]::NewGuid().ToString('N')))
            New-Item -ItemType Directory -Force -Path $Path | Out-Null
            # ScriptsToProcess defines a class in the importer's scope, as the
            # real manifest does for [Package] / [PackageResult] (#642).
            Set-Content -LiteralPath (Join-Path $Path 'Types.ps1') -Value 'class FakeScoopBucketResult { }' -Encoding utf8
            Set-Content -LiteralPath (Join-Path $Path 'MarkMichaelis.ScoopBucket.psd1') -Value "@{ ModuleVersion = '9.9.9'; ScriptsToProcess = @('Types.ps1') }" -Encoding utf8
            Set-Content -LiteralPath (Join-Path $Path 'marker.txt') -Value $Marker -Encoding utf8
            return [pscustomobject]@{ Path = $Path; Marker = $Marker }
        }
        function Get-ImportLineCount {
            param([string]$ProfilePath)
            if (-not (Test-Path -LiteralPath $ProfilePath)) { return 0 }
            # By name (before #638) or by the junction's path (#638).
            @(Get-Content -LiteralPath $ProfilePath | Where-Object { $_ -match '^\s*[^#\s]' -and $_ -match 'Import-Module' -and $_ -match 'MarkMichaelis\.ScoopBucket' }).Count
        }
        function Test-IsJunction {
            param([string]$Path)
            $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
            return [bool]($item -and $item.Attributes.HasFlag([System.IO.FileAttributes]::ReparsePoint))
        }
        function Read-ThroughLink {
            param([string]$LinkDir)
            $p = Join-Path $LinkDir 'marker.txt'
            if (Test-Path -LiteralPath $p) { return (Get-Content -Raw -LiteralPath $p).Trim() }
            return ''
        }
    }

    Context 'installing from an explicit -ModulePath' {
        BeforeEach {
            $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:Scoop = Join-Path $script:Root 'scoop'
            $script:Src = New-FakeModuleSource -Path (Join-Path $script:Root 'src\MarkMichaelis.ScoopBucket')
            $script:Prof = Join-Path $script:Root 'profile\Microsoft.PowerShell_profile.ps1'
            $script:Link = Join-Path $script:Scoop 'modules\MarkMichaelis.ScoopBucket'
        }

        It 'creates a junction under <scoopRoot>\modules pointing at the module source' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            Test-IsJunction -Path $script:Link | Should -BeTrue
            Read-ThroughLink -LinkDir $script:Link | Should -Be $script:Src.Marker
        }

        It 'adds exactly one Import-Module line to the profile' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 1
        }

        It 'rewrites a profile saved as UTF-16 to a single consistent UTF-8 encoding' {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:Prof) | Out-Null
            Set-Content -LiteralPath $script:Prof -Value '# pre-existing profile line' -Encoding unicode
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 1
            # The original line must survive intact (not mojibake from a mixed-encoding append).
            (Get-Content -Raw -LiteralPath $script:Prof) | Should -Match 'pre-existing profile line'
            # The whole file must be rewritten as UTF-8, never left as UTF-16 (BOM 0xFF 0xFE),
            # so the profile never ends up with a mixed/inconsistent encoding.
            $bytes = [System.IO.File]::ReadAllBytes($script:Prof)
            ($bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) | Should -BeFalse -Because 'the profile should be normalized to UTF-8, not left as UTF-16'
        }

        It 'is idempotent: a second run keeps one junction and one Import-Module line' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            Test-IsJunction -Path $script:Link | Should -BeTrue
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 1
        }

        It '-WhatIf makes no changes' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof -WhatIf
            Test-Path -LiteralPath $script:Link | Should -BeFalse
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 0
        }

        It '-Remove deletes the junction and strips the Import-Module line (leaving the source intact)' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            & $script:Script -ScoopRoot $script:Scoop -ProfilePath $script:Prof -Remove
            Test-Path -LiteralPath $script:Link | Should -BeFalse
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 0
            # -Remove must delete only the link, never the real module source.
            Test-Path -LiteralPath (Join-Path $script:Src.Path 'MarkMichaelis.ScoopBucket.psd1') | Should -BeTrue
        }

        It '-Remove deletes a junction that carries the ReadOnly attribute (some hosts set it)' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            # New-Item -ItemType Junction sets ReadOnly on some hosts; simulate that so a
            # plain (Get-Item).Delete() would fail with Access denied. See PR #391 review.
            $item = Get-Item -LiteralPath $script:Link -Force
            $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::ReadOnly
            & $script:Script -ScoopRoot $script:Scoop -ProfilePath $script:Prof -Remove
            Test-Path -LiteralPath $script:Link | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $script:Src.Path 'MarkMichaelis.ScoopBucket.psd1') | Should -BeTrue
        }

        It 're-points a stale ReadOnly junction to a new source without following the reparse point' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            $item = Get-Item -LiteralPath $script:Link -Force
            $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::ReadOnly
            $src2 = New-FakeModuleSource -Path (Join-Path $script:Root 'src2\MarkMichaelis.ScoopBucket')
            & $script:Script -ModulePath $src2.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            Test-IsJunction -Path $script:Link | Should -BeTrue
            Read-ThroughLink -LinkDir $script:Link | Should -Be $src2.Marker
            # The old source must remain intact -- the delete must not follow the link.
            Test-Path -LiteralPath (Join-Path $script:Src.Path 'MarkMichaelis.ScoopBucket.psd1') | Should -BeTrue
        }

        It 'rejects a -ModulePath that points at a file rather than a directory' {
            $filePath = Join-Path $script:Root 'notadir.txt'
            New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
            Set-Content -LiteralPath $filePath -Value 'x' -Encoding utf8
            { & $script:Script -ModulePath $filePath -ScoopRoot $script:Scoop -ProfilePath $script:Prof } | Should -Throw -ExpectedMessage '*ModulePath not found or not a directory*'
            Test-Path -LiteralPath $script:Link | Should -BeFalse
        }
    }

    Context 'the profile import works without <scoopRoot>\modules on PSModulePath (#638)' {
        BeforeAll {
            # Runs the profile in a fresh shell whose PSModulePath does not
            # name <scoopRoot>\modules, as on a PC where scoop never installed
            # a psmodule app. Returns the loaded version and any errors.
            function Invoke-ProfileInFreshShell {
                $pwsh = (Get-Process -Id $PID).Path
                # errors= before type=: a missing type adds to $Error.
                $code = ". '$($script:Prof -replace "'", "''")'; " +
                    "'version=' + [string](Get-Module MarkMichaelis.ScoopBucket).Version; " +
                    "'errors=' + `$Error.Count; " +
                    "'type=' + [bool]`$(try { Invoke-Expression '[FakeScoopBucketResult]' } catch { `$null })"
                & $pwsh -NoProfile -NonInteractive -Command $code 2>&1 | ForEach-Object { "$_" }
            }
        }

        BeforeEach {
            $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:Scoop = Join-Path $script:Root 'scoop'
            $script:Src = New-FakeModuleSource -Path (Join-Path $script:Root 'src\MarkMichaelis.ScoopBucket')
            $script:Prof = Join-Path $script:Root 'profile\profile.ps1'
            $script:Link = Join-Path $script:Scoop 'modules\MarkMichaelis.ScoopBucket'
        }

        It 'loads the module from the profile in a shell that cannot find it by name' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            $out = Invoke-ProfileInFreshShell
            $out | Should -Contain 'version=9.9.9'
            $out | Should -Contain 'errors=0'
            $out | Should -Contain 'type=True'
        }

        It 'repairs an existing bare-name import block in place' {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:Prof) | Out-Null
            $old = "# before`n# MarkMichaelis.ScoopBucket:RegisterBucketModule:BEGIN`nImport-Module MarkMichaelis.ScoopBucket`n# MarkMichaelis.ScoopBucket:RegisterBucketModule:END`n# after"
            Set-Content -LiteralPath $script:Prof -Value $old -Encoding utf8
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            $text = Get-Content -Raw -LiteralPath $script:Prof
            $text | Should -Not -Match '(?m)^Import-Module MarkMichaelis\.ScoopBucket\s*$'
            $text | Should -Match '(?s)# before.*BEGIN.*END.*# after'
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 1
            Invoke-ProfileInFreshShell | Should -Contain 'version=9.9.9'
        }

        It 'leaves the profile untouched on a second run' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            $before = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:Prof))
            $stamp = (Get-Item -LiteralPath $script:Prof).LastWriteTimeUtc
            Start-Sleep -Milliseconds 50
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            (Get-Item -LiteralPath $script:Prof).LastWriteTimeUtc | Should -Be $stamp
            [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:Prof)) | Should -Be $before
        }

        It '-WhatIf leaves an old bare-name block as it is' {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:Prof) | Out-Null
            $old = "# MarkMichaelis.ScoopBucket:RegisterBucketModule:BEGIN`nImport-Module MarkMichaelis.ScoopBucket`n# MarkMichaelis.ScoopBucket:RegisterBucketModule:END"
            Set-Content -LiteralPath $script:Prof -Value $old -Encoding utf8
            $before = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:Prof))
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof -WhatIf
            [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($script:Prof)) | Should -Be $before
        }

        It 'keeps the user''s lines after an orphaned BEGIN marker' {
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:Prof) | Out-Null
            Set-Content -LiteralPath $script:Prof -Value "# MarkMichaelis.ScoopBucket:RegisterBucketModule:BEGIN`n# keep me" -Encoding utf8
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            Get-Content -Raw -LiteralPath $script:Prof | Should -Match '# keep me'
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 1
            & $script:Script -ScoopRoot $script:Scoop -ProfilePath $script:Prof -Remove
            Get-Content -Raw -LiteralPath $script:Prof | Should -Match '# keep me'
            Get-ImportLineCount -ProfilePath $script:Prof | Should -Be 0
        }

        It 'writes a full path for a relative -ScoopRoot, resolved against the current location' {
            New-Item -ItemType Directory -Force -Path $script:Root | Out-Null
            Push-Location $script:Root
            try {
                & $script:Script -ModulePath $script:Src.Path -ScoopRoot '.\scoop' -ProfilePath $script:Prof
            } finally {
                Pop-Location
            }
            Test-IsJunction -Path $script:Link | Should -BeTrue
            Get-Content -Raw -LiteralPath $script:Prof | Should -Match ([regex]::Escape("'$script:Link'"))
            Invoke-ProfileInFreshShell | Should -Contain 'version=9.9.9'
        }

        It 'looks the scoop root up when the profile runs, for the default root' {
            $saved = $env:SCOOP
            try {
                $env:SCOOP = $script:Scoop
                & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
                Get-Content -Raw -LiteralPath $script:Prof | Should -Not -Match ([regex]::Escape($script:Scoop))
                # Without $env:SCOOP the line falls back to scoop's default root.
                Get-Content -Raw -LiteralPath $script:Prof | Should -Match ([regex]::Escape("Join-Path `$HOME 'scoop'"))
                # The child shell inherits $env:SCOOP, as a new window would.
                $out = Invoke-ProfileInFreshShell
                $out | Should -Contain 'version=9.9.9'
                $out | Should -Contain 'errors=0'
                # The module's classes reach the session, as Install-Package needs (#642).
                $out | Should -Contain 'type=True'
                # Another PC sharing this profile keeps scoop somewhere else.
                $other = Join-Path $script:Root 'other-scoop'
                $src2 = New-FakeModuleSource -Path (Join-Path $script:Root 'src2\MarkMichaelis.ScoopBucket')
                (Get-Content -Raw -LiteralPath (Join-Path $src2.Path 'MarkMichaelis.ScoopBucket.psd1')) -replace '9\.9\.9', '8.8.8' |
                    Set-Content -LiteralPath (Join-Path $src2.Path 'MarkMichaelis.ScoopBucket.psd1') -Encoding utf8
                New-Item -ItemType Directory -Force -Path (Join-Path $other 'modules') | Out-Null
                New-Item -ItemType Junction -Path (Join-Path $other 'modules\MarkMichaelis.ScoopBucket') -Value $src2.Path | Out-Null
                $env:SCOOP = $other
                Invoke-ProfileInFreshShell | Should -Contain 'version=8.8.8'
            } finally {
                $env:SCOOP = $saved
            }
        }

        It 'keeps a synced profile quiet on a PC without the module' {
            & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof
            # The profile synced to a PC where the junction does not exist.
            $item = Get-Item -LiteralPath $script:Link -Force
            $item.Attributes = $item.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
            [System.IO.Directory]::Delete($script:Link, $false)
            $out = Invoke-ProfileInFreshShell
            $out | Should -Contain 'errors=0'
            $out | Should -Contain 'version='
        }
    }

    Context 'when a non-junction path already occupies the link location' {
        BeforeEach {
            $script:Root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $script:Scoop = Join-Path $script:Root 'scoop'
            $script:Src = New-FakeModuleSource -Path (Join-Path $script:Root 'src\MarkMichaelis.ScoopBucket')
            $script:Prof = Join-Path $script:Root 'profile\Microsoft.PowerShell_profile.ps1'
            $script:Link = Join-Path $script:Scoop 'modules\MarkMichaelis.ScoopBucket'
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $script:Link) | Out-Null
        }

        It 'refuses to replace a real directory at the link path and leaves it intact' {
            New-Item -ItemType Directory -Force -Path $script:Link | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Link 'keep.txt') -Value 'precious' -Encoding utf8
            { & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof } | Should -Throw
            Test-IsJunction -Path $script:Link | Should -BeFalse
            Test-Path -LiteralPath (Join-Path $script:Link 'keep.txt') | Should -BeTrue
        }

        It 'refuses to replace a plain file at the link path (the guard is not directory-specific)' {
            Set-Content -LiteralPath $script:Link -Value 'not a junction' -Encoding utf8
            { & $script:Script -ModulePath $script:Src.Path -ScoopRoot $script:Scoop -ProfilePath $script:Prof } | Should -Throw
            (Get-Item -LiteralPath $script:Link -Force).PSIsContainer | Should -BeFalse
            (Get-Content -Raw -LiteralPath $script:Link).Trim() | Should -Be 'not a junction'
        }

        It '-Remove leaves a non-junction directory in place and does not throw' {
            New-Item -ItemType Directory -Force -Path $script:Link | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Link 'keep.txt') -Value 'precious' -Encoding utf8
            { & $script:Script -ScoopRoot $script:Scoop -ProfilePath $script:Prof -Remove -WarningAction SilentlyContinue } | Should -Not -Throw
            Test-Path -LiteralPath (Join-Path $script:Link 'keep.txt') | Should -BeTrue
        }
    }

    Context 'discovering the module in the scoop bucket clone' {
        It 'junctions to <scoopRoot>\buckets\*\module\MarkMichaelis.ScoopBucket when no source is given' {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $scoop = Join-Path $root 'scoop'
            $clone = New-FakeModuleSource -Path (Join-Path $scoop 'buckets\MarkMichaelis\module\MarkMichaelis.ScoopBucket')
            $prof = Join-Path $root 'profile.ps1'
            $link = Join-Path $scoop 'modules\MarkMichaelis.ScoopBucket'
            & $script:Script -ScoopRoot $scoop -ProfilePath $prof
            Test-IsJunction -Path $link | Should -BeTrue
            Read-ThroughLink -LinkDir $link | Should -Be $clone.Marker
        }
    }

    Context 'targeting the local repo checkout' {
        It '-FromLocalRepo junctions to the module dir beside the script' {
            $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            $scoop = Join-Path $root 'scoop'   # no bucket clone here
            $prof = Join-Path $root 'profile.ps1'
            $link = Join-Path $scoop 'modules\MarkMichaelis.ScoopBucket'
            & $script:Script -FromLocalRepo -ScoopRoot $scoop -ProfilePath $prof
            Test-IsJunction -Path $link | Should -BeTrue
            # With no clone and no -ModulePath, the module can only be reached
            # via the repo checkout beside the script.
            Test-Path -LiteralPath (Join-Path $link 'MarkMichaelis.ScoopBucket.psd1') | Should -BeTrue
        }
    }

    Context 'the RegisterBucketModule manifest wires the script' {
        BeforeAll {
            $script:Manifest = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'RegisterBucketModule.json') | ConvertFrom-Json
        }
        It 'url points at the repo-root Register-BucketModule.ps1' {
            $script:Manifest.url | Should -Be 'https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/Register-BucketModule.ps1'
        }
        It 'installer runs the downloaded script' {
            ($script:Manifest.installer.script -join "`n") | Should -Match 'Register-BucketModule\.ps1'
        }
        It 'uninstaller reverses with -Remove' {
            ($script:Manifest.uninstaller.script -join "`n") | Should -Match '-Remove'
        }
    }
}
