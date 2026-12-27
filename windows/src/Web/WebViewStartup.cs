using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Security;
using System.Threading.Tasks;
using Microsoft.Win32;
using Microsoft.Web.WebView2.Core;

namespace DieCloud.Web;

internal static class WebViewStartup
{
    internal const string DownloadPage = "https://developer.microsoft.com/microsoft-edge/webview2/#download";
    private const string RuntimeKey = @"SOFTWARE\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}";
    internal static CoreWebView2EnvironmentOptions Options()
    {
        // Never look for native DLLs in the caller's working directory or system PATH.
        // Match the process, not the OS (an x64 app may be emulated on ARM64).
        var folder = WebViewStartupPolicy.LoaderFolder(AppContext.BaseDirectory, RuntimeInformation.ProcessArchitecture,
            File.Exists) ?? throw new DllNotFoundException("WebView2Loader.dll");
        if (!_loaderConfigured)
        {
            try { CoreWebView2Environment.SetLoaderDllFolderPath(folder); }
            catch (InvalidOperationException) { /* SDK has already loaded its native module. */ }
            _loaderConfigured = true;
        }
        return new() { ReleaseChannels = CoreWebView2ReleaseChannels.Stable };
    }
    private static bool _loaderConfigured; // Startup and recovery run on the WPF dispatcher.

    internal static async Task<CoreWebView2Environment> CreateAsync(string profile, CoreWebView2EnvironmentOptions? options = null)
    {
        try { return await CoreWebView2Environment.CreateAsync(null, profile, options ?? Options()); }
        catch (COMException ex) when (ex.HResult == unchecked((int)0x80070002))
        {
            // ERROR_FILE_NOT_FOUND is a Runtime discovery result only at environment creation.
            throw new WebView2RuntimeNotFoundException(ex);
        }
    }

    private static bool? IsRegistered()
    {
        bool unreadable = false;
        foreach (var hive in new[] { RegistryHive.LocalMachine, RegistryHive.CurrentUser })
        foreach (var view in Environment.Is64BitOperatingSystem
                     ? new[] { RegistryView.Registry32, RegistryView.Registry64 } : new[] { RegistryView.Registry32 })
        {
            try
            {
                using var root = RegistryKey.OpenBaseKey(hive, view);
                using var key = root.OpenSubKey(RuntimeKey);
                if (WebViewStartupPolicy.IsVersion(key?.GetValue("pv") as string)) return true;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException)
            { unreadable = true; }
        }
        return unreadable ? null : false;
    }

    internal static WebViewFailure Explain(Exception? failure, string stage)
    {
        DiscoveryState sdk = DiscoveryState.Unknown;
        string? version = null;
        try
        {
            var result = CoreWebView2Environment.GetAvailableBrowserVersionString(null, Options());
            if (WebViewStartupPolicy.IsVersion(result)) { version = result; sdk = DiscoveryState.Found; }
        }
        catch (WebView2RuntimeNotFoundException) { sdk = DiscoveryState.Missing; }
        catch (Exception ex) when (ex is not OutOfMemoryException) { /* A probe error is not proof of absence. */ }
        bool configured = !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WEBVIEW2_BROWSER_EXECUTABLE_FOLDER"))
            || !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("WEBVIEW2_RELEASE_CHANNELS"));
        var evidence = new WebViewEvidence(sdk, version, IsRegistered(), configured);
        return WebViewStartupPolicy.Explain(failure, evidence, RuntimeInformation.ProcessArchitecture.ToString(), stage,
            e => e is WebView2RuntimeNotFoundException);
    }
}
