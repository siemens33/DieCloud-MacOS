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
    for version in [500,501,502,503] { defaults.set(true, forKey:"DieCloudeWelcomeV\(version)Shown") }
    defaults.set(true, forKey:DefaultsKey.cinematic) // 5.2.1's premature legacy reservation.
    try require(DefaultsKey.claimCinematic(defaults, reduceMotion: false),
                "Upgrade with legacy welcome/film marker must offer approved movie")
    try require(DefaultsKey.hasSeenWelcome(defaults) && defaults.bool(forKey:DefaultsKey.approvedCinematicAttempted) &&
                !defaults.bool(forKey:DefaultsKey.approvedCinematicConsumed) &&
                !DefaultsKey.claimCinematic(defaults, reduceMotion: false), "Attempt must not consume or repeat a failed film")
    DefaultsKey.consumeCinematic(defaults)
    try require(defaults.bool(forKey:DefaultsKey.approvedCinematicConsumed) && !DefaultsKey.claimCinematic(defaults, reduceMotion: false),
                "A successful or explicitly skipped film must not repeat")
    for version in [50,500,501,502,503] { defaults.removeObject(forKey:"DieCloudeWelcomeV\(version)Shown") }
    defaults.removeObject(forKey:DefaultsKey.approvedCinematicAttempted)
    defaults.removeObject(forKey:DefaultsKey.approvedCinematicConsumed)
    try require(!DefaultsKey.claimCinematic(defaults, reduceMotion: true) &&
                defaults.bool(forKey:DefaultsKey.approvedCinematicAttempted) &&
                defaults.bool(forKey:DefaultsKey.approvedCinematicConsumed) &&
                !DefaultsKey.hasSeenWelcome(defaults), "Reduced motion should consume only the movie")
    // In-memory round trip only: do not open the user's Keychain or installed VPN data.
    let server = VPNServer(name:"Local",scheme:"socks",host:"127.0.0.1",port:18080,rawURI:"socks://127.0.0.1:18080")
    let profile = VPNProfile(key:"local-test-only",servers:[server],selectedURI:server.rawURI)
    let randomKey=SymmetricKey(size:.bits256)
    let encoded = try VPNProfileStore.encode(profile,key:randomKey)
    let restored = try VPNProfileStore.decode(encoded,key:randomKey)
    try require(restored.key==profile.key && restored.servers==profile.servers && restored.selectedIndex==0,"VPN profile round-trip")
    print("PASS isolated 5.0.x settings/welcome migration and synthetic VPN profile encode/decode (no real Keychain access)")
}
@MainActor private func updateOfferFixture() throws {
    let repository = UpdateRepository(owner:"siemens33", name:"DieCloud-MacOS")!
    let current = UpdateVersion("5.2.0")!, next = UpdateVersion("5.2.1")!
    let name = "DieCloud-5.2.1-macos-universal.dmg"
    let url = URL(string:repository.downloadAddress(tag:"v5.2.1", asset:name))!
    let manifest = URL(string:repository.downloadAddress(tag:"v5.2.1", asset:"SHA256SUMS.txt"))!
    func package(_ checksum: URL?) -> UpdateReleasePolicy.Package {
        .init(version:next, assetName:name, url:url,
              notes:"Новая версия\r\n\t<iframe>не HTML</iframe>\u{202e}" + String(repeating:"я", count:9000),
              assetBytes:3, manifestURL:checksum)
    }
    let missing = UpdateOfferDialog(current:current, package:package(nil), repository:repository)
    try require(!missing.downloadButton.isEnabled, "Update without a verified manifest could download")
    let wrong = URL(string:repository.downloadAddress(tag:"v5.3.0", asset:"SHA256SUMS.txt"))!
    try require(!VerifiedUpdateDownload.canDownload(package(wrong), repository:repository), "Cross-tag manifest accepted")
    let offer = UpdateOfferDialog(current:current, package:package(manifest), repository:repository)
    try require(offer.downloadButton.isEnabled && offer.panel.defaultButtonCell === offer.laterButton.cell &&
                offer.panel.initialFirstResponder === offer.laterButton, "Unsafe default action or disabled valid update")
    try require(offer.notesView.isSelectable && !offer.notesView.isEditable && !offer.notesView.isRichText &&
                offer.notesView.string.contains("<iframe>не HTML</iframe>") && !offer.notesView.string.contains("\u{202e}") &&
                offer.notesView.string.contains("Заметки сокращены"), "Release note text not bounded/inert")
    if let root = offer.panel.contentView {
        func checkControls() throws {
            root.layoutSubtreeIfNeeded()
            for button in [offer.downloadButton, offer.laterButton, offer.skipButton] {
                let frame = button.convert(button.bounds, to:root)
                try require(frame.width > 0 && frame.height > 0 && root.bounds.insetBy(dx:-1, dy:-1).contains(frame),
                            "Update dialog button clipped: \(button.title)")
            }
        }
        try checkControls()
        offer.setDownloading()
        offer.show(.downloading(1,3))
        try require(!offer.downloadButton.isEnabled && offer.laterButton.title == "Отмена", "Transfer cancel action not available")
        try checkControls()
        offer.readyToOpen()
        try require(offer.downloadButton.title == "Открыть проверенный DMG" && offer.downloadButton.isEnabled,
                    "No explicit verified-package open action")
        try checkControls()
        offer.panel.setContentSize(NSSize(width:560,height:495))
        try checkControls()
    } else { throw Failure("No native update panel content") }

    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("diecloud-update-fixture-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:false)
    defer { try? FileManager.default.removeItem(at:folder) }
    let file = folder.appendingPathComponent("synthetic.dmg")
    try Data("abc".utf8).write(to:file)
    let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
    try VerifiedUpdateDownload.verify(file:file, bytes:3, checksum:digest)
    do {
        try VerifiedUpdateDownload.verify(file:file, bytes:4, checksum:digest)
        throw Failure("Wrong byte count accepted")
    } catch VerifiedUpdateDownload.Failure.sizeMismatch { }
    try Data("abd".utf8).write(to:file)
    do {
        try VerifiedUpdateDownload.verify(file:file, bytes:3, checksum:digest)
        throw Failure("Tampered package accepted")
    } catch VerifiedUpdateDownload.Failure.digestMismatch { }
    do {
        try VerifiedUpdateDownload.verify(file:file, bytes:3, checksum:digest, cancelled:{ true })
        throw Failure("Cancellation ignored")
    } catch VerifiedUpdateDownload.Failure.cancelled { }
    print("PASS native update offer layout, safe defaults, bounded inert notes, verified bytes and cancellation (no network or installer)")
}

@MainActor private func exercise(started: TimeInterval) async throws {
    try legacyProfile()
    try updateOfferFixture()
    try await eventually("real NSWindow") { mainWindow() != nil }
    guard let window = mainWindow() else { throw Failure("No window") }
    // Keep the isolated window visible briefly: an ordered-out WKWebView can
    // suspend media and cannot prove that the real H.264 decoder is working.
    // The test build mutes the movie; no real user playback/profile is touched.
    window.orderFrontRegardless()
    let legacyLaunch = CommandLine.arguments.contains("--legacy-cinematic-fixture")
    let toolbar = try web(window, "toolbar"), panel = try web(window, "panel")
    let player = try web(window, "player")
    try require([toolbar,panel,player].allSatisfy { !$0.configuration.websiteDataStore.isPersistent },
                "Smoke would access a persistent WebKit data store")
    try await waitDOM(panel, "cinematic or normal startup", """
        document.getElementById('cinematic')?.hidden === false ||
        document.getElementById('welcome')?.hidden === false ||
        document.getElementById('error')?.hidden === false
        """)
    let webReducedMotion = (try await panel.evaluateJavaScript("matchMedia('(prefers-reduced-motion: reduce)').matches") as? Bool) == true
    let reducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || webReducedMotion
    if reducedMotion {
        print("PASS cinematic omitted by system reduced-motion policy")
    } else {
        try await waitDOM(panel, "actual WKWebView cinematic playback", """
            (() => { const f=document.getElementById('cinematic-film');
                     return !document.getElementById('cinematic').hidden && f.readyState >= 2 &&
                         f.currentTime > 0.1 && f.videoWidth === 1280 && f.videoHeight === 720 && !f.paused })()
            """)
        let audioEvidence = try await panel.evaluateJavaScript("""
            (()=>{const f=document.getElementById('cinematic-film');return {
                tracks: typeof f.audioTracks?.length==='number' ? f.audioTracks.length : -1,
                time:f.currentTime, muted:f.muted}})()
            """) as? [String:Any]
        if let tracks = audioEvidence?["tracks"] as? Int, tracks >= 0 {
            try require(tracks > 0, "Movie decoder exposed no audio track")
        }
        try require(audioEvidence?["muted"] as? Bool == true, "Smoke must not play audio on owner's desktop")
        print("PASS production WKWebView H.264 playback advanced; audio metadata \(audioEvidence ?? [:])")
        try await action(panel, "document.getElementById('cinematic-skip').click()")
    }
    try await eventually("approved movie consumed independently of welcome") {
        Profile.defaults.bool(forKey:DefaultsKey.approvedCinematicAttempted) &&
        Profile.defaults.bool(forKey:DefaultsKey.approvedCinematicConsumed)
    }
    try require(DefaultsKey.hasSeenWelcome(Profile.defaults) == legacyLaunch, "Cinematic changed prior welcome state")
    // Keep an offscreen native window alive until the terminal smoke assertions.
    window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
    try require(!DefaultsKey.claimCinematic(Profile.defaults, reduceMotion: false), "Consumed cinematic may replay automatically")
    try await waitDOM(toolbar, "real toolbar", "document.getElementById('toolbar')?.hidden === false")
    if !legacyLaunch {
        try await waitDOM(panel, "welcome", "document.getElementById('welcome')?.hidden === false")
        if ProcessInfo.processInfo.environment["DIECLOUD_UI_SNAPSHOTS"] != nil {
            window.setContentSize(NSSize(width:1100,height:732))
            window.contentView?.layoutSubtreeIfNeeded()
            try await waitDOM(panel,"1100-point welcome view","window.innerWidth === 1100")
            try await capture(panel,"native-welcome")
        }
        try require(try await panel.evaluateJavaScript("document.querySelector('#welcome .version').textContent") as? String == AppConfig.version,
                    "Welcome version mismatch")
        try await action(panel, "document.querySelector('[data-action=welcomeDone]').click()")
    } else {
        try await waitDOM(panel, "upgraded profile does not revisit welcome", "document.getElementById('welcome').hidden")
    }
    try require(player.url == nil && toolbar.url?.absoluteString == "about:blank" &&
                panel.url?.absoluteString == "about:blank", "Protected startup opened a remote route")
    print(String(format: "INFO launch to rendered native shell: %.0f ms (one isolated run)", (ProcessInfo.processInfo.systemUptime-started)*1000))
    print("PASS native \(legacyLaunch ? "upgraded" : "fresh") profile: movie and welcome are independent")
    try await waitDOM(panel, "protected error with explicit bypass",
                      "!document.getElementById('error').hidden && !document.querySelector('[data-action=bypass]').hidden")
    try require(DefaultsKey.hasSeenWelcome(Profile.defaults) && player.url == nil, "Welcome or protected startup did not persist")
    try await action(panel, "document.querySelector('[data-action=bypass]').click()")
    try await waitDOM(player, "file-only player after bypass", "typeof window.__diecloude?.togglePlay === 'function'")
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
    try require(try await toolbar.evaluateJavaScript("!document.querySelector('[data-action=commands]')") as? Bool == true,
                "Removed desk button is still present")
    try require(try await player.evaluateJavaScript("typeof window.__diecloude?.openCommands === 'undefined' && !document.getElementById('dc-player-commands')") as? Bool == true,
                "Removed desk is still installed")
    try await capture(player,"native-player")
    try require(try await player.evaluateJavaScript("typeof window.webkit?.messageHandlers?.diecloud === 'undefined'") as? Bool == true,
                "Local shell handler leaked into player")
    try require(try await toolbar.evaluateJavaScript("typeof window.webkit?.messageHandlers?.diecloudeBridge === 'undefined'") as? Bool == true,
                "Player handler leaked into local UI")
    print("PASS VPN presentation, close/expand, native player and isolation of native message handlers")
    print("PASS macOS AppKit/WKWebView acceptance; isolated preferences, local fixture, no live playback or physical media keys")
}
MainActor.assumeIsolated {
    guard Profile.temporary, Bundle.main.bundleIdentifier?.hasPrefix("org.diecloud.testing.panel.") == true,
          AppConfig.homeURL.isFileURL, CommandLine.arguments.contains("--temporary-profile")
    else { fatalError("Refusing to start a nonisolated native smoke") }
    // Exercise the real fail-closed startup BEFORE any fixture navigation.
    Profile.defaults.set(true, forKey:"DieCloudeVPNAutoConnect")
    if CommandLine.arguments.contains("--legacy-cinematic-fixture") {
        // Mirror the user's pre-5.2.2 welcome flags without reading any actual profile.
        for version in [500,501,502,503] { Profile.defaults.set(true, forKey:"DieCloudeWelcomeV\(version)Shown") }
    }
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
    fputs("FAIL native smoke returned from app.run before terminal assertions\n", stderr)
    exit(1)
}
