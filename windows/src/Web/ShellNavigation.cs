using System;
using System.IO;

namespace DieCloud.Web;

internal enum ShellResourceKind { Document, Font, Media, Other }
internal enum ShellResponseKind { Document, Inline, Denied }

// Pure navigation policy shared by the WPF host and offline callback-order tests.
internal sealed class ShellNavigation(bool toolbar)
{
    internal string Origin { get; } = toolbar ? "https://toolbar.diecloud.invalid" : "https://body.diecloud.invalid";
    internal string Address => Origin + "/index.html";
    private ulong? _navigation;
    private bool _served, _completed, _scriptReady, _failed;
    internal bool IsReady => _served && _completed && _scriptReady && !_failed;

    internal bool AllowNavigation(string uri, ulong id, bool redirected)
    {
        if (_failed || redirected) return false;
        // The controller can still emit startup blank-page events. They are never
        // trusted bridge documents and cannot consume the intended navigation ID.
        if (uri == "about:blank" && !_navigation.HasValue) return true;
        if (uri != Address || _navigation.HasValue) return false;
        _navigation = id;
        return true;
    }

    internal ShellResponseKind DecideResource(string uri, string method, ShellResourceKind kind)
    {
        if (_failed || method != "GET") return ShellResponseKind.Denied;
        if (uri == Address && kind == ShellResourceKind.Document) return ShellResponseKind.Document;
        if (kind == ShellResourceKind.Document && uri == "about:blank" && !_navigation.HasValue)
            return ShellResponseKind.Inline;
        if (kind == ShellResourceKind.Font && uri.StartsWith("data:font/woff2;", StringComparison.OrdinalIgnoreCase))
            return ShellResponseKind.Inline;
        if (!toolbar && kind == ShellResourceKind.Media && uri.StartsWith("blob:" + Origin + "/", StringComparison.Ordinal))
            return ShellResponseKind.Inline;
        return ShellResponseKind.Denied;
    }

    internal void DocumentServed() => _served = true;

    internal bool TrustedSource(string? source, string? current) =>
        !_failed && _navigation.HasValue && _served && source == Address && current == Address;

    internal void ScriptReady() => _scriptReady = true;

    // Unrelated / cancelled navigations cannot make the real document fail or succeed.
    internal ShellLoadException? NavigationCompleted(ulong id, bool succeeded, int webError, int httpStatus)
    {
        if (_navigation != id || _failed || _completed) return null;
        if (!succeeded || !_served || httpStatus >= 400)
        {
            _failed = true;
            return new ShellLoadException(ShellLoadStage.Navigation, webError, httpStatus, _served);
        }
        _completed = true;
        return null;
    }

    internal ShellLoadException StartupTimeout() =>
        new(!_navigation.HasValue ? ShellLoadStage.NavigationNotStarted :
            !_served ? ShellLoadStage.DocumentNotServed :
            !_completed ? ShellLoadStage.NavigationIncomplete : ShellLoadStage.ReadyMissing);
}

internal enum ShellLoadStage
{
    Resource, Navigation, NavigationNotStarted, DocumentNotServed, NavigationIncomplete,
    ReadyMissing, Renderer, Script, UntrustedSource
}

// Only fixed stage names and numeric SDK statuses enter the public diagnostic, not URLs,
// filesystem paths, request details, profiles or browser/exception messages.
internal sealed class ShellLoadException(ShellLoadStage stage, int webError = 0, int httpStatus = 0, bool served = false)
    : IOException("Local DieCloud shell failed.")
{
    internal string Detail => $"{stage} · WebError={webError} · HTTP={httpStatus} · served={(served ? 1 : 0)}";
}
