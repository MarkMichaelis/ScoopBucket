// SshNormalSession: the forced command on the shared SSH key (#617).
//
// Windows OpenSSH gives an administrator account a fully elevated session
// (PowerShell/Win32-OpenSSH#1652). sshd runs this program, elevated, for
// every session the shared key opens; it starts what the client asked for
// with a normal-user token -- BUILTIN\Administrators deny-only, admin
// privileges removed, Medium integrity -- the same token Safer's "Normal
// User" level (runas /trustlevel:0x20000, BusyBox drop) gives:
//   - no SSH_ORIGINAL_COMMAND (ssh <pc>): sshd's DefaultShell, interactive;
//   - the sftp subsystem (sftp, scp): sftp-server.exe;
//   - any other command (ssh <pc> <command>): DefaultShell -c <command>.
// stdin, stdout and stderr pass through and its exit code is the child's.
// It never falls back to the elevated token: any failure exits 255.
//
// Compiled at install by Windows PowerShell 5.1 (Add-Type -OutputType
// ConsoleApplication), so it stays within C# 5.
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32;

public static class SshNormalSession
{
    const uint SAFER_SCOPEID_USER = 2;
    const uint SAFER_LEVELID_NORMALUSER = 0x20000;
    const uint SAFER_LEVEL_OPEN = 1;
    const int TokenIntegrityLevel = 25;
    const uint SE_GROUP_INTEGRITY = 0x20;
    const uint STARTF_USESTDHANDLES = 0x100;
    const uint INFINITE = 0xFFFFFFFF;
    const int STD_INPUT_HANDLE = -10, STD_OUTPUT_HANDLE = -11, STD_ERROR_HANDLE = -12;
    const string MediumIntegritySid = "S-1-16-8192";
    const string OpenSshKey = @"SOFTWARE\OpenSSH";

    [StructLayout(LayoutKind.Sequential)]
    struct SID_AND_ATTRIBUTES { public IntPtr Sid; public uint Attributes; }

    [StructLayout(LayoutKind.Sequential)]
    struct TOKEN_MANDATORY_LABEL { public SID_AND_ATTRIBUTES Label; }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct STARTUPINFO
    {
        public int cb; public string lpReserved; public string lpDesktop; public string lpTitle;
        public uint dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public ushort wShowWindow, cbReserved2; public IntPtr lpReserved2;
        public IntPtr hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public uint dwProcessId, dwThreadId; }

    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool SaferCreateLevel(uint scopeId, uint levelId, uint openFlags, out IntPtr levelHandle, IntPtr reserved);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool SaferComputeTokenFromLevel(IntPtr levelHandle, IntPtr inToken, out IntPtr outToken, uint flags, IntPtr reserved);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool SaferCloseLevel(IntPtr levelHandle);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool ConvertStringSidToSid(string sid, out IntPtr pSid);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool SetTokenInformation(IntPtr token, int infoClass, ref TOKEN_MANDATORY_LABEL info, int length);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern int GetLengthSid(IntPtr pSid);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    static extern bool CreateProcessAsUser(IntPtr token, string app, StringBuilder cmdLine, IntPtr pa, IntPtr ta,
        bool inherit, uint flags, IntPtr env, string cwd, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int n);
    [DllImport("kernel32.dll")] static extern uint WaitForSingleObject(IntPtr h, uint ms);
    [DllImport("kernel32.dll")] static extern bool GetExitCodeProcess(IntPtr h, out uint code);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr h);
    delegate bool ConsoleCtrlHandler(uint ctrlType);
    [DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(ConsoleCtrlHandler handler, bool add);

    // Ctrl+C belongs to the child: this process only waits for it. A
    // handler, unlike SetConsoleCtrlHandler(NULL, TRUE), is not inherited, so
    // the child still gets Ctrl+C. Kept in a field so it is not collected.
    static readonly ConsoleCtrlHandler IgnoreCtrl = delegate(uint ctrlType) { return true; };

    static void Check(bool ok, string what)
    {
        if (!ok) throw new Win32Exception(Marshal.GetLastWin32Error(), what + " failed");
    }

    static string Quote(string path)
    {
        return "\"" + path + "\"";
    }

    // sshd's DefaultShell, as OpenSSHServer sets it; cmd.exe without one.
    static string DefaultShell()
    {
        string shell = null;
        using (RegistryKey key = Registry.LocalMachine.OpenSubKey(OpenSshKey))
        {
            if (key != null) shell = key.GetValue("DefaultShell") as string;
        }
        if (String.IsNullOrEmpty(shell) || !File.Exists(shell))
            shell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
        return shell;
    }

    // The option that makes DefaultShell run one command: sshd's own
    // DefaultShellCommandOption when set, else /c for cmd.exe and -c for
    // the rest (pwsh, powershell, bash).
    static string CommandOption(string shell)
    {
        using (RegistryKey key = Registry.LocalMachine.OpenSubKey(OpenSshKey))
        {
            if (key != null)
            {
                string option = key.GetValue("DefaultShellCommandOption") as string;
                if (!String.IsNullOrEmpty(option)) return option;
            }
        }
        return Path.GetFileName(shell).Equals("cmd.exe", StringComparison.OrdinalIgnoreCase) ? "/c" : "-c";
    }

    // The program of a command line: up to the closing quote when it starts
    // with one, else up to the first space.
    static string FirstToken(string commandLine)
    {
        string text = commandLine.Trim();
        if (text.StartsWith("\""))
        {
            int end = text.IndexOf('"', 1);
            return end > 0 ? text.Substring(1, end - 1) : text.Trim('"');
        }
        int space = text.IndexOfAny(new char[] { ' ', '\t' });
        return space > 0 ? text.Substring(0, space) : text;
    }

    // Whether sshd is starting the sftp subsystem: sshd_config's
    // 'Subsystem sftp sftp-server.exe' (or internal-sftp) arrives as the
    // original command.
    public static bool IsSftp(string original)
    {
        string text = FirstToken(original);
        if (text.Equals("internal-sftp", StringComparison.OrdinalIgnoreCase)) return true;
        string name;
        try { name = Path.GetFileName(text); } catch (ArgumentException) { return false; }
        return name.Equals("sftp-server.exe", StringComparison.OrdinalIgnoreCase)
            || name.Equals("sftp-server", StringComparison.OrdinalIgnoreCase);
    }

    // sftp-server.exe: the configured path when it is a full one, else next
    // to the running sshd service, the Windows feature's or the MSI's copy.
    static string SftpServer(string original)
    {
        string text = FirstToken(original);
        if (Path.IsPathRooted(text) && File.Exists(text)) return text;
        string[] folders = new string[] {
            SshdFolder(),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "OpenSSH"),
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles), "OpenSSH")
        };
        foreach (string folder in folders)
        {
            if (String.IsNullOrEmpty(folder)) continue;
            string candidate = Path.Combine(folder, "sftp-server.exe");
            if (File.Exists(candidate)) return candidate;
        }
        return Path.Combine(folders[1], "sftp-server.exe");
    }

    // The folder of the sshd service's executable, or null.
    static string SshdFolder()
    {
        using (RegistryKey key = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\sshd"))
        {
            if (key == null) return null;
            string image = key.GetValue("ImagePath") as string;
            if (String.IsNullOrEmpty(image)) return null;
            image = Environment.ExpandEnvironmentVariables(image.Trim());
            if (image.StartsWith("\"")) { int end = image.IndexOf('"', 1); image = end > 0 ? image.Substring(1, end - 1) : image.Trim('"'); }
            try { return Path.GetDirectoryName(image); } catch (ArgumentException) { return null; }
        }
    }

    // One argument, quoted the way CommandLineToArgvW and .NET read it back,
    // so the shell gets exactly the text the client sent.
    public static string QuoteArgument(string text)
    {
        StringBuilder quoted = new StringBuilder("\"");
        int backslashes = 0;
        foreach (char c in text)
        {
            if (c == '\\') { backslashes++; continue; }
            if (c == '"') { quoted.Append('\\', backslashes * 2 + 1); quoted.Append('"'); }
            else { quoted.Append('\\', backslashes); quoted.Append(c); }
            backslashes = 0;
        }
        quoted.Append('\\', backslashes * 2);
        quoted.Append('"');
        return quoted.ToString();
    }

    // PowerShell's -c turns a failing native command's exit code into 1, so
    // a PowerShell command ends with this on a line of its own (a trailing
    // comment can't swallow it): the native code, or 1 for a failed cmdlet.
    // A failed cmdlet after a failed native command reports the native
    // command's code; an appended line can't tell which one came last.
    public const string PowerShellExit =
        "exit $(if ($?) { 0 } elseif ($LASTEXITCODE) { $LASTEXITCODE } else { 1 })";

    static bool IsPowerShell(string shell)
    {
        string name = Path.GetFileNameWithoutExtension(shell);
        return name.Equals("pwsh", StringComparison.OrdinalIgnoreCase)
            || name.Equals("powershell", StringComparison.OrdinalIgnoreCase);
    }

    // The command line to start with the normal-user token. cmd.exe parses
    // its own command line after /c, so it gets the command as it came;
    // every other shell gets it as one argument.
    public static string CommandLine(string original, string shell, string option)
    {
        if (String.IsNullOrEmpty(original) || original.Trim().Length == 0) return Quote(shell);
        if (IsSftp(original)) return Quote(SftpServer(original));
        if (Path.GetFileName(shell).Equals("cmd.exe", StringComparison.OrdinalIgnoreCase))
            return Quote(shell) + " " + option + " " + original;
        if (IsPowerShell(shell)) original = original + "\n" + PowerShellExit;
        return Quote(shell) + " " + option + " " + QuoteArgument(original);
    }

    static IntPtr NormalUserToken()
    {
        IntPtr level, token, sid;
        Check(SaferCreateLevel(SAFER_SCOPEID_USER, SAFER_LEVELID_NORMALUSER, SAFER_LEVEL_OPEN, out level, IntPtr.Zero), "SaferCreateLevel");
        try
        {
            Check(SaferComputeTokenFromLevel(level, IntPtr.Zero, out token, 0, IntPtr.Zero), "SaferComputeTokenFromLevel");
        }
        finally { SaferCloseLevel(level); }

        Check(ConvertStringSidToSid(MediumIntegritySid, out sid), "ConvertStringSidToSid");
        try
        {
            TOKEN_MANDATORY_LABEL label = new TOKEN_MANDATORY_LABEL();
            label.Label.Sid = sid;
            label.Label.Attributes = SE_GROUP_INTEGRITY;
            Check(SetTokenInformation(token, TokenIntegrityLevel, ref label,
                Marshal.SizeOf(typeof(TOKEN_MANDATORY_LABEL)) + GetLengthSid(sid)), "SetTokenInformation");
        }
        catch
        {
            CloseHandle(token);
            throw;
        }
        finally { LocalFree(sid); }
        return token;
    }

    public static int Main(string[] args)
    {
        try
        {
            SetConsoleCtrlHandler(IgnoreCtrl, true);

            string shell = DefaultShell();
            string command = CommandLine(Environment.GetEnvironmentVariable("SSH_ORIGINAL_COMMAND"), shell, CommandOption(shell));

            IntPtr token = NormalUserToken();
            try
            {
                STARTUPINFO si = new STARTUPINFO();
                si.cb = Marshal.SizeOf(typeof(STARTUPINFO));
                si.dwFlags = STARTF_USESTDHANDLES;
                si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
                si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
                si.hStdError = GetStdHandle(STD_ERROR_HANDLE);

                PROCESS_INFORMATION pi;
                Check(CreateProcessAsUser(token, null, new StringBuilder(command), IntPtr.Zero, IntPtr.Zero,
                    true, 0, IntPtr.Zero, null, ref si, out pi), "CreateProcessAsUser");
                CloseHandle(pi.hThread);
                WaitForSingleObject(pi.hProcess, INFINITE);
                uint code;
                GetExitCodeProcess(pi.hProcess, out code);
                CloseHandle(pi.hProcess);
                return (int)code;
            }
            finally { CloseHandle(token); }
        }
        catch (Exception e)
        {
            Console.Error.WriteLine("SshNormalSession: could not start a non-elevated session: " + e.Message);
            return 255;
        }
    }
}
