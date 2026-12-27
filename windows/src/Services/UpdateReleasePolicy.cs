using System;
using System.Globalization;
using System.Text.Json;

namespace DieCloud.Services;

internal readonly record struct UpdateVersion(int Major, int Minor, int Patch) : IComparable<UpdateVersion>
{
    public static bool TryParse(string? raw, out UpdateVersion version)
    {
        version = default;
        if (string.IsNullOrEmpty(raw)) return false;
        var parts = (raw[0] is 'v' or 'V' ? raw[1..] : raw).Split('.');
        if (parts.Length is < 2 or > 3 ||
            !TryComponent(parts[0], out int major) || !TryComponent(parts[1], out int minor))
            return false;
        int patch = 0;
        if (parts.Length == 3 && !TryComponent(parts[2], out patch)) return false;

        version = new UpdateVersion(major, minor, patch);
        return true;
    }

    private static bool TryComponent(string text, out int value)
    {
        value = 0;
        if (text.Length == 0 || (text.Length > 1 && text[0] == '0')) return false;
        foreach (char digit in text)
            if (digit is < '0' or > '9') return false;
        return int.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out value);
    }

    public int CompareTo(UpdateVersion other)
    {
        int major = Major.CompareTo(other.Major);
        if (major != 0) return major;
        int minor = Minor.CompareTo(other.Minor);
        return minor != 0 ? minor : Patch.CompareTo(other.Patch);
    }

    public override string ToString() => FormattableString.Invariant($"{Major}.{Minor}.{Patch}");
    public string DisplayVersion => ToString();
}

internal enum UpdateArchitecture { Unsupported, X64, Arm64 }
internal enum UpdateStatus { Available, Current, Unavailable }

internal sealed record UpdatePackage(UpdateVersion Version, string AssetName, Uri Url, string Notes, long AssetBytes, Uri? ManifestUrl);
internal readonly record struct UpdateSelection(UpdateStatus Status, UpdatePackage? Package = null);

internal static class UpdateReleasePolicy
{
    private const string Repository = "siemens33/DieCloud-MacOS";
    public const string ApiUrl = "https://api.github.com/repos/" + Repository + "/releases?per_page=30";
    private static string[] PackageNames(UpdateArchitecture architecture, UpdateVersion version)
    {
        string? cpu = architecture switch
        {
            UpdateArchitecture.X64 => "x64",
            UpdateArchitecture.Arm64 => "arm64",
            _ => null
        };
        if (cpu == null) return [];
        return [
            $"DieCloud-{version}-Setup-{cpu}.exe", $"DieCloud-Windows-Setup-win-{cpu}.exe",
            $"DieCloud-{version}-windows-{cpu}.zip", $"DieCloud-Windows-Portable-win-{cpu}.zip"
        ];
    }

    public static UpdateSelection Select(ReadOnlyMemory<byte> json, UpdateVersion current, UpdateArchitecture architecture)
    {
        using var response = JsonDocument.Parse(json);
        if (response.RootElement.ValueKind != JsonValueKind.Array)
            throw new JsonException("GitHub release response is not an array.");

        UpdatePackage? best = null;
        bool hasNewerStableRelease = false;

        foreach (var release in response.RootElement.EnumerateArray())
        {
            if (release.ValueKind != JsonValueKind.Object ||
                !IsFalse(release, "draft") || !IsFalse(release, "prerelease") ||
                GetString(release, "tag_name") is not string tag ||
                !UpdateVersion.TryParse(tag, out var version)) continue;

            if (version.CompareTo(current) > 0) hasNewerStableRelease = true;
            if (best != null && version.CompareTo(best.Version) <= 0) continue;
            if (!release.TryGetProperty("assets", out var assets) || assets.ValueKind != JsonValueKind.Array)
                continue;

            foreach (string name in PackageNames(architecture, version))
            {
                string url = $"https://github.com/{Repository}/releases/download/{tag}/{name}";
                long? bytes = FindAssetSize(assets, name, url);
                if (bytes is long assetBytes)
                {
                    string manifestAddress = $"https://github.com/{Repository}/releases/download/{tag}/SHA256SUMS.txt";
                    long? manifestBytes = FindAssetSize(assets, "SHA256SUMS.txt", manifestAddress);
                    Uri? manifest = manifestBytes is > 0 and <= UpdateDownloadPolicy.ManifestLimit ? new Uri(manifestAddress) : null;
                    best = new UpdatePackage(version, name, new Uri(url), GetString(release, "body") ?? "", assetBytes, manifest);
                    break;
                }
            }
        }

        if (best != null && best.Version.CompareTo(current) > 0)
            return new UpdateSelection(UpdateStatus.Available, best);
        return new UpdateSelection(best == null || hasNewerStableRelease ? UpdateStatus.Unavailable : UpdateStatus.Current);
    }

    private static long? FindAssetSize(JsonElement assets, string name, string address)
    {
        long? result = null;
        foreach (var asset in assets.EnumerateArray())
        {
            if (asset.ValueKind == JsonValueKind.Object &&
                GetString(asset, "name") == name && GetString(asset, "state") == "uploaded" &&
                GetString(asset, "browser_download_url") == address &&
                asset.TryGetProperty("size", out var size) && size.ValueKind == JsonValueKind.Number &&
                size.TryGetInt64(out long bytes) && bytes > 0)
            {
                if (result != null) return null; // Reject ambiguous duplicate assets.
                result = bytes;
            }
        }
        return result;
    }

    private static bool IsFalse(JsonElement value, string key) =>
        value.TryGetProperty(key, out var property) && property.ValueKind == JsonValueKind.False;

    private static string? GetString(JsonElement value, string key) =>
        value.TryGetProperty(key, out var property) && property.ValueKind == JsonValueKind.String
            ? property.GetString() : null;
}
