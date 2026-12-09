using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

namespace LightNovelHub;

/// <summary>
/// bin\server.exe started with --shell: no console window, output in
/// data\logs\server.log, stopped by closing its stdin.
/// </summary>
/// <remarks>
/// The server and every job and engine process it starts belong to a job
/// object that ends them all when this process exits, so a crash of the
/// window never leaves downloads running unseen.
/// </remarks>
internal sealed class ServerProcess : IDisposable
{
    private const int TailLines = 15;
    private const string UpdatePrefix = "update-ready ";

    private readonly AppPaths paths;
    private readonly Process process;
    private readonly IntPtr job;
    private readonly StreamWriter log;
    private readonly Queue<string> tail = new();
    private readonly object gate = new();
    private bool started;
    private bool ready;

    public ServerProcess(AppPaths paths)
    {
        this.paths = paths;
        Directory.CreateDirectory(paths.Logs);
        KeepPreviousLog();
        log = new StreamWriter(LogFile, false, new UTF8Encoding(false)) { AutoFlush = true };
        job = JobObject.CreateKillOnClose();
        process = new Process
        {
            EnableRaisingEvents = true,
            StartInfo = new ProcessStartInfo(paths.Server, "--shell")
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = paths.Root,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
            },
        };
        process.OutputDataReceived += (_, e) => OnLine(e.Data);
        process.ErrorDataReceived += (_, e) => OnLine(e.Data);
        process.Exited += (_, _) =>
        {
            // Let the output readers drain before reporting.
            process.WaitForExit();
            Exited?.Invoke(process.ExitCode);
        };
    }

    /// <summary>The UI address, once the server listens. Raised on a pool thread.</summary>
    public event Action<string>? Ready;

    /// <summary>The server's exit code. Raised on a pool thread.</summary>
    public event Action<int>? Exited;

    /// <summary>
    /// The server staged a release in this folder and asks to install it
    /// (<c>update-ready &lt;folder&gt;</c>). Raised on a pool thread.
    /// </summary>
    public event Action<string>? UpdateReady;

    public string LogFile => Path.Combine(paths.Logs, "server.log");

    /// <summary>The log of the run before this one.</summary>
    public string PreviousLogFile => Path.Combine(paths.Logs, "server.prev.log");

    /// <summary>The last lines the server wrote, for an error message.</summary>
    public string Tail
    {
        get
        {
            lock (gate) return string.Join(Environment.NewLine, tail);
        }
    }

    /// <exception cref="Win32Exception">server.exe is missing or blocked.</exception>
    public void Start()
    {
        process.Start();
        started = true;
        JobObject.Assign(job, process.Handle);
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
    }

    /// <summary>
    /// Asks the server to stop, waits up to <paramref name="timeout"/>, then
    /// ends whatever is left, including running downloads (they resume on the
    /// next start).
    /// </summary>
    public void Stop(TimeSpan timeout)
    {
        if (!started) return;
        try
        {
            process.StandardInput.Close();
        }
        catch (IOException)
        {
            // Already gone.
        }
        process.WaitForExit((int)timeout.TotalMilliseconds);
        JobObject.Terminate(job);
    }

    public void Dispose()
    {
        JobObject.Close(job);
        process.Dispose();
        lock (gate) log.Dispose();
    }

    /// <summary>
    /// Keeps the last run's log as server.prev.log: after a rolled-back
    /// update, the old version starts again and would otherwise erase the
    /// log of the version that failed.
    /// </summary>
    private void KeepPreviousLog()
    {
        try
        {
            if (!File.Exists(LogFile)) return;
            if (File.Exists(PreviousLogFile)) File.Delete(PreviousLogFile);
            File.Move(LogFile, PreviousLogFile);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Only the older log is lost; the new one is written all the same.
        }
    }

    private void OnLine(string? line)
    {
        if (line == null) return;
        string? url = null;
        string? update = null;
        lock (gate)
        {
            log.WriteLine(line);
            tail.Enqueue(line);
            while (tail.Count > TailLines) tail.Dequeue();
            if (!ready && line.StartsWith("ready ", StringComparison.Ordinal))
            {
                ready = true;
                url = line.Substring("ready ".Length).Trim();
            }
            else if (line.StartsWith(UpdatePrefix, StringComparison.Ordinal))
            {
                update = line.Substring(UpdatePrefix.Length).Trim();
            }
        }
        if (url != null) Ready?.Invoke(url);
        if (update != null) UpdateReady?.Invoke(update);
    }
}

/// <summary>A Win32 job object whose processes end when its last handle closes.</summary>
internal static class JobObject
{
    private const int ExtendedLimitInformation = 9;
    private const uint KillOnJobClose = 0x2000;

    public static IntPtr CreateKillOnClose()
    {
        var job = CreateJobObject(IntPtr.Zero, null);
        if (job == IntPtr.Zero) throw new Win32Exception();
        var info = new ExtendedLimit { Basic = new BasicLimit { LimitFlags = KillOnJobClose } };
        if (!SetInformationJobObject(job, ExtendedLimitInformation, ref info, Marshal.SizeOf(typeof(ExtendedLimit))))
        {
            var error = new Win32Exception();
            CloseHandle(job);
            throw error;
        }
        return job;
    }

    public static void Assign(IntPtr job, IntPtr process)
    {
        if (!AssignProcessToJobObject(job, process)) throw new Win32Exception();
    }

    public static void Terminate(IntPtr job) => TerminateJobObject(job, 1);

    public static void Close(IntPtr job) => CloseHandle(job);

    [StructLayout(LayoutKind.Sequential)]
    private struct BasicLimit
    {
        public long PerProcessUserTimeLimit;
        public long PerJobUserTimeLimit;
        public uint LimitFlags;
        public UIntPtr MinimumWorkingSetSize;
        public UIntPtr MaximumWorkingSetSize;
        public uint ActiveProcessLimit;
        public UIntPtr Affinity;
        public uint PriorityClass;
        public uint SchedulingClass;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IoCounters
    {
        public ulong ReadOperationCount;
        public ulong WriteOperationCount;
        public ulong OtherOperationCount;
        public ulong ReadTransferCount;
        public ulong WriteTransferCount;
        public ulong OtherTransferCount;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ExtendedLimit
    {
        public BasicLimit Basic;
        public IoCounters Io;
        public UIntPtr ProcessMemoryLimit;
        public UIntPtr JobMemoryLimit;
        public UIntPtr PeakProcessMemoryUsed;
        public UIntPtr PeakJobMemoryUsed;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateJobObject(IntPtr attributes, string? name);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool SetInformationJobObject(IntPtr job, int infoClass, ref ExtendedLimit info, int length);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool TerminateJobObject(IntPtr job, uint exitCode);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CloseHandle(IntPtr handle);
}
