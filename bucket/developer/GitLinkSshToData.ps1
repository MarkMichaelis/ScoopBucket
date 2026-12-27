# Link ~\.ssh to Data (#563): make ~\.ssh a junction to
# $env:Data\Profile\.ssh, so every machine uses the SSH keys kept there.
# Off by default: it puts private SSH keys in the Data folder, which syncs to
# Dropbox.
#
# Does nothing until $env:Data is set (#569). An existing ~\.ssh is renamed to
# ~\.ssh.before-data-<date>, never deleted or merged: it can hold this
# machine's own keys. If the link then cannot be made, the original goes back.
# Running it again keeps the link and changes nothing.

$ErrorActionPreference = 'Stop'

if (-not $env:Data) {
    Write-Host '  Link ~\.ssh to Data: $env:Data is not set, so there is nothing to link to yet.'
    return
}

# GetFullPath: the link stores the tidy form of the path, so compare with that.
$target = [IO.Path]::GetFullPath((Join-Path $env:Data 'Profile\.ssh'))
$link = Join-Path $env:USERPROFILE '.ssh'

function Test-LinksTo([IO.FileSystemInfo]$Item, [string]$Path) {
    if ($Item.LinkType -notin 'Junction', 'SymbolicLink') { return $false }
    foreach ($to in $Item.Target) {
        # A symbolic link's target can be relative to the folder it is in.
        $full = [IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path -Parent $Item.FullName), $to))
        if ($full.TrimEnd('\') -ieq $Path.TrimEnd('\')) { return $true }
    }
    return $false
}

$existing = Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue
if ($existing -and (Test-LinksTo $existing $target)) { return }

if (-not (Test-Path -LiteralPath $target -PathType Container)) {
    Write-Warning "Link ~\.ssh to Data: $target does not exist, so there is nothing to link to yet."
    return
}

$backup = $null
$earlierTarget = $null
if ($existing) {
    if (Test-LinksTo (Get-Item -LiteralPath $target -Force) $link) {
        Write-Warning "Link ~\.ssh to Data: $target is itself a link to $link, so both are left alone."
        return
    }
    if (-not (Get-ChildItem -LiteralPath $target -Force -File | Select-Object -First 1)) {
        Write-Warning "Link ~\.ssh to Data: $target holds no files yet, so $link is left alone. Install this again once the folder has synced."
        return
    }
    $base = "$link.before-data-$(Get-Date -Format 'yyyy-MM-dd')"
    $backup = $base
    for ($n = 2; Get-Item -LiteralPath $backup -Force -ErrorAction SilentlyContinue; $n++) { $backup = "$base-$n" }
    # Read before the rename: afterwards $existing answers for the new link.
    if ($existing.LinkType) { $earlierTarget = "$($existing.Target)" }
    Rename-Item -LiteralPath $link -NewName (Split-Path -Leaf $backup) -Force
}

try {
    # The target goes missing when it was the same folder by another path.
    if (-not (Test-Path -LiteralPath $target -PathType Container)) { throw "$target is no longer there." }
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
    # A junction to a network path is made without an error, but does not open.
    Get-ChildItem -LiteralPath $link -Force | Out-Null
} catch {
    $problem = $_
    try {
        # A failed junction can leave an empty folder or a dead link behind.
        # This delete is not recursive, so it can remove only those.
        if (Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue) { [IO.Directory]::Delete($link) }
        if ($backup) { Rename-Item -LiteralPath $backup -NewName '.ssh' -Force }
    } catch {
        if ($backup) {
            throw "Link ~\.ssh to Data: could not link $link ($problem), nor put the original back ($_). Your SSH files are safe in $backup. Rename that folder to .ssh to get them back."
        }
    }
    throw $problem
}
Write-Host "  Link ~\.ssh to Data: $link now points to $target."
if ($earlierTarget) {
    Write-Host "  Link ~\.ssh to Data: the earlier link, to $earlierTarget, is now $backup."
} elseif ($backup) {
    Write-Host "  Link ~\.ssh to Data: what was there before is in $backup. Copy over any key you still need."
}
