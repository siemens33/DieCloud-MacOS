using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;

namespace DieCloud.Models;

// The embedded document has its own channel. None of these commands are available to the player.
internal readonly record struct ShellCommand(string Action, string? Key = null, JsonElement Value = default, int Index = -1, string? Reason = null)
{
    internal static ShellCommand? Parse(string json, bool toolbar)
    {
        if (json.Length is 0 or > 131072) return null;
        try
        {
            using var doc = JsonDocument.Parse(json, new JsonDocumentOptions { MaxDepth = 4 });
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("action", out var prop)
                || prop.ValueKind != JsonValueKind.String || prop.GetString() is not string action) return null;
            var fields = new HashSet<string>();
            foreach (var field in root.EnumerateObject())
                if (!fields.Add(field.Name) || fields.Count > 3) return null;
            if (action == "ready" && fields.Count == 1) return new(action);
            if (toolbar)
                return fields.Count == 1 && action is "back" or "forward" or "home" or "reload"
                    or "toggleAdBlock" or "settings" or "vpn" or "drag" or "maximize" ? new(action) : null;

            if (action == "set" && fields.Count == 3 && root.TryGetProperty("key", out var key)
                && key.ValueKind == JsonValueKind.String && root.TryGetProperty("value", out var setting))
                return new(action, key.GetString(), setting.Clone());
            if (action == "vpnImport" && fields.Count == 2 && root.TryGetProperty("value", out var input)
                && input.ValueKind == JsonValueKind.String && input.GetString()!.Length <= 65536)
                return new(action, Value: input.Clone());
            if (action == "vpnConnect" && fields.Count == 2 && root.TryGetProperty("index", out var index)
                && index.ValueKind == JsonValueKind.Number && index.TryGetInt32(out int n) && n >= 0)
                return new(action, Index: n);
            if (action == "cinematicDone" && fields.Count == 2 && root.TryGetProperty("reason", out var reason)
                && reason.ValueKind == JsonValueKind.String && reason.GetString() is "ended" or "skip" or "reducedMotion" or "unavailable")
                return new(action, Reason: reason.GetString());
            return fields.Count == 1 && action is "close" or "resetDesign" or "updates" or "welcomeDone" or "cinematicMedia" or "cinematicReplay"
                or "retry" or "bypass" or "vpn" or "vpnPing" or "vpnDisconnect"
                ? new(action) : null;
        }
        catch (JsonException) { return null; }
    }

    internal bool TryApply(SettingsState settings)
    {
        if (Action != "set") return false;
        if (Value.ValueKind == JsonValueKind.String)
        {
            var text = Value.GetString()!;
            switch (Key)
            {
                case "appearance" when text is "light" or "dark" or "system":
                    settings.Appearance = text; return true;
                case "accent" when text is "mono" or "blue" or "amber" or "system":
                    settings.Accent = text; return true;
                default: return false;
            }
        }
        if (Key == "equalizerBands" && Value.ValueKind == JsonValueKind.Array
            && Value.GetArrayLength() == SettingsState.EqualizerFrequencies.Length)
        {
            var bands = new double[Value.GetArrayLength()];
            int i = 0;
            foreach (var item in Value.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Number || !item.TryGetDouble(out var gain)
                    || !double.IsFinite(gain) || Math.Abs(gain) > 12) return false;
                bands[i++] = gain;
            }
            settings.EqualizerBands = bands;
            return true;
        }
        if (Value.ValueKind is not (JsonValueKind.True or JsonValueKind.False)) return false;
        bool enabled = Value.GetBoolean();
        switch (Key)
        {
            case "modernDesign": settings.ModernDesign = enabled; break;
            case "theme": settings.Theme = enabled; break;
            case "roundedCards": settings.RoundedCards = enabled; break;
            case "artworkHover": settings.ArtworkHover = enabled; break;
            case "focus": settings.Focus = enabled; break;
            case "adBlock": settings.AdBlock = enabled; break;
            case "discordRPC": settings.DiscordRPC = enabled; break;
            case "equalizerEnabled": settings.EqualizerEnabled = enabled; break;
            case "equalizerNormalization": settings.EqualizerNormalization = enabled; break;
            case "vpnAutoConnect": settings.VpnAutoConnect = enabled; break;
            default: return false;
        }
        return true;
    }
}

// One body surface alternates between the welcome, connection error and side panel.
// Opening the VPN panel during a protected startup never dismisses the underlying hold.
internal sealed class ShellState
{
    internal bool Welcome { get; set; }
    internal bool Cinematic { get; set; }
    private bool _cinematicMediaSent;
    private string? _cinematicReturnPanel;
    internal int CinematicGeneration { get; private set; }
    internal bool CinematicMuted { get; private set; }
    internal bool BeginCinematic(bool replay = false, bool muted = false)
    {
        if (Cinematic || (replay && (!PanelOpen || Welcome))) return false;
        Cinematic = true;
        CinematicGeneration++;
        CinematicMuted = muted;
        _cinematicMediaSent = false;
        _cinematicReturnPanel = replay ? "settings" : null;
        Panel = null;
        return true;
    }
    internal bool ClaimCinematicMedia()
    {
        if (Body != "cinematic" || _cinematicMediaSent) return false;
        _cinematicMediaSent = true;
        return true;
    }
    internal bool CompleteCinematic()
    {
        if (!Cinematic) return false;
        Cinematic = false;
        CinematicMuted = false;
        Panel = _cinematicReturnPanel;
        _cinematicReturnPanel = null;
        return true;
    }
    internal string? Error { get; private set; }
    internal bool CanBypass { get; private set; }
    internal bool PanelOpen => Panel != null;
    internal string? Panel { get; private set; }
    internal string? Body => Cinematic ? "cinematic" : Panel ?? (Welcome ? "welcome" : Error != null ? "error" : null);
    internal bool HidePlayer => Cinematic || Welcome || Error != null;

    internal void ShowError(string reason, bool waitingForVpn)
    {
        Error = reason;
        CanBypass = waitingForVpn;
    }

    internal void ClearError()
    {
        Error = null;
        CanBypass = false;
    }

    internal bool ShowPanel(bool vpn)
    {
        if (Welcome || Cinematic) return false;
        Panel = vpn ? "vpn" : "settings";
        return true;
    }

    internal void ClosePanel() => Panel = null;

    internal static double PanelWidth(double width) => Math.Clamp(width * 0.30 + 84, 304, 420);

    internal static object VpnSnapshot(SettingsState settings, bool connected, bool busy, string status, bool showServers)
    {
        // A profile may contain credentials, addresses, subscription URLs and arbitrary extension
        // fields. Only presentation values from this allowlist can enter the local document.
        return new
        {
            connected, busy, autoConnect = settings.VpnAutoConnect,
            hasKey = !string.IsNullOrWhiteSpace(settings.VpnSubscriptionKey),
            status,
            selected = string.IsNullOrEmpty(settings.SelectedVpnServerUri) ? -1
                : settings.VpnServers.FindIndex(server => server.RawURI == settings.SelectedVpnServerUri),
            servers = showServers ? settings.VpnServers.Select((server, index) => new
            {
                name = Label(server, index),
                scheme = server.Scheme is "vless" or "vmess" or "socks" or "trojan" ? server.Scheme : "",
                ping = server.PingMS
            }).ToArray() : []
        };
    }

    private static string Label(VPNServer server, int index)
    {
        var label = server.Name.Trim();
        if (label.Length == 0 || label.Contains("://", StringComparison.Ordinal)
            || label.Contains('@') || label == server.RawURI
            || server.Host.Length > 0 && label.Contains(server.Host, StringComparison.OrdinalIgnoreCase))
            return $"Сервер {index + 1}";
        return label.Length <= 128 ? label : label[..128];
    }
}
