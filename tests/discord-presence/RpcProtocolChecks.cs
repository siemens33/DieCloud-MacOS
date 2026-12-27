using System;
using System.Buffers.Binary;
using System.IO;
using System.Threading.Channels;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using DieCloud.Models;
using DieCloud.Services;

internal static class RpcProtocolChecks
{
    private static void Check(bool yes,string message) { if(!yes)throw new Exception(message); }
    private static async Task WaitFor(Func<bool> predicate,CancellationToken token)
    {
        while(!predicate())await Task.Delay(20,token);
    }

    private static async Task<(int Opcode,string Json)> Read(Stream stream,CancellationToken token)
    {
        byte[] header = new byte[8];
        await stream.ReadExactlyAsync(header,token);
        var data=new byte[BinaryPrimitives.ReadInt32LittleEndian(header.AsSpan(4))];
        await stream.ReadExactlyAsync(data,token);
        return (BinaryPrimitives.ReadInt32LittleEndian(header),Encoding.UTF8.GetString(data));
    }

    private static async Task Write(Stream stream,int opcode,string json,CancellationToken token)
    {
        byte[] data=Encoding.UTF8.GetBytes(json), header=new byte[8];
        BinaryPrimitives.WriteInt32LittleEndian(header,opcode);
        BinaryPrimitives.WriteInt32LittleEndian(header.AsSpan(4),data.Length);
        // Deliberately split every header and payload at unusual boundaries.
        await stream.WriteAsync(header.AsMemory(0,3),token);
        await Task.Delay(12,token);
        await stream.WriteAsync(header.AsMemory(3),token);
        await stream.WriteAsync(data.AsMemory(0,1),token);
        await Task.Delay(12,token);
        await stream.WriteAsync(data.AsMemory(1),token);
    }

    private static DiscordRPC.Playback Track(string title,double position=15,bool playing=true)=>new()
    {
        Title=title,Artist="Synthetic Artist",Position=position,Duration=180,Playing=playing,
        TrackURL="https://soundcloud.com/test/private?secret_token=SHOULD_NEVER_LEAK",
        Artwork="https://i1.sndcdn.com/private?token=SHOULD_NEVER_LEAK"
    };

    private static void Activity((int Opcode,string Json) frame,string? title)
    {
        Check(frame.Opcode==1,"activity opcode");
        Check(!frame.Json.Contains("SHOULD_NEVER_LEAK"),"private URL leaked");
        using var doc=JsonDocument.Parse(frame.Json);
        Check(doc.RootElement.GetProperty("cmd").GetString()=="SET_ACTIVITY","activity command");
        var node=doc.RootElement.GetProperty("args").GetProperty("activity");
        if(title==null){Check(node.ValueKind==JsonValueKind.Null,"clear failed");return;}
        Check(node.GetProperty("details").GetString()==title,"title not updated");
        Check(node.GetProperty("state").GetString()=="Synthetic Artist","artist not updated");
        Check(node.GetProperty("type").GetInt32()==2,"listening activity type");
        Check(node.GetProperty("timestamps").GetProperty("end").GetInt64()>DateTimeOffset.UtcNow.ToUnixTimeSeconds(),"bad timestamps");
    }

    // Two independently buffered, cancellation-aware in-memory duplex endpoints.
    // These run on CI without socket permission or a Discord desktop process.
    private sealed class MockEnd(Channel<byte[]> input,Channel<byte[]> output):Stream
    {
        private byte[]? pending;
        private int offset;
        public override bool CanRead=>true;
        public override bool CanWrite=>true;
        public override bool CanSeek=>false;
        public override long Length=>throw new NotSupportedException();
        public override long Position {get=>throw new NotSupportedException();set=>throw new NotSupportedException();}
        public override void Flush() { }
        public override int Read(byte[] buffer,int offset,int count)=>throw new NotSupportedException();
        public override void Write(byte[] buffer,int offset,int count)=>throw new NotSupportedException();
        public override long Seek(long x,SeekOrigin y)=>throw new NotSupportedException();
        public override void SetLength(long x)=>throw new NotSupportedException();
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer,CancellationToken token=default)
        {
            if(pending==null) {
                try { pending=await input.Reader.ReadAsync(token); }
                catch(ChannelClosedException){return 0;}
                offset=0;
            }
            int n=Math.Min(buffer.Length,pending.Length-offset);
            pending.AsMemory(offset,n).CopyTo(buffer);
            offset+=n;if(offset==pending.Length)pending=null;
            return n;
        }
        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer,CancellationToken token=default)
        {
            try { await output.Writer.WriteAsync(buffer.ToArray(),token); }
            catch(ChannelClosedException) { throw new IOException("closed mock stream"); }
        }
        protected override void Dispose(bool disposing)
        {
            if(disposing){ input.Writer.TryComplete();output.Writer.TryComplete(); }
            base.Dispose(disposing);
        }
    }

    private static (Stream Client,Stream Server) Pair()
    {
        var toClient=Channel.CreateUnbounded<byte[]>();
        var toServer=Channel.CreateUnbounded<byte[]>();
        return(new MockEnd(toClient,toServer),new MockEnd(toServer,toClient));
    }

    internal static async Task Run()
    {
        var legacy = new SettingsState { DiscordClientID = "999999999999999999", DiscordRPC = true };
        Check(legacy.EffectiveDiscordClientID==SettingsState.DefaultDiscordClientID, "legacy ID overrides canonical identity");
        Check(legacy.ShellSettings().ContainsKey("discordRPC"), "toggle absent from local shell");
        Check(!legacy.ShellSettings().ContainsKey("discordClientID"), "stale ID exposed in local shell");
        Check(!legacy.ToBridgeJson().Contains("discord",StringComparison.OrdinalIgnoreCase), "Discord settings exposed to remote page");
        var overrideCommand=ShellCommand.Parse("""{"action":"set","key":"discordClientID","value":"1"}""",false);
        Check(overrideCommand?.TryApply(legacy)!=true && legacy.DiscordClientID=="999999999999999999",
            "legacy client ID write still authorized via shell");
        Console.WriteLine("PASS legacy settings: canonical ID only, stale data preserved, shell override rejected and remote bridge sanitized");
        using var timeout=new CancellationTokenSource(TimeSpan.FromSeconds(15));var token=timeout.Token;
        var waiting=Channel.CreateUnbounded<Stream>();
        async Task<Stream> Connect(int i,CancellationToken lifetime)
        {
            if(i!=0)throw new IOException("missing");
            using var expiry=CancellationTokenSource.CreateLinkedTokenSource(lifetime);
            expiry.CancelAfter(120);
            return await waiting.Reader.ReadAsync(expiry.Token);
        }
        var initial=Pair();using var server=initial.Server;
        waiting.Writer.TryWrite(initial.Client);
        using var rpc=new DiscordRPC(Connect,TimeSpan.FromMilliseconds(100),TimeSpan.FromSeconds(1));
        rpc.Update(Track("Synthetic A"));rpc.SetEnabled(true);
        var frame=await Read(server,token);
        using(var handshake=JsonDocument.Parse(frame.Json))
            Check(frame.Opcode==0 && handshake.RootElement.GetProperty("client_id").GetString()==SettingsState.DefaultDiscordClientID,
                "handshake must use only canonical ID");
        await Write(server,1,"{\"evt\":\"READY\"}",token);
        Activity(await Read(server,token),"Synthetic A");
        await WaitFor(()=>rpc.Status=="connected",token);

        rpc.Update(Track("Synthetic A",15.05));
        await Write(server,3,"{\"ping\":1}",token);
        frame=await Read(server,token);
        Check(frame.Opcode==4 && frame.Json=="{\"ping\":1}","duplicate progress frame or bad pong");
        rpc.Update(Track("Synthetic B",1));
        Activity(await Read(server,token),"Synthetic B");
        rpc.Update(Track("Synthetic B",1,false));
        Activity(await Read(server,token),null);
        rpc.Update(Track("Synthetic B",2));
        Activity(await Read(server,token),"Synthetic B");
        rpc.SetEnabled(false);
        Activity(await Read(server,token),null);
        await WaitFor(()=>rpc.Status=="off",token);

        using var missing=new DiscordRPC((_,_)=>Task.FromException<Stream>(new IOException("not running")),
            TimeSpan.FromMilliseconds(100),TimeSpan.FromMilliseconds(100));
        missing.SetEnabled(true);await WaitFor(()=>missing.Status=="desktopMissing",token);
        missing.SetEnabled(false);Check(missing.Status=="off","off state not immediate");

        var reconnect=Pair();using var reconnectServer=reconnect.Server;waiting.Writer.TryWrite(reconnect.Client);
        rpc.SetEnabled(true);
        await Read(reconnectServer,token);
        await Write(reconnectServer,1,"{\"evt\":\"READY\"}",token);
        Activity(await Read(reconnectServer,token),"Synthetic B");
        reconnectServer.Dispose();server.Dispose();
        var recoveredPair=Pair();using var recovered=recoveredPair.Server;waiting.Writer.TryWrite(recoveredPair.Client);
        await Read(recovered,token);
        await Write(recovered,1,"{\"evt\":\"READY\"}",token);
        Activity(await Read(recovered,token),"Synthetic B");
        rpc.SetEnabled(false);Activity(await Read(recovered,token),null);
        Console.WriteLine("PASS Discord IPC: fixed ID, fragmented frame, pong, duplicate suppression, track, pause, disconnect, missing desktop and reconnect");
    }
}
