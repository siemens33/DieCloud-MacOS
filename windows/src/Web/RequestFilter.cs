using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace DieCloud.Web;

/// <summary>Translate the shared network list into narrow WebView2 filters once per process.</summary>
internal sealed class RequestFilter
{
    internal static readonly RequestFilter Shared = new();
    private readonly Dictionary<string, List<string>> _hosts = new(StringComparer.OrdinalIgnoreCase);
    internal IEnumerable<string> Patterns => _hosts.SelectMany(group =>
        group.Value.Select(path => $"*{group.Key}*{path}" + (path == "" ? "" : "*")));

    private RequestFilter()
    {
        using var stream = typeof(RequestFilter).Assembly.GetManifestResourceStream("DieCloud.resources.adblock-rules.json")
            ?? throw new InvalidDataException("Список фильтров DieCloud отсутствует.");
        using var doc = JsonDocument.Parse(stream);
        foreach (var rule in doc.RootElement.EnumerateArray())
        {
            if (rule.GetProperty("action").GetProperty("type").GetString() != "block") continue;
            var filter = rule.GetProperty("trigger").GetProperty("url-filter").GetString() ?? "";
            var parts = filter.Split(".*", StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length is < 1 or > 2) throw new InvalidDataException("Неизвестный формат фильтра DieCloud.");
            var host = parts[0].Replace(@"\.", ".");
            if (!_hosts.TryGetValue(host, out var paths)) _hosts[host] = paths = new();
            paths.Add(parts.Length == 1 ? "" : parts[1]);
        }
        // Keep the two legacy Windows filters and the existing audio-ad exclusion.
        _hosts.TryAdd("google-analytics.com", [""]);
        _hosts.TryAdd("ads.soundcloud.com", [""]);
        _hosts["soundcloud.com"].Add("/audio-ads");
    }

    internal bool Blocks(string url, bool asset)
    {
        if (!Uri.TryCreate(url, UriKind.Absolute, out var uri) || uri.Scheme is not ("http" or "https")) return false;
        // Never block a legitimate URL merely because its query contains the name of an ad network.
        var host = uri.Host.TrimEnd('.');
        while (true)
        {
            if (_hosts.TryGetValue(host, out var paths))
            {
                if (paths.Contains("")) return true;
                if (!asset || uri.Host == "api-v2.soundcloud.com" && uri.AbsolutePath.StartsWith("/media", StringComparison.OrdinalIgnoreCase))
                    return false;
                return paths.Any(path => uri.AbsolutePath.Contains(path, StringComparison.OrdinalIgnoreCase));
            }
            int dot = host.IndexOf('.');
            if (dot == -1) return false;
            host = host[(dot + 1)..];
        }
    }
}
