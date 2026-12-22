#requires -Version 7.0
# What the PSModules daily task runs (#683). Register-FeedPSModuleUpdateTask
# points the task at this file in the scoop bucket clone, so a bucket update
# also updates what the task does. Run it by hand to update now and log it.
Import-Module (Join-Path $PSScriptRoot '..\MarkMichaelis.ScoopBucket.psd1') -Force
exit (& (Get-Module MarkMichaelis.ScoopBucket) { Invoke-FeedPSModuleDailyUpdate })
