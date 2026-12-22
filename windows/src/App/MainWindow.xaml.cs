using System;
using System.Collections.Generic;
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
    private readonly string _idlePlayerTitle;
    private readonly VpnWindow _vpnWindow;
    private readonly UpdateManager _updateManager;
    private NowPlayingSMTC? _smtc;
    private readonly WindowsMediaCommands _mediaCommands = new();
    private DiscordRPC.Playback _nowPlaying = new();
    private const double ResizeEdge = 6;
    private const double ResizeGutter = 7; // Keep the child HWND outside the hit border after pixel rounding.
    private const double CaptionHeight = 48; // Match ShellContent's first row.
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
    private readonly List<Slider> _bandSliders = new();
    private bool _isUpdatingSliders;
    private bool _isInitialized;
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
        _settings = SettingsState.Load();
        _startupVpnRequired = _settings.VpnAutoConnect;
        _discordRpc = new DiscordRPC(_settings.EffectiveDiscordClientID);
        _xrayService = new XrayService();
        _bridge = new WebViewBridge(_settings);
        WebViewControl = new WebView2 { Visibility = Visibility.Collapsed };
        _vpnWindow = new VpnWindow(_settings, _xrayService);
        _updateManager = new UpdateManager();

        _vpnWindow.OnProxyStateChanged += VpnWindow_OnProxyStateChanged;
        _vpnWindow.OnPlaybackProxyRestoreFailed += VpnWindow_OnPlaybackProxyRestoreFailed;

        InitializeComponent();
        _idlePlayerTitle = TitleNowPlaying.Text;
        WebViewHost.Children.Add(WebViewControl);
        _isInitialized = true;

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
        InitSettingsUI();
        BuildEqualizerSliders();

        // Preserve the welcome screen on the first run, including when offline.
        WelcomeOverlay.Visibility = _settings.WelcomeShown ? Visibility.Collapsed : Visibility.Visible;
        UpdateWebViewVisibility();

        // Windows-only native SMTC preview. Default builds leave WebView2's media behavior unchanged.
        if (WindowsMediaCommands.IsNativePreviewEnabled(Environment.GetEnvironmentVariable("DIECLOUD_NATIVE_SMTC")))
        {
            _smtc = NowPlayingSMTC.TryCreate(new WindowInteropHelper(this).Handle);
            if (_smtc != null) _smtc.CommandRequested += Smtc_CommandRequested;
        }

        AttachWebViewHandlers();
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
            if (!_isClosing && ReferenceEquals(sender, _bridge)) CloseAllOverlays();
        });
    }

    private void Bridge_NavigationStarting()
    {
        if (_isClosing) return;
        ClearWindowsMediaSession();
        WebProgressBar.Visibility = Visibility.Visible;
        WebProgressBar.IsIndeterminate = true;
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
            _nowPlaying = new DiscordRPC.Playback();
            TitleNowPlaying.Text = _idlePlayerTitle;
            _discordRpc.Update(_nowPlaying);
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
                            && _xrayService.Start(server);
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
                useProxy = _xrayService.IsXrayInstalled && _xrayService.StartDirectMode();
            }

            _isProxyBoundToWebView = useProxy;
            _vpnWindow.PlaybackUsesLocalProxy = useProxy;
            _startupRouteChosen = true;
            await OpenSoundCloudAsync(lifetime);
            if (!lifetime.IsCancellationRequested)
                _ = CheckForUpdatesAfterStartupAsync(lifetime);
        }
        finally { _preparingStartupRoute = false; }
    }

    private async Task CheckForUpdatesAfterStartupAsync(CancellationToken lifetime)
    {
        // Delay without blocking startup; the awaited continuation runs on the window's UI context.
        try
        {
            await Task.Delay(TimeSpan.FromSeconds(4), lifetime);
            if (!lifetime.IsCancellationRequested)
                await _updateManager.CheckForUpdatesAsync(this, silentWhenCurrent: true, cancellationToken: lifetime);
        }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
    }

    private async Task OpenSoundCloudAsync(CancellationToken lifetime)
    {
        if (!_startupRouteChosen || _startingWebView || lifetime.IsCancellationRequested) return;
        _startingWebView = true;
        WebUnavailablePanel.Visibility = Visibility.Collapsed;
        UpdateWebViewVisibility();
        WebProgressBar.Visibility = Visibility.Visible;
        WebProgressBar.IsIndeterminate = true;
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
            // Do not install duplicate bridge handlers after a partial initialization.
            _replacePartiallyInitializedWebView = !_webViewInitialized && _bridge.HasBoundCore;
            Debug.WriteLine($"WebView2 unavailable ({ex.GetType().Name}).");
            StopWebProgress();
            ShowWebUnavailable(_webViewInitialized
                ? "Проверь подключение к интернету и попробуй снова."
                : "Не удалось запустить Microsoft Edge WebView2. Проверь, что WebView2 Runtime установлен, и попробуй снова.");
        }
        finally { _startingWebView = false; }
    }

    private void StopWebProgress()
    {
        WebProgressBar.Visibility = Visibility.Collapsed;
        WebProgressBar.IsIndeterminate = false;
    }

    private void UpdateWebViewVisibility()
    {
        WebViewControl.Visibility = !_startupRouteChosen || WelcomeOverlay.Visibility == Visibility.Visible
            || WebUnavailablePanel.Visibility == Visibility.Visible || _bridge.RecoveryAction != WebViewRecoveryAction.None
            ? Visibility.Collapsed : Visibility.Visible;
    }

    private void ShowWebUnavailable(string description, bool waitingForVpn = false)
    {
        bool focusRetry = WelcomeOverlay.Visibility != Visibility.Visible
            && (Keyboard.FocusedElement == null || WebViewControl.IsKeyboardFocusWithin);
        WebUnavailableDescription.Text = description;
        RetryWebButton.Content = waitingForVpn ? "Повторить подключение к VPN" : "Попробовать снова";
        AutomationProperties.SetName(RetryWebButton, waitingForVpn
            ? "Повторить подключение к сохранённому VPN" : "Попробовать снова открыть SoundCloud");
        ContinueWithoutVpnButton.Visibility = waitingForVpn ? Visibility.Visible : Visibility.Collapsed;
        WebUnavailablePanel.Visibility = Visibility.Visible;
        UpdateWebViewVisibility();
        if (focusRetry) RetryWebButton.Focus();
    }

    private async void RetryWeb_Click(object sender, RoutedEventArgs e)
    {
        if (_isClosing) return;
        if (_startupRouteChosen)
            await OpenSoundCloudAsync(_windowLifetime.Token);
        else
            await OpenStartupSoundCloudAsync(StartupRouteChoice.FollowSavedPreference, _windowLifetime.Token);
    }

    private async void ContinueWithoutVpn_Click(object sender, RoutedEventArgs e)
    {
        if (_isClosing || !_startupVpnRequired || _startupRouteChosen || !ContinueWithoutVpnButton.IsVisible
            || WelcomeOverlay.Visibility == Visibility.Visible) return;
        await OpenStartupSoundCloudAsync(StartupRouteChoice.ContinueWithoutVpn, _windowLifetime.Token);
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
        _smtc?.Clear();
        _mediaCommands.Reset();
    }

    private void SuspendWindowsMediaSession()
    {
        _smtc?.SuspendPlayer();
        _mediaCommands.Reset();
    }

    private void Smtc_CommandRequested(MediaControlCommand command, double seekSeconds) =>
        _ = SendWindowsMediaCommandAsync(command, MediaControlOrigin.Smtc, seekSeconds);

    private bool WindowsMediaPlayerReady() =>
        !_isClosing && _webViewInitialized && WindowsMediaCommands.IsPlayerReady(
            _isClosing, _webViewInitialized, WebViewControl.Visibility == Visibility.Visible,
            WebUnavailablePanel.Visibility == Visibility.Visible, WebProgressBar.Visibility == Visibility.Visible,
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
        _vpnWindow.OnProxyStateChanged -= VpnWindow_OnProxyStateChanged;
        _vpnWindow.OnPlaybackProxyRestoreFailed -= VpnWindow_OnPlaybackProxyRestoreFailed;
        _discordRpc.Dispose();
        _smtc?.Dispose();
        _xrayService.Dispose();
        _vpnWindow.AllowClose = true;
        _vpnWindow.Close();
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
        _settings.Save();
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

        // Canvas/surfaces match the macOS shell and shared web theme.
        ColorResource("WindowBackgroundBrush", "#10151D", "#F6F8FA", SystemColors.WindowBrush);
        ColorResource("CardBackgroundBrush", "#1B222D", "#FFFFFF", SystemColors.WindowBrush);
        ColorResource("RaisedBackgroundBrush", "#252C38", "#E6EBF1", SystemColors.ControlBrush);
        ColorResource("CardBorderBrush", "#3B4656", "#CBD4DF", SystemColors.WindowTextBrush);
        ColorResource("TextPrimaryBrush", "#F2F5F8", "#15202E", SystemColors.WindowTextBrush);
        ColorResource("TextSecondaryBrush", "#AFB8C6", "#49576A", SystemColors.WindowTextBrush);
        var (darkAccent, lightAccent) = _settings.Accent switch
        {
            "amber" => ("#FFC37A", "#864A0B"),
            "blue" => ("#9BC6FF", "#235C9E"),
            "system" when _settings.SystemAccentHex is string hex => (hex, hex),
            _ => ("#E5EBF2", "#24384C")
        };
        ColorResource("AccentColorBrush", darkAccent, lightAccent, SystemColors.HighlightBrush);
        ColorResource("KeyboardFocusBrush", "#8AC8FF", "#185D99", SystemColors.HighlightBrush);

        // Gloss is restricted to the shell; the WebView/player keep their solid background.
        Brush GlassTint(string top, string shoulder, string bottom)
        {
            if (highContrast) return SystemColors.WindowBrush;
            var brush = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(1, 1) };
            brush.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString(top), 0));
            brush.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString(shoulder), 0.32));
            brush.GradientStops.Add(new GradientStop((Color)ColorConverter.ConvertFromString(bottom), 1));
            brush.Freeze();
            return brush;
        }

        palette["TitleGlassBrush"] = dark
            ? GlassTint("#303C4D", "#252F3E", "#1B2330")
            : GlassTint("#FFFFFF", "#F4F8FE", "#E5EDF6");
        palette["SettingsGlassBrush"] = dark
            ? GlassTint("#263242", "#202A37", "#18222D")
            : GlassTint("#FAFCFF", "#F3F7FC", "#E8EFF7");
        ColorResource("ChromeRimBrush", "#415165", "#C9D8E8", SystemColors.WindowTextBrush);
        UpdateAdBlockToolbarState(_settings.AdBlock);
        UpdateVpnToolbarState(_settings.VPNEnabled && _xrayService.IsRunning);

        // Let high contrast use its own title bar and disable translucent backdrops.
        try
        {
            var hwnd = new WindowInteropHelper(this).Handle;
            if (hwnd == IntPtr.Zero) return;
            int darkFrame = !highContrast && dark ? 1 : 0;
            int backdrop = highContrast ? 1 : 2; // DWMSBT_NONE or DWMSBT_MAINWINDOW.
            DwmSetWindowAttribute(hwnd, 20, ref darkFrame, sizeof(int));
            DwmSetWindowAttribute(hwnd, 38, ref backdrop, sizeof(int));
        }
        catch (DllNotFoundException) { }
        catch (EntryPointNotFoundException) { }
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    #region Settings UI Binding
    private void InitSettingsUI()
    {
        _isInitialized = false;
        ChkModernDesign.IsChecked = _settings.ModernDesign;
        ChkTheme.IsChecked = _settings.Theme;
        CmbAppearance.SelectedIndex = _settings.Appearance switch { "light" => 1, "dark" => 2, _ => 0 };
        ChkRoundedCards.IsChecked = _settings.RoundedCards;
        ChkArtworkHover.IsChecked = _settings.ArtworkHover;
        ChkFocus.IsChecked = _settings.Focus;
        ChkAdBlock.IsChecked = _settings.AdBlock;
        ChkDiscordRPC.IsChecked = _settings.DiscordRPC;
        TxtDiscordClientId.Text = _settings.DiscordClientID == SettingsState.DefaultDiscordClientID ? "" : _settings.DiscordClientID;
        ChkEqualizer.IsChecked = _settings.EqualizerEnabled;
        ChkNormalization.IsChecked = _settings.EqualizerNormalization;

        RbAccentMono.IsChecked = _settings.Accent == "mono";
        RbAccentAmber.IsChecked = _settings.Accent == "amber";
        RbAccentBlue.IsChecked = _settings.Accent == "blue";
        RbAccentSystem.IsChecked = _settings.Accent == "system";

        CmbPresets.SelectedIndex = DetectMatchingPresetIndex();

        _isInitialized = true;
    }

    private void CmbAppearance_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_isInitialized || _isClosing || CmbAppearance.SelectedIndex < 0) return;
        _settings.Appearance = CmbAppearance.SelectedIndex switch { 1 => "light", 2 => "dark", _ => "system" };
        ApplyNativeAppearance();
        _settings.Save();
        _ = _bridge.PushAllSettingsAsync();
    }

    private int DetectMatchingPresetIndex()
    {
        string[] presetKeys = ["flat", "bassBoost", "electronic", "rock", "vocal", "acoustic"];
        for (int p = 0; p < presetKeys.Length; p++)
        {
            var bands = SettingsState.EqualizerPresets[presetKeys[p]];
            bool match = true;
            for (int i = 0; i < bands.Length && i < _settings.EqualizerBands.Length; i++)
            {
                if (Math.Abs(bands[i] - _settings.EqualizerBands[i]) > 0.05)
                {
                    match = false;
                    break;
                }
            }
            if (match) return p;
        }
        return 6;
    }

    private void BuildEqualizerSliders()
    {
        SlidersContainer.Children.Clear();
        _bandSliders.Clear();

        for (int i = 0; i < SettingsState.EqualizerFrequencies.Length; i++)
        {
            int freq = SettingsState.EqualizerFrequencies[i];
            int index = i;

            var row = new Grid { Margin = new Thickness(0, 3, 0, 3) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(60) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(45) });

            string label = freq >= 1000 ? $"{freq / 1000.0} кГц" : $"{freq} Гц";
            var textFreq = new TextBlock
            {
                Text = label,
                FontSize = 11,
                VerticalAlignment = VerticalAlignment.Center
            };
            textFreq.SetResourceReference(TextBlock.ForegroundProperty, "TextSecondaryBrush");
            Grid.SetColumn(textFreq, 0);

            var slider = new Slider
            {
                Minimum = -12,
                Maximum = 12,
                Value = _settings.EqualizerBands[i],
                SmallChange = 1,
                LargeChange = 3,
                Tag = index,
                VerticalAlignment = VerticalAlignment.Center,
                Margin = new Thickness(6, 0, 6, 0)
            };
            slider.ValueChanged += Slider_ValueChanged;
            Grid.SetColumn(slider, 1);
            _bandSliders.Add(slider);

            var textVal = new TextBlock
            {
                Text = $"{slider.Value:0} дБ",
                FontSize = 10,
                VerticalAlignment = VerticalAlignment.Center,
                TextAlignment = TextAlignment.Right
            };
            textVal.SetResourceReference(TextBlock.ForegroundProperty, "TextPrimaryBrush");
            Grid.SetColumn(textVal, 2);

            slider.Tag = (index, textVal);

            row.Children.Add(textFreq);
            row.Children.Add(slider);
            row.Children.Add(textVal);

            SlidersContainer.Children.Add(row);
        }
    }

    private void Slider_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
    {
        if (!_isInitialized || sender is not Slider slider) return;
        if (slider.Tag is (int index, TextBlock valText))
        {
            valText.Text = $"{e.NewValue:0} дБ";
            if (_isUpdatingSliders) return;
            _settings.EqualizerBands[index] = Math.Round(e.NewValue, 1);
            _isUpdatingSliders = true;
            try { CmbPresets.SelectedIndex = DetectMatchingPresetIndex(); }
            finally { _isUpdatingSliders = false; }
            ScheduleContinuousSave();
            _ = _bridge.PushAllSettingsAsync();
        }
    }

    private void EqualizerToggle_Changed(object sender, RoutedEventArgs e)
    {
        if (!_isInitialized) return;
        _settings.EqualizerEnabled = ChkEqualizer.IsChecked == true;
        _settings.EqualizerNormalization = ChkNormalization.IsChecked == true;
        _settings.Save();
        _ = _bridge.PushAllSettingsAsync();
    }

    private void CmbPresets_SelectionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (!_isInitialized || _isUpdatingSliders || _bandSliders.Count == 0) return;
        string[] presetKeys = ["flat", "bassBoost", "electronic", "rock", "vocal", "acoustic"];
        int idx = CmbPresets.SelectedIndex;
        if (idx >= 0 && idx < presetKeys.Length)
        {
            var bands = SettingsState.EqualizerPresets[presetKeys[idx]];
            _isUpdatingSliders = true;
            for (int i = 0; i < bands.Length && i < _bandSliders.Count; i++)
            {
                _bandSliders[i].Value = bands[i];
                _settings.EqualizerBands[i] = bands[i];
            }
            _isUpdatingSliders = false;
            _settings.Save();
            _ = _bridge.PushAllSettingsAsync();
        }
    }

    private void AccentChanged(object sender, RoutedEventArgs e)
    {
        if (!_isInitialized || _isClosing || sender is not RadioButton { Tag: string value, IsChecked: true }) return;
        _settings.Accent = SettingsState.NormalizeAccent(value);

        ApplyNativeAppearance();
        _settings.Save();
        _ = _bridge.PushAllSettingsAsync();
    }

    private void SettingChanged(object sender, RoutedEventArgs e)
    {
        if (!_isInitialized) return;
        _settings.ModernDesign = ChkModernDesign.IsChecked == true;
        _settings.Theme = ChkTheme.IsChecked == true;
        _settings.RoundedCards = ChkRoundedCards.IsChecked == true;
        _settings.ArtworkHover = ChkArtworkHover.IsChecked == true;
        _settings.Focus = ChkFocus.IsChecked == true;
        _settings.AdBlock = ChkAdBlock.IsChecked == true;
        _settings.DiscordRPC = ChkDiscordRPC.IsChecked == true;

        UpdateAdBlockToolbarState(_settings.AdBlock);
        _discordRpc.SetEnabled(_settings.DiscordRPC);
        _settings.Save();
        _ = _bridge.PushAllSettingsAsync();
    }

    private void TxtDiscordClientId_TextChanged(object sender, TextChangedEventArgs e)
    {
        if (!_isInitialized) return;
        _settings.DiscordClientID = TxtDiscordClientId.Text;
        _discordRpc.SetClientID(_settings.EffectiveDiscordClientID);
        _settings.Save();
    }

    private void BtnAdBlock_Click(object sender, RoutedEventArgs e)
    {
        _settings.AdBlock = !_settings.AdBlock;
        ChkAdBlock.IsChecked = _settings.AdBlock;
        UpdateAdBlockToolbarState(_settings.AdBlock);
        _settings.Save();
        _ = _bridge.PushAllSettingsAsync();
    }

    private void UpdateAdBlockToolbarState(bool isEnabled)
    {
        BtnAdBlock.SetResourceReference(Control.ForegroundProperty, isEnabled ? "AccentColorBrush" : "TextSecondaryBrush");
        IconAdBlock.Opacity = isEnabled || SystemParameters.HighContrast ? 1.0 : 0.75;
        AutomationProperties.SetItemStatus(BtnAdBlock, isEnabled ? "Включён" : "Выключен");
    }

    private void BtnVpn_Click(object sender, RoutedEventArgs e) => OpenVpnWindow();
    private void BtnOpenVpn_Click(object sender, RoutedEventArgs e) => OpenVpnWindow();

    private void OpenVpnWindow()
    {
        if (_vpnWindow.Owner == null && IsLoaded)
        {
            try { _vpnWindow.Owner = this; } catch { }
        }
        _vpnWindow.Show();
        _vpnWindow.Activate();
    }

    private void VpnWindow_OnPlaybackProxyRestoreFailed()
    {
        if (!_isClosing) UpdateVpnToolbarState(false);
    }

    private async void VpnWindow_OnProxyStateChanged(bool isConnected, string serverName)
    {
        if (_isClosing) return;
        UpdateVpnToolbarState(isConnected);
        if (_startupVpnRequired && !_startupRouteChosen)
        {
            if (isConnected)
                await OpenStartupSoundCloudAsync(StartupRouteChoice.AlreadyConnectedVpn, _windowLifetime.Token);
            return;
        }

        if (_isProxyBoundToWebView)
        {
            if (WebUnavailablePanel.Visibility != Visibility.Visible)
                _ = _bridge.ExecuteScriptAsync("location.reload();");
        }
        else if (isConnected)
        {
            MessageBox.Show(this,
                "VPN активирован. Для применения прокси к встроенному браузеру, пожалуйста, перезапустите DieCloud (при следующем запуске прокси будет подключаться моментально без перезапусков).",
                "DieCloud VPN", MessageBoxButton.OK, MessageBoxImage.Information);
        }
    }

    private void UpdateVpnToolbarState(bool isConnected)
    {
        BtnVpn.SetResourceReference(Control.ForegroundProperty, isConnected ? "AccentColorBrush" : "TextSecondaryBrush");
        IconVpn.Text = isConnected ? "\uEA18" : "\uE72E";
        AutomationProperties.SetItemStatus(BtnVpn, isConnected ? "Подключён" : "Не подключён");
    }

    private void BtnResetDesign_Click(object sender, RoutedEventArgs e)
    {
        _settings.ResetDesign();
        InitSettingsUI();
        ApplyNativeAppearance();
        _ = _bridge.PushAllSettingsAsync();
    }

    private void BtnCheckUpdates_Click(object sender, RoutedEventArgs e)
    {
        if (!_isClosing) _ = _updateManager.CheckForUpdatesAsync(this, silentWhenCurrent: false, cancellationToken: _windowLifetime.Token);
    }
    #endregion

    #region Bridge Events
    private void Bridge_OnMetaReceived(string title, string artist, string artwork, string trackUrl)
    {
        Dispatcher.Invoke(() =>
        {
            if (_isClosing) return;
            TitleNowPlaying.Text = string.IsNullOrEmpty(artist) ? title : $"{artist} — {title}";
            _smtc?.UpdateMetadata(title, artist, trackUrl);
            _nowPlaying = new DiscordRPC.Playback
            {
                Title = title, Artist = artist, Artwork = artwork, TrackURL = trackUrl,
                Playing = _nowPlaying.Playing, Position = _nowPlaying.Position, Duration = _nowPlaying.Duration
            };
            _discordRpc.Update(_nowPlaying);
        });
    }

    private void Bridge_OnPlaybackStateReceived(bool playing, double position, double duration)
    {
        Dispatcher.Invoke(() =>
        {
            if (_isClosing) return;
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
        if (StatusDot == null || StatusText == null || SettingsPanel == null) return;
        var status = e.NewSize.Width >= 600 ? Visibility.Visible : Visibility.Collapsed;
        StatusDot.Visibility = StatusText.Visibility = status;
        SettingsPanel.MaxWidth = Math.Clamp(e.NewSize.Width - 220, 240, 396);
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

    private void BtnSettings_Click(object sender, RoutedEventArgs e)
    {
        SettingsPanel.Visibility = SettingsPanel.Visibility == Visibility.Visible
            ? Visibility.Collapsed
            : Visibility.Visible;
    }

    private void CloseSettings_Click(object sender, RoutedEventArgs e) => SettingsPanel.Visibility = Visibility.Collapsed;

    private void WelcomeOverlay_MouseDown(object sender, MouseButtonEventArgs e)
    {
        // Dismiss if user clicks directly on the dark overlay background outside the card
        if (e.OriginalSource == WelcomeOverlay)
        {
            StartListening_Click(sender, e);
        }
    }

    private void StartListening_Click(object sender, RoutedEventArgs e)
    {
        WelcomeOverlay.Visibility = Visibility.Collapsed;
        UpdateWebViewVisibility();
        if (WebUnavailablePanel.Visibility == Visibility.Visible) RetryWebButton.Focus();
        _settings.WelcomeShown = ChkDontShowWelcome.IsChecked == true;
        _settings.Save();
    }

    private void CloseAllOverlays()
    {
        SettingsPanel.Visibility = Visibility.Collapsed;
        if (WelcomeOverlay.Visibility == Visibility.Visible)
        {
            WelcomeOverlay.Visibility = Visibility.Collapsed;
            UpdateWebViewVisibility();
            if (WebUnavailablePanel.Visibility == Visibility.Visible) RetryWebButton.Focus();
        }
    }

    private async Task OpenPlayerCommandsAsync(bool showIfUnavailable)
    {
        if (_isClosing) return;
        if (_webViewInitialized && WebViewControl.Visibility == Visibility.Visible)
        {
            SettingsPanel.Visibility = Visibility.Collapsed;
            WebViewControl.Focus();
            if (await _bridge.SetPlayerCommandsOpenAsync(true)) return;
        }
        if (!_isClosing && showIfUnavailable)
            MessageBox.Show(this, "Быстрые команды появятся, когда загрузится плеер SoundCloud.",
                "Быстрые команды", MessageBoxButton.OK, MessageBoxImage.Information);
    }

    private async void BtnOpenPlayerCommands_Click(object sender, RoutedEventArgs e) => await OpenPlayerCommandsAsync(true);

    private async void MainWindow_PreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key == Key.Escape)
        {
            e.Handled = true;
            if (_isClosing) return;
            if (WebViewControl.Visibility == Visibility.Visible && await _bridge.SetPlayerCommandsOpenAsync(false)) return;
            if (!_isClosing) CloseAllOverlays();
            return;
        }

        if (e.Key == Key.P && Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift))
        {
            e.Handled = true;
            if (!e.IsRepeat) await OpenPlayerCommandsAsync(false);
            return;
        }

        if (e.Key == Key.Enter && WelcomeOverlay.Visibility == Visibility.Visible)
        {
            StartListening_Click(sender, e);
            e.Handled = true;
            return;
        }

        // Keep the foreground function keys available even when Windows SMTC is unavailable.
        if (e.OriginalSource is not TextBox)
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

        // Global hotkeys matching macOS
        if (Keyboard.Modifiers == ModifierKeys.Alt)
        {
            if (e.Key == Key.Up)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.changeVolume?.(0.05);");
                e.Handled = true;
            }
            else if (e.Key == Key.Down)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.changeVolume?.(-0.05);");
                e.Handled = true;
            }
            else if (e.Key == Key.M)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.toggleMute?.();");
                e.Handled = true;
            }
        }
        else if (Keyboard.Modifiers == ModifierKeys.Control)
        {
            if (e.Key == Key.Left)
            {
                _ = _bridge.ExecuteScriptAsync("(window.__diecloude?.prev || window.__diecloude?.prevTrack)?.();");
                e.Handled = true;
            }
            else if (e.Key == Key.Right)
            {
                _ = _bridge.ExecuteScriptAsync("(window.__diecloude?.next || window.__diecloude?.nextTrack)?.();");
                e.Handled = true;
            }
            else if (e.Key == Key.P)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.togglePlay?.();");
                e.Handled = true;
            }
            else if (e.Key == Key.L)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.toggleLike?.();");
                e.Handled = true;
            }
        }
        else if (Keyboard.Modifiers == (ModifierKeys.Control | ModifierKeys.Shift))
        {
            if (e.Key == Key.Right)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.seekBy?.(10);");
                e.Handled = true;
            }
            else if (e.Key == Key.Left)
            {
                _ = _bridge.ExecuteScriptAsync("window.__diecloude?.seekBy?.(-10);");
                e.Handled = true;
            }
        }
    }
    #endregion
}
