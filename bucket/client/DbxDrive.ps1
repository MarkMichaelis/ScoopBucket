#requires -Version 7.0
<#
.SYNOPSIS
    Set up the owner's Dbx: drive: the Dbx: function in the PowerShell profile,
    and the owner's Dropbox account as the one it opens.

.DESCRIPTION
    A personal item (#760). It does nothing until $env:Data is set, so another
    person's PC is left alone. The DbxProvider module comes from the
    DbxProvider package.

    Set-DbxDriveProfile writes the profile block. Typing Dbx: then connects
    with the saved sign-in, in normal and elevated windows.

    `Dbx:` opens the module's default account. When the owner's account is
    saved on this PC but is not the default, it becomes the default. This never
    signs in: that opens a browser, and an install must not wait for one.

    Running it again changes nothing.

.PARAMETER ProfilePath
    Profile to edit. Tests pass a throwaway file.
#>
[CmdletBinding()]
param([string]$ProfilePath = $PROFILE.CurrentUserAllHosts)

if (-not $env:Data) {
    Write-Host '  Dbx drive: $env:Data is not set, so this is not set up.'
    return
}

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

# The address is already public in this repository (GitCommitIdentity.ps1).
$account = 'mark@intellitect.com'

# Its sign-in hint (Write-Host) is left out: the one below names the account.
Set-DbxDriveProfile -ProfilePath $ProfilePath 6>$null

if (-not (Get-Module -ListAvailable -Name DbxProvider)) {
    Write-Warning "Dbx drive: the DbxProvider module is not installed yet, and Dbx: needs it. Use: Install-Package -Name DbxProvider. If Dbx: then opens another account, use: Set-DropboxCredential -Account $account -SetDefault"
    return
}
Import-Module DbxProvider -ErrorAction Stop
# An entry without a refresh token would make Dbx: open a browser. The account
# can be saved more than once (one per Dropbox app), so take the default first
# and select it by ID: its address would match both.
$saved = Get-DropboxCredential -All | Where-Object { $_.Email -eq $account -and $_.RefreshToken } |
    Sort-Object IsDefault -Descending | Select-Object -First 1
if (-not $saved) {
    Write-Host "  Dbx drive: sign in once on this PC as $account, with: Connect-Dropbox -Account $account -DriveName Dbx"
    Write-Host "  If another account was saved here first, then run: Set-DropboxCredential -Account $account -SetDefault"
} elseif (-not $saved.IsDefault) {
    Set-DropboxCredential -Account ($saved.AccountId ?? $account) -SetDefault -ErrorAction Stop
    Write-Host "  Dbx drive: Dbx: now opens $account."
}
