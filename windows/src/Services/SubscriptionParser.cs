using System;
using System.Collections.Generic;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using DieCloud.Models;

namespace DieCloud.Services;

public static class SubscriptionParser
{
    private static readonly HttpClient HttpClient = new(new HttpClientHandler { UseCookies = false })
    {
        Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = 2 * 1024 * 1024
    };

    public static async Task<string> FetchTextAsync(string urlOrKey, CancellationToken token = default)
    {
        var trimmed = urlOrKey.Trim();
        if (trimmed.StartsWith("http://", StringComparison.OrdinalIgnoreCase) ||
            trimmed.StartsWith("https://", StringComparison.OrdinalIgnoreCase))
        {
            if (!Uri.TryCreate(trimmed, UriKind.Absolute, out var url) || url.UserInfo.Length != 0)
                throw new FormatException("Некорректная ссылка подписки.");
            var bytes = await HttpClient.GetByteArrayAsync(url, token).ConfigureAwait(false);
            return DecodeText(bytes);
        }
        return DecodeText(Encoding.UTF8.GetBytes(trimmed));
    }

    public static string DecodeText(byte[] data)
    {
        var text = Encoding.UTF8.GetString(data).Trim();
        if (text.Contains("://")) return text;

        try
        {
            var normalized = string.Concat(text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).Replace("-", "+").Replace("_", "/");
            int pad = (4 - normalized.Length % 4) % 4;
            if (pad > 0) normalized += new string('=', pad);

            var decodedBytes = Convert.FromBase64String(normalized);
            var decodedStr = Encoding.UTF8.GetString(decodedBytes);
            if (decodedStr.Contains("://")) return decodedStr;
        }
        catch (FormatException) { }

        return text;
    }

    public static List<VPNServer> Parse(string text)
    {
        var servers = new List<VPNServer>();
        var lines = text.Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries);

        foreach (var rawLine in lines)
        {
            var line = rawLine.Trim();
            if (string.IsNullOrEmpty(line) || line.StartsWith("#") || Encoding.UTF8.GetByteCount(line) > 65536) continue;

            var server = ParseLine(line);
            if (server != null)
            {
                servers.Add(server);
            }
        }
        return servers;
    }

    internal static VPNServer? ParseLegacyVlessServer(string config)
    {
        // v5.0.0 accepted vless:// and raw Xray JSON. Import a single well-formed URI only,
        // never run arbitrary legacy Xray routing/listener configuration as a side effect of load.
        var line = config.Trim();
        if (!line.StartsWith("vless://", StringComparison.OrdinalIgnoreCase)
            || line.Contains('\r') || line.Contains('\n')
            || !Uri.TryCreate(line, UriKind.Absolute, out var uri)
            || string.IsNullOrWhiteSpace(uri.UserInfo) || uri.Port <= 0)
            return null;
        return ParseLine(line);
    }

    internal static VPNServer? ParseLine(string line)
    {
        if (line.StartsWith("vmess://", StringComparison.OrdinalIgnoreCase))
        {
            return ParseVMess(line);
        }

        try
        {
            if (!Uri.TryCreate(line, UriKind.Absolute, out var uri)) return null;
            var scheme = uri.Scheme.ToLowerInvariant();
            if (scheme != "vless" && scheme != "trojan" && scheme != "socks") return null;

            var host = uri.DnsSafeHost;
            var port = uri.Port > 0 ? uri.Port : (scheme == "socks" ? 1080 : 443);
            if (string.IsNullOrEmpty(host) || uri.Port == 0 || (scheme != "socks" && string.IsNullOrWhiteSpace(uri.UserInfo))) return null;

            string name = "";
            if (!string.IsNullOrEmpty(uri.Fragment))
            {
                var unescaped = Uri.UnescapeDataString(uri.Fragment.TrimStart('#'));
                if (!string.IsNullOrWhiteSpace(unescaped)) name = unescaped;
            }

            return new VPNServer
            {
                Name = name,
                Scheme = scheme,
                Host = host,
                Port = port,
                RawURI = line
            };
        }
        catch
        {
            return null;
        }
    }

    private static VPNServer? ParseVMess(string line)
    {
        try
        {
            var encoded = line["vmess://".Length..].Trim();
            var normalized = encoded.Replace("-", "+").Replace("_", "/");
            int pad = (4 - normalized.Length % 4) % 4;
            if (pad > 0) normalized += new string('=', pad);

            var jsonBytes = Convert.FromBase64String(normalized);
            var json = Encoding.UTF8.GetString(jsonBytes);

            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            var host = root.TryGetProperty("add", out var addProp) ? addProp.GetString() ?? "" : "";
            if (string.IsNullOrEmpty(host)) return null;

            if (!root.TryGetProperty("id", out var id) || string.IsNullOrWhiteSpace(id.GetString())) return null;
            int port = 443;
            if (root.TryGetProperty("port", out var portProp))
            {
                if (portProp.ValueKind == JsonValueKind.Number) port = portProp.GetInt32();
                else if (portProp.ValueKind == JsonValueKind.String && int.TryParse(portProp.GetString(), out var p)) port = p;
                else return null;
            }
            if (port is < 1 or > 65535) return null;

            var name = root.TryGetProperty("ps", out var psProp) ? psProp.GetString() : null;
            if (string.IsNullOrWhiteSpace(name)) name = "";

            return new VPNServer
            {
                Name = name,
                Scheme = "vmess",
                Host = host,
                Port = port,
                RawURI = line
            };
        }
        catch
        {
            return null;
        }
    }
}
