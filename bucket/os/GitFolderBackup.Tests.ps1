#requires -Version 7.0
#requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
<#
.SYNOPSIS
    Tests for bucket/os/GitFolderBackup.ps1 (#741).

.DESCRIPTION
    Light tests never touch Task Scheduler: Register-, Unregister- and
    Get-ScheduledTask are mocked, and every path is under TestDrive. The copy
    itself is tested with the real rclone where it is installed.
#>

BeforeDiscovery {
    $script:hasRclone = [bool](Get-Command rclone -CommandType Application -ErrorAction Ignore)
}

BeforeAll {
    . (Join-Path $PSScriptRoot 'GitFolderBackup.ps1')
    function New-TestFile([string]$Path) { New-Item -ItemType File -Path $Path -Value 'x' -Force | Out-Null }
}

Describe 'Find-GitFolder' -Tag 'Light' {
    It 'skips a folder that holds no repository' {
        New-Item -ItemType Directory -Path "$TestDrive\first\leftover", "$TestDrive\second\repo\.git" -Force | Out-Null
        Find-GitFolder -Candidate "$TestDrive\missing", "$TestDrive\first", "$TestDrive\second" | Should -Be "$TestDrive\second"
    }

    It 'skips a folder on a drive that does not exist' {
        New-Item -ItemType Directory -Path "$TestDrive\third\repo\.git" -Force | Out-Null
        $letter = 'Z'..'D' | Where-Object { -not (Test-Path -LiteralPath "${_}:\") } | Select-Object -First 1
        Find-GitFolder -Candidate "${letter}:\Git", "$TestDrive\third" | Should -Be "$TestDrive\third"
    }

    It 'returns nothing when no candidate holds a repository' {
        Find-GitFolder -Candidate "$TestDrive\missing" | Should -BeNullOrEmpty
    }
}

Describe 'Assert-DropboxRemote' -Tag 'Light' {
    BeforeAll {
        function New-FakeRclone([int]$ExitCode) {
            $path = Join-Path $TestDrive "rclone$ExitCode.cmd"
            Set-Content -LiteralPath $path -Value '@echo off', ">`"%~dpn0.txt`" echo %*", 'echo last line 1>&2', "exit /b $ExitCode"
            $path
        }
    }

    It 'accepts a Dropbox sign-in that works, and never asks for a password' {
        $rclone = New-FakeRclone 0
        { Assert-DropboxRemote -RclonePath $rclone } | Should -Not -Throw
        Get-Content -LiteralPath ($rclone -replace 'cmd$', 'txt') | Should -BeLike 'about dropbox: *--ask-password=false*'
    }

    It 'names the error and the command that signs in when Dropbox cannot be reached' {
        $rclone = New-FakeRclone 1
        { Assert-DropboxRemote -RclonePath $rclone } | Should -Throw -ExpectedMessage '*last line*rclone config create dropbox dropbox --no-output*'
    }
}

Describe 'Install-GitFolderBackup' -Tag 'Light' {
    BeforeEach {
        $script:root = Join-Path $TestDrive ([guid]::NewGuid())
        $script:install = @{ TaskName = 'T1'; TaskPath = '\P1\'; InstallRoot = (Join-Path $root 'install'); ComputerName = 'PC1' }
        Mock Find-GitFolder { 'D:\Git' }
        Mock Find-Rclone { 'C:\Program Files\WinGet\Links\rclone.exe' }
        Mock Assert-DropboxRemote { }
        Mock Get-ScheduledTask { }
        Mock Register-ScheduledTask { }
    }

    It 'registers an upload from the Git folder to the folder of this computer in Dropbox' {
        Install-GitFolderBackup @install
        Should -Invoke Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $TaskName -eq 'T1' -and $TaskPath -eq '\P1\' -and $Force -and
            $Action.Execute -eq (Join-Path $env:SystemRoot 'System32\conhost.exe') -and
            $Action.Arguments.StartsWith("--headless `"C:\Program Files\WinGet\Links\rclone.exe`" sync D:\Git dropbox:Backup/Git/PC1 --backup-dir dropbox:Backup/Git/PC1-replaced ")
        }
    }

    It 'runs every day as the user, not elevated, and catches up after a missed start' {
        Install-GitFolderBackup @install
        Should -Invoke Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $Trigger.DaysInterval -eq 1 -and $Trigger.StartBoundary -like '*T03:00:00' -and
            $Principal.RunLevel -eq 'Limited' -and $Principal.LogonType -eq 'Interactive' -and
            $Settings.StartWhenAvailable -and $Settings.MultipleInstances -eq 'IgnoreNew' -and $Settings.Enabled
        }
    }

    It 'makes rclone stop by itself before the time limit of the task, which does not end rclone' {
        Install-GitFolderBackup @install
        Should -Invoke Register-ScheduledTask -Times 1 -Exactly -ParameterFilter {
            $Action.Arguments -match '--max-duration (\d+)h( |$)' -and
            [timespan]::FromHours([int]$Matches[1]) -lt [Xml.XmlConvert]::ToTimeSpan($Settings.ExecutionTimeLimit)
        }
    }

    It 'limits the requests a second, so that Dropbox does not make rclone wait' {
        Install-GitFolderBackup @install
        Should -Invoke Register-ScheduledTask -Times 1 -Exactly -ParameterFilter { $Action.Arguments -match ' --tpslimit 12 ' }
    }

    It 'stages the filter that the task reads, also on a second run' {
        Install-GitFolderBackup @install
        Install-GitFolderBackup @install
        $staged = Join-Path $install.InstallRoot 'GitFolderBackup.filter.txt'
        (Get-FileHash $staged).Hash | Should -Be (Get-FileHash (Join-Path $PSScriptRoot 'GitFolderBackup.filter.txt')).Hash
        Should -Invoke Register-ScheduledTask -Times 2 -Exactly -ParameterFilter { $Action.Arguments.Contains($staged) }
    }

    It 'keeps a task disabled that the user disabled' {
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Disabled' } }
        Install-GitFolderBackup @install
        Should -Invoke Register-ScheduledTask -Times 1 -Exactly -ParameterFilter { -not $Settings.Enabled }
    }

    It 'registers nothing, and says why, when <Missing> is missing' -ForEach @(
        @{ Missing = 'the Dropbox sign-in'; Message = '*sign in*' }
        @{ Missing = 'the Git folder'; Message = '*D:\Git nor C:\Git*' }
        @{ Missing = 'rclone'; Message = '*Install-Package rclone*' }
    ) {
        switch ($Missing) {
            'the Dropbox sign-in' { Mock Assert-DropboxRemote { throw 'sign in' } }
            'the Git folder' { Mock Find-GitFolder { } }
            'rclone' { Mock Find-Rclone { } }
        }
        { Install-GitFolderBackup @install } | Should -Throw -ExpectedMessage $Message
        Should -Invoke Register-ScheduledTask -Times 0 -Exactly
    }
}

Describe 'Uninstall-GitFolderBackup' -Tag 'Light' {
    BeforeEach { Mock Unregister-ScheduledTask { } }

    It 'removes the task' {
        Mock Get-ScheduledTask { [pscustomobject]@{ State = 'Ready' } }
        Uninstall-GitFolderBackup -TaskName 'T1' -TaskPath '\P1\'
        Should -Invoke Unregister-ScheduledTask -Times 1 -Exactly -ParameterFilter { $TaskName -eq 'T1' -and $TaskPath -eq '\P1\' }
    }

    It 'does nothing when the task is already gone' {
        Mock Get-ScheduledTask { }
        Uninstall-GitFolderBackup -TaskName 'T1' -TaskPath '\P1\'
        Should -Invoke Unregister-ScheduledTask -Times 0 -Exactly
    }
}

Describe 'The copy' -Tag 'Light' -Skip:(-not $hasRclone) {
    BeforeAll {
        $script:source = Join-Path $TestDrive 'Git'
        $script:target = Join-Path $TestDrive 'Backup'
        $script:kept = @(
            'repo\.git\HEAD', 'repo\.git\refs\heads\bin\x', 'repo\.git\refs\heads\venv\x', 'repo\.git\worktrees\w\HEAD', 'repo\.git\refs\heads\.env'
            'repo\uncommitted.txt', 'repo\.env.example', 'repo\wwwroot\lib\jquery\dist\jquery.js', 'repo\build\build.ps1', 'repo\packages\my-app\index.ts', 'repo\src\Publish\Publish.cs', 'repo\src\Coverage\Parser.cs', 'repo\.git\refs\heads\dist\x', 'repo\src\credentials.js', 'repo\TokenParser.cs', 'repo\tokenizer.json', 'repo\worktrees\notes.md', 'loose.txt'
        )
        $script:leftOut = @(
            'repo\node_modules\a\index.js', 'repo\src\Bin\Debug\a.dll', 'repo\obj\a.cache', 'repo\.vs\a.suo'
            'repo\.venv\a.py', 'repo\__pycache__\a.pyc', 'repo\TestResults\a.trx'
            'repo\.worktrees\w\a.txt', 'repo\.claude\worktrees\w\a.txt'
            'repo\dist\app.js', 'repo\lib\x\dist\token.json', 'repo\packages\Moq.4.20.70\Moq.nuspec', 'repo\.local-chromium\chrome.exe'
            'repo\coverage\lcov-report\index.html', 'repo\playwright-report\index.html', 'repo\test-results\a.png', 'repo\a.trx', 'repo\lib\a.pdb'
            'repo\desktop.ini', 'repo\.git\Thumbs.db', 'repo\.DS_Store', 'repo\~$chapter.docx', 'repo\.~lock.odt', 'repo\~WRL0001.tmp'
            'repo\src\.env', 'repo\identity.env', 'repo\.ENV.local', 'repo\.env.production', 'repo\.env\pyvenv.cfg', 'repo\.envrc'
            'repo\traffic.har', 'repo\.har-captures\raw.ndjson', 'repo\storageState.json', 'repo\my-cookies.json'
            'repo\.service\token.json', 'repo\tokens.json', 'repo\token.pickle', 'repo\secrets.json', 'repo\GmailCredentials.json', 'repo\client_secret_1.json', 'repo\my.password.txt'
            'repo\tokens\Google.Apis.Auth.OAuth2.Responses.TokenResponse-user', 'repo\python_env\Lib\site-packages\a.py'
            'repo\profile\Local State', 'repo\profile\Default\Network\Cookies'
            'repo\firefox\cookies.sqlite', 'repo\firefox\key4.db'
        )
        foreach ($file in $kept + $leftOut) { New-TestFile (Join-Path $source $file) }
        $script:run = {
            $arguments = Get-GitFolderBackupArgument -Source $source -Destination $target `
                -FilterPath (Join-Path $PSScriptRoot 'GitFolderBackup.filter.txt') -LogPath (Join-Path $TestDrive 'copy.log')
            & rclone @arguments
            $LASTEXITCODE | Should -Be 0 -Because (Get-Content (Join-Path $TestDrive 'copy.log') -Raw)
        }
        & $run
    }

    It 'copies work and all of .git, and leaves out the rest' {
        $copied = Get-ChildItem -LiteralPath $target -Recurse -File -Force | ForEach-Object { [IO.Path]::GetRelativePath($target, $_.FullName) }
        $copied | Sort-Object | Should -Be ($kept | Sort-Object)
    }

    It 'moves a deleted file and the old version of a changed file aside, and copies the change' {
        Remove-Item -LiteralPath (Join-Path $source 'loose.txt')
        Set-Content -LiteralPath (Join-Path $source 'repo\uncommitted.txt') -Value 'changed'
        & $run
        Join-Path $target 'loose.txt' | Should -Not -Exist
        Join-Path $TestDrive 'Backup-replaced\loose.txt' | Should -Exist
        Get-Content -LiteralPath (Join-Path $TestDrive 'Backup-replaced\repo\uncommitted.txt') | Should -Be 'x'
        Get-Content -LiteralPath (Join-Path $target 'repo\uncommitted.txt') | Should -Be 'changed'
    }
}
