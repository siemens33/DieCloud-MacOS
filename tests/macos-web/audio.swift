import AppKit
import Foundation
import WebKit

struct SmokeError: Error, CustomStringConvertible { let description: String }

let publicTrack = URL(string: "https://soundcloud.com/thefatrat/thefatrat-unity-1")!

@MainActor
final class PlayerTest: NSObject, WKNavigationDelegate {
    let target: URL
    let live: Bool
    let view: WKWebView
    let window: NSWindow
    private var onLoad: CheckedContinuation<Void, Error>?
    private(set) var status = 0
    private(set) var deniedMain = ""

    init(url: URL, live: Bool, script: String) {
        self.target = url
        self.live = live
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
        if !live { return url.isFileURL && url.standardizedFileURL.path == target.standardizedFileURL.path }
        return url.scheme == "https" && (url.port == nil || url.port == 443) && url.user == nil && url.password == nil
            && ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"].contains(url.host?.lowercased() ?? "")
            && url.path == target.path
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard action.targetFrame?.isMainFrame == true else { decisionHandler(.cancel); return }
        if allowed(action.request.url) { decisionHandler(.allow); return }
        deniedMain = (action.request.url?.host ?? action.request.url?.scheme ?? "unknown") + " (different from public track)"
        decisionHandler(.cancel)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if response.isForMainFrame { status = (response.response as? HTTPURLResponse)?.statusCode ?? 0 }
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
            let navigation = live ? view.load(URLRequest(url: target, timeoutInterval: 11)) : view.loadFileURL(target, allowingReadAccessTo: target)
            if navigation == nil { finishLoad(URLError(.badURL)) }
        }
        if live && !(200..<300).contains(status) { throw SmokeError(description: "public page HTTP \(status)") }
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
        const title = document.querySelector('.playbackSoundBadge__titleLink, .playbackSoundBadge__title')?.textContent?.trim() || '';
        const playing = !!media && !media.paused && !media.ended;
        const src = (media?.currentSrc || '').toLowerCase();
        const ad = !!media && (media.hasAttribute('data-ad') || !!media.closest('[class*="audioAd"], [class*="adBanner"]') ||
          /doubleclick|adsrv|audio-ads|ad_break/.test(src));
        const open = node => !!node && node.getClientRects().length > 0 && getComputedStyle(node).visibility === 'visible';
        const blockedBy = open(document.querySelector('#onetrust-banner-sdk')) ? 'cookie banner' :
          [...document.querySelectorAll('[role="dialog"],dialog[open]')].some(node => open(node) &&
             /sign in|create (an )?account|log in|try go\+|listen in the app/i.test(node.textContent || '')) ? 'sign-in/subscription dialog' : '';
        const tags = [...document.querySelectorAll('.sc-button-play,[aria-label="Play"],.soundTitle__playButton')]
          .filter(open).slice(0,10).map(el=>{
            const r=el.getBoundingClientRect(), at=document.elementFromPoint(r.x+r.width/2,r.y+r.height/2);
            return {label:String(el.getAttribute('aria-label')||el.getAttribute('title')||'').slice(0,40),
              tag:el.tagName, className:String(el.className).slice(0,60), x:Math.round(r.x),y:Math.round(r.y),w:Math.round(r.width),h:Math.round(r.height),
              top:at?(at.tagName+':'+String(at.className).slice(0,80)):'(none)',
              disabled:el.matches(':disabled,[aria-disabled="true"]')};
          });
        const finding = {heading:(document.querySelector('h1')?.textContent||'').trim().slice(0,84), title:document.title.slice(0,90),
          bodyNote:(document.body?.innerText||'').trim().slice(0,130), hero:!!document.querySelector('.fullListenHero,.listen__header'), tags};
        return {hasEngine:!!api, hasMedia:!!media, ready:media?.readyState ?? 0, time:media?.currentTime ?? 0, finding,
          playing, title:title.slice(0,90), ad, error:media?.error?.code ?? 0,
          graph:!!graph, context:eq?.context?.state || '', blockedBy};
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

    func publicPlayback() async throws {
        try await load()
        let loaded = try await wait("theme did not start", seconds: 4) { $0["hasEngine"] as? Bool == true }
        _ = loaded
        print("PASS live public SoundCloud page loaded (HTTP \(status), fresh non-persistent store)")
        let start = #"""
        const open = node => !!node && node.getClientRects().length > 0 && getComputedStyle(node).visibility === 'visible';
        const hit = element => {
          if (!open(element) || element.matches(':disabled,[aria-disabled="true"]')) return false;
          const r = element.getBoundingClientRect();
          const at = document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2);
          return r.width > 0 && r.height > 0 && !!at && (at === element || element.contains(at));
        };
        const cookieReject = document.querySelector('#onetrust-reject-all-handler');
        if (hit(cookieReject) && !window.__qaDeclined) { window.__qaDeclined=true; cookieReject.click(); return 'declined optional cookies in isolated store'; }
        if (!/unity/i.test(document.title + ' ' +(document.querySelector('h1')?.textContent||''))) return 'track not recognized';
        const selectors = ['.fullListenHero .sc-button-play','.listen__header .sc-button-play',
          '.soundTitle__playButton button','.soundTitle__playButton a','.playButtonContainer .sc-button-play',
          'button.sc-button-play','a.sc-button-play','button[aria-label="Play"]'];
        const hero = document.querySelector('.soundTitle__playButton a.sc-button-play, .fullListenHero a.sc-button-play');
        if (open(hero) && !window.__qaScrolled) {
          window.__qaScrolled=true;
          hero.scrollIntoView({block:'center', inline:'nearest'});
        }
        for (const selector of selectors) {
          const button = [...document.querySelectorAll(selector)].find(item => hit(item) &&
            !item.closest('.playControls, .relatedSounds, .soundList') &&
            /play|воспроизвед/i.test((item.getAttribute('aria-label')||'') +' '+ (item.getAttribute('title')||'')+' '+item.className) &&
            !/pause|пауза/i.test((item.getAttribute('aria-label')||'')+' '+(item.getAttribute('title')||'')));
          if (button) { button.click(); return 'clicked public track Play'; }
        }
        return 'no exposed track Play control';
        """#
        var clicked = false
        for _ in 0..<28 {
            let action = try await js(start) as? String ?? ""
            if action == "clicked public track Play" { clicked = true; print("PASS \(action) (programmatic DOM click on hit-tested track control)"); break }
            if action.hasPrefix("declined") { print(action) }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        guard clicked else { throw SmokeError(description: "no reachable public Play control: \(try await snapshot())") }

        let first = try await wait("no advancing public-track media", seconds: 7) {
            $0["playing"] as? Bool == true && $0["ad"] as? Bool == false &&
            ($0["title"] as? String ?? "").lowercased().contains("unity") &&
            ($0["time"] as? Double ?? 0) > 0.12
        }
        let time1 = first["time"] as? Double ?? 0
        let second = try await wait("public media timeline did not progress", seconds: 3) {
            $0["playing"] as? Bool == true && $0["ad"] as? Bool == false &&
            ($0["title"] as? String ?? "").lowercased().contains("unity") &&
            ($0["time"] as? Double ?? 0) > time1 + 0.3
        }
        let time2 = second["time"] as? Double ?? 0
        print(String(format:"PASS public track Unity played; timeline %.2f→%.2f s", time1, time2))
        _ = try await js("return window.__diecloude.pause();")
        let paused = try await wait("public Pause", seconds: 2) { $0["hasMedia"] as? Bool == true && $0["playing"] as? Bool == false }
        let stoppedAt = paused["time"] as? Double ?? 0
        try await Task.sleep(nanoseconds: 350_000_000)
        let stable = try await snapshot()
        guard abs((stable["time"] as? Double ?? 0) - stoppedAt) <= 0.08 else { throw SmokeError(description: "pause clock was not stable") }
        _ = try await js("return window.__diecloude.play();")
        let resumed = try await wait("public Resume", seconds: 3) { $0["playing"] as? Bool == true && ($0["time"] as? Double ?? 0) > stoppedAt + 0.2 }
        print(String(format:"PASS production Pause/Resume; paused at %.2f, resumed to %.2f s", stoppedAt, resumed["time"] as? Double ?? 0))

        let check = try await dict(Self.attachAnalyser + "\nreturn {ready:!!window.__smokeEQ};")
        guard check["ready"] as? Bool == true else { throw SmokeError(description: "public audio played but no usable Web Audio graph was found") }
        try await Task.sleep(nanoseconds: 320_000_000)
        let sample = try await dict(Self.EQSample)
        guard sample["same"] as? Bool == true, sample["playing"] as? Bool == true,
              (sample["rms"] as? Double ?? 0) > 0.000001, (sample["response"] as? Double ?? 0) > 7.5,
              (sample["response"] as? Double ?? 0) < 8.5 else { throw SmokeError(description: "public media graph/signal/effect not confirmed: \(sample)") }
        print(String(format:"PASS public media: nonzero graph signal, same graph during adjustment, +%.2f dB filter response at 1 kHz (not a listening claim)", sample["response"] as? Double ?? 0))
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
      analyser.connect(eq.context.destination);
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
    const boost=bands.map((value,index)=>index===5?8:0);
    window.__diecloude.setAll({equalizerEnabled:true,equalizerBands:boost});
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
        var flat = try await dict(Self.EQSample)
        var source = "synthetic Blob-backed 1 kHz WAV"
        if (flat["rms"] as? Double ?? 0) <= 0.000001 {
            print("NOTE media-element fixture advances but feeds a silent analyser; using a synthetic oscillator in the same EQ graph")
            _ = try await js(#"""
            const eq=window.__diecloudeEqualizer, test=window.__smokeEQ;
            const oscillator=eq.context.createOscillator(), gain=eq.context.createGain();
            oscillator.frequency.value=1000; gain.gain.value=0.001; oscillator.connect(gain); gain.connect(test.graph.filters[0]);
            test.oscillator=oscillator;
            window.__diecloude.setAll({equalizerEnabled:true,equalizerBands:[0,0,0,0,0,0,0,0,0,0]});
            oscillator.start();
            return true;
            """#)
            try await Task.sleep(nanoseconds: 300_000_000)
            flat = try await dict(Self.EQSample)
            source = "synthetic 1 kHz oscillator injected into existing graph (not the media-element input)"
        }
        try await Task.sleep(nanoseconds: 350_000_000)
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
            throw SmokeError(description: "local EQ bypass/normalization checks failed")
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
        guard args.count == 4 else { fputs("usage: eq-smoke engine.js scratch offline|live\n", stderr); exit(2) }
        let app = NSApplication.shared
        _ = app.setActivationPolicy(.prohibited)
        DispatchQueue.main.asyncAfter(deadline: .now() + 55) { fputs("FAIL isolated native audio test timed out\n", stderr); exit(1) }
        Task { @MainActor in
            do {
                let original = try String(contentsOfFile: args[1], encoding: .utf8)
                let settings = #"{"modernDesign":true,"theme":true,"appearance":"dark","volume":0.04,"isMuted":false,"adBlock":false,"equalizerEnabled":true,"equalizerNormalization":false,"equalizerBands":[0,0,0,0,0,0,0,0,0,0]}"#
                guard original.components(separatedBy: "__SETTINGS__").count == 2 else { throw SmokeError(description: "unexpected engine placeholder") }
                let script = original.replacingOccurrences(of: "__SETTINGS__", with: settings)
                let local = PlayerTest(url: try toneFixture(in: args[2]), live: false, script: script)
                var failures = 0
                do { try await local.syntheticTone() } catch { failures += 1; print("FAIL offline: \(error)") }
                await local.stop()
                if args[3] == "live" {
                    let live = PlayerTest(url: publicTrack, live: true, script: script)
                    do { try await live.publicPlayback() } catch { failures += 1; print("BLOCKED/FAIL live: \(error)") }
                    await live.stop()
                }
                print("native WKWebView, \(ProcessInfo.processInfo.operatingSystemVersionString); no product profile/installer; no listening or physical-key claim")
                exit(failures == 0 ? 0 : 1)
            } catch {
                fputs("FAIL \(error)\n", stderr); exit(1)
            }
        }
        app.run()
    }
}
