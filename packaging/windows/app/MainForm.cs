using System;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

namespace LightNovelHub;

/// <summary>
/// The app window: starts the server, shows its web UI in WebView2, and
/// keeps a tray icon. Closing hides to the tray unless the user chose to quit
/// on close (set in the web UI's settings dialog).
/// </summary>
internal sealed class MainForm : Form
{
    private static readonly TimeSpan StopTimeout = TimeSpan.FromSeconds(10);
    private const string RuntimeUrl = "https://go.microsoft.com/fwlink/p/?LinkId=2124703";
    private const string OpenPrefix = "shell:open:";
    private const string RevealPrefix = "shell:reveal:";
    private const int ErrorNoAssociation = 1155;

    private readonly AppPaths paths;
    private readonly WindowSettings settings;
    private readonly ServerProcess server;
    private readonly NotifyIcon tray;
    private readonly Label status;
    private readonly EventWaitHandle showEvent;
    private readonly RegisteredWaitHandle showWait;
    private WebView2? web;
    private string? url;
    private bool exiting;
    private bool browserMode;
    private bool background;
    private bool serverStarted;
    private bool creatingView;
    private string? failedUpdate;

    /// <param name="failedUpdate">A version whose update was rolled back, to report.</param>
    public MainForm(AppPaths paths, bool background, string? failedUpdate)
    {
        this.paths = paths;
        this.background = background;
        this.failedUpdate = failedUpdate;
        settings = WindowSettings.Load(paths.WindowSettings);

        var icon = new Icon(typeof(MainForm).Assembly.GetManifestResourceStream("app.ico")!);
        Icon = icon;
        Text = Program.AppName;
        MinimumSize = new Size(480, 360);
        PlaceWindow();

        status = new Label
        {
            Dock = DockStyle.Fill,
            TextAlign = ContentAlignment.MiddleCenter,
            Font = SystemFonts.MessageBoxFont,
            Text = "啟動中…",
            BackColor = Color.White,
        };
        Controls.Add(status);

        var menu = new ContextMenuStrip();
        menu.Items.Add("開啟", null, (_, _) => ShowWindow());
        menu.Items.Add("結束", null, (_, _) => Quit());
        tray = new NotifyIcon
        {
            Icon = new Icon(icon, SystemInformation.SmallIconSize),
            Text = Program.AppName,
            ContextMenuStrip = menu,
            Visible = true,
        };
        tray.MouseClick += (_, e) =>
        {
            if (e.Button == MouseButtons.Left) ShowWindow();
        };

        showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, Program.ShowEventName);
        showWait = ThreadPool.RegisterWaitForSingleObject(
            showEvent, (_, _) => OnUiThread(ShowWindow), null, Timeout.Infinite, false);

        server = new ServerProcess(paths);
        server.Ready += address => OnUiThread(() => OnReady(address));
        server.Exited += code => OnUiThread(() => OnServerExited(code));
        server.UpdateReady += folder => OnUiThread(() => InstallUpdate(folder));
    }

    /// <summary>
    /// Started at login, the form gets a handle but stays hidden; the server
    /// starts all the same, and the window appears from the tray.
    /// </summary>
    protected override void SetVisibleCore(bool value)
    {
        if (background && !IsHandleCreated)
        {
            CreateHandle();
            value = false;
            BeginInvoke(new Action(StartServer));
        }
        base.SetVisibleCore(value);
    }

    protected override void OnShown(EventArgs e)
    {
        base.OnShown(e);
        StartServer();
        if (failedUpdate != null)
        {
            var version = failedUpdate;
            failedUpdate = null;
            // The database backup taken before the update is restored, so
            // whatever the new version changed in its short run is gone.
            BeginInvoke(new Action(() => MessageBox.Show(this,
                $"更新到 v{version} 沒有成功，已還原為 v{paths.Version}。\n\n" +
                "書庫的檔案都還在。追蹤、設定和下載佇列回到更新前的狀態，新版執行那段時間（最多約 2 分鐘）的變更不會保留。\n\n" +
                $"詳細記錄：{paths.UpdateLog}\n上一次執行（新版）的伺服器記錄：{server.PreviousLogFile}",
                Program.AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning)));
        }
    }

    private void StartServer()
    {
        if (serverStarted) return;
        serverStarted = true;
        try
        {
            server.Start();
        }
        catch (Win32Exception ex)
        {
            Fail($"無法啟動伺服器（{paths.Server}）：{ex.Message}\n\n防毒軟體可能擋下了它，請把這個資料夾加入例外後再試一次。");
        }
    }

    protected override void OnFormClosing(FormClosingEventArgs e)
    {
        if (!exiting && e.CloseReason == CloseReason.UserClosing && !settings.CloseExits)
        {
            e.Cancel = true;
            HideToTray();
            return;
        }
        exiting = true;
        RememberBounds();
        settings.Save(paths.WindowSettings);
        tray.Visible = false;
        Hide();
        var quick = e.CloseReason is CloseReason.WindowsShutDown or CloseReason.TaskManagerClosing;
        server.Stop(quick ? TimeSpan.FromSeconds(3) : StopTimeout);
        base.OnFormClosing(e);
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing)
        {
            showWait.Unregister(null);
            showEvent.Dispose();
            tray.Dispose();
            server.Dispose();
            web?.Dispose();
        }
        base.Dispose(disposing);
    }

    private void OnReady(string address)
    {
        url = address;
        SignalUpdated();
        // A login start builds the page when the window is first shown.
        if (Visible) CreateView();
    }

    private async void CreateView()
    {
        if (creatingView || web != null || browserMode || url == null) return;
        creatingView = true;
        var address = url;
        try
        {
            CoreWebView2Environment.SetLoaderDllFolderPath(paths.Bin);
            CoreWebView2Environment.GetAvailableBrowserVersionString();
        }
        catch (WebView2RuntimeNotFoundException)
        {
            UseBrowserInstead();
            return;
        }
        try
        {
            var environment = await CoreWebView2Environment.CreateAsync(null, paths.WebViewData);
            web = new WebView2 { Dock = DockStyle.Fill, DefaultBackgroundColor = Color.White };
            Controls.Add(web);
            await web.EnsureCoreWebView2Async(environment);
        }
        catch (Exception ex) when (ex is WebView2RuntimeNotFoundException or InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            Fail($"無法建立視窗內容：{ex.Message}");
            return;
        }
        var core = web.CoreWebView2;
        core.Settings.AreDevToolsEnabled = false;
        core.Settings.IsStatusBarEnabled = false;
        core.NavigationStarting += (_, e) =>
        {
            if (IsExternal(e.Uri))
            {
                e.Cancel = true;
                OpenInBrowser(e.Uri);
            }
        };
        // Links with target=_blank: external sites in the browser, never a
        // second app window.
        core.NewWindowRequested += (_, e) =>
        {
            e.Handled = true;
            OpenInBrowser(e.Uri);
        };
        core.WebMessageReceived += OnWebMessage;
        core.Navigate(address);
        status.Visible = false;
        web.BringToFront();
    }

    /// <summary>
    /// The page talks to the window in plain strings: <c>shell:get</c>,
    /// <c>shell:closeExits:0|1</c>, <c>shell:open:&lt;path&gt;</c>,
    /// <c>shell:reveal:&lt;path&gt;</c> and <c>shell:pickFolder</c>. The window
    /// answers with JSON under <c>shell</c>: <c>closeExits</c>,
    /// <c>pickedFolder</c> (null when cancelled) or <c>error</c>.
    /// </summary>
    private void OnWebMessage(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        if (url == null || !e.Source.StartsWith(url, StringComparison.OrdinalIgnoreCase)) return;
        string message;
        try
        {
            message = e.TryGetWebMessageAsString();
        }
        catch (ArgumentException)
        {
            return;
        }
        if (message.StartsWith(OpenPrefix, StringComparison.Ordinal))
        {
            OpenFile(message.Substring(OpenPrefix.Length));
        }
        else if (message.StartsWith(RevealPrefix, StringComparison.Ordinal))
        {
            Reveal(message.Substring(RevealPrefix.Length));
        }
        else if (message == "shell:pickFolder")
        {
            // A modal dialog inside a WebView2 event handler re-enters it;
            // show it once the handler has returned.
            BeginInvoke(new Action(PickFolder));
        }
        else if (message.StartsWith("shell:closeExits:", StringComparison.Ordinal))
        {
            settings.CloseExits = message.EndsWith("1", StringComparison.Ordinal);
            settings.Save(paths.WindowSettings);
            ReplyWindowSettings();
        }
        else if (message.StartsWith("shell:startAtLogin:", StringComparison.Ordinal))
        {
            try
            {
                StartAtLogin.Set(message.EndsWith("1", StringComparison.Ordinal));
            }
            catch (Exception ex) when (ex is UnauthorizedAccessException or System.Security.SecurityException or IOException)
            {
                ReplyError($"無法變更開機自動啟動：{ex.Message}");
            }
            ReplyWindowSettings();
        }
        else if (message == "shell:get")
        {
            ReplyWindowSettings();
        }
    }

    private void ReplyWindowSettings() =>
        Reply($"{{\"closeExits\":{Json(settings.CloseExits)},\"startAtLogin\":{Json(StartAtLogin.IsEnabled())}}}");

    private static string Json(bool value) => value ? "true" : "false";

    private void Reply(string shellJson) =>
        web?.CoreWebView2.PostWebMessageAsJson($"{{\"shell\":{shellJson}}}");

    private void ReplyError(string text) => Reply($"{{\"error\":{JsonString(text)}}}");

    /// <summary>
    /// Opens a library file in the user's reader. EPUB only, so the page can
    /// never have the window start a program.
    /// </summary>
    private void OpenFile(string path)
    {
        if (!IsExistingFile(path) || !path.EndsWith(".epub", StringComparison.OrdinalIgnoreCase))
        {
            ReplyError("找不到這個檔案，可能已被移動或刪除");
            return;
        }
        try
        {
            Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })?.Dispose();
        }
        catch (Win32Exception ex) when (ex.NativeErrorCode == ErrorNoAssociation)
        {
            // No reader is set for EPUB yet (Windows has none built in): let
            // Windows ask which app to use. It takes the path unquoted.
            Start("rundll32.exe", "shell32.dll,OpenAs_RunDLL " + path);
        }
        catch (Win32Exception ex)
        {
            ReplyError($"無法開啟檔案：{ex.Message}");
        }
    }

    /// <summary>Shows a file selected in Explorer, or opens a folder.</summary>
    private void Reveal(string path)
    {
        if (IsExistingFile(path))
        {
            Start("explorer.exe", $"/select,\"{path}\"");
        }
        else if (Directory.Exists(path))
        {
            Start("explorer.exe", $"\"{path}\"");
        }
        else
        {
            ReplyError("找不到這個檔案，可能已被移動或刪除");
        }
    }

    private void PickFolder()
    {
        string? folder;
        try
        {
            folder = FolderPicker.Pick(Handle, "選擇書庫位置");
        }
        catch (COMException ex)
        {
            ReplyError($"無法開啟選擇資料夾的視窗：{ex.Message}");
            return;
        }
        Reply($"{{\"pickedFolder\":{(folder == null ? "null" : JsonString(folder))}}}");
    }

    private void Start(string program, string arguments)
    {
        try
        {
            Process.Start(new ProcessStartInfo(program, arguments) { UseShellExecute = true })?.Dispose();
        }
        catch (Win32Exception ex)
        {
            ReplyError($"無法開啟：{ex.Message}");
        }
    }

    private static bool IsExistingFile(string path)
    {
        try
        {
            return Path.IsPathRooted(path) && File.Exists(path);
        }
        catch (ArgumentException)
        {
            return false;
        }
    }

    private static string JsonString(string text)
    {
        var json = new StringBuilder("\"", text.Length + 2);
        foreach (var c in text)
        {
            switch (c)
            {
                case '"':
                    json.Append("\\\"");
                    break;
                case '\\':
                    json.Append("\\\\");
                    break;
                default:
                    if (c < ' ') json.Append("\\u").Append(((int)c).ToString("x4", CultureInfo.InvariantCulture));
                    else json.Append(c);
                    break;
            }
        }
        return json.Append('"').ToString();
    }

    /// <summary>Tells a waiting updater that this version started (see <see cref="Updater"/>).</summary>
    private static void SignalUpdated()
    {
        try
        {
            using var updated = EventWaitHandle.OpenExisting(Updater.UpdatedEventName);
            updated.Set();
        }
        catch (WaitHandleCannotBeOpenedException)
        {
            // Not started by an update.
        }
    }

    /// <summary>
    /// Hands the staged release to a copy of this program and quits; the
    /// server has already paused the downloads and backed up the database.
    /// </summary>
    private void InstallUpdate(string folder)
    {
        if (exiting) return;
        // The server now waits with its downloads paused and only a restart
        // resumes them, so every failure here quits with a message.
        const string retry = "\n\n請重新開啟程式，下載會自動繼續；也可以從下載頁手動更新。";
        string full;
        string staged;
        try
        {
            full = Path.GetFullPath(folder).TrimEnd(Path.DirectorySeparatorChar);
            staged = Path.GetFullPath(Path.Combine(paths.UpdateDir, "staged")).TrimEnd(Path.DirectorySeparatorChar) + Path.DirectorySeparatorChar;
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException)
        {
            Fail($"無法開始更新：新版的位置無效（{folder}）。{retry}");
            return;
        }
        // Only the server's own staging folder, holding a whole release.
        if (!full.StartsWith(staged, StringComparison.OrdinalIgnoreCase))
        {
            Fail($"無法開始更新：新版不在預期的資料夾（{full}，應在 {staged} 裡）。{retry}");
            return;
        }
        if (!File.Exists(Path.Combine(full, Updater.ExeName)))
        {
            Fail($"無法開始更新：新版缺少 {Updater.ExeName}。{retry}");
            return;
        }
        try
        {
            var updater = Updater.Prepare(paths);
            var arguments = Updater.Arguments(paths, full, paths.Version, AppPaths.ReadVersion(full));
            Process.Start(new ProcessStartInfo(updater, arguments) { UseShellExecute = false, CreateNoWindow = true, WorkingDirectory = paths.UpdateDir })?.Dispose();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or Win32Exception)
        {
            Fail($"無法開始更新：{ex.Message}{retry}");
            return;
        }
        Quit();
    }

    private void OnServerExited(int code)
    {
        if (exiting) return;
        Fail($"伺服器停止了（結束代碼 {code}）。\n\n{server.Tail}\n\n完整紀錄：{server.LogFile}");
    }

    /// <summary>Without the WebView2 runtime the UI opens in the browser and the tray stays.</summary>
    private void UseBrowserInstead()
    {
        Hide();
        MessageBox.Show(
            $"這台電腦缺少 Microsoft Edge WebView2 執行階段，介面改在瀏覽器開啟。\n\n安裝後重新啟動即可使用應用程式視窗：\n{RuntimeUrl}",
            Program.AppName, MessageBoxButtons.OK, MessageBoxIcon.Information);
        browserMode = true;
        OpenInBrowser(url!);
    }

    private void ShowWindow()
    {
        if (exiting) return;
        if (browserMode)
        {
            OpenInBrowser(url!);
            return;
        }
        background = false;
        Show();
        if (WindowState == FormWindowState.Minimized) WindowState = settings.Maximized ? FormWindowState.Maximized : FormWindowState.Normal;
        Activate();
        CreateView();
    }

    private void HideToTray()
    {
        RememberBounds();
        Hide();
        if (settings.TrayHintShown) return;
        settings.TrayHintShown = true;
        settings.Save(paths.WindowSettings);
        tray.ShowBalloonTip(
            8000, Program.AppName,
            "程式仍在背景執行，下載會繼續。按通知區域的圖示可以開啟或結束；也可以在設定裡改成關閉視窗時結束程式。",
            ToolTipIcon.Info);
    }

    private void Quit()
    {
        exiting = true;
        Close();
    }

    private void Fail(string message)
    {
        if (exiting) return;
        exiting = true;
        MessageBox.Show(this, message, Program.AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
        Close();
    }

    private void PlaceWindow()
    {
        var saved = new Rectangle(settings.Left, settings.Top, settings.Width, settings.Height);
        var visible = settings.Width > 0 && Array.Exists(Screen.AllScreens, s => s.WorkingArea.IntersectsWith(saved));
        if (visible)
        {
            StartPosition = FormStartPosition.Manual;
            Bounds = saved;
            if (settings.Maximized) WindowState = FormWindowState.Maximized;
            return;
        }
        var area = Screen.PrimaryScreen!.WorkingArea;
        StartPosition = FormStartPosition.CenterScreen;
        Size = new Size(area.Width * 4 / 5, area.Height * 7 / 8);
    }

    private void RememberBounds()
    {
        if (!Visible) return;
        var bounds = WindowState == FormWindowState.Normal ? Bounds : RestoreBounds;
        settings.Left = bounds.Left;
        settings.Top = bounds.Top;
        settings.Width = bounds.Width;
        settings.Height = bounds.Height;
        settings.Maximized = WindowState == FormWindowState.Maximized;
    }

    private bool IsExternal(string uri) =>
        url != null &&
        (uri.StartsWith("http:", StringComparison.OrdinalIgnoreCase) || uri.StartsWith("https:", StringComparison.OrdinalIgnoreCase)) &&
        !uri.StartsWith(url, StringComparison.OrdinalIgnoreCase);

    private static void OpenInBrowser(string uri)
    {
        if (!uri.StartsWith("http:", StringComparison.OrdinalIgnoreCase) && !uri.StartsWith("https:", StringComparison.OrdinalIgnoreCase)) return;
        try
        {
            Process.Start(new ProcessStartInfo(uri) { UseShellExecute = true })?.Dispose();
        }
        catch (Win32Exception)
        {
            // No default browser registered; nothing sensible to fall back to.
        }
    }

    private void OnUiThread(Action action)
    {
        if (IsDisposed || !IsHandleCreated) return;
        try
        {
            BeginInvoke(action);
        }
        catch (InvalidOperationException)
        {
            // Closed meanwhile.
        }
    }
}
