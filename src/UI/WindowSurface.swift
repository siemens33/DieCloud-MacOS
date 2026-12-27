import AppKit

enum NativeTheme {
    static let canvas = adaptive(light: 0xF7F8FA, dark: 0x111318)
    static let divider = adaptive(light: 0xE3E5EA, dark: 0x282B32)
    static let card = adaptive(light: 0xFFFFFF, dark: 0x1B1E25)
    static let brand = adaptive(light: 0xC64018, dark: 0xFF744E)

    private static func adaptive(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255,
                           green: CGFloat((rgb >> 8) & 0xFF) / 255,
                           blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
        }
    }
}

/// The gutters reserve space for OS window controls and dragging. The shared
/// toolbar is drawn between them with the same metrics on both platforms.
final class WindowSurface: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NativeTheme.canvas.setFill()
        dirtyRect.fill()
        NativeTheme.divider.setFill()
        NSRect(x: 0, y: bounds.maxY - 52, width: bounds.width, height: 1).fill()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
