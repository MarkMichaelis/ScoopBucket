#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# The PATH helpers must write back entries such as %SystemRoot%\system32 as they
# are stored (#737). They run on a registry key of the test, never on the real
# environment.

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../module/MarkMichaelis.ScoopBucket/MarkMichaelis.ScoopBucket.psd1') -Force
}

Describe 'The persisted PATH' -Tag 'Light', 'Module' -Skip:(-not $IsWindows) {
    BeforeEach {
        $script:subKey = "Software\ScoopBucketTest-$([guid]::NewGuid().ToString('N'))"
        $script:key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($script:subKey)
        $script:savedPath = $env:Path
        Mock -ModuleName MarkMichaelis.ScoopBucket Open-EnvironmentKey {
            [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:subKey, [bool]$Writable)
        }
        Mock -ModuleName MarkMichaelis.ScoopBucket Send-EnvironmentChange { }
        $script:store = { param($Value) $script:key.SetValue('Path', $Value, 'ExpandString') }
        $script:stored = { $script:key.GetValue('Path', $null, 'DoNotExpandEnvironmentNames') }
    }
    AfterEach {
        $env:Path = $script:savedPath
        $script:key.Dispose()
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:subKey)
    }

    It 'keeps %VARIABLE% entries when Add-MachinePath adds a folder' {
        # As the old code left it: the plain kind.
        $script:key.SetValue('Path', '%SystemRoot%\system32;C:\Tools', 'String')
        Add-MachinePath -Path 'C:\New'
        & $script:stored | Should -BeExactly '%SystemRoot%\system32;C:\Tools;C:\New'
        $script:key.GetValueKind('Path') | Should -Be 'ExpandString' -Because 'Windows expands only this kind'
        $env:Path -split ';' | Should -Contain 'C:\New'
        Should -Invoke -ModuleName MarkMichaelis.ScoopBucket Send-EnvironmentChange -Exactly 1 -ParameterFilter { $Scope -eq 'Machine' }
    }

    It 'finds a folder that is stored with a variable, and adds nothing' {
        & $script:store '%SystemRoot%\system32'
        Add-MachinePath -Path "$env:SystemRoot\system32\"
        & $script:stored | Should -BeExactly '%SystemRoot%\system32'
        Should -Not -Invoke -ModuleName MarkMichaelis.ScoopBucket Send-EnvironmentChange
    }

    It 'writes the first entry when PATH is not set' {
        Add-MachinePath -Path 'C:\New'
        & $script:stored | Should -BeExactly 'C:\New'
    }

    It 'warns when the key cannot be written' {
        & $script:store 'C:\Tools'
        Mock -ModuleName MarkMichaelis.ScoopBucket Open-EnvironmentKey { throw [System.Security.SecurityException]::new('Access denied.') } -ParameterFilter { $Writable }
        Add-MachinePath -Path 'C:\New' -WarningVariable warned -WarningAction SilentlyContinue
        $warned | Should -Match 'could not write Machine PATH.*elevated'
    }

    It 'keeps %VARIABLE% entries when the Store build of PowerShell leaves the PATH' {
        & $script:store '%USERPROFILE%\bin;C:\Program Files\WindowsApps\Microsoft.PowerShell_7.5.0.0_x64__8wekyb3d8bbwe;C:\Tools'
        InModuleScope MarkMichaelis.ScoopBucket { Remove-StorePwshPathEntry -Scope 'User' -Confirm:$false }
        & $script:stored | Should -BeExactly '%USERPROFILE%\bin;C:\Tools'
    }
}

Describe 'Open-EnvironmentKey' -Tag 'Light', 'Module' -Skip:(-not $IsWindows) {
    It 'opens the key of the <Scope> environment' -ForEach @(
        @{ Scope = 'Machine'; Name = 'HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' }
        @{ Scope = 'User'; Name = 'HKEY_CURRENT_USER\Environment' }
    ) {
        InModuleScope MarkMichaelis.ScoopBucket -Parameters @{ Scope = $Scope; Name = $Name } {
            param($Scope, $Name)
            $key = Open-EnvironmentKey -Scope $Scope
            try { $key.Name | Should -Be $Name } finally { $key.Dispose() }
        }
    }
}
