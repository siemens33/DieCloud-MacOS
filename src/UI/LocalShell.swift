import AppKit
import WebKit

/// Local UI never shares a data store, origin, script handler or navigation
/// delegate with SoundCloud. Only the embedded HTML may speak to this bridge.
@MainActor
final class LocalShell: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    enum Role {
        case toolbar, panel

        var actions: Set<String> {
            switch self {
            case .toolbar:
                return ["back", "forward", "home", "reload", "toggleAdBlock",
                        "settings", "vpn", "drag", "maximize"]
            case .panel:
                return ["close", "set", "resetDesign", "updates", "welcomeDone", "cinematicDone", "cinematicMedia", "cinematicReplay", "retry", "bypass",
                        "vpn", "vpnImport", "vpnConnect", "vpnDisconnect", "vpnPing"]
            }
        }
    }

    private static let resource: String? = {
        guard let url = Bundle.main.url(forResource: "shell", withExtension: "html") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    let view: WKWebView
    let role: Role
    var onAction: ((String, [String: Any]) -> Void)?
    var onFailure: (() -> Void)?
    var onReady: (() -> Void)?
    private(set) var ready = false
    private var allowInitialLoad = false
    private var lastCrash = Date.distantPast
    private var didReportFailure = false

    init(_ role: Role) {
        self.role = role
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.preferences.isElementFullscreenEnabled = false
        if role == .panel {
            // The bundled local document alone may start its first-launch film.
            config.mediaTypesRequiringUserActionForPlayback = []
        }
        view = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(WeakScriptMessageHandler(target: self), name: "diecloud")
        view.navigationDelegate = self
        view.uiDelegate = self
        view.translatesAutoresizingMaskIntoConstraints = false
        view.underPageBackgroundColor = NativeTheme.canvas
        view.setAccessibilityLabel(role == .toolbar ? "Панель DieCloud" : "Настройки DieCloud")
        view.identifier = NSUserInterfaceItemIdentifier(role == .toolbar ? "toolbar" : "panel")
    }

    func load() {
        guard let html = Self.resource, !html.isEmpty else { fail(); return }
        ready = false
        allowInitialLoad = true
        view.loadHTMLString(html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let local = allowInitialLoad && action.targetFrame?.isMainFrame == true &&
                    action.navigationType == .other && action.request.url?.absoluteString == "about:blank"
        if local { allowInitialLoad = false }
        decisionHandler(local ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard Date().timeIntervalSince(lastCrash) > 30 else { fail(); return }
        lastCrash = Date()
        load()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { fail() }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail() }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "diecloud", message.webView === view, message.frameInfo.isMainFrame,
              view.url?.absoluteString == "about:blank",
              let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        if action == "ready" {
            guard !ready else { return }
            ready = true
            onReady?()
            return
        }
        guard ready, role.actions.contains(action) else { return }
        onAction?(action, body)
    }

    func render(_ state: [String: Any], tab: String? = nil, focus: Bool = false) {
        evaluate("""
            window.DieCloud.render(state);
            if (tab) window.DieCloud.open(tab);
            if (focus) window.DieCloud.focus();
            """, ["state": state, "tab": tab ?? "", "focus": focus])
    }

    func playCinematic(_ completion: @escaping (Bool) -> Void) {
        let cap = 12 * 1024 * 1024
        guard role == .panel, ready, view.url?.absoluteString == "about:blank",
              let url = Bundle.main.url(forResource: "first-launch", withExtension: "mp4"),
              let values = try? url.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize,
              size > 0, size <= cap,
              let data = try? Data(contentsOf: url), data.count == size else {
            completion(false)
            return
        }
        // Only a fixed bundle resource is read, and only on a native-gated body
        // request. Media bytes are passed as an argument, never as executable JS.
        view.callAsyncJavaScript("window.DieCloud.playCinematic(payload); return true;",
                                 arguments: ["payload": data.base64EncodedString()], in: nil, in: .page) { result in
            if case .success(let value) = result { completion(value as? Bool == true) }
            else { completion(false) }
        }
    }

    func focus() { evaluate("window.DieCloud.focus()") }

    func notify(_ message: String, error: Bool = false) {
        evaluate("window.DieCloud.notify(text, kind)", ["text": message, "kind": error ? "error" : ""])
    }

    private func evaluate(_ source: String, _ arguments: [String: Any] = [:]) {
        guard ready else { return }
        view.callAsyncJavaScript(source, arguments: arguments, in: nil, in: .page) { [weak self] result in
            if case .failure(let error) = result, (error as NSError).code != WKError.webContentProcessTerminated.rawValue {
                NSLog("DieCloud local UI error: %@", error.localizedDescription)
                self?.fail()
            }
        }
    }

    private func fail() {
        guard !didReportFailure else { return }
        didReportFailure = true
        onFailure?()
    }
}
