import AppKit

/// Existing storage keys are intentionally preserved so an upgrade is non-destructive.
/// The local shell and the remote page receive different subsets of this model.
final class SettingsState {
    enum Appearance: String {
        case system, light, dark

        var nativeValue: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }
    }

    private static let flagKeys: [String: (name: String, initial: Bool)] = [
        "modernDesign": (DefaultsKey.modernDesign, true), "theme": (DefaultsKey.theme, true),
        "roundedCards": (DefaultsKey.roundedCards, true), "artworkHover": (DefaultsKey.artworkHover, true),
        "focus": (DefaultsKey.focus, false), "adBlock": (DefaultsKey.adBlock, true),
        "discordRPC": ("discordRPC", false), "equalizerEnabled": ("equalizerEnabled", false),
        "equalizerNormalization": ("equalizerNormalization", false)
    ]
    private static let appearanceKey = "DieCloudeAppearance"
    private static let accentValues = ["mono", "amber", "blue", "system"]
    private static let bandsKey = "equalizerBands"
    private static let discordClientIDKey = "DiscordClientID"
    static let defaultDiscordClientID = "1305221998971486258"

    private let defaults: UserDefaults
    private var flags: [String: Bool]
    private(set) var accent: String
    private(set) var appearance: Appearance
    private(set) var volume: Double
    private(set) var isMuted: Bool
    private(set) var equalizerBands: [Double]
    private(set) var customDiscordClientID: String

    var discordClientID: String {
        customDiscordClientID.isEmpty ? Self.defaultDiscordClientID : customDiscordClientID
    }

    init(defaults: UserDefaults = Profile.defaults) {
        self.defaults = defaults
        flags = Self.flagKeys.mapValues { defaults.object(forKey: $0.name) == nil ? $0.initial : defaults.bool(forKey: $0.name) }
        let storedAccent = defaults.string(forKey: DefaultsKey.accent) ?? ""
        accent = Self.accentValues.contains(storedAccent) ? storedAccent : "mono"
        appearance = defaults.string(forKey: Self.appearanceKey).flatMap(Appearance.init(rawValue:)) ?? .system
        let savedVolume = (defaults.object(forKey: DefaultsKey.playerVolume) as? NSNumber)?.doubleValue ?? 0.8
        volume = savedVolume.isFinite ? min(1, max(0, savedVolume)) : 0.8
        isMuted = defaults.bool(forKey: DefaultsKey.playerMuted)
        let savedID = defaults.string(forKey: Self.discordClientIDKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        customDiscordClientID = Self.validID(savedID) && savedID != Self.defaultDiscordClientID ? savedID : ""
        let savedBands = (defaults.array(forKey: Self.bandsKey) as? [NSNumber])?.map(\.doubleValue)
        if let savedBands, savedBands.count == 10, savedBands.allSatisfy(\.isFinite) {
            equalizerBands = savedBands.map { max(-12, min(12, $0)) }
        } else {
            equalizerBands = Array(repeating: 0, count: 10)
        }
    }

    private static func validID(_ value: String) -> Bool {
        value.utf8.count <= 20 && value.utf8.allSatisfy { (48...57).contains($0) }
    }

    static func boolean(_ value: Any) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    func value(for key: String) -> Bool { flags[key] == true }

    @discardableResult
    func update(_ key: String, value: Any) -> Bool {
        if let flag = Self.flagKeys[key], let enabled = Self.boolean(value) {
            flags[key] = enabled
            defaults.set(enabled, forKey: flag.name)
            return true
        }
        switch key {
        case "appearance":
            guard let raw = value as? String, let mode = Appearance(rawValue: raw) else { return false }
            appearance = mode
            defaults.set(raw, forKey: Self.appearanceKey)
        case "accent":
            guard let raw = value as? String, Self.accentValues.contains(raw) else { return false }
            accent = raw
            defaults.set(raw, forKey: DefaultsKey.accent)
        case "equalizerBands":
            guard let bands = value as? [NSNumber], bands.count == 10, bands.allSatisfy({
                Self.boolean($0) == nil && $0.doubleValue.isFinite && (-12...12).contains($0.doubleValue)
            }) else { return false }
            equalizerBands = bands.map(\.doubleValue)
            defaults.set(equalizerBands, forKey: Self.bandsKey)
        case "discordClientID":
            guard let id = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), Self.validID(id) else { return false }
            customDiscordClientID = id == Self.defaultDiscordClientID ? "" : id
            if customDiscordClientID.isEmpty { defaults.removeObject(forKey: Self.discordClientIDKey) }
            else { defaults.set(id, forKey: Self.discordClientIDKey) }
        default: return false
        }
        return true
    }

    func setVolume(_ newVolume: Double?, muted: Bool?) {
        if let newVolume, newVolume.isFinite {
            let clamped = max(0, min(1, newVolume))
            if clamped != volume {
                volume = clamped
                defaults.set(volume, forKey: DefaultsKey.playerVolume)
            }
        }
        if let muted, muted != isMuted {
            isMuted = muted
            defaults.set(muted, forKey: DefaultsKey.playerMuted)
        }
    }

    func resetDesign() {
        for key in ["modernDesign", "theme", "roundedCards", "artworkHover"] {
            if let flag = Self.flagKeys[key] { update(key, value: flag.initial) }
        }
        update("accent", value: "mono")
        update("appearance", value: "system")
    }

    var shellValues: [String: Any] {
        var dict: [String: Any] = flags
        dict["discordClientID"] = customDiscordClientID
        dict["accent"] = accent
        dict["appearance"] = appearance.rawValue
        dict["equalizerBands"] = equalizerBands
        if accent == "system" { dict["accentHex"] = NSColor.controlAccentColor.hexString }
        return dict
    }

    var engineValues: [String: Any] {
        var dict = shellValues
        dict.removeValue(forKey: "discordClientID")
        dict.removeValue(forKey: "discordRPC")
        dict["volume"] = volume
        dict["isMuted"] = isMuted
        return dict
    }
}

private extension NSColor {
    var hexString: String {
        guard let color = usingColorSpace(.sRGB) else { return "#488aff" }
        let rgb = [color.redComponent, color.greenComponent, color.blueComponent]
        return "#" + rgb.map { String(format: "%02x", Int(round(min(1, max(0, $0)) * 255))) }.joined()
    }
}
