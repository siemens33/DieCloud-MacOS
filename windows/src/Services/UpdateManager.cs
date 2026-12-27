using System;
using System.Diagnostics;
using System.Net;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;

namespace DieCloud.Services;

public sealed class UpdateManager
{
    private static readonly UpdateVersion? InstalledVersion = GetAppVersion();
    private static readonly HttpClient Client = new() { Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = 4 * 1024 * 1024 };
    public static string CurrentVersion => InstalledVersion?.DisplayVersion ?? "неизвестно";

    private bool _checking;
    private bool _requestedDetails;

    private static UpdateVersion? GetAppVersion()
    {
        var version = typeof(UpdateManager).Assembly.GetName().Version;
        return version == null ? null : new UpdateVersion(version.Major, version.Minor, Math.Max(0, version.Build));
    }

    static UpdateManager()
    {
        Client.DefaultRequestHeaders.UserAgent.ParseAdd("DieCloud-Windows/" + (InstalledVersion?.ToString() ?? "unknown"));
        Client.DefaultRequestHeaders.Accept.ParseAdd("application/vnd.github+json");
        Client.DefaultRequestHeaders.Add("X-GitHub-Api-Version", "2022-11-28");
    }

    public async Task CheckForUpdatesAsync(Window owner, bool silentWhenCurrent, CancellationToken cancellationToken = default)
    {
        bool CanPresent() => !cancellationToken.IsCancellationRequested && owner.IsLoaded;

        if (!CanPresent()) return;
        if (_checking)
        {
            _requestedDetails |= !silentWhenCurrent;
            return;
        }
        if (InstalledVersion is not UpdateVersion current)
        {
            if (!silentWhenCurrent) ShowMessage(owner, "Не удалось проверить обновления", "Не удалось определить версию приложения.");
            return;
        }

        // Use the OS architecture even when an x64 copy is running under ARM64 emulation.
        var architecture = RuntimeInformation.OSArchitecture switch
        {
            Architecture.X64 => UpdateArchitecture.X64,
            Architecture.Arm64 => UpdateArchitecture.Arm64,
            _ => UpdateArchitecture.Unsupported
        };
        if (architecture == UpdateArchitecture.Unsupported)
        {
            if (!silentWhenCurrent) ShowMessage(owner, "Обновлений нет", "Для этой архитектуры нет выпусков DieCloud.");
            return;
        }

        _checking = true;
        _requestedDetails = !silentWhenCurrent;
        try
        {
            using var response = await Client.GetAsync(UpdateReleasePolicy.ApiUrl, cancellationToken);
            if (!CanPresent()) return;
            if (!response.IsSuccessStatusCode)
            {
                if (_requestedDetails)
                {
                    string message = response.StatusCode switch
                    {
                        HttpStatusCode.Forbidden or HttpStatusCode.TooManyRequests =>
                            "GitHub ограничил количество запросов. Попробуй позже.",
                        HttpStatusCode.NotFound => "Релизы в репозитории не найдены.",
                        _ => $"GitHub ответил ошибкой HTTP {(int)response.StatusCode}."
                    };
                    ShowMessage(owner, "Не удалось проверить обновления", message);
                }
                return;
            }

            var json = await response.Content.ReadAsByteArrayAsync(cancellationToken);
            if (!CanPresent()) return;
            var selection = UpdateReleasePolicy.Select(json, current, architecture);
            if (selection.Package is { } package)
            {
                var notes = package.Notes.Trim();
                var message = $"Доступна DieCloud {package.Version.DisplayVersion}. Установлена версия {current.DisplayVersion}.\n\n" +
                              $"Пакет для Windows: {package.AssetName}.\n\n" +
                              (notes.Length == 0 ? "" : Truncate(notes, 600) + "\n\n") +
                              "Скачать в браузере?";
                if (MessageBox.Show(owner, message, "Обновление DieCloud", MessageBoxButton.YesNo,
                    MessageBoxImage.Information, MessageBoxResult.No) == MessageBoxResult.Yes && CanPresent())
                {
                    try
                    {
                        Process.Start(new ProcessStartInfo { FileName = package.Url.AbsoluteUri, UseShellExecute = true });
                    }
                    catch (Exception ex) when (ex is System.ComponentModel.Win32Exception or InvalidOperationException)
                    {
                        ShowMessage(owner, "Не удалось открыть браузер", "Открой страницу релизов DieCloud и скачай указанный пакет.");
                    }
                }
            }
            else if (_requestedDetails)
            {
                var text = selection.Status == UpdateStatus.Current
                    ? $"Установлена актуальная версия {current.DisplayVersion}."
                    : "Нет нового стабильного пакета для этой архитектуры Windows.";
                ShowMessage(owner, "Обновлений нет", text);
            }
        }
        catch (OperationCanceledException) when (cancellationToken.IsCancellationRequested) { }
        catch (Exception ex) when (ex is HttpRequestException or System.Text.Json.JsonException or OperationCanceledException or System.IO.IOException)
        {
            if (CanPresent() && _requestedDetails)
                ShowMessage(owner, "Не удалось проверить обновления", "Проверьте подключение к интернету и повторите попытку позже.");
        }
        finally
        {
            _checking = false;
            _requestedDetails = false;
        }
    }

    private static void ShowMessage(Window owner, string title, string message) =>
        MessageBox.Show(owner, message, title, MessageBoxButton.OK, MessageBoxImage.Information);

    private static string Truncate(string text, int limit) =>
        text.Length <= limit ? text : text[..limit] + "…";
}
