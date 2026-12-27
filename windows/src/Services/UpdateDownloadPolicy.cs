using System;
using System.Collections.Generic;
using System.Text;
using System.Text.RegularExpressions;

namespace DieCloud.Services;

/// <summary>Strict policy for the SHA-256 manifest emitted by scripts/release_assets.py.</summary>
internal static class UpdateDownloadPolicy
{
    internal const int ManifestLimit = 65_536;
    internal const long AssetLimit = 1_073_741_824;
    internal static bool AssetSizeIsValid(long size) => size > 0 && size <= AssetLimit;

    internal static string? Checksum(byte[] data, string assetName)
    {
        if (data.Length is 0 or > ManifestLimit) return null;
        foreach (byte value in data) if (value > 127) return null;
        string[] lines = Encoding.ASCII.GetString(data).Split('\n');
        var records = new Dictionary<string, string>(StringComparer.Ordinal);
        for (int i = 0; i < lines.Length; i++)
        {
            if (i == lines.Length - 1 && lines[i].Length == 0) break;
            string line = lines[i].EndsWith('\r') ? lines[i][..^1] : lines[i];
            var match = Regex.Match(line, @"\A([0-9A-Fa-f]{64})  ([A-Za-z0-9_.-]{1,160})\z",
                RegexOptions.CultureInvariant);
            if (!match.Success) return null;
            string name = match.Groups[2].Value;
            if (name is "." or ".." || !records.TryAdd(name, match.Groups[1].Value.ToLowerInvariant())) return null;
        }
        return records.TryGetValue(assetName, out var checksum) ? checksum : null;
    }

    // Initial request is separately bound to the exact selected repository/tag/asset.
    // These are normal release CDN redirect destinations, not arbitrary URLs.
    internal static bool AllowedUrl(Uri url)
    {
        if (!url.IsAbsoluteUri || url.Scheme != Uri.UriSchemeHttps || url.Port != 443 ||
            url.UserInfo.Length != 0 || url.Fragment.Length != 0) return false;
        // Reject even empty credentials before a host.
        if (!url.OriginalString.StartsWith("https://", StringComparison.OrdinalIgnoreCase) || url.OriginalString.Contains('\\')) return false;
        var authorityEnd = url.OriginalString.IndexOfAny(new[] {'/', '?', '#'}, url.Scheme.Length + 3);
        if (authorityEnd < 0) authorityEnd = url.OriginalString.Length;
        if (url.OriginalString.AsSpan(url.Scheme.Length + 3, authorityEnd - url.Scheme.Length - 3).Contains('@')) return false;
        return url.IdnHost.ToLowerInvariant() is "github.com" or "release-assets.githubusercontent.com" or "objects.githubusercontent.com";
    }
}
