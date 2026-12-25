#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# These writers read the whole PowerShell profile, change their own block and
# write the file back. The rest of the text is the owner's, so none of it may
# get lost (#734).

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1') -Force
    $script:module = Get-Module MarkMichaelis.ScoopBucket

    # 'caf\xE9' in Windows-1252, as Windows PowerShell saves it: not valid UTF-8.
    $script:ansiBytes = [Text.Encoding]::Latin1.GetBytes("# caf$([char]0xE9)`r`nSet-Alias ll Get-ChildItem`r`n")
    $script:completionBlock = "# ScoopBucket:CliCompletion:tool:BEGIN v1`r`n'x'`r`n# ScoopBucket:CliCompletion:tool:END`r`n"
}

Describe 'Set-ProfileBlock' -Tag 'Light', 'Module' {
    BeforeEach {
        $script:path = Join-Path $TestDrive "$([guid]::NewGuid())\profile.ps1"
        $script:set = { param($Version, $Body) & $script:module { param($p, $v, $b) Set-ProfileBlock -ProfilePath $p -Name 'Demo' -Version $v -Body $b } $script:path $Version $Body }
    }

    It 'creates the profile and its folder' {
        & $script:set 'v1' @('one', 'two') | Should -Be 'Written'
        [IO.File]::ReadAllText($script:path) | Should -BeExactly "# ScoopBucket:Demo:BEGIN v1`r`none`r`ntwo`r`n# ScoopBucket:Demo:END`r`n"
    }

    It 'replaces an earlier version in place, and a rerun changes nothing' {
        $null = & $script:set 'v1' @('one')
        [IO.File]::WriteAllText($script:path, "before`r`n" + [IO.File]::ReadAllText($script:path) + "after`r`n")
        & $script:set 'v2' @('new') | Should -Be 'Written'
        & $script:set 'v2' @('new') | Should -Be 'Unchanged'
        [IO.File]::ReadAllText($script:path) | Should -BeExactly "before`r`n# ScoopBucket:Demo:BEGIN v2`r`nnew`r`n# ScoopBucket:Demo:END`r`nafter`r`n"
    }

    It 'keeps <Name>' -ForEach @(
        @{ Name = 'UTF-8 with a BOM'; Encoding = [Text.UTF8Encoding]::new($true) }
        @{ Name = 'UTF-16'; Encoding = [Text.UnicodeEncoding]::new() }
    ) {
        $null = New-Item -ItemType Directory -Path (Split-Path $script:path)
        [IO.File]::WriteAllText($script:path, "# caf$([char]0xE9)`n", $Encoding)
        & $script:set 'v1' @('one') | Should -Be 'Written'
        $bytes = [IO.File]::ReadAllBytes($script:path)
        $preamble = $Encoding.GetPreamble()
        $bytes[0..($preamble.Length - 1)] | Should -Be $preamble
        $Encoding.GetString($bytes, $preamble.Length, $bytes.Length - $preamble.Length) |
            Should -BeExactly "# caf$([char]0xE9)`n`n# ScoopBucket:Demo:BEGIN v1`none`n# ScoopBucket:Demo:END`n"
    }

    It 'leaves a profile with a BEGIN marker and no END alone' {
        $null = New-Item -ItemType Directory -Path (Split-Path $script:path)
        [IO.File]::WriteAllText($script:path, "# ScoopBucket:Demo:BEGIN v1`r`nmine`r`n")
        & $script:set 'v2' @('new') | Should -Be 'Unbalanced'
        [IO.File]::ReadAllText($script:path) | Should -BeExactly "# ScoopBucket:Demo:BEGIN v1`r`nmine`r`n"
    }
}

Describe 'A profile that is not UTF-8 text' -Tag 'Light', 'Module' {
    It 'is refused when it starts with a UTF-8 BOM too' {
        $path = Join-Path $TestDrive 'bom.ps1'
        [byte[]]$before = 0xEF, 0xBB, 0xBF + $script:ansiBytes
        [IO.File]::WriteAllBytes($path, $before)

        { & $script:module { param($p) Set-ProfileBlock -ProfilePath $p -Name 'Demo' -Body 'one' } $path } | Should -Throw '*not UTF-8*'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($path)) | Should -BeExactly ([Convert]::ToHexString($before))
    }

    It '<Writer> refuses it, and leaves every byte as it was' -ForEach @(
        @{ Writer = 'Set-ProfileBlock'; Write = { param($p) Set-ProfileBlock -ProfilePath $p -Name 'Demo' -Body 'one' } }
        @{ Writer = 'Register-PackageCompletion'; Write = { param($p) Register-PackageCompletion -Cli 'newtool' -PreCapturedNative "'x'" -ProfilePath $p -SidecarDirectory (Split-Path $p) } }
        @{ Writer = 'Remove-PackageCompletionBlock'; Write = { param($p) Remove-PackageCompletionBlock -Cli 'tool' -ProfilePath $p -SidecarDirectory (Split-Path $p) } }
        @{ Writer = 'Register-CliCompletion'; Write = { param($p) Register-CliCompletion -Cli 'newtool' -NativeCommand { "'x'" } -ProfilePath $p -SidecarDirectory (Split-Path $p) } }
    ) {
        $path = Join-Path $TestDrive "$Writer.ps1"
        [byte[]]$before = $script:ansiBytes + [Text.Encoding]::ASCII.GetBytes($script:completionBlock)
        [IO.File]::WriteAllBytes($path, $before)

        { & $script:module $Write $path } | Should -Throw '*not UTF-8*'
        [Convert]::ToHexString([IO.File]::ReadAllBytes($path)) | Should -BeExactly ([Convert]::ToHexString($before))
    }
}
