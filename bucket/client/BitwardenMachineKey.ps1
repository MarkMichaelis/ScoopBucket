#requires -Version 7.0
<#
.SYNOPSIS
    Save this PC's Bitwarden Secrets Manager access in Windows Credential
    Manager, where the Multiplex tools read it.

.DESCRIPTION
    A personal item (#764). It does nothing until $env:Data is set, so another
    person's PC is left alone.

    The entry is the one MachineBitwardenAccess.cs in IntelliTect-dev/Multiplex
    reads, for the Windows account that runs the tool:
      Name      Multiplex:BitwardenSecretsManager
      User name <organization id> or <organization id>/<project id>
      Password  the machine account's access token, as UTF-16 text

    With no entry, a Windows sign-in box asks for both values and saves them.
    An entry that is already there is never changed or deleted: one in the
    right form is kept, and anything else stops the install with the reason.

    Windows can hold two entries with one name, one roaming and one for this PC
    only, but showed only one of them in every test, and not always the same
    one. So a second entry can go unnoticed here; the messages say so.

    Only the form is checked, not whether Bitwarden accepts the token. The token
    is never written to the screen, a file or an error.

    The box is a window because Invoke-PackageInstall shows what `scoop install`
    prints only when it ends: nobody would see a question in the console.
#>

$ErrorActionPreference = 'Stop'

function Import-CredentialApi {
    if ('ScoopBucket.Credentials' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

namespace ScoopBucket
{
    public sealed class CredentialEntry
    {
        public string UserName;
        public string Secret;
        public int Persist;
    }

    public static class Credentials
    {
        const int Generic = 1;
        const int NotFound = 1168;
        const int Cancelled = 1223;

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct Native
        {
            public uint Flags;
            public int Type;
            public string TargetName;
            public string Comment;
            public long LastWritten;
            public uint BlobSize;
            public IntPtr Blob;
            public int Persist;
            public uint AttributeCount;
            public IntPtr Attributes;
            public string TargetAlias;
            public string UserName;
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct BoxInfo
        {
            public int Size;
            public IntPtr Parent;
            public string Message;
            public string Caption;
            public IntPtr Banner;
        }

        [DllImport("advapi32.dll", EntryPoint = "CredEnumerateW", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CredEnumerate(string filter, int flags, out int count, out IntPtr list);

        [DllImport("advapi32.dll", EntryPoint = "CredWriteW", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool CredWrite(ref Native credential, int flags);

        [DllImport("advapi32.dll")]
        static extern void CredFree(IntPtr buffer);

        [DllImport("credui.dll", EntryPoint = "CredUIPromptForCredentialsW", CharSet = CharSet.Unicode)]
        static extern int Prompt(ref BoxInfo info, string target, IntPtr reserved, int authError,
            StringBuilder user, int userMax, StringBuilder password, int passwordMax, ref bool save, int flags);

        [DllImport("user32.dll", EntryPoint = "CreateWindowExW", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateWindow(int exStyle, string className, string title, uint style,
            int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

        [DllImport("user32.dll")]
        static extern bool DestroyWindow(IntPtr window);

        [DllImport("user32.dll")]
        static extern bool SetForegroundWindow(IntPtr window);

        [DllImport("user32.dll")]
        static extern int GetSystemMetrics(int index);

        // Every entry with exactly this name that Windows shows.
        public static CredentialEntry[] Find(string target)
        {
            int count;
            IntPtr list;
            var found = new List<CredentialEntry>();
            if (!CredEnumerate(target + "*", 0, out count, out list))
            {
                int error = Marshal.GetLastWin32Error();
                if (error == NotFound) return found.ToArray();
                throw new Win32Exception(error);
            }
            try
            {
                for (int i = 0; i < count; i++)
                {
                    var c = Marshal.PtrToStructure<Native>(Marshal.ReadIntPtr(list, i * IntPtr.Size));
                    if (c.Type != Generic || !string.Equals(c.TargetName, target, StringComparison.OrdinalIgnoreCase)) continue;
                    var blob = new byte[c.BlobSize];
                    if (blob.Length > 0) Marshal.Copy(c.Blob, blob, 0, blob.Length);
                    found.Add(new CredentialEntry { UserName = c.UserName ?? "", Secret = Encoding.Unicode.GetString(blob), Persist = c.Persist });
                }
            }
            finally { CredFree(list); }
            return found.ToArray();
        }

        // Persist 2: this PC only. The key belongs to one PC, so it must not roam.
        public static void Save(string target, string user, string secret)
        {
            var blob = Encoding.Unicode.GetBytes(secret);
            var handle = Marshal.AllocHGlobal(blob.Length);
            try
            {
                Marshal.Copy(blob, 0, handle, blob.Length);
                var c = new Native { Type = Generic, TargetName = target, UserName = user, Blob = handle, BlobSize = (uint)blob.Length, Persist = 2 };
                if (!CredWrite(ref c, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
            }
            finally
            {
                Array.Clear(blob, 0, blob.Length);
                Marshal.Copy(blob, 0, handle, blob.Length);
                Marshal.FreeHGlobal(handle);
            }
        }

        // The box saves nothing itself. Null when it is cancelled.
        public static CredentialEntry Ask(string target, string caption, string message)
        {
            const int DoNotPersist = 0x2, NoCertificates = 0x8, AlwaysShow = 0x80, GenericBox = 0x40000;
            const int TopMost = 0x8, ToolWindow = 0x80;
            const uint Popup = 0x80000000;
            // An invisible owner that stays on top, or another window can hide the box.
            var owner = CreateWindow(TopMost | ToolWindow, "STATIC", caption, Popup,
                GetSystemMetrics(0) / 2, GetSystemMetrics(1) / 2, 0, 0, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            if (owner == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
            SetForegroundWindow(owner);
            var info = new BoxInfo { Parent = owner, Message = message, Caption = caption };
            info.Size = Marshal.SizeOf<BoxInfo>();
            var user = new StringBuilder(514);
            var password = new StringBuilder(257);
            bool save = false;
            int error;
            try
            {
                error = Prompt(ref info, target, IntPtr.Zero, 0, user, user.Capacity, password, password.Capacity,
                    ref save, DoNotPersist | NoCertificates | AlwaysShow | GenericBox);
            }
            finally { DestroyWindow(owner); }
            if (error == Cancelled) return null;
            if (error != 0) throw new Win32Exception(error);
            return new CredentialEntry { UserName = user.ToString(), Secret = password.ToString() };
        }
    }
}
'@
}

function Get-KeyEntry([string]$Target) {
    Import-CredentialApi
    try {
        [ScoopBucket.Credentials]::Find($Target)
    } catch {
        # 1312: a sign-in without a password, such as SSH with a key.
        if ($_.Exception.GetBaseException().NativeErrorCode -ne 1312) { throw }
        throw 'Bitwarden machine key: this session has no access to Credential Manager, as over SSH. Install this from a normal window on the PC.'
    }
}

function Save-KeyEntry([string]$Target, [string]$Scope, [string]$Token) {
    Import-CredentialApi
    [ScoopBucket.Credentials]::Save($Target, $Scope, $Token)
}

function Read-KeyEntry([string]$Target, [string]$Message) {
    Import-CredentialApi
    [ScoopBucket.Credentials]::Ask($Target, 'Bitwarden machine key', $Message)
}

function Test-CanAsk {
    # Whether someone can answer a window: a desktop session, not CI or SSH.
    if ($env:CI -and $env:CI -notin 'false', '0') { return $false }
    if ($env:SSH_CONNECTION -or $env:SSH_CLIENT) { return $false }
    Test-InteractiveSession
}

function Test-InteractiveSession {
    # Invoke-ScoopCommand passes -NonInteractive on, so it also shows here.
    [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and
        -not ([Environment]::GetCommandLineArgs() -match '^(--?|/)noni')
}

function Get-PersistName([int]$Persist) {
    switch ($Persist) { 1 { 'this sign-in only' } 2 { 'this PC only' } 3 { 'roaming' } default { "type $_" } }
}

function ConvertTo-KeyScope([string]$Text) {
    # The tidy form of <organization id>[/<project id>], or nothing.
    $parts = $Text.Trim() -split '/'
    $ids = @(foreach ($part in $parts) {
        $id = [guid]::Empty
        if ([guid]::TryParse($part, [ref]$id) -and $id -ne [guid]::Empty) { $id.ToString() }
    })
    if ($parts.Count -le 2 -and $ids.Count -eq $parts.Count) { $ids -join '/' }
}

function Get-KeyProblem([string]$UserName, [string]$Secret) {
    # What is wrong with the form, without repeating either value.
    if (-not (ConvertTo-KeyScope $UserName)) {
        'The user name must be the Bitwarden organization id, or <organization id>/<project id>.'
    }
    # Bitwarden's form: 0.<token id>.<client secret>:<16-byte key in Base64>
    if ($Secret.Trim() -notmatch '^0\.[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.[^.:\s]+:[a-z0-9+/]{22}==$') {
        'The password must be the access token of a Bitwarden machine account. It starts with "0." and is not the organization id.'
    }
}

function Set-BitwardenMachineKey([string]$Target = 'Multiplex:BitwardenSecretsManager') {
    $hiddenTwin = ' Windows can hide a second entry with the same name: after you remove one, look for another.'
    $entries = @(Get-KeyEntry $Target)
    if ($entries.Count -gt 1) {
        $kinds = foreach ($e in $entries) {
            "$(Get-PersistName $e.Persist), $(if (Get-KeyProblem $e.UserName $e.Secret) { 'wrong form' } else { 'right form' })"
        }
        throw "Bitwarden machine key: Windows has $($entries.Count) entries named $Target ($($kinds -join '; ')), and can return the wrong one. Nothing was changed. Keep the right one, remove the other in Credential Manager, then install this again."
    }
    if ($entries.Count -eq 1) {
        $problem = @(Get-KeyProblem $entries[0].UserName $entries[0].Secret)
        if ($problem) {
            throw "Bitwarden machine key: the entry $Target is not in the right form. $($problem -join ' ') Nothing was changed. Remove the entry in Credential Manager if nothing else needs it, then install this again.$hiddenTwin"
        }
        Write-Host "  Bitwarden machine key: $Target is already saved ($(Get-PersistName $entries[0].Persist)); left as it is. If Bitwarden refuses it, remove it in Credential Manager and install this again.$hiddenTwin"
        return
    }

    if (-not (Test-CanAsk)) {
        throw "Bitwarden machine key: there is no entry yet, and nobody can answer a question here. Install this from a normal window on this PC, or run: cmdkey /generic:$Target /user:<organization id> /pass"
    }

    $intro = "Access to Bitwarden Secrets Manager for $([Environment]::UserDomainName)\$([Environment]::UserName) on $([Environment]::MachineName).`r`n`r`n" +
        "User name: the organization id, or <organization id>/<project id>.`r`nPassword: the access token of this PC's machine account."
    $message = $intro
    while ($true) {
        $answer = Read-KeyEntry $Target $message
        if (-not $answer) { throw 'Bitwarden machine key: cancelled, so nothing was saved.' }
        $problem = @(Get-KeyProblem $answer.UserName $answer.Secret)
        if (-not $problem) { break }
        $message = "$($problem -join "`r`n")`r`n`r`n$intro"
    }

    $scope = ConvertTo-KeyScope $answer.UserName
    $token = $answer.Secret.Trim()
    # Saving replaces an entry, and the box can stay open for a long time.
    if (@(Get-KeyEntry $Target)) { throw "Bitwarden machine key: another program saved $Target while the box was open. Nothing was changed. Install this again to check that entry." }
    Save-KeyEntry $Target $scope $token
    $saved = @(Get-KeyEntry $Target)
    if ($saved.Count -ne 1 -or $saved[0].UserName -cne $scope -or $saved[0].Secret -cne $token) {
        throw "Bitwarden machine key: Windows did not return $Target as it was saved. Check it in Credential Manager."
    }
    Write-Host "  Bitwarden machine key: saved as $Target for this PC. Whether Bitwarden accepts it is not checked here."
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not $env:Data) {
        Write-Host '  Bitwarden machine key: $env:Data is not set, so this is not set up.'
        return
    }
    Set-BitwardenMachineKey
}
