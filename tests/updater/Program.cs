using System;
using System.IO;
using System.Text;
using System.Text.Json;
using DieCloud.Services;

const string baseUrl = "https://github.com/siemens33/DieCloud-MacOS/releases/download/";
using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "fixtures.json")));
int count = 0;

Check(new UpdateVersion(5, 2, 0).DisplayVersion == "5.2.0", "Product label must show full release version");
Check(new UpdateVersion(5, 0, 3).DisplayVersion == "5.0.3", "Historical non-zero patch remains visible");
count += 2;

foreach (var (cpu, arch) in new[] { ("x64", UpdateArchitecture.X64), ("arm64", UpdateArchitecture.Arm64) })
{
    string setup = $"DieCloud-5.2.0-Setup-{cpu}.exe", portable = $"DieCloud-5.2.0-windows-{cpu}.zip";
    UpdatePackage? Pick(params string[] names)
    {
        var assets = Array.ConvertAll(names, name => new {
            name, state = "uploaded", size = 123, browser_download_url = $"{baseUrl}v5.2.0/{name}"
        });
        var json = JsonSerializer.SerializeToUtf8Bytes(new[] { new { draft = false, prerelease = false, tag_name = "v5.2.0", assets }});
        return UpdateReleasePolicy.Select(json, new UpdateVersion(5, 1, 0), arch).Package;
    }
    Check(Pick(portable, setup)?.AssetName == setup, "Prefer the versioned installer");
    Check(Pick(portable)?.AssetName == portable, "Accept the portable ZIP");
    Check(Pick(setup.Replace("5.2.0", "5.1.0"), portable.Replace("5.2.0", "5.2.1")) == null, "Reject an inconsistent release");
    count += 3;
}

foreach (var test in document.RootElement.GetProperty("versions").EnumerateArray())
{
    string? raw = test.GetProperty("raw").GetString();
    string? expected = test.GetProperty("normalized").GetString();
    string? actual = UpdateVersion.TryParse(raw, out var parsed) ? parsed.ToString() : null;
    Check(actual == expected, $"Version parsing: {raw}");
    count++;
}

foreach (var suite in document.RootElement.GetProperty("suites").EnumerateArray())
{
    byte[] releases = Encoding.UTF8.GetBytes(suite.GetProperty("releases").GetRawText());
    foreach (var test in suite.GetProperty("checks").EnumerateArray())
    {
        string? platform = test.GetProperty("platform").GetString();
        if (platform == "macos") continue;

        var architecture = platform switch
        {
            "windows-x64" => UpdateArchitecture.X64,
            "windows-arm64" => UpdateArchitecture.Arm64,
            "windows-other" => UpdateArchitecture.Unsupported,
            _ => throw new InvalidOperationException($"Unexpected platform {platform}")
        };
        Check(UpdateVersion.TryParse(test.GetProperty("current").GetString(), out var current), "Invalid current version fixture.");
        string context = $"{suite.GetProperty("name").GetString()}, {platform}, current {current}";
        var result = UpdateReleasePolicy.Select(releases, current, architecture);
        string expectedStatus = test.GetProperty("status").GetString()!;
        Check(result.Status.ToString().Equals(expectedStatus, StringComparison.OrdinalIgnoreCase), context);
        if (expectedStatus == "available")
        {
            string? tag = test.GetProperty("tag").GetString();
            string? asset = test.GetProperty("asset").GetString();
            Check(UpdateVersion.TryParse(tag, out var version), context + " version fixture");
            Check(result.Package is { } package &&
                package.Version == version && package.AssetName == asset &&
                package.Url.AbsoluteUri == $"{baseUrl}{tag}/{asset}", context + " package");
        }
        else Check(result.Package == null, context + " unexpected package");

        count++;
    }
}

try
{
    _ = UpdateReleasePolicy.Select("{}"u8.ToArray(), new UpdateVersion(5, 1, 0), UpdateArchitecture.X64);
    throw new InvalidOperationException("Non-array release response must fail.");
}
catch (JsonException) { count++; }

Console.WriteLine($".NET updater: {count} checks passed.");

static void Check(bool success, string message)
{
    if (!success) throw new InvalidOperationException(message);
}
