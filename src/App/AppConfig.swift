import AppKit

enum AppConfig {
    static let name = "DieCloud"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    #if DIECLOUD_UI_SMOKE
    static let homeURL = Bundle.main.url(forResource: "fixture", withExtension: "html")!
    #else
    static let homeURL = URL(string: "https://soundcloud.com/")!
    #endif
    static let minSize = NSSize(width: 760, height: 500)

    static func isSoundCloudPage(_ url: URL?) -> Bool {
        #if DIECLOUD_UI_SMOKE
        if url?.standardizedFileURL == homeURL.standardizedFileURL { return true }
        #endif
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
    static let roundedCards = "DieCloudeRoundedCardsEnabled"
    static let artworkHover = "DieCloudeArtworkHoverEnabled"
    static let accent = "DieCloudeAccentTheme"
    static let playerVolume = "DieCloudePlayerVolume"
    static let playerMuted = "DieCloudePlayerMuted"

    static let welcome = "DieCloudWelcomeShown"
    static let cinematic = "DieCloudCinematicShown"

    // 5.2.1 wrote its legacy marker before playback and excluded anyone who
    // had accepted welcome. It cannot prove the approved movie was seen.
    static let approvedCinematicAttempted = "DieCloudApprovedCinematicAttempted"
    static let approvedCinematicConsumed = "DieCloudApprovedCinematicConsumed"

    static func claimCinematic(_ defaults: UserDefaults, reduceMotion: Bool) -> Bool {
        guard !defaults.bool(forKey: approvedCinematicAttempted),
              !defaults.bool(forKey: approvedCinematicConsumed) else { return false }
        defaults.set(true, forKey: approvedCinematicAttempted)
        if reduceMotion { consumeCinematic(defaults); return false }
        return true
    }

    static func consumeCinematic(_ defaults: UserDefaults) {
        defaults.set(true, forKey: approvedCinematicAttempted)
        defaults.set(true, forKey: approvedCinematicConsumed)
    }

    static func hasSeenWelcome(_ defaults: UserDefaults) -> Bool {
        if defaults.bool(forKey: welcome) { return true }
        // 5.0.x used one flag per version. Do not treat a user upgrading as a fresh install.
        return defaults.dictionaryRepresentation().contains { key, value in
            key.range(of: #"^DieCloudeWelcomeV[0-9]+Shown$"#, options: .regularExpression) != nil
                && (value as? Bool) == true
        }
    }
}

/// Keep ad-hoc builds and acceptance runs away from installed application data.
/// The rest of the app uses the same profile for settings, Keychain and WebKit.
enum Profile {
    static let temporary = CommandLine.arguments.contains("--temporary-profile")
    private static let suite = "org.diecloud.temporary." + UUID().uuidString
    static let defaults: UserDefaults = {
        guard temporary else { return .standard }
        guard let isolated = UserDefaults(suiteName: suite) else {
            fatalError("Не удалось создать временный профиль DieCloud.")
        }
        return isolated
    }()

    static func finish() {
        if temporary { defaults.removePersistentDomain(forName: suite) }
    }
}
