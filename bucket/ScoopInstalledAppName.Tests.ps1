#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# `scoop list` prints a table whose column widths PowerShell fixes from the
# rows that arrive in the first fraction of a second. On a busy PC the later,
# longer names were printed cut, and those apps were read as not installed
# (#704). The stand-in for scoop below is slow in the same way.

BeforeAll {
    Import-Module (Join-Path (Split-Path -Parent $PSScriptRoot) 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket
    $script:LongName = 'VisualStudio2026Enterprise'
    $script:Long = [Package]@{ Name = 'Visual Studio'; Installer = 'scoop'; Id = "MarkMichaelis/$script:LongName" }

    # Scoop's own table layout for its app rows, so a printed table is cut
    # exactly as scoop's is.
    $format = Join-Path $TestDrive 'SlowScoop.Format.ps1xml'
    $columns = 'Name', 'Version', 'Source', 'Updated', 'Info' | ForEach-Object { "<TableColumnItem><PropertyName>$_</PropertyName></TableColumnItem>" }
    "<Configuration><ViewDefinitions><View><Name>SlowScoop</Name><ViewSelectedBy><TypeName>SlowScoopApps</TypeName></ViewSelectedBy><TableControl><TableRowEntries><TableRowEntry><TableColumnItems>$columns</TableColumnItems></TableRowEntry></TableRowEntries></TableControl></View></ViewDefinitions></Configuration>" |
        Set-Content -LiteralPath $format
    Update-FormatData -PrependPath $format

    $script:SlowScoop = {
        Write-Host 'Installed apps:'
        foreach ($name in '7zip', 'git', 'VisualStudio2026EnterpriseTools', $script:LongName) {
            if ($args.Count -gt 1 -and $name -notmatch $args[1]) { continue }
            [pscustomobject]@{ PSTypeName = 'SlowScoopApps'; Name = $name; Version = '1.0'; Source = 'MarkMichaelis'; Updated = [datetime]'2026-12-23'; Info = 'Global install' }
            Start-Sleep -Milliseconds 400
        }
    }
}

Describe 'Scoop apps with long names count as installed when scoop is slow (#704)' -Tag 'Light', 'Module' {
    BeforeEach {
        Mock -ModuleName MarkMichaelis.ScoopBucket scoop $script:SlowScoop
        Mock -ModuleName MarkMichaelis.ScoopBucket Invoke-ScoopCommand { $global:LASTEXITCODE = 0 }
    }

    It 'the stand-in is cut when printed, as the real one was' {
        $printed = & $script:SlowScoop 'list' 6>$null | Out-String -Width 120
        $printed | Should -Match '7zip'
        $printed | Should -Not -Match $script:LongName
    }

    It 'the package list shows the app installed' {
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PackageUpdateIndex { @{} }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-InstalledAppRow { }
        Mock -ModuleName MarkMichaelis.ScoopBucket Get-PickerSubItems { @() }
        $nodes = foreach ($id in $script:LongName, 'VisualStudio2026') {
            $package = [Package]@{ Name = $id; Installer = 'scoop'; Id = "MarkMichaelis/$id" }
            [pscustomobject]@{ Kind = 'Package'; Name = $id; Key = $id; Identity = "scoop|$id"; Package = $package; Bundle = 'T' }
        }
        $map = & $script:M { param($c) Get-InstalledPackageMap -Catalog $c } @{ Roots = @($nodes); Bundles = @{}; Order = @() }
        $map["scoop|$script:LongName"] | Should -BeTrue
        $map['scoop|VisualStudio2026'] | Should -BeFalse -Because 'part of a name is not the app'
    }

    It 'the presence check finds it, and only by its whole name' {
        (& $script:M { param($p) Get-PackagePresence -Package $p } $script:Long).Present | Should -BeTrue
        $part = [Package]@{ Name = 'Part'; Installer = 'scoop'; Id = 'MarkMichaelis/VisualStudio2026' }
        (& $script:M { param($p) Get-PackagePresence -Package $p } $part).Present | Should -BeFalse
    }

    It '<Command> acts on it' -ForEach @(
        @{ Command = 'Update-ScoopPackage'; State = 'Updated' }
        @{ Command = 'Uninstall-ScoopPackage'; State = 'Uninstalled' }
    ) {
        (& $script:M { param($c, $p) & $c -Package $p } $Command $script:Long 6>$null).State | Should -Be $State
    }
}
