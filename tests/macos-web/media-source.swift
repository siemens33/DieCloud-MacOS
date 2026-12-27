import AppKit
import WebKit
import Foundation

@MainActor final class Harness: NSObject, WKNavigationDelegate {
    let win:NSWindow
    let wk:WKWebView
    let directory:URL
    init(_ dir: URL) throws {
        directory=dir
        let config=WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.mediaTypesRequiringUserActionForPlayback=[]
        let script = try String(contentsOf: dir.appendingPathComponent("engine.js"),encoding:.utf8)
        let settings = #"{"modernDesign":false,"adBlock":false,"equalizerEnabled":true,"equalizerNormalization":false,"equalizerBands":[0,0,0,0,0,0,0,0,0,0],"volume":0.5,"isMuted":false}"#
        config.userContentController.addUserScript(WKUserScript(source:script.replacingOccurrences(of:"__SETTINGS__",with:settings),injectionTime:.atDocumentStart,forMainFrameOnly:true))
        let rect=NSRect(x:0,y:0,width:900,height:700)
        win=NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
        win.isReleasedWhenClosed=false
        wk=WKWebView(frame:rect,configuration:config)
        win.contentView=wk
        super.init()
        wk.navigationDelegate=self
    }
    func start() {
        let f=directory.appendingPathComponent("index.html")
        wk.loadFileURL(f,allowingReadAccessTo:f)
    }
    func webView(_ webView: WKWebView,didFinish navigation:WKNavigation!) {
        fputs("didFinish\n",stderr)
        Task { @MainActor in
            do {
                let initJS = #"""
                  (()=>{const m=document.getElementById('qa'),api=window.__diecloude,eq=window.__diecloudeEqualizer;
                  api?._onMediaPlay(m); const g=eq?.graphs.get(m);if(!g)return {status:'no graph',ready:m.readyState,src:m.currentSrc.slice(0,25)};
                  const c=eq.context,ana=c.createAnalyser(),silence=c.createGain();silence.gain.value=0;
                  g.compressor.disconnect();g.compressor.connect(ana);ana.connect(silence);silence.connect(c.destination);
                  window.qa={m,api,eq,g,c,ana};m.load();m.play().catch(e=>window.qa.playError=String(e));c.resume().catch(e=>window.qa.audioError=String(e));
                  return {status:'started',state:c.state};})()
                """#
                print("start",try await wk.evaluateJavaScript(initJS) as Any)
                try await Task.sleep(nanoseconds:1_000_000_000)
                let sample = #"""
                   (()=>{if(!window.qa)return {status:'no init'};const {m,eq,g,c,ana,playError,audioError}=window.qa;
                   let a=new Float32Array(ana.fftSize);ana.getFloatTimeDomainData(a);
                   return {state:c.state,ready:m.readyState,time:m.currentTime,gain:g.filters[5].gain.value,paused:m.paused,same:eq.graphs.get(m)===g,
                   playError:playError||'',audioError:audioError||'',rms:Math.sqrt(a.reduce((s,x)=>s+x*x,0)/a.length)};})()
                """#
                // AudioContext.running can precede the native decoder's first
                // non-silent quantum. Do not compare a cold zero buffer to a
                // warmed-up boosted sample; allow at most three seconds.
                var first: [String:Any] = [:]
                var previous = 0.0, stable = 0
                for _ in 0..<32 {
                    first = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]
                    let level = first["rms"] as? Double ?? 0
                    stable = level > 0.00001 && previous > 0 && abs(level/previous-1) < 0.02 ? stable+1 : 0
                    if stable >= 2 { break }
                    previous = level
                    try await Task.sleep(nanoseconds:125_000_000)
                }
                guard stable >= 2 else { throw NSError(domain:"Test input never reached a stable nonzero baseline",code:1) }
                _ = try await wk.evaluateJavaScript("if(window.qa) {window.qa.api.setAll({equalizerBands:[0,0,0,0,0,8,0,0,0,0]}); true}")
                try await Task.sleep(nanoseconds:1_550_000_000)
                let second = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]
                _ = try await wk.evaluateJavaScript("if(window.qa) {window.qa.api.setAll({equalizerEnabled:false}); true}")
                try await Task.sleep(nanoseconds:1_000_000_000)
                let third = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]

                _ = try await wk.evaluateJavaScript("if(window.qa) window.qa.api.pause(); true")
                let p1 = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]
                try await Task.sleep(nanoseconds:500_000_000)
                let p2 = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]
                _ = try await wk.evaluateJavaScript("if(window.qa) window.qa.api.seek(7); true")
                try await Task.sleep(nanoseconds:400_000_000)
                let seek = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]
                _ = try await wk.evaluateJavaScript("if(window.qa) window.qa.api.play(); true")
                try await Task.sleep(nanoseconds:700_000_000)
                let resumed = try await wk.evaluateJavaScript(sample) as? [String:Any] ?? [:]
                _ = try await wk.evaluateJavaScript("if(window.qa) window.qa.api.pause(); true")
                let oldTime=p1["time"] as? Double ?? -1, pausedTime=p2["time"] as? Double ?? -2
                let seekTime=seek["time"] as? Double ?? -1, resumeTime=resumed["time"] as? Double ?? -1
                let controls=(p2["paused"] as? Bool == true) && abs(pausedTime-oldTime)<0.12 && abs(seekTime-7)<0.18 &&
                  resumed["paused"] as? Bool == false && resumeTime > seekTime+0.15
                print("native transport",oldTime,pausedTime,seekTime,resumeTime,"PASS",controls)

                print("first",first,"second",second,"third",third)
                let flat = first["rms"] as? Double ?? 0
                let amp = second["rms"] as? Double ?? 0
                let r: [String: Any] = ["flat":flat,"boosted":amp,"reset":third["rms"] ?? 0,
                   "start":first["time"] ?? 0,"later":second["time"] ?? 0,
                   "delta":flat>0 && amp>0 ? 20 * log10(amp/flat) : Double.nan,
                   "same":second["same"] ?? false]
                print("WK native local WAV:",r as Any)
                if let d=r["delta"] as? Double, abs(d-8)<0.6,
                   let a=r["flat"] as? Double, let b=r["reset"] as? Double, a>0, abs(b/a-1)<0.12,
                   let start=r["start"] as? Double, let later=r["later"] as? Double, later>start+0.25,
                   r["same"] as? Bool == true, controls { exit(0) }
                exit(2)
            } catch { fputs("WK audio test: \(error)\n", stderr); exit(2) }
        }
    }
}
MainActor.assumeIsolated {

let app=NSApplication.shared
app.setActivationPolicy(.prohibited)
let h=try! Harness(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))
h.start()
DispatchQueue.main.asyncAfter(deadline:.now()+18) { fputs("WK audio test timed out\n",stderr);exit(3) }
withExtendedLifetime(h) { app.run() }
}
