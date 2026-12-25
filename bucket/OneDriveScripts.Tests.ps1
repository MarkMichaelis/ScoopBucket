#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The two OneDrive maintenance scripts: one deletes links, and the other says
# whether a folder move is safe (#734). Every path is under TestDrive.

Describe 'Reset-OneDriveModuleJunction.ps1' -Tag 'Light' {
    BeforeAll {
        $script:reset = Join-Path $PSScriptRoot '../scripts/Reset-OneDriveModuleJunction.ps1'
        # Only Windows has junctions.
        $script:linkType = $IsWindows ? 'Junction' : 'SymbolicLink'
    }

    BeforeEach {
        $script:base = Join-Path $TestDrive ([guid]::NewGuid())
        $script:modules = Join-Path $script:base 'Modules'
        $script:repoModule = Join-Path $script:base 'repo/module'
        $script:live = Join-Path $script:base 'live'
        $gone = Join-Path $script:base 'gone'
        $script:modules, (Join-Path $script:base 'repo/.git'), $script:repoModule, $script:live, $gone, (Join-Path $script:modules 'Real') |
            ForEach-Object { $null = New-Item -ItemType Directory -Path $_ -Force }
        Set-Content (Join-Path $script:repoModule 'keep.txt') 'keep'
        Set-Content (Join-Path $script:live 'keep.txt') 'keep'
        $null = New-Item -ItemType $script:linkType -Path (Join-Path $script:modules 'ToRepo') -Target $script:repoModule
        $null = New-Item -ItemType $script:linkType -Path (Join-Path $script:modules 'ToLive') -Target $script:live
        $null = New-Item -ItemType $script:linkType -Path (Join-Path $script:modules 'Dangling') -Target $gone
        Remove-Item $gone
        $script:left = { @(Get-ChildItem $script:modules -Force).Name | Sort-Object }
    }

    It 'removes links to a repository and links to nothing, and never what a link points to' -Skip:(-not $IsWindows) {
        $rows = & $script:reset -Path $script:modules -Confirm:$false -WarningAction SilentlyContinue 6>$null
        & $script:left | Should -Be 'Real', 'ToLive'
        ($rows | Sort-Object Path).Action | Should -Be 'Removed', 'Skipped', 'Removed'
        Join-Path $script:repoModule 'keep.txt' | Should -Exist
    }

    It 'removes a link to another live folder only with -All, and keeps the folder' -Skip:(-not $IsWindows) {
        $null = & $script:reset -Path $script:modules -All -Confirm:$false 6>$null
        & $script:left | Should -Be 'Real'
        Join-Path $script:live 'keep.txt' | Should -Exist
    }

    It 'removes nothing with <Name>' -ForEach @(
        @{ Name = '-ListOnly'; Switch = @{ ListOnly = $true }; Action = 'Listed' }
        @{ Name = '-WhatIf'; Switch = @{ WhatIf = $true }; Action = 'WouldRemove' }
    ) {
        $rows = & $script:reset -Path $script:modules @Switch -WarningAction SilentlyContinue 6>$null
        & $script:left | Should -Be 'Dangling', 'Real', 'ToLive', 'ToRepo'
        ($rows | Where-Object Path -Like '*ToRepo').Action | Should -Be $Action
    }

    It 'follows a relative link from the folder it is in, so it does not take a live target for a missing one' {
        $link = Join-Path $script:modules 'Relative'
        try { $null = [IO.Directory]::CreateSymbolicLink($link, (Join-Path '..' 'live')) }
        catch { Set-ItResult -Skipped -Because 'this account may not create symbolic links'; return }
        $rows = & $script:reset -Path $script:modules -Confirm:$false -WarningAction SilentlyContinue 6>$null
        ($rows | Where-Object Path -Like '*Relative').Action | Should -Be 'Skipped'
        & $script:left | Should -Contain 'Relative'
    }
}

Describe 'Test-OneDriveMoveBlockers.ps1' -Tag 'Light' {
    BeforeAll {
        $script:blockers = Join-Path $PSScriptRoot '../scripts/Test-OneDriveMoveBlockers.ps1'
        # Stands in for Sysinternals handle: lists the open files whose path
        # holds its last argument.
        Set-Content (Join-Path $TestDrive 'handle.ps1') @'
$folder = $args[-1]
$open = @(
    'WINWORD.EXE         pid: 11     type: File           1A4: C:\Users\me\OneDrive\report.docx'
    'Adobe Desktop Service.exe pid: 12     type: File           1A8: C:\Users\me\OneDrive\art.psd'
    'OneDrive.exe        pid: 13     type: File           1AC: C:\Users\me\OneDrive\sync.db'
    'notepad.exe         pid: 14     type: File           1B0: C:\Users\me\OneDriveOld\note.txt'
    'EXCEL.EXE           pid: 15     type: File           1B4: D:\Work\OneDrive - Contoso\sheet.xlsx'
    'cmd.exe             pid: 16     type: File           1B8: C:\Users\me\OneDrive'
)
$open | Where-Object { $_.IndexOf($folder, [StringComparison]::OrdinalIgnoreCase) -ge 0 }
'@
        Mock Get-Command { [pscustomobject]@{ Source = Join-Path $TestDrive 'handle.ps1' } } -ParameterFilter { $Name -contains 'handle.exe' }
    }

    It 'names each program with an open file under the folder, but not OneDrive itself or a folder with a similar name' {
        (& $script:blockers -Root 'C:\Users\me\OneDrive' 6>$null).Id | Should -Be 11, 12, 16
    }

    It 'includes OneDrive itself on request' {
        (& $script:blockers -Root 'C:\Users\me\OneDrive' -IncludeOneDriveProcesses 6>$null).Id | Should -Contain 13
    }

    It 'checks every folder it is given, not only the shortest one' {
        (& $script:blockers -Root 'C:\Users\me\OneDrive', 'D:\Work\OneDrive - Contoso' 6>$null).Id | Should -Be 11, 12, 16, 15
    }

    It 'returns nothing when no program has a file open there' {
        & $script:blockers -Root 'C:\Users\me\Other' 6>$null | Should -BeNullOrEmpty
    }

    It 'fails when handle is not installed, instead of reporting all clear' {
        Mock Get-Command { } -ParameterFilter { $Name -contains 'handle.exe' }
        { & $script:blockers -Root 'C:\Users\me\OneDrive' 6>$null } | Should -Throw "*'handle' not found*"
    }
}
