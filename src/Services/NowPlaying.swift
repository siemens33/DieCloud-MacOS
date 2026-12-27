import AppKit
import WebKit
import ImageIO

/// WKUserContentController держит handler сильно — без weak-прокси
/// NowPlayingController не освобождается до конца жизни процесса.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?
    init(target: any WKScriptMessageHandler) { self.target = target }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

private final class CachedArtwork: NSObject {
    let dataURL: String
    let identifier: String

    init(dataURL: String, identifier: String) {
        self.dataURL = dataURL
        self.identifier = identifier
    }
}

/// Лёгкая обёртка над MediaRemote для отслеживания активного системного NowPlaying-клиента.
/// Учитывает как сам процесс DieCloude, так и дочерний WebKit.GPU (parentApplicationBundleIdentifier).
private final class MediaRemoteMonitor {
    typealias RegisterFn = @convention(c) (DispatchQueue) -> Void
    typealias GetClientFn = @convention(c) (DispatchQueue, @escaping (AnyObject?) -> Void) -> Void
    typealias GetPIDFn = @convention(c) (AnyObject) -> Int32
    typealias GetStringFn = @convention(c) (AnyObject) -> NSString?

    private let getClient: GetClientFn?
    private let getPID: GetPIDFn?
    private let getBundleID: GetStringFn?
    private let getParentBundleID: GetStringFn?
    private var observer: NSObjectProtocol?
    private let selfPID = ProcessInfo.processInfo.processIdentifier
    private let selfBundleID = Bundle.main.bundleIdentifier

    private(set) var isSelfActive = false

    init() {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_LAZY) else {
            getClient = nil
            getPID = nil
            getBundleID = nil
            getParentBundleID = nil
            return
        }
        getClient = dlsym(handle, "MRMediaRemoteGetNowPlayingClient").map { unsafeBitCast($0, to: GetClientFn.self) }
        getPID = dlsym(handle, "MRNowPlayingClientGetProcessIdentifier").map { unsafeBitCast($0, to: GetPIDFn.self) }
        getBundleID = dlsym(handle, "MRNowPlayingClientGetBundleIdentifier").map { unsafeBitCast($0, to: GetStringFn.self) }
        getParentBundleID = dlsym(handle, "MRNowPlayingClientGetParentAppBundleIdentifier").map { unsafeBitCast($0, to: GetStringFn.self) }
        if let regSym = dlsym(handle, "MRMediaRemoteRegisterForNowPlayingNotifications") {
            let register = unsafeBitCast(regSym, to: RegisterFn.self)
            register(DispatchQueue.main)
        }
        let notifName = Notification.Name("kMRMediaRemoteNowPlayingApplicationDidChangeNotification")
        observer = NotificationCenter.default.addObserver(forName: notifName, object: nil, queue: .main) { [weak self] _ in
            self?.refresh()
        }
        refresh()
    }

    func refresh() {
        guard let getClient else { return }
        getClient(DispatchQueue.main) { [weak self] client in
            guard let self else { return }
            guard let client else {
                self.isSelfActive = false
                return
            }
            if let getPID = self.getPID, getPID(client) == self.selfPID {
                self.isSelfActive = true
                return
            }
            if let selfBundle = self.selfBundleID {
                let bundle = self.getBundleID?(client) as String?
                let parent = self.getParentBundleID?(client) as String?
                self.isSelfActive = (bundle == selfBundle || parent == selfBundle)
                return
            }
            self.isSelfActive = false
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

/// Мост «страница → приложение» (Discord RPC, громкость, статус плеера, Escape и прокси-резерв обложек).
/// Системный Now Playing, обложка, клавиши и аудио-поток для Alcove публикуются нативно
/// через `com.apple.WebKit.GPU` и перехваченный `navigator.mediaSession` в theme-engine.js,
/// чтобы не перехватывать активного клиента MediaRemote у аудио-процесса и не ломать волну в Alcove.
final class NowPlayingController: NSObject, WKScriptMessageHandler {
    static let bridgeName = "diecloudeBridge"

    var onArtworkReady: ((_ sourceURL: String, _ dataURL: String) -> Void)?
    var onPlayerMissing: (() -> Void)?
    var onPlayerFound: (() -> Void)?
    var onVolumeChanged: ((Double?, Bool?) -> Void)?
    var onEscapePressed: (() -> Void)?
    var onMetadataChanged: ((String, String) -> Void)?
    var onPlaybackChanged: ((DiscordRPC.Playback) -> Void)?
    private var discordPlayback = DiscordRPC.Playback()

    private var artworkTask: URLSessionDataTask?
    private var artworkConfiguration = URLSessionConfiguration.ephemeral
    private var artworkGeneration = 0
    private var artworkURLString = ""
    private var artworkFallbackURLString = ""
    private var hasState = false
    private var bridgeProxy: WeakScriptMessageHandler?
    private weak var contentController: WKUserContentController?
    private let mediaMonitor = MediaRemoteMonitor()

    private(set) var lastRemoteCommandUptime: TimeInterval = 0

    var isActiveSystemNowPlayingClient: Bool {
        hasState && mediaMonitor.isSelfActive
    }

    func updateProxy(enabled: Bool, port: Int) {
        if enabled, port > 0 {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 10
            config.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPEnable as String: 1,
                kCFNetworkProxiesHTTPProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPPort as String: port,
                kCFNetworkProxiesHTTPSEnable as String: 1,
                kCFNetworkProxiesHTTPSProxy as String: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort as String: port
            ]
            artworkConfiguration = config
        } else {
            artworkConfiguration = .ephemeral
        }

        if !artworkURLString.isEmpty {
            if let cached = Self.artworkCache.object(forKey: artworkURLString as NSString) {
                onArtworkReady?(artworkURLString, cached.dataURL)
            } else {
                loadArtwork(primary: artworkURLString, fallback: artworkFallbackURLString)
            }
        }
    }

    func register(on contentController: WKUserContentController) {
        contentController.removeScriptMessageHandler(forName: Self.bridgeName)
        let proxy = WeakScriptMessageHandler(target: self)
        bridgeProxy = proxy
        self.contentController = contentController
        contentController.add(proxy, name: Self.bridgeName)
    }

    func unregister() {
        contentController?.removeScriptMessageHandler(forName: Self.bridgeName)
        contentController = nil
        bridgeProxy = nil
        artworkGeneration &+= 1
        artworkTask?.cancel()
        artworkTask = nil
    }

    deinit {
        unregister()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame,
              AppConfig.isSoundCloudPage(message.frameInfo.request.url),
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let work = { [weak self] in
            guard let self else { return }
            switch type {
            case "state": self.handleState(body)
            case "meta": self.handleMeta(body)
            case "volume":
                let vol = body["volume"] as? Double
                let muted = body["muted"] as? Bool
                self.onVolumeChanged?(vol, muted)
            case "mediaAction":
                self.lastRemoteCommandUptime = ProcessInfo.processInfo.systemUptime
            case "escape": self.onEscapePressed?()
            case "playerMissing": self.clearDiscordPlayback(); self.onPlayerMissing?()
            case "playerFound": self.onPlayerFound?()
            default: break
            }
        }
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }

    /// Navigation and missing-player recovery cannot leave an old Discord status.
    func clearDiscordPlayback() {
        discordPlayback = DiscordRPC.Playback()
        hasState = false
        onPlaybackChanged?(discordPlayback)
    }

    // MARK: - Состояние из страницы

    private func handleState(_ body: [String: Any]) {
        let playing = body["playing"] as? Bool ?? false
        let transportChanged = !hasState || discordPlayback.playing != playing
        hasState = true
        let position = body["position"] as? Double ?? 0
        let duration = body["duration"] as? Double ?? 0
        discordPlayback.playing = playing
        discordPlayback.position = position
        discordPlayback.duration = duration
        onPlaybackChanged?(discordPlayback)
        // The monitor subscribes to ownership changes. Re-query on initial
        // transport state and transitions, not every progress report.
        if transportChanged { mediaMonitor.refresh() }
    }

    private func handleMeta(_ body: [String: Any]) {
        var title = String((body["title"] as? String ?? "").prefix(1024)).trimmingCharacters(in: .whitespacesAndNewlines)
        if title.lowercased().hasPrefix("current track:") {
            title = String(title.dropFirst("current track:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var artist = String((body["artist"] as? String ?? "").prefix(1024)).trimmingCharacters(in: .whitespacesAndNewlines)
        if artist.lowercased().hasPrefix("current track:") {
            artist = String(artist.dropFirst("current track:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        onMetadataChanged?(title, artist)
        let artwork = Self.validArtwork(body["artwork"])
        let artworkFallback = Self.validArtwork(body["artworkFallback"])
        discordPlayback.title = title
        discordPlayback.artist = artist
        discordPlayback.artwork = artwork.isEmpty ? artworkFallback : artwork
        discordPlayback.trackURL = String((body["trackURL"] as? String ?? "").prefix(2048))
        onPlaybackChanged?(discordPlayback)

        let effectivePrimary = artwork.isEmpty ? artworkFallback : artwork
        if effectivePrimary != artworkURLString || artworkFallback != artworkFallbackURLString {
            artworkURLString = effectivePrimary
            artworkFallbackURLString = artworkFallback
            loadArtwork(primary: effectivePrimary, fallback: artworkFallback)
        }
        mediaMonitor.refresh()
    }

    // MARK: - Обложка (резерв с прокси Xray для MediaMetadata)

    private static let artworkCache: NSCache<NSString, CachedArtwork> = {
        let cache = NSCache<NSString, CachedArtwork>()
        cache.countLimit = 60
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()

    static func allowsArtwork(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443,
              let host = url.host?.lowercased() else { return false }
        return host.range(of: #"^i[0-9]+\.sndcdn\.com$"#, options: .regularExpression) != nil
    }

    private static func validArtwork(_ object: Any?) -> String {
        guard let raw = object as? String, raw.utf8.count <= 4096,
              let url = URL(string: raw), allowsArtwork(url) else { return "" }
        return raw
    }

    private static func normalizeArtwork(data: Data, identifier: String) -> CachedArtwork? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        guard let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
            return nil
        }
        let dataURL = "data:image/jpeg;base64,\(jpeg.base64EncodedString())"
        return CachedArtwork(dataURL: dataURL, identifier: identifier)
    }

    private func loadArtwork(primary urlString: String, fallback: String) {
        artworkGeneration &+= 1
        artworkTask?.cancel()
        artworkTask = nil

        if urlString.isEmpty || urlString.hasPrefix("data:image/") {
            return
        }

        if let cached = Self.artworkCache.object(forKey: urlString as NSString) {
            onArtworkReady?(urlString, cached.dataURL)
            return
        }

        fetchArtworkURL(urlString, cacheKey: urlString, fallbackURL: fallback)
    }

    private func fetchArtworkURL(_ currentURL: String, cacheKey: String, fallbackURL: String) {
        guard let url = URL(string: currentURL), Self.allowsArtwork(url) else {
            if !fallbackURL.isEmpty && fallbackURL != currentURL {
                fetchArtworkURL(fallbackURL, cacheKey: cacheKey, fallbackURL: "")
            }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        let generation = artworkGeneration
        artworkTask = BoundedDownload.start(request, configuration: artworkConfiguration,
                                             limit: 5 * 1024 * 1024, allowed: Self.allowsArtwork) { [weak self] result in
            let artwork = try? result.map { Self.normalizeArtwork(data: $0, identifier: cacheKey) }.get()
            DispatchQueue.main.async {
                guard let self, self.artworkGeneration == generation, self.artworkURLString == cacheKey else { return }
                self.artworkTask = nil
                if let artwork {
                    Self.artworkCache.setObject(artwork, forKey: cacheKey as NSString, cost: artwork.dataURL.utf8.count)
                    self.onArtworkReady?(cacheKey, artwork.dataURL)
                } else if !fallbackURL.isEmpty && fallbackURL != currentURL {
                    self.fetchArtworkURL(fallbackURL, cacheKey: cacheKey, fallbackURL: "")
                }
            }
        }
    }
}
