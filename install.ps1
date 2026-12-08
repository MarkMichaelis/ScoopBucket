<#
.SYNOPSIS
    Bootstrap a machine: install Chocolatey, Scoop and PowerShell 7, register
    this bucket, then open the package list to choose what to install (#543).

.DESCRIPTION
    Intended to be run directly from the repo:

        iex (irm https://raw.githubusercontent.com/MarkMichaelis/ScoopBucket/main/install.ps1)

    Engine presence is probed with Test-EngineInstalled, which deliberately
    ignores PowerShell functions and aliases. The MarkMichaelis.ScoopBucket
    module exports `scoop` and `choco` wrapper FUNCTIONS, and Get-Command's
    module auto-discovery finds them through PSModulePath even in a shell
    that never imported the module -- so a bare `Get-Command scoop` reports
    "installed" on a machine with no scoop at all and the bootstrap silently
    skips the install (issue #432).

    The script is self-contained on purpose: it runs before the module (and
    therefore before Update-PathFromRegistry / PathUtilities.ps1) exists on
    the machine, so the few helpers it needs are duplicated here.
#>

if ((Get-ExecutionPolicy) -eq 'Restricted') {
  Set-ExecutionPolicy Bypass -Scope Process -Force
}

#region Helpers

function Test-IsElevated {
  <#
  .SYNOPSIS
      Is this process elevated? Mirrors the module's Test-IsElevated, which
      is not available during bootstrap.
  #>
  [OutputType([bool])]
  [CmdletBinding()]
  param()
  try {
    $current = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($current)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
  } catch {
    return $false
  }
}

function Get-ElevatedRelaunchHost {
  <#
  .SYNOPSIS
      Pick the PowerShell executable to relaunch in.
  .DESCRIPTION
      Pure. Stays in the PowerShell the user is running. Store pwsh reports
      a versioned path under Program Files\WindowsApps that is not a
      dependable launch target, and a host that is not PowerShell cannot
      take the relaunch arguments, so both go by the edition's name instead.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter()][AllowNull()][AllowEmptyString()][string]$HostPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Edition
  )
  if ($HostPath -and $HostPath -notmatch '\\WindowsApps\\' -and
    [System.IO.Path]::GetFileNameWithoutExtension($HostPath) -in 'pwsh', 'powershell') {
    return $HostPath
  }
  if ($Edition -eq 'Core') { return 'pwsh.exe' }
  'powershell.exe'
}

function Get-ElevatedRelaunchStartInfo {
  <#
  .SYNOPSIS
      Build the Start-Process splat for the relaunch.
  .DESCRIPTION
      Pure. A run inside Windows Terminal comes back in Windows Terminal.
  #>
  [OutputType([hashtable])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ShellPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ShellArgument,
    [Parameter(Mandatory)][bool]$InTerminal
  )
  if (-not $InTerminal) { return @{ FilePath = $ShellPath; ArgumentList = $ShellArgument } }
  # wt reads a bare ';' as a separator between its own subcommands.
  @{ FilePath = 'wt.exe'; ArgumentList = "new-tab -- `"$ShellPath`" $($ShellArgument -replace ';', '\;')" }
}

function Get-ElevatedRelaunchArgument {
  <#
  .SYNOPSIS
      Build the command line that re-runs a saved copy of this bootstrap.
  .DESCRIPTION
      Pure. -NoExit keeps the elevated window open so its outcome can be
      read. A file is required: an elevated command that downloads and runs
      a script is what Defender blocks as ClickFix (issue #502).
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScriptPath
  )
  "-NoExit -NoProfile -ExecutionPolicy Bypass -File `"$ScriptPath`""
}

function Confirm-ElevatedRelaunch {
  <#
  .SYNOPSIS
      Ask whether to relaunch elevated.
  .DESCRIPTION
      A host that cannot prompt throws; that counts as declined, because
      nothing may raise an admin prompt the user did not agree to.
  #>
  [OutputType([bool])]
  [CmdletBinding()]
  param()
  $choices = [System.Management.Automation.Host.ChoiceDescription[]]@('&Yes', '&No')
  try {
    $choice = $Host.UI.PromptForChoice(
      'Administrator rights required',
      'This installer needs an elevated shell. Relaunch it in a new window? Windows will show an admin prompt.',
      $choices, 0)
  } catch {
    return $false
  }
  $choice -eq 0
}

function Invoke-ElevationGate {
  <#
  .SYNOPSIS
      Returns $true when this run may continue, $false when an elevated
      relaunch took over.
  .DESCRIPTION
      Everything below the gate needs an elevated shell, so it runs before
      the first change to the machine. Throws when no elevated run will
      happen, which includes every `iex (irm ...)` run: it has no file to
      relaunch (issue #502). The caller stops with `return`: `exit` would
      close the shell that ran `iex`.
  #>
  [OutputType([bool])]
  [CmdletBinding()]
  param(
    [Parameter()][AllowNull()][AllowEmptyString()][string]$ScriptPath
  )
  if (Test-IsElevated) { return $true }
  $guidance = 'Nothing was changed. Open an elevated shell (Run as administrator) and run this installer again.'
  if (-not $ScriptPath -or -not (Confirm-ElevatedRelaunch)) { throw $guidance }
  $start = Get-ElevatedRelaunchStartInfo `
    -ShellPath (Get-ElevatedRelaunchHost -HostPath (Get-Process -Id $PID).Path -Edition $PSVersionTable.PSEdition) `
    -ShellArgument (Get-ElevatedRelaunchArgument -ScriptPath $ScriptPath) `
    -InTerminal ([bool]$env:WT_SESSION -and (Test-EngineInstalled 'wt'))
  try {
    Start-Process @start -Verb RunAs -ErrorAction Stop
  } catch {
    throw "$guidance The relaunch failed: $($_.Exception.Message)"
  }
  Write-Host "Continuing elevated in a new window: $($start.FilePath) $($start.ArgumentList)" -ForegroundColor Cyan
  $false
}

function Test-EngineInstalled {
  <#
  .SYNOPSIS
      Is the named package engine installed as a real executable/script?
  .DESCRIPTION
      Restricted to Application / ExternalScript on purpose: a Function or
      Alias (notably this repo's own `scoop` / `choco` wrappers) must never
      satisfy an "is the engine installed?" probe. See issue #432.
  .EXAMPLE
      if (-not (Test-EngineInstalled 'scoop')) { ... }
  #>
  [OutputType([bool])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Name
  )
  [bool](Get-Command -Name $Name -CommandType Application, ExternalScript -ErrorAction Ignore)
}

function Select-EngineCommandPath {
  <#
  .SYNOPSIS
      Pick which resolved command to invoke for an engine.
  .DESCRIPTION
      Pure: operates on already-resolved command objects. Prefers an
      ExternalScript (scoop.ps1) over a native shim (scoop.cmd) so the
      engine keeps emitting objects instead of text -- `scoop bucket list`
      and `scoop list` are consumed as objects below. Returns $null when
      nothing resolved.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter()][AllowNull()][AllowEmptyCollection()][object[]]$Candidate
  )
  if (-not $Candidate) { return $null }
  $ordered = @($Candidate | Where-Object { $_.CommandType -eq 'ExternalScript' }) +
  @($Candidate | Where-Object { $_.CommandType -ne 'ExternalScript' })
  $ordered | Select-Object -First 1 -ExpandProperty Source
}

function Resolve-EnginePath {
  <#
  .SYNOPSIS
      Resolve an engine's real executable/script path, or $null.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Name
  )
  Select-EngineCommandPath -Candidate @(
    Get-Command -Name $Name -CommandType Application, ExternalScript -ErrorAction Ignore
  )
}

function Get-RequiredEnginePath {
  <#
  .SYNOPSIS
      Resolve an engine's real executable/script path or throw.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Name
  )
  $path = Resolve-EnginePath -Name $Name
  if (-not $path) {
    throw "'$Name' is not installed or not on PATH; cannot continue. Open a new shell and re-run."
  }
  $path
}

function Resolve-ScoopRoot {
  <#
  .SYNOPSIS
      Compute the scoop root from the SCOOP value and ProgramData path.
  .DESCRIPTION
      Intentionally NOT the module's same-named Resolve-ScoopRoot: this one
      is pure (both inputs are passed in) and does no discovery, because
      the bootstrap runs before the module exists. Do not dot-source both
      into one session.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter()][AllowNull()][AllowEmptyString()][string]$ScoopEnvValue,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ProgramDataPath
  )
  if ($ScoopEnvValue) { return $ScoopEnvValue }
  Join-Path $ProgramDataPath 'scoop'
}

function Get-EngineInstallState {
  <#
  .SYNOPSIS
      Classify an engine as Installed, Unlinked, Orphaned, or Missing.
  .DESCRIPTION
      Pure: all filesystem/command facts are passed in. PayloadExists is the
      engine's own install under its root: apps\scoop for scoop,
      bin\choco.exe for Chocolatey.

      Orphaned is the state seen in the wild -- a populated root (for scoop,
      leftover apps\ and shims\) with NO payload. Both upstream installers
      refuse a populated root (scoop hard-fails with Deny-Install "'<dir>'
      exists and is not empty"; Chocolatey warns and returns), so the root
      must be moved aside before installing.

      Unlinked keeps that destructive path away from a working install:
      the payload is present but the command does not resolve (a shell whose
      $env:Path predates the install, a damaged shim). Moving that root
      aside would relocate every global app, persist\ and bucket, so the
      only safe response is to repair PATH and report.

      The scoop probe is deliberately apps\scoop rather than the module's
      apps\scoop\current: a false negative here costs a moved root, so the
      broader check is the conservative one.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][bool]$CommandFound,
    [Parameter(Mandatory)][bool]$PayloadExists,
    [Parameter(Mandatory)][bool]$RootExists,
    [Parameter(Mandatory)][bool]$RootIsEmpty
  )
  if ($PayloadExists) {
    return $(if ($CommandFound) { 'Installed' } else { 'Unlinked' })
  }
  if ($RootExists -and -not $RootIsEmpty) { return 'Orphaned' }
  'Missing'
}

function Get-EngineRootBackupPath {
  <#
  .SYNOPSIS
      Sibling path an orphaned engine root is moved to.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Root,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Timestamp
  )
  "$($Root.TrimEnd('\', '/')).orphaned-$Timestamp"
}

function Merge-PathValue {
  <#
  .SYNOPSIS
      Combine the Machine and User PATH values, de-duped, order preserved.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter()][AllowNull()][AllowEmptyString()][string]$MachinePath,
    [Parameter()][AllowNull()][AllowEmptyString()][string]$UserPath
  )
  $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
  $unique = foreach ($part in ((@($MachinePath, $UserPath) -join ';') -split ';')) {
    if ($part -and $seen.Add($part)) { $part }
  }
  $unique -join ';'
}

function Update-PathFromRegistry {
  <#
  .SYNOPSIS
      Refresh $env:Path from the Machine + User registry hives.
  .DESCRIPTION
      An installer that drops a new shim folder onto Machine PATH leaves
      this process with the stale cached value, so a freshly installed
      engine is not resolvable until PATH is re-read. Mirrors the module's
      Update-PathFromRegistry, which is not available during bootstrap.
  #>
  [CmdletBinding()]
  param()
  try {
    $merged = Merge-PathValue `
      -MachinePath ([Environment]::GetEnvironmentVariable('Path', 'Machine')) `
      -UserPath ([Environment]::GetEnvironmentVariable('Path', 'User'))
    # Never blank PATH: the Machine/User hives are Windows-only, and an
    # empty merge would leave the rest of the run with nothing to resolve.
    if ($merged) { $env:Path = $merged }
  } catch {
    Write-Warning "Could not refresh PATH from the registry: $($_.Exception.Message)"
  }
}

function Test-DirectoryEmpty {
  <#
  .SYNOPSIS
      Is the path missing or an empty directory?
  .DESCRIPTION
      Fails closed: a directory that cannot be enumerated (access denied)
      is reported as NOT empty. Reading the empty result of a failed
      enumeration as "empty" would walk a populated, locked-down scoop root
      straight past the orphan handling.
  #>
  [OutputType([bool])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Path
  )
  if (-not (Test-Path -LiteralPath $Path)) { return $true }
  $enumerationError = $null
  $entries = @(Get-ChildItem -LiteralPath $Path -Force `
      -ErrorAction SilentlyContinue -ErrorVariable enumerationError)
  if ($enumerationError) {
    Write-Warning "Could not enumerate '$Path' ($($enumerationError[0].Exception.Message)); treating it as non-empty."
    return $false
  }
  -not $entries.Count
}

function Move-OrphanedEngineRoot {
  <#
  .SYNOPSIS
      Move an orphaned engine root to a timestamped sibling path.
  .DESCRIPTION
      Returns $true only when the root is actually out of the way, so the
      caller can skip the install rather than run the upstream installer
      against a still-populated root, which it would refuse.
  #>
  [OutputType([bool])]
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Root
  )
  $backup = Get-EngineRootBackupPath -Root $Root -Timestamp (Get-Date -Format 'yyyyMMdd-HHmmss')
  if (-not $PSCmdlet.ShouldProcess($Root, "Move orphaned engine root to '$backup'")) { return $false }
  Write-Warning "'$Root' exists but holds no working install; moving it to '$backup' so the installer can proceed."
  try {
    Move-Item -LiteralPath $Root -Destination $backup -Force -ErrorAction Stop
  } catch {
    throw "Could not move '$Root' aside to '$backup': $($_.Exception.Message). Close anything running out of that directory, re-run elevated, and try again."
  }
  $true
}

function Add-MachinePathEntry {
  <#
  .SYNOPSIS
      Append a directory to the Machine PATH if it is not there already.
  .DESCRIPTION
      Works on the raw registry value: [Environment]::GetEnvironmentVariable
      expands %SystemRoot%-style entries, and writing that back would bake
      them into PATH. The temporary variable exists only to broadcast the
      change to new shells, which a direct registry write does not do.
  #>
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Entry
  )
  if (-not $PSCmdlet.ShouldProcess('Machine PATH', "Add '$Entry'")) { return }
  $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
    'SYSTEM\CurrentControlSet\Control\Session Manager\Environment', $true)
  try {
    $current = [string]$key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $updated = Merge-PathValue -MachinePath $current -UserPath $Entry
    if ($updated -eq $current.Trim(';')) { return }
    $key.SetValue('Path', $updated, [Microsoft.Win32.RegistryValueKind]::ExpandString)
  } finally {
    $key.Close()
  }
  [Environment]::SetEnvironmentVariable('ScoopBucketPathRefresh', '1', 'Machine')
  [Environment]::SetEnvironmentVariable('ScoopBucketPathRefresh', $null, 'Machine')
}

function Invoke-ChocolateyInstaller {
  <#
  .SYNOPSIS
      Download and run Chocolatey's upstream installer.
  #>
  [CmdletBinding()]
  param()
  [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
  Invoke-Expression ((New-Object System.Net.WebClient).DownloadString('https://chocolatey.org/install.ps1'))
}

function Install-ChocolateyEngine {
  <#
  .SYNOPSIS
      Install Chocolatey into $Root, clearing the way for its installer.
  .DESCRIPTION
      The upstream installer refuses whenever $Root exists, even empty, and
      refuses by returning rather than throwing -- so a stale root must be
      gone before it runs, and the caller must verify choco afterwards.
  #>
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Root,
    [Parameter(Mandatory)][ValidateSet('Installed', 'Unlinked', 'Orphaned', 'Missing')][string]$State
  )
  if ($State -eq 'Installed') { return }
  if ($State -eq 'Unlinked') {
    # bin\choco.exe is present: Chocolatey IS installed, only off PATH. Never
    # move or reinstall -- that would strand every package under lib\.
    $bin = Join-Path $Root 'bin'
    Write-Warning "Chocolatey is installed at '$Root' but '$bin' is not on PATH; adding it instead of reinstalling."
    Add-MachinePathEntry -Entry $bin
    $env:Path = Merge-PathValue -MachinePath $env:Path -UserPath $bin
    return
  }
  # A root that was not moved aside must not be handed to the installer.
  if ($State -eq 'Orphaned' -and -not (Move-OrphanedEngineRoot -Root $Root)) { return }
  if (-not $PSCmdlet.ShouldProcess($Root, 'Install Chocolatey')) { return }
  # Missing can still mean an empty root, which the installer also refuses.
  if (Test-Path -LiteralPath $Root) { Remove-Item -LiteralPath $Root -Force -ErrorAction Stop }
  Invoke-ChocolateyInstaller
  Update-PathFromRegistry
}

function Install-ScoopEngine {
  <#
  .SYNOPSIS
      Install scoop into $Root, moving an orphaned root aside first.
  #>
  [CmdletBinding(SupportsShouldProcess)]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Root,
    [Parameter(Mandatory)][ValidateSet('Installed', 'Unlinked', 'Orphaned', 'Missing')][string]$State
  )
  if ($State -eq 'Installed') { return }
  if ($State -eq 'Unlinked') {
    # apps\scoop is present: scoop IS installed, only unreachable from this
    # process. Never move or reinstall -- that would relocate a working
    # install, global apps and persist\ included.
    Write-Warning "scoop is installed at '$Root' but does not resolve on PATH; refreshing PATH instead of reinstalling."
    Update-PathFromRegistry
    return
  }
  # A root that was not moved aside must not be handed to the installer.
  if ($State -eq 'Orphaned' -and -not (Move-OrphanedEngineRoot -Root $Root)) { return }
  if (-not $PSCmdlet.ShouldProcess($Root, 'Install scoop')) { return }
  $env:SCOOP = $Root
  [Environment]::SetEnvironmentVariable('SCOOP', $env:SCOOP, 'Machine')
  Invoke-Expression "& {$(Invoke-RestMethod get.scoop.sh)} -RunAsAdmin"
  Update-PathFromRegistry
}

function Install-BootstrapGit {
  <#
  .SYNOPSIS
      Put a temporary git on the machine if there is none.
  .DESCRIPTION
      `scoop bucket add` needs git, and the bundle that declares the real Git
      package lives in a bucket. main/mingit breaks that cycle: unlike main/git
      it unpacks without scoop's 7zip, whose `7z` would collide with the winget
      7-Zip package. The Git package (OS Base Packages, checked by default in
      the package list) names main/mingit as its predecessor, so installing it
      replaces this copy.
      --no-update-scoop: a fresh scoop counts as outdated, and its self-update
      needs git, so without it scoop prints a red "Scoop uses Git to update
      itself" error before installing mingit (#622).
  .PARAMETER ScoopPath
      Path to the real scoop executable/script, from Get-RequiredEnginePath.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScoopPath
  )
  if (Test-EngineInstalled 'git') { return }
  & $ScoopPath install -g --no-update-scoop main/mingit
  Update-PathFromRegistry
  if (-not (Test-EngineInstalled 'git')) {
    throw "git is still not available after 'scoop install -g main/mingit'; buckets cannot be added. See the scoop output above."
  }
}

function Resolve-PowerShellPath {
  <#
  .SYNOPSIS
      Path to PowerShell 7, or $null. Prefers the MSI build (#281).
  .DESCRIPTION
      A Store pwsh under WindowsApps does not count: it is the sealed MSIX
      build that #281 avoids, so the MSI still gets installed beside it.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param()
  $msi = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'
  if (Test-Path -LiteralPath $msi) { return $msi }
  $onPath = Resolve-EnginePath -Name 'pwsh'
  if ($onPath -and $onPath -notmatch '\\WindowsApps\\') { return $onPath }
  $null
}

function Select-PowerShellMsiVersion {
  <#
  .SYNOPSIS
      Newest PowerShell version in the MSI release line, or $null.
  .DESCRIPTION
      Pure. PowerShell 7.7 ships only an MSIX bundle, so winget's newest
      Microsoft.PowerShell cannot be installed as the MSI that #281 requires.
      The 7.6 line (LTS) still ships the MSI (#622). Lines that are not a
      version, such as the header of `winget show --versions`, are ignored.
  .PARAMETER Version
      Lines from `winget show --id Microsoft.PowerShell --versions`.
  .PARAMETER Series
      The major.minor release line to pick from.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter()][AllowNull()][AllowEmptyCollection()][string[]]$Version,
    [Parameter()][ValidateNotNullOrEmpty()][string]$Series = '7.6'
  )
  $pattern = '^' + [regex]::Escape($Series) + '\.\d+(\.\d+)?$'
  @($Version) | ForEach-Object { "$_".Trim() } | Where-Object { $_ -match $pattern } |
    Sort-Object { [version]$_ } -Descending | Select-Object -First 1
}

function Install-BootstrapPowerShell {
  <#
  .SYNOPSIS
      Ensure PowerShell 7 exists and return its path.
  .DESCRIPTION
      The module and its bundles need PowerShell 7, while a new machine starts
      this script under Windows PowerShell 5.1 and scoop runs an installer
      script in the host that called it. Winget's default source serves the
      signed MSI; the msstore source would serve the sealed MSIX (#281).
      PowerShell 7.7 and later ship only the MSIX, so this installs the newest
      7.6 (LTS) MSI and pins winget to 7.6.* so `winget upgrade --all` does not
      move it to the MSIX (#622).
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param()
  $path = Resolve-PowerShellPath
  if ($path) { return $path }
  $winget = Resolve-EnginePath -Name 'winget'
  if (-not $winget) {
    throw 'PowerShell 7 is missing and winget is not available to install it. Install App Installer from the Microsoft Store, or PowerShell 7 itself, and run this again.'
  }
  $series = '7.6'
  $listing = & $winget show --id Microsoft.PowerShell --exact --source winget --versions --accept-source-agreements
  $showExit = $LASTEXITCODE
  if ($showExit -ne 0) {
    $listing | Write-Host
    throw "'winget show Microsoft.PowerShell --versions' failed (exit code $showExit), so the PowerShell $series MSI version is unknown. See the winget output above."
  }
  $version = Select-PowerShellMsiVersion -Series $series -Version $listing
  if (-not $version) {
    throw "winget lists no PowerShell $series release, the last line that ships an MSI. Install PowerShell 7 from its MSI and run this again."
  }
  & $winget install --id Microsoft.PowerShell --exact --source winget --scope machine --version $version --installer-type wix --silent --accept-package-agreements --accept-source-agreements | Write-Host
  $installExit = $LASTEXITCODE
  Update-PathFromRegistry
  $path = Resolve-PowerShellPath
  if (-not $path) {
    throw "PowerShell 7 is still not available after 'winget install Microsoft.PowerShell --version $version' (exit code $installExit); bundles cannot run without it. See the winget output above."
  }
  & $winget pin add --id Microsoft.PowerShell --exact --source winget --version "$series.*" --force --accept-source-agreements | Write-Host
  if ($LASTEXITCODE -ne 0) {
    Write-Warning "Could not pin PowerShell to $series.* in winget (exit code $LASTEXITCODE). 'winget upgrade --all' may try to move it to the MSIX build."
  }
  $path
}

function Get-BootstrapModulePath {
  <#
  .SYNOPSIS
      Where the bucket's PowerShell module sits in the bucket clone.
  .DESCRIPTION
      Pure. `scoop bucket add` clones the whole repository, module included,
      to <scoopRoot>\buckets\<bucket>.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScoopRoot,
    [Parameter()][ValidateNotNullOrEmpty()][string]$Bucket = 'MarkMichaelis'
  )
  Join-Path $ScoopRoot "buckets\$Bucket\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1"
}

function Get-BootstrapPickerArgument {
  <#
  .SYNOPSIS
      The PowerShell 7 command line that opens the package picker.
  .DESCRIPTION
      Pure. Interactive on purpose (no -NonInteractive): the picker reads the
      keyboard of the console the bootstrap runs in. The module-qualified
      name keeps PackageManagement's own Install-Package out of the way.

      The path sits in a single-quoted string, where PowerShell treats the
      typographic apostrophes (U+2018-U+201B) as quotes too, so all of them
      are doubled. Install-Package continues past a failed package and
      reports it as a Failed row rather than an error, so the command exits 1
      itself when any row failed; a thrown error (no interactive console)
      exits 1 on its own.
  #>
  [OutputType([string[]])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ModulePath
  )
  # Every character PowerShell reads as a single quote, written by code
  # point so this file stays ASCII for Windows PowerShell 5.1.
  $apostrophes = "'" + [char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B
  $quoted = $ModulePath -replace "([$apostrophes])", '$1$1'
  @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command',
    ("Import-Module '$quoted' -Force; " +
      "`$results = @(MarkMichaelis.ScoopBucket\Install-Package); `$results; " +
      "if (@(`$results | Where-Object { `$_.Status -eq 'Failed' }).Count -gt 0) { exit 1 }"))
}

function Get-BootstrapRegisterArgument {
  <#
  .SYNOPSIS
      The PowerShell 7 command line that registers the bucket's module (#628).
  .DESCRIPTION
      Pure. Runs Register-BucketModule.ps1 from the bucket clone, which links
      the module into scoop's modules folder and adds its import to a
      profile, so Install-Package works in every new PowerShell 7 window.
      The profile is AllUsersAllHosts of this PowerShell 7 (profile.ps1
      beside pwsh.exe): the bootstrap runs elevated, possibly as another
      account than the PC's daily user, and that profile serves every
      account. Register-BucketModule.ps1 is idempotent.
  .PARAMETER ModulePath
      The bucket's module manifest, from Get-BootstrapModulePath.
  .PARAMETER PwshPath
      Path to PowerShell 7, from Install-BootstrapPowerShell.
  .PARAMETER ScoopRoot
      The scoop root the bucket lives under.
  #>
  [OutputType([string[]])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ModulePath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$PwshPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScoopRoot
  )
  # <bucket>\module\MarkMichaelis.ScoopBucket\MarkMichaelis.ScoopBucket.psd1
  $bucketRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $ModulePath))
  @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
    (Join-Path $bucketRoot 'Register-BucketModule.ps1'),
    '-ScoopRoot', $ScoopRoot,
    '-ProfilePath', (Join-Path (Split-Path -Parent $PwshPath) 'profile.ps1'))
}

function Resolve-BootstrapScoopRoot {
  <#
  .SYNOPSIS
      The scoop root, as the installed scoop reports it.
  .DESCRIPTION
      `scoop prefix scoop` names <root>\apps\scoop\current, which is where
      scoop actually lives -- not necessarily $env:SCOOP or ProgramData, for
      example on a machine whose scoop predates this bootstrap. Falls back to
      the expected root when scoop cannot say.
  .PARAMETER ScoopPath
      Path to the real scoop script, from Get-RequiredEnginePath.
  .PARAMETER Fallback
      The root this bootstrap expects, from Resolve-ScoopRoot.
  #>
  [OutputType([string])]
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScoopPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Fallback
  )
  $prefix = $null
  try {
    $prefix = @(& $ScoopPath prefix scoop 2>$null) | Where-Object { $_ } | Select-Object -Last 1
  } catch {
    $prefix = $null
  }
  if ($prefix -and ([string]$prefix) -match '^(?<root>.+?)\\apps\\scoop\\current\\?$') { return $Matches['root'] }
  $Fallback
}

function Invoke-BootstrapPicker {
  <#
  .SYNOPSIS
      Let the owner choose what to install, under PowerShell 7 (#543).
  .DESCRIPTION
      Refreshes the buckets so the list reflects the bucket as it is now, then
      runs `Install-Package` with no names, which opens the picker in this
      console. Without an interactive console Install-Package refuses and
      names the commands to run instead.

      A non-zero exit is a warning, not a stop: Install-Package continues
      past a failed package, so some of what was chosen may have installed,
      and the bootstrap itself is complete either way.
  .PARAMETER ScoopPath
      Path to the real scoop script, from Get-RequiredEnginePath.
  .PARAMETER PwshPath
      Path to PowerShell 7, from Install-BootstrapPowerShell.
  .PARAMETER ModulePath
      The bucket's module, from Get-BootstrapModulePath.
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScoopPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$PwshPath,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ModulePath
  )
  # Best effort: a failed refresh still leaves the clone that was just added.
  & $PwshPath -NoProfile -ExecutionPolicy Bypass -File $ScoopPath update
  if (-not (Test-Path -LiteralPath $ModulePath)) {
    throw "The bucket's module is not at '$ModulePath', so the package list cannot open. Check that 'scoop bucket add MarkMichaelis' succeeded above."
  }
  Write-Host 'Opening the package list: choose what to install.' -ForegroundColor Cyan
  $pickerArgs = Get-BootstrapPickerArgument -ModulePath $ModulePath
  & $PwshPath @pickerArgs
  if ($LASTEXITCODE) {
    Write-Warning "Install-Package reported a problem (exit code $LASTEXITCODE); see the output above. Open the list again any time from PowerShell 7 with: Install-Package"
  }
}

function Add-ScoopBucket {
  <#
  .SYNOPSIS
      Register a scoop bucket if it is not registered already.
  .PARAMETER ScoopPath
      Path to the real scoop executable/script, from Get-RequiredEnginePath.
      Passed in rather than invoking the bare name, which would enter the
      module's `scoop` wrapper function (issue #432).
  #>
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Name,
    [Parameter()][string]$Url,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ScoopPath
  )

  if ((& $ScoopPath bucket list).Name -notcontains $Name) {
    $bucketArgs = @('bucket', 'add', $Name)
    if ($Url) { $bucketArgs += $Url }
    Write-Host "scoop $($bucketArgs -join ' ')"
    & $ScoopPath @bucketArgs
  } else {
    Write-Information -MessageData "Scoopbucket $Name is already added."
  }
}

#endregion Helpers

if (-not (Invoke-ElevationGate -ScriptPath $PSCommandPath)) { return }

# Re-read PATH before probing: a shell opened before an engine landed on Machine
# PATH carries a stale $env:Path, and a false "engine is missing" here is what
# would misclassify a working install.
Update-PathFromRegistry

#Install Chocolatey
$chocoRoot = if ($env:ChocolateyInstall) { $env:ChocolateyInstall } else { Join-Path $env:ProgramData 'chocolatey' }
# A choco that resolves counts as the payload even outside $chocoRoot: it may be
# installed elsewhere, and leftovers in $chocoRoot are then no reason to move it.
$chocoFound = Test-EngineInstalled 'choco'
$chocoState = Get-EngineInstallState `
  -CommandFound $chocoFound `
  -PayloadExists ($chocoFound -or [bool](Test-Path -LiteralPath (Join-Path $chocoRoot 'bin\choco.exe'))) `
  -RootExists ([bool](Test-Path -LiteralPath $chocoRoot)) `
  -RootIsEmpty (Test-DirectoryEmpty -Path $chocoRoot)
Install-ChocolateyEngine -Root $chocoRoot -State $chocoState

# The upstream installer reports a refusal by returning, so probe for the result
# here rather than letting the failure surface at the first use of choco.
if (-not (Test-EngineInstalled 'choco')) {
  throw "Chocolatey is still not available after installing to '$chocoRoot' (it was '$chocoState'). See the installer output above."
}

#Install Scoop
$scoopRoot = Resolve-ScoopRoot -ScoopEnvValue $env:SCOOP -ProgramDataPath $env:ProgramData
$scoopState = Get-EngineInstallState `
  -CommandFound (Test-EngineInstalled 'scoop') `
  -PayloadExists ([bool](Test-Path -LiteralPath (Join-Path $scoopRoot 'apps\scoop'))) `
  -RootExists ([bool](Test-Path -LiteralPath $scoopRoot)) `
  -RootIsEmpty (Test-DirectoryEmpty -Path $scoopRoot)
Install-ScoopEngine -Root $scoopRoot -State $scoopState

# Resolve the real scoop once and invoke it by path from here on: the bare
# name would enter the module's `scoop` wrapper function.
$scoopPath = Get-RequiredEnginePath 'scoop'

# Git is required when adding an additional scoop bucket.
Install-BootstrapGit -ScoopPath $scoopPath

Add-ScoopBucket -Name 'MarkMichaelis' -Url 'https://github.com/MarkMichaelis/ScoopBucket' -ScoopPath $scoopPath
Add-ScoopBucket -Name 'extras' -ScoopPath $scoopPath

$pwshPath = Install-BootstrapPowerShell

$bootstrapScoopRoot = Resolve-BootstrapScoopRoot -ScoopPath $scoopPath -Fallback $scoopRoot
$modulePath = Get-BootstrapModulePath -ScoopRoot $bootstrapScoopRoot

# Install-Package in every new PowerShell 7 window, for every account (#628).
# The package list no longer offers this step: every machine gets it.
$registerArgs = Get-BootstrapRegisterArgument -ModulePath $modulePath -PwshPath $pwshPath -ScoopRoot $bootstrapScoopRoot
& $pwshPath @registerArgs
if ($LASTEXITCODE) {
  Write-Warning "Registering the bucket's module failed (exit code $LASTEXITCODE); Install-Package may need Import-Module in new windows. See the output above."
}

# Choose what to install from the bucket's package list (#543). Nothing is
# installed beyond the engines without the owner's say-so.
Invoke-BootstrapPicker -ScoopPath $scoopPath -PwshPath $pwshPath -ModulePath $modulePath
