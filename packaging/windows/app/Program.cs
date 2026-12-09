using System;
using System.IO;
using System.Reflection;
using System.Runtime.CompilerServices;
using System.Threading;
using System.Windows.Forms;

namespace LightNovelHub;

internal static class Program
{
    internal const string AppName = "輕小說 EPUB 匯流站";

    // Per desktop session: the server's port allows one copy per machine user,
    // and a second launch only brings the first window forward.
    private const string MutexName = @"Local\lightnovel-epub-hub";
    internal const string ShowEventName = @"Local\lightnovel-epub-hub-show";

    /// <summary>
    /// <c>--background</c>: started at login (see <see cref="StartAtLogin"/>),
    /// so the app runs in the tray and shows no window until asked.
    /// </summary>
    [STAThread]
    private static int Main(string[] args)
    {
        var background = Array.IndexOf(args, StartAtLogin.BackgroundArg) >= 0;
        using var mutex = new Mutex(true, MutexName, out var first);
        if (!first)
        {
            // Already running: a login start has nothing to add, a double
            // click brings the window forward.
            if (background) return 0;
            try
            {
                using var show = EventWaitHandle.OpenExisting(ShowEventName);
                show.Set();
            }
            catch (WaitHandleCannotBeOpenedException)
            {
                // The first copy is still starting; its window appears anyway.
            }
            return 0;
        }

        var paths = AppPaths.FromExecutable();
        // The WebView2 assemblies live in bin\ to keep the folder's top level to
        // the one program users start. UnsafeLoadFrom, not LoadFrom: Explorer
        // marks every file it unzips from a downloaded zip as coming from the
        // internet, and .NET Framework refuses LoadFrom on such a file
        // (NotSupportedException, "loadFromRemoteSources"). These files are
        // the app's own, beside the exe that the user chose to run.
        AppDomain.CurrentDomain.AssemblyResolve += (_, e) =>
        {
            var file = Path.Combine(paths.Bin, new AssemblyName(e.Name).Name + ".dll");
            return File.Exists(file) ? Assembly.UnsafeLoadFrom(file) : null;
        };
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);
        Run(paths, background);
        return 0;
    }

    // Separate so the JIT resolves WebView2 types only after the resolver above
    // is registered.
    [MethodImpl(MethodImplOptions.NoInlining)]
    private static void Run(AppPaths paths, bool background) =>
        Application.Run(new MainForm(paths, background));
}

/// <summary>Folders of the portable build, relative to this executable.</summary>
internal sealed class AppPaths
{
    private AppPaths(string root, string data)
    {
        Root = root;
        Data = data;
    }

    public string Root { get; }
    public string Data { get; }
    public string Bin => Path.Combine(Root, "bin");
    public string Server => Path.Combine(Bin, "server.exe");
    public string Logs => Path.Combine(Data, "logs");
    public string WebViewData => Path.Combine(Data, "webview");
    public string WindowSettings => Path.Combine(Data, "window.json");

    /// <summary>
    /// The server resolves the same DATA_DIR, so the window's files sit
    /// beside the library.
    /// </summary>
    public static AppPaths FromExecutable()
    {
        var root = Path.GetDirectoryName(Application.ExecutablePath)!;
        var data = Environment.GetEnvironmentVariable("DATA_DIR");
        return new AppPaths(root, string.IsNullOrEmpty(data) ? Path.Combine(root, "data") : Path.GetFullPath(data));
    }
}
