import AppKit
import Network
import WebKit

/// Only this WebView can navigate to SoundCloud. It does not get the local
/// settings bridge, user credentials or saved server list.
final class PlayerWebView: WKWebView, WKNavigationDelegate, WKUIDelegate {
    let nowPlaying = NowPlayingController()
    var onError: ((String) -> Void)?
    var onEngineState: ((Bool) -> Void)?
    var onNotice: ((String) -> Void)?
    private let settings: SettingsState
    private var ruleList: WKContentRuleList?
    private var compiledRules = false
    private var routeAllowed = false
    private var retryWork: DispatchWorkItem?
    private var retryIndex = 0
    private var failedPage: URL?
    private var lastCrash = Date.distantPast
    private var needsFreshScript = true
    private static let engineSource: String = {
        guard let url = Bundle.main.url(forResource: "theme-engine", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return source
    }()

    init(settings: SettingsState) {
        self.settings = settings
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Profile.temporary ? .nonPersistent() : .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.preferences.isElementFullscreenEnabled = true
        config.mediaTypesRequiringUserActionForPlayback = []
        super.init(frame: .zero, configuration: config)
        nowPlaying.register(on: config.userContentController)
        navigationDelegate = self
        uiDelegate = self
        translatesAutoresizingMaskIntoConstraints = false
        allowsBackForwardNavigationGestures = true
        underPageBackgroundColor = NativeTheme.canvas
        identifier = NSUserInterfaceItemIdentifier("player")
        updateDocumentScript()
    }

    required init?(coder: NSCoder) { nil }

    func prepare() {
        AdBlockService.compile { [weak self] list in
            DispatchQueue.main.async {
                guard let self else { return }
                self.ruleList = list
                self.compiledRules = true
                self.syncBlocker()
                if self.routeAllowed { self.home() }
            }
        }
        if Self.engineSource.isEmpty { onEngineState?(false) }
    }

    func syncBlocker() {
        let controller = configuration.userContentController
        controller.removeAllContentRuleLists()
        guard settings.value(for: "adBlock") else { return }
        if let ruleList { controller.add(ruleList) }
        else if compiledRules { onNotice?("Не удалось включить сетевую блокировку рекламы.") }
    }

    func suspendRoute() {
        nowPlaying.clearDiscordPlayback()
        routeAllowed = false
        cancelRetries()
        stopLoading()
        pauseAllMediaPlayback()
        // Leave the proxy in place if its process exits. Only an explicit user
        // choice can allow direct traffic again.
    }

    func allowRoute(port: Int?) {
        let store = configuration.websiteDataStore
        if let port {
            guard let raw = UInt16(exactly: port), raw > 0, let validPort = NWEndpoint.Port(rawValue: raw) else { return }
            let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: validPort)
            var proxy = ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)
            proxy.allowFailover = false
            store.proxyConfigurations = [proxy]
        } else {
            store.proxyConfigurations = []
        }
        nowPlaying.updateProxy(enabled: port != nil, port: port ?? 0)
        routeAllowed = true
        if compiledRules { retry() }
    }

    func home() {
        guard routeAllowed, compiledRules else { return }
        cancelRetries()
        failedPage = nil
        navigate(to: AppConfig.homeURL)
    }

    private func navigate(to url: URL) {
        updateDocumentScript()
        #if DIECLOUD_UI_SMOKE
        loadFileURL(AppConfig.homeURL, allowingReadAccessTo: AppConfig.homeURL)
        #else
        load(URLRequest(url: url))
        #endif
    }

    func retry() {
        guard routeAllowed, compiledRules else { return }
        cancelRetries()
        onError?("")
        if let failedPage { navigate(to: failedPage) }
        else if url != nil { updateDocumentScript(); reload() }
        else { home() }
    }

    private func cancelRetries() {
        retryWork?.cancel()
        retryWork = nil
        retryIndex = 0
    }

    func shutdown() {
        routeAllowed = false
        cancelRetries()
        stopLoading()
        nowPlaying.unregister()
    }

    func performPlayerAction(_ source: String) {
        guard routeAllowed, AppConfig.isSoundCloudPage(url) else { return }
        evaluateJavaScript(source) { [weak self] _, error in
            if error != nil { self?.onNotice?("Команда плеера недоступна на этой странице.") }
        }
    }

    func markSettingsChanged() { needsFreshScript = true }

    func syncSettings() {
        markSettingsChanged()
        guard routeAllowed, AppConfig.isSoundCloudPage(url) else { return }
        callAsyncJavaScript("""
            if (!window.__diecloude?.setAll) return false;
            window.__diecloude.setAll(values);
            return true;
            """, arguments: ["values": settings.engineValues], in: nil, in: .page) { [weak self] result in
            guard let self, AppConfig.isSoundCloudPage(self.url), !self.isLoading else { return }
            if (try? result.get()) as? Bool != true { self.onEngineState?(false) }
        }
    }

    // Refresh the document-start snapshot only at navigation. A slider drag
    // should not serialize the entire theme engine dozens of times per second.
    private func updateDocumentScript() {
        guard needsFreshScript else { return }
        needsFreshScript = false
        let controller = configuration.userContentController
        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(source: featureSource(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
    }

    private func featureSource() -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: settings.engineValues),
              let json = String(data: data, encoding: .utf8) else { return "" }
        let source = Self.engineSource.replacingOccurrences(of: "__SETTINGS__", with: json)
        #if DIECLOUD_UI_SMOKE
        return source
        #else
        return """
        (() => {
          const url = new URL(window.location.href);
          if (url.protocol !== 'https:' || url.port || url.username || url.password) return;
          \(source)
        })();
        """
        #endif
    }

    private func allows(_ target: URL?) -> Bool {
        guard routeAllowed else { return false }
        #if DIECLOUD_UI_SMOKE
        return AppConfig.isSoundCloudPage(target)
        #else
        // Authentication may cross domains. Never forward unknown schemes to the OS.
        guard let scheme = target?.scheme?.lowercased() else { return false }
        return ["https", "http", "about", "blob"].contains(scheme)
        #endif
    }

    func webView(_ view: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, allows(action.request.url) { load(action.request) }
        return nil
    }

    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == true { updateDocumentScript() }
        decisionHandler(allows(action.request.url) ? .allow : .cancel)
    }

    func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
        guard routeAllowed else { return }
        nowPlaying.clearDiscordPlayback()
        failedPage = nil
        cancelRetries()
        onError?("")
    }

    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
        guard routeAllowed, AppConfig.isSoundCloudPage(url) else { return }
        evaluateJavaScript("typeof window.__diecloude?.setAll == 'function'") { [weak self] result, _ in
            guard let self, AppConfig.isSoundCloudPage(self.url) else { return }
            if result as? Bool == true { self.syncSettings() }
            else {
                self.evaluateJavaScript(self.featureSource()) { [weak self] _, _ in self?.syncSettings() }
            }
        }
    }

    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failed(error as NSError)
    }

    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failed(error as NSError)
    }

    func webViewWebContentProcessDidTerminate(_ view: WKWebView) {
        guard routeAllowed else { return }
        nowPlaying.clearDiscordPlayback()
        if Date().timeIntervalSince(lastCrash) < 30 {
            onError?("Не удалось восстановить страницу SoundCloud. Попробуйте ещё раз.")
        } else {
            lastCrash = Date()
            retry()
        }
    }

    private func failed(_ error: NSError) {
        guard routeAllowed, error.code != NSURLErrorCancelled, error.code != 102 else { return }
        retryWork?.cancel()
        if let address = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL, AppConfig.isSoundCloudPage(address) {
            failedPage = address
        }
        onError?(error.localizedDescription)
        let delays = [3, 8, 20]
        let recoverable = [NSURLErrorNotConnectedToInternet, NSURLErrorCannotConnectToHost, NSURLErrorTimedOut,
                           NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed]
        guard error.domain == NSURLErrorDomain, recoverable.contains(error.code), retryIndex < delays.count,
              let address = failedPage else { return }
        // Never probe the website through URLSession, which bypasses WebKit's per-app proxy.
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.routeAllowed, !self.isLoading else { return }
            self.navigate(to: address)
        }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delays[retryIndex]), execute: work)
        retryIndex += 1
    }
}
