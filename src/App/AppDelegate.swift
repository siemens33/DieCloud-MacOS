import AppKit
import WebKit
import QuartzCore
import Network

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow!
    private var webView: WKWebView!
    private var progress: NSProgressIndicator!
    private var titleLabel: NSTextField!
    private var sidePanel: NSView!
    private var sidePanelWidth: NSLayoutConstraint?
    private var settingsCloseButton: NSButton!
    private var settingsToolbarButton: ToolbarButton?
    private weak var focusBeforeSettings: NSView?
    private var webTrailingToWindow: NSLayoutConstraint!
    private var webTrailingToSettings: NSLayoutConstraint!
    private var observations: [NSKeyValueObservation] = []
    private var keyEventMonitor: Any?
    private var adBlockRuleList: WKContentRuleList?
    private var vpnController: VPNWindowController?
    private let updateManager = UpdateManager()
    private var vpnHealthTimer: Timer?
    private let settings = SettingsState()
    private let nowPlaying = NowPlayingController()
    private let discordRPC = DiscordRPC()

    private lazy var themeEngineSource: String = Self.loadThemeEngineSource()
    private var isAppProxyEnabled = false
    private var adBlockToolbarButton: ToolbarButton?
    private var needsSettingsSync = false
    private var panelVisible = false

    private var engineStatusLabel: NSTextField!
    private var statusBanner: NSView!
    private var statusBannerLabel: NSTextField!
    private var errorOverlay: NSView!
    private var errorDetail: NSTextField!
    private var playerMissingAnnounced = false
    private var connectionRetryWorkItem: DispatchWorkItem?

    // MARK: - Жизненный цикл

    func applicationDidFinishLaunching(_ notification: Notification) {
        migrateLegacyDefaultsIfNeeded()
        NSApp.mainMenu = AppMenuBuilder.buildMainMenu(target: self)
        buildWindow()
        installKeyboardMonitor()
        wireNowPlaying()
        compileAdBlockRules()
        loadHome(nil)
        NSApp.activate(ignoringOtherApps: true)
        showWelcomeIfNeeded()
        configureBackgroundServices()
        startVPNHealthCheck()
    }

    private func wireNowPlaying() {
        nowPlaying.onArtworkReady = { [weak self] sourceURL, dataURL in
            guard let self,
                  AppConfig.isSoundCloudPage(self.webView?.url),
                  let json = try? JSONSerialization.data(withJSONObject: [sourceURL, dataURL]),
                  let payload = String(data: json, encoding: .utf8) else { return }
            self.webView?.evaluateJavaScript("window.__diecloude?.setResolvedArtwork(...\(payload))", completionHandler: nil)
        }
        nowPlaying.onPlayerMissing = { [weak self] in self?.setEngineStatus(found: false) }
        nowPlaying.onPlayerFound = { [weak self] in self?.setEngineStatus(found: true) }
        nowPlaying.onVolumeChanged = { [weak self] vol, muted in
            self?.settings.setVolume(vol, muted: muted)
        }
        nowPlaying.onEscapePressed = { [weak self] in
            guard let self, self.panelVisible else { return }
            self.setPanelVisible(false)
        }
        nowPlaying.onPlaybackChanged = { [weak self] playback in
            self?.discordRPC.update(playback)
        }
        discordRPC.setClientID(settings.discordClientID)
        discordRPC.setEnabled(settings.value(for: "discordRPC") == true)
    }

    private func migrateLegacyDefaultsIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: DefaultsKey.darkThemeFix) else { return }
        defaults.set(true, forKey: DefaultsKey.modernDesign)
        defaults.set(false, forKey: DefaultsKey.glassPanels)
        defaults.set(true, forKey: DefaultsKey.roundedCards)
        defaults.set(true, forKey: DefaultsKey.artworkHover)
        defaults.set(true, forKey: DefaultsKey.theme)
        defaults.set(true, forKey: DefaultsKey.darkThemeFix)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { window.makeKeyAndOrderFront(nil) }
        return true
    }

    // MARK: - Мониторы клавиш (Esc, F7/F8/F9 и аппаратные мультимедиа-клавиши)

    private func installKeyboardMonitor() {
        // Локальный монитор: Esc закрывает настройки, F7/F8/F9 и медиа-события управляют плеером.
        // Фоновые аппаратные медиа-клавиши, наушники, Пункт управления и Alcove обрабатываются
        // нативно через MPRemoteCommandCenter (без дублирующего global monitor и двойных нажатий).
        keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .systemDefined]) { [weak self] event in
            guard let self else { return event }

            if event.type == .keyDown {
                // Esc закрывает боковую панель настроек
                if event.keyCode == 53, self.panelVisible, event.window === self.window {
                    self.setPanelVisible(false)
                    return nil
                }

                // Не перехватываем F7/F8/F9 если фокус в нативном текстовом поле ввода (настройки)
                if let responder = self.window.firstResponder,
                   let textView = responder as? NSTextView,
                   textView.isFieldEditor {
                    return event
                }

                // Клавиатурные клавиши F7 (Предыдущий), F8 (Пауза/Воспроизведение), F9 (Следующий)
                switch event.keyCode {
                case 98: // F7
                    self.playerPreviousTrack(nil)
                    return nil
                case 100: // F8
                    self.playerTogglePlay(nil)
                    return nil
                case 101: // F9
                    self.playerNextTrack(nil)
                    return nil
                default:
                    break
                }
            } else if event.type == .systemDefined {
                if self.handleSystemMediaKeyEvent(event) {
                    return nil
                }
            }

            return event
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

    // MARK: - Окно и тулбар

    private func buildWindow() {
        let frame = NSRect(x: 0, y: 0, width: 1280, height: 820)
        window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = AppConfig.name
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.appearance = settings.appearance.nativeValue
        window.autorecalculatesKeyViewLoop = true
        window.contentMinSize = AppConfig.minSize
        window.delegate = self
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.fullScreenPrimary]
        window.setFrameAutosaveName("DieCloudeMainWindow")
        let restored = window.setFrameUsingName("DieCloudeMainWindow")
        if let screen = window.screen ?? NSScreen.main {
            let minimum = window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
            let fitted = MainWindowGeometry.fittedFrame(window.frame, in: screen.visibleFrame,
                                                        minimum: minimum, restoring: restored)
            if fitted != window.frame { window.setFrame(fitted, display: false) }
        } else if !restored {
            window.center()
        }

        let root = NativeSurfaceView(fill: NativeTheme.canvas)
        root.frame = frame
        window.contentView = root

        let toolbar = NativeGlassSurface(material: .headerView, cornerRadius: 15, dragsWindow: true)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(toolbar)

        let adBlock = SettingsSidePanelBuilder.symbolButton(
            "hand.raised.fill",
            action: #selector(toggleAdBlockFromMenu(_:)),
            target: self,
            tooltip: "Режим без рекламы (⌘⇧A)"
        )
        adBlockToolbarButton = adBlock
        syncAdBlockToolbarButton()
        let vpn = SettingsSidePanelBuilder.symbolButton(
            "lock.shield.fill",
            action: #selector(openVPN(_:)),
            target: self,
            tooltip: "VPN — только \(AppConfig.name)"
        )
        let info = SettingsSidePanelBuilder.symbolButton(
            "slider.horizontal.3",
            action: #selector(toggleInfoPanel(_:)),
            target: self,
            tooltip: "Настройки (⌘,)"
        )
        settingsToolbarButton = info
        info.setAccessibilityLabel("Настройки")

        titleLabel = NSTextField(labelWithString: AppConfig.name)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = NativeTheme.label
        titleLabel.alignment = .center
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        progress = NSProgressIndicator()
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.alphaValue = 0.9
        progress.translatesAutoresizingMaskIntoConstraints = false

        let rightButtons = NSStackView(views: [adBlock, vpn, info])
        rightButtons.orientation = .horizontal
        rightButtons.spacing = 8
        rightButtons.translatesAutoresizingMaskIntoConstraints = false

        toolbar.addSubview(titleLabel)
        toolbar.addSubview(rightButtons)
        toolbar.addSubview(progress)

        let toolbarSeparator = NativeSurfaceView(fill: NativeTheme.divider)
        toolbarSeparator.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(toolbarSeparator)

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        if #available(macOS 14.0, *) {
            configuration.preferences.isElementFullscreenEnabled = true
        }
        // WebKit.GPU + перехваченный navigator.mediaSession публикуют MediaRemote и живой аудиопоток для Alcove.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // Инъекция на .atDocumentStart позволяет перехватить new Audio() и применить громкость до старта бандлов SoundCloud
        configuration.userContentController.addUserScript(
            WKUserScript(source: featureJavaScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        nowPlaying.register(on: configuration.userContentController)

        webView = WKWebView(frame: .zero, configuration: configuration)
        if #available(macOS 13.3, *) {
            webView.isInspectable = true
        }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(webView)
        buildStatusBanner(in: root)
        buildErrorOverlay(in: root)
        observeWebView()

        let sidePanelOutput = SettingsSidePanelBuilder.build(
            in: root,
            below: toolbar,
            settings: settings,
            target: self,
            toggleAction: #selector(toggleFlag(_:)),
            accentAction: #selector(changeAccent(_:)),
            appearanceAction: #selector(changeAppearance(_:)),
            equalizerAction: #selector(changeEqualizer(_:)),
            discordIdAction: #selector(changeDiscordClientID(_:)),
            openVPNAction: #selector(openVPN(_:)),
            resetAction: #selector(resetDesignSettings(_:)),
            checkUpdatesAction: #selector(checkForUpdates(_:)),
            closeAction: #selector(toggleInfoPanel(_:))
        )
        sidePanel = sidePanelOutput.panel
        sidePanelWidth = sidePanelOutput.panelWidthConstraint
        settingsCloseButton = sidePanelOutput.closeButton
        engineStatusLabel = sidePanelOutput.engineStatusLabel
        webTrailingToWindow = webView.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        webTrailingToSettings = webView.trailingAnchor.constraint(equalTo: sidePanel.leadingAnchor)

        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: root.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 48),
            titleLabel.centerXAnchor.constraint(equalTo: toolbar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: toolbar.leadingAnchor, constant: 80),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: rightButtons.leadingAnchor, constant: -12),
            rightButtons.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -16),
            rightButtons.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            progress.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            progress.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            progress.heightAnchor.constraint(equalToConstant: 2),
            webView.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            webTrailingToWindow,
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            toolbarSeparator.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
            toolbarSeparator.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            toolbarSeparator.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor),
            toolbarSeparator.heightAnchor.constraint(equalToConstant: 1)
        ])
        window.makeKeyAndOrderFront(nil)
    }

    // The standard green button keeps Spaces/fullscreen; Option-click and the Window menu use native zoom.
    func windowWillUseStandardFrame(_ window: NSWindow, defaultFrame newFrame: NSRect) -> NSRect {
        window.screen?.visibleFrame ?? newFrame
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        let proposedContent = sender.contentRect(forFrameRect: NSRect(origin: .zero, size: frameSize))
        fitSettingsPanel(to: proposedContent.width)
        return frameSize
    }

    func windowDidResize(_ notification: Notification) {
        guard let resized = notification.object as? NSWindow, let content = resized.contentView else { return }
        fitSettingsPanel(to: content.bounds.width)
    }

    private func fitSettingsPanel(to contentWidth: CGFloat) {
        guard let sidePanelWidth else { return }
        let width = MainWindowGeometry.settingsPanelWidth(for: contentWidth)
        if sidePanelWidth.constant != width { sidePanelWidth.constant = width }
    }

    private func observeWebView() {
        observations = [
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                self?.progress.doubleValue = view.estimatedProgress
                self?.progress.isHidden = view.estimatedProgress >= 1
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                let title = (view.title?.isEmpty == false ? view.title : AppConfig.name) ?? AppConfig.name
                self?.titleLabel.stringValue = title
                self?.window.title = title
            }
        ]
    }

    // MARK: - Блокировка рекламы (без перезагрузки страницы)

    private func compileAdBlockRules() {
        AdBlockService.compile { [weak self] list in
            DispatchQueue.main.async {
                guard let self else { return }
                self.adBlockRuleList = list
                self.applyContentRuleLists(enabled: self.settings.value(for: "adBlock") == true)
            }
        }
    }

    private func applyContentRuleLists(enabled: Bool) {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        if enabled, let adBlockRuleList {
            controller.add(adBlockRuleList)
        }
    }

    private func setAdBlockEnabled(_ enabled: Bool) {
        settings.setValue(enabled, for: "adBlock")
        settings.syncButton(for: "adBlock")
        syncAdBlockToolbarButton()
        applyContentRuleLists(enabled: enabled)
        applySetting("adBlock", value: enabled)
    }

    private func syncAdBlockToolbarButton() {
        guard let button = adBlockToolbarButton else { return }
        let on = settings.value(for: "adBlock") == true
        button.showsActiveState = on
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .medium)
        if let image = NSImage(systemSymbolName: on ? "hand.raised.fill" : "hand.raised", accessibilityDescription: nil) {
            button.image = image.withSymbolConfiguration(config) ?? image
        }
        button.toolTip = on
            ? "Режим без рекламы включён (⌘⇧A)"
            : "Режим без рекламы выключен (⌘⇧A)"
        button.setAccessibilityLabel(button.toolTip)
    }

    // MARK: - Мост в theme-engine.js

    private func pushAllSettings() {
        guard AppConfig.isSoundCloudPage(webView.url) else { return }
        let json = settings.json
        webView.evaluateJavaScript("window.__diecloude?.setAll(\(json))") { [weak self] result, _ in
            if result == nil { self?.needsSettingsSync = true }
        }
    }

    private func applySetting(_ jsKey: String, value: Bool) {
        guard AppConfig.isSoundCloudPage(webView.url) else { return }
        let payload = (try? JSONSerialization.data(withJSONObject: [jsKey: value])) ?? Data()
        let json = String(data: payload, encoding: .utf8) ?? "{}"
        webView.evaluateJavaScript("window.__diecloude?.setAll(\(json))") { [weak self] result, _ in
            guard let self else { return }
            if result == nil {
                self.needsSettingsSync = true
                self.ensureThemeEngine { _ in self.pushAllSettings() }
            }
        }
    }

    private func ensureThemeEngine(completion: ((Bool) -> Void)? = nil) {
        guard AppConfig.isSoundCloudPage(webView.url) else {
            completion?(false)
            return
        }
        webView.evaluateJavaScript("typeof window.__diecloude") { [weak self] result, _ in
            guard let self, AppConfig.isSoundCloudPage(self.webView.url) else { completion?(false); return }
            if (result as? String) == "object" {
                completion?(true)
                return
            }
            let source = self.featureJavaScript()
            self.webView.evaluateJavaScript(source) { _, _ in
                self.webView.evaluateJavaScript("typeof window.__diecloude") { result2, _ in
                    completion?((result2 as? String) == "object")
                }
            }
        }
    }

    private static func loadThemeEngineSource() -> String {
        if let url = Bundle.main.url(forResource: "theme-engine", withExtension: "js"),
           let source = try? String(contentsOf: url, encoding: .utf8), !source.isEmpty {
            return source
        }
        NSLog("DieCloude: resources/theme-engine.js not found")
        return "window.__diecloudeThemeEngineError = 'theme-engine.js missing';"
    }

    private func featureJavaScript() -> String {
        let source = themeEngineSource.replacingOccurrences(of: "__SETTINGS__", with: settings.json)
        // The shared engine checks the host; keep fixture and nonstandard origins out of the app.
        return """
        (() => {
          const url = new URL(window.location.href);
          if (url.protocol !== 'https:' || url.port || url.username || url.password) return;
          \(source)
        })();
        """
    }

    // MARK: - Переключатели настроек

    @objc private func toggleFlag(_ sender: NSControl) {
        let on: Bool
        if let sw = sender as? NSSwitch {
            on = sw.state == .on
        } else if let button = sender as? NSButton {
            on = button.state == .on
        } else {
            return
        }
        guard let jsKey = settings.jsKey(of: sender) else { return }
        if jsKey == "adBlock" {
            setAdBlockEnabled(on)
        } else {
            settings.setValue(on, for: jsKey)
            if jsKey == "discordRPC" { discordRPC.setEnabled(on) }
            applySetting(jsKey, value: on)
        }
    }

    @objc private func changeEqualizer(_ sender: NSControl) {
        if let toggle = sender as? NSSwitch {
            if toggle.tag == -2 {
                settings.setEqualizer(normalization: toggle.state == .on)
            } else {
                settings.setEqualizer(enabled: toggle.state == .on)
            }
        } else if let popup = sender as? NSPopUpButton {
            let keys = SettingsState.equalizerPresetKeys
            if keys.indices.contains(popup.indexOfSelectedItem),
               let bands = SettingsState.equalizerPresets[keys[popup.indexOfSelectedItem]] {
                settings.setEqualizer(bands: bands)
            }
        } else if let slider = sender as? NSSlider {
            var bands = settings.equalizerBands
            guard bands.indices.contains(slider.tag) else { return }
            bands[slider.tag] = slider.doubleValue
            settings.setEqualizer(bands: bands)
        }
        settings.syncEqualizerControls()
        guard AppConfig.isSoundCloudPage(webView.url) else { return }
        let audio: [String: Any] = ["equalizerEnabled": settings.equalizerEnabled,
                                   "equalizerBands": settings.equalizerBands,
                                   "equalizerNormalization": settings.equalizerNormalization]
        if let data = try? JSONSerialization.data(withJSONObject: audio),
           let json = String(data: data, encoding: .utf8) {
            webView.evaluateJavaScript("window.__diecloude?.setAll(\(json))")
        }
    }

    @objc private func changeDiscordClientID(_ sender: NSTextField) {
        settings.customDiscordClientID = sender.stringValue
        let effectiveID = settings.discordClientID
        discordRPC.setClientID(effectiveID)
        sender.stringValue = settings.customDiscordClientID
    }

    @objc private func resetDesignSettings(_ sender: Any?) {
        settings.resetDesign()
        applyNativeAppearance()
        pushAllSettings()
    }

    @objc func toggleFocusFromMenu(_ sender: Any?) {
        let newValue = !(settings.value(for: "focus") ?? false)
        settings.setValue(newValue, for: "focus")
        settings.syncButton(for: "focus")
        applySetting("focus", value: newValue)
    }

    @objc func toggleAdBlockFromMenu(_ sender: Any?) {
        setAdBlockEnabled(!(settings.value(for: "adBlock") ?? false))
    }

    @objc func toggleInfoPanel(_ sender: Any?) {
        setPanelVisible(!panelVisible)
    }

    private func setPanelVisible(_ visible: Bool) {
        guard visible != panelVisible else { return }
        panelVisible = visible
        settingsToolbarButton?.showsActiveState = visible
        settingsToolbarButton?.setAccessibilityHelp(visible ? "Закрыть настройки" : "Открыть настройки")
        if visible {
            fitSettingsPanel(to: window.contentView?.bounds.width ?? window.frame.width)
            focusBeforeSettings = window.firstResponder as? NSView
            webTrailingToWindow.isActive = false
            webTrailingToSettings.isActive = true
            reveal(sidePanel)
            window.contentView?.layoutSubtreeIfNeeded()
            window.recalculateKeyViewLoop()
            window.makeFirstResponder(settingsCloseButton)
        } else {
            if let focused = window.firstResponder as? NSView, focused.isDescendant(of: sidePanel) {
                let previous = focusBeforeSettings.flatMap { $0.window === window ? $0 : nil }
                let fallback: NSView = settingsToolbarButton.map { $0 as NSView } ?? webView
                if !window.makeFirstResponder(previous ?? fallback) {
                    window.makeFirstResponder(webView)
                }
            }
            focusBeforeSettings = nil
            // Сначала скрываем колонку, затем расширяем живой WebView, ничего не перекрывая.
            sidePanel.isHidden = true
            webTrailingToSettings.isActive = false
            webTrailingToWindow.isActive = true
            window.contentView?.layoutSubtreeIfNeeded()
            window.recalculateKeyViewLoop()
        }
    }

    @objc private func changeAppearance(_ sender: NSPopUpButton) {
        let choices = SettingsState.Appearance.allCases
        guard choices.indices.contains(sender.indexOfSelectedItem) else { return }
        settings.setAppearance(choices[sender.indexOfSelectedItem])
        applyNativeAppearance()
        pushAllSettings()
    }

    private func applyNativeAppearance() {
        let appearance = settings.appearance.nativeValue
        window.appearance = appearance
        vpnController?.window?.appearance = appearance
    }

    @objc private func changeAccent(_ sender: Any) {
        let values = ["mono", "amber", "blue", "system"]
        let index: Int
        if let seg = sender as? NSSegmentedControl {
            index = seg.selectedSegment
        } else if let popup = sender as? NSPopUpButton {
            index = popup.indexOfSelectedItem
        } else {
            return
        }
        guard values.indices.contains(index) else { return }
        settings.setAccent(values[index])
        pushAllSettings()
    }

    // MARK: - Диагностика движка темы

    private func setEngineStatus(found: Bool) {
        guard let label = engineStatusLabel else { return }
        if found {
            label.stringValue = "Изменения оформления применяются сразу"
            if !statusBanner.isHidden { hideStatusBanner(nil) }
        } else {
            label.stringValue = "Панель плеера не найдена — SoundCloud изменил разметку"
            if !playerMissingAnnounced {
                playerMissingAnnounced = true
                showStatusBanner("\(AppConfig.name) не нашёл панель плеера. Некоторые элементы могут остаться в исходном оформлении SoundCloud.")
            }
        }
    }

    // MARK: - Баннер и оверлей ошибки

    // Длина сообщения или предпочтительная ширина карточки не должны расширять окно.
    private static let diagnosticWidthPriority = NSLayoutConstraint.Priority(
        rawValue: NSLayoutConstraint.Priority.fittingSizeCompression.rawValue - 1
    )

    private func buildStatusBanner(in root: NSView) {
        statusBanner = NativeSurfaceView(fill: NativeTheme.raised, stroke: NativeTheme.divider, radius: 12)
        statusBanner.translatesAutoresizingMaskIntoConstraints = false
        statusBanner.isHidden = true

        statusBannerLabel = NSTextField(wrappingLabelWithString: "")
        statusBannerLabel.font = .systemFont(ofSize: 13)
        statusBannerLabel.textColor = NativeTheme.label
        statusBannerLabel.maximumNumberOfLines = 0
        statusBannerLabel.setContentCompressionResistancePriority(Self.diagnosticWidthPriority, for: .horizontal)
        statusBannerLabel.translatesAutoresizingMaskIntoConstraints = false

        let ok = NSButton(title: "Понятно", target: self, action: #selector(hideStatusBanner))
        ok.bezelStyle = .rounded
        ok.controlSize = .small
        ok.translatesAutoresizingMaskIntoConstraints = false

        statusBanner.addSubview(statusBannerLabel)
        statusBanner.addSubview(ok)
        root.addSubview(statusBanner)
        NSLayoutConstraint.activate([
            statusBanner.topAnchor.constraint(equalTo: webView.topAnchor, constant: 12),
            statusBanner.leadingAnchor.constraint(equalTo: webView.leadingAnchor, constant: 16),
            statusBanner.trailingAnchor.constraint(lessThanOrEqualTo: webView.trailingAnchor, constant: -16),
            statusBanner.widthAnchor.constraint(lessThanOrEqualToConstant: 620),
            statusBanner.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            statusBannerLabel.leadingAnchor.constraint(equalTo: statusBanner.leadingAnchor, constant: 14),
            statusBannerLabel.topAnchor.constraint(greaterThanOrEqualTo: statusBanner.topAnchor, constant: 8),
            statusBannerLabel.bottomAnchor.constraint(lessThanOrEqualTo: statusBanner.bottomAnchor, constant: -8),
            statusBannerLabel.centerYAnchor.constraint(equalTo: statusBanner.centerYAnchor),
            ok.leadingAnchor.constraint(equalTo: statusBannerLabel.trailingAnchor, constant: 12),
            ok.trailingAnchor.constraint(equalTo: statusBanner.trailingAnchor, constant: -10),
            ok.centerYAnchor.constraint(equalTo: statusBanner.centerYAnchor)
        ])
    }

    private func showStatusBanner(_ text: String) {
        statusBannerLabel.stringValue = text
        reveal(statusBanner)
    }

    @objc private func hideStatusBanner(_ sender: Any?) {
        statusBanner.isHidden = true
    }

    private func buildErrorOverlay(in root: NSView) {
        errorOverlay = NativeSurfaceView(fill: NativeTheme.canvas)
        errorOverlay.translatesAutoresizingMaskIntoConstraints = false
        errorOverlay.isHidden = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "wifi.exclamationmark", accessibilityDescription: "Нет соединения")
        icon.contentTintColor = NativeTheme.muted
        icon.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(wrappingLabelWithString: "Нет соединения с SoundCloud")
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        title.textColor = NativeTheme.label
        title.alignment = .center
        title.setContentCompressionResistancePriority(Self.diagnosticWidthPriority, for: .horizontal)
        errorDetail = NSTextField(wrappingLabelWithString: "")
        errorDetail.textColor = NativeTheme.muted
        errorDetail.font = .systemFont(ofSize: 13)
        errorDetail.alignment = .center
        errorDetail.setContentCompressionResistancePriority(Self.diagnosticWidthPriority, for: .horizontal)

        let retry = NSButton(title: "Повторить", target: self, action: #selector(retryConnection))
        retry.bezelStyle = .rounded
        retry.keyEquivalent = "\r"
        let dismiss = NSButton(title: "Скрыть", target: self, action: #selector(dismissConnectionError(_:)))
        dismiss.bezelStyle = .rounded
        let buttons = NSStackView(views: [retry, dismiss])
        buttons.orientation = .horizontal
        buttons.spacing = 10

        let stack = NSStackView(views: [icon, title, errorDetail, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false

        errorOverlay.addSubview(stack)
        root.addSubview(errorOverlay, positioned: .above, relativeTo: nil)
        let preferredWidth = stack.widthAnchor.constraint(equalToConstant: 420)
        preferredWidth.priority = Self.diagnosticWidthPriority
        NSLayoutConstraint.activate([
            errorOverlay.topAnchor.constraint(equalTo: webView.topAnchor),
            errorOverlay.leadingAnchor.constraint(equalTo: webView.leadingAnchor),
            errorOverlay.trailingAnchor.constraint(equalTo: webView.trailingAnchor),
            errorOverlay.bottomAnchor.constraint(equalTo: webView.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: errorOverlay.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: errorOverlay.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: errorOverlay.widthAnchor, constant: -32),
            stack.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            preferredWidth,
            icon.widthAnchor.constraint(equalToConstant: 44),
            icon.heightAnchor.constraint(equalToConstant: 44),
            title.widthAnchor.constraint(equalTo: stack.widthAnchor),
            errorDetail.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    private func showConnectionError(_ error: NSError) {
        errorDetail.stringValue = error.localizedDescription
        reveal(errorOverlay)
    }

    private func hideConnectionError() {
        connectionRetryWorkItem?.cancel()
        connectionRetryWorkItem = nil
        errorOverlay.isHidden = true
    }

    private func reveal(_ view: NSView) {
        guard view.isHidden else { return }
        view.isHidden = false
        if NativeTheme.reduceMotion || NativeTheme.reduceTransparency {
            view.alphaValue = 1
        } else {
            view.alphaValue = 0.20
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.16
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                view.animator().alphaValue = 1
            }
        }
    }

    @objc private func retryConnection(_ sender: Any?) {
        hideConnectionError()
        loadHome(nil)
    }

    @objc private func dismissConnectionError(_ sender: Any?) {
        hideConnectionError()
    }

    // MARK: - Управление плеером (Space / ⌥Space / ⌘← / ⌘→ / ⌥← / ⌥→ / ⌘↑ / ⌘↓ / ⌘⌥M / ⌘L)

    @objc func openPlayerCommands(_ sender: Any?) {
        guard let webView, AppConfig.isSoundCloudPage(webView.url) else { return }
        if panelVisible { setPanelVisible(false) }
        window.makeFirstResponder(webView)
        runPlayerScript("window.__diecloude?.openCommands?.()")
    }

    @objc func playerTogglePlay(_ sender: Any?) {
        if let responder = window.firstResponder, responder is NSTextView {
            responder.insertText(" ")
            return
        }
        runPlayerScript(PlayerScripts.togglePlay)
    }
    @objc func playerNextTrack(_ sender: Any?) { runPlayerScript(PlayerScripts.nextTrack) }
    @objc func playerPreviousTrack(_ sender: Any?) { runPlayerScript(PlayerScripts.previousTrack) }
    @objc func playerSeekForward(_ sender: Any?) { runPlayerScript(PlayerScripts.seekBy(10)) }
    @objc func playerSeekBackward(_ sender: Any?) { runPlayerScript(PlayerScripts.seekBy(-10)) }
    @objc func playerVolumeUp(_ sender: Any?) { runPlayerScript(PlayerScripts.changeVolume(0.05)) }
    @objc func playerVolumeDown(_ sender: Any?) { runPlayerScript(PlayerScripts.changeVolume(-0.05)) }
    @objc func playerToggleMute(_ sender: Any?) { runPlayerScript(PlayerScripts.toggleMute) }
    @objc func playerToggleLike(_ sender: Any?) { runPlayerScript(PlayerScripts.toggleLike) }

    private func runPlayerScript(_ script: String) {
        guard AppConfig.isSoundCloudPage(webView.url) else { return }
        webView.evaluateJavaScript(script, completionHandler: nil)
    }

    // MARK: - Окно «Что нового»

    private func showWelcomeIfNeeded() {
        let defaults = UserDefaults.standard
        guard !DefaultsKey.hasSeenWelcome(defaults) else { return }
        let alert = NSAlert()
        alert.icon = NSApp.applicationIconImage
        alert.messageText = "\(AppConfig.name) \(AppConfig.displayVersion)"
        alert.informativeText = bundledReleaseNotes()
        alert.addButton(withTitle: "Начать слушать")
        alert.addButton(withTitle: "Подробнее")
        let handleResponse: (NSApplication.ModalResponse) -> Void = { response in
            defaults.set(true, forKey: DefaultsKey.welcome)
            if response == .alertSecondButtonReturn {
                if let url = URL(string: "https://github.com/siemens33/DieCloud-MacOS/releases/latest") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handleResponse)
        } else {
            handleResponse(alert.runModal())
        }
    }

    private func bundledReleaseNotes() -> String {
        let fallback = "Обновление производительности и дизайна. Полный список — на GitHub."
        guard let url = Bundle.main.url(forResource: "RELEASE_NOTES", withExtension: "md"),
              let raw = try? String(contentsOf: url, encoding: .utf8) else { return fallback }
        var lines: [String] = []
        for rawLine in raw.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line == "---" { continue }
            if line.hasPrefix("#") {
                if line.lowercased().contains("скачать") { break }
                continue
            }
            if line.hasPrefix("- ") {
                lines.append("•   " + String(line.dropFirst(2)))
            } else {
                lines.append(line)
            }
        }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? fallback : String(text.prefix(1400))
    }

    // MARK: - Сервисы: VPN и обновления

    private func configureBackgroundServices() {
        let controller = VPNWindowController(appearance: settings.appearance.nativeValue)
        controller.onProxyChanged = { [weak self] enabled, port in
            self?.applyPerAppProxy(enabled: enabled, port: port)
        }
        vpnController = controller
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak controller] in
            controller?.attemptAutoConnect()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            self?.updateManager.checkForUpdates(presenting: self?.window, silentWhenCurrent: true)
        }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        updateManager.checkForUpdates(presenting: window, silentWhenCurrent: false)
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyEventMonitor {
            NSEvent.removeMonitor(keyEventMonitor)
            self.keyEventMonitor = nil
        }
        connectionRetryWorkItem?.cancel()
        vpnHealthTimer?.invalidate()
        vpnHealthTimer = nil
        discordRPC.setEnabled(false)
        nowPlaying.unregister()
        if isAppProxyEnabled {
            isAppProxyEnabled = false
            webView?.configuration.websiteDataStore.proxyConfigurations = []
        }
        XrayManager.shared.stop()
    }

    private func startVPNHealthCheck() {
        vpnHealthTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            guard let self else { return }
            guard self.isAppProxyEnabled else { return }
            if XrayManager.shared.isRunning { return }
            NSLog("DieCloude: Xray process gone, clearing per-app proxy")
            self.applyPerAppProxy(enabled: false, port: XrayManager.shared.localPort)
            self.vpnController?.markDisconnected(reason: "VPN отключён — процесс прокси завершился")
        }
        vpnHealthTimer?.tolerance = 5
    }

    @objc private func openVPN(_ sender: Any?) {
        vpnController?.showWindow(nil)
        vpnController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func applyPerAppProxy(enabled: Bool, port: Int) {
        let store = webView.configuration.websiteDataStore
        if enabled, let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) {
            let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
            store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint, tlsOptions: nil)]
            isAppProxyEnabled = true
        } else {
            store.proxyConfigurations = []
            isAppProxyEnabled = false
        }
        nowPlaying.updateProxy(enabled: enabled, port: port)
        webView.reload()
    }

    // MARK: - Навигация

    @objc func loadHome(_ sender: Any?) { webView.load(URLRequest(url: AppConfig.homeURL)) }
    @objc func goBack(_ sender: Any?) { if webView.canGoBack { webView.goBack() } }
    @objc func goForward(_ sender: Any?) { if webView.canGoForward { webView.goForward() } }
    @objc func reloadPage(_ sender: Any?) { webView.reload() }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, allowsWebNavigation(to: navigationAction.request.url) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(allowsWebNavigation(to: navigationAction.request.url) ? .allow : .cancel)
    }

    private func allowsWebNavigation(to url: URL?) -> Bool {
        switch url?.scheme?.lowercased() {
        // Keep OAuth HTTPS redirects and in-WebView blob/about navigation; never dispatch unknown schemes to macOS.
        case "http", "https", "about", "blob": return true
        default: return false
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        needsSettingsSync = false
        ensureThemeEngine { [weak self] _ in self?.pushAllSettings() }
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hideConnectionError()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        showConnectionError(nsError)
        scheduleConnectionRetry()
    }

    private func scheduleConnectionRetry() {
        connectionRetryWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.errorOverlay.isHidden else { return }
            let task = URLSession.shared.dataTask(with: URLRequest(url: AppConfig.homeURL, timeoutInterval: 4)) { [weak self] _, response, _ in
                if (response as? HTTPURLResponse)?.statusCode == 200 {
                    DispatchQueue.main.async { self?.retryConnection(nil) }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                        guard let self, !self.errorOverlay.isHidden else { return }
                        self.scheduleConnectionRetry()
                    }
                }
            }
            task.resume()
        }
        connectionRetryWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }

    deinit {
        if let keyEventMonitor { NSEvent.removeMonitor(keyEventMonitor) }
        connectionRetryWorkItem?.cancel()
        vpnHealthTimer?.invalidate()
        observations.removeAll()
        nowPlaying.unregister()
    }
}
