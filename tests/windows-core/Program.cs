// Offline executable checks against production model/serializer. No WPF, network, real profile, or credentials.
using System.Text.Json;
using System.Text.Json.Nodes;
using DieCloud.Models;

static void Check(bool condition, string message)
{
    if (!condition) throw new InvalidOperationException(message);
}

var root = Path.Combine(Path.GetTempPath(), "diecloud-settings-" + Guid.NewGuid().ToString("N"));
Directory.CreateDirectory(root);
int passed = 0;
void Run(string name, Action<string> scenario)
{
    string dir = Path.Combine(root, (++passed).ToString());
    Directory.CreateDirectory(dir);
    scenario(Path.Combine(dir, "settings.json"));
    Console.WriteLine("PASS " + name);
}

try
{
    Run("fresh defaults; no write on load; explicit first save", path =>
    {
        path = Path.Combine(Path.GetDirectoryName(path)!, "new-profile", "settings.json");
        var state = SettingsState.LoadFromFile(path);
        Check(!File.Exists(path) && state.Appearance == "system" && state.Theme && !state.WelcomeShown, "fresh defaults");
        state.Save();
        Check(SettingsState.LoadFromFile(path).Volume == 0.8 && File.Exists(path), "fresh persist");
    });

    Run("approved cinematic migration attempts old welcome/marker profiles once, consumes only on success", path =>
    {
        File.WriteAllText(path, """{"WelcomeShown":true,"CinematicShown":true,"Volume":0.41}""");
        var old = SettingsState.LoadFromFile(path);
        Check(old.WelcomeShown && old.CinematicShown && old.ClaimCinematic(false), "upgraded profile must be offered the approved movie");
        var failed = SettingsState.LoadFromFile(path);
        Check(failed.ApprovedCinematicAttempted && !failed.ApprovedCinematicConsumed &&
              failed.WelcomeShown && failed.Volume == 0.41 && !failed.ClaimCinematic(false),
              "failed movie must neither replay automatically nor erase welcome/preferences");
        failed.ConsumeCinematic(); // successful explicit replay or skip
        failed.Save();
        var next = SettingsState.LoadFromFile(path);
        Check(next.ApprovedCinematicConsumed && !next.ClaimCinematic(false) && next.WelcomeShown,
              "successful replay must be consumed without redoing welcome");
    });
    Run("fresh cinematic and reduced motion keep independent welcome", path =>
    {
        var fresh = SettingsState.LoadFromFile(path);
        Check(fresh.ClaimCinematic(false) && !fresh.ApprovedCinematicConsumed && !fresh.WelcomeShown,
              "fresh automatic attempt was prematurely consumed");
        fresh.ApprovedCinematicAttempted = false;
        fresh.Save();
        fresh = SettingsState.LoadFromFile(path);
        Check(!fresh.ClaimCinematic(true), "reduced motion was not honored");
        var next = SettingsState.LoadFromFile(path);
        Check(next.ApprovedCinematicAttempted && next.ApprovedCinematicConsumed && !next.WelcomeShown &&
              !next.ClaimCinematic(false), "motion preference did not consume only movie");
    });

    Run("v5.0 profile and unknown JSON survive; sensitive and unknown fields never enter bridge", path =>
    {
        File.WriteAllText(path, """
        {"Theme":false,"Accent":"blue","Focus":true,"Volume":0.33,"IsMuted":true,"WelcomeShown":true,
         "DiscordClientID":"synthetic-id","VpnSubscriptionKey":"synthetic-marker","SelectedVpnServerUri":"synthetic-uri",
         "VpnServers":[{"Id":"x","Scheme":"test","Name":"Example","Host":"example.invalid","RawURI":"synthetic-uri","FutureOption":{"v":3}}],
         "UnknownFeature":{"array":[42,"keep"],"enabled":true},"futureFlag":false}
        """);
        var state = SettingsState.LoadFromFile(path);
        Check(!state.Theme && state.Appearance == "system" && state.Accent == "blue" && state.VpnServers.Count == 1, "legacy values lost");
        state.Appearance = "dark";
        state.Save();
        state = SettingsState.LoadFromFile(path);
        state.Save();
        using var disk = JsonDocument.Parse(File.ReadAllBytes(path));
        Check(disk.RootElement.GetProperty("UnknownFeature").GetProperty("array")[1].GetString() == "keep", "unknown property lost");
        Check(!disk.RootElement.GetProperty("futureFlag").GetBoolean() &&
              disk.RootElement.GetProperty("VpnServers")[0].GetProperty("FutureOption").GetProperty("v").GetInt32() == 3, "unknown nested field lost");
        Check(state.WelcomeShown && state.IsMuted && state.Volume == 0.33 && state.VpnSubscriptionKey == "synthetic-marker" && state.SelectedVpnServerUri == "synthetic-uri", "known profile properties lost");
        var payload = state.ToBridgeJson();
        using var bridge = JsonDocument.Parse(payload);
        Check(bridge.RootElement.GetProperty("appearance").GetString() == "dark" && !bridge.RootElement.GetProperty("theme").GetBoolean(), "appearance incorrectly tied to white accent");
        Check(!payload.Contains("synthetic-") && !bridge.RootElement.TryGetProperty("UnknownFeature", out _) && !bridge.RootElement.TryGetProperty("VpnServers", out _), "non-bridge field sent to web");
    });

    Run("legacy name casing, shortened bands, out-of-range volume and EQ are normalized", path =>
    {
        File.WriteAllText(path, """{"appearance":" LIGHT ","volume":1.99,"equalizerBands":[-37,4,90],"vpnServers":null}""");
        var state = SettingsState.LoadFromFile(path);
        Check(state.Appearance == "light" && state.Volume == 1 && state.VpnServers.Count == 0, "invalid bound");
        Check(state.EqualizerBands.Length == 10 && state.EqualizerBands.Take(4).SequenceEqual(new double[] {-12, 4, 12, 0}), "band repair");
        Check(SettingsState.NormalizeAppearance("unsupported") == "system", "appearance fallback");
    });

    Run("malformed primary stays byte-identical at load; next save quarantines it exactly once", path =>
    {
        byte[] damaged = [0x7b, 0x22, 0x61, 0x22, 0x3a, 0xff, 0x0a];
        File.WriteAllBytes(path, damaged);
        var state = SettingsState.LoadFromFile(path);
        Check(File.ReadAllBytes(path).SequenceEqual(damaged) && !Directory.EnumerateFiles(Path.GetDirectoryName(path)!, "*.corrupt-*").Any(), "load destroyed evidence");
        state.Focus = true;
        state.Save();
        state.Save();
        var quarantined = Directory.EnumerateFiles(Path.GetDirectoryName(path)!, "settings.json.corrupt-*").Single();
        Check(File.ReadAllBytes(quarantined).SequenceEqual(damaged), "corrupt primary not preserved");
        Check(SettingsState.LoadFromFile(path).Focus, "restored state did not persist");
    });

    Run("last good backup recovered without damaging it on first recovery write", path =>
    {
        File.WriteAllText(path, """{"Volume":0.42,"Focus":true,"Future":"preserve"}""");
        var state = SettingsState.LoadFromFile(path);
        state.Volume = 0.85;
        state.Save();
        byte[] backup = File.ReadAllBytes(path + ".bak");
        File.WriteAllText(path, "null");
        var recovered = SettingsState.LoadFromFile(path);
        Check(recovered.Volume == 0.42 && recovered.Focus && File.ReadAllText(path) == "null", "lost backup");
        recovered.IsMuted = true;
        recovered.Save();
        Check(File.ReadAllBytes(path + ".bak").SequenceEqual(backup), "bad data replaced a healthy backup");
        Check(SettingsState.LoadFromFile(path).IsMuted && File.ReadAllText(Directory.GetFiles(Path.GetDirectoryName(path)!, "*.corrupt-*").Single()) == "null", "recovery failed");
    });

    Run("missing primary recovers previous backup", path =>
    {
        File.WriteAllText(path + ".bak", """{"Appearance":"dark","WelcomeShown":true}""");
        var state = SettingsState.LoadFromFile(path);
        Check(!File.Exists(path) && state.Appearance == "dark" && state.WelcomeShown, "missing primary recovery");
        state.Save();
        Check(SettingsState.LoadFromFile(path).Appearance == "dark", "recover missing primary write");
    });

    Run("genuine v5.0.0 serializer profile keeps protected startup and imports one server", path =>
    {
        // Emitted with SettingsState.Save from tag v5.0.0 (1ffb6f9), using a synthetic marker and .invalid host.
        byte[] fixture = File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "fixtures", "v5.0.0-vpn-profile.json"));
        File.WriteAllBytes(path, fixture);
        var state = SettingsState.LoadFromFile(path);
        Check(state.VpnAutoConnect && !state.VPNEnabled, "old user was sent directly or an old session was assumed live");
        Check(state.VpnServers.Count == 1 && state.VpnServers[0] is { Host: "qa.invalid", Port: 443 }, "old server not imported");
        Check(state.SelectedVpnServerUri == state.VPNConfig && state.SelectedVpnServerUri == state.VpnServers[0].RawURI, "old server selection not restored");
        Check(state.Volume == 0.37 && state.WelcomeShown && state.EqualizerEnabled && state.EqualizerNormalization, "legacy settings changed");
        Check(File.ReadAllBytes(path).SequenceEqual(fixture), "load rewrote the v5.0.0 profile");
        Check(!state.ToBridgeJson().Contains("qa.invalid"), "VPN endpoint leaked to browser settings");
        state.Save();
        state = SettingsState.LoadFromFile(path);
        Check(state.VpnAutoConnect && state.VpnServers.Count == 1 && state.SelectedVpnServerUri == state.VPNConfig, "migration was not durable or duplicated server");
        Check(File.ReadAllBytes(path + ".bak").SequenceEqual(fixture), "old profile not backed up exactly");
    });

    Run("legacy disabled VPN remains disabled but its valid server stays selectable", path =>
    {
        var fixture = Path.Combine(AppContext.BaseDirectory, "fixtures", "v5.0.0-vpn-profile.json");
        var json = JsonNode.Parse(File.ReadAllText(fixture))!.AsObject();
        json["VPNEnabled"] = false;
        json["FutureExtension"] = new JsonArray(2, 4);
        File.WriteAllText(path, json.ToJsonString());
        var state = SettingsState.LoadFromFile(path);
        Check(!state.VpnAutoConnect && !state.VPNEnabled && state.VpnServers.Count == 1, "an opt-out was changed or the saved server was lost");
        state.Save();
        Check(SettingsState.LoadFromFile(path).AdditionalSettings?["FutureExtension"][1].GetInt32() == 4, "unknown key was lost during migration");
    });

    Run("an explicit modern false remains authoritative even if VPN was active last session", path =>
    {
        File.WriteAllText(path, """{"VPNEnabled":true,"vPnAuToCoNnEcT":false,"VPNConfig":"ambiguous legacy value","Unknown":"retained"}""");
        var state = SettingsState.LoadFromFile(path);
        Check(!state.VpnAutoConnect && state.VpnServers.Count == 0, "overrode explicit modern opt-out");
        state.Save();
        Check(SettingsState.LoadFromFile(path).AdditionalSettings?["Unknown"].GetString() == "retained", "unknown key was lost");
    });

    foreach (var (name, legacyConfig) in new (string, string)[]
        { ("unsupported legacy raw JSON", """{"inbounds":[],"outbounds":[]}"""), ("invalid legacy URI", "vless://broken"), ("missing legacy URI", "") })
    {
        Run(name + " stays fail-closed and retains the old value", path =>
        {
            File.WriteAllText(path, new JsonObject { ["VPNEnabled"] = true, ["VPNConfig"] = legacyConfig }.ToJsonString());
            var state = SettingsState.LoadFromFile(path);
            Check(state.VpnAutoConnect && !state.VPNEnabled && state.VpnServers.Count == 0 && state.SelectedVpnServerUri == "",
                "invalid or unsupported VPN fell back to direct startup or was treated as ready");
            state.Save();
            state = SettingsState.LoadFromFile(path);
            Check(state.VpnAutoConnect && state.VPNConfig == legacyConfig && state.SelectedVpnServerUri == "", "unsafe or lossy repaired profile");
            state.VpnAutoConnect = false;
            state.Save();
            Check(!SettingsState.LoadFromFile(path).VpnAutoConnect, "explicit subsequent opt-out was not durable");
        });
    }

    foreach (var (name, profile) in new (string, string)[]
        {
            ("legacy false last", """{"VPNEnabled":true,"vpnenabled":false,"VPNConfig":"ignored","Unrelated":42}"""),
            ("legacy true last", """{"VPNEnabled":false,"vpnenabled":true,"VPNConfig":"ignored","Unrelated":42}"""),
            ("duplicated legacy config", """{"VPNEnabled":true,"VPNConfig":"one","vpnconfig":"two","Unrelated":42}"""),
            ("modern opt-out conflict", """{"VpnAutoConnect":true,"vpnautoconnect":false,"SelectedVpnServerUri":"one","Unrelated":42}"""),
            ("modern selected route conflict", """{"VpnAutoConnect":true,"SelectedVpnServerUri":"one","selectedvpnserveruri":"two","Unrelated":42}"""),
            ("partial legacy VPN missing explicit old choice", """{"VPNConfig":"vless://synthetic-user@qa.invalid:443","Unrelated":42}"""),
            ("nested endpoint key conflict", """{"VpnAutoConnect":true,"SelectedVpnServerUri":"two","VpnServers":[{"Name":"ambiguous","RawURI":"one","RAWURI":"two"},{"Name":"valid","RawURI":"spare"}],"Unrelated":42}""")
        })
    {
        Run(name + " requires explicit route choice without deleting unknown settings", path =>
        {
            File.WriteAllText(path, profile);
            var state = SettingsState.LoadFromFile(path);
            Check(state.VpnAutoConnect && state.SelectedVpnServerUri == "" && !state.VPNEnabled, "ambiguous route was accepted");
            Check(File.ReadAllText(path) == profile, "lost conflicting legacy values at load");
            if (name.StartsWith("nested", StringComparison.Ordinal))
                Check(state.VpnServers.Count == 1 && state.VpnServers[0].RawURI == "spare", "ambiguous endpoint offered or unaffected endpoint lost");
            const string cleanBackup = """{"Theme":false}""";
            File.WriteAllText(path + ".bak", cleanBackup);
            state.Save();
            Check(File.ReadAllText(path + ".bak") == cleanBackup, "replaced unambiguous backup with conflicting profile");
            state.Save();
            var quarantine = Directory.GetFiles(Path.GetDirectoryName(path)!, "settings.json.vpn-conflict-*").Single();
            Check(File.ReadAllText(quarantine) == profile &&
                SettingsState.LoadFromFile(path).AdditionalSettings?["Unrelated"].GetInt32() == 42, "failed to preserve source backup or unknown properties");
        });
    }

    Run("blank partial profile without any server remains direct", path =>
    {
        File.WriteAllText(path, """{"VPNConfig":" ","Focus":true}""");
        var state = SettingsState.LoadFromFile(path);
        Check(!state.VpnAutoConnect && state.VpnServers.Count == 0 && state.Focus, "empty file was treated as protected migration");
    });

    Run("a custom legacy VLESS user ID is retained verbatim", path =>
    {
        const string oldKey = "vless://synthetic-user@qa.invalid:443";
        File.WriteAllText(path, new JsonObject { ["VPNEnabled"] = true, ["VPNConfig"] = oldKey }.ToJsonString());
        var state = SettingsState.LoadFromFile(path);
        Check(state.VpnAutoConnect && state.VpnServers.Single().RawURI == oldKey && state.SelectedVpnServerUri == oldKey,
            "custom legacy ID not imported");
    });

    Run("corrupt enabled legacy profile with explicit-false previous backup does not infer a direct-route opt-in", path =>
    {
        const string broken = """{ "VPNEnabled": true, "VPNConfig": """;
        File.WriteAllText(path, broken);
        File.WriteAllText(path+".bak", """{"VpnAutoConnect":false,"Volume":0.41,"Unknown":"keep"}""");
        var state = SettingsState.LoadFromFile(path);
        Check(state.VpnAutoConnect && state.SelectedVpnServerUri == "" && state.Volume == 0.41, "corruption silently selected a direct route");
        Check(File.ReadAllText(path)==broken, "corrupt primary changed on load");
        state.Save();
        state = SettingsState.LoadFromFile(path);
        Check(state.VpnAutoConnect && state.AdditionalSettings?["Unknown"].GetString()=="keep", "failed to retain fail-closed preference or unknown setting");
    });

    Run("reset design leaves non-design preferences untouched", path =>
    {
        File.WriteAllText(path, """{"Theme":false,"Appearance":"dark","Accent":"blue","Focus":true,"Volume":0.21,"IsMuted":true,"Future":[1,2]}""");
        SettingsState.LoadFromFile(path).ResetDesign();
        var state = SettingsState.LoadFromFile(path);
        Check(state.Theme && state.Appearance == "system" && state.Accent == "mono", "appearance reset");
        Check(state.Focus && state.IsMuted && state.Volume == 0.21 && state.AdditionalSettings?["Future"].GetArrayLength() == 2, "other preferences reset");
    });

    Run("failed serialization leaves the original and cleans temporary files", path =>
    {
        File.WriteAllText(path, """{"Volume":0.64}""");
        byte[] original = File.ReadAllBytes(path);
        var state = SettingsState.LoadFromFile(path);
        state.Volume = double.NaN;  // System.Text.Json rejects non-finite JSON numbers.
        state.Save();
        Check(File.ReadAllBytes(path).SequenceEqual(original), "failed write changed original");
        Check(!Directory.EnumerateFiles(Path.GetDirectoryName(path)!, "*.tmp").Any(), "failed write left a temp file");
    });

    Run("concurrent saves leave only complete JSON and one backup", path =>
    {
        var state = SettingsState.LoadFromFile(path);
        state.Volume = 0.66;
        Parallel.For(0, 12, _ => state.Save());
        Check(SettingsState.LoadFromFile(path).Volume == 0.66, "partial final JSON");
        using var backup = JsonDocument.Parse(File.ReadAllBytes(path + ".bak"));
        Check(backup.RootElement.GetProperty("Volume").GetDouble() == 0.66, "partial backup JSON");
        Check(!Directory.EnumerateFiles(Path.GetDirectoryName(path)!, "*.tmp").Any(), "orphan temp file");
    });

    Run("protected profile uses only its provider's opaque envelope and round-trips", path =>
    {
        var vault = new TestProfileProtection();
        var state = SettingsState.LoadFromFile(path, vault);
        state.VpnSubscriptionKey = "private-example"; state.VpnAutoConnect = true;
        state.SelectedVpnServerUri = "test-endpoint";
        state.VpnServers.Add(new VPNServer { Name = "synthetic", RawURI = "test-endpoint" });
        Check(state.Save(), "failed to save protected profile");
        var disk = File.ReadAllText(path);
        Check(disk.Contains("ProtectedVpnProfile") && !disk.Contains("private-example")
            && !disk.Contains("test-endpoint"), "personal source fields written beside protected envelope");
        var restored = SettingsState.LoadFromFile(path, vault);
        Check(restored.VpnAutoConnect && restored.VpnSubscriptionKey == "private-example"
            && restored.SelectedVpnServerUri == "test-endpoint" && restored.VpnServers.Count == 1, "protected round-trip failed");
        var inaccessible = SettingsState.LoadFromFile(path, new TestProfileProtection());
        Check(inaccessible.VpnAutoConnect && !inaccessible.Save() && File.ReadAllText(path) == disk,
            "inaccessible private profile was overwritten or opted out of protection");
    });

    Console.WriteLine($"{passed} Windows settings checks passed.");
}
finally
{
    Directory.Delete(root, recursive: true);
}

// Test double for the OS provider. Handles are deliberately opaque and never a real credential.
sealed class TestProfileProtection : IProfileProtection
{
    private byte[]? saved;
    public byte[] Protect(byte[] plaintext) { saved = plaintext.ToArray(); return [0x53]; }
    public byte[] Unprotect(byte[] token) => saved != null && token is [0x53]
        ? saved.ToArray() : throw new System.Security.Cryptography.CryptographicException("No test entry");
}
