using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Threading;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using DieCloud.Services;

namespace DieCloud;

/// <summary>The update offer is a small native modal, separate from the player and WebView.</summary>
public partial class UpdateOfferWindow : Window
{
    private readonly UpdatePackage _package;
    private readonly CancellationToken _lifetime;
    private readonly UpdateDownloader _downloader = new();
    private CancellationTokenRegistration _lifetimeRegistration;
    private CancellationTokenSource? _operation;
    private VerifiedUpdate? _verified;
    private bool _closeWhenDone, _launched;
    private bool CanFetch => UpdateDownloader.CanDownload(_package);
    private bool IsInstaller => _package.AssetName.EndsWith(".exe", StringComparison.OrdinalIgnoreCase);

    internal UpdateOfferWindow(Window owner, UpdateVersion current, UpdatePackage package, CancellationToken lifetime)
    {
        _package = package;
        _lifetime = lifetime;
        InitializeComponent();
        Owner = owner;
        CurrentVersionText.Text = current.DisplayVersion;
        NewVersionText.Text = package.Version.DisplayVersion;
        AutomationProperties.SetName(CurrentVersionText, "Установленная версия " + CurrentVersionText.Text);
        AutomationProperties.SetName(NewVersionText, "Новая версия " + NewVersionText.Text);
        NotesText.Text = UpdateOfferPresentation.Notes(package.Notes);
        PackageText.Text = package.AssetName + " · " + UpdateOfferPresentation.FormatBytes(package.AssetBytes);
        ApplyIdleButtons();
        StatusText.Text = CanFetch
            ? "Скачивание из GitHub с проверкой SHA-256. Установка только после вашего подтверждения."
            : "Для этого пакета нет допустимой контрольной суммы или размера. Безопасное скачивание недоступно.";
        // Allow the notes region to shrink on small/high-DPI displays.
        Height = Math.Max(MinHeight, Math.Min(Height, SystemParameters.WorkArea.Height - 28));
        Width = Math.Max(MinWidth, Math.Min(Width, SystemParameters.WorkArea.Width - 28));

        TrySetIcon();
        SourceInitialized += (_, _) => ApplyFrameAppearance();
        Loaded += (_, _) => LaterButton.Focus(); // Safe initial choice, never download on an accidental Enter.
        PreviewKeyDown += OnPreviewKeyDown;
        Closing += OnClosing;
        Closed += (_, _) => {
            _lifetimeRegistration.Dispose();
            if (!_launched && _verified != null) UpdateDownloader.Remove(_verified);
        };
        _lifetimeRegistration = lifetime.Register(() => {
            if (!Dispatcher.HasShutdownStarted)
                try { Dispatcher.BeginInvoke(DispatcherPriority.Normal, new Action(Close)); }
                catch (InvalidOperationException) { }
        });
    }

    private void TrySetIcon()
    {
        try
        {
            var resource = Application.GetResourceStream(new Uri("pack://application:,,,/resources/DieCloudIcon.ico"));
            if (resource is null) return;
            using var stream = resource.Stream;
            var decoder = new IconBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
            BitmapFrame? largest = null;
            foreach (var frame in decoder.Frames)
                if (largest == null || frame.PixelWidth > largest.PixelWidth) largest = frame;
            if (largest != null) { AppIcon.Source = largest; Icon = largest; }
        }
        catch (Exception ex) when (ex is IOException or NotSupportedException or InvalidOperationException or ArgumentException) { }
    }

    private void ApplyFrameAppearance()
    {
        try
        {
            bool dark = !SystemParameters.HighContrast &&
                TryFindResource("WindowBackgroundBrush") is SolidColorBrush brush &&
                brush.Color.R + brush.Color.G + brush.Color.B < 384;
            int value = dark ? 1 : 0;
            DwmSetWindowAttribute(new WindowInteropHelper(this).Handle, 20, ref value, sizeof(int));
        }
        catch (DllNotFoundException) { }
        catch (EntryPointNotFoundException) { }
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    private void OnPreviewKeyDown(object sender, KeyEventArgs e)
    {
        if (e.Key != Key.Escape || e.IsRepeat) return;
        e.Handled = true;
        CancelOrClose();
    }

    private void OnClosing(object? sender, CancelEventArgs e)
    {
        if (_operation != null)
        {
            e.Cancel = true;
            _closeWhenDone = true;
            _operation.Cancel();
            StatusText.Text = "Отменяем операцию…";
        }
    }

    private void Later_Click(object sender, RoutedEventArgs e) => CancelOrClose();

    private void CancelOrClose()
    {
        if (_operation == null) { Close(); return; }
        _operation.Cancel();
        StatusText.Text = "Отменяем операцию…";
        LaterButton.IsEnabled = false;
    }

    private void ApplyIdleButtons()
    {
        Progress.Visibility = _verified == null ? Visibility.Collapsed : Visibility.Visible;
        Progress.IsIndeterminate = false;
        Progress.Value = _verified == null ? 0 : 1;
        LaterButton.IsEnabled = true;
        LaterButton.Content = "Позже";
        LaterButton.IsDefault = true;
        PrimaryButton.IsEnabled = CanFetch;
        PrimaryButton.Content = _verified == null ? "Скачать обновление"
            : IsInstaller ? "Открыть установщик" : "Показать ZIP";
    }

    private void SetBusy()
    {
        PrimaryButton.IsEnabled = false;
        LaterButton.IsEnabled = true;
        LaterButton.Content = "Отменить";
        LaterButton.IsDefault = false;
        Progress.Visibility = Visibility.Visible;
        Progress.IsIndeterminate = true;
        Progress.Value = 0;
        LaterButton.Focus();
    }

    private void PresentProgress(DownloadProgress progress)
    {
        if (progress.Total <= 0)
        {
            Progress.IsIndeterminate = true;
            StatusText.Text = progress.Stage;
        }
        else
        {
            Progress.IsIndeterminate = false;
            Progress.Value = Math.Clamp((double)progress.Received / progress.Total, 0, 1);
            StatusText.Text = $"{progress.Stage} {UpdateOfferPresentation.FormatBytes(progress.Received)} / " +
                UpdateOfferPresentation.FormatBytes(progress.Total);
        }
    }

    private async void Primary_Click(object sender, RoutedEventArgs e)
    {
        if (_operation != null || _lifetime.IsCancellationRequested || !CanFetch) return;
        using var operation = CancellationTokenSource.CreateLinkedTokenSource(_lifetime);
        _operation = operation;
        SetBusy();
        try
        {
            if (_verified is { } verified)
            {
                StatusText.Text = "Повторно проверяем файл перед открытием…";
                await using var readLock = await UpdateDownloader.OpenVerifiedAsync(verified, operation.Token);
                operation.Token.ThrowIfCancellationRequested();
                if (IsInstaller)
                {
                    Process.Start(new ProcessStartInfo { FileName = verified.Path, UseShellExecute = true });
                }
                else
                {
                    // Explorer only reveals the verified ZIP. Do not extract/replace anything.
                    var explorer = new ProcessStartInfo { FileName = "explorer.exe", UseShellExecute = false };
                    explorer.ArgumentList.Add("/select," + verified.Path);
                    Process.Start(explorer);
                }
                _launched = true;
                _closeWhenDone = true;
            }
            else
            {
                StatusText.Text = "Проверяем контрольные суммы…";
                var progress = new Progress<DownloadProgress>(value => {
                    // Ignore late dispatcher callbacks from a previous operation.
                    if (ReferenceEquals(_operation, operation) && !operation.IsCancellationRequested)
                        PresentProgress(value);
                });
                _verified = await _downloader.DownloadAsync(_package, progress, operation.Token);
                operation.Token.ThrowIfCancellationRequested();
                StatusText.Text = IsInstaller
                    ? "SHA-256 совпадает. Можно открыть обычный установщик Windows."
                    : "SHA-256 совпадает. ZIP готов; распакуйте его и обновите приложение самостоятельно.";
            }
        }
        catch (OperationCanceledException)
        {
            StatusText.Text = operation.IsCancellationRequested ? "Операция отменена." : "Истекло время скачивания. Повторите попытку.";
        }
        catch (InvalidDataException ex)
        {
            if (_verified is { } invalid) { UpdateDownloader.Remove(invalid); _verified = null; }
            StatusText.Text = ex.Message;
        }
        catch (Exception ex) when (ex is HttpRequestException or IOException or UnauthorizedAccessException or
                                   CryptographicException or Win32Exception or InvalidOperationException)
        {
            StatusText.Text = _verified != null
                ? "Не удалось открыть проверенный файл. Попробуйте ещё раз."
                : "Не удалось скачать обновление. Проверьте соединение и свободное место.";
        }
        finally
        {
            _operation = null;
            if (_closeWhenDone || _lifetime.IsCancellationRequested) Close();
            else { ApplyIdleButtons(); LaterButton.Focus(); }
        }
    }
}
