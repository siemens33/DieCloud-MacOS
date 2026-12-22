import AppKit

// Одинаковые роли цвета у нативной панели и веб-интерфейса.
enum NativeTheme {
    static let canvas = adaptive(light: 0xF6F8FA, dark: 0x10151D)
    static let surface = adaptive(light: 0xFFFFFF, dark: 0x1B222D)
    static let raised = adaptive(light: 0xE6EBF1, dark: 0x252C38)
    static let label = adaptive(light: 0x182333, dark: 0xF2F4F7)
    static let muted = adaptive(light: 0x47596C, dark: 0xB0BCCB)
    static let divider = adaptive(light: 0xC8D1DC, dark: 0x394454)
    static let selected = adaptive(light: 0xE4EAF0, dark: 0x303A48)

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    static var increaseContrast: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            let rgb = match == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                           green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        }
    }
}

/// Рисует плоскость без размытия. Динамические цвета читаются при каждой отрисовке.
final class NativeSurfaceView: NSView {
    private let fill: NSColor
    private let stroke: NSColor?
    private let radius: CGFloat

    init(fill: NSColor, stroke: NSColor? = nil, radius: CGFloat = 0) {
        self.fill = fill
        self.stroke = stroke
        self.radius = radius
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) не поддерживается")
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = stroke == nil ? bounds : bounds.insetBy(dx: 0.5, dy: 0.5)
        guard !rect.isEmpty else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        if let stroke {
            stroke.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Декоративный материал для шапок. Контролы остаются отдельным слоем над эффектом.
final class NativeGlassSurface: NSView {
    enum MaterialKind: Equatable {
        case solid, legacyEffect, liquidGlass
    }

    private final class Backdrop: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private let backdrop = Backdrop()
    private let cornerRadius: CGFloat
    private let legacyMaterial: NSVisualEffectView.Material
    private let dragsWindow: Bool
    private var materialView: NSView?
    private(set) var materialKind: MaterialKind = .solid

    init(material: NSVisualEffectView.Material, cornerRadius: CGFloat = 14, inset: CGFloat = 4, dragsWindow: Bool = false) {
        self.cornerRadius = cornerRadius
        self.legacyMaterial = material
        self.dragsWindow = dragsWindow
        super.init(frame: .zero)
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
            backdrop.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset)
        ])
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(displayOptionsChanged(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: NSWorkspace.shared
        )
        updateMaterial(reduceTransparency: NativeTheme.reduceTransparency)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) не поддерживается")
    }

    override var mouseDownCanMoveWindow: Bool { dragsWindow }

    @objc private func displayOptionsChanged(_ notification: Notification) {
        updateMaterial(reduceTransparency: NativeTheme.reduceTransparency)
    }

    func updateMaterial(reduceTransparency: Bool, increaseContrast: Bool = NativeTheme.increaseContrast,
                        allowNativeGlass: Bool = true) {
        if reduceTransparency || increaseContrast {
            guard materialView == nil || materialKind != .solid else { return }
            install(NativeSurfaceView(fill: NativeTheme.surface, stroke: NativeTheme.divider, radius: cornerRadius),
                    kind: .solid)
            return
        }
        #if DIECLOUD_APPKIT_GLASS
        if #available(macOS 26.0, *), allowNativeGlass {
            guard materialKind != .liquidGlass else { return }
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            glass.tintColor = NativeTheme.raised.withAlphaComponent(0.24)
            glass.contentView = NSView()
            install(glass, kind: .liquidGlass)
            return
        }
        #endif
        guard materialKind != .legacyEffect else { return }
        let effect = NSVisualEffectView()
        effect.wantsLayer = true
        effect.layer?.cornerRadius = cornerRadius
        effect.layer?.masksToBounds = true
        effect.material = legacyMaterial
        effect.blendingMode = .withinWindow
        effect.state = .active
        install(effect, kind: .legacyEffect)
    }

    private func install(_ view: NSView, kind: MaterialKind) {
        materialView?.removeFromSuperview()
        materialView = view
        materialKind = kind
        view.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            view.topAnchor.constraint(equalTo: backdrop.topAnchor),
            view.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor)
        ])
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if materialKind == .solid {
            NativeTheme.canvas.setFill()
            NSBezierPath(rect: bounds).fill()
        } else {
            // Небольшой перепад яркости под стеклом подчёркивает кромку, не затрагивая плеер.
            NSGradient(starting: NativeTheme.selected, ending: NativeTheme.canvas)?.draw(in: bounds, angle: -18)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Нативная кнопка со стабильной контрастностью и системным фокус-кольцом.
final class ToolbarButton: NSButton {
    private var trackingArea: NSTrackingArea?
    private var hovering = false
    var showsActiveState = false {
        didSet { needsDisplay = true }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .exterior
        contentTintColor = NativeTheme.label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) не поддерживается") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        trackingArea = area
        addTrackingArea(area)
        if let window, window.isKeyWindow {
            setHovering(bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        } else {
            setHovering(false)
        }
    }

    override func mouseEntered(with event: NSEvent) {
        setHovering(true)
    }

    override func mouseExited(with event: NSEvent) {
        setHovering(false)
    }

    override var isEnabled: Bool {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (showsActiveState || hovering || cell?.isHighlighted == true) {
            let fill = showsActiveState || cell?.isHighlighted == true ? NativeTheme.selected : NativeTheme.raised
            fill.setFill()
            NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 8, yRadius: 8).fill()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect {
        bounds.insetBy(dx: 3, dy: 3)
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 8, yRadius: 8).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private func setHovering(_ value: Bool) {
        guard hovering != value else { return }
        hovering = value
        needsDisplay = true
    }
}
