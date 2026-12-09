# Elevate only the admin steps of an Install-Package run (#630).
#
# From an elevated window nothing here runs: the install proceeds as before.
# From a normal window, Install-Package splits its plan into:
#   - admin items: machine-wide engine installs (scoop -g, winget --scope
#     machine, choco) and bare bucket manifests. They run first, in ONE
#     elevated child process (inline Windows sudo, else an admin window), so
#     there is one Windows prompt for the whole batch.
#   - user items: everything else, which then runs in the current window.
# A non-interactive or SSH session never prompts: it stops before installing
# anything and says how to run the admin part.

function Test-PackageNeedsAdmin {
    <#
    .SYNOPSIS
        Whether installing this package needs an elevated (admin) process.
    .DESCRIPTION
        scoop and winget at 'global'/'machine' scope (the default) install
        machine-wide; Chocolatey always does. The Microsoft Store, per-user
        scope, npm global, dotnet tools and custom installers do not.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Package)

    $scope = if ($Package.Scope) { [string]$Package.Scope } else { 'global' }
    switch ([string]$Package.Installer) {
        'choco'  { return $true }
        'scoop'  { return $scope -ne 'user' }
        'winget' { return ([string]$Package.Source -ne 'msstore') -and $scope -ne 'user' }
        default  { return $false }
    }
}

function Get-ElevationContext {
    <#
    .SYNOPSIS
        Facts about this session that decide how (and whether) to elevate.
        Wrapped so tests can mock it.
    #>
    [OutputType([pscustomobject])]
    param()

    $sudoPath = if ($env:SystemRoot) { Join-Path $env:SystemRoot 'System32\sudo.exe' } else { $null }
    $hasSudo = [bool]($sudoPath -and (Test-Path -LiteralPath $sudoPath))
    $sudoMode = $null
    if ($hasSudo) {
        $sudoMode = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' -Name Enabled -ErrorAction Ignore).Enabled
    }
    $elevated = [bool](Test-IsElevated) -or ($IsWindows -eq $false)
    $ssh = [bool]($env:SSH_CONNECTION -or $env:SSH_CLIENT)
    $current = try { [System.Security.Principal.WindowsIdentity]::GetCurrent().Name } catch { $null }
    # Only an elevated window on the console can belong to another account
    # than the signed-in one; skip the CIM query everywhere else.
    $console = [bool]($elevated -and -not $ssh -and ($IsWindows -ne $false) -and (Test-ConsoleSession))
    $signedIn = if ($console) { Get-SignedInUser } else { $null }
    [pscustomobject]@{
        # Off Windows there is no admin prompt to elevate through: treat the
        # session as elevated so nothing is split or asked.
        Elevated    = $elevated
        Interactive = [bool](Test-ElevationPromptAvailable)
        Ssh         = $ssh
        SudoPath    = if ($hasSudo) { $sudoPath } else { $null }
        # sudo.exe's mode: 0 off, 1 new window, 2 input disabled, 3 inline.
        SudoMode    = if ($null -ne $sudoMode) { [int]$sudoMode } else { $null }
        PwshPath    = (Get-Process -Id $PID).Path
        CurrentUser = $current
        SignedInUser = $signedIn
        # Elevated as an account other than the one signed in at the console:
        # a standard user who typed an admin's credentials at the Windows
        # prompt. Per-user installs must then run as the signed-in user. A
        # session that is not a window on the console (SSH, WinRM, a service
        # or SYSTEM task, an RDP session while someone else is at the
        # console) is someone else's session, so it never counts.
        OtherAccount = [bool]($console -and $signedIn -and $current -and ($signedIn -ine $current))
    }
}

function Test-ConsoleSession {
    <#
    .SYNOPSIS
        True when this process is an interactive window in the console
        session: not a service or SYSTEM task, not a remoting session, not an
        RDP session. Wrapped so tests can mock it.
    #>
    [OutputType([bool])]
    param()
    if (-not [Environment]::UserInteractive -or $PSSenderInfo) { return $false }
    try {
        if (-not ('ScoopBucket.ConsoleSession' -as [type])) {
            Add-Type -Namespace ScoopBucket -Name ConsoleSession -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
public static extern uint WTSGetActiveConsoleSessionId();
'@
        }
        $consoleId = [ScoopBucket.ConsoleSession]::WTSGetActiveConsoleSessionId()
        $mine = [System.Diagnostics.Process]::GetCurrentProcess().SessionId
        return [bool]($mine -ne 0 -and [long]$mine -eq [long]$consoleId)
    } catch {
        return $false
    }
}

function Get-SignedInUser {
    <#
    .SYNOPSIS
        The account signed in at the console (DOMAIN\user), or $null.
        Wrapped so tests can mock it.
    #>
    [OutputType([string])]
    param()
    try { [string](Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).UserName } catch { $null }
}

function Get-ElevationPlanEntry {
    <#
    .SYNOPSIS
        One plan entry per bundle (BundlePath, Bundle, Names, Skip, Packages)
        for Split-InstallPlanByElevation, from Install-Package's named and
        full-bundle dispatch lists.
    .DESCRIPTION
        Skip matches what the dispatch would use: the picker's own list, else
        the optional companions nobody named (#563). A bundle named in full
        and one of its packages named too merge into one entry. A bundle file
        that is gone gets no packages, so the dispatch still reports it (#559).
    #>
    param(
        [object[]]$ByBundle = @(),
        [object[]]$FullBundle = @()
    )
    $entries = @(foreach ($entry in @($ByBundle | Where-Object { $_ })) {
        $pkgObjects = if (Test-Path -LiteralPath $entry.BundlePath) { @(Get-BundlePackageObjects -BundlePath $entry.BundlePath) } else { @() }
        $entrySkip = if ($entry.PSObject.Properties['Skip'] -or ($entry -is [hashtable] -and $entry.ContainsKey('Skip'))) {
            @($entry.Skip | Where-Object { $_ })
        } else {
            @(Get-OptionalCompanionSkip -Packages $pkgObjects -Name @($entry.Names))
        }
        [pscustomobject]@{ BundlePath = $entry.BundlePath; Bundle = $entry.Bundle; Names = @($entry.Names); Skip = $entrySkip; Packages = $pkgObjects }
    }) + @(foreach ($b in @($FullBundle | Where-Object { $_ })) {
        $pkgObjects = if (Test-Path -LiteralPath $b.BundlePath) { @(Get-BundlePackageObjects -BundlePath $b.BundlePath) } else { @() }
        [pscustomobject]@{ BundlePath = $b.BundlePath; Bundle = $b.Bundle; Names = @($pkgObjects | ForEach-Object { $_.Name }); Skip = @(); Packages = $pkgObjects }
    })
    $merged = [ordered]@{}
    foreach ($pe in $entries) {
        if ($merged.Contains($pe.BundlePath)) {
            $m = $merged[$pe.BundlePath]
            $m.Names = @(@($m.Names) + @($pe.Names) | Select-Object -Unique)
            $m.Skip = @($m.Skip | Where-Object { $_ -in @($pe.Skip) })
        } else {
            $merged[$pe.BundlePath] = $pe
        }
    }
    return @($merged.Values)
}

function Skip-BlockedUserPackage {
    <#
    .SYNOPSIS
        Drop, from the user entries, every package that depends (through
        DependsOn, transitively) on a package that did not install, and
        return a Skipped row for each. Changes the entries' Names and Skip.
    #>
    [OutputType([PackageResult])]
    param(
        [object[]]$Entry = @(),
        [System.Collections.Generic.HashSet[string]]$NotInstalled
    )
    if (-not $NotInstalled -or $NotInstalled.Count -eq 0) { return }
    foreach ($u in @($Entry | Where-Object { $_ })) {
        $byName = @{}
        foreach ($p in @($u.Packages)) { $byName[$p.Name] = $p }
        $blocked = {
            param($n, $seen)
            if (-not $seen.Add($n)) { return $false }
            foreach ($d in @($byName[$n].DependsOn)) {
                if (-not $d) { continue }
                if ($NotInstalled.Contains($d)) { return $true }
                if ($byName.ContainsKey($d) -and (& $blocked $d $seen)) { return $true }
            }
            return $false
        }
        $drop = @($u.Names | Where-Object { & $blocked $_ ([System.Collections.Generic.HashSet[string]]::new()) })
        foreach ($n in $drop) {
            [PackageResult]@{ Operation = 'Install'; Status = 'Skipped'; Name = $n; Bundle = $u.Bundle; Reason = 'depends on an admin package that was not installed' }
        }
        if ($drop.Count) {
            $u.Names = @($u.Names | Where-Object { $_ -notin $drop })
            $u.Skip = @($u.Skip) + $drop
        }
    }
}

function Test-ElevationPromptAvailable {
    <#
    .SYNOPSIS
        Whether Read-Host can get an answer: a user session, input not
        redirected, and pwsh not started with -NonInteractive. Looser than the
        picker's check, which also needs the console host.
    #>
    [OutputType([bool])]
    param()
    try {
        [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
            -not ([Environment]::GetCommandLineArgs() | Where-Object { $_ -match '^-noni(nteractive)?$' })
    } catch {
        $false
    }
}

function Split-InstallPlanByElevation {
    <#
    .SYNOPSIS
        Split an Install-Package plan into an admin batch and a user batch.
    .DESCRIPTION
        Each bundle entry's dependency closure (Resolve-PackageOrder) is
        classified with Test-PackageNeedsAdmin. A user package that an admin
        package depends on joins the admin batch, so the elevated child never
        waits on the second batch. Bare manifests always go to the admin
        batch: they are scripts that commonly change machine state, and the
        bucket's own notes say to install them elevated.

        Returns:
          Admin   - Entries (BundlePath, Bundle, Names, Skip), First and
                    Manifests for the elevated child; Labels for the prompt.
          User    - Entries and Manifests to run in this window.
          Total   - the number of packages and manifests in the plan.
    #>
    [OutputType([pscustomobject])]
    param(
        [object[]]$Entry = @(),
        [string[]]$Manifest = @(),
        [string[]]$First = @()
    )

    $adminEntries = [System.Collections.Generic.List[object]]::new()
    $userEntries  = [System.Collections.Generic.List[object]]::new()
    $labels       = [System.Collections.Generic.List[string]]::new()
    $total = 0

    foreach ($e in @($Entry | Where-Object { $_ })) {
        $pkgs = @($e.Packages)
        $names = @($e.Names | Where-Object { $_ })
        $skip = @($e.Skip | Where-Object { $_ })
        if ($pkgs.Count -eq 0) {
            # Nothing to classify (the bundle file is missing): leave it to the
            # in-place dispatch, which reports why.
            $userEntries.Add([pscustomobject]@{
                BundlePath = $e.BundlePath; Bundle = $e.Bundle; Names = $names; Skip = $skip; Packages = @()
            })
            continue
        }
        $orderArgs = @{ Packages = $pkgs }
        if ($names.Count) { $orderArgs['Name'] = $names }
        if ($skip.Count) { $orderArgs['Skip'] = $skip }
        # Resolve-PackageOrder emits its list as ONE array object: assign first.
        $ordered = Resolve-PackageOrder @orderArgs
        $ordered = @($ordered)
        $total += $ordered.Count

        $byName = @{}
        foreach ($p in $ordered) { $byName[$p.Name] = $p }
        $admin = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        $queue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($p in $ordered) { if (Test-PackageNeedsAdmin -Package $p) { $queue.Enqueue($p.Name) } }
        while ($queue.Count -gt 0) {
            $cur = $queue.Dequeue()
            if (-not $admin.Add($cur)) { continue }
            foreach ($dep in @($byName[$cur].DependsOn) + @($byName[$cur].Companions)) {
                if ($dep -and $byName.ContainsKey($dep)) { $queue.Enqueue($dep) }
            }
        }

        $adminNames = @($ordered | Where-Object { $admin.Contains($_.Name) } | ForEach-Object { $_.Name })
        $userNames  = @($ordered | Where-Object { -not $admin.Contains($_.Name) } | ForEach-Object { $_.Name })
        if ($adminNames.Count) {
            # Name exactly the admin packages; skip the rest of the closure.
            $adminEntries.Add([pscustomobject]@{
                BundlePath = $e.BundlePath; Bundle = $e.Bundle
                Names = $adminNames; Skip = @($skip) + $userNames
            })
            foreach ($n in $adminNames) { $labels.Add($n) }
        }
        if ($userNames.Count) {
            $userEntries.Add([pscustomobject]@{
                BundlePath = $e.BundlePath; Bundle = $e.Bundle
                Names = $userNames; Skip = @($skip) + $adminNames
                Packages = $ordered
            })
        }
    }

    $manifests = @($Manifest | Where-Object { $_ })
    $total += $manifests.Count
    foreach ($m in $manifests) { $labels.Add($m) }

    [pscustomobject]@{
        Admin = [pscustomobject]@{
            Entries   = $adminEntries.ToArray()
            First     = @($manifests | Where-Object { $First -contains $_ })
            Manifests = @($manifests | Where-Object { $First -notcontains $_ })
            Labels    = $labels.ToArray()
        }
        User = [pscustomobject]@{
            Entries   = $userEntries.ToArray()
            Manifests = @()
        }
        Total = $total
    }
}

function Read-ElevationChoice {
    <#
    .SYNOPSIS
        Ask once how to handle the packages that need admin: Elevate, Skip
        or Cancel. Never prompts in a session that cannot answer.
    #>
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Context,
        [Parameter(Mandatory)][string[]]$Label,
        [Parameter(Mandatory)][int]$Total
    )

    $list = $Label -join ', '
    if ($Context.Ssh) {
        throw "Install-Package: $($Label.Count) of $Total packages need admin ($list), and this SSH session is not elevated. Windows cannot show its admin prompt over SSH. Run 'sudo' for an elevated shell (or reconnect with the sudo key) and run the same Install-Package command there. Nothing was installed."
    }
    if (-not $Context.Interactive) {
        throw "Install-Package: $($Label.Count) of $Total packages need admin ($list), and this session is neither elevated nor interactive, so it cannot ask. Run it from an elevated shell, for example: sudo pwsh -NoProfile -Command `"Install-Package -Name ...`". Nothing was installed."
    }

    Write-Host ''
    Write-Host "$($Label.Count) of $Total packages need admin: $list."
    while ($true) {
        $answer = Read-Host '[Y] Elevate for these (one Windows prompt)  [S] Skip them  [N] Cancel  (default Y)'
        switch -Regex ([string]$answer) {
            '^\s*$|^\s*[Yy]' { return 'Elevate' }
            '^\s*[Ss]'       { return 'Skip' }
            '^\s*[Nn]'       { return 'Cancel' }
        }
    }
}

function Enable-InlineSudo {
    <#
    .SYNOPSIS
        Offer to turn Windows sudo on in inline mode; return whether it is on.
        One Windows prompt. A declined or cancelled offer returns $false.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][pscustomobject]$Context)

    $answer = Read-Host "Windows sudo is off, so the admin part would open in a separate window. Turn sudo on (inline mode) so it runs in this window? [Y/n]"
    if ($answer -and $answer -notmatch '^\s*[Yy]') { return $false }
    try {
        $p = Start-Process -FilePath $Context.SudoPath -ArgumentList 'config --enable normal' -Verb RunAs -Wait -PassThru -ErrorAction Stop
        if ($p.ExitCode -ne 0) { return $false }
    } catch {
        Write-Warning "Install-Package: sudo was not turned on ($($_.Exception.Message))."
        return $false
    }
    $mode = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' -Name Enabled -ErrorAction Ignore).Enabled
    return ([int]$mode -eq 3)
}

function Invoke-ElevatedProcess {
    <#
    .SYNOPSIS
        Run a pwsh -EncodedCommand elevated: through inline sudo in this
        window when -UseSudo, otherwise in a separate admin window. Returns
        the exit code. Wrapped so tests can mock it.
    #>
    [OutputType([int])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Context,
        [Parameter(Mandatory)][string]$EncodedCommand,
        [switch]$UseSudo
    )

    $PSNativeCommandUseErrorActionPreference = $false
    if ($UseSudo) {
        # Out-Host: show the child's output live instead of returning it.
        & $Context.SudoPath $Context.PwshPath -NoProfile -EncodedCommand $EncodedCommand | Out-Host
        return [int]$LASTEXITCODE
    }
    try {
        $p = Start-Process -FilePath $Context.PwshPath -ArgumentList @('-NoProfile', '-EncodedCommand', $EncodedCommand) -Verb RunAs -Wait -PassThru -ErrorAction Stop
        return [int]$p.ExitCode
    } catch {
        # A cancelled Windows prompt throws here.
        Write-Warning "Install-Package: the admin window did not start ($($_.Exception.Message))."
        return 1223
    }
}

function Invoke-ElevatedInstallBatch {
    <#
    .SYNOPSIS
        Run the admin batch in one elevated child and return its results as
        [PackageResult] rows. A child that did not finish (cancelled prompt,
        crash) yields a Failed row per admin item.
    #>
    [OutputType([PackageResult])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Context,
        [Parameter(Mandatory)][pscustomobject]$Admin,
        [string]$BucketPath,
        [switch]$NoUpgrade,
        [switch]$SkipCompletion
    )

    $work = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-elevate-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    $specPath = Join-Path $work 'spec.xml'
    $resultPath = Join-Path $work 'result.xml'
    $logPath = Join-Path $work 'transcript.txt'
    [pscustomobject]@{
        Entries        = $Admin.Entries
        First          = $Admin.First
        Manifests      = $Admin.Manifests
        BucketPath     = $BucketPath
        NoUpgrade      = [bool]$NoUpgrade
        SkipCompletion = [bool]$SkipCompletion
    } | Export-Clixml -LiteralPath $specPath

    $useSudo = $Context.SudoPath -and $Context.SudoMode -eq 3
    if (-not $useSudo -and $Context.SudoPath) {
        $useSudo = Enable-InlineSudo -Context $Context
    }

    $encoded = New-InstallSpecCommand -SpecPath $specPath -ResultPath $resultPath -LogPath $(if ($useSudo) { $null } else { $logPath })

    Write-Host ''
    Write-Host "Install-Package: installing the admin packages elevated ($(if ($useSudo) { 'sudo, this window' } else { 'separate admin window' }))..."
    $exit = Invoke-ElevatedProcess -Context $Context -EncodedCommand $encoded -UseSudo:$useSudo
    if (-not $useSudo -and (Test-Path -LiteralPath $logPath)) {
        Get-Content -LiteralPath $logPath | Write-Host
    }

    Write-Host "Install-Package: the elevated run finished (exit code $exit)."
    $why = if ($exit -eq 1223) { 'the Windows admin prompt was cancelled' } else { "the elevated run did not finish (exit code $exit; was the Windows prompt cancelled?)" }
    $rows = @(ConvertFrom-InstallSpecResult -ResultPath $resultPath -Label $Admin.Labels -Why $why -Bundle '(elevated)')
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore
    return $rows
}

function Invoke-AsSignedInUser {
    <#
    .SYNOPSIS
        Run a pwsh -EncodedCommand as the signed-in user, not elevated, and
        wait for it. Returns its exit code. Wrapped so tests can mock it.
    .DESCRIPTION
        A one-shot scheduled task with an Interactive logon runs in the
        signed-in user's session under their own (limited) token, so it needs
        no password. The child is hidden, so it runs -NonInteractive: a prompt
        fails instead of waiting unseen. The task is stopped and removed
        afterwards. The exit code is a [long]: Task Scheduler reports
        HRESULTs (0x8xxxxxxx) that do not fit an [int].
    #>
    [OutputType([long])]
    param(
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string]$PwshPath,
        [Parameter(Mandatory)][string]$EncodedCommand,
        [int]$TimeoutMinutes = 120,
        [int]$StartTimeoutSeconds = 60
    )
    $name = 'AsSignedInUser-' + [guid]::NewGuid().ToString('N')
    $path = '\ScoopBucket\'
    $action = New-ScheduledTaskAction -Execute $PwshPath -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand $EncodedCommand"
    $principal = New-ScheduledTaskPrincipal -UserId $User -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes $TimeoutMinutes)
    Register-ScheduledTask -TaskName $name -TaskPath $path -Action $action -Principal $principal -Settings $settings -Force | Out-Null
    try {
        Start-ScheduledTask -TaskName $name -TaskPath $path
        $started = Get-Date
        $deadline = $started.AddMinutes($TimeoutMinutes)
        while ($true) {
            Start-Sleep -Seconds 2
            $poll = [pscustomobject]@{
                State          = [string](Get-ScheduledTask -TaskName $name -TaskPath $path).State
                Info           = Get-ScheduledTaskInfo -TaskName $name -TaskPath $path
                ElapsedSeconds = ((Get-Date) - $started).TotalSeconds
                TimedOut       = (Get-Date) -ge $deadline
            }
            $status = Get-ScheduledTaskRunStatus -State $poll.State -LastRunTime $poll.Info.LastRunTime `
                -LastTaskResult $poll.Info.LastTaskResult -ElapsedSeconds $poll.ElapsedSeconds `
                -StartTimeoutSeconds $StartTimeoutSeconds -TimedOut:$poll.TimedOut
            if ($status.Done) { return $status.ExitCode }
        }
    } finally {
        Stop-ScheduledTask -TaskName $name -TaskPath $path -ErrorAction Ignore
        Unregister-ScheduledTask -TaskName $name -TaskPath $path -Confirm:$false -ErrorAction Ignore
    }
}

function Get-ScheduledTaskRunStatus {
    <#
    .SYNOPSIS
        One poll of a one-shot task: Done, and the exit code once done.
    .DESCRIPTION
        Still running (Running, or Queued after a first run) -> not done. Never started after the
        start timeout -> done, exit code -1.
        Ready with a run time -> done with LastTaskResult. A result of
        0x41301 (267009, "running") read just as the task ended -> not done
        yet; the next poll reads the final one. Timed out -> done, -2.
    #>
    param(
        [string]$State,
        [Nullable[datetime]]$LastRunTime,
        [long]$LastTaskResult,
        [double]$ElapsedSeconds,
        [int]$StartTimeoutSeconds = 60,
        [switch]$TimedOut
    )
    $ran = $null -ne $LastRunTime -and $LastRunTime -ge [datetime]'2000-01-01'
    # Queued before a first run counts as not started, so the start timeout
    # applies to it.
    if ($State -eq 'Running' -or ($ran -and ($State -eq 'Queued' -or $LastTaskResult -eq 267009))) {
        if ($TimedOut) { return [pscustomobject]@{ Done = $true; ExitCode = [long]-2 } }
        return [pscustomobject]@{ Done = $false; ExitCode = $null }
    }
    if (-not $ran) {
        if ($TimedOut -or $ElapsedSeconds -ge $StartTimeoutSeconds) { return [pscustomobject]@{ Done = $true; ExitCode = [long]-1 } }
        return [pscustomobject]@{ Done = $false; ExitCode = $null }
    }
    [pscustomobject]@{ Done = $true; ExitCode = [long]$LastTaskResult }
}

function Format-TaskExitCode {
    # A task exit code for messages: plain for small codes, hex for HRESULTs,
    # words for the two codes Invoke-AsSignedInUser makes up.
    param([long]$Code)
    switch ($Code) {
        -1 { return 'the task did not start' }
        -2 { return 'timed out' }
    }
    if ($Code -lt 0 -or $Code -gt 0xFFFF) { return 'exit code 0x{0:X8}' -f $Code }
    "exit code $Code"
}

function Get-HandoffRoot {
    # Where the hand-off folders go. Wrapped so tests can point it at TestDrive.
    Join-Path $env:ProgramData 'ScoopBucket\handoff'
}

function New-InstallSpecCommand {
    # The child's command line: import this module by its manifest and run
    # Invoke-InstallSpec, with a transcript the parent prints afterwards.
    param([string]$SpecPath, [string]$ResultPath, [string]$LogPath)
    $modulePath = Join-Path $ExecutionContext.SessionState.Module.ModuleBase 'MarkMichaelis.ScoopBucket.psd1'
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $transcript = if ($LogPath) { "Start-Transcript -LiteralPath $(& $q $LogPath) | Out-Null; " } else { '' }
    $command = "`$ErrorActionPreference = 'Stop'; $transcript" +
        "Import-Module $(& $q $modulePath); " +
        "& (Get-Module MarkMichaelis.ScoopBucket) { param(`$s, `$r) Invoke-InstallSpec -SpecPath `$s -ResultPath `$r } $(& $q $SpecPath) $(& $q $ResultPath); " +
        "exit 0"
    [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
}

function ConvertFrom-InstallSpecResult {
    # The child's saved rows as [PackageResult]; a Failed row per label when
    # the child left no result file.
    param([string]$ResultPath, [string[]]$Label, [string]$Why, [string]$Bundle)
    if (Test-Path -LiteralPath $ResultPath) {
        Import-Clixml -LiteralPath $ResultPath | ForEach-Object {
            [PackageResult]@{
                Operation = $_.Operation; Status = $_.Status; Name = $_.Name
                Installer = $_.Installer; Scope = $_.Scope; Id = $_.Id; Bundle = $_.Bundle
                VersionFrom = $_.VersionFrom; VersionTo = $_.VersionTo; Reason = $_.Reason
            }
        }
    } else {
        foreach ($l in $Label) { New-BundleDispatchFailure -Bundle $Bundle -Name $l -Message "Not installed: $Why." }
    }
}

function Invoke-SignedInUserInstallBatch {
    <#
    .SYNOPSIS
        Install the user packages as the signed-in user, when this window is
        elevated as another account (#630). Returns [PackageResult] rows.
    .DESCRIPTION
        The hand-off folder sits under ProgramData, where both accounts can
        reach it, and the signed-in user gets Modify on it.
    #>
    [OutputType([PackageResult])]
    param(
        [Parameter(Mandatory)][pscustomobject]$Context,
        [Parameter(Mandatory)][pscustomobject]$Batch,
        [string]$BucketPath,
        [switch]$NoUpgrade,
        [switch]$SkipCompletion
    )
    # Only SYSTEM, Administrators and the signed-in user may touch the spec:
    # the child loads the bundle scripts it names. The folder is created with
    # that ACL in one step, so nobody can drop a file in first. SIDs, not
    # names, so lookups cannot fail on the way.
    $root = Get-HandoffRoot
    if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root -Force | Out-Null }
    $work = Join-Path $root ([guid]::NewGuid().ToString('N'))
    try {
        $userSid = ([System.Security.Principal.NTAccount]$Context.SignedInUser).Translate([System.Security.Principal.SecurityIdentifier])
        $acl = [System.Security.AccessControl.DirectorySecurity]::new()
        $acl.SetAccessRuleProtection($true, $false)
        $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
        foreach ($rule in @(
                @([System.Security.Principal.SecurityIdentifier]::new('S-1-5-18'), 'FullControl'),
                @([System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544'), 'FullControl'),
                @($userSid, 'Modify'))) {
            $acl.AddAccessRule([System.Security.AccessControl.FileSystemAccessRule]::new(
                $rule[0], [System.Security.AccessControl.FileSystemRights]$rule[1], $inherit, 'None', 'Allow'))
        }
        [void][System.IO.FileSystemAclExtensions]::CreateDirectory($acl, $work)
        $specPath = Join-Path $work 'spec.xml'
        $resultPath = Join-Path $work 'result.xml'
        $logPath = Join-Path $work 'transcript.txt'
        [pscustomobject]@{
            Entries = @($Batch.Entries | Select-Object BundlePath, Bundle, Names, Skip); First = @(); Manifests = @()
            BucketPath = $BucketPath; NoUpgrade = [bool]$NoUpgrade; SkipCompletion = [bool]$SkipCompletion
        } | Export-Clixml -LiteralPath $specPath
        $encoded = New-InstallSpecCommand -SpecPath $specPath -ResultPath $resultPath -LogPath $logPath

        Write-Host ''
        Write-Host "Install-Package: this window runs as $($Context.CurrentUser); installing the per-user packages as $($Context.SignedInUser)..."
        $exit = Invoke-AsSignedInUser -User $Context.SignedInUser -PwshPath $Context.PwshPath -EncodedCommand $encoded
        if (Test-Path -LiteralPath $logPath) { Get-Content -LiteralPath $logPath | Write-Host }
        Write-Host "Install-Package: the run as $($Context.SignedInUser) finished ($(Format-TaskExitCode $exit))."
        ConvertFrom-InstallSpecResult -ResultPath $resultPath -Label $Batch.Labels -Bundle '(signed-in user)' `
            -Why "the run as $($Context.SignedInUser) did not finish ($(Format-TaskExitCode $exit))"
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore
    }
}

function Register-BucketModuleForSignedInUser {
    <#
    .SYNOPSIS
        Run Register-BucketModule.ps1 so the profile import lands in the
        signed-in user's profile (#630), for install.ps1.
    .DESCRIPTION
        Same account (the usual case): runs it here. Elevated as another
        account: creates the junction here (it may need admin), with the
        profile step pointed at a throw-away file, then runs the script again
        as the signed-in user, where the junction is already current and only
        the profile import is written.
    #>
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [Parameter(Mandatory)][string]$ScoopRoot
    )
    $ctx = Get-ElevationContext
    if (-not $ctx.OtherAccount) {
        & $ScriptPath -ScoopRoot $ScoopRoot
        return
    }
    $scratch = Join-Path ([System.IO.Path]::GetTempPath()) ("ScoopBucket-profile-" + [guid]::NewGuid().ToString('N') + '.ps1')
    try {
        & $ScriptPath -ScoopRoot $ScoopRoot -ProfilePath $scratch
    } finally {
        Remove-Item -LiteralPath $scratch -Force -ErrorAction Ignore
    }
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $command = "`$ErrorActionPreference = 'Stop'; & $(& $q $ScriptPath) -ScoopRoot $(& $q $ScoopRoot); exit 0"
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))
    Write-Host "Registering the bucket module in $($ctx.SignedInUser)'s PowerShell profile..."
    $exit = Invoke-AsSignedInUser -User $ctx.SignedInUser -PwshPath $ctx.PwshPath -EncodedCommand $encoded -TimeoutMinutes 5
    if ($exit -ne 0) {
        Write-Warning "Registering the bucket module for $($ctx.SignedInUser) failed ($(Format-TaskExitCode $exit)). Run it later as that user: & '$ScriptPath'"
    }
}

function Invoke-InstallSpec {
    <#
    .SYNOPSIS
        The elevated child's side: install the admin batch and save every
        result row for the parent window.
    #>
    param(
        [Parameter(Mandatory)][string]$SpecPath,
        [Parameter(Mandatory)][string]$ResultPath
    )

    $spec = Import-Clixml -LiteralPath $SpecPath
    $rows = [System.Collections.Generic.List[object]]::new()
    $common = @{ NoUpgrade = [bool]$spec.NoUpgrade; SkipCompletion = [bool]$spec.SkipCompletion; IncludeUnchanged = $true; ErrorAction = 'Continue' }
    if ($spec.BucketPath) { $common['BucketPath'] = $spec.BucketPath }

    $runManifests = {
        param([string[]]$Names)
        if (@($Names | Where-Object { $_ }).Count -eq 0) { return }
        try {
            # Keep result rows; show everything else (scoop's own output) as it runs.
            Install-Package -Name $Names @common | ForEach-Object {
                if ($_ -and $_.GetType().Name -eq 'PackageResult') { $rows.Add($_) } else { $_ | Out-Host }
            }
        } catch {
            foreach ($n in $Names) { $rows.Add((New-BundleDispatchFailure -Bundle '(manifest)' -Name $n -Message $_.Exception.Message)) }
        }
    }

    . $runManifests @($spec.First)
    foreach ($e in @($spec.Entries)) {
        try {
            $pkgs = @(Get-BundlePackageObjects -BundlePath $e.BundlePath)
            Invoke-PackageInstall -Packages $pkgs -Bundle $e.Bundle -Name @($e.Names) -Skip @($e.Skip) `
                -NoUpgrade:$common.NoUpgrade -SkipCompletion:$common.SkipCompletion -ErrorAction Continue | ForEach-Object {
                if ($_ -and $_.GetType().Name -eq 'PackageResult') { $rows.Add($_) } else { $_ | Out-Host }
            }
        } catch {
            $rows.Add((New-BundleDispatchFailure -Bundle $e.Bundle -Message $_.Exception.Message))
        }
    }
    . $runManifests @($spec.Manifests)

    $rows | Select-Object Operation, Status, Name, Installer, Scope, Id, Bundle, VersionFrom, VersionTo, Reason |
        Export-Clixml -LiteralPath $ResultPath
}
