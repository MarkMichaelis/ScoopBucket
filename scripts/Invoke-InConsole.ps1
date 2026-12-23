<#
.SYNOPSIS
    Test helper: run PowerShell code in a new, real console, send it keys, and
    record what its screen shows (#693).

.DESCRIPTION
    Windows creates a console for the child process, as it does for a window the
    owner opens; the window itself is hidden. This script attaches to that
    console, reads the characters on its screen, and types into its keyboard
    buffer. Nothing is faked: the child's input is not redirected, and the
    screen text is what the console holds after it has handled the color codes.

    Run it in a process of its own (pwsh -File), because attaching means giving
    up the console the process has.

    Each step waits until the screen matches a pattern and has stopped
    changing, then sends its key. A step that never matches ends the run; its
    screen is recorded all the same.
    The child is always ended before this script returns.

.PARAMETER PlanPath
    A JSON file: { "Command": "...", "Steps": [ { "WaitFor": "regex",
    "GiveUpOn": "regex", "TimeoutSeconds": 60, "Key": "DownArrow" } ] }. Key is
    a ConsoleKey name; leave it out to only look at the screen. GiveUpOn,
    optional, ends the wait early when the screen shows the step cannot match.

.PARAMETER ResultPath
    Where to write the JSON result: one { Matched, Screen } per step reached,
    where Screen is the list of rows.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PlanPath,
    [Parameter(Mandatory)][string]$ResultPath
)
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class ConsoleReader
{
    [StructLayout(LayoutKind.Sequential)] private struct Coord { public short X, Y; }
    [StructLayout(LayoutKind.Sequential)] private struct SmallRect { public short Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] private struct BufferInfo { public Coord Size, Cursor; public ushort Attributes; public SmallRect Window; public Coord Max; }
    // INPUT_RECORD with its KEY_EVENT_RECORD laid out in place.
    [StructLayout(LayoutKind.Explicit, CharSet = CharSet.Unicode, Size = 20)]
    private struct KeyRecord
    {
        [FieldOffset(0)] public ushort EventType;
        [FieldOffset(4)] public int KeyDown;
        [FieldOffset(8)] public ushort Repeat;
        [FieldOffset(10)] public ushort VirtualKey;
        [FieldOffset(12)] public ushort ScanCode;
        [FieldOffset(14)] public ushort Char;
        [FieldOffset(16)] public uint ControlKeys;
    }

    [DllImport("kernel32", SetLastError = true)] private static extern bool FreeConsole();
    [DllImport("kernel32", SetLastError = true)] private static extern bool AttachConsole(uint processId);
    [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);
    [DllImport("kernel32", SetLastError = true)] private static extern bool GetConsoleScreenBufferInfo(SafeFileHandle h, out BufferInfo info);
    [DllImport("kernel32", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool ReadConsoleOutputCharacterW(SafeFileHandle h, [Out] char[] text, uint length, Coord at, out uint read);
    [DllImport("kernel32", SetLastError = true)] private static extern bool WriteConsoleInputW(SafeFileHandle h, KeyRecord[] records, uint count, out uint written);

    public static bool Attach(int processId) { FreeConsole(); return AttachConsole((uint)processId); }

    private static SafeFileHandle Open(string name)
    {
        var h = CreateFileW(name, 0xC0000000, 3, IntPtr.Zero, 3, 0, IntPtr.Zero);
        if (h.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), "Opening " + name);
        return h;
    }

    // The rows the window shows now. CONOUT$ is opened each time, because it
    // names whichever screen is active (the picker switches to a second one).
    public static string[] ReadScreen()
    {
        using (var h = Open("CONOUT$"))
        {
            BufferInfo info;
            if (!GetConsoleScreenBufferInfo(h, out info)) throw new Win32Exception(Marshal.GetLastWin32Error());
            int width = info.Window.Right - info.Window.Left + 1;
            var rows = new string[info.Window.Bottom - info.Window.Top + 1];
            for (int i = 0; i < rows.Length; i++)
            {
                var text = new char[width];
                uint read;
                var at = new Coord { X = info.Window.Left, Y = (short)(info.Window.Top + i) };
                if (!ReadConsoleOutputCharacterW(h, text, (uint)width, at, out read)) throw new Win32Exception(Marshal.GetLastWin32Error());
                rows[i] = new string(text, 0, (int)read).TrimEnd(' ', '\0');
            }
            return rows;
        }
    }

    public static void SendKey(ushort virtualKey)
    {
        using (var h = Open("CONIN$"))
        {
            var down = new KeyRecord { EventType = 1, KeyDown = 1, Repeat = 1, VirtualKey = virtualKey };
            if (virtualKey < 0x20) down.Char = virtualKey;   // Enter, Esc, Backspace, Tab
            if (virtualKey >= 'A' && virtualKey <= 'Z') down.Char = (ushort)(virtualKey + 32);   // typed in lower case
            if (virtualKey == 0xBF) down.Char = '/';   // Oem2, on a US keyboard
            var up = down; up.KeyDown = 0;
            uint written;
            if (!WriteConsoleInputW(h, new[] { down, up }, 2, out written)) throw new Win32Exception(Marshal.GetLastWin32Error());
            if (written != 2) throw new InvalidOperationException("The console took " + written + " of 2 key events.");
        }
    }
}
'@

$plan = Get-Content -LiteralPath $PlanPath -Raw | ConvertFrom-Json
$steps = [System.Collections.Generic.List[object]]::new()
$failure = $null
$encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($plan.Command))
# Start-Process without redirection gives the child a console of its own.
$child = Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NoExit', '-EncodedCommand', $encoded -WindowStyle Hidden -PassThru
try {
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while (-not [ConsoleReader]::Attach($child.Id)) {
        if ($child.HasExited -or [DateTime]::UtcNow -gt $deadline) { throw "Could not attach to the child's console (exited: $($child.HasExited))." }
        Start-Sleep -Milliseconds 200
    }
    foreach ($step in $plan.Steps) {
        $deadline = [DateTime]::UtcNow.AddSeconds($step.TimeoutSeconds)
        $text = $null
        do {
            Start-Sleep -Milliseconds 250
            $before = $text
            $screen = [ConsoleReader]::ReadScreen()
            $text = $screen -join "`n"
            # A frame reaches the console in pieces, so only a screen that reads
            # the same twice counts.
            $settled = $text -ceq $before
            $matched = $settled -and $text -match $step.WaitFor
            $gaveUp = $settled -and $step.GiveUpOn -and $text -match $step.GiveUpOn
        } until ($matched -or $gaveUp -or $child.HasExited -or [DateTime]::UtcNow -gt $deadline)
        $steps.Add([pscustomobject]@{ Matched = $matched; Screen = $screen })
        if (-not $matched) { break }
        if ($step.Key) { [ConsoleReader]::SendKey([uint16][ConsoleKey]$step.Key) }
    }
} catch {
    $failure = "$_"
} finally {
    # A failure here must not lose the screens already read.
    try { if (-not $child.HasExited) { $child.Kill($true) } } catch { $failure = "$failure Could not end the child: $_".Trim() }
}
[pscustomobject]@{ Error = $failure; Steps = $steps.ToArray() } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $ResultPath -Encoding utf8
