#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

<#
.SYNOPSIS
    Every item the picker shows has a one-line description (#645).

.DESCRIPTION
    Built from this bucket, not a fixture. The descriptions live in
    Private/PackageDescriptions.ps1, keyed by the name the picker shows; a
    bucket manifest's own "description" covers a name the table leaves out.
#>

BeforeAll {
    $repoRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repoRoot 'module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1') -Force
    $script:M = Get-Module MarkMichaelis.ScoopBucket
    $script:items = & $script:M {
        param($bucket)
        $catalog = Get-PackageCatalog -BucketPath $bucket
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        $found = [System.Collections.Generic.List[object]]::new()
        $walk = {
            param($n)
            if (-not $seen.Add($n.Key)) { return }
            if ($n.Kind -ne 'Group') { $found.Add($n) }
            foreach ($c in @(Get-PickerRowChildren -Node $n)) { & $walk $c }
        }
        foreach ($root in $catalog.Roots) { & $walk $root }
        , $found.ToArray()
    } $PSScriptRoot
    $script:table = & $script:M { $script:PackageDescriptions }
}

Describe 'Picker descriptions (#645)' -Tag 'Light', 'Module' {
    It 'gives every item a description' {
        $missing = @($script:items | Where-Object { -not $_.Description } | ForEach-Object Name | Sort-Object -Unique)
        $missing | Should -BeNullOrEmpty -Because 'each item needs a line in Private/PackageDescriptions.ps1 or a manifest description'
    }

    It 'has no description for a name the picker no longer shows' {
        $names = [System.Collections.Generic.HashSet[string]]::new([string[]]@($script:items | ForEach-Object Name))
        $stale = @($script:table.Keys | Where-Object { -not $names.Contains($_) } | Sort-Object)
        $stale | Should -BeNullOrEmpty -Because 'a renamed or removed item leaves its description behind'
    }

    It 'shows the table''s description ahead of a manifest''s own' {
        $node = $script:items | Where-Object Name -eq 'PowerShellCore' | Select-Object -First 1
        $node.Description | Should -Be $script:table['PowerShellCore']
    }

    It 'names only packages with companions in the companion group table (#695)' {
        $groups = & $script:M { $script:PickerCompanionGroups }
        $groups.Count | Should -BeGreaterThan 0
        foreach ($name in $groups.Keys) {
            @($script:items | Where-Object { $_.Name -eq $name -and @($_.Package.Companions).Count -gt 0 }) |
                Should -Not -BeNullOrEmpty -Because "'$name' is in the table, so it is a package with companions"
        }
    }

    It 'keeps each description to one short line' {
        $long = @($script:table.GetEnumerator() | Where-Object { $_.Value.Length -gt 120 -or $_.Value -match '\n' } | ForEach-Object Key)
        $long | Should -BeNullOrEmpty
    }
}
