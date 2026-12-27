using System;
using System.IO;
using System.Runtime.InteropServices;

namespace DieCloud.Web;

// Pure failure policy. An installation hint is never used to block a real browser launch.
internal enum WebViewIssue { RuntimeAbsent, RuntimeUnavailable, Loader, Access, ProfileBusy, Incompatible, Initialization }
internal enum DiscoveryState { Found, Missing, Unknown }
internal readonly record struct WebViewEvidence(DiscoveryState Sdk, string? Version, bool? Registered, bool Override);
internal readonly record struct WebViewFailure(WebViewIssue Issue, string Guidance, string Diagnostic)
{
    internal string Description => Guidance + "\n" + Diagnostic;
}

internal static class WebViewStartupPolicy
{
    internal static string? LoaderFolder(string directory, Architecture process, Func<string, bool> exists)
    {
        string? rid = process switch { Architecture.X64 => "win-x64", Architecture.Arm64 => "win-arm64", _ => null };
        if (rid == null) return null;
        var native = Path.Combine(directory, "runtimes", rid, "native");
        return exists(Path.Combine(native, "WebView2Loader.dll")) ? native :
            exists(Path.Combine(directory, "WebView2Loader.dll")) ? directory : null;
    }

    internal static bool IsVersion(string? value) =>
        Version.TryParse(value, out var version) && version.Major > 0;

    internal static WebViewFailure Explain(Exception? error, WebViewEvidence discovery, string process, string stage,
        Func<Exception, bool> isMissingRuntime)
    {
        bool missing = false;
        Exception? cause = error;
        WebViewIssue? specific = null;
        for (var e = error; e != null; e = e.InnerException)
        {
            missing |= isMissingRuntime(e);
            var hr = (uint)e.HResult;
            WebViewIssue? kind = e switch
            {
                DllNotFoundException or BadImageFormatException or EntryPointNotFoundException => WebViewIssue.Loader,
                System.IO.FileNotFoundException f when f.FileName?.StartsWith("Microsoft.Web.WebView2", StringComparison.OrdinalIgnoreCase) == true => WebViewIssue.Loader,
                UnauthorizedAccessException or System.Security.SecurityException => WebViewIssue.Access,
                NotImplementedException => WebViewIssue.Incompatible,
                _ when hr is 0x8007007E or 0x8007007F or 0x800700C1 or 0x8007000B => WebViewIssue.Loader,
                _ when hr == 0x80070005 => WebViewIssue.Access,
                _ when hr is 0x80070020 or 0x80070021 or 0x8007139F => WebViewIssue.ProfileBusy,
                _ when hr is 0x80004002 or 0x80004001 => WebViewIssue.Incompatible,
                _ => null
            };
            cause = e;
            if (kind.HasValue) { specific = kind; break; }
        }
        var issue = specific ?? (missing
            ? discovery.Sdk == DiscoveryState.Missing && discovery.Registered == false && !discovery.Override
                ? WebViewIssue.RuntimeAbsent : WebViewIssue.RuntimeUnavailable
            : WebViewIssue.Initialization);
        var guidance = issue switch
        {
            WebViewIssue.RuntimeAbsent => "Не найден Microsoft Edge WebView2 Runtime. На сайте Microsoft выбери Evergreen Bootstrapper, запусти скачанный установщик и нажми «Попробовать снова».",
            WebViewIssue.RuntimeUnavailable when discovery.Override => "Проверь заданный в Windows путь или канал WebView2. Переопределение не дало запустить среду; повторная установка может не помочь.",
            WebViewIssue.RuntimeUnavailable => "Загрузчик не смог открыть WebView2. Если среда уже установлена, проверь её обновление или восстановление, затем повтори запуск.",
            WebViewIssue.Loader => "Не загрузился компонент приложения. Распакуй весь ZIP в одну папку или восстанови DieCloud установщиком для своей архитектуры Windows. Не скачивай DLL отдельно.",
            WebViewIssue.Access => "Windows отказала в доступе. Проверь право записи в %LOCALAPPDATA%\\DieCloud и ограничения политики Windows. Не удаляй профиль.",
            WebViewIssue.ProfileBusy => "Профиль занят или параметры запущенного браузера не совпадают. Закрой другие экземпляры DieCloud, подожди несколько секунд и попробуй снова. Данные удалять не нужно.",
            WebViewIssue.Incompatible => "Браузер или компонент приложения не поддерживает нужный интерфейс. Обнови Evergreen WebView2 Runtime и заново запусти DieCloud.",
            _ => "Интерфейс не запустился. Попробуй снова; если ошибка повторится, передай в поддержку код ниже."
        };
        var sdk = discovery.Version ?? discovery.Sdk.ToString();
        var pv = discovery.Registered switch { true => "yes", false => "no", null => "?" };
        var detail = cause is null ? "renderer-exit" : $"{cause.GetType().Name} 0x{cause.HResult:X8}";
        if (cause is ShellLoadException shell) detail += " · " + shell.Detail;
        return new(issue, guidance, $"{stage} · {process} · SDK: {sdk} · pv: {pv} · {detail}");
    }
}
