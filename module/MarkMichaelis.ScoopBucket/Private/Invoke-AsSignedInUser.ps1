# Run one native command as the signed-in user WITHOUT elevation, from an
# elevated process (#672).
#
# winget refuses to upgrade a package installed at user scope from an elevated
# process: exit -1978335107, "The requested operation is not permitted from an
# administrator context on packages installed within the user scope". An
# elevated process cannot drop its own token, so the command runs in a
# temporary scheduled task for the same account at the Limited run level
# (Interactive logon: the user's own desktop session, no password stored).
# conhost.exe --headless hosts it, so no window flashes (#662). A .cmd file
# runs the command and writes its output and exit code next to itself; the
# caller waits for that file, then removes the task and the folder.

function Get-SignedInUserCommandScript {
    <#
    .SYNOPSIS
        Build the .cmd text that runs one command and records its result.
    .DESCRIPTION
        Pure. Each argument is wrapped in double quotes. An argument holding a
        double quote, a percent sign or a line break is refused: cmd.exe would
        expand or split it, so the command would not be the one asked for.
        The script first changes to its own folder (%~dp0), so the output and
        exit-code files are plain relative names: no profile path (which may
        hold characters outside ASCII) is written into the file.
        The exit code goes on its own line, after the command, so cmd.exe
        expands %ERRORLEVEL% after the command has run. The redirection comes
        FIRST on that line: in `echo 0> file`, cmd.exe reads the digit as a
        handle number, so exit codes 0 to 9 would never reach the file.
    .OUTPUTS
        System.String.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$OutputName = 'output.txt',
        [string]$ExitCodeName = 'exitcode.txt'
    )

    $tokens = @($FilePath) + @($ArgumentList | Where-Object { $null -ne $_ })
    foreach ($t in $tokens + @($OutputName, $ExitCodeName)) {
        if ($t -match '["%\r\n]') {
            throw "Get-SignedInUserCommandScript: '$t' holds a character cmd.exe would change (a double quote, a percent sign or a line break)."
        }
    }
    $command = ($tokens | ForEach-Object { '"' + $_ + '"' }) -join ' '
    return (@(
        '@echo off'
        'cd /d "%~dp0"'
        "$command > `"$OutputName`" 2>&1"
        "> `"$ExitCodeName`" echo %ERRORLEVEL%"
    ) -join "`r`n") + "`r`n"
}

function Invoke-AsSignedInUser {
    <#
    .SYNOPSIS
        Run a native command as the current account with a limited (not
        elevated) token, and return its exit code and output.
    .DESCRIPTION
        Meant for an elevated process that must run one command the way a
        normal window would. Needs the account to be signed in on the desktop:
        over SSH, or for a signed-out account, the task cannot start, and the
        result says so (Ran = $false) instead of waiting for the timeout.
    .OUTPUTS
        Hashtable: Ran ([bool]), ExitCode ([int] or $null), Output ([string]),
        Reason ([string], why it did not run).
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSeconds = 300
    )

    $folder = Join-Path ([IO.Path]::GetTempPath()) "ScoopBucket-AsUser-$([guid]::NewGuid().ToString('N'))"
    $outputPath = Join-Path $folder 'output.txt'
    $exitPath = Join-Path $folder 'exitcode.txt'
    $scriptPath = Join-Path $folder 'run.cmd'
    $taskPath = '\MarkMichaelis.ScoopBucket\'
    $taskName = "RunAsSignedInUser-$(Split-Path -Leaf $folder)"
    $registered = $false
    try {
        $text = Get-SignedInUserCommandScript -FilePath $FilePath -ArgumentList $ArgumentList -OutputName (Split-Path -Leaf $outputPath) -ExitCodeName (Split-Path -Leaf $exitPath)
        New-Item -ItemType Directory -Path $folder -Force | Out-Null
        # cmd.exe reads a .cmd file in the OEM code page: keep it ASCII.
        [IO.File]::WriteAllText($scriptPath, $text, [Text.Encoding]::ASCII)

        $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
        $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
        # The script path stays out of the command line: conhost re-quotes the
        # arguments it passes on, and a path with spaces, '&' or parentheses
        # would not survive that. The task starts in the folder instead.
        $action = New-ScheduledTaskAction -Execute $conhost -Argument "--headless `"$cmd`" /d /c run.cmd" -WorkingDirectory $folder
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -MultipleInstances IgnoreNew -ExecutionTimeLimit ([TimeSpan]::FromSeconds($TimeoutSeconds + 60))
        Register-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Action $action -Principal $principal `
            -Settings $settings -Force -ErrorAction Stop | Out-Null
        $registered = $true
        Start-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction Stop

        $watch = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-Path -LiteralPath $exitPath)) {
            if ($watch.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                Stop-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
                $partial = [string](Get-Content -LiteralPath $outputPath -Raw -ErrorAction SilentlyContinue)
                return @{ Ran = $false; ExitCode = $null; Output = $partial; Reason = "it did not finish within $TimeoutSeconds seconds.$(Get-CapturedOutputTail $partial)" }
            }
            Start-Sleep -Milliseconds 500
            # A task that is Ready again without having written the exit code
            # never ran the command (no desktop session for the account).
            if ($watch.Elapsed.TotalSeconds -ge 10 -and -not (Test-Path -LiteralPath $exitPath)) {
                $state = [string](Get-ScheduledTask -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue).State
                if ($state -eq 'Ready') {
                    $info = Get-ScheduledTaskInfo -TaskName $taskName -TaskPath $taskPath -ErrorAction SilentlyContinue
                    Start-Sleep -Milliseconds 500
                    if (-not (Test-Path -LiteralPath $exitPath)) {
                        $code = if ($info) { '0x{0:X8}' -f [int64]$info.LastTaskResult } else { 'unknown' }
                        return @{ Ran = $false; ExitCode = $null; Output = ''; Reason = "the task for $user did not run (result $code); is $user signed in on the desktop?" }
                    }
                }
            }
        }
        # The exit code is written after the command ends, but give the file
        # system a moment if the write is still in flight.
        $raw = ''
        for ($i = 0; $i -lt 10 -and -not $raw; $i++) {
            $raw = (Get-Content -LiteralPath $exitPath -Raw -ErrorAction SilentlyContinue)
            if (-not $raw) { Start-Sleep -Milliseconds 200 }
        }
        $exit = 0
        if (-not [int]::TryParse(([string]$raw).Trim(), [ref]$exit)) {
            return @{ Ran = $false; ExitCode = $null; Output = ''; Reason = "the exit code file held '$(([string]$raw).Trim())'" }
        }
        $output = if (Test-Path -LiteralPath $outputPath) { [string](Get-Content -LiteralPath $outputPath -Raw -ErrorAction SilentlyContinue) } else { '' }
        return @{ Ran = $true; ExitCode = $exit; Output = $output; Reason = $null }
    } catch {
        return @{ Ran = $false; ExitCode = $null; Output = ''; Reason = $_.Exception.Message }
    } finally {
        if ($registered) {
            Unregister-ScheduledTask -TaskName $taskName -TaskPath $taskPath -Confirm:$false -ErrorAction SilentlyContinue
        }
        Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
    }
}
