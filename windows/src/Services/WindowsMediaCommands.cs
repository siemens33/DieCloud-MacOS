using System;
using System.Globalization;

namespace DieCloud.Services;

internal enum MediaControlCommand { Play, Pause, Toggle, Next, Previous, Seek }
internal enum MediaControlOrigin { Smtc, AppCommand, WpfKey, Shortcut }

/// <summary>Browser ownership at initialization, and one local dispatch per physical key.</summary>
internal sealed class WindowsMediaCommands
{
    private readonly TimeProvider _timeProvider;
    private MediaControlCommand? _previous;
    private MediaControlOrigin _previousOrigin;
    private long _previousAt;

    public WindowsMediaCommands(TimeProvider? timeProvider = null) =>
        _timeProvider = timeProvider ?? TimeProvider.System;

    // Microsoft's optional browser switch isn't a production ownership API. Keep the native
    // experiment explicitly enabled for a single launch; unset/default keeps WebView2 in charge.
    public static bool IsNativePreviewEnabled(string? value) => string.Equals(value, "1", StringComparison.Ordinal);

    public static bool IsPlayerReady(bool closing, bool initialized, bool visible, bool unavailable, bool loading, bool trustedDocument) =>
        !closing && initialized && visible && !unavailable && !loading && trustedDocument;

    // Request the documented runtime switch only for the WebView we initialize ourselves.
    public static bool ShouldConfigureNativeOwner(bool nativeInitialized, bool browserAlreadyInitialized) =>
        nativeInitialized && !browserAlreadyInitialized;

    public static string DisabledBrowserFeatures(bool nativeOwnsMediaKeys) =>
        nativeOwnsMediaKeys ? "Translate,HardwareMediaKeyHandling" : "Translate";

    public static MediaControlCommand? FromAppCommand(int command) => command switch
    {
        14 => MediaControlCommand.Toggle,
        46 => MediaControlCommand.Play,
        47 or 13 => MediaControlCommand.Pause,
        11 => MediaControlCommand.Next,
        12 => MediaControlCommand.Previous,
        _ => null
    };

    public string? Accept(MediaControlCommand command, MediaControlOrigin origin, double seekSeconds = 0)
    {
        string? script = command switch
        {
            MediaControlCommand.Play => "window.__diecloude?.play?.();",
            MediaControlCommand.Pause => "window.__diecloude?.pause?.();",
            MediaControlCommand.Toggle => "window.__diecloude?.togglePlay?.();",
            MediaControlCommand.Next => "window.__diecloude?.next?.();",
            MediaControlCommand.Previous => "window.__diecloude?.prev?.();",
            MediaControlCommand.Seek when double.IsFinite(seekSeconds) && seekSeconds >= 0 =>
                $"window.__diecloude?.seek?.({seekSeconds.ToString("R", CultureInfo.InvariantCulture)});",
            _ => null
        };
        if (script == null || command == MediaControlCommand.Seek || origin == MediaControlOrigin.Shortcut) return script;

        long now = _timeProvider.GetTimestamp();
        if (_previous is { } previous && origin != _previousOrigin && IsSamePhysicalAction(previous, command) &&
            _timeProvider.GetElapsedTime(_previousAt, now) < TimeSpan.FromMilliseconds(150)) return null;

        _previous = command;
        _previousOrigin = origin;
        _previousAt = now;
        return script;
    }

    public void Reset() => _previous = null;

    private static bool IsSamePhysicalAction(MediaControlCommand first, MediaControlCommand second) =>
        first == second ||
        (first == MediaControlCommand.Toggle && second is MediaControlCommand.Play or MediaControlCommand.Pause) ||
        (second == MediaControlCommand.Toggle && first is MediaControlCommand.Play or MediaControlCommand.Pause);
}
