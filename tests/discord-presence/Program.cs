using System;
using System.IO;
using System.Text.Json;
using DieCloud.Services;

using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "fixtures.json")));
int count = 0;
foreach (var fixture in document.RootElement.EnumerateArray())
{
    var links = DiscordPresenceLinks.Minimize(fixture.GetProperty("track").GetString()!,
        fixture.GetProperty("artwork").GetString()!, fixture.GetProperty("verifiedPublic").GetBoolean());
    if (links.Track != fixture.GetProperty("expectedTrack").GetString() ||
        links.Artwork != fixture.GetProperty("expectedArtwork").GetString())
        throw new InvalidOperationException(fixture.GetProperty("name").GetString());
    count++;
}
Console.WriteLine($".NET Discord URL policy: {count} offline scenarios passed.");

// Exercise the real transport against a uniquely named local mock pipe, never Discord.
await RpcProtocolChecks.Run();
