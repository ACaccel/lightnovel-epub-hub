using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

namespace LightNovelHub;

/// <summary>
/// Installs a release the server staged in <c>data\update\staged\</c>.
/// </summary>
/// <remarks>
/// A running program cannot replace its own files on Windows, so the window
/// copies its exe to <c>data\update\updater\</c>, starts that copy with
/// <see cref="ApplyArg"/> and quits. The copy waits for it to exit, moves
/// each top-level entry the release contains (everything but <c>data\</c>)
/// aside into <c>data\update\previous\</c>, moves the new ones in and starts
/// the new version. That version sets <see cref="UpdatedEventName"/> once
/// its server is ready; if it does not within <see cref="StartTimeout"/>, or
/// a move fails, the old files and the database backup the server took come
/// back and the old version starts with <see cref="FailedArg"/>.
/// The arguments, the event name and the VERSION file are a contract between
/// releases: an old version's updater starts every later version.
/// </remarks>
internal static class Updater
{
    internal const string ApplyArg = "--apply-update";
    internal const string FailedArg = "--update-failed";
    internal const string ExeName = "lightnovel-epub-hub.exe";
    internal const string UpdatedEventName = @"Local\lightnovel-epub-hub-updated";
    private static readonly TimeSpan StartTimeout = TimeSpan.FromMinutes(2);
    private static readonly TimeSpan ExitTimeout = TimeSpan.FromSeconds(60);
    private const int MoveAttempts = 30;

    /// <summary>Copies this program where it can run while the folder is replaced.</summary>
    public static string Prepare(AppPaths paths)
    {
        var dir = Path.Combine(paths.UpdateDir, "updater");
        if (Directory.Exists(dir)) Directory.Delete(dir, true);
        Directory.CreateDirectory(dir);
        var exe = Path.Combine(dir, ExeName);
        File.Copy(Application.ExecutablePath, exe);
        var config = Application.ExecutablePath + ".config";
        if (File.Exists(config)) File.Copy(config, exe + ".config");
        // File.Copy keeps the internet mark of a downloaded zip's files; the
        // copy is the user's own program, started by it.
        DeleteFile(exe + ":Zone.Identifier");
        DeleteFile(exe + ".config:Zone.Identifier");
        return exe;
    }

    public static string Arguments(AppPaths paths, string staged, string from, string to) =>
        string.Join(" ", new[]
        {
            ApplyArg, paths.Root, paths.Data, staged,
            Process.GetCurrentProcess().Id.ToString(CultureInfo.InvariantCulture), from, to,
        }.Select(Quote));

    /// <summary><c>--apply-update &lt;root&gt; &lt;data&gt; &lt;staged&gt; &lt;pid&gt; &lt;from&gt; &lt;to&gt;</c></summary>
    public static int Run(string[] args)
    {
        if (args.Length != 7 || !int.TryParse(args[4], NumberStyles.None, CultureInfo.InvariantCulture, out var pid)) return 64;
        var (root, data, staged, from, to) = (args[1], args[2], args[3], args[5], args[6]);
        var log = new UpdateLog(Path.Combine(data, "logs", "update.log"));
        log.Write($"update {from} -> {to} in {root}");
        WaitForExit(pid, log);
        using var notice = new Notice(to);

        var previous = Path.Combine(data, "update", "previous");
        List<string> names;
        try
        {
            names = Directory.EnumerateFileSystemEntries(staged)
                .Select(Path.GetFileName)
                .Where(n => !string.Equals(n, "data", StringComparison.OrdinalIgnoreCase))
                .ToList();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // Nothing has moved yet: the old version starts again as it was.
            log.Write($"cannot read {staged}: {ex.Message}");
            Start(root, $"{FailedArg} {Quote(to)}", log);
            return 1;
        }
        var swap = new Swap(root, staged, previous, log);

        // Holding the app's mutex keeps a double click from starting the
        // half-replaced program (see WhileHoldingApp for when it cannot).
        using var updated = new EventWaitHandle(false, EventResetMode.ManualReset, UpdatedEventName);
        var installed = WhileHoldingApp(log, () =>
        {
            try
            {
                swap.Install(names);
                return true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                log.Write($"install failed: {ex.Message}");
                swap.Undo();
                return false;
            }
        });
        if (!installed)
        {
            Start(root, $"{FailedArg} {Quote(to)}", log);
            return 1;
        }

        var app = Start(root, "", log);
        if (app != null && WaitForStart(app, updated))
        {
            // The new version shows its own icon now.
            notice.Dispose();
            log.Write($"v{to} started");
            app.Dispose();
            TryDelete(previous, log);
            return 0;
        }

        log.Write($"v{to} did not start within {StartTimeout.TotalSeconds:0} s; restoring v{from}");
        if (app != null)
        {
            var exitedByItself = app.HasExited;
            try
            {
                if (!exitedByItself) app.Kill();
                app.WaitForExit((int)ExitTimeout.TotalMilliseconds);
            }
            catch (Exception ex) when (ex is Win32Exception or InvalidOperationException)
            {
                log.Write($"cannot end v{to}: {ex.Message}");
            }
            if (exitedByItself) log.Write($"v{to} exited with code {app.ExitCode}");
            else log.Write(app.HasExited ? $"v{to} was stopped" : $"v{to} still running");
            app.Dispose();
        }
        WhileHoldingApp(log, () =>
        {
            swap.Undo();
            RestoreDatabase(data, log);
            return true;
        });
        Start(root, $"{FailedArg} {Quote(to)}", log);
        return 1;
    }

    /// <summary>
    /// Runs <paramref name="step"/> holding the app's single-instance mutex,
    /// and closes the handle before returning: the version started next
    /// must find no other copy.
    /// </summary>
    /// <remarks>
    /// A copy that still holds the mutex after <see cref="ExitTimeout"/> does
    /// not stop the update: the step runs anyway, and the log says so.
    /// </remarks>
    private static bool WhileHoldingApp(UpdateLog log, Func<bool> step)
    {
        using var mutex = new Mutex(false, Program.MutexName);
        var owned = Acquire(mutex);
        if (!owned) log.Write($"another copy still holds the app's mutex after {ExitTimeout.TotalSeconds:0} s; going on without it");
        try
        {
            return step();
        }
        finally
        {
            if (owned) mutex.ReleaseMutex();
        }
    }

    private static void WaitForExit(int pid, UpdateLog log)
    {
        try
        {
            using var old = Process.GetProcessById(pid);
            if (!old.WaitForExit((int)ExitTimeout.TotalMilliseconds)) log.Write($"process {pid} still running");
        }
        catch (ArgumentException)
        {
            // Already gone.
        }
    }

    private static bool Acquire(Mutex mutex)
    {
        try
        {
            return mutex.WaitOne(ExitTimeout);
        }
        catch (AbandonedMutexException)
        {
            // The old window ended without releasing it; it is ours now.
            return true;
        }
    }

    private static bool WaitForStart(Process app, EventWaitHandle updated)
    {
        using var exited = new ManualResetEvent(false) { SafeWaitHandle = new SafeWaitHandle(app.Handle, false) };
        return WaitHandle.WaitAny(new WaitHandle[] { updated, exited }, StartTimeout) == 0;
    }

    private static Process? Start(string root, string arguments, UpdateLog log)
    {
        var exe = Path.Combine(root, ExeName);
        try
        {
            return Process.Start(new ProcessStartInfo(exe, arguments) { UseShellExecute = false, WorkingDirectory = root });
        }
        catch (Win32Exception ex)
        {
            log.Write($"cannot start {exe}: {ex.Message}");
            return null;
        }
    }

    /// <summary>Puts back the database as it was before the update.</summary>
    private static void RestoreDatabase(string data, UpdateLog log)
    {
        var backup = Path.Combine(data, "update", "app.db.bak");
        if (!File.Exists(backup))
        {
            log.Write("no database backup");
            return;
        }
        var db = Path.Combine(data, "app.db");
        try
        {
            // The newer version's journal goes first: SQLite would apply a
            // leftover -wal to the restored file. A journal that cannot go is
            // still open (the newer version runs on), so the backup is not
            // copied under it.
            foreach (var suffix in new[] { "-wal", "-shm" })
            {
                if (File.Exists(db + suffix)) File.Delete(db + suffix);
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            log.Write($"cannot remove the database journal, database not restored: {ex.Message}");
            return;
        }
        try
        {
            File.Copy(backup, db, true);
            log.Write("database restored");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            log.Write($"cannot restore the database: {ex.Message}");
        }
    }

    private static void TryDelete(string dir, UpdateLog log)
    {
        try
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // The new version's server removes it later.
            log.Write($"cannot remove {dir}: {ex.Message}");
        }
    }

    /// <summary>Quotes one argument the way CommandLineToArgvW reads it back.</summary>
    private static string Quote(string arg)
    {
        if (arg.Length > 0 && arg.IndexOfAny(new[] { ' ', '\t', '"' }) < 0) return arg;
        var quoted = new StringBuilder("\"");
        var slashes = 0;
        foreach (var c in arg)
        {
            if (c == '\\')
            {
                slashes++;
                continue;
            }
            // Backslashes before a quote are escaped, then the quote itself.
            quoted.Append('\\', c == '"' ? slashes * 2 + 1 : slashes).Append(c);
            slashes = 0;
        }
        // Backslashes before the closing quote, as in "C:\", are doubled.
        return quoted.Append('\\', slashes * 2).Append('"').ToString();
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool DeleteFile(string path);

    /// <summary>The file moves of one update, undoable in reverse.</summary>
    private sealed class Swap
    {
        private readonly string root;
        private readonly string staged;
        private readonly string previous;
        private readonly UpdateLog log;
        private readonly List<Entry> movedAside = new();
        private readonly List<Entry> installed = new();

        /// <summary>
        /// One entry being moved. <see cref="Arrived"/> turns true once the
        /// destination holds all of it: after a rename, or after the copy of
        /// a move to another drive (DATA_DIR elsewhere), whose source is
        /// deleted only then. Until that, the source is still whole and the
        /// destination may be partial.
        /// </summary>
        private sealed class Entry
        {
            public readonly string Name;
            public bool Arrived;

            public Entry(string name)
            {
                Name = name;
            }
        }

        public Swap(string root, string staged, string previous, UpdateLog log)
        {
            this.root = root;
            this.staged = staged;
            this.previous = previous;
            this.log = log;
        }

        public void Install(IEnumerable<string> names)
        {
            var list = names.ToList();
            if (Directory.Exists(previous)) Directory.Delete(previous, true);
            Directory.CreateDirectory(previous);
            foreach (var name in list)
            {
                var current = Path.Combine(root, name);
                if (!File.Exists(current) && !Directory.Exists(current)) continue;
                // Recorded before the move: one to another drive that fails
                // halfway has already written to the destination, or deleted
                // part of the source, and Undo must deal with it.
                var entry = new Entry(name);
                movedAside.Add(entry);
                Move(current, Path.Combine(previous, name), () => entry.Arrived = true);
            }
            foreach (var name in list)
            {
                var entry = new Entry(name);
                installed.Add(entry);
                Move(Path.Combine(staged, name), Path.Combine(root, name), () => entry.Arrived = true);
            }
            log.Write($"installed {string.Join(", ", installed.Select(e => e.Name))}");
        }

        /// <summary>Best effort: every step is tried, failures are logged.</summary>
        public void Undo()
        {
            var failed = 0;
            foreach (var entry in Enumerable.Reverse(installed))
            {
                if (!Try(() => Revert(entry, Path.Combine(staged, entry.Name), Path.Combine(root, entry.Name)))) failed++;
            }
            foreach (var entry in Enumerable.Reverse(movedAside))
            {
                if (!Try(() => Revert(entry, Path.Combine(root, entry.Name), Path.Combine(previous, entry.Name)))) failed++;
            }
            installed.Clear();
            movedAside.Clear();
            // A failed step leaves the folder mixed; README.txt tells how to
            // recover from data\update\previous\.
            log.Write(failed == 0
                ? "previous files restored"
                : $"previous files NOT fully restored: {failed} step(s) failed; the old files are in {previous}");
        }

        /// <summary>
        /// Reverts the move of <paramref name="entry"/> from
        /// <paramref name="source"/> to <paramref name="destination"/>. One
        /// that arrived is moved back, over whatever is left at the source.
        /// One that did not arrive left its source whole, so only what was
        /// written to the destination goes: moving that back would replace
        /// good files with partial ones.
        /// </summary>
        private static void Revert(Entry entry, string source, string destination)
        {
            if (entry.Arrived)
            {
                Move(destination, source, null);
            }
            else if (Directory.Exists(destination))
            {
                Directory.Delete(destination, true);
            }
            else if (File.Exists(destination))
            {
                File.Delete(destination);
            }
        }

        private bool Try(Action step)
        {
            try
            {
                step();
                return true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                log.Write($"restore step failed: {ex.Message}");
                return false;
            }
        }

        /// <summary>
        /// Renames, retrying while the just-ended processes or a virus
        /// scanner still hold a file; copies when the data folder is on
        /// another drive (DATA_DIR).
        /// </summary>
        private static void Move(string from, string to, Action? arrived)
        {
            var isDir = Directory.Exists(from);
            var sameDrive = string.Equals(Path.GetPathRoot(Path.GetFullPath(from)), Path.GetPathRoot(Path.GetFullPath(to)), StringComparison.OrdinalIgnoreCase);
            for (var attempt = 1; ; attempt++)
            {
                try
                {
                    if (!sameDrive)
                    {
                        CopyThenDelete(from, to, isDir, arrived);
                    }
                    else if (isDir)
                    {
                        Directory.Move(from, to);
                        arrived?.Invoke();
                    }
                    else
                    {
                        File.Move(from, to);
                        arrived?.Invoke();
                    }
                    return;
                }
                catch (Exception ex) when ((ex is IOException or UnauthorizedAccessException) && attempt < MoveAttempts)
                {
                    Thread.Sleep(1000);
                }
            }
        }

        private static void CopyThenDelete(string from, string to, bool isDir, Action? arrived)
        {
            if (!isDir)
            {
                File.Copy(from, to, true);
                arrived?.Invoke();
                File.Delete(from);
                return;
            }
            foreach (var dir in Directory.EnumerateDirectories(from, "*", SearchOption.AllDirectories))
            {
                Directory.CreateDirectory(Path.Combine(to, dir.Substring(from.Length + 1)));
            }
            Directory.CreateDirectory(to);
            foreach (var file in Directory.EnumerateFiles(from, "*", SearchOption.AllDirectories))
            {
                File.Copy(file, Path.Combine(to, file.Substring(from.Length + 1)), true);
            }
            arrived?.Invoke();
            Directory.Delete(from, true);
        }
    }

    /// <summary>
    /// A tray icon and notification while the files are swapped, which can
    /// take minutes on a slow disk; with no sign of activity, users restart
    /// the computer and are left with a half-replaced folder. Optional: a
    /// failure only means no icon, never a failed update.
    /// </summary>
    private sealed class Notice : IDisposable
    {
        private NotifyIcon? icon;

        public Notice(string to)
        {
            try
            {
                using var stream = typeof(Updater).Assembly.GetManifestResourceStream("app.ico");
                if (stream == null) return;
                using var full = new Icon(stream);
                icon = new NotifyIcon
                {
                    Icon = new Icon(full, SystemInformation.SmallIconSize),
                    Text = $"正在更新到 v{to}…",
                    Visible = true,
                };
                icon.ShowBalloonTip(10000, Program.AppName, $"正在更新到 v{to}，完成後會自動重新開啟，期間請不要關機。", ToolTipIcon.Info);
            }
            catch (Exception ex) when (ex is ExternalException or ArgumentException or InvalidOperationException)
            {
                Dispose();
            }
        }

        public void Dispose()
        {
            var shown = icon;
            if (shown == null) return;
            icon = null;
            try
            {
                shown.Visible = false;
                shown.Icon?.Dispose();
                shown.Dispose();
            }
            catch (Exception ex) when (ex is ExternalException or InvalidOperationException)
            {
                // The icon goes with the process anyway.
            }
        }
    }

    /// <summary>Appends to data\logs\update.log; logging never stops the update.</summary>
    private sealed class UpdateLog
    {
        private readonly string path;

        public UpdateLog(string path) => this.path = path;

        public void Write(string line)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                File.AppendAllText(path, $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {line}{Environment.NewLine}", new UTF8Encoding(false));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                // Nowhere else to report it.
            }
        }
    }
}
