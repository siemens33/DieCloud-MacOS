using System;
using System.Collections.Generic;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace DieCloud.Models;

public sealed class VPNServer
{
    public string Id { get; set; } = Guid.NewGuid().ToString();
    public string Name { get; set; } = "";
    public string Scheme { get; set; } = "";
    public string Host { get; set; } = "";
    public int Port { get; set; } = 443;
    public string RawURI { get; set; } = "";
    public int? PingMS { get; set; }

    // Round-trip optional fields from a newer version without exposing them to web content.
    [JsonExtensionData]
    public Dictionary<string, JsonElement>? AdditionalFields { get; set; }

    public string PingDisplay => PingMS.HasValue ? $"{PingMS.Value} ms" : "—";
    public string ProtocolDisplay => Scheme.ToUpperInvariant();
}
