# Update-Package's offer to install what it was asked to update but did not
# find (#681). Only packages named individually get here: '*' and bundle names
# keep skipping what is not installed, or an unattended sweep would install
# every optional package in the bucket.

function Test-InstallPromptAvailable {
    <#
    .SYNOPSIS
        Whether someone can answer a question here: a console that can prompt,
        and not a CI run. Wrapped so tests can mock it.
    #>
    [OutputType([bool])]
    param()
    if ($env:CI -and $env:CI -notin 'false', '0') { return $false }
    [bool](Test-ElevationPromptAvailable)
}

function Read-InstallMissingChoice {
    <#
    .SYNOPSIS
        Ask once whether to install the missing packages. Enter means yes.
    #>
    [OutputType([bool])]
    param()
    while ($true) {
        $answer = [string](Read-Host 'Install now? [Y] Yes  [N] No  (default Y)')
        if ($answer -match '^\s*(y(es)?)?\s*$') { return $true }
        if ($answer -match '^\s*no?\s*$') { return $false }
    }
}

function Install-MissingPackage {
    <#
    .SYNOPSIS
        Offer to install the named packages, and return Install-Package's rows.
    .DESCRIPTION
        Asks when someone can answer; installs without asking when nobody can,
        or with -NoPrompt. A preview only says what a real run would do.
        Returns nothing when nothing was installed. An Install-Package run that
        throws (such as a session that cannot elevate) returns one Failed row
        per package, so the caller still reports the updates it made.
    #>
    [OutputType([PackageResult])]
    param(
        [Parameter(Mandatory)][string[]]$Name,
        [switch]$NoPrompt,
        [switch]$Preview,
        [switch]$SkipCompletion,
        [string]$BucketPath
    )

    $list = $Name -join ', '
    if ($Preview) {
        Write-Host "Not installed: $list. A real run asks whether to install, or installs without asking when unattended."
        return
    }
    $ask = -not $NoPrompt -and (Test-InstallPromptAvailable)
    if ($ask) {
        Write-Host "Not installed: $list." -ForegroundColor Yellow
        if (-not (Read-InstallMissingChoice)) {
            $quoted = @($Name | ForEach-Object { "'$($_ -replace "'", "''")'" }) -join ', '
            Write-Host "Nothing was installed. To install later: Install-Package -Name $quoted"
            return
        }
    } else {
        Write-Host "Not installed: $list. Installing now."
    }

    $installArgs = @{ Name = $Name; IncludeUnchanged = $true; SkipCompletion = $SkipCompletion; ErrorAction = 'Continue' }
    if ($BucketPath) { $installArgs['BucketPath'] = $BucketPath }
    try {
        Install-Package @installArgs | ForEach-Object {
            if ($_ -and $_.GetType().Name -eq 'PackageResult') { $_ } else { $_ | Out-Host }
        }
    } catch [System.Management.Automation.PipelineStoppedException] {
        throw
    } catch {
        foreach ($n in $Name) {
            $failure = New-BundleDispatchFailure -Bundle '(install)' -Name $n -Message $_.Exception.Message
            Write-Error -ErrorRecord $failure.Error -ErrorAction Continue
            $failure
        }
    }
}
