using System.Text.Json;
using DieCloud.Models;

void Check(bool value, string message)
{
    if (!value) throw new InvalidOperationException(message);
}
void Held(StartupHarness app) => Check(app.OpenCount == 0 && app.UpdaterCount == 0 && app.Xray.DirectCount == 0 && app.HoldCount >= 1 && !app.ToolbarReportsConnected, "expected fail-closed");
void Protected(StartupHarness app) => Check(app.OpenCount == 1 && app.Xray.DirectCount == 0 && app.IsUsingProxy && app.DirectListenerFlag && app.ToolbarReportsConnected, "expected protected startup");

var app = new StartupHarness(autoConnect:true, savedServer:false);
await app.Follow();
Held(app);
Check(app.Xray.CheckCount == 0, "unexpected helper call without saved server");
Console.WriteLine("PASS missing saved VPN server holds playback");

app = new StartupHarness(autoConnect:true);
app.Xray.Ready = false;
await app.Follow();
Held(app);
Check(app.Xray.StartCount == 0, "started unavailable helper");
Console.WriteLine("PASS unavailable helper holds playback");

app = new StartupHarness(autoConnect:true);
await app.Follow();
Held(app);
Check(app.Xray.StartCount == 1, "saved server attempt was skipped");
await app.Follow();
Held(app);
Check(app.HoldCount == 2 && app.Xray.StartCount == 2, "failed retry not held");
Console.WriteLine("PASS failed VPN and ordinary retry never open direct");

app = new StartupHarness(autoConnect:true);
app.Xray.StartThrows = true;
await app.Follow();
Held(app);
Console.WriteLine("PASS helper exception holds playback");

app = new StartupHarness(autoConnect:true);
await app.Follow();
Held(app);
app.Xray.StartSucceeds = true;
await app.Follow();
Protected(app);
Check(app.Xray.StartCount == 2 && app.UpdaterCount == 1, "did not use successful retry");
await app.Follow();
Protected(app);
Console.WriteLine("PASS successful protected retry opens playback only once");

app = new StartupHarness(autoConnect:true);
await app.Follow();
Held(app);
await app.ContinueWithout();
Check(app.OpenCount == 1 && app.Xray.DirectCount == 1 && app.AutoConnectSaved && !app.ToolbarReportsConnected, "explicit direct fallback not scoped to launch");
Console.WriteLine("PASS explicit direct choice preserves saved auto-connect");

app = new StartupHarness(autoConnect:true, savedServer:false);
await app.Follow();
Held(app);
await app.ConnectedManually();
Protected(app);
Check(app.Xray.StartCount == 0, "did not reuse intentionally connected VPN");
Console.WriteLine("PASS manual alternate VPN resumes through existing proxy");

app = new StartupHarness(autoConnect:false);
await app.Follow();
Check(app.HoldCount == 0 && app.OpenCount == 1 && app.Xray.DirectCount == 1, "default route unexpectedly blocked");
Console.WriteLine("PASS disabling VPN autoconnect retains baseline startup");

app = new StartupHarness(autoConnect:true);
using var cancellation = new CancellationTokenSource();
app.Xray.WhenChecking = cancellation.Cancel;
await app.Follow(cancellation.Token);
Check(app.OpenCount == 0 && app.Xray.StartCount == 0 && app.Xray.DirectCount == 0 && app.UpdaterCount == 0, "cancelled startup made progress");
Console.WriteLine("PASS cancelled protected startup opens nothing");

var oldProfile = Path.GetTempFileName();
try
{
    File.WriteAllText(oldProfile, """{"VPNEnabled":true,"VPNConfig":"vless://00000000-0000-0000-0000-000000000001@qa.invalid:443#Legacy-QA"}""");
    app = new StartupHarness(SettingsState.LoadFromFile(oldProfile));
    app.Xray.StartSucceeds = true;
    await app.Follow();
    Protected(app);
    Check(app.Xray.StartCount == 1, "migration skipped the saved server");
    Console.WriteLine("PASS migrated v5.0.0 profile opens playback only through its saved VPN");

    File.WriteAllText(oldProfile, """{"VPNEnabled":true,"VPNConfig":"unsupported"}""");
    app = new StartupHarness(SettingsState.LoadFromFile(oldProfile));
    await app.Follow();
    Held(app);
    await app.ContinueWithout();
    Check(app.OpenCount == 1 && app.Xray.DirectCount == 1 && app.AutoConnectSaved,
        "migration allowed unapproved direct startup or changed protected opt-in");
    Console.WriteLine("PASS unusable v5.0.0 VPN holds playback until explicit one-time direct choice");

    File.WriteAllText(oldProfile, """{"VPNConfig":"vless://synthetic-user@qa.invalid:443"}""");
    app = new StartupHarness(SettingsState.LoadFromFile(oldProfile));
    await app.Follow();
    Held(app);
    Console.WriteLine("PASS partial legacy profile never implies permission to open directly");

    File.WriteAllText(oldProfile, """{"VpnAutoConnect":true,"SelectedVpnServerUri":"second","VpnServers":[{"RawURI":"first","rawURI":"second"}]}""");
    app = new StartupHarness(SettingsState.LoadFromFile(oldProfile));
    await app.Follow();
    Held(app);
    Check(app.Xray.StartCount == 0, "nested duplicate endpoint became a protected startup target");
    Console.WriteLine("PASS ambiguous selected endpoint neither reconnects nor goes direct");

    File.WriteAllText(oldProfile, """{"VPNEnabled":true,"VpnAutoConnect":false,"VPNConfig":"unchanged"}""");
    app = new StartupHarness(SettingsState.LoadFromFile(oldProfile));
    await app.Follow();
    Check(app.HoldCount == 0 && app.OpenCount == 1 && app.Xray.DirectCount == 1 && !app.AutoConnectSaved,
        "migration overrode explicit modern opt-out");
    Console.WriteLine("PASS explicit current opt-out is not overridden by legacy runtime flag");
}
finally { File.Delete(oldProfile); }

var state = new SettingsState { Appearance = "light", Accent = " SYSTEM ", SystemAccentHex = "#aB17F0" };
using (var payload = JsonDocument.Parse(state.ToBridgeJson()))
{
    Check(payload.RootElement.GetProperty("accentHex").GetString() == "#aB17F0"
       && payload.RootElement.GetProperty("appearance").GetString() == "light"
       && payload.RootElement.GetProperty("accent").GetString() == "system", "system accent tied to theme or HEX lost");
}
Check(!JsonSerializer.Serialize(state).Contains("#aB17F0"), "runtime accent leaked to file serializer");
Console.WriteLine("PASS OS accent is independent from appearance and runtime-only");

foreach (string? bad in new[] { null, "#000", "#00000000", "#⊘0AF72", "#abc-01", "red" })
{
    state.SystemAccentHex = bad;
    using var payload = JsonDocument.Parse(state.ToBridgeJson());
    Check(payload.RootElement.GetProperty("accentHex").ValueKind == JsonValueKind.Null, "invalid color crossed bridge");
}
Console.WriteLine("PASS invalid or unavailable system color clears prior value");

state.SystemAccentHex = "#AABBCC";
state.Accent = "blue";
using (var payload = JsonDocument.Parse(state.ToBridgeJson()))
    Check(payload.RootElement.GetProperty("accentHex").ValueKind == JsonValueKind.Null && payload.RootElement.GetProperty("accent").GetString() == "blue", "stale system color overrode manual accent");
Console.WriteLine("PASS switching to a manual accent clears prior system HEX");
