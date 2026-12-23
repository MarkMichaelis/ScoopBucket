# End the daily PSModules update when its scheduled task is ended (#713).
#
# Task Scheduler ends a task -- End, or the ExecutionTimeLimit -- by stopping
# the task's own process. That process is conhost.exe --headless, not pwsh, so
# without a watch the update runs on after the task shows as ended, and
# IgnoreNew lets a second run start beside it.
#
# The Windows Update runner (bucket/os/Invoke-BucketUpdateAfterWindowsUpdate.ps1,
# #662) holds the same watch. It keeps its own copy because it is installed
# outside the bucket clone and can run beside an older version of this module.
# Fix a bug in one of them in both.

function Get-FeedPSModuleLauncherToWatch {
    <#
    .SYNOPSIS
        The console host (conhost.exe --headless) that launched this run, or
        nothing when another process did (a run by hand from a shell).
    #>
    [CmdletBinding()]
    param([AllowNull()][object]$Parent)
    if ($Parent -and $Parent.ProcessName -eq 'conhost') { return $Parent }
}

function Start-FeedPSModuleLauncherWatch {
    <#
    .SYNOPSIS
        When the launcher exits, log it, stop this process's child processes,
        record the run as failed (#714), and end this process with exit code 1.
        Runs on a background thread; returns the thread job.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Diagnostics.Process]$Launcher,
        [Parameter(Mandatory)][string]$Log
    )
    # The thread has its own runspace, without this module: pass the function's text.
    $writer = ${function:Write-FeedPSModuleStatus}.ToString()
    Start-ThreadJob -ArgumentList $Launcher, $Log, $PID, $writer, (Get-FeedPSModuleStatusPath) -ScriptBlock {
        param($Launcher, $Log, $ProcessId, $Writer, $StatusPath)
        # Poll, never block: pwsh stops every job before it exits, and a job
        # blocked inside WaitForExit() cannot be stopped, so a finished run
        # would never exit. If the wait itself fails, the launcher's state is
        # unknown: leave the run alone rather than end a healthy one.
        try { while (-not $Launcher.WaitForExit(1000)) { } } catch { return }
        try {
            $byParent = @{}
            foreach ($p in Get-Process) {
                $parentId = $p.Parent.Id
                if ($parentId) { $byParent[$parentId] = @($byParent[$parentId]) + $p }
            }
            $descendants = @(); $queue = [Collections.Generic.Queue[int]]::new(); $queue.Enqueue($ProcessId)
            while ($queue.Count) {
                foreach ($child in $byParent[$queue.Dequeue()]) { if ($child) { $descendants += $child; $queue.Enqueue($child.Id) } }
            }
            $line = '{0:yyyy-MM-dd HH:mm:ss} ERROR: the scheduled task was ended (its console host, pid {1}, exited); stopping this run and {2} child process(es).' -f (Get-Date), $Launcher.Id, $descendants.Count
            Add-Content -LiteralPath $Log -Value $line -ErrorAction SilentlyContinue
            $descendants | Stop-Process -Force -ErrorAction SilentlyContinue
            if ($StatusPath) {
                & ([scriptblock]::Create($Writer)) -Path $StatusPath -Result failed -Message 'The scheduled task was ended before the update finished.' -Log $Log
            }
        } finally {
            [Environment]::Exit(1)
        }
    }
}
