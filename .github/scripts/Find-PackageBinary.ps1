<#
.SYNOPSIS
    Finds programs on disk that are not on $env:PATH. Dot-source it.

.DESCRIPTION
    When Get-PackageCommands.ps1 finds that an expected CLI is not reachable via
    Get-Command, it uses these functions to tell "not installed" from "installed
    but PATH/shim missing" (#47).

    The disk is read once, into an index. Reading it again for every missing
    command took about half a minute each time and used up the job (#182, #578).
#>

function Get-DefaultSearchRoots {
    $roots = @(
        $env:ProgramFiles
        ${env:ProgramFiles(x86)}
        (Join-Path $env:LOCALAPPDATA 'Programs')
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages')
        (Join-Path $env:USERPROFILE 'scoop\apps')
        (Join-Path $env:ProgramData 'scoop\apps')
    )
    if ($env:ChocolateyInstall) { $roots += Join-Path $env:ChocolateyInstall 'bin' }
    $roots | Where-Object { $_ -and (Test-Path -LiteralPath $_) }
}

function New-BinaryIndex {
    <#
    .SYNOPSIS
        Maps the short name of each program under the folders to its full path.
        The first folder wins, and within it an .exe wins over a script.
    #>
    param([string[]]$SearchRoots = (Get-DefaultSearchRoots))

    $options = [IO.EnumerationOptions]@{
        RecurseSubdirectories = $true
        MaxRecursionDepth     = 6
        IgnoreInaccessible    = $true
        AttributesToSkip      = 'None'
    }
    $rank  = @{ '.exe' = 0; '.cmd' = 1; '.bat' = 2; '.ps1' = 3 }
    $index = @{}
    foreach ($root in $SearchRoots) {
        $inRoot = @{}
        foreach ($file in [IO.Directory]::EnumerateFiles($root, '*', $options)) {
            $extension = [IO.Path]::GetExtension($file)
            if (-not $rank.ContainsKey($extension)) { continue }
            $name = [IO.Path]::GetFileNameWithoutExtension($file)
            if (-not $inRoot.ContainsKey($name) -or
                $rank[$extension] -lt $rank[[IO.Path]::GetExtension($inRoot[$name])]) {
                $inRoot[$name] = $file
            }
        }
        foreach ($name in $inRoot.Keys) {
            if (-not $index.ContainsKey($name)) { $index[$name] = $inRoot[$name] }
        }
    }
    return $index
}

function Find-PackageBinary {
    <#
    .SYNOPSIS
        Returns the full path of a program by its short name (such as 'bw'), or
        nothing. Asks the "App Paths" registry keys first, then the index.
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][hashtable]$Index
    )
    foreach ($key in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE') {
        $path = "$key\Microsoft\Windows\CurrentVersion\App Paths\$Name.exe"
        $item = Get-Item -LiteralPath $path -ErrorAction Ignore
        $target = if ($item) { [string]$item.GetValue('') }
        if ($target -and (Test-Path -LiteralPath $target)) { return $target }
    }
    return $Index[$Name]
}
