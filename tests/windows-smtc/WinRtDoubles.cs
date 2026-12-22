// The app is compiled separately against the real Windows SDK. These doubles contract-test
// its exact controller source without creating a Windows session, HWND, or network connection.
using System.Runtime.InteropServices;

namespace System.Windows.Threading
{
    internal sealed class Dispatcher
    {
        private readonly Queue<Action> _queue = new();
        public static Dispatcher CurrentDispatcher => new();
        public bool HasShutdownStarted { get; set; }
        public Task InvokeAsync(Action action)
        {
            _queue.Enqueue(action);
            return Task.CompletedTask;
        }
        public void Drain()
        {
            while (_queue.TryDequeue(out var action)) action();
        }
    }
}

namespace Windows.Media
{
    internal enum MediaPlaybackStatus { Closed, Playing, Paused }
    internal enum MediaPlaybackType { Music }
    internal enum SystemMediaTransportControlsButton { Play, Pause, Stop, Next, Previous, ChannelUp }
    internal sealed record SystemMediaTransportControlsButtonPressedEventArgs(SystemMediaTransportControlsButton Button);
    internal sealed record PlaybackPositionChangeRequestedEventArgs(TimeSpan RequestedPlaybackPosition);

    internal static class SystemMediaTransportControlsInterop
    {
        public static SystemMediaTransportControls GetForWindow(IntPtr _) => new();
    }

    internal sealed class SystemMediaTransportControls
    {
        private event Action<SystemMediaTransportControls, PlaybackPositionChangeRequestedEventArgs>? SeekRequested;
        public event Action<SystemMediaTransportControls, SystemMediaTransportControlsButtonPressedEventArgs>? ButtonPressed;
        public event Action<SystemMediaTransportControls, PlaybackPositionChangeRequestedEventArgs> PlaybackPositionChangeRequested
        {
            add
            {
                if (RejectSeekSubscription) throw new COMException("Synthetic WinRT binding error.");
                SeekRequested += value;
            }
            remove => SeekRequested -= value;
        }

        public bool IsEnabled { get; set; }
        public bool IsPlayEnabled { get; set; }
        public bool IsPauseEnabled { get; set; }
        public bool IsNextEnabled { get; set; }
        public bool IsPreviousEnabled { get; set; }
        public bool IsStopEnabled { get; set; }
        public bool RejectSeekSubscription { get; set; }
        public bool RejectTimeline { get; set; }
        public bool Subscribed => ButtonPressed != null || SeekRequested != null;
        public int TimelineUpdates { get; private set; }
        public MediaPlaybackStatus PlaybackStatus { get; set; }
        public SystemMediaTransportControlsDisplayUpdater DisplayUpdater { get; } = new();
        public SystemMediaTransportControlsTimelineProperties? Timeline { get; private set; }

        public void UpdateTimelineProperties(SystemMediaTransportControlsTimelineProperties timeline)
        {
            if (RejectTimeline) throw new COMException("Synthetic media timeline error.");
            Timeline = timeline;
            TimelineUpdates++;
        }

        public void Press(SystemMediaTransportControlsButton button) => ButtonPressed?.Invoke(this, new(button));
        public void Seek(double seconds) => SeekRequested?.Invoke(this, new(TimeSpan.FromSeconds(seconds)));
    }

    internal sealed class SystemMediaTransportControlsDisplayUpdater
    {
        public MediaPlaybackType Type { get; set; }
        public MusicDisplayProperties MusicProperties { get; } = new();
        public int Updates { get; private set; }
        public void Update() => Updates++;
        public void ClearAll() => MusicProperties.Title = MusicProperties.Artist = "";
    }

    internal sealed class MusicDisplayProperties
    {
        public string Title { get; set; } = "";
        public string Artist { get; set; } = "";
    }

    internal sealed class SystemMediaTransportControlsTimelineProperties
    {
        public TimeSpan StartTime { get; set; }
        public TimeSpan EndTime { get; set; }
        public TimeSpan MinSeekTime { get; set; }
        public TimeSpan MaxSeekTime { get; set; }
        public TimeSpan Position { get; set; }
    }
}
