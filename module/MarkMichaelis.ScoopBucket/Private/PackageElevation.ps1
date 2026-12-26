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

# Custom packages whose installer needs admin (#732). By name: a [Package]
# property would be rejected by a window that already loaded the old class.
$script:AdminCustomPackages = @('Send to Kindle')

function Test-PackageNeedsAdmin {
    <#
    .SYNOPSIS
        Whether installing this package needs an elevated (admin) process.
    .DESCRIPTION
        scoop and winget at 'global'/'machine' scope (the default) install
        machine-wide; Chocolatey always does. The Microsoft Store, per-user
        scope, npm global, dotnet tools and custom installers do not, except
        the custom packages in $AdminCustomPackages.
    #>
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Package)

    $scope = if ($Package.Scope) { [string]$Package.Scope } else { 'global' }
    switch ([string]$Package.Installer) {
        'choco'  { return $true }
        'scoop'  { return $scope -ne 'user' }
        'winget' { return ([string]$Package.Source -ne 'msstore') -and $scope -ne 'user' }
        'custom' { return $Package.Name -in $script:AdminCustomPackages }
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
    [pscustomobject]@{
        # Off Windows there is no admin prompt to elevate through: treat the
        # session as elevated so nothing is split or asked.
        Elevated    = [bool](Test-IsElevated) -or ($IsWindows -eq $false)
        Interactive = [bool](Test-ElevationPromptAvailable)
        Ssh         = [bool]($env:SSH_CONNECTION -or $env:SSH_CLIENT)
        SudoPath    = if ($hasSudo) { $sudoPath } else { $null }
        # sudo.exe's mode: 0 off, 1 new window, 2 input disabled, 3 inline.
        SudoMode    = if ($null -ne $sudoMode) { [int]$sudoMode } else { $null }
        PwshPath    = (Get-Process -Id $PID).Path
    }
}

function Test-CIRun {
    <#
    .SYNOPSIS
        Whether this is a CI run: $env:CI set, and not 'false' or '0'.
    #>
    [OutputType([bool])]
    param()
    [bool]($env:CI -and $env:CI -notin 'false', '0')
}

function Test-NonInteractiveArgument {
    <#
    .SYNOPSIS
        Whether a command-line argument is pwsh's -NonInteractive, spelled out
        or shortened as pwsh accepts it (down to -noni).
    #>
    [OutputType([bool])]
    param([AllowEmptyString()][string]$Argument)
    if ($Argument -notmatch '^(?:--?|/)(noni[a-z]*)$') { return $false }
    'noninteractive'.StartsWith($Matches[1], [System.StringComparison]::OrdinalIgnoreCase)
}

function Test-ElevationPromptAvailable {
    <#
    .SYNOPSIS
        Whether Read-Host can get an answer: a user session, input not
        redirected, pwsh not started with -NonInteractive (or a short form of
        it), and not a CI run. Looser than the picker's check, which also
        needs the console host.
    #>
    [OutputType([bool])]
    param()
    if (Test-CIRun) { return $false }
    try {
        [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
            -not ([Environment]::GetCommandLineArgs() | Where-Object { Test-NonInteractiveArgument $_ })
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
        waits on the second batch. A companion of an admin package joins it
        too (a custom companion such as the Az module needs admin but is not
        classified as such), unless the companion declares Scope 'user': it
        installs after its owner, so a per-user companion (such as an add-in
        that opens a browser and reads the user's profile) stays in this
        window (#663). Bare manifests always go to the admin
        batch: they are scripts that commonly change machine state, and the
        bucket's own notes say to install them elevated.

        An app installed another way (#699) needs no admin: nothing will be
        installed. It stays in this window, whose account also sees its own
        per-user apps; the elevated child may run as another account. -App
        (Get-InstalledAppRow) and -EngineRoot feed that check;
        -InstalledManifest names the bare manifests it holds for.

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
        [string[]]$First = @(),
        [string[]]$InstalledManifest = @(),
        [AllowNull()][AllowEmptyCollection()][object[]]$App,
        [AllowNull()][hashtable]$EngineRoot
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
            if ($admin.Contains($cur) -or (Find-OtherInstall -Package $byName[$cur] -App $App -EngineRoot $EngineRoot)) { continue }
            if (-not $admin.Add($cur)) { continue }
            foreach ($dep in @($byName[$cur].DependsOn)) {
                if ($dep -and $byName.ContainsKey($dep)) { $queue.Enqueue($dep) }
            }
            foreach ($comp in @($byName[$cur].Companions)) {
                if ($comp -and $byName.ContainsKey($comp) -and [string]$byName[$comp].Scope -ne 'user') { $queue.Enqueue($comp) }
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
    $inPlace = @($manifests | Where-Object { $InstalledManifest -contains $_ })
    $manifests = @($manifests | Where-Object { $InstalledManifest -notcontains $_ })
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
            Manifests = $inPlace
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
        Removals       = $Admin.Removals
        Moves          = $Admin.Moves
        BucketPath     = $BucketPath
        NoUpgrade      = [bool]$NoUpgrade
        SkipCompletion = [bool]$SkipCompletion
    } | Export-Clixml -LiteralPath $specPath -Depth 5

    $useSudo = $Context.SudoPath -and $Context.SudoMode -eq 3
    if (-not $useSudo -and $Context.SudoPath) {
        $useSudo = Enable-InlineSudo -Context $Context
    }

    $modulePath = Join-Path $ExecutionContext.SessionState.Module.ModuleBase 'MarkMichaelis.ScoopBucket.psd1'
    $q = { param($s) "'" + ($s -replace "'", "''") + "'" }
    $transcript = if ($useSudo) { '' } else { "Start-Transcript -LiteralPath $(& $q $logPath) | Out-Null; " }
    $command = "`$ErrorActionPreference = 'Stop'; $transcript" +
        "Import-Module $(& $q $modulePath); " +
        "& (Get-Module MarkMichaelis.ScoopBucket) { param(`$s, `$r) Invoke-InstallSpec -SpecPath `$s -ResultPath `$r } $(& $q $specPath) $(& $q $resultPath); " +
        "exit 0"
    $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($command))

    Write-Host ''
    Write-Host "Install-Package: running the admin steps elevated ($(if ($useSudo) { 'sudo, this window' } else { 'separate admin window' }))..."
    $exit = Invoke-ElevatedProcess -Context $Context -EncodedCommand $encoded -UseSudo:$useSudo
    if (-not $useSudo -and (Test-Path -LiteralPath $logPath)) {
        Get-Content -LiteralPath $logPath | Write-Host
    }

    Write-Host "Install-Package: the elevated run finished (exit code $exit)."
    $rows = @()
    if (Test-Path -LiteralPath $resultPath) {
        $rows = @(Import-Clixml -LiteralPath $resultPath | ForEach-Object {
            [PackageResult]@{
                Operation = $_.Operation; Status = $_.Status; Name = $_.Name
                Installer = $_.Installer; Scope = $_.Scope; Id = $_.Id; Bundle = $_.Bundle
                VersionFrom = $_.VersionFrom; VersionTo = $_.VersionTo; Reason = $_.Reason
            }
        })
    } else {
        $why = if ($exit -eq 1223) { 'the Windows admin prompt was cancelled' } else { "the elevated run did not finish (exit code $exit; was the Windows prompt cancelled?)" }
        foreach ($label in $Admin.Labels) {
            $rows += New-BundleDispatchFailure -Bundle '(elevated)' -Name $label -Message "Not installed: $why."
        }
        foreach ($label in @($Admin.Moves.Labels | Where-Object { $_ })) {
            $rows += New-BundleDispatchFailure -Bundle '(elevated)' -Name $label -Message $(if ($exit -eq 1223) { "Not moved: $why." } else { "The move did not finish: $why Check whether $label is still there." })
        }
        foreach ($label in @($Admin.Removals.Labels | Where-Object { $_ })) {
            $rows += New-BundleDispatchFailure -Bundle '(elevated)' -Name $label -Operation 'Uninstall' -Message "Not uninstalled: $why."
        }
    }
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore
    return $rows
}

function Invoke-InstallSpec {
    <#
    .SYNOPSIS
        The elevated child's side: uninstall what the picker marked (#697),
        move what it marked to be moved (#727), install the admin batch, and save every result row for the parent
        window.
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

    if ($spec.Removals) {
        foreach ($row in @(Invoke-RemovalBatch -Batch $spec.Removals -SkipCompletion:$common.SkipCompletion)) { $rows.Add($row) }
    }
    . $runManifests @($spec.First)
    if ($spec.Moves) {
        foreach ($row in @(Invoke-MoveBatch -Batch $spec.Moves -NoUpgrade:$common.NoUpgrade -SkipCompletion:$common.SkipCompletion)) { $rows.Add($row) }
    }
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
