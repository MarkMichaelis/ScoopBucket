#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# ----------------------------------------------------------------------------
# PowerShell Gallery modules installed by PowerShellSetup.ps1 (#541).
#
# PowerShellSetup.ps1 is shipped by PowerShellCore.json and PowerShellWindows.json
# and is the bucket's one place that installs PSGallery modules: one
# `Install-Module` line per module. Each line is bound with PowerShell's own
# StaticParameterBinder, so a positional module name resolves to -Name exactly
# as it would at run time, without installing anything.
#
# Tagged 'Light' -- parses the script only; no install side effects.
# ----------------------------------------------------------------------------

Describe 'PowerShellSetup.ps1 PowerShell Gallery modules' -Tag 'Light' {
    BeforeAll {
        $scriptPath = Join-Path $PSScriptRoot 'PowerShellSetup.ps1'
        $parseErrors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($scriptPath, [ref]$null, [ref]$parseErrors)
        $script:ParseErrors = $parseErrors

        $commands = $ast.FindAll({
            param($node)
            $node -is [System.Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -eq 'Install-Module'
        }, $true)

        $script:ModuleInstalls = @(foreach ($command in $commands) {
            $bound = [System.Management.Automation.Language.StaticParameterBinder]::BindCommand($command, $true).BoundParameters
            [pscustomobject]@{
                Name       = if ($bound.ContainsKey('Name'))       { $bound['Name'].ConstantValue }
                Repository = if ($bound.ContainsKey('Repository')) { $bound['Repository'].ConstantValue }
                Scope      = if ($bound.ContainsKey('Scope'))      { $bound['Scope'].ConstantValue }
                Force      = $bound.ContainsKey('Force')
            }
        })
    }

    It 'parses without errors' {
        $script:ParseErrors | Should -BeNullOrEmpty
    }

    It 'leaves Az to its own package in the PowerShell bundle (#582)' {
        # Az is the 'Az PowerShell module' companion of PowerShellCore and
        # PowerShellCorePreview in os\PowerShell.ps1, so it can be turned off
        # on its own. Installing it here too would make that switch a no-op.
        @($script:ModuleInstalls | Where-Object Name -eq 'Az') | Should -HaveCount 0
    }
}
