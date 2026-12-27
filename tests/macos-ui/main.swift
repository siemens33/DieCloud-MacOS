import AppKit
import WebKit
import CryptoKit

// Compiled with the actual application sources, not a second UI implementation.
// WKWebView is restricted to the bundled fixture by DIECLOUD_UI_SMOKE.
private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}
@MainActor private func require(_ value: Bool, _ why: String) throws {
    if !value { throw Failure(why) }
}
@MainActor private func eventually(_ name: String, _ f: () async throws -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    var last: Error?
    while ProcessInfo.processInfo.systemUptime < deadline {
        do { if try await f() { return } } catch { last = error }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw Failure("Timeout: " + name + (last.map { " (\($0))" } ?? ""))
}
@MainActor private func mainWindow() -> NSWindow? {
    NSApp.windows.first { $0.contentView is WindowSurface }
}
@MainActor private func web(_ window: NSWindow, _ id: String) throws -> WKWebView {
    guard let view = window.contentView?.subviews.first(where: { $0.identifier?.rawValue == id }) as? WKWebView
    else { throw Failure("Missing native \(id) WKWebView") }
    return view
}
@MainActor private func action(_ view: WKWebView, _ js: String) async throws {
    _ = try await view.evaluateJavaScript("(() => { \(js); return true })()")
}
@MainActor private func waitDOM(_ view: WKWebView, _ name: String, _ predicate: String) async throws {
    try await eventually(name) {
        try await view.evaluateJavaScript("!!(\(predicate))") as? Bool == true
    }
}
/// Render only this test's local WKWebView, never screen pixels or other apps.
@MainActor private func capture(_ view: WKWebView, _ name: String) async throws {
    guard let path=ProcessInfo.processInfo.environment["DIECLOUD_UI_SNAPSHOTS"], !path.isEmpty else { return }
    let dir = URL(fileURLWithPath:path, isDirectory:true)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
    try await waitDOM(view, "local fonts ready", "document.fonts.status==='loaded'")
    // The test window is deliberately offscreen; WebKit may pause its entrance
    // animation. Settle finite UI transitions just for evidence capture.
    try await action(view, "document.getAnimations().forEach(a => { if (Number.isFinite(a.effect?.getTiming().iterations)) { try { a.finish() } catch (_) {} } })")
    let options = WKSnapshotConfiguration()
    options.snapshotWidth = NSNumber(value: Double(view.bounds.width))
    let image = try await view.takeSnapshot(configuration: options)
    guard let tiff=image.tiffRepresentation, let rep=NSBitmapImageRep(data:tiff),
          let png=rep.representation(using:.png,properties:[:]) else { throw Failure("Could not encode local test view") }
    try png.write(to: dir.appendingPathComponent(name+".png"))
}
@MainActor private func legacyProfile() throws {
    let name = "org.diecloud.testing.legacy." + UUID().uuidString
    guard let defaults = UserDefaults(suiteName:name) else { throw Failure("No isolated suite") }
    defer { defaults.removePersistentDomain(forName:name) }
    defaults.set(true,forKey:"DieCloudeWelcomeV50Shown")
    defaults.set("blue",forKey:"DieCloudeAccentTheme")
    defaults.set("dark",forKey:"DieCloudeAppearance")
    defaults.set(false,forKey:"DieCloudeDynamicThemeEnabled")
    defaults.set(0.35,forKey:"DieCloudePlayerVolume")
    defaults.set([2,1,1,0,0,0,0,0,0,-1],forKey:"equalizerBands")
    let model=SettingsState(defaults:defaults)
    try require(DefaultsKey.hasSeenWelcome(defaults) && model.accent == "blue" && model.appearance == .dark &&
                !model.value(for:"theme") && abs(model.volume-0.35)<0.001 && model.equalizerBands[0]==2,
                "Pre-5.2 preferences were lost")
    // In-memory round trip only: do not open the user's Keychain or installed VPN data.
    let server = VPNServer(name:"Local",scheme:"socks",host:"127.0.0.1",port:18080,rawURI:"socks://127.0.0.1:18080")
    let profile = VPNProfile(key:"local-test-only",servers:[server],selectedURI:server.rawURI)
    let randomKey=SymmetricKey(size:.bits256)
    let encoded = try VPNProfileStore.encode(profile,key:randomKey)
    let restored = try VPNProfileStore.decode(encoded,key:randomKey)
    try require(restored.key==profile.key && restored.servers==profile.servers && restored.selectedIndex==0,"VPN profile round-trip")
    print("PASS isolated 5.0.x settings/welcome migration and synthetic VPN profile encode/decode (no real Keychain access)")
}
@MainActor private func exercise(started: TimeInterval) async throws {
    try legacyProfile()
    try await eventually("real NSWindow") { mainWindow() != nil }
    guard let window = mainWindow() else { throw Failure("No window") }
    // Real NSWindow and web content; don't occupy the user's desktop.
    window.orderOut(nil)
    let toolbar = try web(window, "toolbar"), panel = try web(window, "panel")
    let player = try web(window, "player")
    try require([toolbar,panel,player].allSatisfy { !$0.configuration.websiteDataStore.isPersistent },
                "Smoke would access a persistent WebKit data store")
    try await waitDOM(panel, "welcome", "document.getElementById('welcome')?.hidden === false")
    try await waitDOM(toolbar, "real toolbar", "document.getElementById('toolbar')?.hidden === false")
    if ProcessInfo.processInfo.environment["DIECLOUD_UI_SNAPSHOTS"] != nil {
        window.setContentSize(NSSize(width:1100,height:732))
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitDOM(panel,"1100-point welcome view","window.innerWidth === 1100")
        try await capture(panel,"native-welcome")
    }
    try require(try await panel.evaluateJavaScript("document.querySelector('#welcome .version').textContent") as? String == AppConfig.version,
                "Welcome version mismatch")
    try require(player.url == nil && toolbar.url?.absoluteString == "about:blank" &&
                panel.url?.absoluteString == "about:blank", "Protected startup opened a remote route")
    print(String(format: "INFO launch to rendered native shell: %.0f ms (one isolated run)", (ProcessInfo.processInfo.systemUptime-started)*1000))
    print("PASS first launch: actual AppKit window, production local toolbar/welcome, isolated WebKit stores")
    try await action(panel, "document.querySelector('[data-action=welcomeDone]').click()")
    try await waitDOM(panel, "protected error with explicit bypass",
                      "!document.getElementById('error').hidden && !document.querySelector('[data-action=bypass]').hidden")
    try require(DefaultsKey.hasSeenWelcome(Profile.defaults) && player.url == nil, "Welcome or protected startup did not persist")
    try await action(panel, "document.querySelector('[data-action=bypass]').click()")
    try await waitDOM(player, "file-only player after bypass", "typeof window.__diecloude?.openCommands === 'function'")
    try require(player.url?.standardizedFileURL == AppConfig.homeURL.standardizedFileURL && panel.isHidden,
                "Bypass did not open only the fixture")
    print("PASS unavailable saved VPN shows an error; playback withheld until explicit direct choice (fixture only)")
    try await action(toolbar, "document.querySelector('[data-action=settings]').click()")
    try await waitDOM(panel, "settings", "!document.getElementById('panel').hidden")
    let sizes = [NSSize(width: 760,height: 500), NSSize(width: 1120,height: 720)]
    for s in sizes {
        window.setContentSize(s)
        window.contentView?.layoutSubtreeIfNeeded()
        try await eventually("nonoverlapping player and panel at \(s.width)") {
            let width = window.contentView!.bounds.width
            let wanted = MainWindowGeometry.settingsPanelWidth(for: width)
            return abs(panel.frame.width-wanted)<2 && abs(player.frame.maxX-panel.frame.minX)<2 &&
                abs(panel.frame.maxX-width)<2 && abs(toolbar.frame.height-52)<2
        }
        try await waitDOM(panel,"no horizontal settings overflow at \(s.width)",
                          "document.documentElement.scrollWidth <= window.innerWidth + 1")
    }
    try await action(panel,"document.querySelector('[data-value=dark]').click()")
    try await eventually("appearance persisted") { SettingsState().appearance == .dark }
    try require(window.appearance?.name == .darkAqua, "AppKit appearance not updated")
    try await action(panel,"document.querySelector('[data-value=blue]').click()")
    try await eventually("accent persisted") { SettingsState().accent == "blue" }
    try await action(panel,"document.getElementById('tab-sound').click(); document.getElementById('switch-equalizerEnabled').click()")
    try await eventually("equalizer toggle persisted") { SettingsState().value(for: "equalizerEnabled") }
    try require(try await panel.evaluateJavaScript("document.querySelectorAll('#bands input[type=range]').length") as? Int == 10,
                "Expected ten band controls")
    try await action(panel,"document.querySelectorAll('#presets button')[1].click()")
    try await eventually("preset persisted and typed") { SettingsState().equalizerBands == [6,5,4,3,1,0,0,0,1,2] }
    try await capture(panel,"native-settings-sound")
    try await action(panel,"document.getElementById('tab-services').click(); document.getElementById('switch-focus').click()")
    try await eventually("focus persisted") { SettingsState().value(for: "focus") }
    try await waitDOM(player, "live settings reached player", "window.__diecloude.settings.focus === true && window.__diecloude.settings.accent === 'blue'")
    try await action(panel,"document.getElementById('tab-appearance').click(); document.querySelector('[data-action=resetDesign]').click()")
    try await eventually("design reset preserved playback") {
        let saved = SettingsState()
        return saved.appearance == .system && saved.accent == "mono" && saved.value(for:"equalizerEnabled") &&
            saved.value(for:"focus") && saved.equalizerBands[0] == 6
    }
    print("PASS resize at two native sizes, theme/accent, 10 bands, preset, focus, live JS sync and selective reset")
    try await action(toolbar, "document.querySelector('[data-action=vpn]').click()")
    try await waitDOM(panel, "empty VPN tab", "!document.getElementById('vpn').hidden && !document.getElementById('no-servers').hidden")
    try await action(panel, """
        const key = document.getElementById('key');
        key.value='socks://fixture-only:local-password@127.0.0.1:19090#Local%20fixture';
        key.dispatchEvent(new Event('input'));
        document.querySelector('[data-action=vpnImport]').click();
        """)
    try await waitDOM(panel,"imported synthetic local server without connecting",
                      "document.getElementById('servers').textContent.includes('Local fixture') && document.getElementById('key').value === ''")
    try require(try await panel.evaluateJavaScript("!document.body.innerText.includes('local-password')") as? Bool == true,
                "Import exposed a raw credential in shell")
    try require(!SettingsState().engineValues.keys.contains("discordClientID"), "Private settings reached remote-page payload")
    try await action(panel, "document.querySelector('[data-action=close]').click()")
    try await eventually("panel closes and player expands") {
        panel.isHidden && abs(player.frame.width - window.contentView!.bounds.width)<2
    }
    try await action(toolbar,"document.querySelector('[data-action=commands]').click()")
    try await waitDOM(player, "toolbar command opens real player desk", "document.getElementById('dc-player-commands')?.open")
    try await capture(player,"native-player-desk")
    try await action(player, "window.__diecloude.closeCommands()")
    try require(try await player.evaluateJavaScript("typeof window.webkit?.messageHandlers?.diecloud === 'undefined'") as? Bool == true,
                "Local shell handler leaked into player")
    try require(try await toolbar.evaluateJavaScript("typeof window.webkit?.messageHandlers?.diecloudeBridge === 'undefined'") as? Bool == true,
                "Player handler leaked into local UI")
    print("PASS VPN presentation, close/expand, shared player desk and isolation of native message handlers")
    print("PASS macOS AppKit/WKWebView acceptance; isolated preferences, local fixture, no live playback or physical media keys")
}
MainActor.assumeIsolated {
    guard Profile.temporary, Bundle.main.bundleIdentifier?.hasPrefix("org.diecloud.testing.panel.") == true,
          AppConfig.homeURL.isFileURL, CommandLine.arguments.contains("--temporary-profile")
    else { fatalError("Refusing to start a nonisolated native smoke") }
    // Exercise the real fail-closed startup BEFORE any fixture navigation.
    Profile.defaults.set(true, forKey:"DieCloudeVPNAutoConnect")
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let started = ProcessInfo.processInfo.systemUptime
    let delegate = AppDelegate()
    app.delegate = delegate
    DispatchQueue.main.asyncAfter(deadline:.now()+70) { fputs("FAIL native smoke timed out\n", stderr); exit(1) }
    Task { @MainActor in
        do {
            try await exercise(started: started)
            delegate.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification))
            exit(0)
        } catch {
            delegate.applicationWillTerminate(Notification(name:NSApplication.willTerminateNotification))
            fputs("FAIL \(error)\n", stderr); exit(1)
        }
    }
    withExtendedLifetime(delegate) { app.run() }
}
