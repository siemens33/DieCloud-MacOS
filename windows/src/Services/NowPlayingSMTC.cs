using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Threading;
using Windows.Media;

namespace DieCloud.Services;

/// <summary>Windows' media card for the top-level DieCloud window when the web player is active.</summary>
internal sealed class NowPlayingSMTC : IDisposable
{
    private readonly SystemMediaTransportControls _controls;
    private readonly SystemMediaTransportControlsDisplayUpdater _display;
    private readonly Dispatcher _dispatcher;
    private volatile bool _published, _disposed;
    private int _generation;
    private bool _hasPlayed, _playing, _metadataDirty;
    private string _title = "", _artist = "", _track = "";
    private double _position, _duration;
    private long _lastTimeline;
    private double _timelinePosition, _timelineDuration;
    private MediaPlaybackStatus _status = MediaPlaybackStatus.Closed;

    internal event Action<MediaControlCommand, double>? CommandRequested;

    public static NowPlayingSMTC? TryCreate(IntPtr windowHandle)
    {
        if (windowHandle == IntPtr.Zero || !OperatingSystem.IsWindowsVersionAtLeast(10)) return null;
        try
        {
            var controls = SystemMediaTransportControlsInterop.GetForWindow(windowHandle);
            return new NowPlayingSMTC(controls, Dispatcher.CurrentDispatcher);
        }
        catch (Exception ex) when (IsInteropFailure(ex))
        {
            Debug.WriteLine($"Windows media controls unavailable ({ex.GetType().Name}).");
            return null;
        }
    }

    internal NowPlayingSMTC(SystemMediaTransportControls controls, Dispatcher dispatcher)
    {
        _controls = controls;
        _display = controls.DisplayUpdater;
        _dispatcher = dispatcher;
        // Don't publish an empty system card or intercept external keys before any audio plays.
        controls.IsEnabled = false;
        controls.PlaybackStatus = MediaPlaybackStatus.Closed;
        controls.IsPlayEnabled = true;
        controls.IsPauseEnabled = true;
        controls.IsNextEnabled = true;
        controls.IsPreviousEnabled = true;
        controls.IsStopEnabled = true;
        controls.ButtonPressed += ButtonPressed;
        try { controls.PlaybackPositionChangeRequested += PlaybackPositionRequested; }
        catch
        {
            controls.ButtonPressed -= ButtonPressed;
            throw;
        }
    }

    public void UpdateMetadata(string title, string artist, string track)
    {
        if (_disposed) return;
        title = LimitText(title);
        artist = LimitText(artist);
        track = LimitText(track);
        if (title.Length == 0)
        {
            Clear();
            return;
        }
        if (title == _title && artist == _artist && track == _track) return;
        // Don't briefly attach the previous track's progress bar to a new title.
        if (_published && (track != _track || title != _title))
            _position = _duration = 0;
        _title = title;
        _artist = artist;
        _track = track;
        _metadataDirty = true;
        Publish();
    }

    public void UpdatePlaybackState(bool isPlaying, double position, double duration)
    {
        if (_disposed) return;
        _hasPlayed |= isPlaying;
        _playing = isPlaying;
        _duration = double.IsFinite(duration) && duration > 0 && duration <= TimeSpan.FromDays(365).TotalSeconds ? duration : 0;
        _position = double.IsFinite(position) ? Math.Clamp(position, 0, _duration) : 0;
        Publish();
    }

    private void Publish()
    {
        if (!_hasPlayed || _title.Length == 0) return;

        try
        {
            bool metadataChanged = _metadataDirty;
            if (metadataChanged)
            {
                _display.Type = MediaPlaybackType.Music;
                _display.MusicProperties.Title = _title;
                _display.MusicProperties.Artist = _artist;
                // Never ask Windows to fetch an artwork URL outside the WebView's VPN route.
                _display.Update();
                _metadataDirty = false;
            }

            var status = _playing ? MediaPlaybackStatus.Playing : MediaPlaybackStatus.Paused;
            bool statusChanged = status != _status;
            if (statusChanged)
            {
                _controls.PlaybackStatus = status;
                _status = status;
            }

            // Windows interpolates the timestamp between updates. Publish on seeks/state changes,
            // otherwise approximately every five seconds rather than on every DOM timeupdate.
            double elapsed = _lastTimeline == 0 ? 0 : Stopwatch.GetElapsedTime(_lastTimeline).TotalSeconds;
            double expected = Math.Min(_timelineDuration, _timelinePosition + (_playing ? elapsed : 0));
            if (!_published || metadataChanged || statusChanged || _duration != _timelineDuration ||
                Math.Abs(_position - expected) > 2.0 || (_playing && elapsed >= 5.0))
            {
                // Some timelines (live/unknown duration) can't be described. Play/pause still
                // works if the OS declines a timeline update or has no current seekable bounds.
                if (_duration > 0 || _timelineDuration > 0)
                {
                    try
                    {
                        var end = TimeSpan.FromSeconds(_duration);
                        _controls.UpdateTimelineProperties(new SystemMediaTransportControlsTimelineProperties
                        {
                            StartTime = TimeSpan.Zero,
                            MinSeekTime = TimeSpan.Zero,
                            Position = TimeSpan.FromSeconds(_position),
                            MaxSeekTime = end,
                            EndTime = end
                        });
                    }
                    catch (Exception ex) when (IsInteropFailure(ex) || ex is ArgumentException)
                    {
                        Debug.WriteLine($"Could not update Windows media timeline ({ex.GetType().Name}).");
                    }
                }
                _lastTimeline = Stopwatch.GetTimestamp();
                _timelinePosition = _position;
                _timelineDuration = _duration;
            }

            if (!_published)
            {
                _controls.IsEnabled = true;
                _published = true;
            }
        }
        catch (Exception ex) when (IsInteropFailure(ex))
        {
            // Don't break foreground playback if Windows' media service temporarily fails.
            Debug.WriteLine($"Could not refresh Windows media controls ({ex.GetType().Name}).");
        }
    }

    public void Clear()
    {
        if (!_disposed) Reset();
    }

    internal void SuspendPlayer()
    {
        // A restored SoundCloud dock can use the same title, so its JS may not re-send metadata.
        // Keep it only within the same document, and require fresh playback before republishing.
        if (!_disposed) Reset(retainMetadata: true);
    }

    private void Reset(bool retainMetadata = false)
    {
        bool hadSession = _published || _title.Length != 0 || _hasPlayed;
        _published = false;
        Interlocked.Increment(ref _generation); // An old callback must not act on a newly navigated document.
        _hasPlayed = _playing = false;
        if (!retainMetadata) _title = _artist = _track = "";
        _metadataDirty = retainMetadata && _title.Length != 0;
        _timelinePosition = _timelineDuration = _position = _duration = 0;
        _lastTimeline = 0;
        _status = MediaPlaybackStatus.Closed;
        if (!hadSession) return;
        TryCleanup(() => _controls.IsEnabled = false);
        TryCleanup(() => _controls.PlaybackStatus = MediaPlaybackStatus.Closed);
        TryCleanup(() => { _display.ClearAll(); _display.Update(); });
    }

    private void ButtonPressed(SystemMediaTransportControls sender, SystemMediaTransportControlsButtonPressedEventArgs e)
    {
        MediaControlCommand? command = e.Button switch
        {
            SystemMediaTransportControlsButton.Play => MediaControlCommand.Play,
            SystemMediaTransportControlsButton.Pause or SystemMediaTransportControlsButton.Stop => MediaControlCommand.Pause,
            SystemMediaTransportControlsButton.Next => MediaControlCommand.Next,
            SystemMediaTransportControlsButton.Previous => MediaControlCommand.Previous,
            _ => null
        };
        if (command is { } mediaCommand)
            PostCommand(mediaCommand, 0);
    }

    private void PlaybackPositionRequested(SystemMediaTransportControls sender, PlaybackPositionChangeRequestedEventArgs e) =>
        PostCommand(MediaControlCommand.Seek, e.RequestedPlaybackPosition.TotalSeconds);

    private void PostCommand(MediaControlCommand command, double requestedSeconds)
    {
        if (_disposed || !_published || _dispatcher.HasShutdownStarted) return;
        int generation = Volatile.Read(ref _generation);
        _ = _dispatcher.InvokeAsync(() =>
        {
            if (_disposed || !_published || generation != _generation) return;
            if (command == MediaControlCommand.Seek && (!double.IsFinite(requestedSeconds) || _duration <= 0)) return;
            CommandRequested?.Invoke(command, Math.Clamp(requestedSeconds, 0, _duration));
        });
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        Reset();
        TryCleanup(() => _controls.ButtonPressed -= ButtonPressed);
        TryCleanup(() => _controls.PlaybackPositionChangeRequested -= PlaybackPositionRequested);
        CommandRequested = null;
    }

    private static string LimitText(string value)
    {
        value = value.Trim();
        return value.Length > 512 ? value[..512] : value;
    }

    private static bool IsInteropFailure(Exception ex) =>
        ex is COMException or InvalidOperationException or NotSupportedException or TypeInitializationException
            or TypeLoadException or DllNotFoundException or EntryPointNotFoundException;

    private static void TryCleanup(Action action)
    {
        try { action(); }
        catch (Exception ex) when (IsInteropFailure(ex)) { }
    }
}
