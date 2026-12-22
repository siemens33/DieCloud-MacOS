import AppKit

enum AppConfig {
    static let name = "DieCloud"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    static let displayVersion: String = {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 3 && parts[2] == "0" ? parts.prefix(2).joined(separator: ".") : version
    }()
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "dev"
    static let author = "by siemens"
    static let homeURL = URL(string: "https://soundcloud.com/")!
    static let minSize = NSSize(width: 760, height: 500)

    static func isSoundCloudPage(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https",
              url.port == nil || url.port == 443,
              url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        return ["soundcloud.com", "www.soundcloud.com", "m.soundcloud.com"].contains(host)
    }
}

enum DefaultsKey {
    static let adBlock = "DieCloudeAdBlockEnabled"
    static let focus = "DieCloudeFocusModeEnabled"
    static let theme = "DieCloudeDynamicThemeEnabled"
    static let modernDesign = "DieCloudeModernDesignEnabled"
    static let glassPanels = "DieCloudeGlassPanelsEnabled"
    static let roundedCards = "DieCloudeRoundedCardsEnabled"
    static let artworkHover = "DieCloudeArtworkHoverEnabled"
    static let accent = "DieCloudeAccentTheme"
    static let playerVolume = "DieCloudePlayerVolume"
    static let playerMuted = "DieCloudePlayerMuted"
    static let darkThemeFix = "DieCloudeVisualSystemV400Build31"

    static let welcome = "DieCloudWelcomeShown"

    static func hasSeenWelcome(_ defaults: UserDefaults) -> Bool {
        if defaults.bool(forKey: welcome) { return true }
        // 5.0.x used one flag per version. Do not treat a user upgrading as a fresh install.
        return defaults.dictionaryRepresentation().contains { key, value in
            key.range(of: #"^DieCloudeWelcomeV[0-9]+Shown$"#, options: .regularExpression) != nil
                && (value as? Bool) == true
        }
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.regular)
let applicationDelegate = AppDelegate()
application.delegate = applicationDelegate
application.run()
