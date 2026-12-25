$scoopBucketPsd1 = Join-Path $PSScriptRoot '..\..\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1'
if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module MarkMichaelis.ScoopBucket -Force }

$sut  = (Split-Path -Leaf $PSCommandPath).Replace('.Tests.ps1', '')
$name = $sut

Describe "Install $name" -Tag 'Heavy', 'Install' {
    BeforeAll {
        if (Test-ScoopPackageInstalled $name) {
            scoop uninstall $name
        }
    }

    It 'runs the uninstaller without throwing' {
        { Install-LocalManifest "$PSScriptRoot\$name.json" } | Should -Not -Throw
    }

    It 'is idempotent on re-run' {
        { Install-LocalManifest "$PSScriptRoot\$name.json" } | Should -Not -Throw
    }

    It 'leaves no McAfee programs registered' {
        Get-Program 'McAfee*' | Should -BeNullOrEmpty
    }
}

Describe 'Uninstall-McAfeeApplications: the command it starts' -Tag 'Light' {
    BeforeAll {
        # Only the function: the script itself uninstalls when it runs.
        $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'McAfeeUninstall.ps1'), [ref]$null, [ref]$null)
        $function = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Uninstall-McAfeeApplications' }, $true)
        . ([scriptblock]::Create($function.Extent.Text))
    }

    It 'splits <UninstallString>' -ForEach @(
        @{ UninstallString = '"C:\Program Files\McAfee\mcuihost.exe" /body:uninstall /id:1'; File = 'C:\Program Files\McAfee\mcuihost.exe'; Arguments = '/body:uninstall /id:1' }
        @{ UninstallString = 'C:\Program Files\McAfee\mcuihost.exe /quiet'; File = 'C:\Program Files\McAfee\mcuihost.exe'; Arguments = '/quiet' }
        @{ UninstallString = 'MsiExec.exe /X{11111111-2222-3333-4444-555555555555}'; File = 'MsiExec.exe'; Arguments = '/X{11111111-2222-3333-4444-555555555555}' }
        @{ UninstallString = '"C:\McAfee\REMOVE.EXE"'; File = 'C:\McAfee\REMOVE.EXE'; Arguments = $null }
    ) {
        $program = [pscustomobject]@{ Name = 'McAfee Demo'; UninstallString = $UninstallString }
        Mock Get-Program { $program }
        Mock Start-Process { }

        Uninstall-McAfeeApplications

        Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
            $FilePath -ceq $File -and "$ArgumentList" -ceq "$Arguments"
        }
    }

    It 'reports a program with no uninstall command, and still uninstalls the next one' {
        Mock Get-Program {
            [pscustomobject]@{ Name = 'McAfee Broken'; UninstallString = $null }
            [pscustomobject]@{ Name = 'McAfee Demo'; UninstallString = 'C:\McAfee\remove.exe' }
        }
        Mock Start-Process { }

        Uninstall-McAfeeApplications -ErrorVariable problems -ErrorAction SilentlyContinue

        "$problems" | Should -Match 'McAfee Broken'
        Should -Invoke Start-Process -Times 1 -Exactly
    }
}
