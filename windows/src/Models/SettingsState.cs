using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;
using System.Text.Json.Serialization;
using DieCloud.Services;

namespace DieCloud.Models;

public sealed class SettingsState
{
    public const string DefaultDiscordClientID = "1305221998971486258";
    public static readonly int[] EqualizerFrequencies = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];

    public static readonly Dictionary<string, double[]> EqualizerPresets = new()
    {
        ["flat"] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0],
        ["bassBoost"] = [6, 5, 4, 3, 1, 0, 0, 0, 1, 2],
        ["electronic"] = [4, 3, 2, 0, -1, 2, 4, 3, 4, 5],
        ["rock"] = [4, 2, 1, -1, -2, 1, 3, 4, 4, 3],
        ["vocal"] = [-2, -1, 0, 2, 4, 4, 3, 1, 0, -1],
        ["acoustic"] = [2, 2, 1, 2, 3, 2, 1, 2, 3, 3]
    };

    public bool ModernDesign { get; set; } = true;
    // Historical “Theme” means white accent, not application appearance.
    public bool Theme { get; set; } = true;
    public string Appearance { get; set; } = "system";
    public bool RoundedCards { get; set; } = true;
    public bool ArtworkHover { get; set; } = true;
    public bool Focus { get; set; } = false;
    public bool AdBlock { get; set; } = true;
    public bool DiscordRPC { get; set; } = false;
    public string DiscordClientID { get; set; } = DefaultDiscordClientID;
    public string Accent { get; set; } = "mono"; // mono, amber, blue, system
    [JsonIgnore]
    internal string? SystemAccentHex { get; set; } // Runtime value; never persisted.
    public double Volume { get; set; } = 0.8;
    public bool IsMuted { get; set; } = false;
    public bool EqualizerEnabled { get; set; } = false;
    public bool EqualizerNormalization { get; set; } = false;
    public double[] EqualizerBands { get; set; } = new double[10];
    public bool WelcomeShown { get; set; } = false;

    // VPN Properties matching macOS
    public bool VPNEnabled { get; set; } = false;
    public string VPNConfig { get; set; } = "";
    public string VpnSubscriptionKey { get; set; } = "";
    public string SelectedVpnServerUri { get; set; } = "";
    public bool VpnAutoConnect { get; set; } = false;
    public List<VPNServer> VpnServers { get; set; } = new();

    [JsonIgnore]
    public string EffectiveDiscordClientID
    {
        get
        {
            var trimmed = (DiscordClientID ?? "").Trim();
            return string.IsNullOrEmpty(trimmed) ? DefaultDiscordClientID : trimmed;
        }
    }

    private static readonly string SettingsDirectory = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "DieCloud");
    private static readonly string SettingsFilePath = Path.Combine(SettingsDirectory, "settings.json");

    // Keep fields introduced by newer builds in the user's file, never in the web bridge.
    [JsonExtensionData]
    public Dictionary<string, JsonElement>? AdditionalSettings { get; set; }

    private static readonly JsonSerializerOptions FileOptions = new()
    {
        WriteIndented = true,
        PropertyNameCaseInsensitive = true
    };
    private static readonly object FileLock = new();
    private string _filePath = SettingsFilePath;
    private bool _preserveCorruptOnWrite;
    private bool _preserveAmbiguousRouteOnWrite;
    private bool _writesBlocked;

    private enum ReadResult { Valid, Missing, Invalid, Inaccessible }
    private enum VpnProfile { Current, LegacyDirect, LegacyProtected, RequiresChoice }

    public static SettingsState Load() => LoadFromFile(SettingsFilePath);

    // Used by the app and by migration tests with an isolated profile directory.
    internal static SettingsState LoadFromFile(string path)
    {
        lock (FileLock)
        {
            var primary = Read(path, out var state, out var vpnProfile, out var primaryRouteConflict);
            var backup = primary == ReadResult.Valid
                ? ReadResult.Missing
                : Read(path + ".bak", out state, out vpnProfile, out _);

            state ??= new SettingsState();
            state._filePath = Path.GetFullPath(path);
            state._preserveCorruptOnWrite = primary == ReadResult.Invalid;
            state._preserveAmbiguousRouteOnWrite = primaryRouteConflict;
            state._writesBlocked = primary == ReadResult.Inaccessible;
            state.Normalize();
            // The previous good profile may predate an opt-in to VPN. If the current one is
            // corrupt/unreadable, or both the primary is missing and backup unusable, let the user
            // choose rather than inferring permission to connect directly from default settings.
            if (primary is ReadResult.Invalid or ReadResult.Inaccessible
                || backup is ReadResult.Invalid or ReadResult.Inaccessible)
                vpnProfile = VpnProfile.RequiresChoice;
            state.MigrateVpnProfile(vpnProfile);
            // Never modify a damaged or inaccessible original just because the app was opened.
            return state;
        }
    }

    private static ReadResult Read(string path, out SettingsState? state, out VpnProfile vpnProfile, out bool routeConflict)
    {
        state = null;
        vpnProfile = VpnProfile.Current;
        routeConflict = false;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
            using var json = JsonDocument.Parse(stream);
            if (json.RootElement.ValueKind != JsonValueKind.Object) return ReadResult.Invalid;
            state = json.RootElement.Deserialize<SettingsState>(FileOptions);
            var unsafeRoutes = FindAmbiguousServerUris(json.RootElement);
            // Do not offer a server whose persisted endpoint depended on duplicate-key ordering.
            state?.VpnServers?.RemoveAll(s => s != null && unsafeRoutes.Contains(s.RawURI ?? ""));
            vpnProfile = InspectVpnProfile(json.RootElement, unsafeRoutes.Count > 0);
            routeConflict = vpnProfile == VpnProfile.RequiresChoice || unsafeRoutes.Count > 0;
            return state is null ? ReadResult.Invalid : ReadResult.Valid;
        }
        catch (FileNotFoundException) { return ReadResult.Missing; }
        catch (DirectoryNotFoundException) { return ReadResult.Missing; }
        catch (JsonException) { return ReadResult.Invalid; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException)
        {
            // The profile can contain private endpoint data. Never log payloads or keys.
            System.Diagnostics.Debug.WriteLine($"Cannot read settings ({ex.GetType().Name}).");
            return ReadResult.Inaccessible;
        }
    }

    private static HashSet<string> FindAmbiguousServerUris(JsonElement profile)
    {
        var unsafeRoutes = new HashSet<string>(StringComparer.Ordinal);
        foreach (var list in profile.EnumerateObject())
        {
            if (!list.Name.Equals(nameof(VpnServers), StringComparison.OrdinalIgnoreCase)
                || list.Value.ValueKind != JsonValueKind.Array)
                continue;
            foreach (var item in list.Value.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                string? first = null;
                int occurrences = 0;
                foreach (var field in item.EnumerateObject())
                {
                    if (!field.Name.Equals(nameof(VPNServer.RawURI), StringComparison.OrdinalIgnoreCase)) continue;
                    var value = field.Value.ValueKind == JsonValueKind.String ? field.Value.GetString() : "";
                    if (++occurrences == 1) first = value;
                    else
                    {
                        if (first != null) unsafeRoutes.Add(first);
                        if (value != null) unsafeRoutes.Add(value);
                    }
                }
            }
        }
        return unsafeRoutes;
    }

    private static VpnProfile InspectVpnProfile(JsonElement profile, bool hasAmbiguousServerUris)
    {
        int auto = 0, legacy = 0, config = 0, selected = 0, servers = 0;
        bool hasLegacyConfig = false;
        var autoValue = JsonValueKind.Undefined;
        var legacyValue = JsonValueKind.Undefined;
        foreach (var property in profile.EnumerateObject())
        {
            // The serializer reads these keys case-insensitively. Apply the same rule to the
            // migration, but don't let duplicate route keys silently select the last occurrence.
            if (property.Name.Equals(nameof(VpnAutoConnect), StringComparison.OrdinalIgnoreCase))
            {
                auto++;
                autoValue = property.Value.ValueKind;
            }
            else if (property.Name.Equals(nameof(VPNEnabled), StringComparison.OrdinalIgnoreCase))
            {
                legacy++;
                legacyValue = property.Value.ValueKind;
            }
            else if (property.Name.Equals(nameof(VPNConfig), StringComparison.OrdinalIgnoreCase))
            {
                config++;
                hasLegacyConfig |= property.Value.ValueKind == JsonValueKind.String
                    && !string.IsNullOrWhiteSpace(property.Value.GetString());
            }
            else if (property.Name.Equals(nameof(SelectedVpnServerUri), StringComparison.OrdinalIgnoreCase)) selected++;
            else if (property.Name.Equals(nameof(VpnServers), StringComparison.OrdinalIgnoreCase)) servers++;
        }
        // A single, explicit modern opt-out remains authoritative, even after a manual VPN session.
        if (auto == 1 && autoValue == JsonValueKind.False) return VpnProfile.Current;
        if (auto > 1 || selected > 1 || servers > 1 || hasAmbiguousServerUris
            || (auto == 0 && (config > 1 || legacy > 1 || (legacy == 0 && hasLegacyConfig))))
            return VpnProfile.RequiresChoice;
        if (auto == 1) return VpnProfile.Current;
        if (legacy == 0 && config == 0) return VpnProfile.Current;
        return legacyValue == JsonValueKind.True ? VpnProfile.LegacyProtected : VpnProfile.LegacyDirect;
    }

    private void MigrateVpnProfile(VpnProfile profile)
    {
        if (profile == VpnProfile.Current) return;
        VPNEnabled = false; // Runtime state only; the old session does not survive closing the app.
        VpnAutoConnect = profile is VpnProfile.LegacyProtected or VpnProfile.RequiresChoice;
        if (profile == VpnProfile.RequiresChoice)
        {
            SelectedVpnServerUri = "";
            return;
        }
        if (string.IsNullOrWhiteSpace(SelectedVpnServerUri) && VpnServers.Count == 0
            && SubscriptionParser.ParseLegacyVlessServer(VPNConfig) is { } legacyServer)
        {
            VpnServers.Add(legacyServer);
            SelectedVpnServerUri = legacyServer.RawURI;
        }
        // Old arbitrary raw JSON stays in VPNConfig, but is never launched as-is. The normal
        // VPN-selection screen handles protected profiles without a usable selected server.
    }

    public static string NormalizeAppearance(string? value) => value?.Trim().ToLowerInvariant() switch
    {
        "light" => "light",
        "dark" => "dark",
        _ => "system"
    };

    internal static string NormalizeAccent(string? value) => value?.Trim().ToLowerInvariant() switch
    {
        "amber" => "amber",
        "blue" => "blue",
        "system" => "system",
        _ => "mono"
    };

    private static string? ValidateAccentHex(string? value)
    {
        if (value is not { Length: 7 } || value[0] != '#') return null;
        for (int i = 1; i < value.Length; i++)
            if (!Uri.IsHexDigit(value[i])) return null;
        return value;
    }

    private void Normalize()
    {
        Appearance = NormalizeAppearance(Appearance);
        Volume = double.IsFinite(Volume) ? Math.Clamp(Volume, 0, 1) : 0.8;
        var normalizedBands = new double[EqualizerFrequencies.Length];
        if (EqualizerBands != null)
        {
            for (var i = 0; i < Math.Min(EqualizerBands.Length, normalizedBands.Length); i++)
            {
                var gain = EqualizerBands[i];
                normalizedBands[i] = double.IsFinite(gain) ? Math.Clamp(gain, -12, 12) : 0;
            }
        }
        EqualizerBands = normalizedBands;
        VpnServers ??= new();
        VpnServers.RemoveAll(s => s == null);
        foreach (var server in VpnServers)
        {
            server.Name ??= "";
            server.Scheme ??= "";
            server.Host ??= "";
            server.RawURI ??= "";
        }
        DiscordClientID ??= DefaultDiscordClientID;
        Accent = NormalizeAccent(Accent);
        VPNConfig ??= "";
        VpnSubscriptionKey ??= "";
        SelectedVpnServerUri ??= "";
    }

    public void Save()
    {
        lock (FileLock)
        {
            if (_writesBlocked) return;
            string? temporary = null;
            try
            {
                var directory = Path.GetDirectoryName(_filePath)!;
                Directory.CreateDirectory(directory);
                temporary = Path.Combine(directory, ".settings-" + Guid.NewGuid().ToString("N") + ".tmp");
                using (var stream = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    JsonSerializer.Serialize(stream, this, FileOptions);
                    stream.Flush(flushToDisk: true);
                }
                if (File.Exists(_filePath))
                {
                    // Preserve exact damaged/ambiguous bytes separately so later saves do not
                    // rotate the only copy away, and do not replace the last known unambiguous backup.
                    var previous = _preserveCorruptOnWrite
                        ? _filePath + ".corrupt-" + Guid.NewGuid().ToString("N")
                        : _preserveAmbiguousRouteOnWrite
                            ? _filePath + ".vpn-conflict-" + Guid.NewGuid().ToString("N")
                            : _filePath + ".bak";
                    File.Replace(temporary, _filePath, previous);
                }
                else
                {
                    File.Move(temporary, _filePath);
                }
                _preserveCorruptOnWrite = false;
                _preserveAmbiguousRouteOnWrite = false;
                temporary = null;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException or JsonException or ArgumentException)
            {
                System.Diagnostics.Debug.WriteLine($"Cannot save settings ({ex.GetType().Name}).");
            }
            finally
            {
                if (temporary != null)
                {
                    try { File.Delete(temporary); }
                    catch (IOException) { }
                    catch (UnauthorizedAccessException) { }
                }
            }
        }
    }

    public void ResetDesign()
    {
        ModernDesign = true;
        Theme = true;
        Appearance = "system";
        RoundedCards = true;
        ArtworkHover = true;
        Accent = "mono";
        Save();
    }

    public string ToBridgeJson()
    {
        var accent = NormalizeAccent(Accent);
        var dict = new Dictionary<string, object?>
        {
            ["modernDesign"] = ModernDesign,
            ["theme"] = Theme,
            ["appearance"] = NormalizeAppearance(Appearance),
            ["roundedCards"] = RoundedCards,
            ["artworkHover"] = ArtworkHover,
            ["focus"] = Focus,
            ["adBlock"] = AdBlock,
            ["discordRPC"] = DiscordRPC,
            ["accent"] = accent,
            // Explicit null clears the previous system color in the shared JS bridge.
            ["accentHex"] = accent == "system" ? ValidateAccentHex(SystemAccentHex) : null,
            ["volume"] = Math.Clamp(Volume, 0.0, 1.0),
            ["isMuted"] = IsMuted,
            ["equalizerEnabled"] = EqualizerEnabled,
            ["equalizerBands"] = EqualizerBands,
            ["equalizerNormalization"] = EqualizerNormalization
        };
        return JsonSerializer.Serialize(dict);
    }
}
