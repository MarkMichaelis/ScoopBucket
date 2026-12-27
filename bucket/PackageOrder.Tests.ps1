#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Pester tests for the internal Resolve-PackageOrder helper in the
# MarkMichaelis.ScoopBucket module: validation of DependsOn references,
# transitive closure when filtering by -Name, -Skip handling, topological
# sort, cycle detection.

BeforeAll {
    $script:moduleRoot = Resolve-Path (Join-Path $PSScriptRoot '..\module\MarkMichaelis.ScoopBucket')
    $script:classPath  = Join-Path $script:moduleRoot 'Classes\Package.ps1'
    $script:resolvePath = Join-Path $script:moduleRoot 'Private\Resolve-PackageOrder.ps1'

    # Resolve-PackageOrder is private, so we dot-source it directly rather
    # than going through Import-Module. The class must be loaded first.
    . $script:classPath
    . $script:resolvePath

    function New-Pkg {
        param([string]$Name, [string[]]$DependsOn = @(), [string[]]$Companions = @())
        [Package]@{
            Name = $Name
            Installer = 'scoop'
            Id = "main/$Name"
            DependsOn = $DependsOn
            Companions = $Companions
        }
    }
}

Describe 'Resolve-PackageOrder — happy paths' -Tag 'Light', 'Module' {
    It 'returns packages in declaration order when there are no deps' {
        $pkgs = @(
            (New-Pkg 'a'),
            (New-Pkg 'b'),
            (New-Pkg 'c')
        )
        $result = Resolve-PackageOrder -Packages $pkgs
        ($result | ForEach-Object Name) -join ',' | Should -Be 'a,b,c'
    }

    It 'orders dependencies before dependents' {
        $pkgs = @(
            (New-Pkg 'cli' -DependsOn 'core'),
            (New-Pkg 'core')
        )
        $result = Resolve-PackageOrder -Packages $pkgs
        ($result | ForEach-Object Name) -join ',' | Should -Be 'core,cli'
    }

    It 'puts a companion that also has its own prerequisite after both (#760)' {
        $pkgs = @(
            (New-Pkg 'owner' -Companions 'extra', 'module'),
            (New-Pkg 'extra' -DependsOn 'module'),
            (New-Pkg 'module')
        )
        foreach ($result in (Resolve-PackageOrder -Packages $pkgs), (Resolve-PackageOrder -Packages $pkgs -Name 'owner')) {
            ($result | ForEach-Object Name) -join ',' | Should -Be 'owner,module,extra'
        }
    }

    It 'handles deep dependency chains' {
        $pkgs = @(
            (New-Pkg 'd' -DependsOn 'c'),
            (New-Pkg 'a'),
            (New-Pkg 'c' -DependsOn 'b'),
            (New-Pkg 'b' -DependsOn 'a')
        )
        $result = Resolve-PackageOrder -Packages $pkgs
        ($result | ForEach-Object Name) -join ',' | Should -Be 'a,b,c,d'
    }
}

Describe 'Resolve-PackageOrder — -Name filter' -Tag 'Light', 'Module' {
    It 'includes only the requested package and its transitive deps' {
        $pkgs = @(
            (New-Pkg 'bitwarden'),
            (New-Pkg 'bitwardencli' -DependsOn 'bitwarden'),
            (New-Pkg 'unrelated')
        )
        $result = Resolve-PackageOrder -Packages $pkgs -Name 'bitwardencli'
        ($result | ForEach-Object Name) -join ',' | Should -Be 'bitwarden,bitwardencli'
    }

    It 'supports multiple -Name values' {
        $pkgs = @(
            (New-Pkg 'a'),
            (New-Pkg 'b'),
            (New-Pkg 'c')
        )
        $result = Resolve-PackageOrder -Packages $pkgs -Name @('a', 'c')
        ($result | ForEach-Object Name) -join ',' | Should -Be 'a,c'
    }

    It 'throws when -Name does not match' {
        $pkgs = @((New-Pkg 'a'))
        { Resolve-PackageOrder -Packages $pkgs -Name 'missing' } |
            Should -Throw -ExpectedMessage "*does not match any Package*"
    }
}

Describe 'Resolve-PackageOrder — -Skip filter' -Tag 'Light', 'Module' {
    It 'removes the named packages' {
        $pkgs = @(
            (New-Pkg 'a'),
            (New-Pkg 'b'),
            (New-Pkg 'c')
        )
        $result = Resolve-PackageOrder -Packages $pkgs -Skip 'b'
        ($result | ForEach-Object Name) -join ',' | Should -Be 'a,c'
    }
}

Describe 'Resolve-PackageOrder — error cases' -Tag 'Light', 'Module' {
    It 'rejects duplicate Names' {
        $pkgs = @(
            (New-Pkg 'a'),
            (New-Pkg 'a')
        )
        { Resolve-PackageOrder -Packages $pkgs } |
            Should -Throw -ExpectedMessage "*duplicate Package Name*"
    }

    It 'rejects DependsOn references to undefined packages' {
        $pkgs = @(
            (New-Pkg 'a' -DependsOn 'ghost')
        )
        { Resolve-PackageOrder -Packages $pkgs } |
            Should -Throw -ExpectedMessage "*DependsOn 'ghost'*not defined*"
    }

    It 'detects dependency cycles' {
        $pkgs = @(
            (New-Pkg 'a' -DependsOn 'b'),
            (New-Pkg 'b' -DependsOn 'a')
        )
        { Resolve-PackageOrder -Packages $pkgs } |
            Should -Throw -ExpectedMessage "*cycle or unresolved*"
    }
}

Describe 'Resolve-PackageOrder -- Companions' -Tag 'Light', 'Module' {
    It 'pulls in a companion when the owner is requested by name and schedules owner first' {
        $pkgs = @(
            (New-Pkg 'A' -Companions @('B')),
            (New-Pkg 'B')
        )
        $result = Resolve-PackageOrder -Packages $pkgs -Name 'A'
        ($result | ForEach-Object Name) -join ',' | Should -Be 'A,B'
    }

    It 'pulls in a companion transitively' {
        $pkgs = @(
            (New-Pkg 'A' -Companions @('B')),
            (New-Pkg 'B' -Companions @('C')),
            (New-Pkg 'C'),
            (New-Pkg 'unrelated')
        )
        $result = Resolve-PackageOrder -Packages $pkgs -Name 'A'
        ($result | ForEach-Object Name) -join ',' | Should -Be 'A,B,C'
    }

    It 'still includes the companion when the requested name is the owner of a DependsOn chain' {
        # bitwarden has Companions=@(bw); bw DependsOn bitwarden. Request bitwarden.
        $pkgs = @(
            (New-Pkg 'bitwarden' -Companions @('bw')),
            (New-Pkg 'bw' -DependsOn @('bitwarden'))
        )
        $result = Resolve-PackageOrder -Packages $pkgs -Name 'bitwarden'
        ($result | ForEach-Object Name) -join ',' | Should -Be 'bitwarden,bw'
    }

    It 'rejects Companions references to undefined packages' {
        $pkgs = @(
            (New-Pkg 'A' -Companions @('ghost'))
        )
        { Resolve-PackageOrder -Packages $pkgs } |
            Should -Throw -ExpectedMessage "*Companions 'ghost'*not defined*"
    }

    It 'detects Companions-only cycles' {
        $pkgs = @(
            (New-Pkg 'A' -Companions @('B')),
            (New-Pkg 'B' -Companions @('A'))
        )
        { Resolve-PackageOrder -Packages $pkgs -Name 'A' } |
            Should -Throw -ExpectedMessage "*cycle or unresolved*"
    }
}

Describe 'Resolve-PackageOrder  cross-scope [Package] identity' -Tag 'Light', 'Module' {
    It 'accepts [Package] instances created in a different scope chain' {
        # Regression for the dual-class-identity bug: the [Package] class
        # is loaded once via the module manifest's ScriptsToProcess (into
        # the caller scope) and again by the psm1 (into module scope), so
        # a [Package] from scope A is NOT assignment-compatible with
        # [Package] in scope B. Internal helpers must therefore type
        # their array parameters as [object[]], not [Package[]].
        $foreignClassPath = Join-Path ([System.IO.Path]::GetTempPath()) "Package-foreign-$PID-$([guid]::NewGuid().ToString('N')).ps1"
        Copy-Item -LiteralPath $script:classPath -Destination $foreignClassPath -Force
        try {
            $foreignPkgs = & {
                . $foreignClassPath
                ,@(
                    [Package]@{ Name = 'a'; Installer = 'scoop'; Id = 'main/a' },
                    [Package]@{ Name = 'b'; Installer = 'scoop'; Id = 'main/b'; DependsOn = @('a') }
                )
            }

            # Sanity: $foreignPkgs and our local [Package] are different
            # type identities (same simple Name 'Package').
            $foreignType = $foreignPkgs[0].GetType()
            $foreignType.Name | Should -Be 'Package'

            # The fix under test: [object[]] parameter accepts them.
            $result = Resolve-PackageOrder -Packages $foreignPkgs
            ($result | ForEach-Object Name) -join ',' | Should -Be 'a,b'
        }
        finally {
            Remove-Item -LiteralPath $foreignClassPath -ErrorAction Ignore
        }
    }
}
