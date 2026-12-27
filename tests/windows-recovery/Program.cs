using DieCloud.Web;
using System.Runtime.InteropServices;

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

var registered = new WebViewEvidence(DiscoveryState.Found, "144.0.1.2", true, false);
var absent = new WebViewEvidence(DiscoveryState.Missing, null, false, false);
var notFound = new ApplicationException("fixture");
WebViewIssue Issue(Exception? e, WebViewEvidence ev) =>
    WebViewStartupPolicy.Explain(e, ev, "X64", "shell", err => ReferenceEquals(err, notFound)).Issue;
Check(Issue(notFound, absent) == WebViewIssue.RuntimeAbsent);
Check(Issue(notFound, absent with { Registered = true }) == WebViewIssue.RuntimeUnavailable);
Check(Issue(notFound, absent with { Registered = null }) == WebViewIssue.RuntimeUnavailable);
Check(Issue(notFound, absent with { Override = true }) == WebViewIssue.RuntimeUnavailable);
Check(Issue(notFound, absent with { Sdk = DiscoveryState.Unknown }) == WebViewIssue.RuntimeUnavailable);
Check(Issue(notFound, registered) == WebViewIssue.RuntimeUnavailable);
Check(Issue(new DllNotFoundException(), absent) == WebViewIssue.Loader);
Check(Issue(new BadImageFormatException(), registered) == WebViewIssue.Loader);
Check(Issue(new InvalidOperationException("wrapper", new DllNotFoundException()), registered) == WebViewIssue.Loader);
Check(Issue(new UnauthorizedAccessException(), registered) == WebViewIssue.Access);
Check(Issue(new COMException("", unchecked((int)0x80070020)), registered) == WebViewIssue.ProfileBusy);
Check(Issue(new COMException("", unchecked((int)0x8007139F)), registered) == WebViewIssue.ProfileBusy);
Check(Issue(new COMException("", unchecked((int)0x80004002)), registered) == WebViewIssue.Incompatible);
Check(Issue(new TimeoutException(), registered) == WebViewIssue.Initialization);
Check(Issue(new FileNotFoundException(), absent) == WebViewIssue.Initialization);
Check(Issue(null, absent) == WebViewIssue.Initialization);
var diagnostic = WebViewStartupPolicy.Explain(new UnauthorizedAccessException("sensitive"), registered, "Arm64",
    "player", _ => false).Diagnostic;
Check(diagnostic.Contains("0x80070005") && diagnostic.Contains("144.0.1.2") && diagnostic.Contains("Arm64")
    && !diagnostic.Contains("sensitive"));
Check(!WebViewStartupPolicy.IsVersion("0.0.0.0") && !WebViewStartupPolicy.IsVersion(null)
    && !WebViewStartupPolicy.IsVersion("144.0.0.0 beta") && WebViewStartupPolicy.IsVersion("144.0.1.2"));
foreach (var (process, rid) in new[] { (Architecture.X64, "win-x64"), (Architecture.Arm64, "win-arm64") })
{
    var root = Path.GetFullPath("fixture-app");
    var native = Path.Combine(root, "runtimes", rid, "native");
    string? Select(Func<string, bool> exists) => WebViewStartupPolicy.LoaderFolder(root, process, exists);
    Check(Select(_ => true) == native);
    Check(Select(p => p == Path.Combine(native, "WebView2Loader.dll")) == native);
    Check(Select(p => p == Path.Combine(root, "WebView2Loader.dll")) == root);
    Check(Select(_ => false) == null);
}
Console.WriteLine($"{count} recovery and WebView2 startup contract checks passed (offline fixtures).");

// Regression for the reported existing-runtime / InvalidDataException failure path.
// The old "first event only" gate rejected the actual navigation after an unrelated
// starting event, then treated OperationCanceled for any navigation as shell failure.
foreach (bool toolbar in new[] { true, false })
{
    var nav = new ShellNavigation(toolbar);
    bool oldInitial = true;
    bool LegacyAllow(string uri) { bool accept = oldInitial && uri == "about:blank"; oldInitial = false; return accept; }
    Check(!LegacyAllow("https://blocked.invalid/") && !LegacyAllow("about:blank"));
    Check(!nav.AllowNavigation("https://blocked.invalid/", 1, false));
    Check(nav.AllowNavigation("about:blank", 2, false));
    Check(nav.NavigationCompleted(1, false, 14, 0) == null);
    Check(nav.AllowNavigation(nav.Address, 3, false));
    Check(nav.NavigationCompleted(2, false, 14, 0) == null && !nav.IsReady);
    Check(!nav.AllowNavigation(nav.Address, 4, false)); // reload / unwanted navigation
    Check(!nav.AllowNavigation("https://blocked.invalid/", 3, true)); // redirect
    Check(!nav.AllowNavigation("about:blank", 5, false));
    Check(!nav.TrustedSource(nav.Address, nav.Address)); // before local bytes served
    Check(nav.DecideResource(nav.Address, "GET", ShellResourceKind.Document) == ShellResponseKind.Document);
    foreach (var (url, method, kind) in new[] {
        (nav.Address + "?foo", "GET", ShellResourceKind.Document),
        (nav.Address + "#foo", "GET", ShellResourceKind.Document),
        (nav.Origin + "/other.html", "GET", ShellResourceKind.Document),
        (nav.Address, "POST", ShellResourceKind.Document),
        (nav.Address, "GET", ShellResourceKind.Other),
        ("https://soundcloud.com/", "GET", ShellResourceKind.Document),
        ("file:///C:/Users/data", "GET", ShellResourceKind.Document),
        ("data:text/html,test", "GET", ShellResourceKind.Document),
        ("blob:https://other.invalid/id", "GET", ShellResourceKind.Media),
        ("blob:" + nav.Origin + "/id", "GET", ShellResourceKind.Other)
    }) Check(nav.DecideResource(url, method, kind) == ShellResponseKind.Denied);
    Check(nav.DecideResource("data:font/woff2;base64,abc", "GET", ShellResourceKind.Font) == ShellResponseKind.Inline);
    Check(nav.DecideResource("blob:" + nav.Origin + "/id", "GET", ShellResourceKind.Media) ==
        (toolbar ? ShellResponseKind.Denied : ShellResponseKind.Inline));
    nav.DocumentServed();
    Check(nav.TrustedSource(nav.Address, nav.Address));
    Check(!nav.TrustedSource("about:blank", nav.Address) && !nav.TrustedSource(nav.Address, "about:blank"));
    Check(!nav.TrustedSource(new ShellNavigation(!toolbar).Address, nav.Address)); // separate origins
    if (toolbar)
    {
        nav.ScriptReady();
        Check(!nav.IsReady);
        Check(nav.NavigationCompleted(3, true, 0, 200) == null && nav.IsReady);
    }
    else
    {
        Check(nav.NavigationCompleted(3, true, 0, 200) == null && !nav.IsReady);
        Check(nav.StartupTimeout().Detail.Contains("ReadyMissing"));
        nav.ScriptReady();
        Check(nav.IsReady);
    }
    Check(nav.NavigationCompleted(4, false, 14, 0) == null && nav.IsReady);
}

var actualFailure = new ShellNavigation(false);
Check(actualFailure.AllowNavigation(actualFailure.Address, 7, false));
Check(actualFailure.StartupTimeout().Detail.Contains("DocumentNotServed"));
actualFailure.DocumentServed();
var navFailure = actualFailure.NavigationCompleted(7, false, 14, 0);
Check(navFailure?.Detail.Contains("WebError=14") == true && !actualFailure.IsReady);
Check(!actualFailure.TrustedSource(actualFailure.Address, actualFailure.Address));
Check(WebViewStartupPolicy.Explain(navFailure, registered, "X64", "shell", _ => false)
    .Diagnostic.Contains("WebError=14"));
var noResource = new ShellNavigation(true);
Check(noResource.AllowNavigation(noResource.Address, 1, false) &&
      noResource.NavigationCompleted(1, true, 0, 200) != null);
Console.WriteLine($"{count} Windows recovery, discovery, origin and navigation-event regression checks passed.");
