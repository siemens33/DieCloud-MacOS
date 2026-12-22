using System;

namespace DieCloud.Services;

/// <summary>Only a public SoundCloud track record for this exact permalink can authorize sharing these URLs.</summary>
internal sealed record DiscordPresenceLinks(string? Track, string? Artwork)
{
    public static DiscordPresenceLinks Minimize(string track, string artwork, bool verifiedPublic)
    {
        if (!verifiedPublic || PublicPermalink(track) is not string permalink) return new(null, null);
        return new(permalink, OfficialArtwork(artwork));
    }

    private static string? PublicPermalink(string raw)
    {
        if (!TryParts(raw, out string host, out string path) || host is not ("soundcloud.com" or "www.soundcloud.com"))
            return null;
        var parts = path[1..].Split('/');
        if (parts.Length != 2) return null;
        string artist = Uri.UnescapeDataString(parts[0]);
        string track = Uri.UnescapeDataString(parts[1]);
        if (!IsSlug(artist) || !IsSlug(track) || artist is "you" or "search" or "discover" or "stream" or "settings" ||
            track is "sets" or "tracks" or "albums" or "likes" or "reposts" or "followers" or "following")
            return null;
        // Slugs contain only unreserved ASCII characters; form a canonical URL.
        return $"https://soundcloud.com/{artist}/{track}";
    }

    private static string? OfficialArtwork(string raw)
    {
        // This exact artwork hostname is documented by SoundCloud's developer API.
        if (!TryParts(raw, out string host, out string path) || host != "i1.sndcdn.com") return null;
        string file = Uri.UnescapeDataString(path[1..]);
        var components = file.Split('.');
        if (components.Length != 2 || !IsSlug(components[0], allowUppercase: true) ||
            components[1].ToLowerInvariant() is not ("jpg" or "jpeg" or "png" or "webp")) return null;
        return $"https://i1.sndcdn.com/{file}";
    }

    private static bool IsSlug(string value, bool allowUppercase = false)
    {
        if (value.Length is < 1 or > 128) return false;
        foreach (char c in value)
            if (!(c is (>= 'a' and <= 'z') or (>= '0' and <= '9') or '-' or '_' ||
                  allowUppercase && c is >= 'A' and <= 'Z')) return false;
        return true;
    }

    // Read the original path before a URL parser could collapse extra segments.
    private static bool TryParts(string value, out string host, out string path)
    {
        host = path = "";
        if (string.IsNullOrEmpty(value) || value.Length > 512 ||
            !value.StartsWith("https://", StringComparison.OrdinalIgnoreCase)) return false;
        foreach (char c in value)
            if (c is < '!' or > '~' or '\\') return false;

        int slash = value.IndexOf('/', 8);
        if (slash < 0) return false;
        host = value[8..slash].ToLowerInvariant();
        if (host.EndsWith(":443", StringComparison.Ordinal)) host = host[..^4];
        string target = value[slash..].Split('#', 2)[0];
        var query = target.Split('?', 2);
        path = query[0];
        if (query.Length == 2)
        {
            foreach (string item in query[1].Split(new[] { '&', ';' }))
            {
                string key = Uri.UnescapeDataString(item.Split('=', 2)[0]).ToLowerInvariant();
                if (key is "secret_token" or "secret-token" or "access_token" or "oauth_token" or "client_secret" or "token" or "signature" ||
                    key.StartsWith("x-amz-", StringComparison.Ordinal)) return false;
            }
        }
        return true;
    }
}
