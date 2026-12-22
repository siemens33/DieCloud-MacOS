import AppKit
import Foundation

// Only the transformed test copy of SettingsState refers to this store.
enum HarnessPreferences {
    static let name = ProcessInfo.processInfo.environment["DIECLOUD_UI_TEST_DOMAIN"] ?? ""
    static let embeddedID = Bundle.main.bundleIdentifier ?? ""
    static var valid: Bool { embeddedID.hasPrefix("org.diecloud.testing.panel.") && name == embeddedID + ".preferences" }
    static let fixture: Foundation.UserDefaults = {
        precondition(valid)
        guard let defaults = Foundation.UserDefaults(suiteName: name) else {
            fatalError("Could not create the test preferences suite")
        }
        return defaults
    }()
}

struct Failed: Error, CustomStringConvertible {
    let description: String
}
func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) throws {
    if !condition() { throw Failed(description: message()) }
}
func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) <= 1 }

@MainActor final class Probe: NSObject {
    let settings: SettingsState
    weak var window: NSWindow?
    var onClose: (() -> Void)?
    var blockedServiceActions = 0

    init(settings: SettingsState, window: NSWindow) {
        self.settings = settings
        self.window = window
    }
    @objc func selectAppearance(_ popup: NSPopUpButton) {
        let choices = SettingsState.Appearance.allCases
        guard choices.indices.contains(popup.indexOfSelectedItem) else { return }
        settings.setAppearance(choices[popup.indexOfSelectedItem])
        window?.appearance = settings.appearance.nativeValue
    }
    @objc func selectAccent(_ sender: NSSegmentedControl) {
        let values = ["mono", "amber", "blue", "system"]
        guard values.indices.contains(sender.selectedSegment) else { return }
        settings.setAccent(values[sender.selectedSegment])
    }
    @objc func toggle(_ sender: NSSwitch) {
        guard let key = settings.jsKey(of: sender) else { return }
        settings.setValue(sender.state == .on, for: key)
    }
    @objc func equalizer(_ sender: NSControl) {
        if let toggle = sender as? NSSwitch {
            if toggle.tag == -1 { settings.setEqualizer(enabled: toggle.state == .on) }
            if toggle.tag == -2 { settings.setEqualizer(normalization: toggle.state == .on) }
        } else if let popup = sender as? NSPopUpButton, SettingsState.equalizerPresetKeys.indices.contains(popup.indexOfSelectedItem) {
            settings.setEqualizer(bands: SettingsState.equalizerPresets[SettingsState.equalizerPresetKeys[popup.indexOfSelectedItem]])
        } else if let slider = sender as? NSSlider {
            var bands = settings.equalizerBands
            guard bands.indices.contains(slider.tag) else { return }
            bands[slider.tag] = slider.doubleValue
            settings.setEqualizer(bands: bands)
        }
        settings.syncEqualizerControls()
    }
    @objc func editDiscordID(_ sender: NSTextField) { settings.customDiscordClientID = sender.stringValue }
    @objc func resetDesign(_ sender: NSButton) {
        settings.resetDesign()
        window?.appearance = settings.appearance.nativeValue
    }
    // Never link the app delegate (or load WebKit, Discord, VPN, updates or a real profile).
    @objc func doNotCallExternalService(_ sender: NSButton) { blockedServiceActions += 1 }
    @objc func closePanel(_ sender: NSButton) { onClose?() }
}

@MainActor final class Stage {
    let window: NSWindow
    let root: NSView
    let toolbar: NSView
    let inertWebColumn: NSView
    let output: SettingsSidePanelBuilder.Output
    let probe: Probe
    let toWindow: NSLayoutConstraint
    let toPanel: NSLayoutConstraint
    let viewportWidth: NSLayoutConstraint
    let viewportHeight: NSLayoutConstraint

    init(_ settings: SettingsState, size: NSSize) {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        window.contentView = host
        window.setContentSize(size)
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(root)
        // Explicit fixture size: the test must exercise the requested viewport even if
        // the window's own soft frame size would otherwise expand to satisfy panel preferences.
        let viewportWidth = root.widthAnchor.constraint(equalToConstant: size.width)
        let viewportHeight = root.heightAnchor.constraint(equalToConstant: size.height)
        NSLayoutConstraint.activate([root.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                                     root.bottomAnchor.constraint(equalTo: host.bottomAnchor),
                                     viewportWidth, viewportHeight])
        let bar = NSView()
        let content = NSView()
        for child in [bar, content] {
            child.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(child)
        }
        let probe = Probe(settings: settings, window: window)
        let output = SettingsSidePanelBuilder.build(in: root, below: bar, settings: settings, target: probe,
            toggleAction: #selector(Probe.toggle(_:)), accentAction: #selector(Probe.selectAccent(_:)),
            appearanceAction: #selector(Probe.selectAppearance(_:)), equalizerAction: #selector(Probe.equalizer(_:)),
            discordIdAction: #selector(Probe.editDiscordID(_:)),
            openVPNAction: #selector(Probe.doNotCallExternalService(_:)), resetAction: #selector(Probe.resetDesign(_:)),
            checkUpdatesAction: #selector(Probe.doNotCallExternalService(_:)), closeAction: #selector(Probe.closePanel(_:)))
        // Mirror the AppDelegate's two trailing constraints, with a plain view instead of the real website.
        let toWindow = content.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        let toPanel = content.trailingAnchor.constraint(equalTo: output.panel.leadingAnchor)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 44),
            content.topAnchor.constraint(equalTo: bar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor), toWindow
        ])
        self.window = window
        self.root = root
        self.toolbar = bar
        self.inertWebColumn = content
        self.probe = probe
        self.output = output
        self.toWindow = toWindow
        self.toPanel = toPanel
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        probe.onClose = { [weak self] in self?.showSettings(false) }
        root.layoutSubtreeIfNeeded()
    }

    func setViewport(_ size: NSSize) {
        viewportWidth.constant = size.width
        viewportHeight.constant = size.height
        // This isolated window has no AppDelegate. Apply the same width update
        // as the product's windowWillResize/windowDidResize before checking the layout.
        output.panelWidthConstraint.constant = MainWindowGeometry.settingsPanelWidth(for: size.width)
        window.setContentSize(size)
    }

    func showSettings(_ show: Bool) {
        if show {
            toWindow.isActive = false
            toPanel.isActive = true
            output.panel.isHidden = false
        } else {
            output.panel.isHidden = true
            toPanel.isActive = false
            toWindow.isActive = true
        }
        window.layoutIfNeeded()
        root.layoutSubtreeIfNeeded()
    }
}

@MainActor func interactiveControls(_ view: NSView) -> [NSControl] {
    // AppKit's decorative NSImageView also inherits from NSControl.
    if view is NSImageView { return [] }
    if let field = view as? NSTextField, !field.isEditable { return [] }
    if let control = view as? NSControl { return [control] }
    return view.subviews.flatMap(interactiveControls)
}

@MainActor func send(_ control: NSControl) throws {
    try expect(control.action != nil && control.target != nil, "Missing action target: \(control)")
    try expect(control.sendAction(control.action, to: control.target), "Could not send action: \(control)")
}

@MainActor func themeLuma(_ window: NSWindow) -> CGFloat? {
    var color: NSColor?
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        color = NativeTheme.canvas.usingColorSpace(.sRGB)
    }
    return color.map { 0.2126 * $0.redComponent + 0.7152 * $0.greenComponent + 0.0722 * $0.blueComponent }
}

@MainActor func layoutCheck(_ stage: Stage, at size: NSSize, panelWidth wantedWidth: CGFloat) throws -> [NSControl] {
    stage.setViewport(size)
    stage.showSettings(true)
    let panel = stage.output.panel, web = stage.inertWebColumn
    let panelBounds = panel.frame
    try expect(!panel.isHidden && !stage.window.isVisible, "Test window unexpectedly visible or panel hidden")
    try expect(panel is NativeSurfaceView && panel.subviews.filter { $0 is NativeGlassSurface }.count == 1,
               "Only the settings header should use glass; the panel/background stays matte")
    try expect(web.bounds.width >= 448 - 1, "Settings panel leaves too little width for the adjacent content")
    try expect(near(stage.root.bounds.width, size.width) && near(stage.root.bounds.height, size.height), "Unexpected content size: \(stage.root.bounds)")
    try expect(near(panelBounds.width, wantedWidth), "Panel width \(panelBounds.width), wanted \(wantedWidth)")
    try expect(near(panelBounds.minY, 0) && near(panelBounds.maxY, stage.toolbar.frame.minY), "Panel overlaps toolbar or misses bottom")
    try expect(!panelBounds.intersects(web.frame) && near(panelBounds.minX, web.frame.maxX) && near(panelBounds.maxX, stage.root.bounds.maxX),
               "Adjacent columns overlap or leave a gap: panel \(panelBounds), content \(web.frame)")
    try expect(stage.output.closeButton.accessibilityLabel() == "Закрыть настройки" &&
               stage.output.closeButton.focusRingType == .exterior, "Missing close label or focus-ring style")
    try expect(panel.bounds.insetBy(dx: -1, dy: -1).contains(panel.convert(stage.output.closeButton.bounds, from: stage.output.closeButton)),
               "Close button clipped")
    guard let scroll = panel.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView,
          let document = scroll.documentView else { throw Failed(description: "Missing settings scroll document") }
    try expect(scroll.hasVerticalScroller && !scroll.hasHorizontalScroller && document.bounds.height > scroll.contentView.bounds.height,
               "Settings do not have a bounded vertical scroll area")
    try expect(near(document.bounds.width, scroll.contentView.bounds.width), "Settings document extends horizontally")
    let controls = interactiveControls(document)
    try expect(controls.count == 26, "Expected 26 interactive controls, got \(controls.count)")
    var wrappedTextChecks = 0
    for control in controls {
        let name = control.accessibilityLabel() ?? ""
        guard let row = control.superview,
              let text = row.subviews.first(where: { $0 is NSStackView }) as? NSStackView else {
            throw Failed(description: "Missing labeled row for \(name)")
        }
        try expect(!name.isEmpty, "Missing accessible label")
        try expect(control.frame.width > 0 && control.frame.height > 0 && row.bounds.insetBy(dx: -1, dy: -1).contains(control.frame),
                   "Clipped control \(name): \(control.frame) in \(row.bounds)")
        try expect(!control.frame.intersects(text.frame), "Text overlaps control \(name)")
        try expect(near(control.frame.maxX, row.bounds.maxX - 12), "Control \(name) is not aligned")
        try expect(document.bounds.insetBy(dx: -1, dy: -1).contains(document.convert(row.bounds, from: row)),
                   "Clipped row \(name): \(document.convert(row.bounds, from: row)) not in \(document.bounds)")
        for case let label as NSTextField in text.arrangedSubviews {
            try expect(label.bounds.width > 0 && label.bounds.height > 0 && label.maximumNumberOfLines == 0,
                       "Missing wrapping or size for \(label.stringValue)")
            let size = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: label.bounds.width, height: 10_000))
            if let size {
                try expect(label.bounds.height + 3 >= size.height,
                           "Text clipped for \(label.stringValue): \(label.bounds.height)pt, needs \(size.height)pt")
            }
            wrappedTextChecks += 1
        }
    }
    let oldScroll = scroll.contentView.bounds.origin
    scroll.contentView.scroll(to: NSPoint(x: 0, y: document.bounds.maxY - scroll.contentView.bounds.height))
    scroll.reflectScrolledClipView(scroll.contentView)
    try expect(scroll.contentView.bounds.minY > 0 && near(scroll.contentView.bounds.maxY, document.bounds.maxY),
               "Cannot scroll to bottom of settings")
    scroll.contentView.scroll(to: oldScroll)
    scroll.reflectScrolledClipView(scroll.contentView)
    print("PASS layout \(Int(size.width))×\(Int(size.height)): \(Int(panelBounds.width)) pt panel; \(controls.count) visible-on-scroll controls; \(wrappedTextChecks) wrapping labels")
    return controls
}

@MainActor func run() throws {
    try expect(HarnessPreferences.valid, "Test identity and preferences suite do not match")
    try expect(AppConfig.version == "5.1.0" && AppConfig.displayVersion == "5.1",
               "AppKit public version must be 5.1 and bundle version 5.1.0")

    let defaults = HarnessPreferences.fixture
    try expect(defaults.persistentDomain(forName: HarnessPreferences.name)?.isEmpty != false, "Test suite is not fresh")
    defer { defaults.removePersistentDomain(forName: HarnessPreferences.name) }

    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    let model = SettingsState()
    try expect(model.appearance == .system && model.accent == "mono", "Unexpected initial test preference values")
    try expect(model.equalizerSliders.isEmpty, "Sliders should be built by the actual panel")
    let minimum = AppConfig.minSize
    let stage = Stage(model, size: minimum)
    defer { stage.window.close() }

    stage.window.layoutIfNeeded()
    stage.root.layoutSubtreeIfNeeded()
    try expect(stage.output.panel.isHidden && near(stage.inertWebColumn.frame.width, minimum.width),
               "Initial layout: hidden=\(stage.output.panel.isHidden), mock web=\(stage.inertWebColumn.frame), root=\(stage.root.frame), window=\(stage.window.frame), wanted \(minimum)")
    let normalSize = NSSize(width: 1120, height: 780)
    let middleSize = NSSize(width: 890, height: 560)
    var layoutIssues: [String] = []
    // Keep the same live panel and controls mounted across consecutive grows and shrinks.
    let layouts: [(NSSize, CGFloat)] = [(minimum, 312), (normalSize, 420), (middleSize, 351), (minimum, 312), (normalSize, 420)]
    for (size, expectedWidth) in layouts {
        do { _ = try layoutCheck(stage, at: size, panelWidth: expectedWidth) }
        catch {
            layoutIssues.append("\(Int(size.width))×\(Int(size.height)): \(error)")
            print("FAIL layout \(layoutIssues.last!)")
        }
    }
    guard let scroll = stage.output.panel.subviews.compactMap({ $0 as? NSScrollView }).first,
          let document = scroll.documentView else { throw Failed(description: "Missing document for controls smoke") }
    let controls = interactiveControls(document)
    let appearance = controls.compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "Тема" }
    guard let appearance,
          let accent = controls.compactMap({ $0 as? NSSegmentedControl }).first,
          let minimalist = controls.compactMap({ $0 as? NSSwitch }).first(where: { model.jsKey(of: $0) == "modernDesign" }) else {
        throw Failed(description: "Missing appearance, accent or minimal design control")
    }
    try expect(appearance.itemTitles == ["Как в системе", "Светлая", "Тёмная"], "Unexpected appearance choices")
    var lumas: [CGFloat] = []
    for value in [SettingsState.Appearance.light, .dark, .system] {
        appearance.selectItem(at: SettingsState.Appearance.allCases.firstIndex(of: value)!)
        try send(appearance)
        let effective = stage.window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
        let expected: NSAppearance.Name? = value == .system
            ? app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua])
            : value == .dark ? .darkAqua : .aqua
        try expect(model.appearance == value && effective == expected, "Window did not switch to \(value): \(String(describing: effective))")
        try expect(SettingsState().appearance == value, "Appearance did not reload from isolated defaults")
        let bridge = try JSONSerialization.jsonObject(with: Data(model.json.utf8)) as? [String: Any]
        try expect(bridge?["appearance"] as? String == value.rawValue, "Appearance not serialized")
        if value != .system {
            guard let luma = themeLuma(stage.window) else { throw Failed(description: "Can't resolve adaptive canvas color") }
            lumas.append(luma)
        }
    }
    try expect(lumas.count == 2 && lumas[0] > 0.75 && lumas[1] < 0.30, "Canvas did not resolve to different themes")
    print("PASS appearance: Light/Dark/System, effective native palette and preference reload")

    accent.selectedSegment = 2
    try send(accent)
    minimalist.state = .off
    try send(minimalist)
    try expect(SettingsState().accent == "blue" && SettingsState().value(for: "modernDesign") == false &&
               model.appearance == .system, "Separate accent or minimalist switch did not persist")
    print("PASS accent and minimalist switches: target-action, independent of appearance")

    guard let preset = model.equalizerPresetControl,
          let enable = controls.compactMap({ $0 as? NSSwitch }).first(where: { $0.tag == -1 }),
          let normalize = controls.compactMap({ $0 as? NSSwitch }).first(where: { $0.tag == -2 }) else {
        throw Failed(description: "Equalizer components missing")
    }
    try expect(model.equalizerSliders.map(\.tag) == Array(0..<10), "Not exactly ten ordered sliders")
    try expect(model.equalizerSliders.allSatisfy { $0.minValue == -12 && $0.maxValue == 12 }, "Incorrect EQ range")
    enable.state = .on
    normalize.state = .on
    try send(enable)
    try send(normalize)
    preset.selectItem(at: 1)
    try send(preset)
    try expect(model.equalizerSliders.map(\.doubleValue) == SettingsState.equalizerPresets["bassBoost"], "Presets don't update native slider values")
    model.equalizerSliders[0].doubleValue = 8
    try send(model.equalizerSliders[0])
    let reloaded = SettingsState()
    try expect(preset.indexOfSelectedItem == SettingsState.equalizerPresetKeys.count &&
               reloaded.equalizerBands[0] == 8 && reloaded.equalizerEnabled && reloaded.equalizerNormalization, "Custom EQ failed to reload")
    print("PASS EQ controls: 10 bands, preset, custom gain, on/off and normalization persistence (no audio output)")

    guard let reset = controls.compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == "Сбросить оформление" }) else {
        throw Failed(description: "Missing reset button")
    }
    try send(reset)
    try expect(model.accent == "mono" && model.appearance == .system && model.value(for: "modernDesign") == true &&
               minimalist.state == .on && model.equalizerBands[0] == 8, "Design reset modified the wrong settings")
    try send(stage.output.closeButton)
    try expect(stage.output.panel.isHidden && near(stage.inertWebColumn.frame.width, 1120) &&
               !stage.window.isVisible, "Close action did not restore full content column")
    try expect(stage.probe.blockedServiceActions == 0, "An external-action stub was unexpectedly invoked")
    print("PASS reset and close: design-only reset, panel closes and adjacent view re-expands")
    try expect(layoutIssues.isEmpty, layoutIssues.joined(separator: "; "))
    try testWindowGeometry(minimum)
    try testNativeGlass()
    print("PASS settings/resize/appearance smoke on \(ProcessInfo.processInfo.operatingSystemVersionString); offscreen/programmatic test harness only")
}

do {
    try MainActor.assumeIsolated { try run() }
} catch {
    fputs("FAIL \(error)\n", stderr)
    exit(1)
}
