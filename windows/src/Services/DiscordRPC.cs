using System;
using System.Buffers.Binary;
using System.Diagnostics;
using System.IO;
using System.IO.Pipes;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;
using DieCloud.Models;

namespace DieCloud.Services;

/// <summary>Local Discord desktop IPC only. Each session owns its stream, token and serialized writer.</summary>
public sealed class DiscordRPC : IDisposable
{
    public sealed class Playback
    {
        public string Title { get; set; } = "";
        public string Artist { get; set; } = "";
        public string Artwork { get; set; } = "";
        public string TrackURL { get; set; } = "";
        public bool Playing { get; set; }
        public double Position { get; set; }
        public double Duration { get; set; }
    }

    private sealed class Session(Stream stream)
    {
        internal Stream Pipe { get; } = stream;
        internal CancellationTokenSource Stop { get; } = new();
        internal SemaphoreSlim Writer { get; } = new(1,1);
        internal bool Ready;
        internal bool Closing;
        internal string? LastKey;
        internal double LastStart = double.NaN, LastDuration;
        internal long LastSent;
        internal string? LastNonce;
    }

    private readonly object _lock = new();
    private readonly Func<int, CancellationToken, Task<Stream>> _connect;
    private readonly TimeSpan _retryDelay;
    private readonly TimeSpan _handshakeDeadline;
    private CancellationTokenSource? _lifetime;
    private Session? _session;
    private Playback _playback = new();
    private string _status = "off";
    public event Action? StatusChanged;
    public string Status { get { lock (_lock) return _status; } }

    public DiscordRPC() : this(ConnectLocalAsync, TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(4)) { }

    internal DiscordRPC(Func<int, CancellationToken, Task<Stream>> connect,
                        TimeSpan retryDelay, TimeSpan handshakeDeadline)
    { _connect = connect; _retryDelay = retryDelay; _handshakeDeadline = handshakeDeadline; }

    private static async Task<Stream> ConnectLocalAsync(int i, CancellationToken token)
    {
        var pipe = new NamedPipeClientStream(".", $"discord-ipc-{i}", PipeDirection.InOut, PipeOptions.Asynchronous);
        try {
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(TimeSpan.FromMilliseconds(250));
            await pipe.ConnectAsync(timeout.Token).ConfigureAwait(false);
            return pipe;
        } catch { pipe.Dispose(); throw; }
    }

    // Notification is dispatched asynchronously, never while a host is synchronously waiting on this lock.
    private void SetStatus(string status)
    {
        if (_status == status) return;
        _status = status;
        ThreadPool.QueueUserWorkItem(_ => StatusChanged?.Invoke());
    }

    public void SetEnabled(bool value)
    {
        lock (_lock)
        {
            if ((_lifetime != null) == value) return;
            if (value) {
                _lifetime = new CancellationTokenSource();
                var owner = _lifetime;
                SetStatus("connecting");
                _ = Task.Run(() => ConnectionLoopAsync(owner));
            } else {
                var old = _lifetime!;
                _lifetime = null;
                var session = _session;
                _session = null;
                SetStatus("off");
                if (session != null) {
                    // Clear on the existing local stream before closing; a new toggle never
                    // reuses this old session. Cancellation is bounded even if Discord stalls.
                    session.Closing = true;
                    _ = CloseAsync(session, old);
                } else old.Cancel();
            }
        }
    }

    public void Update(Playback playback)
    {
        lock (_lock)
        {
            _playback = playback;
            if (_session is { Ready: true, Closing: false } session) Publish(session);
        }
    }

    private async Task ConnectionLoopAsync(CancellationTokenSource owner)
    {
        var token = owner.Token;
        try {
            while (!token.IsCancellationRequested)
            {
                bool found = false;
                for (int i = 0; i < 10 && !token.IsCancellationRequested; i++)
                {
                    Session? session = null;
                    try {
                        var pipe = await _connect(i, token).ConfigureAwait(false);
                        found = true;
                        session = new Session(pipe);
                        lock (_lock) {
                            if (_lifetime != owner) { pipe.Dispose(); session.Stop.Dispose(); return; }
                            _session = session;
                            SetStatus("connecting");
                        }
                        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(token, session.Stop.Token);
                        deadline.CancelAfter(_handshakeDeadline);
                        await WriteAsync(session, 0,
                            new JsonObject { ["v"] = 1, ["client_id"] = SettingsState.DefaultDiscordClientID }.ToJsonString(),
                            deadline.Token).ConfigureAwait(false);
                        while (!session.Ready)
                            await ProcessAsync(session, deadline.Token).ConfigureAwait(false);

                        using var reader = CancellationTokenSource.CreateLinkedTokenSource(token, session.Stop.Token);
                        while (!reader.IsCancellationRequested)
                            await ProcessAsync(session, reader.Token).ConfigureAwait(false);
                    } catch (Exception ex) when (ex is IOException or OperationCanceledException or ObjectDisposedException
                                                 or JsonException or UnauthorizedAccessException or InvalidOperationException) {
                        // A missing desktop, invalid packet, timeout, or local transport loss:
                        // retry without involving web auth, credentials, or network endpoints.
                    } finally {
                        if (session != null) {
                            lock (_lock) {
                                if (ReferenceEquals(_session, session)) _session = null;
                                if (!session.Closing) { session.Stop.Cancel(); session.Pipe.Dispose(); }
                            }
                        }
                    }
                    lock (_lock) {
                        if (_lifetime != owner) return;
                        if (session?.Ready == true) { SetStatus("connecting"); break; }
                    }
                }
                lock (_lock) {
                    if (_lifetime != owner) return;
                    SetStatus(found ? "error" : "desktopMissing");
                }
                await Task.Delay(_retryDelay, token).ConfigureAwait(false);
            }
        } catch (OperationCanceledException) { }
        finally { owner.Dispose(); }
    }

    private async Task ProcessAsync(Session session, CancellationToken token)
    {
        // Stream reads may return fewer bytes than requested (including the header).
        byte[] header = new byte[8];
        await session.Pipe.ReadExactlyAsync(header, token).ConfigureAwait(false);
        int opcode = BinaryPrimitives.ReadInt32LittleEndian(header);
        int length = BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4));
        if (length is < 0 or > 1_048_576) throw new IOException("Malformed Discord frame");
        byte[] payload = new byte[length];
        await session.Pipe.ReadExactlyAsync(payload, token).ConfigureAwait(false);
        if (opcode == 2) throw new IOException("Discord closed local IPC");
        if (opcode == 3) { await WriteAsync(session, 4, payload, token).ConfigureAwait(false); return; }
        if (opcode != 1) return;
        using var doc = JsonDocument.Parse(payload);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("evt", out var evt)
            || evt.ValueKind != JsonValueKind.String) return;
        lock (_lock) {
            if (_session != session || session.Closing) return;
            if (evt.GetString() == "READY") {
                if (session.Ready) return;
                session.Ready = true;
                SetStatus("connected");
                Publish(session);
            } else if (evt.GetString() == "ERROR") {
                if (!session.Ready || (root.TryGetProperty("nonce", out var nonce)
                    && nonce.ValueKind == JsonValueKind.String && nonce.GetString() == session.LastNonce))
                    throw new IOException("Discord rejected activity");
            }
        }
    }

    private void Publish(Session session)
    {
        var p = _playback;
        string title = p.Title.Trim(), artist = p.Artist.Trim();
        if (!p.Playing || string.IsNullOrEmpty(title)) {
            if (session.LastKey == "clear") return;
            session.LastKey = "clear";
            session.LastStart = double.NaN;
            SendActivity(session, null);
            return;
        }
        // A private page URL/artwork can contain secret tokens; never infer public visibility.
        // Identity is used only locally for deduplication and never sent to Discord.
        var pos = double.IsFinite(p.Position) ? Math.Clamp(p.Position,0,604799) : 0;
        var dur = double.IsFinite(p.Duration) ? Math.Clamp(p.Duration,0,604800) : 0;
        string key = title + "\n" + artist + "\n" + p.TrackURL;
        double now = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()/1000.0;
        bool timestamps = dur > pos && dur < 604800;
        double start = timestamps ? now-pos : double.NaN;
        double drift = Math.Abs(start-session.LastStart);
        bool hasChanged = key != session.LastKey || Math.Abs(dur-session.LastDuration)>1
            || double.IsNaN(start)!=double.IsNaN(session.LastStart) || drift>2.5;
        if (!hasChanged) return;
        // Correct a seek, but don't flood Discord during progress or slider drags.
        if (key == session.LastKey && Stopwatch.GetElapsedTime(session.LastSent).TotalSeconds < 2) return;
        var activity = new JsonObject {
            ["details"] = Limit(title), ["state"] = Limit(artist.Length==0 ? "SoundCloud" : artist),
            ["type"] = 2
        };
        if (timestamps)
            activity["timestamps"] = new JsonObject { ["start"] = (long)start, ["end"] = (long)(start+dur) };
        session.LastKey=key;session.LastStart=start;session.LastDuration=dur;session.LastSent=Stopwatch.GetTimestamp();
        SendActivity(session, activity);
    }

    private static string Limit(string text)
    {
        // Never split a surrogate pair at Discord's field limit.
        int n=Math.Min(128,text.Length);
        if(n<text.Length && n>0 && char.IsHighSurrogate(text[n-1])) n--;
        return text[..n];
    }

    private static string ActivityFrame(JsonObject? activity, string nonce) =>
        new JsonObject {
            ["cmd"]="SET_ACTIVITY", ["args"]=new JsonObject { ["pid"]=Environment.ProcessId, ["activity"]=activity },
            ["nonce"]=nonce
        }.ToJsonString();

    private void SendActivity(Session session, JsonObject? activity)
    {
        var nonce = session.LastNonce = Guid.NewGuid().ToString();
        _ = SendActivityAsync(session, ActivityFrame(activity, nonce));
    }

    private static async Task SendActivityAsync(Session session, string json)
    {
        try {
            using var timeout=CancellationTokenSource.CreateLinkedTokenSource(session.Stop.Token);
            timeout.CancelAfter(TimeSpan.FromSeconds(3));
            await WriteAsync(session,1,json,timeout.Token).ConfigureAwait(false);
        } catch (Exception ex) when(ex is IOException or OperationCanceledException or ObjectDisposedException) {
            session.Stop.Cancel();
        }
    }

    private static async Task CloseAsync(Session session, CancellationTokenSource owner)
    {
        try {
            if(session.Ready) {
                using var timeout=new CancellationTokenSource(TimeSpan.FromMilliseconds(350));
                await WriteAsync(session,1,ActivityFrame(null,Guid.NewGuid().ToString()),timeout.Token).ConfigureAwait(false);
            }
        } catch (Exception ex) when(ex is IOException or OperationCanceledException or ObjectDisposedException) { }
        finally { try { owner.Cancel(); } catch(ObjectDisposedException) { } session.Stop.Cancel(); session.Pipe.Dispose(); }
    }

    private static Task WriteAsync(Session session,int opcode,string json,CancellationToken token) =>
        WriteAsync(session,opcode,Encoding.UTF8.GetBytes(json),token);

    private static async Task WriteAsync(Session session,int opcode,byte[] payload,CancellationToken token)
    {
        byte[] frame = new byte[8+payload.Length];
        BinaryPrimitives.WriteInt32LittleEndian(frame,opcode);
        BinaryPrimitives.WriteInt32LittleEndian(frame.AsSpan(4),payload.Length);
        payload.CopyTo(frame,8);
        await session.Writer.WaitAsync(token).ConfigureAwait(false);
        try { await session.Pipe.WriteAsync(frame,token).ConfigureAwait(false); await session.Pipe.FlushAsync(token).ConfigureAwait(false); }
        finally { session.Writer.Release(); }
    }

    public void Dispose() => SetEnabled(false);
}
