using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using DieCloud.Models;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace DieCloud.Web;

/// <summary>Local presentation surface. It has no player cookies, host objects or remote content.</summary>
internal sealed class ShellDocument : IDisposable
{
    private static readonly Lazy<string> Html = new(() =>
    {
        using var stream = typeof(ShellDocument).Assembly.GetManifestResourceStream("DieCloud.resources.shell.html")
            ?? throw new InvalidDataException("Ресурс интерфейса DieCloud отсутствует.");
        using var reader = new StreamReader(stream, Encoding.UTF8);
        return reader.ReadToEnd();
    });
    private readonly bool _toolbar;
    private readonly TaskCompletionSource _ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private CoreWebView2? _core;
    private bool _initialNavigation = true;
    private bool _visible = true;
    private bool _disposed;
    private string? _lastRender;
    internal WebView2 Control { get; } = new() { AllowExternalDrop = false };
    internal event Action<ShellCommand>? Command;
    internal event Action? Failed;

    internal ShellDocument(bool toolbar) => _toolbar = toolbar;

    internal static Task<CoreWebView2Environment> CreateEnvironmentAsync()
    {
        var path = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "DieCloud", "Shell");
        return CoreWebView2Environment.CreateAsync(null, path);
    }

    internal async Task StartAsync(CoreWebView2Environment environment, CancellationToken token)
    {
        // Keep both documents in the same isolated browser process, off the user's SoundCloud profile.
        var options = environment.CreateCoreWebView2ControllerOptions();
        options.IsInPrivateModeEnabled = true;
        await Control.EnsureCoreWebView2Async(environment, options);
        token.ThrowIfCancellationRequested();
        ObjectDisposedException.ThrowIf(_disposed, this);
        var core = _core = Control.CoreWebView2;
        core.Settings.AreDevToolsEnabled = false;
        core.Settings.AreBrowserAcceleratorKeysEnabled = false;
        core.Settings.AreDefaultContextMenusEnabled = false;
        core.Settings.AreDefaultScriptDialogsEnabled = false;
        core.Settings.AreHostObjectsAllowed = false;
        core.Settings.IsGeneralAutofillEnabled = false;
        core.Settings.IsPasswordAutosaveEnabled = false;
        core.Settings.IsPinchZoomEnabled = false;
        core.Settings.IsZoomControlEnabled = false;
        core.Settings.IsSwipeNavigationEnabled = false;
        core.Settings.IsStatusBarEnabled = false;
        core.Settings.IsBuiltInErrorPageEnabled = false;
        core.NavigationStarting += NavigationStarting;
        core.NavigationCompleted += NavigationCompleted;
        core.FrameNavigationStarting += (_, e) => e.Cancel = true;
        core.NewWindowRequested += (_, e) => e.Handled = true;
        core.DownloadStarting += (_, e) => e.Cancel = true;
        core.PermissionRequested += (_, e) => e.State = CoreWebView2PermissionState.Deny;
        core.AddWebResourceRequestedFilter("*", CoreWebView2WebResourceContext.All,
            CoreWebView2WebResourceRequestSourceKinds.All);
        core.WebResourceRequested += (_, e) =>
        {
            // Inline assets only. NavigateToString uses an opaque about:blank document.
            // A first-run film creates a renderer-local blob from the embedded resource.
            // This exception is media-only, never usable for fetch, navigation or network.
            bool localFilm = !_toolbar && e.ResourceContext == CoreWebView2WebResourceContext.Media
                && e.Request.Uri.StartsWith("blob:null/", StringComparison.OrdinalIgnoreCase);
            if (!localFilm && !e.Request.Uri.StartsWith("data:", StringComparison.OrdinalIgnoreCase)
                && e.Request.Uri != "about:blank")
                e.Response = environment.CreateWebResourceResponse(Stream.Null, 403, "Forbidden", "");
        };
        core.WebMessageReceived += MessageReceived;
        core.ProcessFailed += ProcessFailed;
        core.NavigateToString(Html.Value);
        await _ready.Task.WaitAsync(TimeSpan.FromSeconds(15), token);
    }

    private void NavigationStarting(object? sender, CoreWebView2NavigationStartingEventArgs e)
    {
        e.Cancel = !_initialNavigation || e.Uri != "about:blank";
        _initialNavigation = false;
    }

    private void NavigationCompleted(object? sender, CoreWebView2NavigationCompletedEventArgs e)
    {
        if (!e.IsSuccess && !_ready.Task.IsCompleted)
            _ready.TrySetException(new InvalidDataException("Не удалось открыть интерфейс DieCloud."));
    }

    private void ProcessFailed(object? sender, CoreWebView2ProcessFailedEventArgs e)
    {
        if (e.ProcessFailedKind is CoreWebView2ProcessFailedKind.BrowserProcessExited
            or CoreWebView2ProcessFailedKind.RenderProcessExited)
            ReportFailure();
    }

    private void ReportFailure()
    {
        if (_disposed) return;
        if (_ready.TrySetException(new InvalidOperationException("Интерфейс DieCloud недоступен."))) return;
        _ = Control.Dispatcher.InvokeAsync(() => { if (!_disposed) Failed?.Invoke(); });
    }

    private void MessageReceived(object? sender, CoreWebView2WebMessageReceivedEventArgs e)
    {
        if (_disposed || sender != _core || e.Source != "about:blank" || _core?.Source != e.Source) return;
        if (ShellCommand.Parse(e.WebMessageAsJson, _toolbar) is not { } command) return;
        if (command.Action == "ready") { _ready.TrySetResult(); return; }
        if (!_ready.Task.IsCompletedSuccessfully || !_visible) return;
        // Never start modal native work inside a WebView2 callback.
        _ = Control.Dispatcher.InvokeAsync(() => { if (!_disposed && _visible) Command?.Invoke(command); });
    }

    internal bool IsReady => !_disposed && _ready.Task.IsCompletedSuccessfully;

    internal void Render(object state, bool focus = false, bool openVpn = false, bool openServices = false)
    {
        if (_disposed || !_visible || !_ready.Task.IsCompletedSuccessfully) return;
        var json = JsonSerializer.Serialize(state);
        if (json == _lastRender && !focus && !openVpn && !openServices) return;
        _lastRender = json;
        if (focus) Control.Focus();
        _ = SendAsync("window.DieCloud.render(" + json + ");" +
            (openVpn ? "window.DieCloud.open('vpn');" : openServices ? "window.DieCloud.open('services');" : "") + (focus ? "window.DieCloud.focus();" : ""));
    }

    internal void Notify(string message, bool error) =>
        _ = SendAsync("window.DieCloud.notify(" + JsonSerializer.Serialize(message) + (error ? ",'error'" : "") + ");");

    internal async Task<bool> PlayCinematicAsync()
    {
        const int cap = 12 * 1024 * 1024;
        if (_toolbar || _disposed || !_visible || !_ready.Task.IsCompletedSuccessfully ||
            _core == null || _core.Source != "about:blank") return false;
        try
        {
            // NavigateToString intentionally remains tiny. This fixed, local
            // resource is transferred only once by the native first-run gate.
            using var stream = typeof(ShellDocument).Assembly.GetManifestResourceStream("DieCloud.resources.first-launch.mp4");
            if (stream == null || stream.Length is <= 0 or > cap) return false;
            var bytes = new byte[(int)stream.Length];
            stream.ReadExactly(bytes);
            var payload = JsonSerializer.Serialize(Convert.ToBase64String(bytes));
            return await _core.ExecuteScriptAsync("window.DieCloud.playCinematic(" + payload + ");true;") == "true";
        }
        catch (Exception ex) when (ex is IOException or COMException or InvalidOperationException)
        {
            // A film-specific failure must not tear down the welcome or login.
            return false;
        }
    }

    private async Task SendAsync(string script)
    {
        if (!_ready.Task.IsCompletedSuccessfully || _disposed || !_visible || _core == null) return;
        try
        {
            if (_core.Source == "about:blank" && await _core.ExecuteScriptAsync(script + "true;") != "true")
                ReportFailure();
        }
        catch (Exception ex) when (ex is COMException or InvalidOperationException) { ReportFailure(); }
    }

    internal void SetVisible(bool visible)
    {
        if (_disposed || visible == _visible) return;
        _visible = visible;
        Control.Visibility = visible ? Visibility.Visible : Visibility.Collapsed;
        if (_core == null || !_ready.Task.IsCompletedSuccessfully) return;
        if (!visible) _lastRender = null;
        _ = SuspendIfHiddenAsync();
    }

    private async Task SuspendIfHiddenAsync()
    {
        var core = _core;
        if (core == null) return;
        try
        {
            if (!_visible) await core.TrySuspendAsync();
            if (_visible && !_disposed) core.Resume();
        }
        catch (Exception ex) when (ex is COMException or InvalidOperationException)
        {
            // Suspension is optional. A renderer exit is reported by ProcessFailed.
            System.Diagnostics.Debug.WriteLine($"Shell suspension unavailable ({ex.GetType().Name}).");
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        _ready.TrySetCanceled();
        _core = null;
        Command = null;
        Failed = null;
        try { Control.Dispose(); }
        catch (Exception ex) when (ex is COMException or InvalidOperationException)
        {
            System.Diagnostics.Debug.WriteLine($"Shell already closed ({ex.GetType().Name}).");
        }
    }
}
