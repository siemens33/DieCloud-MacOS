using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using DieCloud.Models;
using DieCloud.Services;

namespace DieCloud;

public partial class VpnWindow : Window
{
    private readonly SettingsState _settings;
    private readonly XrayService _xrayService;
    public bool AllowClose { get; set; }
    internal bool PlaybackUsesLocalProxy { get; set; }
    public event Action<bool, string>? OnProxyStateChanged;
    internal event Action? OnPlaybackProxyRestoreFailed;

    public VpnWindow(SettingsState settings, XrayService xrayService)
    {
        _settings = settings;
        _xrayService = xrayService;

        InitializeComponent();
        Loaded += VpnWindow_Loaded;

        PreviewKeyDown += (s, e) =>
        {
            if (e.Key == Key.Escape)
            {
                Hide();
                e.Handled = true;
            }
        };
    }

    protected override void OnClosing(System.ComponentModel.CancelEventArgs e)
    {
        if (!AllowClose)
        {
            e.Cancel = true;
            Hide();
            return;
        }
        base.OnClosing(e);
    }

    private void VpnWindow_Loaded(object sender, RoutedEventArgs e)
    {
        TxtSubscription.Text = _settings.VpnSubscriptionKey;
        ChkAutoConnect.IsChecked = _settings.VpnAutoConnect;

        RefreshServerList();
        UpdateUiState();
    }

    private void RefreshServerList()
    {
        var selectedUri = (LstServers.SelectedItem as VPNServer)?.RawURI ?? _settings.SelectedVpnServerUri;
        LstServers.ItemsSource = null;
        LstServers.ItemsSource = _settings.VpnServers;
        if (!string.IsNullOrEmpty(selectedUri))
            LstServers.SelectedItem = _settings.VpnServers.FirstOrDefault(s => s.RawURI == selectedUri);
    }

    private void UpdateUiState()
    {
        bool running = _xrayService.IsRunning && _settings.VPNEnabled;
        if (running)
        {
            StatusDot.SetResourceReference(System.Windows.Controls.TextBlock.ForegroundProperty, "AccentColorBrush");
            TxtStatus.Text = string.IsNullOrEmpty(_xrayService.CurrentServerName)
                ? "VPN подключён"
                : $"Подключено: {_xrayService.CurrentServerName}";
            BtnToggleConnect.Content = "Отключить";

        }
        else
        {
            StatusDot.SetResourceReference(System.Windows.Controls.TextBlock.ForegroundProperty, "TextSecondaryBrush");
            TxtStatus.Text = "VPN выключен";
            BtnToggleConnect.Content = "Подключить";

        }
    }

    private async void BtnRefreshKey_Click(object sender, RoutedEventArgs e)
    {
        var key = TxtSubscription.Text.Trim();
        if (string.IsNullOrEmpty(key))
        {
            TxtStatus.Text = "Вставьте ссылку подписки или конфигурационный ключ";
            return;
        }

        TxtStatus.Text = "Загрузка и разбор подписки...";
        BtnRefreshKey.IsEnabled = false;

        try
        {
            var rawText = await SubscriptionParser.FetchTextAsync(key);
            var parsed = SubscriptionParser.Parse(rawText);

            if (parsed.Count == 0)
            {
                TxtStatus.Text = "Серверы не найдены. Проверьте формат ключа.";
                return;
            }

            _settings.VpnSubscriptionKey = key;
            _settings.VpnServers = parsed;
            _settings.Save();

            RefreshServerList();
            TxtStatus.Text = $"Загружено {parsed.Count} серверов";

            // Automatically run ping on parsed servers
            _ = PingServersAsync(parsed);
        }
        catch (Exception ex)
        {
            TxtStatus.Text = $"Ошибка: {ex.Message}";
        }
        finally
        {
            BtnRefreshKey.IsEnabled = true;
        }
    }

    private async void BtnPingAll_Click(object sender, RoutedEventArgs e)
    {
        if (_settings.VpnServers.Count == 0) return;
        await PingServersAsync(_settings.VpnServers);
    }

    private async Task PingServersAsync(List<VPNServer> servers)
    {
        BtnPingAll.IsEnabled = false;
        TxtStatus.Text = "Проверка пинга всех серверов...";

        var tasks = servers.Select(s => XrayService.MeasurePingAsync(s, 2500)).ToList();
        await Task.WhenAll(tasks);

        RefreshServerList();
        BtnPingAll.IsEnabled = true;
        UpdateUiState();
    }

    private async void BtnToggleConnect_Click(object sender, RoutedEventArgs e)
    {
        if (_xrayService.IsRunning && _settings.VPNEnabled)
        {
            if (!_xrayService.TryStop())
            {
                TxtStatus.Text = "Не удалось отключить VPN. Попробуйте ещё раз.";
                return;
            }
            _settings.VPNEnabled = false;
            _settings.Save();
            UpdateUiState();

            // Only an explicit disconnect may restore direct playback. If WebView2 was
            // never configured to use the app's listener, there is nothing to restore.
            if (PlaybackUsesLocalProxy && !_xrayService.StartDirectMode())
            {
                TxtStatus.Text = "VPN выключен, но плеер не удалось переподключить. Перезапустите DieCloud.";
                OnPlaybackProxyRestoreFailed?.Invoke();
                return;
            }

            OnProxyStateChanged?.Invoke(false, "");
            return;
        }

        if (LstServers.SelectedItem is not VPNServer server)
        {
            TxtStatus.Text = "Выберите сервер из списка";
            return;
        }

        await ConnectServerAsync(server);
    }

    private async void LstServers_MouseDoubleClick(object sender, MouseButtonEventArgs e)
    {
        if (LstServers.SelectedItem is VPNServer server)
        {
            await ConnectServerAsync(server);
        }
    }

    private async Task ConnectServerAsync(VPNServer server)
    {
        TxtStatus.Text = $"Подключение к {server.Name}...";
        BtnToggleConnect.IsEnabled = false;

        try
        {
            // Ensure Xray-core binary is available
            bool ready = await _xrayService.EnsureXrayAvailableAsync(msg => Dispatcher.Invoke(() => TxtStatus.Text = msg));
            // The availability check already displayed the package-repair instructions.
            if (!ready) return;

            bool ok = _xrayService.Start(server);
            if (ok)
            {
                _settings.VPNEnabled = true;
                _settings.SelectedVpnServerUri = server.RawURI;
                _settings.VPNConfig = server.RawURI;
                _settings.Save();

                UpdateUiState();
                OnProxyStateChanged?.Invoke(true, server.Name);
            }
            else
            {
                TxtStatus.Text = "Ошибка: Xray не смог подключиться к выбранному серверу";
            }
        }
        finally
        {
            BtnToggleConnect.IsEnabled = true;
        }
    }

    private void AutoConnect_Changed(object sender, RoutedEventArgs e)
    {
        _settings.VpnAutoConnect = ChkAutoConnect.IsChecked == true;
        _settings.Save();
    }

    private void TitleBar_MouseDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ChangedButton == MouseButton.Left)
        {
            if (e.OriginalSource is DependencyObject d && FindVisualParent<System.Windows.Controls.Button>(d) != null) return;
            try { DragMove(); } catch { }
        }
    }

    private static T? FindVisualParent<T>(DependencyObject child) where T : DependencyObject
    {
        var parent = VisualTreeHelper.GetParent(child);
        while (parent != null)
        {
            if (parent is T typed) return typed;
            parent = VisualTreeHelper.GetParent(parent);
        }
        return null;
    }

    private void BtnClose_Click(object sender, RoutedEventArgs e)
    {
        Hide();
    }
}
