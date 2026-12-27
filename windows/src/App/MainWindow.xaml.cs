using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Shell;
using System.Windows.Threading;
using Microsoft.Win32;
using DieCloud.Models;
using DieCloud.Services;
using DieCloud.Web;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.Wpf;

namespace DieCloud;

public partial class MainWindow : Window
{
    private readonly SettingsState _settings;
    private readonly DiscordRPC _discordRpc;
    private readonly XrayService _xrayService;
    private WebViewBridge _bridge;
    private WebView2 WebViewControl;
    private readonly UpdateManager _updateManager;
    private NowPlayingSMTC? _smtc;
    private readonly WindowsMediaCommands _mediaCommands = new();
    private DiscordRPC.Playback _nowPlaying = new();
    private const double ResizeEdge = 6;
    private const double ResizeGutter = 7; // Keep the child HWND outside the hit border after pixel rounding.
    private const double CaptionHeight = 52; // Match ShellContent's first row.
    private const int HtMaxButton = 9;
    private readonly WindowChrome _nativeChrome = new()
    {
        CaptionHeight = CaptionHeight + ResizeGutter - ResizeEdge,
        ResizeBorderThickness = new Thickness(ResizeEdge),
        GlassFrameThickness = new Thickness(0),
        CornerRadius = new CornerRadius(0),
        UseAeroCaptionButtons = false
    };
    private readonly HwndSourceHook _windowHook;
    private HwndSource? _windowSource;
    private bool _chromeLayoutQueued;
    private bool _nativeMaximizePressed;
    private bool _nativeMaximizeTracking;
    private static readonly bool HasSnapLayouts = OperatingSystem.IsWindowsVersionAtLeast(10, 0, 22000);
    private bool _isProxyBoundToWebView;
    private bool _isClosing;
    private bool _webViewInitialized;
    private bool _startingWebView;
    private bool _replacePartiallyInitializedWebView;
    private readonly bool _startupVpnRequired;
    private bool _preparingStartupRoute;
    private bool _startupRouteChosen;
    private bool _systemPaletteRefreshQueued;
    private readonly CancellationTokenSource _windowLifetime = new();
    private readonly DispatcherTimer _preferenceTimer = new() { Interval = TimeSpan.FromMilliseconds(300) };
    private bool _preferencesPending;

    private enum StartupRouteChoice { FollowSavedPreference, ContinueWithoutVpn, AlreadyConnectedVpn }

    public string CurrentVersion => UpdateManager.CurrentVersion;

    public MainWindow()
    {
        _windowHook = WndProc;
        _settings = SettingsState.Load(new WindowsProfileProtection());
        _startupVpnRequired = _settings.VpnAutoConnect;
        _discordRpc = new DiscordRPC();
        _xrayService = new XrayService();
        _bridge = new WebViewBridge(_settings);
        WebViewControl = new WebView2 { Visibility = Visibility.Collapsed };
        _xrayService.UnexpectedExit += Xray_UnexpectedExit;
        _updateManager = new UpdateManager();

        InitializeComponent();
        WebViewHost.Children.Add(WebViewControl);

        // Keep native resizable HWND styles, but place the app's caption in the client surface.
        WindowChrome.SetWindowChrome(this, _nativeChrome);
        SourceInitialized += MainWindow_SourceInitialized;
        Loaded += MainWindow_Loaded;
        _preferenceTimer.Tick += PersistContinuousSettings;
        PreviewKeyDown += MainWindow_PreviewKeyDown;
    }

    private void MainWindow_SourceInitialized(object? sender, EventArgs e)
    {
        // Register after WindowChrome; the newest hook handles only the maximize glyph first.
        _windowSource = HwndSource.FromHwnd(new WindowInteropHelper(this).Handle);
        _windowSource?.AddHook(_windowHook);
        RefreshChromeLayout();
    }

    private async void MainWindow_Loaded(object sender, RoutedEventArgs e)
    {
        Loaded -= MainWindow_Loaded;
        var lifetime = _windowLifetime.Token;
        ApplyNativeAppearance();
        _shell.Welcome = !_settings.WelcomeShown;
        if (_settings.ClaimCinematic(!SystemParameters.ClientAreaAnimation)) _shell.BeginCinematic();
        _settings.VPNEnabled = false; // Runtime state cannot survive a previous process.
        _ = StartShellAsync(lifetime);

        // Windows-only native SMTC preview. Default builds leave WebView2's media behavior unchanged.
        if (WindowsMediaCommands.IsNativePreviewEnabled(Environment.GetEnvironmentVariable("DIECLOUD_NATIVE_SMTC")))
        {
            _smtc = NowPlayingSMTC.TryCreate(new WindowInteropHelper(this).Handle);
            if (_smtc != null) _smtc.CommandRequested += Smtc_CommandRequested;
        }

        AttachWebViewHandlers();
        _discordRpc.StatusChanged += () => {
            if (!Dispatcher.HasShutdownStarted) _ = Dispatcher.InvokeAsync(() => { if (!_isClosing) RenderShell(); });
        };
        _discordRpc.SetEnabled(_settings.DiscordRPC);
        await OpenStartupSoundCloudAsync(StartupRouteChoice.FollowSavedPreference, lifetime);
    }

    private void AttachWebViewHandlers()
    {
        // Attach the same handlers before the first navigation of every control.
        _bridge.OnMetaReceived += Bridge_OnMetaReceived;
        _bridge.OnPlaybackStateReceived += Bridge_OnPlaybackStateReceived;
        _bridge.OnVolumeReceived += Bridge_OnVolumeReceived;
        _bridge.OnPlayerMissing += SuspendWindowsMediaSession;
        _bridge.OnPlayerFound += ResumeWindowsMediaSession;
        _bridge.OnHistoryChanged += RefreshBrowserHistory;
        _bridge.OnEscapeReceived += Bridge_EscapeReceived;
        _bridge.OnNavigationStarting += Bridge_NavigationStarting;
        _bridge.OnNavigationCompleted += Bridge_NavigationCompleted;
        _bridge.OnProcessRecoveryNeeded += Bridge_ProcessRecoveryNeeded;
    }

    private void DetachWebViewHandlers()
    {
        _bridge.OnMetaReceived -= Bridge_OnMetaReceived;
        _bridge.OnPlaybackStateReceived -= Bridge_OnPlaybackStateReceived;
        _bridge.OnVolumeReceived -= Bridge_OnVolumeReceived;
        _bridge.OnPlayerMissing -= SuspendWindowsMediaSession;
        _bridge.OnPlayerFound -= ResumeWindowsMediaSession;
        _bridge.OnHistoryChanged -= RefreshBrowserHistory;
        _bridge.OnEscapeReceived -= Bridge_EscapeReceived;
        _bridge.OnNavigationStarting -= Bridge_NavigationStarting;
        _bridge.OnNavigationCompleted -= Bridge_NavigationCompleted;
        _bridge.OnProcessRecoveryNeeded -= Bridge_ProcessRecoveryNeeded;
        _bridge.Dispose();
    }

    private void Bridge_EscapeReceived()
    {
        var sender = _bridge;
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (!_isClosing && ReferenceEquals(sender, _bridge)) ClosePanel();
        });
    }

    private void Bridge_NavigationStarting()
    {
        if (_isClosing) return;
        ClearWindowsMediaSession();
        _loading = true;
        RenderShell();
    }

    private void Bridge_NavigationCompleted(CoreWebView2WebErrorStatus? status)
    {
        if (_isClosing) return;
        StopWebProgress();
        if (status is null || status == CoreWebView2WebErrorStatus.OperationCanceled) return;
        ShowWebUnavailable("Проверь подключение к интернету или настройки VPN и попробуй снова.");
    }

    private void Bridge_ProcessRecoveryNeeded(WebViewBridge failed)
    {
        // WebView2 callbacks run on its STA. Post UI work rather than reentering its callback.
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (_isClosing || !ReferenceEquals(failed, _bridge) || failed.RecoveryAction == WebViewRecoveryAction.None)
                return;
            ClearWindowsMediaSession();
            StopWebProgress();
            if (failed.RecoveryAction == WebViewRecoveryAction.ReplaceBrowser)
                _webViewInitialized = false;
            ShowWebUnavailable("Встроенный браузер остановился. Нажми «Попробовать снова», чтобы открыть SoundCloud заново.");
        });
    }

    private void ReplaceWebView()
    {
        Dispatcher.VerifyAccess();
        DetachWebViewHandlers();
        WebViewHost.Children.Remove(WebViewControl);
        DisposeWebViewControl();
        _bridge = new WebViewBridge(_settings);
        WebViewControl = new WebView2 { Visibility = Visibility.Collapsed };
        WebViewHost.Children.Add(WebViewControl);
        AttachWebViewHandlers();
        _webViewInitialized = false;
        _replacePartiallyInitializedWebView = false;
    }

    private void DisposeWebViewControl()
    {
        try { WebViewControl.Dispose(); }
        catch (Exception ex) when (ex is InvalidOperationException or COMException)
        {
            Debug.WriteLine($"WebView2 already unavailable ({ex.GetType().Name}).");
        }
    }

    private async Task OpenStartupSoundCloudAsync(StartupRouteChoice choice, CancellationToken lifetime)
    {
        if (_preparingStartupRoute || _startupRouteChosen || lifetime.IsCancellationRequested) return;
        _preparingStartupRoute = true;
        try
        {
            bool useProxy;
            if (_startupVpnRequired && choice != StartupRouteChoice.ContinueWithoutVpn)
            {
                bool vpnReady = choice == StartupRouteChoice.AlreadyConnectedVpn
                    && _settings.VPNEnabled && _xrayService.IsRunning;
                if (choice == StartupRouteChoice.FollowSavedPreference)
                {
                    var savedUri = _settings.SelectedVpnServerUri;
                    var server = string.IsNullOrWhiteSpace(savedUri)
                        ? null : _settings.VpnServers.FirstOrDefault(server => server.RawURI == savedUri);
                    try
                    {
                        vpnReady = server != null
                            && await _xrayService.EnsureXrayAvailableAsync()
                            && !lifetime.IsCancellationRequested
                            && await _xrayService.StartAsync(server, lifetime);
                    }
                    catch (Exception ex)
                    {
                        // The failure must hold playback, not trigger a direct fallback.
                        Debug.WriteLine($"VPN startup unavailable ({ex.GetType().Name}).");
                    }
                }
                if (lifetime.IsCancellationRequested) return;
                _settings.VPNEnabled = vpnReady;
                UpdateVpnToolbarState(vpnReady);
                if (!vpnReady)
                {
                    ShowWebUnavailable("Не удалось подключить сохранённый VPN. SoundCloud не открыт напрямую. " +
                        "Повтори подключение, выбери другой сервер в настройках VPN или продолжи без VPN только на этот запуск.",
                        waitingForVpn: true);
                    return;
                }
                useProxy = true;
            }
            else
            {
                // Reuse the existing pass-through only when VPN was not requested, or the user
                // explicitly chose to continue without it. Do not change their saved autoconnect.
                _settings.VPNEnabled = false;
                UpdateVpnToolbarState(false);
                useProxy = _xrayService.IsXrayInstalled && await _xrayService.StartDirectModeAsync(lifetime);
                if (lifetime.IsCancellationRequested) return;
            }

            _isProxyBoundToWebView = useProxy;
            _startupRouteChosen = true;
            await OpenSoundCloudAsync(lifetime);
            if (!lifetime.IsCancellationRequested)
                _ = CheckForUpdatesAfterStartupAsync(lifetime);
        }
        finally { _preparingStartupRoute = false; }
    }

    private readonly TaskCompletionSource _welcomeFinished = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private TaskCompletionSource _cinematicFinished = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private TaskCompletionSource _shellFailedSignal = new(TaskCreationOptions.RunContinuationsAsynchronously);

    private async Task WaitForIntroAndWelcomeAsync(CancellationToken lifetime)
    {
        while (!_shellFailed && (_shell.Cinematic || _shell.Welcome))
        {
            var next = _shell.Cinematic ? _cinematicFinished.Task : _welcomeFinished.Task;
            await Task.WhenAny(next, _shellFailedSignal.Task).WaitAsync(lifetime);
        }
    }
    private bool _automaticUpdateScheduled;

    private async Task CheckForUpdatesAfterStartupAsync(CancellationToken lifetime)
    {
        if (_automaticUpdateScheduled) return;
        _automaticUpdateScheduled = true;
        // Never interrupt the cinematic or the user's first-run welcome flow.
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(4), lifetime);
            await WaitForIntroAndWelcomeAsync(lifetime);
            if (!lifetime.IsCancellationRequested)
                await _updateManager.CheckForUpdatesAsync(this, silentWhenCurrent: true, cancellationToken: lifetime,
                    waitToPresent: WaitForIntroAndWelcomeAsync);
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
    }

    private async Task OpenSoundCloudAsync(CancellationToken lifetime)
    {
        if (!_startupRouteChosen || _startingWebView || lifetime.IsCancellationRequested) return;
        _startingWebView = true;
        _shell.ClearError();
        _loading = true;
        RenderShell();
        try
        {
            if (_bridge.RecoveryAction == WebViewRecoveryAction.ReplaceBrowser)
            {
                // Wait for this exact browser process to release its shared profile.
                var failedBridge = _bridge;
                bool exited = await failedBridge.WaitForBrowserExitAsync(TimeSpan.FromSeconds(2), lifetime);
                // Closing or replacement may beat this dispatched continuation, even on success.
                if (!failedBridge.CanContinueBrowserRetry(_isClosing, lifetime, ReferenceEquals(failedBridge, _bridge)))
                    return;
                if (!exited)
                {
                    StopWebProgress();
                    ShowWebUnavailable("Встроенный браузер ещё завершает работу. Попробуй снова или перезапусти DieCloud.");
                    return;
                }

                // Recreate with the ORIGINAL browser route and profile. Never switch to a direct
                // route to recover playback if the local proxy has become unavailable.
                if (!WebViewRecovery.CanOpenReplacement(_isProxyBoundToWebView, _xrayService.IsRunning))
                {
                    StopWebProgress();
                    ShowWebUnavailable("Локальный прокси остановился. Восстанови подключение в настройках VPN или перезапусти DieCloud.");
                    return;
                }

                ReplaceWebView();
                UpdateWebViewVisibility();
            }
            else if (_replacePartiallyInitializedWebView)
            {
                if (!WebViewRecovery.CanOpenReplacement(_isProxyBoundToWebView, _xrayService.IsRunning))
                {
                    StopWebProgress();
                    ShowWebUnavailable("Локальный прокси остановился. Восстанови подключение в настройках VPN или перезапусти DieCloud.");
                    return;
                }
                ReplaceWebView();
                UpdateWebViewVisibility();
            }

            if (!_webViewInitialized)
            {
                await _bridge.InitializeAsync(WebViewControl, _isProxyBoundToWebView, lifetime,
                    nativeMediaControlsReady: _smtc != null);
                if (lifetime.IsCancellationRequested) return;
                // A pre-initialized or fallback WebView keeps its built-in system media session.
                if (!_bridge.UsesNativeMediaControls)
                {
                    _smtc?.Dispose();
                    _smtc = null;
                }
                _webViewInitialized = _bridge.RecoveryAction != WebViewRecoveryAction.ReplaceBrowser;
                if (_bridge.RecoveryAction != WebViewRecoveryAction.None)
                    return; // A failure callback has queued recovery UI.
            }
            _bridge.NavigateHome();
            UpdateWebViewVisibility();
        }
        catch (Exception ex)
        {
            if (lifetime.IsCancellationRequested) return;
            // EnsureCoreWebView2Async can cache a failed initialization even without a bound Core.
            // A retry gets a fresh controller on the original route and profile.
            _replacePartiallyInitializedWebView = !_webViewInitialized;
            Debug.WriteLine($"WebView2 unavailable ({ex.GetType().Name}).");
            StopWebProgress();
            ShowWebUnavailable(_webViewInitialized
                ? "Проверь подключение к интернету и попробуй снова."
                : WebViewStartup.Explain(ex, "Плеер").Description);
        }
        finally { _startingWebView = false; }
    }

    private void StopWebProgress()
    {
        _loading = false;
        RenderShell();
    }

    private void UpdateWebViewVisibility()
    {
        WebViewControl.Visibility = !_startupRouteChosen || _shell.HidePlayer || _shellFailed
            || _bridge.RecoveryAction != WebViewRecoveryAction.None
            ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ShowWebUnavailable(string description, bool waitingForVpn = false)
    {
        _loading = false;
        _shell.ShowError(description, waitingForVpn || _requiredRouteLost);
        RenderShell(focusBody: !_shell.PanelOpen && !_shell.Welcome && !_shell.Cinematic);
    }

    private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        if (!_isClosing && HasSnapLayouts && TryHandleSnapButton(hwnd, msg, wParam, lParam, out var result))
        {
            handled = true;
            return result;
        }

        // The WPF chrome lays the outer frame on the active monitor. Refresh content insets
        // after a move, DPI/display change or taskbar change, without swallowing any system messages.
        if (WindowState == WindowState.Maximized && msg is (0x0047 or 0x02E0 or 0x007E or 0x001A))
            QueueChromeLayout();

        // WM_SETTINGCHANGE, WM_SYSCOLORCHANGE, WM_THEMECHANGED, WM_DWMCOLORIZATIONCOLORCHANGED.
        if (msg is 0x001A or 0x0015 or 0x031A or 0x0320)
        {
            if (!_isClosing && !_systemPaletteRefreshQueued)
            {
                _systemPaletteRefreshQueued = true;
                _ = Dispatcher.InvokeAsync(() =>
                {
                    _systemPaletteRefreshQueued = false;
                    if (_isClosing) return;
                    var oldAccent = _settings.SystemAccentHex;
                    ApplyNativeAppearance();
                    RenderShell();
                    if (_webViewInitialized && oldAccent != _settings.SystemAccentHex)
                        _ = _bridge.PushAllSettingsAsync();
                });
            }
            return IntPtr.Zero;
        }
        const int WM_APPCOMMAND = 0x0319;
        if (msg == WM_APPCOMMAND && WindowsMediaPlayerReady())
        {
            int command = (int)((lParam.ToInt64() >> 16) & 0x0FFF);
            if (WindowsMediaCommands.FromAppCommand(command) is { } mediaCommand)
            {
                _ = SendWindowsMediaCommandAsync(mediaCommand, MediaControlOrigin.AppCommand);
                // TRUE also suppresses a second default route when we de-duplicate a key.
                handled = true;
                return new IntPtr(1);
            }
        }
        return IntPtr.Zero;
    }

    private void ClearWindowsMediaSession()
    {
        _engineError = false;
        _nowPlaying = new DiscordRPC.Playback();
        _discordRpc.Update(_nowPlaying);
        _smtc?.Clear();
        _mediaCommands.Reset();
    }

    private void SuspendWindowsMediaSession()
    {
        _engineError = true;
        _discordRpc.Update(new DiscordRPC.Playback());
        RenderShell();
        _smtc?.SuspendPlayer();
        _mediaCommands.Reset();
    }

    private void ResumeWindowsMediaSession()
    {
        _engineError = false;
        RenderShell();
    }

    private void Smtc_CommandRequested(MediaControlCommand command, double seekSeconds) =>
        _ = SendWindowsMediaCommandAsync(command, MediaControlOrigin.Smtc, seekSeconds);

    private bool WindowsMediaPlayerReady() =>
        !_isClosing && _webViewInitialized && WindowsMediaCommands.IsPlayerReady(
            _isClosing, _webViewInitialized, WebViewControl.Visibility == Visibility.Visible,
            _shell.Error != null, _loading,
            _bridge.HasTrustedPlayerDocument);

    private async Task SendWindowsMediaCommandAsync(MediaControlCommand command, MediaControlOrigin origin,
        double seekSeconds = 0)
    {
        if (!WindowsMediaPlayerReady()) return;
        if (origin == MediaControlOrigin.Smtc && !_bridge.UsesNativeMediaControls) return;
        var script = _mediaCommands.Accept(command, origin, seekSeconds);
        if (script == null) return;
        try { await _bridge.ExecuteScriptAsync(script); }
        catch (Exception ex) when (ex is InvalidOperationException or COMException)
        {
            // The browser may lose/replace its document between scheduling and dispatch.
            Debug.WriteLine($"Media command could not reach the player ({ex.GetType().Name}).");
        }
    }

    protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
    {
        base.OnClosing(e);
        if (e.Cancel || _isClosing) return;
        _isClosing = true;
        _windowLifetime.Cancel();
        if (_nativeMaximizePressed && _windowSource?.Handle is IntPtr handle && GetCapture() == handle)
            ReleaseCapture();
        _windowSource?.RemoveHook(_windowHook);
        PersistContinuousSettings(null, EventArgs.Empty);
        _preferenceTimer.Tick -= PersistContinuousSettings;
        DetachWebViewHandlers();
        DisposeWebViewControl();
        DisposeShell();
        _xrayService.UnexpectedExit -= Xray_UnexpectedExit;
        _discordRpc.Dispose();
        _smtc?.Dispose();
        _xrayService.Dispose();
    }

    protected override void OnClosed(EventArgs e)
    {
        _windowLifetime.Dispose();
        base.OnClosed(e);
    }

    // Don't flush a full settings file for every slider pixel or repeated bridge volume message.
    private void ScheduleContinuousSave()
    {
        _preferencesPending = true;
        _preferenceTimer.Stop();
        _preferenceTimer.Start();
    }

    private void PersistContinuousSettings(object? sender, EventArgs e)
    {
        _preferenceTimer.Stop();
        if (!_preferencesPending) return;
        _preferencesPending = false;
        SavePreferences();
    }

    private static bool WindowsPrefersDarkApps()
    {
        try
        {
            return Registry.GetValue(
                @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize",
                "AppsUseLightTheme", 1) is int appsLight && appsLight == 0;
        }
        catch (Exception ex) when (ex is System.Security.SecurityException or UnauthorizedAccessException or IOException)
        {
            return false;
        }
    }

    private void ApplyNativeAppearance()
    {
        bool highContrast = SystemParameters.HighContrast;
        bool dark = _settings.Appearance == "dark" || (_settings.Appearance == "system" && WindowsPrefersDarkApps());
        var palette = Application.Current?.Resources ?? Resources;
        _settings.SystemAccentHex = null;
        if (!highContrast && _settings.Accent == "system")
        {
            var accent = SystemParameters.WindowGlassColor;
            if (accent.A == 0) accent = SystemColors.HighlightColor;
            _settings.SystemAccentHex = $"#{accent.R:X2}{accent.G:X2}{accent.B:X2}";
        }

        void ColorResource(string key, string inDark, string inLight, Brush contrast)
        {
            if (highContrast) { palette[key] = contrast; return; }
            var brush = new SolidColorBrush((Color)ColorConverter.ConvertFromString(dark ? inDark : inLight));
            brush.Freeze();
            palette[key] = brush;
        }

        ColorResource("WindowBackgroundBrush", "#111318", "#F7F8FA", SystemColors.WindowBrush);
        ColorResource("CardBackgroundBrush", "#1B1E25", "#FFFFFF", SystemColors.WindowBrush);
        ColorResource("RaisedBackgroundBrush", "#262A33", "#ECEEF3", SystemColors.ControlBrush);
        ColorResource("CardBorderBrush", "#282B32", "#E3E5EA", SystemColors.WindowTextBrush);
        ColorResource("TextPrimaryBrush", "#F7F8FB", "#17191F", SystemColors.WindowTextBrush);
        ColorResource("TextSecondaryBrush", "#A7AFBE", "#585F6F", SystemColors.WindowTextBrush);
        ColorResource("KeyboardFocusBrush", "#96BCFF", "#235DB9", SystemColors.HighlightBrush);

        try
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            if (hwnd == IntPtr.Zero) return;
            int darkFrame = !highContrast && dark ? 1 : 0;
            DwmSetWindowAttribute(hwnd, 20, ref darkFrame, sizeof(int));
        }
        catch (DllNotFoundException) { }
        catch (EntryPointNotFoundException) { }
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    #region Bridge Events
    private void Bridge_OnMetaReceived(string title, string artist, string artwork, string trackUrl)
    {
        Dispatcher.Invoke(() =>
        {
            if (_isClosing) return;
            _smtc?.UpdateMetadata(title, artist, trackUrl);
            _nowPlaying = new DiscordRPC.Playback
            {
                Title = title, Artist = artist, Artwork = artwork, TrackURL = trackUrl,
                Playing = _nowPlaying.Playing, Position = _nowPlaying.Position, Duration = _nowPlaying.Duration
            };
            if (!_engineError) _discordRpc.Update(_nowPlaying);
            RenderToolbar();
        });
    }

    private void Bridge_OnPlaybackStateReceived(bool playing, double position, double duration)
    {
        Dispatcher.Invoke(() =>
        {
            if (_isClosing || _engineError) return;
            _smtc?.UpdatePlaybackState(playing, position, duration);
            // State messages don't include metadata. Keep it until the next metadata event.
            _nowPlaying = new DiscordRPC.Playback
            {
                Title = _nowPlaying.Title, Artist = _nowPlaying.Artist, Artwork = _nowPlaying.Artwork,
                TrackURL = _nowPlaying.TrackURL, Playing = playing, Position = position, Duration = duration
            };
            _discordRpc.Update(_nowPlaying);
        });
    }

    private void Bridge_OnVolumeReceived(double volume, bool muted)
    {
        Dispatcher.Invoke(() =>
        {
            if (_isClosing || !double.IsFinite(volume)) return;
            volume = Math.Clamp(volume, 0, 1);
            if (Math.Abs(_settings.Volume - volume) < 0.0001 && _settings.IsMuted == muted) return;
            _settings.Volume = volume;
            _settings.IsMuted = muted;
            ScheduleContinuousSave();
        });
    }
    #endregion

    #region Window Controls & Hotkeys
    protected override void OnStateChanged(EventArgs e)
    {
        base.OnStateChanged(e);
        RefreshChromeLayout();
        if (BtnMaximize == null || MaximizeIcon == null) return;
        bool maximized = WindowState == WindowState.Maximized;
        MaximizeIcon.Text = maximized ? "\uE923" : "\uE922";
        string action = maximized ? "Восстановить размер" : "Развернуть";
        BtnMaximize.ToolTip = action;
        AutomationProperties.SetName(BtnMaximize, action);
    }

    private void QueueChromeLayout()
    {
        if (_chromeLayoutQueued || _isClosing) return;
        _chromeLayoutQueued = true;
        _ = Dispatcher.InvokeAsync(() =>
        {
            _chromeLayoutQueued = false;
            if (!_isClosing) RefreshChromeLayout();
        }, DispatcherPriority.Loaded);
    }

    private void RefreshChromeLayout()
    {
        if (ShellContent == null) return;
        bool maximized = WindowState == WindowState.Maximized;
        var edge = new Thickness(maximized ? 0 : ResizeEdge);
        var contentInset = new Thickness(maximized ? 0 : ResizeGutter);
        if (maximized && _windowSource?.Handle is IntPtr handle && handle != IntPtr.Zero)
        {
            var monitor = MonitorFromWindow(handle, 2); // MONITOR_DEFAULTTONEAREST
            var monitorInfo = new NativeMonitorInfo { Size = Marshal.SizeOf<NativeMonitorInfo>() };
            if (monitor != IntPtr.Zero && GetMonitorInfo(monitor, ref monitorInfo) && GetWindowRect(handle, out var frame))
            {
                var dpi = VisualTreeHelper.GetDpi(this);
                contentInset = GetWorkAreaInsets(frame, monitorInfo.WorkArea, dpi.DpiScaleX, dpi.DpiScaleY);
            }
        }

        // In normal mode this leaves all eight hit regions outside WebView2's child HWND.
        // While maximized it keeps the controls in the visible work area of this monitor.
        if (ShellContent.Margin != contentInset) ShellContent.Margin = contentInset;
        if (_nativeChrome.ResizeBorderThickness != edge) _nativeChrome.ResizeBorderThickness = edge;
        double caption = CaptionHeight + (maximized ? contentInset.Top : ResizeGutter - ResizeEdge);
        if (_nativeChrome.CaptionHeight != caption) _nativeChrome.CaptionHeight = caption;
    }

    private static Thickness GetWorkAreaInsets(NativeRect frame, NativeRect work, double scaleX, double scaleY) =>
        new(Math.Max(0, work.Left - frame.Left) / scaleX, Math.Max(0, work.Top - frame.Top) / scaleY,
            Math.Max(0, frame.Right - work.Right) / scaleX, Math.Max(0, frame.Bottom - work.Bottom) / scaleY);

    private void ShellContent_SizeChanged(object sender, SizeChangedEventArgs e)
    {
        if (BodyHost != null && _shell.PanelOpen)
            BodyHost.Width = ShellState.PanelWidth(e.NewSize.Width);
    }

    private bool TryHandleSnapButton(IntPtr hwnd, int msg, IntPtr hit, IntPtr packedPoint, out IntPtr result)
    {
        const int wmNcHitTest = 0x0084, wmNcMouseMove = 0x00A0, wmNcMouseLeave = 0x02A2;
        const int wmNcLeftDown = 0x00A1, wmNcLeftUp = 0x00A2, wmLeftUp = 0x0202;
        const int wmCaptureChanged = 0x0215, wmCancelMode = 0x001F;
        result = IntPtr.Zero;
        if (BtnMaximize == null) return false;

        if (msg == wmNcHitTest)
        {
            // GET_X/Y_LPARAM are signed. Screen-to-WPF conversion is per-monitor DPI aware.
            long value = packedPoint.ToInt64();
            var screen = new Point(unchecked((short)value), unchecked((short)(value >> 16)));
            if (!IsOverMaximizeButton(screen)) return false;
            result = new IntPtr(HtMaxButton);
            return true;
        }

        if (msg == wmNcMouseMove)
        {
            bool over = hit == new IntPtr(HtMaxButton);
            if (over && !_nativeMaximizeTracking)
            {
                var tracking = new NativeMouseTracking
                {
                    Size = Marshal.SizeOf<NativeMouseTracking>(),
                    Flags = 0x12, // TME_LEAVE | TME_NONCLIENT
                    Window = hwnd
                };
                _nativeMaximizeTracking = TrackMouseEvent(ref tracking);
            }
            SetNativeMaximizeVisual(over);
            return false; // Let Windows process the hover and present Snap Layouts.
        }

        if (msg == wmNcLeftDown && hit == new IntPtr(HtMaxButton))
        {
            _nativeMaximizePressed = true;
            SetCapture(hwnd);
            SetNativeMaximizeVisual(true);
            return true; // Own the mouse click; the WPF button still handles keyboard and UI Automation.
        }

        if (_nativeMaximizePressed && msg is (wmLeftUp or wmNcLeftUp))
        {
            bool click = GetCursorPos(out var cursor) && IsOverMaximizeButton(new Point(cursor.X, cursor.Y));
            _nativeMaximizePressed = false;
            if (GetCapture() == hwnd) ReleaseCapture();
            SetNativeMaximizeVisual(click);
            if (click) ToggleMaximize();
            return true;
        }

        if (msg == wmCaptureChanged || msg == wmCancelMode)
        {
            bool wasPressed = _nativeMaximizePressed;
            _nativeMaximizePressed = false;
            if (msg == wmCancelMode && wasPressed && GetCapture() == hwnd) ReleaseCapture();
            SetNativeMaximizeVisual(false);
        }
        if (msg == wmNcMouseLeave)
        {
            _nativeMaximizeTracking = false;
            if (_nativeMaximizePressed && GetCapture() != hwnd) _nativeMaximizePressed = false;
            SetNativeMaximizeVisual(false);
        }
        return false;
    }

    private bool IsOverMaximizeButton(Point screen)
    {
        if (!BtnMaximize.IsVisible || !BtnMaximize.IsEnabled || PresentationSource.FromVisual(BtnMaximize) == null) return false;
        var local = BtnMaximize.PointFromScreen(screen);
        return new Rect(0, 0, BtnMaximize.ActualWidth, BtnMaximize.ActualHeight).Contains(local);
    }

    private void SetNativeMaximizeVisual(bool over)
    {
        string? state = over ? (_nativeMaximizePressed ? "native-pressed" : "native-hover") : null;
        if (!Equals(BtnMaximize.Tag, state)) BtnMaximize.Tag = state;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativePoint { public int X, Y; }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeRect { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeMonitorInfo
    {
        public int Size;
        public NativeRect Monitor, WorkArea;
        public int Flags;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct NativeMouseTracking
    {
        public int Size;
        public uint Flags;
        public IntPtr Window;
        public uint HoverTime;
    }

    [DllImport("user32.dll")]
    private static extern IntPtr MonitorFromWindow(IntPtr window, uint flags);
    [DllImport("user32.dll", EntryPoint = "GetMonitorInfoW")]
    private static extern bool GetMonitorInfo(IntPtr monitor, ref NativeMonitorInfo info);
    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr window, out NativeRect rect);
    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out NativePoint point);
    [DllImport("user32.dll")]
    private static extern IntPtr SetCapture(IntPtr window);
    [DllImport("user32.dll")]
    private static extern IntPtr GetCapture();
    [DllImport("user32.dll")]
    private static extern bool ReleaseCapture();
    [DllImport("user32.dll")]
    private static extern bool TrackMouseEvent(ref NativeMouseTracking tracking);

    private void BtnMinimize_Click(object sender, RoutedEventArgs e) => SystemCommands.MinimizeWindow(this);

    private void ToggleMaximize()
    {
        if (_isClosing) return;
        if (WindowState == WindowState.Maximized) SystemCommands.RestoreWindow(this);
        else SystemCommands.MaximizeWindow(this);
    }

    private void BtnMaximize_Click(object sender, RoutedEventArgs e) => ToggleMaximize();

    private void BtnClose_Click(object sender, RoutedEventArgs e) => SystemCommands.CloseWindow(this);

    private async void MainWindow_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (_isClosing || _shellFailed) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        var modifiers = Keyboard.Modifiers;
        if (key == Key.F6)
        {
            e.Handled = true;
            if (_shell.Body != null && _body?.Control.IsKeyboardFocusWithin != true) RenderShell(focusBody: true);
            else if (_toolbar?.Control.IsKeyboardFocusWithin != true) RenderToolbar(focus: true);
            else if (WebViewControl.IsVisible) WebViewControl.Focus();
            else RenderShell(focusBody: true);
            return;
        }
        if (key == Key.Escape)
        {
            if (_shell.Cinematic || _shell.Welcome)
            {
                e.Handled = true;
                if (!e.IsRepeat)
                {
                    if (_shell.Cinematic) CompleteCinematic("skip");
                    else CompleteWelcome();
                }
            }
            else if (_shell.PanelOpen) { e.Handled = true; if (!e.IsRepeat) ClosePanel(); }
            return;
        }
        if (_shell.Cinematic || _shell.Welcome) return;
        if (modifiers == ModifierKeys.Control && key == Key.OemComma)
        {
            e.Handled = true;
            if (!e.IsRepeat) TogglePanel();
            return;
        }
        if (modifiers == (ModifierKeys.Control | ModifierKeys.Shift) && key == Key.A)
        {
            e.Handled = true;
            if (e.IsRepeat) return;
            ToggleAdBlock();
            return;
        }
        if (modifiers == ModifierKeys.Control && key is Key.OemOpenBrackets or Key.OemCloseBrackets or Key.R or Key.D0)
        {
            e.Handled = true;
            if (!e.IsRepeat)
                await NavigateAsync(key switch { Key.OemOpenBrackets => "back", Key.OemCloseBrackets => "forward",
                    Key.R => "reload", _ => "home" });
            return;
        }
        // Leave selection and arrow keys alone when editing a local preference.
        if (_body?.Control.IsKeyboardFocusWithin == true) return;

        // Keep the foreground function keys available even when Windows SMTC is unavailable.
        if (e.OriginalSource is not TextBox && modifiers == ModifierKeys.None)
        {
            MediaControlCommand? shortcut = e.Key switch
            {
                Key.F7 => MediaControlCommand.Previous,
                Key.F8 => MediaControlCommand.Toggle,
                Key.F9 => MediaControlCommand.Next,
                _ => null
            };
            if (shortcut is { } command)
            {
                e.Handled = true;
                if (!e.IsRepeat) await SendWindowsMediaCommandAsync(command, MediaControlOrigin.Shortcut);
                return;
            }
        }

        // Windows may send a routed media key, WM_APPCOMMAND, or an SMTC callback.
        MediaControlCommand? mediaKey = e.Key switch
        {
            Key.MediaPlayPause => MediaControlCommand.Toggle,
            Key.MediaNextTrack => MediaControlCommand.Next,
            Key.MediaPreviousTrack => MediaControlCommand.Previous,
            Key.MediaStop => MediaControlCommand.Pause,
            _ => null
        };
        if (mediaKey is { } hardwareCommand && WindowsMediaPlayerReady())
        {
            e.Handled = true;
            if (!e.IsRepeat) await SendWindowsMediaCommandAsync(hardwareCommand, MediaControlOrigin.WpfKey);
            return;
        }
        if (e.Key == Key.VolumeMute)
        {
            _ = _bridge.ExecuteScriptAsync("window.__diecloude?.toggleMute?.();");
            e.Handled = true;
            return;
        }
        if (e.Key == Key.VolumeUp)
        {
            _ = _bridge.ExecuteScriptAsync("window.__diecloude?.changeVolume?.(0.05);");
            e.Handled = true;
            return;
        }
        if (e.Key == Key.VolumeDown)
        {
            _ = _bridge.ExecuteScriptAsync("window.__diecloude?.changeVolume?.(-0.05);");
            e.Handled = true;
            return;
        }

        string? action = (modifiers, key) switch
        {
            (ModifierKeys.Alt or ModifierKeys.Control, Key.Up) => "changeVolume?.(0.05)",
            (ModifierKeys.Alt or ModifierKeys.Control, Key.Down) => "changeVolume?.(-0.05)",
            (ModifierKeys.Alt or (ModifierKeys.Control | ModifierKeys.Alt), Key.M) => "toggleMute?.()",
            (ModifierKeys.Control, Key.Left) => "prev?.()",
            (ModifierKeys.Control, Key.Right) => "next?.()",
            (ModifierKeys.Control, Key.P) => "togglePlay?.()",
            (ModifierKeys.Control, Key.L) => "toggleLike?.()",
            (ModifierKeys.Control | ModifierKeys.Shift, Key.Right) => "seekBy?.(10)",
            (ModifierKeys.Control | ModifierKeys.Shift, Key.Left) => "seekBy?.(-10)",
            _ => null
        };
        if (action == null) return;
        e.Handled = true;
        await _bridge.ExecuteScriptAsync("window.__diecloude?." + action + ";");
    }
    #endregion
}
