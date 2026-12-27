import AppKit
import Foundation
import WebKit

struct SmokeError: Error, CustomStringConvertible { let description: String }

@MainActor
final class PlayerTest: NSObject, WKNavigationDelegate {
    let target: URL
    let view: WKWebView
    let window: NSWindow
    private var onLoad: CheckedContinuation<Void, Error>?
    private(set) var deniedMain = ""

    init(url: URL, script: String) {
        self.target = url
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let rect = NSRect(x: 0, y: 0, width: 1200, height: 760)
        view = WKWebView(frame: rect, configuration: config)
        window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        super.init()
        view.navigationDelegate = self
    }

    private func allowed(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.isFileURL && url.standardizedFileURL.path == target.standardizedFileURL.path
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true else { decisionHandler(.cancel); return }
        if allowed(action.request.url) { decisionHandler(.allow); return }
        deniedMain = (action.request.url?.host ?? action.request.url?.scheme ?? "unknown") + " (non-fixture navigation)"
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.isForMainFrame && allowed(response.response.url) ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finishLoad(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishLoad(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishLoad(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finishLoad(SmokeError(description: "WebKit content process terminated")) }

    private func finishLoad(_ error: Error?) {
        let pending = onLoad
        onLoad = nil
        if let error {
            let e = error as NSError
            let decl = deniedMain.isEmpty ? "" : "; blocked \(deniedMain)"
            pending?.resume(throwing: SmokeError(description: "main navigation \(e.domain) \(e.code)\(decl)"))
        } else { pending?.resume() }
    }

    func load() async throws {
        guard !view.configuration.websiteDataStore.isPersistent && !window.isVisible else { throw SmokeError(description: "Refusing to use persistent or visible view") }
        let timeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 13_000_000_000)
            if !Task.isCancelled { self?.finishLoad(URLError(.timedOut)) }
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (pending: CheckedContinuation<Void, Error>) in
            self.onLoad = pending
            let navigation = view.loadFileURL(target, allowingReadAccessTo: target)
            if navigation == nil { finishLoad(URLError(.badURL)) }
        }
    }

    func js(_ body: String) async throws -> Any? {
        try await view.evaluateJavaScript("(() => {\n\(body)\n})()")
    }

    func dict(_ body: String) async throws -> [String: Any] {
        guard let data = try await js(body) as? [String: Any] else { throw SmokeError(description: "No WebKit test state returned") }
        return data
    }

    func snapshot() async throws -> [String: Any] {
        try await dict(#"""
        const api = window.__diecloude, media = api?._activeMediaForEqualizer?.() || document.querySelector('audio');
        const eq = window.__diecloudeEqualizer, graph = media && eq?.graphs.get(media);
        return {hasEngine:!!api, hasMedia:!!media, ready:media?.readyState ?? 0, time:media?.currentTime ?? 0,
          playing:!!media && !media.paused && !media.ended, error:media?.error?.code ?? 0,
          graph:!!graph, context:eq?.context?.state || ''};
        """#)
    }

    func wait(_ name: String, seconds: Double, when predicate: ([String: Any]) -> Bool) async throws -> [String: Any] {
        let end = Date().addingTimeInterval(seconds)
        var value: [String: Any] = [:]
        repeat {
            value = try await snapshot()
            if predicate(value) { return value }
            if !deniedMain.isEmpty { throw SmokeError(description: "blocked \(deniedMain)") }
            try await Task.sleep(nanoseconds: 160_000_000)
        } while Date() < end
        throw SmokeError(description: "\(name): \(value)")
    }

    func close() {
        view.stopLoading()
        window.close()
    }

    func stop() async {
        _ = try? await js("try {window.__smokeEQ?.oscillator?.stop()}catch(e){} window.__diecloude?.pause?.(); return true;")
        close()
    }

    static let attachAnalyser = #"""
    const eq = window.__diecloudeEqualizer;
    const media = window.__diecloude?._activeMediaForEqualizer?.() || document.querySelector('#tone');
    const graph = media && eq?.graphs.get(media);
    if (graph && graph.filters.length===10) {
      const analyser = eq.context.createAnalyser(); analyser.fftSize = 4096;
      // Place the pass-through analyser in series; a disconnected analyser can be idle in WebKit.
      graph.compressor.disconnect(eq.context.destination);
      graph.compressor.connect(analyser);
      // Measure the graph without sending the synthetic tone to speakers.
      const silence=eq.context.createGain(); silence.gain.value=0;
      analyser.connect(silence); silence.connect(eq.context.destination);
      window.__smokeEQ = {graph, analyser, media};
    }
    """#
    static let EQSample = #"""
    const {graph,media,analyser}=window.__smokeEQ;
    const values=new Float32Array(analyser.fftSize); analyser.getFloatTimeDomainData(values);
    const bands=graph.filters.map(f=>f.frequency.value), gains=graph.filters.map(f=>f.gain.value);
    const target=new Float32Array([1000]), mag=new Float32Array(1), phase=new Float32Array(1);
    // Snapshot the signal, then measure the actual filter's response to a settings change.
    const rms=Math.sqrt(values.reduce((total,v)=>total+v*v,0)/values.length);
    graph.filters[5].getFrequencyResponse(target,mag,phase);
    return {rms, response:20*Math.log10(mag[0]), bands, gains, playing:!media.paused,
      same:window.__diecloudeEqualizer.graphs.get(media)===graph};
    """#

    func syntheticTone() async throws {
        try await load()
        let ready = try await dict("document.getElementById('start').click();\n" + Self.attachAnalyser + "\nreturn {ready:!!window.__smokeEQ};")
        guard ready["ready"] as? Bool == true else { throw SmokeError(description: "local test did not attach the production graph") }
        _ = try await wait("local WAV/AudioContext did not play", seconds: 5) {
            $0["playing"] as? Bool == true && $0["context"] as? String == "running" && ($0["time"] as? Double ?? 0)>0.15
        }
        // Isolate downstream processing; media-source.sh tests the decoded media source separately.
        _ = try await js(#"""
        const eq=window.__diecloudeEqualizer, test=window.__smokeEQ;
        test.graph.source.disconnect(test.graph.filters[0]);
        const oscillator=eq.context.createOscillator(), gain=eq.context.createGain();
        oscillator.frequency.value=1000; gain.gain.value=0.01;
        oscillator.connect(gain); gain.connect(test.graph.filters[0]); test.oscillator=oscillator;
        oscillator.start(); return true;
        """#)
        var flat: [String:Any] = [:]
        var prior = 0.0, stable = 0
        for _ in 0..<28 {
            flat = try await dict(Self.EQSample)
            let level = flat["rms"] as? Double ?? 0
            stable = level > 0.000001 && prior > 0 && abs(level/prior-1)<0.02 ? stable+1 : 0
            if stable >= 2 { break }; prior = level
            try await Task.sleep(nanoseconds:125_000_000)
        }
        guard stable >= 2 else { throw SmokeError(description:"oscillator baseline not ready") }
        let source = "synthetic 1 kHz oscillator, post-input gain and normalization"
        _ = try await js("window.__diecloude.setAll({equalizerEnabled:true,equalizerBands:[0,0,0,0,0,8,0,0,0,0]}); return true;")
        try await Task.sleep(nanoseconds: 650_000_000)
        let boosted = try await dict(Self.EQSample)
        let base = flat["rms"] as? Double ?? 0
        let high = boosted["rms"] as? Double ?? 0
        guard base > 0.000001 && high > 0 else { throw SmokeError(description: "local test graph produced no signal: \(flat)") }
        let delta = 20 * log10(high / base)
        guard (6.8...9.2).contains(delta), boosted["same"] as? Bool == true else {
            throw SmokeError(description: "expected about +8 dB on synthetic tone, measured \(delta)")
        }
        _ = try await js("return window.__diecloude.setAll({equalizerEnabled:false,equalizerNormalization:false});")
        try await Task.sleep(nanoseconds: 320_000_000)
        let reset = try await dict(Self.EQSample)
        let neutral = reset["rms"] as? Double ?? 0
        let normalized = try await dict(#"""
        window.__diecloude.setAll({equalizerNormalization:true});
        const c = window.__smokeEQ.graph.compressor;
        return {threshold:c.threshold.value,ratio:c.ratio.value};
        """#)
        guard neutral > 0, abs(20 * log10(neutral / base)) < 1.0,
              normalized["threshold"] as? Double == -24, normalized["ratio"] as? Double == 4 else {
            throw SmokeError(description: "EQ bypass (flat=\(base), reset=\(neutral)) / normalization (\(normalized)) failed")
        }
        print("PASS native WKWebView \(source): " + String(format:"+%.2f dB measured for +8 dB setting; bypass restored RMS; compression -24 dB / 4:1", delta))
    }
}

@main struct Entry {
    static func toneFixture(in scratch: String) throws -> URL {
        func add<T: FixedWidthInteger>(_ integer: T, to data: inout Data) {
            var w = integer.littleEndian
            withUnsafeBytes(of: &w) { data.append(contentsOf: $0) }
        }
        let frames = 48_000
        var wave = Data("RIFF".utf8)
        add(UInt32(36 + frames * 2), to: &wave)
        wave.append(Data("WAVEfmt ".utf8))
        add(UInt32(16), to: &wave); add(UInt16(1), to: &wave); add(UInt16(1), to: &wave)
        add(UInt32(frames), to: &wave); add(UInt32(frames*2), to: &wave); add(UInt16(2), to: &wave); add(UInt16(16), to: &wave)
        wave.append(Data("data".utf8)); add(UInt32(frames*2), to: &wave)
        for i in 0..<frames { add(Int16((1250*sin(2*Double.pi*1000*Double(i)/Double(frames))).rounded()), to: &wave) }
        let doc = URL(fileURLWithPath: scratch, isDirectory: true).appendingPathComponent("eq.html")
        let html = """
        <!doctype html><head><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; media-src blob:"></head>
        <button id="start">Run synthetic tone</button><audio id="tone" loop preload="none"></audio><script>
        const wav=Uint8Array.from(atob('\(wave.base64EncodedString())'), char=>char.charCodeAt(0));
        document.getElementById('tone').src=URL.createObjectURL(new Blob([wav], {type:'audio/wav'}));
        document.getElementById('start').onclick=()=>document.getElementById('tone').play().catch(()=>{});
        </script>
        """
        try html.write(to: doc, atomically: true, encoding: .utf8)
        return doc
    }

    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else { fputs("usage: eq-smoke engine.js scratch\n", stderr); exit(2) }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { fputs("FAIL isolated native audio test timed out\n", stderr); exit(1) }
        Task { @MainActor in
            do {
                let original = try String(contentsOfFile: args[1], encoding: .utf8)
                let settings = #"{"modernDesign":true,"theme":true,"appearance":"dark","volume":0.04,"isMuted":false,"adBlock":false,"equalizerEnabled":true,"equalizerNormalization":false,"equalizerBands":[0,0,0,0,0,0,0,0,0,0]}"#
                guard original.components(separatedBy: "__SETTINGS__").count == 2 else { throw SmokeError(description: "unexpected engine placeholder") }
                let script = original.replacingOccurrences(of: "__SETTINGS__", with: settings)
                let local = PlayerTest(url: try toneFixture(in: args[2]), script: script)
                var failures = 0
                do { try await local.syntheticTone() } catch { failures += 1; print("FAIL offline: \(error)") }
                await local.stop()
                print("native WKWebView, \(ProcessInfo.processInfo.operatingSystemVersionString); no product profile/installer; no listening or physical-key claim")
                exit(failures == 0 ? 0 : 1)
            } catch {
                fputs("FAIL \(error)\n", stderr); exit(1)
            }
        }
        app.run()
    }
}
