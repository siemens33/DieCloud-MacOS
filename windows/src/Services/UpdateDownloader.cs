using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;

namespace DieCloud.Services;

internal readonly record struct DownloadProgress(string Stage, long Received = 0, long Total = 0);
internal sealed record VerifiedUpdate(string Directory, string Path, string Checksum, long Bytes);

/// <summary>Downloads only the selected, validated release package; never invokes an installer.</summary>
internal sealed class UpdateDownloader
{
    private static readonly HttpClient Client = MakeClient();
    private readonly HttpClient _client;

    internal UpdateDownloader(HttpClient? client = null) => _client = client ?? Client;

    private static HttpClient MakeClient()
    {
        var handler = new HttpClientHandler
        {
            AllowAutoRedirect = false,
            AutomaticDecompression = DecompressionMethods.None,
            UseCookies = false,
            UseDefaultCredentials = false,
            Credentials = null,
            PreAuthenticate = false
        };
        var client = new HttpClient(handler) { Timeout = Timeout.InfiniteTimeSpan };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("DieCloud-Windows-Update/" + UpdateManagerVersion());
        return client;
    }

    private static string UpdateManagerVersion() =>
        typeof(UpdateDownloader).Assembly.GetName().Version?.ToString(3) ?? "unknown";

    internal static bool CanDownload(UpdatePackage package) =>
        package.ManifestUrl is { } manifest && UpdateDownloadPolicy.AllowedUrl(manifest) &&
        UpdateDownloadPolicy.AllowedUrl(package.Url) && UpdateDownloadPolicy.AssetSizeIsValid(package.AssetBytes) &&
        SafeAssetName(package.AssetName) && ExactReleaseUris(package, manifest);

    private static bool ExactReleaseUris(UpdatePackage package, Uri manifest)
    {
        const string prefix = "https://github.com/siemens33/DieCloud-MacOS/releases/download/";
        string url = package.Url.AbsoluteUri;
        string suffix = "/" + package.AssetName;
        if (!url.StartsWith(prefix, StringComparison.Ordinal) || !url.EndsWith(suffix, StringComparison.Ordinal) ||
            url.Length <= prefix.Length + suffix.Length) return false;
        string tag = url[prefix.Length..^suffix.Length];
        return UpdateVersion.TryParse(tag, out var version) && version == package.Version &&
            manifest.AbsoluteUri == prefix + tag + "/SHA256SUMS.txt";
    }

    private static bool SafeAssetName(string name) =>
        name.StartsWith("DieCloud-", StringComparison.Ordinal) &&
        name.IndexOfAny(System.IO.Path.GetInvalidFileNameChars()) < 0 &&
        !name.Contains('/') && !name.Contains('\\') && !name.Contains(':') &&
        (name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".zip", StringComparison.OrdinalIgnoreCase));

    internal async Task<VerifiedUpdate> DownloadAsync(UpdatePackage package, IProgress<DownloadProgress>? progress,
        CancellationToken cancellationToken)
    {
        if (!CanDownload(package)) throw new InvalidDataException("Пакет или файл контрольных сумм отсутствует либо недопустим.");
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        limit.CancelAfter(TimeSpan.FromMinutes(30));
        var token = limit.Token;
        DirectoryInfo? directory = null;
        bool completed = false;
        try
        {
            progress?.Report(new("Проверяем контрольные суммы…"));
            byte[] manifest = await ReadManifestAsync(package.ManifestUrl!, token).ConfigureAwait(false);
            string? expected = UpdateDownloadPolicy.Checksum(manifest, package.AssetName);
            if (expected is null) throw new InvalidDataException("В файле SHA256SUMS.txt нет однозначной контрольной суммы этого пакета.");
            byte[] expectedHash = Convert.FromHexString(expected);

            token.ThrowIfCancellationRequested();
            directory = System.IO.Directory.CreateTempSubdirectory("DieCloud-update-");
            string partial = System.IO.Path.Combine(directory.FullName, package.AssetName + ".part");
            string verified = System.IO.Path.Combine(directory.FullName, package.AssetName);
            progress?.Report(new("Скачиваем обновление…", 0, package.AssetBytes));

            using (var response = await OpenAsync(package.Url, token).ConfigureAwait(false))
            {
                if (response.Content.Headers.ContentLength is long length && length != package.AssetBytes)
                    throw new InvalidDataException("Размер файла не совпадает с опубликованным релизом.");
                using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
                await using var input = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
                await using (var output = new FileStream(partial, FileMode.CreateNew, FileAccess.Write, FileShare.None,
                    131072, FileOptions.Asynchronous | FileOptions.SequentialScan))
                {
                    byte[] buffer = new byte[131072];
                    long received = 0;
                    var clock = Stopwatch.StartNew();
                    long lastReport = -1000;
                    while (true)
                    {
                        int n = await input.ReadAsync(buffer.AsMemory(), token).ConfigureAwait(false);
                        if (n == 0) break;
                        received += n;
                        if (received > package.AssetBytes) throw new InvalidDataException("Полученный файл больше опубликованного.");
                        hash.AppendData(buffer, 0, n);
                        await output.WriteAsync(buffer.AsMemory(0, n), token).ConfigureAwait(false);
                        if (clock.ElapsedMilliseconds - lastReport >= 150)
                        {
                            lastReport = clock.ElapsedMilliseconds;
                            progress?.Report(new("Скачиваем обновление…", received, package.AssetBytes));
                        }
                    }
                    if (received != package.AssetBytes) throw new InvalidDataException("Пакет скачан не полностью.");
                    await output.FlushAsync(token).ConfigureAwait(false);
                    progress?.Report(new("Проверяем целостность пакета…", received, package.AssetBytes));
                    if (!CryptographicOperations.FixedTimeEquals(hash.GetHashAndReset(), expectedHash))
                        throw new InvalidDataException("Контрольная сумма SHA-256 не совпадает. Запуск запрещён.");
                }
            }

            token.ThrowIfCancellationRequested();
            File.Move(partial, verified, overwrite: false);
            // Preserve Windows Internet-zone metadata so normal SmartScreen and
            // installer trust prompts still apply to this downloaded executable.
            if (OperatingSystem.IsWindows())
                await File.WriteAllTextAsync(verified + ":Zone.Identifier",
                    "[ZoneTransfer]\r\nZoneId=3\r\nHostUrl=" + package.Url.AbsoluteUri + "\r\n", token).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
            var result = new VerifiedUpdate(directory.FullName, verified, expected, package.AssetBytes);
            completed = true;
            return result;
        }
        finally
        {
            if (!completed && directory is not null) RemoveDirectory(directory.FullName);
        }
    }

    private async Task<byte[]> ReadManifestAsync(Uri uri, CancellationToken token)
    {
        using var response = await OpenAsync(uri, token).ConfigureAwait(false);
        if (response.Content.Headers.ContentLength is long length && (length <= 0 || length > UpdateDownloadPolicy.ManifestLimit))
            throw new InvalidDataException("Некорректный размер SHA256SUMS.txt.");
        await using var stream = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
        using var output = new MemoryStream();
        byte[] buffer = new byte[8192];
        while (true)
        {
            int read = await stream.ReadAsync(buffer.AsMemory(), token).ConfigureAwait(false);
            if (read == 0) break;
            if (output.Length + read > UpdateDownloadPolicy.ManifestLimit)
                throw new InvalidDataException("SHA256SUMS.txt превышает допустимый размер.");
            output.Write(buffer, 0, read);
        }
        return output.ToArray();
    }

    private async Task<HttpResponseMessage> OpenAsync(Uri uri, CancellationToken token)
    {
        for (int redirects = 0; redirects <= 5; redirects++)
        {
            if (!UpdateDownloadPolicy.AllowedUrl(uri)) throw new InvalidDataException("Неразрешённый адрес скачивания.");
            using var request = new HttpRequestMessage(HttpMethod.Get, uri);
            var response = await _client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, token).ConfigureAwait(false);
            if (response.StatusCode is HttpStatusCode.MovedPermanently or HttpStatusCode.Redirect or HttpStatusCode.SeeOther
                or HttpStatusCode.TemporaryRedirect or HttpStatusCode.PermanentRedirect)
            {
                Uri? location = response.Headers.Location;
                response.Dispose();
                if (location == null || !Uri.TryCreate(uri, location, out Uri? next) || !UpdateDownloadPolicy.AllowedUrl(next))
                    throw new InvalidDataException("GitHub перенаправил скачивание на недопустимый адрес.");
                uri = next;
                continue;
            }

            if (response.StatusCode == HttpStatusCode.OK && !response.Content.Headers.ContentEncoding.AnyNonIdentity())
                return response;
            response.Dispose();
            throw new HttpRequestException("GitHub не предоставил полный файл обновления.");
        }
        throw new InvalidDataException("Слишком много перенаправлений при скачивании.");
    }

    // Re-check the file while holding a read lock before a user's explicit launch.
    // The returned handle excludes writers until the installer has been opened.
    internal static async Task<FileStream> OpenVerifiedAsync(VerifiedUpdate update, CancellationToken token)
    {
        var stream = new FileStream(update.Path, FileMode.Open, FileAccess.Read, FileShare.Read,
            131072, FileOptions.Asynchronous | FileOptions.SequentialScan);
        try
        {
            if (stream.Length != update.Bytes ||
                !CryptographicOperations.FixedTimeEquals(await SHA256.HashDataAsync(stream, token).ConfigureAwait(false),
                    Convert.FromHexString(update.Checksum)))
                throw new InvalidDataException("Проверенный файл был изменён. Скачайте обновление заново.");
            return stream;
        }
        catch
        {
            await stream.DisposeAsync().ConfigureAwait(false);
            throw;
        }
    }

    internal static void Remove(VerifiedUpdate update) => RemoveDirectory(update.Directory);

    private static void RemoveDirectory(string path)
    {
        try { System.IO.Directory.Delete(path, recursive: true); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }
}

internal static class DownloadEncodingExtensions
{
    internal static bool AnyNonIdentity(this System.Collections.Generic.ICollection<string> encodings)
    {
        foreach (string encoding in encodings)
            if (!encoding.Equals("identity", StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }
}
