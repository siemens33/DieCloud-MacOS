using DieCloud.Web;

var shortWait = TimeSpan.FromMilliseconds(20);
var limit = TimeSpan.FromSeconds(2);
var count = 0;

void Check(bool ok)
{
    if (!ok) throw new InvalidOperationException($"Failed: check {count + 1}");
    count++;
}

var renderer = new WebViewRecovery();
Check(renderer.TryBeginNavigation() && renderer.Action == WebViewRecoveryAction.None);
Check(renderer.ReportRendererFailure() && !renderer.ReportRendererFailure() && renderer.Action == WebViewRecoveryAction.Navigate);
Check(renderer.TryBeginNavigation() && renderer.Action == WebViewRecoveryAction.None);
Check(renderer.ReportRendererFailure() && renderer.ReportBrowserFailure() &&
    !renderer.ReportRendererFailure() && !renderer.ReportBrowserFailure());
Check(!renderer.TryBeginNavigation() && renderer.Action == WebViewRecoveryAction.ReplaceBrowser);
Console.WriteLine("PASS renderer can retry; browser failure overrides renderer and never reuses the control");

var exitFirst = new WebViewRecovery();
exitFirst.ObserveBrowser(42);
Check(!exitFirst.ConfirmBrowserExit(0) && !exitFirst.ConfirmBrowserExit(41));
Check(exitFirst.ConfirmBrowserExit(42) && !exitFirst.ConfirmBrowserExit(42));
Check(!await exitFirst.WaitForBrowserExitAsync(shortWait, CancellationToken.None));
Check(exitFirst.ReportBrowserFailure() && await exitFirst.WaitForBrowserExitAsync(shortWait, CancellationToken.None));
Console.WriteLine("PASS event ordering: only matching PID authorizes recreation, even if exit arrived first");

var failureFirst = new WebViewRecovery();
failureFirst.ObserveBrowser(121);
Check(failureFirst.ReportBrowserFailure());
Check(!await failureFirst.WaitForBrowserExitAsync(shortWait, CancellationToken.None));
var nextAttempt = failureFirst.WaitForBrowserExitAsync(limit, CancellationToken.None);
Check(!nextAttempt.IsCompleted && failureFirst.ConfirmBrowserExit(121) && await nextAttempt);
var replacement = new WebViewRecovery();
replacement.ObserveBrowser(222);
Check(replacement.ReportBrowserFailure() && !replacement.ConfirmBrowserExit(121) &&
    !await replacement.WaitForBrowserExitAsync(shortWait, CancellationToken.None));
Console.WriteLine("PASS slow exit times out; explicit retry resumes; old PID cannot unlock new control");

using (var cts = new CancellationTokenSource())
{
    var waiting = replacement.WaitForBrowserExitAsync(limit, cts.Token);
    cts.Cancel();
    try { await waiting; throw new InvalidOperationException("Closing should cancel a waiting retry"); }
    catch (OperationCanceledException e) { Check(e.CancellationToken == cts.Token); }
}
Console.WriteLine("PASS closing cancels pending recovery");

using (var cts = new CancellationTokenSource())
{
    Check(await exitFirst.WaitForBrowserExitAsync(limit, cts.Token));
    Check(exitFirst.CanContinueBrowserRetry(false, cts.Token, true));
    Check(!exitFirst.CanContinueBrowserRetry(true, cts.Token, true));
    Check(!exitFirst.CanContinueBrowserRetry(false, cts.Token, false));
    Check(!new WebViewRecovery().CanContinueBrowserRetry(false, cts.Token, true));
    cts.Cancel();
    Check(!exitFirst.CanContinueBrowserRetry(false, cts.Token, true));
}
Console.WriteLine("PASS an exit that completed before closing/cancellation cannot replace a stale control");

Check(WebViewRecovery.CanOpenReplacement(false, false) && WebViewRecovery.CanOpenReplacement(false, true));
Check(!WebViewRecovery.CanOpenReplacement(true, false) && WebViewRecovery.CanOpenReplacement(true, true));
Console.WriteLine("PASS route preservation: a replacement cannot open while its bound proxy is stopped");
Console.WriteLine($"{count} Windows WebView recovery checks passed.");
