using System.Globalization;
using System.Runtime.InteropServices;
using System.Windows.Threading;
using DieCloud.Services;
using Windows.Media;

int passed = 0;
void Check(bool ok, string name)
{
    if (!ok) throw new InvalidOperationException(name);
    Console.WriteLine($"PASS {name}");
    passed++;
}

Check(WindowsMediaCommands.IsNativePreviewEnabled("1") &&
    !WindowsMediaCommands.IsNativePreviewEnabled(null) && !WindowsMediaCommands.IsNativePreviewEnabled("0") &&
    !WindowsMediaCommands.IsNativePreviewEnabled("true") && !WindowsMediaCommands.IsNativePreviewEnabled("1 "),
    "native preview requires explicit process environment opt-in; default browser ownership is unchanged");
Check(WindowsMediaCommands.IsPlayerReady(false, true, true, false, false, true) &&
    !WindowsMediaCommands.IsPlayerReady(true, true, true, false, false, true) &&
    !WindowsMediaCommands.IsPlayerReady(false, false, true, false, false, true) &&
    !WindowsMediaCommands.IsPlayerReady(false, true, false, false, false, true) &&
    !WindowsMediaCommands.IsPlayerReady(false, true, true, true, false, true) &&
    !WindowsMediaCommands.IsPlayerReady(false, true, true, false, true, true) &&
    !WindowsMediaCommands.IsPlayerReady(false, true, true, false, false, false),
    "foreground hardware input is not consumed during startup, hidden, offline, navigation or off-origin");

Check(WindowsMediaCommands.ShouldConfigureNativeOwner(nativeInitialized: true, browserAlreadyInitialized: false) &&
    WindowsMediaCommands.DisabledBrowserFeatures(true) == "Translate,HardwareMediaKeyHandling",
    "native ownership suppresses browser media-key handling only when ready");
Check(!WindowsMediaCommands.ShouldConfigureNativeOwner(nativeInitialized: false, browserAlreadyInitialized: false) &&
    !WindowsMediaCommands.ShouldConfigureNativeOwner(nativeInitialized: true, browserAlreadyInitialized: true) &&
    WindowsMediaCommands.DisabledBrowserFeatures(false) == "Translate",
    "binding failure or an existing WebView preserves browser media controls");
Check(WindowsMediaCommands.FromAppCommand(13) == MediaControlCommand.Pause &&
    WindowsMediaCommands.FromAppCommand(47) == MediaControlCommand.Pause &&
    WindowsMediaCommands.FromAppCommand(1000) == null, "foreground stop/pause never toggles playback on");

var clock = new TestClock();
var router = new WindowsMediaCommands(clock);
var first = router.Accept(MediaControlCommand.Next, MediaControlOrigin.Smtc);
clock.Advance(40);
var fallback = router.Accept(MediaControlCommand.Next, MediaControlOrigin.AppCommand);
var wpf = router.Accept(MediaControlCommand.Next, MediaControlOrigin.WpfKey);
Check(first == "window.__diecloude?.next?.();" && fallback == null && wpf == null,
    "one next command despite native, WM_APPCOMMAND and WPF delivery");
clock.Advance(20);
Check(router.Accept(MediaControlCommand.Next, MediaControlOrigin.Smtc) != null &&
    router.Accept(MediaControlCommand.Previous, MediaControlOrigin.Shortcut) != null,
    "intentional successive presses from the same source and local shortcuts remain usable");
router.Reset();
Check(router.Accept(MediaControlCommand.Toggle, MediaControlOrigin.WpfKey) != null &&
    router.Accept(MediaControlCommand.Play, MediaControlOrigin.Smtc) == null,
    "WPF Play/Pause followed by SMTC Play does not dispatch twice");
router.Reset();
Check(router.Accept(MediaControlCommand.Play, MediaControlOrigin.AppCommand) != null &&
    router.Accept(MediaControlCommand.Pause, MediaControlOrigin.Smtc) != null,
    "different explicit Play and Pause commands are not mistaken for a duplicate");
clock.Advance(160);
Check(router.Accept(MediaControlCommand.Pause, MediaControlOrigin.AppCommand) != null,
    "a later input is accepted regardless of source");
var previousCulture = CultureInfo.CurrentCulture;
CultureInfo.CurrentCulture = CultureInfo.GetCultureInfo("ru-RU");
Check(router.Accept(MediaControlCommand.Seek, MediaControlOrigin.Smtc, 23.5) == "window.__diecloude?.seek?.(23.5);" &&
    router.Accept(MediaControlCommand.Seek, MediaControlOrigin.Smtc, double.PositiveInfinity) == null,
    "seek produces a finite invariant numeric operand");
CultureInfo.CurrentCulture = previousCulture;

var control = new SystemMediaTransportControls();
var dispatcher = new Dispatcher();
using var session = new NowPlayingSMTC(control, dispatcher);
var commands = new List<(MediaControlCommand, double)>();
session.CommandRequested += (command, seconds) => commands.Add((command, seconds));
Check(!control.IsEnabled && control.PlaybackStatus == MediaPlaybackStatus.Closed &&
    control.IsPlayEnabled && control.IsPauseEnabled && control.IsNextEnabled && control.IsPreviousEnabled &&
    control.IsStopEnabled, "SMTC configures controls without creating an idle media card");

control.Press(SystemMediaTransportControlsButton.Play);
dispatcher.Drain();
session.UpdateMetadata(" Трек ", " Исполнитель ", "/test");
session.UpdatePlaybackState(false, 0, 45);
Check(!control.IsEnabled && commands.Count == 0, "unplayed title cannot claim media keys");
session.UpdatePlaybackState(true, 4, 45);
Check(control.IsEnabled && control.PlaybackStatus == MediaPlaybackStatus.Playing &&
    control.DisplayUpdater.MusicProperties.Title == "Трек" &&
    control.DisplayUpdater.MusicProperties.Artist == "Исполнитель" &&
    control.Timeline?.Position.TotalSeconds == 4 && control.Timeline.EndTime.TotalSeconds == 45,
    "first audio publishes title/artist, playing state and timeline");
int oldTimeline = control.TimelineUpdates;
session.UpdatePlaybackState(true, 4.1, 45);
Check(control.TimelineUpdates == oldTimeline, "ordinary timeupdate does not hammer the Windows service");
session.UpdatePlaybackState(true, 27, 45);
session.UpdatePlaybackState(false, 27, 45);
Check(control.PlaybackStatus == MediaPlaybackStatus.Paused && control.Timeline?.Position.TotalSeconds == 27 &&
    control.TimelineUpdates > oldTimeline, "seek jump and pause refresh the timeline immediately");

control.Press(SystemMediaTransportControlsButton.Play);
control.Press(SystemMediaTransportControlsButton.Pause);
control.Press(SystemMediaTransportControlsButton.Stop);
control.Press(SystemMediaTransportControlsButton.Next);
control.Press(SystemMediaTransportControlsButton.Previous);
control.Press(SystemMediaTransportControlsButton.ChannelUp);
control.Seek(60);
Check(commands.Count == 0, "WinRT callback does not invoke app commands off the UI dispatcher");
dispatcher.Drain();
Check(commands.SequenceEqual(new (MediaControlCommand, double)[]
{
    (MediaControlCommand.Play, 0), (MediaControlCommand.Pause, 0), (MediaControlCommand.Pause, 0),
    (MediaControlCommand.Next, 0), (MediaControlCommand.Previous, 0), (MediaControlCommand.Seek, 45)
}), "native control commands map exactly once and invalid commands are ignored");

control.Press(SystemMediaTransportControlsButton.Next);
session.SuspendPlayer();
Check(!control.IsEnabled && control.PlaybackStatus == MediaPlaybackStatus.Closed &&
    control.DisplayUpdater.MusicProperties.Title == "", "temporary missing player retracts the card");
session.UpdatePlaybackState(false, 29, 45);
Check(!control.IsEnabled, "restoring a paused dock does not claim a playback session by itself");
session.UpdatePlaybackState(true, 31, 45);
dispatcher.Drain();
Check(control.IsEnabled && control.DisplayUpdater.MusicProperties.Title == "Трек" &&
    control.Timeline?.Position.TotalSeconds == 31 && commands.Count == 6,
    "same-document recovery republishes the same track without a duplicate metadata event or queued key");
control.Press(SystemMediaTransportControlsButton.Next);
session.Clear();
session.UpdatePlaybackState(true, 0, double.NaN);
Check(!control.IsEnabled && control.DisplayUpdater.MusicProperties.Title == "",
    "navigation or WebView crash discards metadata before new playback");
session.UpdateMetadata("Другой", "Локальный тест", "/new");
control.Seek(5);
dispatcher.Drain();
Check(control.IsEnabled && commands.Count == 6, "new page cannot receive a stale command, unknown duration cannot seek");

control.RejectTimeline = true;
session.Clear();
session.UpdateMetadata("Сбой таймлайна", "Локальный тест", "/failure");
session.UpdatePlaybackState(true, 2, 50);
Check(control.IsEnabled && control.PlaybackStatus == MediaPlaybackStatus.Playing,
    "failed native timeline doesn't take away working transport controls");

control.Press(SystemMediaTransportControlsButton.Previous);
session.Dispose();
dispatcher.Drain();
Check(!control.Subscribed && !control.IsEnabled && commands.Count == 6,
    "closing the window detaches events and drops pending commands");
var broken = new SystemMediaTransportControls { RejectSeekSubscription = true };
bool rejected = false;
try { _ = new NowPlayingSMTC(broken, new Dispatcher()); }
catch (COMException) { rejected = true; }
Check(rejected && !broken.Subscribed && !broken.IsEnabled, "partial binding releases subscriptions and leaves fallback possible");

Console.WriteLine($"{passed} Windows SMTC contract checks passed.");

sealed class TestClock : TimeProvider
{
    private long _milliseconds;
    public override long TimestampFrequency => 1000;
    public override long GetTimestamp() => _milliseconds;
    public void Advance(int milliseconds) => _milliseconds += milliseconds;
}
