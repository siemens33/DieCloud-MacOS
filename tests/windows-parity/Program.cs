using System.Text.Json;
using DieCloud.Models;

void Check(bool value, string message)
{
    if (!value) throw new InvalidOperationException(message);
}
void Held(StartupHarness app) => Check(app.OpenCount == 0 && app.UpdaterCount == 0 && app.Xray.DirectCount == 0 && app.HoldCount >= 1 && !app.ToolbarReportsConnected, "expected fail-closed");
void Protected(StartupHarness app) => Check(app.OpenCount == 1 && app.Xray.DirectCount == 0 && app.IsUsingProxy && app.ToolbarReportsConnected, "expected protected startup");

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


app = new StartupHarness(autoConnect:true);
app.Xray.StartSucceeds = true;
await app.Follow();
app.DropSecureRoute();
app.Xray.StartSucceeds = false;
await app.Retry();
Check(app.OpenCount == 1 && app.Xray.DirectCount == 0 && app.HoldCount == 1, "failed retry fell back to direct");
app.Xray.StartSucceeds = true;
await app.Retry();
Check(app.OpenCount == 2 && app.Xray.DirectCount == 0 && app.ToolbarReportsConnected, "recovery did not reopen securely");
Console.WriteLine("PASS proxy exit and ordinary retry cannot silently reopen a direct route");
app.DropSecureRoute();
await app.Retry(bypass:true);
Check(app.OpenCount == 3 && app.Xray.DirectCount == 1 && !app.ToolbarReportsConnected && app.AutoConnectSaved,
    "one-time explicit bypass did not restore the loopback route or changed autoconnect");
Console.WriteLine("PASS explicit bypass restores playback without clearing the saved protection choice");

var shell = new ShellState { Welcome = true, Cinematic = true };
Check(!shell.ShowPanel(true) && shell.HidePlayer && shell.Body == "cinematic", "intro should precede welcome and settings");
Check(shell.ClaimCinematicMedia() && !shell.ClaimCinematicMedia(), "first-run media must only be sent once");
shell.ShowError("held during intro", true);
Check(shell.CompleteCinematic() && !shell.CompleteCinematic() && !shell.ClaimCinematicMedia() && shell.Welcome &&
      shell.Body == "welcome" && shell.CanBypass && shell.HidePlayer, "cinematic completion discarded welcome or startup hold");
Check(!shell.ShowPanel(true) && shell.HidePlayer && shell.Body == "welcome", "initial view should precede settings");
shell.Welcome = false;
shell.ShowError("hold", true);
Check(shell.ShowPanel(true) && shell.Body == "vpn" && shell.HidePlayer && shell.CanBypass, "settings discarded startup hold");
shell.ClosePanel();
Check(shell.Body == "error" && shell.HidePlayer && shell.CanBypass, "close discarded held route");
shell.ClearError();
Check(!shell.HidePlayer && shell.Body == null && !shell.CanBypass, "clear did not restore player");
var upgradedShell = new ShellState();
Check(upgradedShell.BeginCinematic() && upgradedShell.Body == "cinematic" && upgradedShell.HidePlayer &&
      !upgradedShell.ShowPanel(false), "migrated profile playback must hide player independently of welcome");
Check(upgradedShell.ClaimCinematicMedia() && upgradedShell.CompleteCinematic() &&
      upgradedShell.Body == null && !upgradedShell.HidePlayer, "migrated profile must resume without welcome");
Check(upgradedShell.ShowPanel(true) && upgradedShell.BeginCinematic(replay:true, muted:true) &&
      upgradedShell.CinematicMuted && upgradedShell.HidePlayer && !upgradedShell.PanelOpen &&
      upgradedShell.ClaimCinematicMedia() && upgradedShell.CompleteCinematic() &&
      upgradedShell.Body == "settings" && upgradedShell.PanelOpen && !upgradedShell.CinematicMuted,
      "manual replay must get a fresh delivery, preserve playing audio and return settings");
Console.WriteLine("PASS local shell welcome, migrated cinematic, replay, VPN panel and held error transitions");

Check(ShellCommand.Parse("""{"action":"settings"}""", toolbar:true) != null &&
      ShellCommand.Parse("""{"action":"settings"}""", toolbar:false) == null &&
      ShellCommand.Parse("""{"action":"set","key":"theme","value":false}""", toolbar:true) == null &&
      ShellCommand.Parse("""{"action":"vpnConnect","index":-1}""", toolbar:false) == null &&
      ShellCommand.Parse("""{"action":"updates","extra":0}""", toolbar:false) == null, "unexpected shell command");
foreach (var reason in new[] { "ended", "skip", "reducedMotion", "unavailable" })
    Check(ShellCommand.Parse(System.Text.Json.JsonSerializer.Serialize(new { action = "cinematicDone", reason }), toolbar:false)?.Reason == reason,
        "valid cinematic reason rejected");
Check(ShellCommand.Parse("""{"action":"cinematicDone","reason":"ended"}""", toolbar:true) == null &&
      ShellCommand.Parse("""{"action":"cinematicDone"}""", toolbar:false) == null &&
      ShellCommand.Parse("""{"action":"cinematicDone","reason":"bogus"}""", toolbar:false) == null &&
      ShellCommand.Parse("""{"action":"cinematicDone","reason":"skip","extra":0}""", toolbar:false) == null, "cinematic bridge command escaped allowlist");
Check(ShellCommand.Parse("""{"action":"cinematicReplay"}""", toolbar:false) != null &&
      ShellCommand.Parse("""{"action":"cinematicReplay"}""", toolbar:true) == null &&
      ShellCommand.Parse("""{"action":"cinematicReplay","url":"file:///tmp/test"}""", toolbar:false) == null, "cinematic replay command escaped scope");
Check(ShellCommand.Parse("""{"action":"cinematicMedia"}""", toolbar:false) != null &&
      ShellCommand.Parse("""{"action":"cinematicMedia"}""", toolbar:true) == null &&
      ShellCommand.Parse("""{"action":"cinematicMedia","url":"file:///tmp/test"}""", toolbar:false) == null, "cinematic media bridge must accept no path or payload");
Check(ShellCommand.Parse("""{"action":"commands"}""", toolbar:true) == null &&
      ShellCommand.Parse("""{"action":"commands"}""", toolbar:false) == null, "retired desk command must be rejected on both surfaces");
var valid = ShellCommand.Parse("""{"action":"set","key":"theme","value":false}""", toolbar:false);
Check(valid?.TryApply(state) == true && !state.Theme, "valid preference rejected");
var invalid = ShellCommand.Parse("""{"action":"set","key":"equalizerBands","value":[13,0,0,0,0,0,0,0,0,0]}""", toolbar:false);
Check(invalid?.TryApply(state) == false && state.EqualizerBands[0] == 0, "gain applied outside supported limits");
Console.WriteLine("PASS shared shell scope, command shape and preference range contracts");

state.VpnServers = [new VPNServer { Name="qa.invalid private", Scheme="vless", Host="qa.invalid", RawURI="example-private-marker" }];
state.SelectedVpnServerUri = "example-private-marker";
state.VpnSubscriptionKey = "another-private-marker";
var snapshot = JsonSerializer.Serialize(ShellState.VpnSnapshot(state, true, false, "ok", true));
Check(!snapshot.Contains("private", StringComparison.Ordinal) && !snapshot.Contains("qa.invalid") &&
    snapshot.Contains("vless") && snapshot.Contains("\"selected\":0"), "endpoint escaped the display projection");
Console.WriteLine("PASS isolated UI receives server display values without endpoint credentials");

var gate = new UpdateGateHarness();
var firstCheck = gate.Check();
var migratedGate = new UpdateGateHarness(welcomeSeen: true);
var migratedCheck = migratedGate.Check();
await gate.Check(); // second scheduling request exits before the delay
using var gateCancellation = new CancellationTokenSource();
var abandonedGate = new UpdateGateHarness();
var abandonedCheck = abandonedGate.Check(gateCancellation.Token);
var failedShellGate = new UpdateGateHarness();
var failedShellCheck = failedShellGate.Check();
await Task.Delay(4200); // production four-second startup delay has elapsed
Check(gate.Count == 0 && !firstCheck.IsCompleted, "update check interrupted cinematic");
Check(migratedGate.Count == 0 && !migratedCheck.IsCompleted, "update check interrupted migrated cinematic");
migratedGate.AdvanceIntro();
await migratedCheck.WaitAsync(TimeSpan.FromSeconds(2));
Check(migratedGate.Count == 1 && migratedGate.WelcomeSeen, "migrated cinematic did not release updater");
gate.AdvanceWelcome(); // cannot accept welcome while the cinematic is still active
Check(!gate.WelcomeSeen, "cinematic unexpectedly accepted welcome");
gate.AdvanceIntro();
await Task.Delay(50);
Check(gate.Count == 0 && !firstCheck.IsCompleted, "update check interrupted welcome");
failedShellGate.FailShell();
await failedShellCheck.WaitAsync(TimeSpan.FromSeconds(2));
Check(failedShellGate.Count == 1 && !failedShellGate.WelcomeSeen, "shell failure stranded the repair updater or consumed welcome");
gateCancellation.Cancel();
await abandonedCheck.WaitAsync(TimeSpan.FromSeconds(2));
Check(abandonedGate.Count == 0, "cancelled waiting gate checked for updates");
gate.AdvanceWelcome();
await firstCheck.WaitAsync(TimeSpan.FromSeconds(2));
await gate.Check();
Check(gate.WelcomeSeen && gate.Count == 1, "welcome must release exactly one automatic update check");
Console.WriteLine("PASS production update gate waits for cinematic plus welcome and coalesces duplicate startup requests");
