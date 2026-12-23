#requires -Version 7.0
# What the PSModules daily task runs (#683). Register-FeedPSModuleUpdateTask
# points the task at this file in the scoop bucket clone, so a bucket update
# also updates what the task does. Run it by hand to update now and log it.

# Note the launching process now, before the module import, which can take a
# while on a busy machine. If the task is ended in that time, the open handle
# still shows that its console host exited (#713).
$launchedBy = (Get-Process -Id $PID).Parent
if ($launchedBy) {
    try { $null = $launchedBy.ProcessName, $launchedBy.Handle } catch { $launchedBy = $null }
}
Import-Module (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1') -Force
exit (& (Get-Module MarkMichaelis.ScoopBucket) { param($LaunchedBy) Invoke-FeedPSModuleDailyUpdate -LaunchedBy $LaunchedBy } $launchedBy)
