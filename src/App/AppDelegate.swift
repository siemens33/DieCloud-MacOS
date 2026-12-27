import AppKit
import WebKit

/// Coordinates two trusted UI surfaces and one independently navigable player.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow!
    private let settings = SettingsState()
    private lazy var webView = PlayerWebView(settings: settings)
    private var nowPlaying: NowPlayingController { webView.nowPlaying }
    private let toolbar = LocalShell(.toolbar)
    private var panel: LocalShell?
    private var panelWidth: NSLayoutConstraint?
    private var webRight: NSLayoutConstraint!
    private var panelOpen = false
    private var welcome = !DefaultsKey.hasSeenWelcome(Profile.defaults)
    private var cinematic = false
    private var cinematicTimeoutStarted = false
    private var cinematicMediaSent = false
    private var cinematicGeneration = 0
    private var cinematicReplay = false
    private var cinematicMuted = false
    private var playerIsPlaying = false
    private var error = ""
    private var blockedRoute = false
    private var engineError = false
    private var pendingTab: String?
    private var pendingNotice: String?
    private var trackTitle = ""
    private var observers: [NSKeyValueObservation] = []
    private var keyEventMonitor: Any?
    private var mouseDown: NSEvent?
    private let updateManager = UpdateManager()
    private let discordRPC = DiscordRPC()
    private let vpn = VPNService()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = AppMenuBuilder.buildMainMenu(target: self)
        cinematic = DefaultsKey.claimCinematic(Profile.defaults, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        #if DIECLOUD_UI_SMOKE
        cinematicMuted = true // Test real decoder/track metadata without interrupting the owner's audio.
        #endif
        buildWindow()
        updateManager.presentationAllowed = { [weak self] in self?.welcome == false && self?.cinematic == false }
        installKeyboardMonitor()
        wireServices()
        configure(toolbar)
        showPanelIfNeeded()
        webView.prepare()
        if vpn.autoConnect {
            blockedRoute = true
            vpn.prepare(connect: true)
        } else {
            webView.allowRoute(port: nil)
        }
        if !Profile.temporary {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self, self.window.isVisible else { return }
                self.updateManager.checkForUpdates(presenting: self.window, silentWhenCurrent: true)
            }
        }
        #if !DIECLOUD_UI_SMOKE
        NSApp.activate(ignoringOtherApps: true)
        #endif
    }

    private func wireServices() {
        webView.onError = { [weak self] message in
            guard let self, !self.blockedRoute, self.error != message else { return }
            self.error = message
            self.showPanelIfNeeded()
        }
        webView.onNotice = { [weak self] in self?.notify($0) }
        webView.onEngineState = { [weak self] found in self?.setEngineStatus(found: found) }
        nowPlaying.onArtworkReady = { [weak self] sourceURL, dataURL in
            guard let self, AppConfig.isSoundCloudPage(self.webView.url) else { return }
            self.webView.callAsyncJavaScript("window.__diecloude?.setResolvedArtwork(source, data)",
                                              arguments: ["source": sourceURL, "data": dataURL], in: nil, in: .page,
                                              completionHandler: nil)
        }
        nowPlaying.onPlayerMissing = { [weak self] in self?.setEngineStatus(found: false) }
        nowPlaying.onPlayerFound = { [weak self] in self?.setEngineStatus(found: true) }
        nowPlaying.onVolumeChanged = { [weak self] volume, muted in
            self?.settings.setVolume(volume, muted: muted)
            self?.webView.markSettingsChanged()
        }
        nowPlaying.onEscapePressed = { [weak self] in
            guard let self, self.panelOpen else { return }
            self.setPanelOpen(false)
        }
        nowPlaying.onMetadataChanged = { [weak self] title, artist in
            guard let self else { return }
            self.trackTitle = [artist, title].filter { !$0.isEmpty }.joined(separator: " — ")
            self.renderToolbar()
        }
        nowPlaying.onPlaybackChanged = { [weak self] playback in
            self?.playerIsPlaying = playback.playing
            self?.discordRPC.update(playback)
        }
        discordRPC.onStatusChanged = { [weak self] _ in self?.render() }
        discordRPC.setEnabled(settings.value(for: "discordRPC"))
        vpn.onState = { [weak self] in self?.render() }
        vpn.onRoute = { [weak self] port in self?.allowRoute(port) }
        vpn.onFailure = { [weak self] message in
            guard let self else { return }
            self.blockedRoute = true
            self.webView.suspendRoute()
            self.error = message
            self.showPanelIfNeeded()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(accentChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    private func allowRoute(_ port: Int?) {
        blockedRoute = false
        error = ""
        webView.allowRoute(port: port)
        showPanelIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyEventMonitor { NSEvent.removeMonitor(keyEventMonitor) }
        observers.removeAll()
        NotificationCenter.default.removeObserver(self)
        webView.shutdown()
        vpn.terminate()
        discordRPC.setEnabled(false)
        Profile.finish()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    private func buildWindow() {
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 820)
        window = NSWindow(contentRect: frame,
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = AppConfig.name
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.appearance = settings.appearance.nativeValue
        window.contentMinSize = AppConfig.minSize
        window.autorecalculatesKeyViewLoop = true
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.fullScreenPrimary]
        window.delegate = self
        var restored = false
        if !Profile.temporary {
            window.setFrameAutosaveName("DieCloudeMainWindow")
            restored = window.setFrameUsingName("DieCloudeMainWindow")
        }
        if let screen = window.screen ?? NSScreen.main {
            let fitted = MainWindowGeometry.fittedFrame(window.frame, in: screen.visibleFrame,
                                                        minimum: AppConfig.minSize, restoring: restored)
            window.setFrame(fitted, display: false)
        } else if !restored { window.center() }

        let root = WindowSurface(frame: window.contentView?.bounds ?? frame)
        window.contentView = root
        root.addSubview(toolbar.view)
        root.addSubview(webView)
        webRight = webView.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        NSLayoutConstraint.activate([
            toolbar.view.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.view.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 96),
            toolbar.view.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -136),
            toolbar.view.heightAnchor.constraint(equalToConstant: 52),
            webView.topAnchor.constraint(equalTo: toolbar.view.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webRight, webView.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])
        observers = [\.isLoading, \PlayerWebView.canGoBack, \PlayerWebView.canGoForward].map { key in
            webView.observe(key, options: [.new]) { [weak self] _, _ in
                DispatchQueue.main.async { self?.renderToolbar() }
            }
        }
        observers.append(webView.observe(\.title, options: [.new]) { [weak self] view, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.window.title = view.title.flatMap { $0.isEmpty ? nil : "DieCloud · " + $0 } ?? "DieCloud"
                self.renderToolbar()
            }
        })
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    func windowDidResize(_ notification: Notification) { fitPanel() }

    private func fitPanel() {
        guard let panelWidth, let root = window.contentView else { return }
        let width = root.bounds.width
        let sidebar = MainWindowGeometry.settingsPanelWidth(for: width)
        panelWidth.constant = panelOpen ? sidebar : width
        webRight.constant = panelOpen ? -sidebar : 0
    }

    private func configure(_ shell: LocalShell) {
        shell.onReady = { [weak self] in self?.render(focus: true) }
        shell.onAction = { [weak self] action, body in self?.handle(action, body) }
        shell.onFailure = { [weak self, weak shell] in
            guard let self else { return }
            if shell?.role == .panel { self.completeCinematic(reason: "unavailable") }
            guard self.window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = "Не удалось открыть интерфейс DieCloud"
            alert.informativeText = "Перезапустите приложение. Если ошибка повторится, переустановите DieCloud."
            alert.addButton(withTitle: "Закрыть")
            alert.beginSheetModal(for: self.window)
        }
        shell.load()
    }

    private func createPanel() {
        guard panel == nil, let root = window.contentView else { return }
        let shell = LocalShell(.panel)
        panel = shell
        root.addSubview(shell.view)
        let width = shell.view.widthAnchor.constraint(equalToConstant: root.bounds.width)
        panelWidth = width
        NSLayoutConstraint.activate([
            shell.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            shell.view.topAnchor.constraint(equalTo: toolbar.view.bottomAnchor),
            shell.view.bottomAnchor.constraint(equalTo: root.bottomAnchor), width
        ])
        configure(shell)
    }

    private var panelView: String? {
        if cinematic { return "cinematic" }
        if panelOpen { return "settings" }
        if welcome { return "welcome" }
        if !error.isEmpty { return "error" }
        return nil
    }

    private func showPanelIfNeeded() {
        let visible = panelView != nil
        if visible { createPanel() }
        panel?.view.isHidden = !visible
        webView.isHidden = visible && !panelOpen
        fitPanel()
        window.contentView?.layoutSubtreeIfNeeded()
        window.recalculateKeyViewLoop()
        if visible { window.makeFirstResponder(panel?.view) }
        else { window.makeFirstResponder(webView) }
        render(focus: visible)
    }

    private func setPanelOpen(_ value: Bool, tab: String? = nil) {
        guard !value || (!welcome && !cinematic) else { return }
        panelOpen = value
        pendingTab = tab
        if value { vpn.prepare() }
        showPanelIfNeeded()
    }

    private func renderToolbar() {
        guard toolbar.ready else { return }
        toolbar.render([
            "view": "toolbar", "version": AppConfig.version, "panelOpen": panelOpen,
            "title": engineError ? "" : String(trackTitle.prefix(512)), "engineError": engineError,
            "canBack": webView.canGoBack && !blockedRoute && !cinematic, "canForward": webView.canGoForward && !blockedRoute && !cinematic,
            "loading": webView.isLoading || (blockedRoute && vpn.busy),
            "settings": settings.shellValues, "vpn": vpn.values(includeServers: false)
        ])
        if let pendingNotice {
            toolbar.notify(pendingNotice, error: true)
            self.pendingNotice = nil
        }
    }

    private func render(focus: Bool = false) {
        renderToolbar()
        guard let panelView, let panel, panel.ready else { return }
        if cinematic && !cinematicTimeoutStarted {
            cinematicTimeoutStarted = true
            // Native fallback if the content process stalls or JS cannot end the intro.
            let generation = cinematicGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                guard let self, self.cinematicGeneration == generation else { return }
                self.completeCinematic(reason: "unavailable")
            }
        }
        panel.render([
            "view": panelView, "version": AppConfig.version, "panelOpen": panelOpen, "engineError": engineError,
            "cinematicMuted": cinematicMuted,
            "settings": settings.shellValues, "discordStatus": discordRPC.status,
            "vpn": vpn.values(includeServers: panelOpen),
            "error": error, "canBypass": blockedRoute && !vpn.busy
        ], tab: pendingTab, focus: focus)
        pendingTab = nil
    }

    private func replayCinematic() {
        guard panelOpen, !welcome, !cinematic else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            DefaultsKey.consumeCinematic(Profile.defaults)
            panel?.notify("Заставка отключена настройкой уменьшения движения.")
            return
        }
        cinematicGeneration += 1
        cinematic = true
        cinematicReplay = true
        cinematicMuted = playerIsPlaying
        #if DIECLOUD_UI_SMOKE
        cinematicMuted = true
        #endif
        cinematicTimeoutStarted = false
        cinematicMediaSent = false
        panelOpen = false
        pendingTab = nil
        showPanelIfNeeded()
    }

    private func completeCinematic(reason: String) {
        guard cinematic else { return }
        if reason == "ended" || reason == "skip" || reason == "reducedMotion" {
            DefaultsKey.consumeCinematic(Profile.defaults)
        }
        cinematic = false
        let replay = cinematicReplay
        cinematicReplay = false
        cinematicMuted = false
        if replay { panelOpen = true; pendingTab = "services" }
        showPanelIfNeeded()
        if replay && reason == "unavailable" { panel?.notify("Не удалось воспроизвести заставку.", error: true) }
        updateManager.flushPendingPresentation()
    }

    private func notify(_ message: String) {
        if panelOpen, let panel, panel.ready { panel.notify(message, error: true) }
        else if toolbar.ready { toolbar.notify(message, error: true) }
        else { pendingNotice = message }
    }

    private func handle(_ action: String, _ body: [String: Any]) {
        if cinematic && !["cinematicMedia", "cinematicDone", "drag", "maximize"].contains(action) { return }
        switch action {
        case "back": goBack(nil)
        case "forward": goForward(nil)
        case "home": loadHome(nil)
        case "reload": reloadPage(nil)
        case "toggleAdBlock": toggleAdBlockFromMenu(nil)
        case "settings": toggleInfoPanel(nil)
        case "vpn": setPanelOpen(true, tab: "vpn")
        case "close": if panelOpen { setPanelOpen(false) }
        case "set":
            if panelOpen, let key = body["key"] as? String, let value = body["value"] { update(key, value: value) }
        case "resetDesign":
            guard panelOpen else { return }
            settings.resetDesign()
            window.appearance = settings.appearance.nativeValue
            webView.syncSettings()
            render()
            panel?.notify("Оформление сброшено")
        case "updates": checkForUpdates(nil)
        case "cinematicMedia":
            guard body.count == 1, cinematic, !cinematicMediaSent, let panel else { return }
            cinematicMediaSent = true
            let generation = cinematicGeneration
            panel.playCinematic { [weak self] success in
                guard let self, self.cinematicGeneration == generation else { return }
                if !success { self.completeCinematic(reason: "unavailable") }
            }
        case "cinematicDone":
            guard body.count == 2, let reason = body["reason"] as? String,
                  ["ended", "skip", "reducedMotion", "unavailable"].contains(reason) else { return }
            completeCinematic(reason: reason)
        case "cinematicReplay":
            guard body.count == 1 else { return }
            replayCinematic()
        case "welcomeDone":
            guard welcome, !cinematic else { return }
            Profile.defaults.set(true, forKey: DefaultsKey.welcome)
            welcome = false
            showPanelIfNeeded()
            updateManager.flushPendingPresentation()
        case "retry": reloadPage(nil)
        case "bypass":
            guard blockedRoute, !vpn.busy, !vpn.connected, !error.isEmpty else { return }
            allowRoute(nil)
        case "vpnImport":
            if panelOpen, let input = body["value"] as? String { vpn.refresh(input) }
        case "vpnConnect":
            if panelOpen, let index = body["index"] as? Int { vpn.connect(index: index) }
        case "vpnDisconnect": if panelOpen { vpn.disconnect() }
        case "vpnPing": if panelOpen { vpn.pingAll() }
        case "drag":
            if let mouseDown, NSEvent.pressedMouseButtons & 1 != 0 { window.performDrag(with: mouseDown) }
        case "maximize": window.performZoom(nil)
        default: break
        }
    }

    private func setEngineStatus(found: Bool) {
        guard engineError == found else { return }
        engineError = !found
        if !found {
            nowPlaying.clearDiscordPlayback()
            notify("Панель плеера SoundCloud пока недоступна.")
        }
        render()
    }

    private func update(_ key: String, value: Any) {
        if key == "vpnAutoConnect", let enabled = SettingsState.boolean(value) {
            vpn.autoConnect = enabled
            return
        }
        guard settings.update(key, value: value) else {
            notify("Проверьте значение. Сохранена предыдущая настройка.")
            render()
            return
        }
        switch key {
        case "appearance": window.appearance = settings.appearance.nativeValue
        case "adBlock": webView.syncBlocker()
        case "discordRPC": discordRPC.setEnabled(settings.value(for: key))
        default: break
        }
        if !key.hasPrefix("discord") { webView.syncSettings() }
        if key == "equalizerBands" { panel?.render(["settings": settings.shellValues]) }
        else { render() }
    }

    @objc private func accentChanged() {
        if settings.accent == "system" { webView.syncSettings(); render() }
    }

    @objc func showAbout(_ sender: Any?) { setPanelOpen(true, tab: "services") }
    @objc func toggleInfoPanel(_ sender: Any?) { setPanelOpen(!panelOpen) }
    @objc func toggleFocusFromMenu(_ sender: Any?) { update("focus", value: !settings.value(for: "focus")) }
    @objc func toggleAdBlockFromMenu(_ sender: Any?) { update("adBlock", value: !settings.value(for: "adBlock")) }
    @objc func checkForUpdates(_ sender: Any?) {
        updateManager.checkForUpdates(presenting: window, silentWhenCurrent: false)
    }
    @objc func loadHome(_ sender: Any?) { webView.home() }
    @objc func goBack(_ sender: Any?) { if webView.canGoBack && !blockedRoute { webView.goBack() } }
    @objc func goForward(_ sender: Any?) { if webView.canGoForward && !blockedRoute { webView.goForward() } }
    @objc func reloadPage(_ sender: Any?) {
        if blockedRoute { vpn.prepare(connect: true) }
        else { webView.retry() }
    }

    private func installKeyboardMonitor() {
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .systemDefined, .leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .systemDefined { return self.handleSystemMediaKeyEvent(event) ? nil : event }
            guard event.window === self.window else { return event }
            if event.type == .leftMouseDown || event.type == .leftMouseUp {
                self.mouseDown = event.type == .leftMouseDown ? event : nil
                return event
            }
            switch event.keyCode {
            case 53 where self.cinematic:
                if !event.isARepeat { self.completeCinematic(reason: "skip") }
            case 53 where self.panelOpen:
                if !event.isARepeat { self.setPanelOpen(false) }
            case 53 where self.welcome:
                // Holding Escape must not skip the intro and dismiss the welcome.
                if !event.isARepeat { self.handle("welcomeDone", [:]) }
            case 97:
                let focused = self.window.firstResponder as? NSView
                if focused?.isDescendant(of: self.toolbar.view) == true {
                    if let panel = self.panel, self.panelView != nil {
                        self.window.makeFirstResponder(panel.view)
                        panel.focus()
                    } else { self.window.makeFirstResponder(self.webView) }
                } else {
                    self.window.makeFirstResponder(self.toolbar.view)
                    self.toolbar.focus()
                }
            case 98: self.playerPreviousTrack(nil)
            case 100: self.playerTogglePlay(nil)
            case 101: self.playerNextTrack(nil)
            default: return event
            }
            return nil
        }
    }

    @discardableResult
    private func handleSystemMediaKeyEvent(_ event: NSEvent) -> Bool {
        guard event.type == .systemDefined, event.subtype.rawValue == 8 else { return false }
        let data = event.data1
        let keyCode = Int32((data & 0xFFFF0000) >> 16)
        let keyFlags = (data & 0x0000FFFF)
        let keyState = (((keyFlags & 0xFF00) >> 8)) == 0xA // 0xA = key down

        guard keyState else { return false }

        let action: (() -> Void)?
        // NX_KEYTYPE_PLAY = 16, NX_KEYTYPE_NEXT = 17, NX_KEYTYPE_PREVIOUS = 18, NX_KEYTYPE_FAST = 19, NX_KEYTYPE_REWIND = 20
        switch keyCode {
        case 16: action = { [weak self] in self?.playerTogglePlay(nil) }
        case 17, 19: action = { [weak self] in self?.playerNextTrack(nil) }
        case 18, 20: action = { [weak self] in self?.playerPreviousTrack(nil) }
        default: action = nil
        }
        guard let action else { return false }

        // Если мы ещё не владеем системным NowPlaying (например, до старта первого трека),
        // срабатываем сразу; иначе ждём 65 мс, чтобы не продублировать вызов MPRemoteCommandCenter.
        if !nowPlaying.isActiveSystemNowPlayingClient {
            action()
            return true
        }
        let triggerUptime = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.065) { [weak self] in
            guard let self else { return }
            if self.nowPlaying.lastRemoteCommandUptime < triggerUptime - 0.15 {
                action()
            }
        }
        return true
    }

    @objc func playerTogglePlay(_ sender: Any?) {
        // This method is an explicit transport action (hardware key or ⌥Space).
        // Ordinary spaces in editable fields are handled by the web view.
        webView.performPlayerAction(PlayerScripts.togglePlay)
    }
    @objc func playerNextTrack(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.nextTrack) }
    @objc func playerPreviousTrack(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.previousTrack) }
    @objc func playerSeekForward(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.seekBy(10)) }
    @objc func playerSeekBackward(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.seekBy(-10)) }
    @objc func playerVolumeUp(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.changeVolume(0.05)) }
    @objc func playerVolumeDown(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.changeVolume(-0.05)) }
    @objc func playerToggleMute(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.toggleMute) }
    @objc func playerToggleLike(_ sender: Any?) { webView.performPlayerAction(PlayerScripts.toggleLike) }

}
