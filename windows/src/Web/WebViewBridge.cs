using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.Web.WebView2.Core;
using DieCloud.Models;
using DieCloud.Services;

namespace DieCloud.Web;

public sealed class WebViewBridge : IDisposable
{
    private CoreWebView2? _coreWebView2;
    private CoreWebView2Environment? _browserEnvironment;
    private readonly WebViewRecovery _recovery = new();
    private readonly SettingsState _settings;
    private ulong _latestNavigationId;
    internal bool UsesNativeMediaControls { get; private set; }
    internal bool HasBoundCore => _coreWebView2 != null;
    internal WebViewRecoveryAction RecoveryAction => _recovery.Action;
    internal Task<bool> WaitForBrowserExitAsync(TimeSpan timeout, CancellationToken lifetime) =>
        _recovery.WaitForBrowserExitAsync(timeout, lifetime);
    internal bool CanContinueBrowserRetry(bool isClosing, CancellationToken lifetime, bool isCurrentBridge) =>
        _recovery.CanContinueBrowserRetry(isClosing, lifetime, isCurrentBridge);
    internal bool HasTrustedPlayerDocument
    {
        get
        {
            try { return RecoveryAction == WebViewRecoveryAction.None && PlayerMessage.IsPlayer(_coreWebView2?.Source); }
            catch (Exception ex) when (ex is InvalidOperationException or COMException) { return false; }
        }
    }

    public event Action<string, string, string, string>? OnMetaReceived;
    public event Action<bool, double, double>? OnPlaybackStateReceived;
    public event Action<double, bool>? OnVolumeReceived;
    public event Action? OnEscapeReceived;
    public event Action? OnPlayerMissing;
    public event Action? OnPlayerFound;
    public event Action<bool, bool>? OnHistoryChanged;
    internal event Action<WebViewBridge>? OnProcessRecoveryNeeded;
    public event Action? OnNavigationStarting;
    // Null means success; cancellation is not a connection error.
    public event Action<CoreWebView2WebErrorStatus?>? OnNavigationCompleted;

    public WebViewBridge(SettingsState settings)
    {
        _settings = settings;
    }

    public async Task InitializeAsync(Microsoft.Web.WebView2.Wpf.WebView2 webViewControl, bool useProxy,
        CancellationToken cancellationToken, bool nativeMediaControlsReady = false)
    {
        var userDataFolder = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "DieCloud", "WebView2Data");
        Directory.CreateDirectory(userDataFolder);

        if (webViewControl.CoreWebView2 == null)
        {
            bool nativeOwner = WindowsMediaCommands.ShouldConfigureNativeOwner(nativeMediaControlsReady,
                browserAlreadyInitialized: webViewControl.CoreWebView2 != null);

            async Task InitializeWithOwnerAsync(bool requestNativeOwner)
            {
                var options = new CoreWebView2EnvironmentOptions();
                // Native SMTC owns the system session only in a WebView built with matching options.
                var extraArgs = "--disable-features=" + WindowsMediaCommands.DisabledBrowserFeatures(requestNativeOwner);
                if (useProxy)
                    extraArgs += $" --proxy-server=http://127.0.0.1:{XrayService.LocalHttpPort}";
                options.AdditionalBrowserArguments = extraArgs;
                var env = await CoreWebView2Environment.CreateAsync(null, userDataFolder, options);
                cancellationToken.ThrowIfCancellationRequested();
                await webViewControl.EnsureCoreWebView2Async(env);
                UsesNativeMediaControls = requestNativeOwner;
            }

            try { await InitializeWithOwnerAsync(nativeOwner); }
            catch (COMException ex) when (nativeOwner && webViewControl.CoreWebView2 == null &&
                                         ex.HResult == unchecked((int)0x8007139F))
            {
                // A live browser may have started with the old options. Keep browser media controls
                // available rather than failing playback over conflicting optional media ownership.
                cancellationToken.ThrowIfCancellationRequested();
                await InitializeWithOwnerAsync(false);
            }
        }

        cancellationToken.ThrowIfCancellationRequested();
        _coreWebView2 = webViewControl.CoreWebView2
            ?? throw new InvalidOperationException("Не удалось запустить WebView2.");

        var view = _coreWebView2;
        _recovery.ObserveBrowser(view.BrowserProcessId);
        _browserEnvironment = view.Environment;
        _browserEnvironment.BrowserProcessExited += Environment_BrowserProcessExited;
        view.ProcessFailed += View_ProcessFailed;

        // Configure settings and inject the versioned theme on each document creation.
        view.Settings.IsStatusBarEnabled = false;
        view.Settings.AreDevToolsEnabled = false;
        view.Settings.AreHostObjectsAllowed = false;
        view.Settings.IsBuiltInErrorPageEnabled = false;
        view.Settings.IsSwipeNavigationEnabled = true;
        var script = LoadThemeEngineScript().Replace("__SETTINGS__", _settings.ToBridgeJson());
        await view.AddScriptToExecuteOnDocumentCreatedAsync(script);
        cancellationToken.ThrowIfCancellationRequested();

        view.HistoryChanged += View_HistoryChanged;
        view.NewWindowRequested += View_NewWindowRequested;
        view.NavigationStarting += View_NavigationStarting;
        view.NavigationCompleted += View_NavigationCompleted;
        SetupAdBlock(view);
        view.WebMessageReceived += CoreWebView2_WebMessageReceived;
    }

    private void View_HistoryChanged(object? sender, object e)
    {
        if (sender is CoreWebView2 core && ReferenceEquals(core, _coreWebView2) && RecoveryAction == WebViewRecoveryAction.None)
            OnHistoryChanged?.Invoke(core.CanGoBack, core.CanGoForward);
    }

    private void View_NewWindowRequested(object? sender, CoreWebView2NewWindowRequestedEventArgs e)
    {
        e.Handled = true;
        if (sender is CoreWebView2 core && ReferenceEquals(core, _coreWebView2) && RecoveryAction == WebViewRecoveryAction.None
            && PlayerMessage.AllowNavigation(e.Uri)) core.Navigate(e.Uri);
    }

    private void View_NavigationStarting(object? sender, CoreWebView2NavigationStartingEventArgs e)
    {
        if (!ReferenceEquals(sender, _coreWebView2) || RecoveryAction != WebViewRecoveryAction.None) return;
        if (!PlayerMessage.AllowNavigation(e.Uri)) { e.Cancel = true; return; }
        _latestNavigationId = e.NavigationId;
        OnNavigationStarting?.Invoke();
    }

    private async void View_NavigationCompleted(object? sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        if (!ReferenceEquals(sender, _coreWebView2) || e.NavigationId != _latestNavigationId ||
            RecoveryAction != WebViewRecoveryAction.None) return;
        OnNavigationCompleted?.Invoke(e.IsSuccess ? null : e.WebErrorStatus);
        if (e.IsSuccess) await PushAllSettingsAsync();
    }

    private void View_ProcessFailed(object? sender, CoreWebView2ProcessFailedEventArgs e)
    {
        if (!ReferenceEquals(sender, _coreWebView2)) return;
        var changed = e.ProcessFailedKind switch
        {
            CoreWebView2ProcessFailedKind.BrowserProcessExited => _recovery.ReportBrowserFailure(),
            CoreWebView2ProcessFailedKind.RenderProcessExited => _recovery.ReportRendererFailure(),
            _ => false
        };
        if (changed) OnProcessRecoveryNeeded?.Invoke(this);
    }

    private void Environment_BrowserProcessExited(object? sender, CoreWebView2BrowserProcessExitedEventArgs e)
    {
        if (!ReferenceEquals(sender, _browserEnvironment) || !_recovery.ConfirmBrowserExit(e.BrowserProcessId))
            return;
        if (e.BrowserProcessExitKind == CoreWebView2BrowserProcessExitKind.Failed && _recovery.ReportBrowserFailure())
            OnProcessRecoveryNeeded?.Invoke(this);
    }

    public void NavigateHome()
    {
        if (_coreWebView2 is not { } view || !_recovery.TryBeginNavigation())
            throw new InvalidOperationException("Не удалось восстановить WebView2.");
        // Never replay the failed address, which could be an OAuth redirect.
        view.Navigate("https://soundcloud.com/");
    }

    public void Dispose()
    {
        // Clear first so any pending callback from the previous control cannot update the app.
        var view = _coreWebView2;
        var environment = _browserEnvironment;
        _coreWebView2 = null;
        _browserEnvironment = null;
        if (environment != null) Unsubscribe(() => environment.BrowserProcessExited -= Environment_BrowserProcessExited);
        if (view == null) return;
        Unsubscribe(() => view.HistoryChanged -= View_HistoryChanged);
        Unsubscribe(() => view.NewWindowRequested -= View_NewWindowRequested);
        Unsubscribe(() => view.ProcessFailed -= View_ProcessFailed);
        Unsubscribe(() => view.NavigationStarting -= View_NavigationStarting);
        Unsubscribe(() => view.NavigationCompleted -= View_NavigationCompleted);
        Unsubscribe(() => view.WebResourceRequested -= View_WebResourceRequested);
        Unsubscribe(() => view.WebMessageReceived -= CoreWebView2_WebMessageReceived);
    }

    private static void Unsubscribe(Action action)
    {
        try { action(); }
        catch (Exception ex) when (ex is InvalidOperationException or COMException)
        {
            System.Diagnostics.Debug.WriteLine($"WebView2 handler already unavailable ({ex.GetType().Name}).");
        }
    }

    private static string LoadThemeEngineScript()
    {
        // Use the versioned package resource, never a stale loose copy left by an upgrade.
        const string resourceName = "DieCloud.resources.theme-engine.js";
        using var stream = typeof(WebViewBridge).Assembly.GetManifestResourceStream(resourceName)
            ?? throw new InvalidOperationException("В сборке DieCloud отсутствует общий ресурс плеера.");
        using var reader = new StreamReader(stream);
        return reader.ReadToEnd();
    }

    private void SetupAdBlock(CoreWebView2 view)
    {
        foreach (var pattern in RequestFilter.Shared.Patterns)
            view.AddWebResourceRequestedFilter(pattern, CoreWebView2WebResourceContext.All,
                CoreWebView2WebResourceRequestSourceKinds.All);
        view.WebResourceRequested += View_WebResourceRequested;
    }

    private void View_WebResourceRequested(object? sender, CoreWebView2WebResourceRequestedEventArgs args)
    {
        if (sender is not CoreWebView2 view || !ReferenceEquals(view, _coreWebView2) ||
            RecoveryAction != WebViewRecoveryAction.None || !_settings.AdBlock
            || !RequestFilter.Shared.Blocks(args.Request.Uri, args.ResourceContext is CoreWebView2WebResourceContext.Image
                or CoreWebView2WebResourceContext.Script or CoreWebView2WebResourceContext.Media
                or CoreWebView2WebResourceContext.Fetch or CoreWebView2WebResourceContext.XmlHttpRequest))
            return;
        args.Response = view.Environment.CreateWebResourceResponse(
            Stream.Null, 204, "No Content", "Content-Type: text/plain");
    }

    private void CoreWebView2_WebMessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        if (!ReferenceEquals(sender, _coreWebView2) || !HasTrustedPlayerDocument || !PlayerMessage.IsPlayer(e.Source)
            || PlayerMessage.Parse(e.WebMessageAsJson) is not { } message) return;
        switch (message.Type)
        {
            case "meta": OnMetaReceived?.Invoke(message.Title, message.Artist, message.Artwork, message.Track); break;
            case "state": OnPlaybackStateReceived?.Invoke(message.Flag, message.Value, message.Duration); break;
            case "volume": OnVolumeReceived?.Invoke(message.Value, message.Flag); break;
            case "escape": OnEscapeReceived?.Invoke(); break;
            case "playerMissing": OnPlayerMissing?.Invoke(); break;
            case "playerFound": OnPlayerFound?.Invoke(); break;
        }
    }

    public async Task PushAllSettingsAsync()
    {
        var json = _settings.ToBridgeJson();
        await ExecuteScriptAsync($"window.__diecloude?.setAll?.({json});");
    }

    public async Task<bool> SetPlayerCommandsOpenAsync(bool open)
    {
        var view = _coreWebView2;
        if (view == null || !HasTrustedPlayerDocument) return false;
        try
        {
            var script = open ? "window.__diecloude?.openCommands?.() === true"
                : "window.__diecloude?.closeCommands?.() === true";
            return (await view.ExecuteScriptAsync(script)) == "true" && ReferenceEquals(view, _coreWebView2);
        }
        catch (Exception ex) when (ex is InvalidOperationException or System.Runtime.InteropServices.COMException)
        {
            return false;
        }
    }

    public async Task ExecuteScriptAsync(string script)
    {
        var view = _coreWebView2;
        if (view == null || !HasTrustedPlayerDocument) return;
        try { await view.ExecuteScriptAsync(script); }
        catch (Exception ex) when (ex is InvalidOperationException or COMException)
        {
            System.Diagnostics.Debug.WriteLine($"WebView2 script not available ({ex.GetType().Name}).");
        }
    }
}
