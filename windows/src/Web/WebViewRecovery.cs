using System;
using System.Threading;
using System.Threading.Tasks;

namespace DieCloud.Web;

internal enum WebViewRecoveryAction { None, Navigate, ReplaceBrowser }

// One instance per WebView. CoreWebView2 raises its callbacks on the owner STA.
// The exit notification can precede ProcessFailed; keep it identified by PID.
internal sealed class WebViewRecovery
{
    private readonly TaskCompletionSource _browserExited = new(TaskCreationOptions.RunContinuationsAsynchronously);
    private uint _browserPid;

    public WebViewRecoveryAction Action { get; private set; }

    public void ObserveBrowser(uint pid) => _browserPid = pid;

    public bool ReportRendererFailure()
    {
        if (Action != WebViewRecoveryAction.None) return false;
        Action = WebViewRecoveryAction.Navigate;
        return true;
    }

    public bool ReportBrowserFailure()
    {
        if (Action == WebViewRecoveryAction.ReplaceBrowser) return false;
        Action = WebViewRecoveryAction.ReplaceBrowser;
        return true;
    }

    public bool ConfirmBrowserExit(uint pid) =>
        pid != 0 && pid == _browserPid && _browserExited.TrySetResult();

    public bool TryBeginNavigation()
    {
        if (Action == WebViewRecoveryAction.ReplaceBrowser) return false;
        Action = WebViewRecoveryAction.None;
        return true;
    }

    public bool CanContinueBrowserRetry(bool isClosing, CancellationToken lifetime, bool isCurrentBridge) =>
        !isClosing && !lifetime.IsCancellationRequested && isCurrentBridge
        && Action == WebViewRecoveryAction.ReplaceBrowser;

    public static bool CanOpenReplacement(bool usesLocalProxy, bool localProxyRunning) =>
        !usesLocalProxy || localProxyRunning;

    public async Task<bool> WaitForBrowserExitAsync(TimeSpan timeout, CancellationToken lifetime)
    {
        if (Action != WebViewRecoveryAction.ReplaceBrowser) return false;
        try
        {
            await _browserExited.Task.WaitAsync(timeout, lifetime).ConfigureAwait(false);
            return true;
        }
        catch (TimeoutException) { return false; }
    }
}
