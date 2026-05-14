// dseek-pty: ConPTY wrapper for Windows. Spawns a child process under a pseudo-console
// so it gets a real TTY, then fans the PTY output to (a named pipe + a transcript log)
// and pipes (a named-pipe input stream) into the PTY input.
//
// Usage:
//   dseek-pty.exe --name NAME --workdir DIR --pipe-in NAME-in --pipe-out NAME-out
//                 --log PATH [--env KEY=VAL ...] [--pidfile PATH] -- <command-line-to-run>
//
// Lifetime: dies when the child dies, or when the parent sends Ctrl+Break / closes the pipes.
//
// This is the linchpin of the Windows port. It's a single-file .NET 8 publish:
//   dotnet publish -c Release -r win-x64 --self-contained=false -o ..

using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Dseek;

internal static class Program
{
    private const int BufferSize = 4096;

    public static async Task<int> Main(string[] args)
    {
        if (args.Length == 0 || args[0] is "--help" or "-h")
        {
            PrintUsage();
            return args.Length == 0 ? 64 : 0;
        }

        var opts = ParseArgs(args);
        if (opts is null) return 64;

        if (!OperatingSystem.IsWindows())
        {
            Console.Error.WriteLine("dseek-pty requires Windows (ConPTY is a Win32 API). Run via the bash scripts on macOS/Linux.");
            return 1;
        }

        try
        {
            return await Run(opts);
        }
        catch (Exception ex)
        {
            Console.Error.WriteLine($"dseek-pty: fatal: {ex.Message}");
            return 1;
        }
    }

    private static void PrintUsage()
    {
        Console.Error.WriteLine(
            "usage: dseek-pty --name NAME --workdir DIR --pipe-in PIPE --pipe-out PIPE --log PATH\n" +
            "                 [--pidfile PATH] [--env KEY=VAL ...] -- <command> [args...]");
    }

    private sealed class Options
    {
        public string Name = "";
        public string Workdir = "";
        public string PipeIn = "";
        public string PipeOut = "";
        public string LogPath = "";
        public string? PidFile;
        public Dictionary<string, string> Env = new();
        public List<string> Command = new();
    }

    private static Options? ParseArgs(string[] args)
    {
        var o = new Options();
        var i = 0;
        while (i < args.Length)
        {
            var a = args[i];
            if (a == "--") { i++; break; }
            if (a == "--name")    { o.Name = args[++i]; }
            else if (a == "--workdir") { o.Workdir = args[++i]; }
            else if (a == "--pipe-in") { o.PipeIn = args[++i]; }
            else if (a == "--pipe-out") { o.PipeOut = args[++i]; }
            else if (a == "--log") { o.LogPath = args[++i]; }
            else if (a == "--pidfile") { o.PidFile = args[++i]; }
            else if (a == "--env")
            {
                var kv = args[++i];
                var eq = kv.IndexOf('=');
                if (eq <= 0) { Console.Error.WriteLine($"bad --env: {kv}"); return null; }
                o.Env[kv[..eq]] = kv[(eq + 1)..];
            }
            else { Console.Error.WriteLine($"unknown flag: {a}"); return null; }
            i++;
        }
        for (; i < args.Length; i++) o.Command.Add(args[i]);

        if (string.IsNullOrEmpty(o.Name) || string.IsNullOrEmpty(o.Workdir) ||
            string.IsNullOrEmpty(o.PipeIn) || string.IsNullOrEmpty(o.PipeOut) ||
            string.IsNullOrEmpty(o.LogPath) || o.Command.Count == 0)
        {
            PrintUsage();
            return null;
        }
        return o;
    }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    private static async Task<int> Run(Options o)
    {
        if (o.PidFile is not null)
            File.WriteAllText(o.PidFile, Environment.ProcessId.ToString());

        Directory.CreateDirectory(Path.GetDirectoryName(o.LogPath)!);

        // Pipes for child stdio. We give the child the read end of inputPipe and the write end of outputPipe.
        SafePipeHandles pipes = CreatePipePair();

        IntPtr hPC = IntPtr.Zero;
        try
        {
            // 200x50 fixed; we don't bother resizing.
            var size = new COORD { X = 200, Y = 50 };
            int hr = CreatePseudoConsole(size, pipes.InputRead, pipes.OutputWrite, 0, out hPC);
            if (hr != 0) throw new InvalidOperationException($"CreatePseudoConsole failed: 0x{hr:X}");

            // The child holds the other ends; we drop ours so EOF propagates correctly.
            ClosePipeHandle(pipes.InputRead);
            ClosePipeHandle(pipes.OutputWrite);

            var cmdline = BuildCommandLine(o.Command);
            var pi = StartChildAttachedToPty(cmdline, o.Workdir, o.Env, hPC);

            // Two server pipes: one for input from PowerShell, one for output to PowerShell.
            // PipeDirection here is from OUR perspective.
            using var pipeIn = new NamedPipeServerStream(o.PipeIn, PipeDirection.In, 1,
                PipeTransmissionMode.Byte, PipeOptions.Asynchronous, BufferSize, BufferSize);
            using var pipeOut = new NamedPipeServerStream(o.PipeOut, PipeDirection.Out, 1,
                PipeTransmissionMode.Byte, PipeOptions.Asynchronous, BufferSize, BufferSize);

            using var transcript = new FileStream(o.LogPath, FileMode.Create, FileAccess.Write,
                FileShare.Read | FileShare.Delete, BufferSize);

            using var cts = new CancellationTokenSource();

            // PTY output → transcript + (named pipe if a client connects).
            var outTask = Task.Run(() => FanPtyOutput(pipes.OutputRead, transcript, pipeOut, cts.Token));
            // Named pipe input → PTY input.
            var inTask = Task.Run(() => PumpPipeInput(pipeIn, pipes.InputWrite, cts.Token));

            // Wait for the child to exit.
            await Task.Run(() => WaitForSingleObject(pi.hProcess, INFINITE));
            cts.Cancel();
            try { await Task.WhenAll(outTask, inTask).WaitAsync(TimeSpan.FromSeconds(2)); }
            catch { /* best-effort drain */ }

            GetExitCodeProcess(pi.hProcess, out uint code);
            return (int)code;
        }
        finally
        {
            if (hPC != IntPtr.Zero) ClosePseudoConsole(hPC);
            ClosePipeHandle(pipes.InputWrite);
            ClosePipeHandle(pipes.OutputRead);
            if (o.PidFile is not null) try { File.Delete(o.PidFile); } catch { /* ignore */ }
        }
    }

    private static void FanPtyOutput(IntPtr ptyOut, FileStream transcript,
        NamedPipeServerStream pipe, CancellationToken ct)
    {
        var buf = new byte[BufferSize];
        bool pipeConnected = false;
        var connectTask = pipe.WaitForConnectionAsync(ct);

        using var fs = new FileStream(new Microsoft.Win32.SafeHandles.SafeFileHandle(ptyOut, false),
            FileAccess.Read, BufferSize, isAsync: false);

        while (!ct.IsCancellationRequested)
        {
            int n;
            try { n = fs.Read(buf, 0, buf.Length); }
            catch { break; }
            if (n <= 0) break;

            transcript.Write(buf, 0, n);
            transcript.Flush();

            if (!pipeConnected && connectTask.IsCompletedSuccessfully) pipeConnected = true;
            if (pipeConnected)
            {
                try { pipe.Write(buf, 0, n); pipe.Flush(); }
                catch { pipeConnected = false; /* client dropped; keep transcripting */ }
            }
        }
    }

    private static void PumpPipeInput(NamedPipeServerStream pipe, IntPtr ptyIn, CancellationToken ct)
    {
        try { pipe.WaitForConnection(); } catch { return; }
        var buf = new byte[BufferSize];

        using var fs = new FileStream(new Microsoft.Win32.SafeHandles.SafeFileHandle(ptyIn, false),
            FileAccess.Write, BufferSize, isAsync: false);

        while (!ct.IsCancellationRequested)
        {
            int n;
            try { n = pipe.Read(buf, 0, buf.Length); }
            catch { break; }
            if (n <= 0) break;
            try { fs.Write(buf, 0, n); fs.Flush(); }
            catch { break; }
        }
    }

    private static string BuildCommandLine(List<string> argv)
    {
        // CommandLineToArgvW-compatible quoting.
        var sb = new StringBuilder();
        for (int i = 0; i < argv.Count; i++)
        {
            if (i > 0) sb.Append(' ');
            sb.Append(QuoteArg(argv[i]));
        }
        return sb.ToString();
    }

    private static string QuoteArg(string s)
    {
        if (s.Length > 0 && s.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return s;
        var sb = new StringBuilder("\"");
        int backslashes = 0;
        foreach (var c in s)
        {
            if (c == '\\') { backslashes++; continue; }
            if (c == '"') { sb.Append('\\', backslashes * 2 + 1); sb.Append('"'); backslashes = 0; continue; }
            sb.Append('\\', backslashes); backslashes = 0;
            sb.Append(c);
        }
        sb.Append('\\', backslashes * 2);
        sb.Append('"');
        return sb.ToString();
    }

    // -------------------- Win32 P/Invoke --------------------

    private const uint INFINITE = 0xFFFFFFFF;

    private const int EXTENDED_STARTUPINFO_PRESENT = 0x00080000;
    private static readonly IntPtr PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = (IntPtr)0x00020016;

    [StructLayout(LayoutKind.Sequential)]
    private struct COORD { public short X; public short Y; }

    [StructLayout(LayoutKind.Sequential)]
    private struct STARTUPINFOEX
    {
        public STARTUPINFO StartupInfo;
        public IntPtr lpAttributeList;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct STARTUPINFO
    {
        public int cb;
        public string? lpReserved;
        public string? lpDesktop;
        public string? lpTitle;
        public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
        public short wShowWindow, cbReserved2;
        public IntPtr lpReserved2;
        public IntPtr hStdInput, hStdOutput, hStdError;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct PROCESS_INFORMATION
    {
        public IntPtr hProcess, hThread;
        public int dwProcessId, dwThreadId;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct SECURITY_ATTRIBUTES
    {
        public int nLength;
        public IntPtr lpSecurityDescriptor;
        public int bInheritHandle;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern int CreatePseudoConsole(COORD size, IntPtr hInput, IntPtr hOutput, uint flags, out IntPtr phPC);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern void ClosePseudoConsole(IntPtr hPC);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CreatePipe(out IntPtr hReadPipe, out IntPtr hWritePipe, IntPtr lpPipeAttributes, int nSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr hObject);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool InitializeProcThreadAttributeList(IntPtr lpAttributeList, int dwAttributeCount, int dwFlags, ref IntPtr lpSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool UpdateProcThreadAttribute(IntPtr lpAttributeList, uint dwFlags, IntPtr Attribute, IntPtr lpValue, IntPtr cbSize, IntPtr lpPreviousValue, IntPtr lpReturnSize);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern void DeleteProcThreadAttributeList(IntPtr lpAttributeList);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool CreateProcess(
        string? lpApplicationName,
        string lpCommandLine,
        IntPtr lpProcessAttributes,
        IntPtr lpThreadAttributes,
        bool bInheritHandles,
        int dwCreationFlags,
        IntPtr lpEnvironment,
        string? lpCurrentDirectory,
        [In] ref STARTUPINFOEX lpStartupInfo,
        out PROCESS_INFORMATION lpProcessInformation);

    [DllImport("kernel32.dll")]
    private static extern uint WaitForSingleObject(IntPtr hHandle, uint dwMilliseconds);

    [DllImport("kernel32.dll")]
    private static extern bool GetExitCodeProcess(IntPtr hProcess, out uint lpExitCode);

    private struct SafePipeHandles
    {
        public IntPtr InputRead, InputWrite, OutputRead, OutputWrite;
    }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    private static SafePipeHandles CreatePipePair()
    {
        var h = new SafePipeHandles();
        if (!CreatePipe(out h.InputRead, out h.InputWrite, IntPtr.Zero, 0)) ThrowLast("CreatePipe (in)");
        if (!CreatePipe(out h.OutputRead, out h.OutputWrite, IntPtr.Zero, 0)) ThrowLast("CreatePipe (out)");
        return h;
    }

    private static void ClosePipeHandle(IntPtr h) { if (h != IntPtr.Zero) CloseHandle(h); }

    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    private static PROCESS_INFORMATION StartChildAttachedToPty(string cmdline, string workdir,
        Dictionary<string, string> envOverrides, IntPtr hPC)
    {
        // Build the attribute list that attaches the child to our pseudo-console.
        IntPtr attrSize = IntPtr.Zero;
        InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref attrSize);
        IntPtr attrList = Marshal.AllocHGlobal(attrSize);
        try
        {
            if (!InitializeProcThreadAttributeList(attrList, 1, 0, ref attrSize)) ThrowLast("InitializeProcThreadAttributeList");
            if (!UpdateProcThreadAttribute(attrList, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
                    hPC, (IntPtr)IntPtr.Size, IntPtr.Zero, IntPtr.Zero))
                ThrowLast("UpdateProcThreadAttribute");

            var si = new STARTUPINFOEX();
            si.StartupInfo.cb = Marshal.SizeOf<STARTUPINFOEX>();
            si.lpAttributeList = attrList;

            // Build merged environment block.
            IntPtr envBlock = BuildEnvironmentBlock(envOverrides);
            try
            {
                if (!CreateProcess(null, cmdline, IntPtr.Zero, IntPtr.Zero, false,
                        EXTENDED_STARTUPINFO_PRESENT | 0x00000400 /* CREATE_UNICODE_ENVIRONMENT */,
                        envBlock, workdir, ref si, out var pi))
                    ThrowLast("CreateProcess");
                return pi;
            }
            finally
            {
                if (envBlock != IntPtr.Zero) Marshal.FreeHGlobal(envBlock);
            }
        }
        finally
        {
            DeleteProcThreadAttributeList(attrList);
            Marshal.FreeHGlobal(attrList);
        }
    }

    private static IntPtr BuildEnvironmentBlock(Dictionary<string, string> overrides)
    {
        // Start from current env, apply overrides, serialize as Unicode KEY=VAL\0KEY=VAL\0...\0
        var merged = new SortedDictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (System.Collections.DictionaryEntry kv in Environment.GetEnvironmentVariables())
            merged[(string)kv.Key] = (string)(kv.Value ?? "");
        foreach (var kv in overrides) merged[kv.Key] = kv.Value;

        var sb = new StringBuilder();
        foreach (var kv in merged) { sb.Append(kv.Key).Append('=').Append(kv.Value).Append('\0'); }
        sb.Append('\0');
        return Marshal.StringToHGlobalUni(sb.ToString());
    }

    private static void ThrowLast(string what)
    {
        var err = Marshal.GetLastWin32Error();
        throw new InvalidOperationException($"{what} failed: Win32 error 0x{err:X} ({err})");
    }
}
