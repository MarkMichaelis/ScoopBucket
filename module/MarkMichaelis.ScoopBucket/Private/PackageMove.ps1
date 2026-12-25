# Moves an app that something else installed to the installer this bucket
# declares for it (#727).
#
# Only the package list asks for a move, one app at a time, after its review
# named the app. Every other route still leaves such an app alone (#699), and
# the rule behind that holds here too: a move ends with one copy or changes
# nothing. How it gets there depends on both ends:
#
#   - Over the top. The old copy is an ordinary Windows program and winget
#     installs the app: the same vendor's installer updates the copy that is
#     there and keeps its settings. The old copy goes only when the installer
#     made a second one next to it, and only after the new one is there. A
#     failed install leaves the old copy as it was.
#   - Replace. Anything else (a Scoop or Chocolatey copy, a Store app, or a
#     package that Scoop will hold): first check that the new copy can be had,
#     then uninstall the old one, make sure that it is gone, and install. If
#     that install fails, the old copy is put back where its installer can.

# Apps the list never moves: uninstalling them costs more than their updates.
$script:PackagesNeverMoved = @{
    'Microsoft 365 Apps for Enterprise' = 'Moving Office means reinstalling all of it, so this list does not.'
    'PowerShellCore'                    = 'This list runs in PowerShell, so it cannot replace it.'
    'PowerShellCorePreview'             = 'This list may run in it, so it cannot replace it.'
    'Windows Terminal'                  = 'This window may be Windows Terminal, so this list does not replace it.'
}

$script:EngineDisplayNames = @{ scoop = 'Scoop'; choco = 'Chocolatey'; winget = 'winget'; npmGlobal = 'npm'; dotnetTool = 'dotnet' }

# The package a move is installing at this moment; Find-OtherInstall lets it by.
$script:MovingPackage = $null

function Get-EngineDisplayName {
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Installer)
    if ($Installer -and $script:EngineDisplayNames.ContainsKey($Installer)) { $script:EngineDisplayNames[$Installer] } else { 'this list' }
}

function Get-ChocoRecordMap {
    # What Chocolatey has a record of: lower-case id -> @{ Installed }.
    [OutputType([hashtable])]
    param([AllowNull()][hashtable]$Index)
    if ($Index -and $Index['choco']) { return $Index['choco'] }
    $map = @{}
    if (-not (Test-ChocolateyAvailable)) { return $map }
    $WhatIfPreference = $false   # only reads
    try {
        $local = @(Get-ChocoLocalOnlyArgument)
        foreach ($line in @(& choco list @local --limit-output --no-progress 2>$null)) {
            $id, $version = ([string]$line).Split('|')
            if ($id -and $version) { $map[$id.Trim().ToLowerInvariant()] = @{ Installed = ([string]@($version)[0]).Trim() } }
        }
    } catch { Write-Verbose "Get-ChocoRecordMap: $($_.Exception.Message)" }
    $map
}

function Get-ChocoRecordId {
    # The Chocolatey records that are this package's app, shortest
    # first: 'git' depends on 'git.install' and has to go before it. Chocolatey ids have no link to a package, so only an id
    # that equals the package's name, or the last part of its id, counts:
    # 'zoom', 'foxitreader' (Foxit.FoxitReader), 'git' and 'git.install'.
    [OutputType([string[]])]
    param([Parameter(Mandatory)][object]$Package, [AllowNull()][hashtable]$ChocoRecord)
    if (-not $ChocoRecord) { return }
    $plain = { param($text) ([string]$text).ToLowerInvariant() -replace '[^a-z0-9]', '' }
    $names = @((& $plain $Package.Name), (& $plain (([string]$Package.Id) -split '[/.]')[-1])) | Where-Object { $_ }
    @($ChocoRecord.Keys | Where-Object { $names -contains (& $plain ($_ -replace '\.(install|portable)$', '')) } | Sort-Object Length)
}

function Get-PackageMoveSource {
    <#
    .SYNOPSIS
        Where the copy of a package's app came from, and whether the list can
        move it to the installer the bucket declares.
    .DESCRIPTION
        For an app that Get-OtherInstall found. Returns:
          CanMove   - $false when the old copy cannot be identified for certain.
          Why       - why it cannot, or ''.
          From      - who installed it, as text: 'Scoop', 'its own installer'.
          Kind      - 'scoop', 'choco', 'program' (a Windows uninstall entry)
                      or 'store' (listed by winget only).
          Id        - what to uninstall, in the words of that kind.
          Version   - the version that is here, or ''.
          Machine   - whether removing it needs admin.
          ChocoId   - Chocolatey records of the app, to clean up afterwards.
    #>
    [OutputType([pscustomobject])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Package,
        [AllowNull()][AllowEmptyCollection()][object[]]$App,
        [AllowNull()][hashtable]$EngineRoot,
        [AllowNull()][hashtable]$ChocoRecord
    )
    $source = [pscustomobject]@{
        CanMove = $false; Why = ''; From = 'its own installer'; Kind = ''; Id = ''; Entry = ''; Name = ''; Version = ''
        Machine = $true; ChocoId = @(Get-ChocoRecordId -Package $Package -ChocoRecord $ChocoRecord)
    }

    # The copies behind the package's commands, by the engine that owns them.
    $owned = @{}
    if ($EngineRoot) {
        foreach ($cli in @($Package.CliCommands | Where-Object { $_ })) {
            $path = Get-CommandSourcePath -Cli $cli
            $owner = if ($path) { Resolve-PathOwningEngine -Path $path -EngineRoot $EngineRoot }
            if ($owner -and $owner -ne [string]$Package.Installer) { $owned[$owner] = @($owned[$owner]) + $path | Where-Object { $_ } }
        }
    }
    $rows = @(Get-OtherInstallRow -Package $Package -App $App)
    # Windows' own entry is what an uninstall runs. winget lists the same
    # programs again, some under another id, so its rows count only for an
    # app that has no entry: a Store app.
    $programs = @($rows | Where-Object { $_['ProductCode'] } | Group-Object { $_['Id'] } | ForEach-Object { $_.Group[0] })
    $store = @(if (-not $programs) { $rows | Where-Object { $_['Id'] } | Group-Object { $_['Id'] } | ForEach-Object { $_.Group[0] } })

    if ($owned.Count -eq 1 -and $owned.ContainsKey('scoop') -and -not $rows) {
        $command = @($owned['scoop'] | ForEach-Object { Resolve-EngineUninstallCommand -Engine scoop -Path $_ -Cli 'x' } | Select-Object -Unique)
        $source.From = 'Scoop'
        if ($command.Count -eq 1) {
            $source.Kind = 'scoop'
            $source.Id = ($command[0] -split ' ')[-1]
            $source.Machine = $command[0] -match ' -g '
        }
    } elseif ($owned.Count -eq 1 -and $owned.ContainsKey('choco') -and $source.ChocoId -and $programs.Count -le 1 -and -not $store) {
        # `choco uninstall` also runs the program's own uninstaller.
        $source.From = 'Chocolatey'
        $source.Kind = 'choco'
        $source.Id = $source.ChocoId[0]
        $source.Version = [string]$ChocoRecord[$source.Id].Installed
    } elseif ($owned.Count -eq 0 -and $programs.Count -eq 1) {
        $source.Kind = 'program'
        $source.Id = [string]$programs[0]['ProductCode']
        $source.Entry = [string]$programs[0]['Id']
        $source.Version = [string]$programs[0]['Installed']
        $source.Machine = [string]$programs[0]['Id'] -notmatch '^ARP\\User\\'
        $source.Name = [string]$programs[0]['Name']
        # Chocolatey put it there if the version it recorded is still the one here;
        # after that the app's own installer replaced it.
        $major = { param($v) ([string]$v -split '\.')[0..1] -join '.' }
        if ($source.ChocoId -and $source.Version -and (& $major $ChocoRecord[$source.ChocoId[0]].Installed) -eq (& $major $source.Version)) { $source.From = 'Chocolatey' }
    } elseif ($owned.Count -eq 0 -and $store.Count -eq 1) {
        $source.Kind = 'store'
        $source.Id = [string]$store[0]['Id']
        $source.Name = [string]$store[0]['Name']
        $source.Version = [string]$store[0]['Installed']
        $source.Machine = $false
        $source.From = if ($source.Id -match '^MSIX\\') { 'the Microsoft Store' } else { 'another winget package' }
    } elseif ($owned.Count + $programs.Count + $store.Count -gt 1) {
        $source.From = 'more than one installer'
    }

    $source.Why = if ($script:PackagesNeverMoved.ContainsKey([string]$Package.Name)) { $script:PackagesNeverMoved[[string]$Package.Name] }
                  elseif ($Package.Required) { 'The bucket itself needs it, so this list does not move it.' }
                  elseif ($Package.HoldUpgrade) { 'Its version is held, so this list does not move it.' }
                  elseif ($source.From -eq 'more than one installer') { 'There is more than one copy. Uninstall the ones you do not want.' }
                  elseif (-not $source.Kind) { 'This list cannot tell how to uninstall it.' }
                  else { '' }
    $source.CanMove = -not $source.Why
    $source
}

function Test-MoveOverTheTop {
    # See the top of this file.
    [OutputType([bool])]
    param([Parameter(Mandatory)][object]$Package, [Parameter(Mandatory)][object]$Source)
    $Source.Kind -eq 'program' -and $Package.Installer -eq 'winget' -and [string]$Package.Source -ne 'msstore'
}

function Test-MoveTargetAvailable {
    # Can the declared installer supply the app? '' when it can, else why not.
    # Asked before the old copy is uninstalled.
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Package)
    switch ([string]$Package.Installer) {
        'winget' {
            $showArgs = @('show', '--id', $Package.Id, '--exact', '--accept-source-agreements')
            if ($Package.Source -eq 'msstore') { $showArgs += @('--source', 'msstore') }
            else { $showArgs += @('--source', 'winget', '--scope', $(if ($Package.Scope -eq 'user') { 'user' } else { 'machine' })) }
            $text = @(& winget @showArgs 2>&1) -join "`n"
            if ($LASTEXITCODE -ne 0) { return "winget cannot supply $($Package.Id) (exit $LASTEXITCODE)" }
            if ($text -match 'No applicable installer') { return "winget has no installer of $($Package.Id) for this PC" }
        }
        'scoop' {
            # The download, checked against its hash; the install then uses it.
            $text = @(Invoke-ScoopCommand download --no-update-scoop $Package.Id *>&1) -join "`n"
            if ($LASTEXITCODE -ne 0) { return "scoop cannot download $($Package.Id): $(($text.Trim() -split "`n")[-1])" }
        }
        'npmGlobal' { if (-not (Get-Command npm.cmd -ErrorAction SilentlyContinue)) { return 'npm is not installed' } }
        'dotnetTool' { if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) { return 'dotnet is not installed' } }
        'choco' { if (-not (Test-ChocolateyAvailable)) { return 'Chocolatey is not installed' } }
    }
    ''
}

function Uninstall-WindowsProgram {
    <#
    .SYNOPSIS
        Uninstall a program by its Windows uninstall entry, or a Store app by
        winget's id, through winget. Returns '' or why it failed.
    .DESCRIPTION
        winget can uninstall programs that it did not install. A program is
        named by the key of its uninstall entry, never by its name; winget
        refuses a key that fits several. `winget list` does not know
        --product-code, so there is nothing to ask first. A Store app is named
        by winget's id, and only when that lists exactly one app.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Source)
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { return 'winget is not here to uninstall it' }
    $selector = @($(if ($Source.Kind -eq 'program') { '--product-code' } else { '--id' }), $Source.Id)
    if ($Source.Kind -ne 'program') {
        $listed = ConvertFrom-WingetVersionTable @(& winget list @selector --exact --accept-source-agreements 2>$null | ForEach-Object { [string]$_ })
        if ($listed.Count -ne 1) { return 'winget does not list it as one app' }
    }
    Write-Host "  winget uninstall $($selector -join ' ') --exact --silent"
    & winget uninstall @selector --exact --silent --accept-source-agreements --disable-interactivity | Out-Host
    # 3010 and 1641: done, after a restart.
    if ($LASTEXITCODE -in 0, 3010, 1641) { return '' }
    "its uninstaller ended with exit code $LASTEXITCODE. If it is running, close it and try again"
}

function Remove-StaleInstallRecord {
    <#
    .SYNOPSIS
        Drop what Chocolatey, and this bucket's old Scoop wrappers, still
        record about an app that moved away from them. The app is not touched.
    .DESCRIPTION
        Left behind, `choco upgrade all` would install a second copy. Returns
        a sentence about a record that stayed, or ''.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Package, [string[]]$ChocoId = @())
    $left = [System.Collections.Generic.List[string]]::new()
    if ([string]$Package.Installer -ne 'choco') {
        foreach ($id in @($ChocoId | Where-Object { $_ })) {
            # -n and --skip-autouninstaller: the record only.
            & choco uninstall $id -y -n --skip-autouninstaller | Out-Host
            if ($LASTEXITCODE -ne 0) { $left.Add("Chocolatey still has a record of it: choco uninstall $id -n --skip-autouninstaller") }
        }
    }
    # A wrapper: a manifest of this bucket that only told Chocolatey to
    # install the app (#624).
    if ([string]$Package.Installer -ne 'scoop') {
        foreach ($scope in 'Global', 'User') {
            foreach ($root in @((Get-ScoopScopeRoot)[$scope])) {
                $manifest = Join-Path $root "apps\$($Package.Name)\current\manifest.json"
                if (-not (Test-Path -LiteralPath $manifest)) { continue }
                $json = try { Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json } catch { $null }
                if (-not $json -or $json.PSObject.Properties['uninstaller'] -or (@($json.installer.script) -join "`n") -notmatch '^\s*choco install \S+ -y\s*$') { continue }
                $removal = Uninstall-ScoopPackage -Package ([Package]@{ Name = $Package.Name; Installer = 'scoop'; Id = [string]$Package.Name; Scope = $(if ($scope -eq 'User') { 'user' } else { 'global' }) })
                if ($removal.State -eq 'Failed') { $left.Add("Scoop still has a record of it: $($removal.Reason)") }
            }
        }
    }
    $left -join ' '
}

function Restore-MovedPackage {
    # Put the old copy back after a failed replacement. Returns the sentence
    # for the Failed row.
    [OutputType([string])]
    # -Test says whether the copy is there: an installer's word is not enough.
    param([Parameter(Mandatory)][object]$Package, [Parameter(Mandatory)][object]$Source, [Parameter(Mandatory)][scriptblock]$Test)
    $installer, $id = if ($Source.Kind -eq 'scoop') { 'scoop', $Source.Id }
                      elseif ($Source.From -eq 'Chocolatey') { 'choco', $Source.ChocoId[0] }
                      else { '', '' }
    if (-not $installer) { return "The old copy, from $($Source.From), is gone. Run the list again to install $($Package.Name)." }
    try {
        # A record Chocolatey kept would make the install do nothing.
        if ($installer -eq 'choco') { foreach ($record in $Source.ChocoId) { & choco uninstall $record -y -n --skip-autouninstaller | Out-Host } }
        $previous = [Package]@{ Name = $Package.Name; Installer = $installer; Id = $id; Scope = $(if ($Source.Machine) { 'global' } else { 'user' }) }
        $result = if ($installer -eq 'scoop') { Install-ScoopPackage -Package $previous } else { Install-ChocoPackage -Package $previous }
        Update-PathFromRegistry
        if (& $Test) { return "The $(Get-EngineDisplayName $installer) copy was put back." }
        $why = if ($result.Reason) { $result.Reason } else { 'it was not found afterwards' }
    } catch { $why = $_.Exception.Message }
    "The old copy is gone, and putting it back failed: $(([string]$why).TrimEnd('.')). Run the list again to install $($Package.Name)."
}

function Invoke-PackageMove {
    <#
    .SYNOPSIS
        Move one app to its declared installer. Returns [PackageResult] rows:
        the app's, and those of what it needs.
    #>
    [OutputType([PackageResult])]
    param(
        [Parameter(Mandatory)][object[]]$Packages,
        [Parameter(Mandatory)][string]$Bundle,
        [Parameter(Mandatory)][string]$Name,
        [string[]]$Skip = @(),
        [switch]$DryRun,
        [switch]$NoUpgrade,
        [switch]$SkipCompletion
    )
    $package = $Packages | Where-Object Name -EQ $Name | Select-Object -First 1
    $fail = { param($why) New-BundleDispatchFailure -Bundle $Bundle -Name $Name -Installer $package.Installer -Id $package.Id -Message $why }
    if (-not $package) { return & $fail "bundle '$Bundle' does not declare it" }

    # A companion that is checked is installed on its own, in the window it
    # belongs in, so the move leaves them all out. The app can be a companion
    # itself: the list then skips it for the app it comes with, not here.
    $Skip = @($Skip) + @($package.Companions | Where-Object { $_ -and $package.DependsOn -notcontains $_ }) | Where-Object { $_ -and $_ -ne $Name }

    # Looked up again here: this may be the admin process, and time has passed.
    $survey = {
        $script:MovingPackage = $null
        $index = Get-PackageUpdateIndex -Installers 'winget'
        $apps = @(Get-InstalledAppRow -Index $index)
        $roots = Get-EngineRootMap
        [pscustomobject]@{
            Evidence = Find-OtherInstall -Package $package -App $apps -EngineRoot $roots
            Rows     = @(Get-OtherInstallRow -Package $package -App $apps | Where-Object { $_['ProductCode'] })
            Source   = Get-PackageMoveSource -Package $package -App $apps -EngineRoot $roots -ChocoRecord (Get-ChocoRecordMap)
        }
    }
    $install = {
        param([string[]]$Names, [string[]]$Without)
        try {
            Invoke-PackageInstall -Packages $Packages -Bundle $Bundle -Name $Names -Skip $Without -NoUpgrade:$NoUpgrade -SkipCompletion:$SkipCompletion -ErrorAction SilentlyContinue |
                ForEach-Object { if ($_ -and $_.GetType().Name -eq 'PackageResult') { $_ } else { $_ | Out-Host } }
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            foreach ($n in $Names) { New-BundleDispatchFailure -Bundle $Bundle -Name $n -Message $_.Exception.Message }
        }
    }
    $stage = 'The old copy was not uninstalled.'
    try {
        $before = & $survey
        $source = $before.Source
        if (-not $before.Evidence) { return & $fail 'Not moved: the other copy was not found, or this account cannot see it. Nothing was changed.' }
        if (-not $source.CanMove) { return & $fail "Not moved: $($source.Why) Nothing was changed." }
        $to = Get-EngineDisplayName $package.Installer
        $over = Test-MoveOverTheTop -Package $package -Source $source
        if ($DryRun) {
            Write-Host "  [WhatIf] move $Name from $($source.From) to $to$(if (-not $over) { ' (uninstalls the old copy first)' })"
            return [PackageResult]@{ Operation = 'Install'; Status = 'Installed'; Name = $Name; Installer = $package.Installer; Scope = $package.Scope; Id = $package.Id; Bundle = $Bundle; Reason = "(WhatIf) moved from $($source.From)" }
        }

        Write-UpdateStatus -Activity 'Install-Package' "  [move] ${Name}: from $($source.From) to $to"
        $why = Test-MoveTargetAvailable -Package $package
        if ($why) { return & $fail "Not moved: $why. The old copy, from $($source.From), is still there." }

        if (-not $over) {
            # What the app needs comes first: if that fails, the old copy stays.
            $needs = @($package.DependsOn | Where-Object { $_ -and $Skip -notcontains $_ })
            if ($needs) {
                # Not the app itself, which can be a companion of what it needs.
                $needRows = @(& $install $needs (@($Skip) + $Name))
                $needRows
                $failed = @($needRows | Where-Object Status -EQ 'Failed')
                if ($failed) { return & $fail "Not moved: it needs $($failed.Name -join ', '), which did not install. The old copy, from $($source.From), is still there." }
                $Skip = @($Skip) + $needs + @($needRows.Name) | Where-Object { $_ -and $_ -ne $Name }
            }
            $stage = "The old copy, from $($source.From), may be gone. Check before you run the list again."
            $why = switch ($source.Kind) {
                'scoop' {
                    $r = Uninstall-ScoopPackage -Package ([Package]@{ Name = $Name; Installer = 'scoop'; Id = $source.Id; Scope = $(if ($source.Machine) { 'global' } else { 'user' }) })
                    if ($r.State -ne 'Uninstalled') { $r.Reason }
                }
                'choco' {
                    # 'git' only depends on 'git.install', which is the app.
                    foreach ($id in $source.ChocoId) {
                        $r = Uninstall-ChocoPackage -Package ([Package]@{ Name = $Name; Installer = 'choco'; Id = $id })
                        if ($r.State -eq 'Failed') { $r.Reason; break }
                    }
                }
                default { Uninstall-WindowsProgram -Source $source }
            }
            Update-PathFromRegistry
            # Trust what is there, not the uninstaller's word: some return
            # before they are done. After one that reported a failure, a copy
            # is gone only when it is missing from two looks in a row.
            $gone = $false
            $clean = 0
            foreach ($wait in 0, 5, 10, 20) {
                if ($wait) { Start-Sleep -Seconds $wait }
                $clean = if ((& $survey).Evidence) { 0 } else { $clean + 1 }
                $gone = $clean -ge $(if ($why) { 2 } else { 1 })
                if ($gone -or ($why -and $clean -eq 0)) { break }
            }
            if (-not $gone) {
                return & $fail "Not moved: the old copy, from $($source.From), is still there$(if ($why) { " ($(([string]$why).TrimEnd('.')))" }). Nothing was installed."
            }
        }

        $script:MovingPackage = $Name
        $rows = @(try { & $install @($Name) $Skip } finally { $script:MovingPackage = $null })
        $row = $rows | Where-Object Name -EQ $Name | Select-Object -First 1
        if (-not $row) { $row = & $fail 'its installer reported nothing'; $rows += $row }
        $present = (Get-PackagePresence -Package $package).Present
        if ($row.Status -eq 'Failed' -or $present -eq $false) {
            # The old copy comes back only when the new one is certainly not
            # there: its installer said that it failed, and no copy is found.
            $reason = if ($row.Status -ne 'Failed') {
                "$to reported that it installed $Name, but does not list it$(if ($over) { '' } else { ". The old copy, from $($source.From), is gone" }). Look for $Name in the Start menu before you install it again."
            } else {
                "$(([string]$row.Reason).TrimEnd('.')). $(if ($present -eq $true) { 'The new copy is there.' }
                    elseif ($over) { "The old copy, from $($source.From), was not removed." }
                    elseif ($present -ne $false -or (& $survey).Evidence) { 'A copy of it may be there all the same, so the old one was not put back.' }
                    else { Restore-MovedPackage -Package $package -Source $source -Test { [bool](& $survey).Evidence } })"
            }
            @($rows | Where-Object Name -NE $Name)
            return & $fail $reason
        }

        # The app changed hands, whatever the installer called it.
        if ($row.Status -eq 'AlreadyInstalled') { $row.Status = 'Installed' }

        $notes = [System.Collections.Generic.List[string]]::new()
        $notes.Add("Moved from $($source.From)$(if ($source.Version) { " ($($source.Version))" }).")
        if ($over) {
            # A second entry means that the installer did not update the old
            # copy: that one goes now, if it is certain that the two do not
            # share a folder. If they do, or may, its uninstaller could delete
            # the new copy.
            $entries = @((& $survey).Rows)
            $oldEntry = $entries | Where-Object { [string]$_['Id'] -eq $source.Entry } | Select-Object -First 1
            $newEntries = @($entries | Where-Object { [string]$_['Id'] -ne $source.Entry })
            if ($oldEntry -and $newEntries) {
                $folder = { param($e) ([string]$e['Folder']).Trim('" ').TrimEnd('\') }
                $folders = @($newEntries | ForEach-Object { & $folder $_ })
                $was = & $folder $oldEntry
                $shared = -not $was -or @($folders | Where-Object { -not $_ -or "$_\".StartsWith("$was\", 'OrdinalIgnoreCase') -or "$was\".StartsWith("$_\", 'OrdinalIgnoreCase') }).Count
                $why = if ($shared) {
                    'they may share a folder, so removing it could break the new one'
                } elseif (@($newEntries | Where-Object { [string]$_['ProductCode'] -eq $source.Id }).Count) {
                    # One key, for all users and for this account.
                    'both have the same name there, so winget cannot tell them apart'
                } else { Uninstall-WindowsProgram -Source $source }
                if ($why) {
                    @($rows | Where-Object Name -NE $Name)
                    return & $fail "The $to copy is installed, but Windows still lists the old one too: $(([string]$why).TrimEnd('.')). If $Name works, uninstall the older '$($source.Name)' in Windows Settings."
                }
            }
        }
        $left = Remove-StaleInstallRecord -Package $package -ChocoId $source.ChocoId
        if ($left) { $notes.Add($left) }
        $row.Reason = (@($notes) + $row.Reason | Where-Object { $_ }) -join ' '
        return $rows
    } catch [System.Management.Automation.PipelineStoppedException] {
        throw
    } catch {
        return & $fail "The move stopped: $(([string]$_.Exception.Message).TrimEnd('.')). $stage"
    } finally {
        $script:MovingPackage = $null
    }
}

function Split-MovePlanByElevation {
    <#
    .SYNOPSIS
        Split the list's moves into an admin batch and a user batch: a move
        needs admin when the new install or something it depends on does, or
        removing the old copy does.
    #>
    [OutputType([pscustomobject])]
    param([object[]]$Entry = @())
    $admin = [System.Collections.Generic.List[object]]::new()
    $user = [System.Collections.Generic.List[object]]::new()
    $entries = @($Entry | Where-Object { $_ })
    foreach ($e in $entries) {
        $packages = @(Get-BundlePackageObjects -BundlePath $e.BundlePath)
        $companions = @(($packages | Where-Object Name -EQ $e.Name | Select-Object -First 1).Companions)
        # Assigned first: Resolve-PackageOrder emits its list as one object.
        $needed = try { Resolve-PackageOrder -Packages $packages -Name @($e.Name) -Skip @(@($e.Skip) + $companions | Where-Object { $_ -and $_ -ne $e.Name }) } catch { $packages | Where-Object Name -EQ $e.Name }
        if ($e.Machine -or @($needed | Where-Object { $_ -and (Test-PackageNeedsAdmin -Package $_) }).Count) { $admin.Add($e) } else { $user.Add($e) }
    }
    [pscustomobject]@{
        Admin = [pscustomobject]@{ Entries = $admin.ToArray(); Labels = @($admin | ForEach-Object { $_.Name }) }
        User  = [pscustomobject]@{ Entries = $user.ToArray(); Labels = @($user | ForEach-Object { $_.Name }) }
        Total = $entries.Count
    }
}

function Invoke-MoveBatch {
    # Run one batch of moves. Returns their [PackageResult] rows.
    [OutputType([PackageResult])]
    param([Parameter(Mandatory)][object]$Batch, [switch]$DryRun, [switch]$NoUpgrade, [switch]$SkipCompletion)
    foreach ($e in @($Batch.Entries | Where-Object { $_ })) {
        try {
            Invoke-PackageMove -Packages @(Get-BundlePackageObjects -BundlePath $e.BundlePath) -Bundle $e.Bundle -Name $e.Name -Skip @($e.Skip | Where-Object { $_ }) `
                -DryRun:$DryRun -NoUpgrade:$NoUpgrade -SkipCompletion:$SkipCompletion
        } catch [System.Management.Automation.PipelineStoppedException] {
            throw
        } catch {
            New-BundleDispatchFailure -Bundle $e.Bundle -Name $e.Name -Message $_.Exception.Message
        }
    }
}
