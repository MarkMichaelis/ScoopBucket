
Write-Host "Uninstalling McAfee Applications..."

#region MarkMichaelis.ScoopBucket bundle module import (scoop-portable; see README)
$scoopBucketModule = 'MarkMichaelis.ScoopBucket'
$scoopBucketPsd1 = Join-Path $PSScriptRoot "..\..\module\$scoopBucketModule\$scoopBucketModule.psd1"
if (-not (Test-Path $scoopBucketPsd1)) {
    $scoopBucketRoot = if ($env:SCOOP) { $env:SCOOP } else { Join-Path $PSScriptRoot '..\..\..' }
    $scoopBucketFound = Get-ChildItem -Path (Join-Path $scoopBucketRoot "buckets\*\module\$scoopBucketModule\$scoopBucketModule.psd1") -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($scoopBucketFound) { $scoopBucketPsd1 = $scoopBucketFound.FullName }
}
if (Test-Path $scoopBucketPsd1) { Import-Module $scoopBucketPsd1 -Force } else { Import-Module $scoopBucketModule -Force }
#endregion MarkMichaelis.ScoopBucket bundle module import

Function Uninstall-McAfeeApplications {
    [CmdletBinding()]
    param()
    Get-Program 'McAfee*' | ForEach-Object {
        $program = $_
        try {
            Write-Host "Uninstalling $($program.Name)..."
            # The program, with or without quotes around it, then its arguments.
            if ($program.UninstallString -notmatch '^\s*(?:"(?<file>[^"]+)"|(?<file>.+?\.exe))\s*(?<arguments>.*)$') {
                throw "its uninstall command names no .exe file: '$($program.UninstallString)'"
            }
            $UninstallExecutible = $Matches.file
            $UninstallArguments = $Matches.arguments
            $parms = @{
                "FilePath" = "$UninstallExecutible";
                "Wait"     = $true;
                "PassThru" = $true;
            }
            if (-not [string]::IsNullOrWhiteSpace($UninstallArguments)) {
                $parms.Add("ArgumentList", "$UninstallArguments")
            }
            Start-Process @parms
        }
        catch {
            Write-Error "Could not uninstall $($program.Name): $_"
        }
    }
}
Uninstall-McAfeeApplications