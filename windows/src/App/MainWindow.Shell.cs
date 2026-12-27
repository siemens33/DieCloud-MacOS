using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using DieCloud.Models;
using DieCloud.Web;
using Microsoft.Web.WebView2.Core;

namespace DieCloud;

public partial class MainWindow
{
    private readonly ShellState _shell = new();
    private CoreWebView2Environment? _shellEnvironment;
    private ShellDocument? _toolbar, _body;
    private bool _shellFailed, _shellStarting, _loading = true, _engineError, _canBack, _canForward;
    private bool _saveWarningShown;
    private int _cinematicWatchdogGeneration = -1;

    private async Task StartShellAsync(CancellationToken lifetime)
    {
        if (_isClosing || _shellStarting) return;
        _shellStarting = true;
        _shellFailed = false;
        _shellFailedSignal = new(TaskCreationOptions.RunContinuationsAsynchronously);
        ShellFailure.Visibility = Visibility.Collapsed;
        try
        {
            _shellEnvironment = await ShellDocument.CreateEnvironmentAsync();
            lifetime.ThrowIfCancellationRequested();
            _toolbar = CreateDocument(true, ToolbarHost);
            await _toolbar.StartAsync(_shellEnvironment, lifetime);
            if (!_isClosing) RenderShell(focusBody: true);
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
        catch (Exception ex) { ShellFailed(ex, _toolbar == null ? "Оболочка/среда" : "Оболочка/панель"); }
        finally { _shellStarting = false; }
    }

    private ShellDocument CreateDocument(bool toolbar, Grid host)
    {
        var document = new ShellDocument(toolbar);
        document.Command += DispatchShellCommand;
        document.Failed += exception => { if (ReferenceEquals(document, _toolbar) || ReferenceEquals(document, _body)) ShellFailed(exception, toolbar ? "Оболочка/панель" : "Оболочка/содержимое"); };
        host.Children.Add(document.Control);
        return document;
    }

    private async Task CreateBodyAsync(CoreWebView2Environment environment)
    {
        var body = _body = CreateDocument(false, BodyHost);
        try
        {
            await body.StartAsync(environment, _windowLifetime.Token);
            if (ReferenceEquals(body, _body))
            {
                RenderShell(focusBody: true);
            }
        }
        catch (Exception ex)
        {
            if (ReferenceEquals(body, _body)) ShellFailed(ex, "Оболочка/содержимое");
        }
    }

    private void ShellFailed(Exception? exception, string stage)
    {
        if (_isClosing || _shellFailed) return;
        _shellFailed = true;
        _shellFailedSignal.TrySetResult(); // A failed welcome must not prevent a future hotfix.
        CompleteCinematic("unavailable"); // Retry the local shell without replaying a failed movie.
        DisposeShell();
        UpdateWebViewVisibility();
        var failure = WebViewStartup.Explain(exception, stage);
        ShellFailureText.Text = failure.Description;
        RuntimeDownloadButton.Visibility = failure.Issue == WebViewIssue.RuntimeAbsent
            ? Visibility.Visible : Visibility.Collapsed;
        ShellFailure.Visibility = Visibility.Visible;
        RetryShellButton.Focus();
        Debug.WriteLine($"Shell initialization failed ({exception?.GetType().Name ?? "renderer exit"}).");
    }

    private async void RetryShell_Click(object sender, RoutedEventArgs e)
    {
        if (_isClosing) return;
        var token = _windowLifetime.Token;
        await StartShellAsync(token);
        if (!token.IsCancellationRequested && !_shellFailed && _replacePartiallyInitializedWebView)
            await RetryAsync(bypass: false); // Preserve VPN and profile on recovery.
    }

    private async void RepairUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (_isClosing || !_shellFailed) return;
        await _updateManager.CheckForUpdatesAsync(this, silentWhenCurrent: false, cancellationToken: _windowLifetime.Token,
            waitToPresent: WaitForIntroAndWelcomeAsync);
    }

    private void RuntimeDownload_Click(object sender, RoutedEventArgs e)
    {
        if (_isClosing || RuntimeDownloadButton.Visibility != Visibility.Visible) return;
        try { Process.Start(new ProcessStartInfo(WebViewStartup.DownloadPage) { UseShellExecute = true }); }
        catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
        {
            ShellFailureText.Text = "Открой в браузере страницу Microsoft: " + WebViewStartup.DownloadPage
                + "\nПосле установки Evergreen нажми «Попробовать снова».";
        }
    }

    private void DisposeShell()
    {
        _shellEnvironment = null;
        ToolbarHost.Children.Clear();
        BodyHost.Children.Clear();
        _toolbar?.Dispose();
        _body?.Dispose();
        _toolbar = _body = null;
    }

    private void RefreshBrowserHistory(bool canBack, bool canForward)
    {
        _canBack = canBack;
        _canForward = canForward;
        RenderToolbar();
    }

    private void RenderToolbar(bool focus = false)
    {
        if (_isClosing || _shellFailed || _toolbar == null) return;
        var title = _engineError ? "" : _nowPlaying.Title;
        if (title.Length > 0 && _nowPlaying.Artist.Length > 0) title = $"{_nowPlaying.Artist} — {title}";
        _toolbar.Render(new
        {
            view = "toolbar", version = CurrentVersion, title,
            canBack = !_shell.HidePlayer && _canBack, canForward = !_shell.HidePlayer && _canForward,
            loading = _loading, engineError = _engineError, panelOpen = _shell.PanelOpen,
            settings = _settings.ShellSettings(),
            vpn = new { connected = _vpnConnected, busy = _vpnBusy }
        }, focus);
    }

    private void RenderShell(bool focusBody = false, bool openVpn = false, bool openServices = false)
    {
        if (_isClosing || _shellFailed) return;
        UpdateWebViewVisibility();
        RenderToolbar();
        if (_shell.Body is not string view)
        {
            _body?.SetVisible(false);
            BodyHost.Visibility = HeldMessage.Visibility = Visibility.Collapsed;
            return;
        }
        bool side = _shell.PanelOpen;
        Grid.SetColumn(BodyHost, side ? 1 : 0);
        Grid.SetColumnSpan(BodyHost, side ? 1 : 2);
        BodyHost.Width = side ? ShellState.PanelWidth(ShellContent.ActualWidth) : double.NaN;
        BodyHost.Visibility = Visibility.Visible;
        HeldMessage.Text = _shell.Error ?? "";
        HeldMessage.Visibility = side && _shell.Error != null ? Visibility.Visible : Visibility.Collapsed;
        if (_body == null)
        {
            if (_shellEnvironment != null && _toolbar is { IsReady: true }) _ = CreateBodyAsync(_shellEnvironment);
            return;
        }
        _body.SetVisible(true);
        if (_shell.Cinematic && _body.IsReady && _cinematicWatchdogGeneration != _shell.CinematicGeneration)
        {
            _cinematicWatchdogGeneration = _shell.CinematicGeneration;
            _ = CinematicTimeoutAsync(_cinematicWatchdogGeneration, _windowLifetime.Token);
        }
        _body.Render(new
        {
            view, version = CurrentVersion, settings = _settings.ShellSettings(), discordStatus = _discordRpc.Status,
            vpn = ShellState.VpnSnapshot(_settings, _vpnConnected, _vpnBusy, _vpnStatus, side),
            error = _shell.Error ?? "", canBypass = _shell.CanBypass,
            panelOpen = side, engineError = _engineError, loading = _loading, cinematicMuted = _shell.CinematicMuted
        }, focusBody, openVpn, openServices);
    }

    private void Notify(string message, bool error = false)
    {
        if (_isClosing) return;
        var document = _shell.Body != null ? _body : _toolbar;
        document?.Notify(message, error);
    }

    private void SavePreferences()
    {
        _preferenceTimer.Stop();
        _preferencesPending = false;
        ReportSave(_settings.Save());
    }

    private void ReportSave(bool saved)
    {
        if (!saved && !_saveWarningShown)
            Notify("Изменения действуют до выхода. Проверьте доступ к файлу настроек.", true);
        _saveWarningShown = !saved;
    }

    private void ToggleAdBlock()
    {
        _settings.AdBlock = !_settings.AdBlock;
        SavePreferences();
        RenderShell();
        _ = _bridge.PushAllSettingsAsync();
    }

    private void ApplyPreference(ShellCommand command)
    {
        if (!_shell.PanelOpen || !command.TryApply(_settings)) return;
        if (command.Key is "appearance" or "accent") ApplyNativeAppearance();
        if (command.Key == "discordRPC") _discordRpc.SetEnabled(_settings.DiscordRPC);
        if (command.Key == "equalizerBands") ScheduleContinuousSave();
        else SavePreferences();

        // The local sliders already have the new gains, so avoid echoing every pixel back.
        if (command.Key != "equalizerBands") RenderShell();
        if (command.Key is not ("discordRPC" or "vpnAutoConnect")) _ = _bridge.PushAllSettingsAsync();
    }

    private async Task CinematicTimeoutAsync(int generation, CancellationToken lifetime)
    {
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(12), lifetime);
            if (!_isClosing && _shell.CinematicGeneration == generation) CompleteCinematic("unavailable");
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
    }

    private void ReplayCinematic()
    {
        if (!_shell.PanelOpen || _shell.Welcome || _shell.Cinematic) return;
        if (!SystemParameters.ClientAreaAnimation)
        {
            _settings.ConsumeCinematic();
            SavePreferences();
            Notify("Заставка отключена настройкой уменьшения движения.");
            return;
        }
        if (!_shell.BeginCinematic(replay: true, muted: _nowPlaying.Playing)) return;
        _cinematicFinished = new(TaskCreationOptions.RunContinuationsAsynchronously);
        RenderShell(focusBody: true);
    }

    private void CompleteCinematic(string reason)
    {
        if (!_shell.CompleteCinematic()) return;
        if (reason is "ended" or "skip" or "reducedMotion")
        {
            _settings.ConsumeCinematic();
            SavePreferences();
        }
        RenderShell(focusBody: true, openServices: _shell.PanelOpen);
        if (_shell.PanelOpen && reason == "unavailable") Notify("Не удалось воспроизвести заставку.", error: true);
        _cinematicFinished.TrySetResult();
    }

    private void CompleteWelcome()
    {
        if (_shell.Body != "welcome") return;
        _shell.Welcome = false;
        _settings.WelcomeShown = true;
        RenderShell(focusBody: true);
        if (_shell.Body == null && WebViewControl.IsVisible) WebViewControl.Focus();
        SavePreferences();
        _welcomeFinished.TrySetResult();
    }

    private void TogglePanel(bool vpn = false)
    {
        if (_shell.PanelOpen && !vpn) { ClosePanel(); return; }
        if (_shell.ShowPanel(vpn)) RenderShell(focusBody: true, openVpn: vpn);
    }

    private void ClosePanel()
    {
        if (!_shell.PanelOpen) return;
        _shell.ClosePanel();
        RenderShell(focusBody: true);
        if (_shell.Body == null && WebViewControl.IsVisible) WebViewControl.Focus();
    }

    private async Task NavigateAsync(string action)
    {
        if (_shell.Welcome || _shell.Cinematic) return;
        if (_shell.Error != null)
        {
            if (action is "home" or "reload") await RetryAsync(bypass: false);
            return;
        }
        if (!_webViewInitialized || !_startupRouteChosen) return;
        try
        {
            var browser = WebViewControl.CoreWebView2;
            if (browser == null) return;
            switch (action)
            {
                case "back" when browser.CanGoBack: browser.GoBack(); break;
                case "forward" when browser.CanGoForward: browser.GoForward(); break;
                case "reload": browser.Reload(); break;
                case "home": _bridge.NavigateHome(); break;
            }
        }
        catch (Exception ex) when (ex is COMException or InvalidOperationException)
        {
            ShowWebUnavailable("Браузер недоступен. Попробуйте загрузить страницу ещё раз.");
        }
    }

    private async void DispatchShellCommand(ShellCommand command)
    {
        if (_isClosing || _shellFailed) return;
        switch (command.Action)
        {
            case "drag":
                if (Mouse.LeftButton == MouseButtonState.Pressed)
                    try { DragMove(); }
                    catch (InvalidOperationException) { /* Pointer released before dispatch. */ }
                return;
            case "maximize": ToggleMaximize(); return;
            case "cinematicMedia":
                if (_shell.ClaimCinematicMedia() && _body is { } body)
                {
                    int generation = _shell.CinematicGeneration;
                    if (!await body.PlayCinematicAsync() && !_isClosing && _shell.CinematicGeneration == generation)
                        CompleteCinematic("unavailable");
                }
                return;
            case "cinematicDone": CompleteCinematic(command.Reason!); return;
            case "cinematicReplay": ReplayCinematic(); return;
            case "welcomeDone": CompleteWelcome(); return;
        }
        if (_shell.Welcome || _shell.Cinematic) return;
        switch (command.Action)
        {
            case "back" or "forward" or "home" or "reload": await NavigateAsync(command.Action); break;
            case "toggleAdBlock": ToggleAdBlock(); break;
            case "settings": TogglePanel(); break;
            case "vpn": TogglePanel(vpn: true); break;
            case "close": ClosePanel(); break;
            case "resetDesign" when _shell.PanelOpen:
                ReportSave(_settings.ResetDesign());
                ApplyNativeAppearance();
                RenderShell();
                await _bridge.PushAllSettingsAsync();
                break;
            case "updates" when _shell.PanelOpen:
                await _updateManager.CheckForUpdatesAsync(this, silentWhenCurrent: false, cancellationToken: _windowLifetime.Token,
                    waitToPresent: WaitForIntroAndWelcomeAsync);
                break;
            case "retry" when _shell.Body == "error": await RetryAsync(bypass: false); break;
            case "bypass" when _shell.Body == "error" && _shell.CanBypass: await RetryAsync(bypass: true); break;
            case "set": ApplyPreference(command); break;
            case "vpnImport" or "vpnConnect" or "vpnDisconnect" or "vpnPing" when _shell.PanelOpen:
                await RunVpnCommandAsync(command);
                break;
        }
    }
}
