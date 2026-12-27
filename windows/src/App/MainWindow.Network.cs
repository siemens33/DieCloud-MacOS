using System;
using System.Diagnostics;
using System.Linq;
using System.Net.Http;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using DieCloud.Models;
using DieCloud.Services;

namespace DieCloud;

public partial class MainWindow
{
    // All UI and profile mutations occur on the WPF dispatcher. Ping/download/process
    // work is cancellable and bounded; the SoundCloud browser never receives VPN secrets.
    private bool _vpnConnected, _vpnBusy, _requiredRouteLost;
    private string _vpnStatus = "VPN выключен";

    private void UpdateVpnToolbarState(bool connected)
    {
        _vpnConnected = connected;
        _vpnStatus = connected ? "VPN подключён" : "VPN выключен";
        RenderShell();
    }

    private void Xray_UnexpectedExit()
    {
        _ = Dispatcher.InvokeAsync(() =>
        {
            if (_isClosing || _xrayService.IsRunning) return;
            _requiredRouteLost |= _vpnConnected;
            _settings.VPNEnabled = false;
            _vpnConnected = false;
            _vpnStatus = "Локальный прокси остановился.";
            // A WebView created with the loopback proxy is never silently rebuilt as direct.
            if (_isProxyBoundToWebView || _requiredRouteLost)
                ShowWebUnavailable(_vpnStatus + " Проверьте подключение и повторите попытку.", _requiredRouteLost);
            else RenderShell();
        });
    }

    private async Task RetryAsync(bool bypass)
    {
        if (_isClosing || _startingWebView || _vpnBusy || _preparingStartupRoute) return;
        var token = _windowLifetime.Token;
        if (!_startupRouteChosen)
        {
            if (bypass && !_shell.CanBypass) return;
            await OpenStartupSoundCloudAsync(bypass ? StartupRouteChoice.ContinueWithoutVpn :
                StartupRouteChoice.FollowSavedPreference, token);
            return;
        }
        if (_isProxyBoundToWebView && (_requiredRouteLost || !_xrayService.IsRunning))
        {
            _vpnBusy = true;
            RenderShell();
            try
            {
                bool secure = _requiredRouteLost && !bypass;
                if (bypass && !_shell.CanBypass) return;
                var server = _settings.VpnServers.FirstOrDefault(x => x.RawURI == _settings.SelectedVpnServerUri);
                bool ok = secure ? server != null && await _xrayService.StartAsync(server, token)
                                 : await _xrayService.StartDirectModeAsync(token);
                if (token.IsCancellationRequested) return;
                if (!ok)
                {
                    ShowWebUnavailable("Не удалось восстановить маршрут плеера. Проверьте VPN и повторите попытку.", _requiredRouteLost);
                    return;
                }
                _requiredRouteLost = false;
                _settings.VPNEnabled = secure;
                UpdateVpnToolbarState(secure);
            }
            finally { _vpnBusy = false; if (!_isClosing) RenderShell(); }
        }
        if (bypass && _requiredRouteLost) return;
        await OpenSoundCloudAsync(token);
    }

    private async Task RunVpnCommandAsync(ShellCommand command)
    {
        if (_isClosing || !_shell.PanelOpen || _vpnBusy || _preparingStartupRoute || _startingWebView) return;
        var token = _windowLifetime.Token;
        _vpnBusy = true;
        try
        {
            switch (command.Action)
            {
                case "vpnImport":
                    var key = command.Value.GetString()?.Trim();
                    if (string.IsNullOrEmpty(key)) key = _settings.VpnSubscriptionKey;
                    if (key.Length == 0) { _vpnStatus = "Вставьте ключ или ссылку подписки."; return; }
                    if (Encoding.UTF8.GetByteCount(key) > 65536) { _vpnStatus = "Ключ слишком длинный."; return; }
                    _vpnStatus = "Обновление подписки…"; RenderShell();
                    var data = await SubscriptionParser.FetchTextAsync(key, token);
                    var servers = await Task.Run(() => SubscriptionParser.Parse(data), token);
                    if (token.IsCancellationRequested) return;
                    if (servers.Count == 0) { _vpnStatus = "Совместимые серверы не найдены. Проверьте ключ."; return; }
                    bool keepSelection = servers.Any(s => s.RawURI == _settings.SelectedVpnServerUri);
                    if (_vpnConnected && !keepSelection) { _vpnStatus = "Сначала отключите VPN, чтобы сменить подписку."; return; }
                    _settings.VpnSubscriptionKey = key;
                    _settings.VpnServers = servers;
                    if (!keepSelection) _settings.SelectedVpnServerUri = _settings.VPNConfig = "";
                    _vpnStatus = $"Найдено серверов: {servers.Count}";
                    SavePreferences();
                    break;
                case "vpnPing":
                    _vpnStatus = "Проверка задержки…"; RenderShell();
                    // Worker count is fixed even for large subscriptions. Publish the result
                    // once on the dispatcher; no partially mutating settings during a save.
                    var list = _settings.VpnServers.ToArray();
                    var results = new int[list.Length];
                    await Parallel.ForEachAsync(Enumerable.Range(0, list.Length),
                        new ParallelOptions { CancellationToken = token, MaxDegreeOfParallelism = 8 },
                        async (index, ct) => { results[index] = await XrayService.MeasurePingAsync(list[index], ct); });
                    if (token.IsCancellationRequested) return;
                    for (int i = 0; i < list.Length; i++) list[i].PingMS = results[i];
                    _vpnStatus = list.Length == 0 ? "Список серверов пуст." : "Проверка задержки завершена.";
                    break;
                case "vpnConnect":
                    if (command.Index < 0 || command.Index >= _settings.VpnServers.Count || _vpnConnected) return;
                    var server = _settings.VpnServers[command.Index];
                    if (!await _xrayService.EnsureXrayAvailableAsync())
                    { _vpnStatus = "Не найден Xray. Распакуйте пакет DieCloud полностью."; return; }
                    if (_startupRouteChosen && !_isProxyBoundToWebView)
                    {
                        // This browser session was initialized without an available loopback listener.
                        // Don't display a misleading connected indicator while its requests are unproxied.
                        _settings.SelectedVpnServerUri = _settings.VPNConfig = server.RawURI;
                        _vpnStatus = "Для смены маршрута включите автоподключение и перезапустите DieCloud.";
                        SavePreferences(); return;
                    }
                    _vpnStatus = "Подключение…"; RenderShell();
                    bool ok = await _xrayService.StartAsync(server, token);
                    if (token.IsCancellationRequested) return;
                    _settings.VPNEnabled = _vpnConnected = ok;
                    if (!ok)
                    {
                        _vpnStatus = "Не удалось подключиться к выбранному серверу.";
                        if (_requiredRouteLost || _isProxyBoundToWebView && !_xrayService.IsRunning)
                        {
                            _requiredRouteLost = true;
                            ShowWebUnavailable(_vpnStatus + " Выберите сервер или разрешите прямое подключение.", true);
                        }
                        return;
                    }
                    _settings.SelectedVpnServerUri = _settings.VPNConfig = server.RawURI;
                    _requiredRouteLost = false;
                    _vpnStatus = "VPN подключён";
                    SavePreferences();
                    if (!_startupRouteChosen)
                        await OpenStartupSoundCloudAsync(StartupRouteChoice.AlreadyConnectedVpn, token);
                    else await RefreshPlayerRouteAsync(token);
                    break;
                case "vpnDisconnect":
                    if (!_vpnConnected || !_isProxyBoundToWebView) return;
                    _vpnStatus = "Отключение…"; RenderShell();
                    bool direct = await _xrayService.StartDirectModeAsync(token);
                    if (token.IsCancellationRequested) return;
                    if (!direct)
                    {
                        _vpnStatus = "Не удалось переключить маршрут. Повторите попытку.";
                        // We cannot identify which route is alive after a failed switch.
                        _settings.VPNEnabled = _vpnConnected = false;
                        _requiredRouteLost = true;
                        ShowWebUnavailable(_vpnStatus, true); return;
                    }
                    _requiredRouteLost = false;
                    _settings.VPNEnabled = _vpnConnected = false;
                    _vpnStatus = "VPN выключен";
                    SavePreferences();
                    await RefreshPlayerRouteAsync(token);
                    break;
            }
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        catch (HttpRequestException) { _vpnStatus = "Не удалось загрузить подписку. Проверьте ссылку и сеть."; }
        catch (Exception ex)
        {
            Debug.WriteLine($"VPN action failed ({ex.GetType().Name}).");
            _vpnStatus = "Не удалось выполнить действие. Проверьте настройки и повторите попытку.";
        }
        finally { _vpnBusy = false; if (!_isClosing) RenderShell(); }
    }

    private async Task RefreshPlayerRouteAsync(CancellationToken token)
    {
        if (_webViewInitialized && _shell.Error == null && _bridge.HasTrustedPlayerDocument)
            WebViewControl.CoreWebView2?.Reload();
        else await OpenSoundCloudAsync(token);
    }
}
