using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading;
using System.Threading.Tasks;
using DieCloud.Models;

namespace DieCloud.Services;

public sealed class XrayService : IDisposable
{
    // WebView2 binds once per browser session. Keep the chosen loopback port stable only
    // for the lifetime of this DieCloud process, including explicit route changes.
    public static int LocalHttpPort { get; private set; }
    private readonly object _processLock = new();
    private Process? _process;
    private bool _disposed;
    private readonly string _xrayPath = Path.Combine(AppContext.BaseDirectory, "xray.exe");
    public bool IsRunning
    {
        get
        {
            try { return _process is { HasExited: false }; }
            catch (InvalidOperationException) { return false; }
        }
    }
    public bool IsXrayInstalled => File.Exists(_xrayPath);
    internal event Action? UnexpectedExit;

    public Task<bool> EnsureXrayAvailableAsync() => Task.FromResult(IsXrayInstalled);
    public Task<bool> StartDirectModeAsync(CancellationToken token) => SwitchAsync(null, token);
    public Task<bool> StartAsync(VPNServer server, CancellationToken token) => SwitchAsync(server, token);

    // All process creation, termination and readiness waits happen off the WPF dispatcher.
    private Task<bool> SwitchAsync(VPNServer? server, CancellationToken token) => Task.Run(() =>
    {
        lock (_processLock)
        {
            if (_disposed || token.IsCancellationRequested || !IsXrayInstalled) return false;
            try
            {
                if (server != null && !MatchesProfile(server)) return false;
                if (!TryStop()) return false;
                using (var probe = new TcpListener(IPAddress.Loopback, LocalHttpPort))
                {
                    probe.ExclusiveAddressUse = true;
                    probe.Start();
                    LocalHttpPort = ((IPEndPoint)probe.LocalEndpoint).Port;
                }

                var config = GenerateConfig(server);
                if (config == null || token.IsCancellationRequested) return false;
                using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
                timeout.CancelAfter(TimeSpan.FromSeconds(3));
                var process = Process.Start(new ProcessStartInfo
                {
                    FileName = _xrayPath,
                    Arguments = "run -config stdin: -format json",
                    CreateNoWindow = true,
                    UseShellExecute = false,
                    RedirectStandardInput = true,
                    StandardInputEncoding = new UTF8Encoding(false)
                });
                if (process == null) return false;
                _process = process;
                // Private keys are passed over the owned pipe. No new plaintext config on disk.
                using (var input = process.StandardInput)
                    input.WriteAsync(config.AsMemory(), timeout.Token).GetAwaiter().GetResult();

                if (WaitForPort(process, timeout.Token) && !token.IsCancellationRequested && !process.HasExited)
                {
                    process.Exited += ProcessExited;
                    process.EnableRaisingEvents = true;
                    return true;
                }
            }
            catch (Exception ex) when (ex is IOException or OperationCanceledException or SocketException
                or System.ComponentModel.Win32Exception or InvalidOperationException or UnauthorizedAccessException)
            {
                Debug.WriteLine($"VPN change failed ({ex.GetType().Name}).");
            }
            TryStop();
            return false;
        }
    });

    internal static bool MatchesProfile(VPNServer server)
    {
        var parsed = SubscriptionParser.ParseLine(server.RawURI);
        return parsed != null && parsed.Scheme == server.Scheme && parsed.Host == server.Host && parsed.Port == server.Port;
    }

    private static bool WaitForPort(Process process, CancellationToken token)
    {
        while (!token.IsCancellationRequested && !process.HasExited)
        {
            try
            {
                using var client = new TcpClient();
                using var probe = CancellationTokenSource.CreateLinkedTokenSource(token);
                probe.CancelAfter(100);
                client.ConnectAsync(IPAddress.Loopback, LocalHttpPort, probe.Token).AsTask().GetAwaiter().GetResult();
                return true;
            }
            catch (Exception ex) when (ex is SocketException or OperationCanceledException) { }
            if (token.WaitHandle.WaitOne(50)) break;
        }
        return false;
    }

    private void ProcessExited(object? sender, EventArgs e)
    {
        lock (_processLock)
        {
            if (_disposed || _process == null || !ReferenceEquals(sender, _process)) return;
            _process.Dispose();
            _process = null;
        }
        UnexpectedExit?.Invoke();
    }

    private bool TryStop()
    {
        var process = _process;
        if (process == null) return true;
        try
        {
            process.Exited -= ProcessExited;
            if (!process.HasExited)
            {
                process.Kill(true);
                if (!process.WaitForExit(800))
                {
                    process.Exited += ProcessExited;
                    return false;
                }
            }
        }
        catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException)
        {
            Debug.WriteLine($"Could not stop the app's connection ({ex.GetType().Name}).");
            process.Exited += ProcessExited;
            return false;
        }
        process.Dispose();
        _process = null;
        return true;
    }

    public static async Task<int> MeasurePingAsync(VPNServer server, CancellationToken token)
    {
        if (server.Host.Length == 0 || server.Port is < 1 or > 65535) return 9999;
        var sw = Stopwatch.StartNew();
        try
        {
            using var client = new TcpClient();
            using var timeout = CancellationTokenSource.CreateLinkedTokenSource(token);
            timeout.CancelAfter(2500);
            await client.ConnectAsync(server.Host, server.Port, timeout.Token).ConfigureAwait(false);
            return (int)sw.ElapsedMilliseconds;
        }
        catch (Exception ex) when (ex is SocketException or OperationCanceledException or ArgumentException)
        {
            return 9999;
        }
    }

    internal static string? GenerateConfig(VPNServer? server)
    {
        try
        {
            var outbound = server == null
                ? new JsonObject { ["protocol"] = "freedom", ["tag"] = "direct" }
                : MatchesProfile(server) ? OutboundObject(server.RawURI) : null;
            if (outbound == null) return null;
            var root = new JsonObject
            {
                ["log"] = new JsonObject { ["loglevel"] = "warning" },
                ["inbounds"] = new JsonArray
                {
                    new JsonObject
                    {
                        ["listen"] = "127.0.0.1",
                        ["port"] = LocalHttpPort,
                        ["protocol"] = "http",
                        ["settings"] = new JsonObject { ["timeout"] = 30 }
                    }
                },
                ["outbounds"] = new JsonArray { outbound }
            };

            return root.ToJsonString(new JsonSerializerOptions { WriteIndented = true });
        }
        catch (Exception ex)
        {
            Debug.WriteLine($"Failed to generate Xray config ({ex.GetType().Name}).");
            return null;
        }
    }

    private static JsonObject? OutboundObject(string uri)
    {
        if (uri.StartsWith("vmess://", StringComparison.OrdinalIgnoreCase))
        {
            return VmessOutbound(uri);
        }

        if (!Uri.TryCreate(uri, UriKind.Absolute, out var c)) return null;
        var scheme = c.Scheme.ToLowerInvariant();
        var host = c.DnsSafeHost;
        var port = c.Port > 0 ? c.Port : (scheme == "socks" ? 1080 : 443);

        var query = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (!string.IsNullOrEmpty(c.Query))
        {
            foreach (var part in c.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries))
            {
                var kv = part.Split('=', 2);
                query[Uri.UnescapeDataString(kv[0])] = kv.Length > 1 ? Uri.UnescapeDataString(kv[1]) : "";
            }
        }
        string GetParam(string key, string fallback = "") => query.TryGetValue(key, out var v) ? v : fallback;

        var network = GetParam("type", "tcp");
        var security = GetParam("security", GetParam("tls") == "tls" ? "tls" : "none");

        var stream = new JsonObject
        {
            ["network"] = network,
            ["security"] = security
        };

        if (security is "tls" or "reality")
        {
            var tls = new JsonObject
            {
                ["serverName"] = GetParam("sni", host)
            };
            if (security == "reality")
            {
                tls["publicKey"] = GetParam("pbk", "");
                tls["shortId"] = GetParam("sid", "");
                tls["fingerprint"] = GetParam("fp", "chrome");
                stream["realitySettings"] = tls;
            }
            else
            {
                stream["tlsSettings"] = tls;
            }
        }

        if (network == "ws")
        {
            stream["wsSettings"] = new JsonObject
            {
                ["path"] = GetParam("path", "/"),
                ["headers"] = new JsonObject { ["Host"] = GetParam("host", host) }
            };
        }

        if (scheme == "vless")
        {
            var user = c.UserInfo;
            return new JsonObject
            {
                ["protocol"] = "vless",
                ["tag"] = "proxy",
                ["settings"] = new JsonObject
                {
                    ["vnext"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["address"] = host,
                            ["port"] = port,
                            ["users"] = new JsonArray
                            {
                                new JsonObject
                                {
                                    ["id"] = user,
                                    ["encryption"] = GetParam("encryption", "none"),
                                    ["flow"] = GetParam("flow", "")
                                }
                            }
                        }
                    }
                },
                ["streamSettings"] = stream
            };
        }

        if (scheme == "trojan")
        {
            var password = Uri.UnescapeDataString(c.UserInfo);
            return new JsonObject
            {
                ["protocol"] = "trojan",
                ["tag"] = "proxy",
                ["settings"] = new JsonObject
                {
                    ["servers"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["address"] = host,
                            ["port"] = port,
                            ["password"] = password
                        }
                    }
                },
                ["streamSettings"] = stream
            };
        }

        if (scheme == "socks")
        {
            return new JsonObject
            {
                ["protocol"] = "socks",
                ["tag"] = "proxy",
                ["settings"] = new JsonObject
                {
                    ["servers"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["address"] = host,
                            ["port"] = port
                        }
                    }
                }
            };
        }

        return null;
    }

    private static JsonObject? VmessOutbound(string uri)
    {
        try
        {
            var encoded = uri["vmess://".Length..].Trim();
            var normalized = encoded.Replace("-", "+").Replace("_", "/");
            int pad = (4 - normalized.Length % 4) % 4;
            if (pad > 0) normalized += new string('=', pad);

            var jsonBytes = Convert.FromBase64String(normalized);
            using var doc = JsonDocument.Parse(jsonBytes);
            var j = doc.RootElement;

            var host = j.TryGetProperty("add", out var add) ? add.GetString() ?? "" : "";
            var id = j.TryGetProperty("id", out var idProp) ? idProp.GetString() ?? "" : "";
            int port = 443;
            if (j.TryGetProperty("port", out var p))
            {
                if (p.ValueKind == JsonValueKind.Number) port = p.GetInt32();
                else if (p.ValueKind == JsonValueKind.String && int.TryParse(p.GetString(), out var parsedPort)) port = parsedPort;
            }

            var network = j.TryGetProperty("net", out var net) ? net.GetString() ?? "tcp" : "tcp";
            var tls = j.TryGetProperty("tls", out var tlsProp) ? tlsProp.GetString() ?? "" : "";

            var stream = new JsonObject
            {
                ["network"] = network,
                ["security"] = string.IsNullOrEmpty(tls) ? "none" : "tls"
            };
            if (!string.IsNullOrEmpty(tls))
            {
                stream["tlsSettings"] = new JsonObject
                {
                    ["serverName"] = j.TryGetProperty("sni", out var sni) ? sni.GetString() ?? host : host
                };
            }
            if (network == "ws")
            {
                stream["wsSettings"] = new JsonObject
                {
                    ["path"] = j.TryGetProperty("path", out var path) ? path.GetString() ?? "/" : "/",
                    ["headers"] = new JsonObject
                    {
                        ["Host"] = j.TryGetProperty("host", out var h) ? h.GetString() ?? host : host
                    }
                };
            }

            int alterId = 0;
            if (j.TryGetProperty("aid", out var aid))
            {
                if (aid.ValueKind == JsonValueKind.Number) alterId = aid.GetInt32();
                else if (aid.ValueKind == JsonValueKind.String && int.TryParse(aid.GetString(), out var parsedAid)) alterId = parsedAid;
            }

            return new JsonObject
            {
                ["protocol"] = "vmess",
                ["tag"] = "proxy",
                ["settings"] = new JsonObject
                {
                    ["vnext"] = new JsonArray
                    {
                        new JsonObject
                        {
                            ["address"] = host,
                            ["port"] = port,
                            ["users"] = new JsonArray
                            {
                                new JsonObject
                                {
                                    ["id"] = id,
                                    ["alterId"] = alterId,
                                    ["security"] = j.TryGetProperty("scy", out var scy) ? scy.GetString() ?? "auto" : "auto"
                                }
                            }
                        }
                    }
                },
                ["streamSettings"] = stream
            };
        }
        catch
        {
            return null;
        }
    }

    public void Dispose()
    {
        lock (_processLock)
        {
            _disposed = true;
            TryStop();
        }
    }
}
