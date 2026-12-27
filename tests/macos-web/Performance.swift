import AppKit
import Foundation
import WebKit

struct BenchError: Error, CustomStringConvertible {
    let description: String
}

@MainActor final class ViewRun: NSObject, WKNavigationDelegate {
    let path: URL
    let wk: WKWebView
    let window: NSWindow
    var pending: CheckedContinuation<Void, Error>?
    init(_ path: URL, script: String) {
        self.path = path
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        let settings = #"{"modernDesign":true,"theme":true,"roundedCards":true,"artworkHover":true,"focus":false,"adBlock":false,"equalizerEnabled":false,"appearance":"dark","accent":"mono","volume":0.7}"#
        config.userContentController.addUserScript(WKUserScript(
            source: script.replacingOccurrences(of:"__SETTINGS__",with:settings),
            injectionTime:.atDocumentStart, forMainFrameOnly:true))
        let rect=NSRect(x:0,y:0,width:1000,height:720)
        wk=WKWebView(frame:rect,configuration:config)
        window=NSWindow(contentRect:rect,styleMask:.borderless,backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=wk
        super.init()
        wk.navigationDelegate=self
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy)->Void) {
        let u=action.request.url
        decisionHandler(action.targetFrame?.isMainFrame == true && u?.isFileURL == true && u?.path == path.path ? .allow : .cancel)
    }
    func finish(_ error: Error? = nil) {
        if let result=pending {
            pending=nil
            if let error { result.resume(throwing:error) } else { result.resume() }
        }
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) { finish() }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) { finish(error) }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) { finish(error) }
    func webViewWebContentProcessDidTerminate(_ webView:WKWebView) { finish(BenchError(description:"WK process terminated")) }
    func run() async throws -> [String:Any] {
        defer { wk.stopLoading(); window.close() }
        guard !wk.configuration.websiteDataStore.isPersistent && !window.isVisible else { throw BenchError(description:"Not isolated") }
        let start=DispatchTime.now().uptimeNanoseconds
        let timeout=Task { @MainActor in
            try? await Task.sleep(nanoseconds:5_000_000_000)
            if !Task.isCancelled { self.finish(BenchError(description:"Timed out")) }
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (c:CheckedContinuation<Void,Error>) in
            pending=c
            if wk.loadFileURL(path,allowingReadAccessTo:path)==nil { finish(BenchError(description:"Cannot open fixture")) }
        }
        let loadMs=Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
        let value=try await wk.evaluateJavaScript(#"""
            (()=> {
              const api=window.__diecloude, b=document.querySelector('[data-dc-playerbar],.playControls');
              if(!api?.setAll||!b || location.protocol!=='file:') return {error:'engine not ready'};
              let calls=0;
              const old=Document.prototype.querySelectorAll;
              Document.prototype.querySelectorAll=function(...a){calls++;return old.apply(this,a)};
              try {
                let sum=0;
                for(let round=0;round<3;round++) for(let i=0;i<8;i++){
                  api.setAll({focus:i%2===0,artworkHover:i%2!==0});sum+=document.body.offsetHeight;
                }
                calls=0; const t=performance.now();
                for(let i=0;i<64;i++){
                  api.setAll({focus:i%2===0,artworkHover:i%2!==0});sum+=document.body.offsetHeight;
                }
                return {settings64Ms:performance.now()-t,docQSA:calls,checksum:sum,viewport:innerWidth};
              } finally {Document.prototype.querySelectorAll=old}
            })()
        """#)
        guard var stats=value as? [String:Any], stats["error"]==nil else { throw BenchError(description:"Invalid fixture or engine") }
        stats["newViewLoadMs"]=loadMs
        return stats
    }
}
@main struct Program {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.prohibited)
        Task { @MainActor in
          do {
            let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
            let fixture=dir.appendingPathComponent("fixture.html")
            let engine = try ["old", "new"].map { key in try String(contentsOf:dir.appendingPathComponent(key+".js"),encoding:.utf8) }
            for round in 0..<10 {
              for i in round%2==0 ? [0,1] : [1,0] {
                let run=ViewRun(fixture,script:engine[i])
                var r=try await run.run()
                r["variant"]=i==0 ? "baseline" : "candidate"
                r["round"]=round
                let bytes=try JSONSerialization.data(withJSONObject:r,options:.sortedKeys)
                print(String(decoding:bytes,as:UTF8.self))
              }
            }
            exit(0)
          } catch { fputs("FAIL \(error)\n",stderr);exit(1) }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+90){fputs("Timed out\n",stderr);exit(2)}
        app.run()
    }
}
