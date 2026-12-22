import AppKit

// All displays/frames are synthetic. Calling the policy is not a physical WindowServer drag or fullscreen test.
@MainActor func testWindowGeometry(_ minimum: NSSize) throws {
    try expect(minimum == NSSize(width: 760, height: 500), "Unexpected minimum window content size: \(minimum)")
    let screen = NSRect(x: -1440, y: 68, width: 1440, height: 900)
    let saved = NSRect(x: -1320, y: 156, width: 1050, height: 650)
    let oversized = NSRect(x: 240, y: 1400, width: 2000, height: 1220)
    let offEdge = NSRect(x: -1640, y: -100, width: 1040, height: 630)
    let disconnected = NSRect(x: -6500, y: 1900, width: 1040, height: 630)
    let undersized = NSRect(x: -1120, y: 200, width: 110, height: 100)
    let fit = { (proposed: NSRect, visible: NSRect, restoring: Bool) in
        MainWindowGeometry.fittedFrame(proposed, in: visible, minimum: minimum, restoring: restoring)
    }

    try expect(fit(saved, screen, true) == saved, "An already-visible saved frame should not move or resize")
    let restored = fit(oversized, screen, true)
    try expect(screen.contains(restored) && near(restored.width, screen.width) && near(restored.height, screen.height),
               "Oversize restore must fit the target display's usable frame: \(restored)")
    let limitedEdge = fit(offEdge, screen, true)
    try expect(screen.contains(limitedEdge) && limitedEdge.size == offEdge.size &&
               near(limitedEdge.minX, screen.minX) && near(limitedEdge.minY, screen.minY),
               "Off-display resize altered size or did not clamp to the nearest edge: \(limitedEdge)")
    let centered = fit(disconnected, screen, true)
    try expect(screen.contains(centered) && centered.size == disconnected.size &&
               near(centered.midX, screen.midX) && near(centered.midY, screen.midY),
               "Fully disconnected geometry did not re-center: \(centered)")
    let limits = fit(undersized, screen, true)
    try expect(limits.size == minimum && screen.contains(limits), "Minimum-size fallback is wrong: \(limits)")
    let firstRun = fit(oversized, screen, false)
    try expect(screen.contains(firstRun) && near(firstRun.width, screen.width * 0.92) &&
               near(firstRun.height, screen.height * 0.92) && near(firstRun.midX, screen.midX) && near(firstRun.midY, screen.midY),
               "Initial frame should center within 92% of visible area, got \(firstRun)")
    let smallScreen = NSRect(x: 0, y: 48, width: 640, height: 440)
    let small = fit(oversized, smallScreen, true)
    try expect(smallScreen.contains(small) && small.size == smallScreen.size, "Small-display containment failed: \(small)")
    try expect(fit(restored, screen, true) == restored, "Frame clamping isn't idempotent")
    print("PASS window geometry policy: saved/oversized/off-edge/disconnected/minimum/first-run/small-display/idempotence (synthetic display frames)")
}

@MainActor func testNativeGlass() throws {
    let size = NSSize(width: 350, height: 100)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSView(frame: NSRect(origin: .zero, size: size))
    let glass = NativeGlassSurface(material: .headerView, cornerRadius: 14, inset: 4, dragsWindow: true)
    glass.frame = host.bounds
    window.contentView = host
    host.addSubview(glass)

    let button = ToolbarButton(frame: NSRect(x: 32, y: 22, width: 100, height: 34))
    button.title = "Mock control"
    glass.addSubview(button)
    var expectedDefault: NativeGlassSurface.MaterialKind = .legacyEffect
    #if DIECLOUD_APPKIT_GLASS
    if #available(macOS 26.0, *) { expectedDefault = .liquidGlass }
    #endif

    let checks: [(String, Bool, Bool, Bool, NativeGlassSurface.MaterialKind)] = [
        ("normal", false, false, true, expectedDefault),
        ("native unavailable", false, false, false, .legacyEffect),
        ("reduce transparency", true, false, true, .solid),
        ("increase contrast", false, true, true, .solid),
        ("both accessibility flags", true, true, false, .solid),
        ("normal restored", false, false, true, expectedDefault)
    ]
    for (label, reduce, contrast, allowNative, kind) in checks {
        glass.updateMaterial(reduceTransparency: reduce, increaseContrast: contrast, allowNativeGlass: allowNative)
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        try expect(glass.materialKind == kind, "\(label): expected \(kind), saw \(glass.materialKind)")
        // Only the surface's owned content slots; do not make assumptions about Apple's private subviews.
        let tree = glass.subviews.filter { $0 !== button }.flatMap(\.subviews)
        let legacy = tree.compactMap { $0 as? NSVisualEffectView }
        let native = tree.filter { String(describing: type(of: $0)) == "NSGlassEffectView" }
        switch kind {
        case .solid:
            try expect(legacy.isEmpty && native.isEmpty && tree.contains(where: { $0 is NativeSurfaceView }),
                       "\(label): solid mode still contains a blur view")
        case .legacyEffect:
            guard let effect = legacy.first else { throw Failed(description: "\(label): missing NSVisualEffectView") }
            try expect(native.isEmpty && legacy.count == 1 && effect.material == .headerView && effect.blendingMode == .withinWindow,
                       "\(label): incorrect AppKit fallback material")
        case .liquidGlass:
            try expect(native.count == 1 && legacy.isEmpty, "\(label): missing NSGlassEffectView or stale legacy effect")
            #if DIECLOUD_APPKIT_GLASS
            if #available(macOS 26.0, *), let actual = native.first as? NSGlassEffectView {
                try expect(actual.style == .regular && near(actual.cornerRadius, 14), "Incorrect AppKit Liquid Glass configuration")
            }
            #endif
        }
        let picked = glass.hitTest(NSPoint(x: button.frame.midX, y: button.frame.midY))
        try expect(button.superview === glass && picked === button && !window.isVisible,
                   "\(label): decorative surface intercepted the mock control or showed a window")
    }
    try expect(glass.mouseDownCanMoveWindow &&
               !NativeGlassSurface(material: .headerView).mouseDownCanMoveWindow,
               "Toolbar/header dragging policy differs from expected")
    print("PASS AppKit glass: \(expectedDefault) default; legacy/solid substitution; reduced transparency and contrast; mock control stays hit-testable")
}
