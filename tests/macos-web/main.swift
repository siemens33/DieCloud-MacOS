import AppKit
import Foundation
import WebKit

struct Failure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
final class FixtureSmoke: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    let allowedDocument: URL
    let view: WKWebView
    let window: NSWindow
    var completion: CheckedContinuation<Void, Error>?
    var rejected: [String] = []
    var bridgeTypes: [String] = []

    init(fixture: URL, script: String) {
        allowedDocument = fixture.standardizedFileURL
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))

        let size = NSRect(x: 0, y: 0, width: 1000, height: 720)
        view = WKWebView(frame: size, configuration: config)
        window = NSWindow(contentRect: size, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        super.init()
        config.userContentController.add(self, name: "diecloudeBridge")
        view.navigationDelegate = self
    }

    func allows(_ url: URL?) -> Bool {
        guard let url, url.isFileURL, url.query == nil else { return false }
        return url.standardizedFileURL.path == allowedDocument.path
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true, allows(action.request.url) else {
            rejected.append(action.request.url?.absoluteString ?? "(no URL)")
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && allows(response.response.url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let pending = completion
        completion = nil
        pending?.resume()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        failLoad(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        failLoad(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        failLoad(Failure(description: "WebKit content process terminated"))
    }

    private func failLoad(_ error: Error) {
        let pending = completion
        completion = nil
        pending?.resume(throwing: error)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.frameInfo.isMainFrame, let type = (message.body as? [String: Any])?["type"] as? String {
            bridgeTypes.append(type)
        }
    }

    func assertion(_ name: String, _ source: String) async throws {
        let value = try await view.evaluateJavaScript("(() => {\n\(source)\n})()")
        guard let text = value as? String, text == "OK" else {
            throw Failure(description: "\(name): \(String(describing: value))")
        }
        print("PASS \(name)")
    }

    func waitFor(_ name: String, _ matches: () -> Bool) async throws {
        for _ in 0..<40 {
            if matches() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw Failure(description: "Timed out waiting for \(name)")
    }

    func run() async throws {
        defer {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "diecloudeBridge")
            view.stopLoading()
            window.close()
        }
        guard !view.configuration.websiteDataStore.isPersistent, !window.isVisible,
              !allows(URL(string: "https://example.invalid/")), !allows(URL(string: "about:blank")),
              !allows(allowedDocument.deletingLastPathComponent().appendingPathComponent("different.html")) else {
            throw Failure(description: "Unexpected origin policy, storage policy or window visibility")
        }
        try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
            completion = pending
            if view.loadFileURL(allowedDocument, allowingReadAccessTo: allowedDocument) == nil {
                failLoad(Failure(description: "WKWebView did not start the local fixture"))
            }
        }
        try await assertion("local non-persistent WKWebView and exact theme engine ready", #"""
        if (location.protocol !== 'file:' || typeof window.__diecloude?.togglePlay !== 'function' ||
            typeof window.__diecloude?.openCommands !== 'undefined' || !Array.isArray(window.fixtureEvents)) {
          return 'Unexpected local origin, engine or fixture: ' + location.protocol;
        }
        const target = document.querySelector('.headerSearch__input');
        target.value = 'Тестовый поиск';
        target.focus();
        return document.activeElement === target ? 'OK' : 'Fixture search could not receive focus';
        """#)
        try await assertion("native transport targets the current dock; removed shortcut stays inert", #"""
        const api = window.__diecloude;
        const search = document.querySelector('.headerSearch__input');
        for (const modifier of [{ctrlKey:true},{metaKey:true}]) {
          search.dispatchEvent(new KeyboardEvent('keydown',{...modifier,key:'P',code:'KeyP',shiftKey:true,bubbles:true,cancelable:true}));
        }
        if (document.getElementById('dc-player-commands') || document.activeElement !== search)
            return 'Retired shortcut changed the page or focus';
        if (!api.next() || fixtureEvents.join() !== 'next') return 'Next did not forward one live dock click';
        document.querySelector('[data-event="next"]').disabled = true;
        if (api.next() || fixtureEvents.join() !== 'next') return 'Disabled next was executed';
        return 'OK';
        """#)
        _ = try await view.evaluateJavaScript("document.body.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true})); true")
        try await waitFor("Escape reaches WKScriptMessageHandler") {
            bridgeTypes.contains("escape")
        }

        // about:blank is a second local logical destination; it tests denial without even attempting a network URL.
        _ = try? await view.evaluateJavaScript("const fixtureLink=document.createElement('a');fixtureLink.href='about:blank';document.body.append(fixtureLink);fixtureLink.click();true")
        try await waitFor("navigation delegate to cancel about:blank") { rejected.contains("about:blank") }
        guard allows(view.url), !window.isVisible else { throw Failure(description: "Unexpected navigation or on-screen window") }
        print("PASS allowlist rejects additional destinations and original fixture stays loaded")
    }
}

@main
struct Entry {
    @MainActor static func main() {
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) {
            fputs("FAIL isolated WKWebView test timed out\n", stderr)
            exit(1)
        }
        Task { @MainActor in
            do {
                let args = CommandLine.arguments
                guard args.count == 4 else { throw Failure(description: "Usage: smoke theme-engine.js dc51-pages.html scratch-directory") }
                let file = URL(fileURLWithPath: args[1])
                let original = try String(contentsOf: file, encoding: .utf8)
                let settings = #"{"modernDesign":true,"theme":true,"appearance":"dark","volume":0.7,"roundedCards":true,"artworkHover":true}"#
                guard original.components(separatedBy: "__SETTINGS__").count == 2 else {
                    throw Failure(description: "Unexpected engine settings placeholder")
                }
                let script = original.replacingOccurrences(of: "__SETTINGS__", with: settings)
                var html = try String(contentsOfFile: args[2], encoding: .utf8)
                let meta = #"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; connect-src 'none'; frame-src 'none'; media-src 'none'; worker-src 'none'; base-uri 'none'; form-action 'none'; object-src 'none'">"#
                // Mock class-name adapters for native transport selector tests; no changes to the engine itself.
                for (source, replacement) in [
                    ("<head>", "<head>\(meta)"),
                    (#"skipControl" data-event="prev""#, #"skipControl skipControl__previous" data-event="prev""#),
                    (#"skipControl" data-event="next""#, #"skipControl skipControl__next" data-event="next""#),
                    (#"<button aria-label="Нравится""#, #"<button class="playbackSoundBadge__like" aria-label="Нравится""#)
                ] {
                    guard html.components(separatedBy: source).count == 2 else {
                        throw Failure(description: "Local fixture changed; could not find unique marker \(source)")
                    }
                    html = html.replacingOccurrences(of: source, with: replacement)
                }
                let doc = URL(fileURLWithPath: args[3], isDirectory: true).appendingPathComponent("fixture.html")
                try html.write(to: doc, atomically: true, encoding: .utf8)
                let smoke = FixtureSmoke(fixture: doc, script: script)
                try await smoke.run()
                print("PASS native WebKit fixture on \(ProcessInfo.processInfo.operatingSystemVersionString) (synthetic DOM actions; no live site or physical keys)")
                exit(0)
            } catch {
                fputs("FAIL \(error)\n", stderr)
                exit(1)
            }
        }
        app.run()
    }
}
