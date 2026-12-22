using System;
using System.IO;
using System.Text;
using System.Text.Json;
using DieCloud.Services;

const string baseUrl = "https://github.com/siemens33/DieCloud-MacOS/releases/download/";
using var document = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(AppContext.BaseDirectory, "fixtures.json")));
int count = 0;

Check(new UpdateVersion(5, 1, 0).DisplayVersion == "5.1", "Zero patch is not shown in the product label");
Check(new UpdateVersion(5, 0, 3).DisplayVersion == "5.0.3", "Historical non-zero patch remains visible");
count += 2;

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
