using System;
using System.Text.Json;

namespace DieCloud.Web;

// Player messages are deliberately one-way. No setting, network or filesystem operation is exposed here.
internal readonly record struct PlayerMessage(string Type, string Title = "", string Artist = "", string Artwork = "",
    string Track = "", bool Flag = false, double Value = 0, double Duration = 0)
{
    internal static bool IsPlayer(string? source) =>
        Uri.TryCreate(source, UriKind.Absolute, out var uri)
        && uri.Scheme == Uri.UriSchemeHttps && uri.IsDefaultPort && string.IsNullOrEmpty(uri.UserInfo)
        && uri.Host is "soundcloud.com" or "www.soundcloud.com" or "m.soundcloud.com";

    internal static bool AllowNavigation(string? source) =>
        Uri.TryCreate(source, UriKind.Absolute, out var uri) && uri.Scheme is "http" or "https" or "about" or "blob";

    internal static PlayerMessage? Parse(string json)
    {
        if (json.Length is 0 or > 32768) return null;
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 4 });
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("type", out var kind)
                || kind.ValueKind != JsonValueKind.String || kind.GetString() is not string type) return null;

            var body = root.TryGetProperty("payload", out var data) ? data : root;
            if (body.ValueKind != JsonValueKind.Object) return null;
            switch (type)
            {
                case "meta":
                    var title = Text(body, "title", 512);
                    if (title.Length == 0) return null;
                    var artwork = Text(body, "artwork", 2048);
                    var track = Text(body, "trackURL", 2048);
                    if (!Uri.TryCreate(artwork, UriKind.Absolute, out var uri) || uri.Scheme != "https"
                        || !uri.IsDefaultPort || uri.UserInfo.Length != 0 || !uri.Host.EndsWith(".sndcdn.com", StringComparison.Ordinal))
                        artwork = "";
                    return new(type, title, Text(body, "artist", 512), artwork, IsPlayer(track) ? track : "");
                case "state":
                    if (!Number(body, "position", 31536000, out var position)
                        || !Number(body, "duration", 31536000, out var duration)
                        || !FlagValue(body, "playing", out var playing)) return null;
                    return new(type, Flag: playing, Value: duration > 0 ? Math.Min(position, duration) : position, Duration: duration);
                case "volume":
                    if (!Number(body, "volume", 1, out var volume) || !FlagValue(body, "muted", out var muted)) return null;
                    return new(type, Flag: muted, Value: volume);
                case "escape" or "playerMissing" or "playerFound": return new(type);
                default: return null;
            }
        }
        catch (JsonException) { return null; }
    }

    private static string Text(JsonElement body, string key, int limit) =>
        body.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String
            && value.GetString() is string text && text.Length <= limit ? text.Trim() : "";

    private static bool FlagValue(JsonElement body, string key, out bool flag)
    {
        flag = false;
        if (!body.TryGetProperty(key, out var value) || value.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) return false;
        flag = value.GetBoolean();
        return true;
    }

    private static bool Number(JsonElement body, string key, double limit, out double result)
    {
        result = 0;
        return body.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Number
            && value.TryGetDouble(out result) && result >= 0 && result <= limit;
    }
}
