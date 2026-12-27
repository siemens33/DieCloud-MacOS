import Foundation
import Network

/// Main-thread state for the local VPN tab. Persisted keys and URIs are kept
/// out of the web payload. Background work is serialized, including Xray.
final class VPNService {
    private static let autoConnectKey = "DieCloudeVPNAutoConnect"
    private let worker = DispatchQueue(label: "app.diecloud.vpn", qos: .utility)
    private let store = VPNProfileStore()
    private lazy var manager = XrayManager(queue: worker)
    private var profile = VPNProfile()
    private var loaded = false
    private var fetch: URLSessionDataTask?
    private var pings: [UUID: NWConnection] = [:]
    private var nextPing = 0
    private var shutdown = false
    private(set) var busy = false
    private(set) var connected = false
    private(set) var status = "VPN выключен"
    var onState: (() -> Void)?
    var onRoute: ((Int?) -> Void)?
    var onFailure: ((String) -> Void)?

    init() {
        manager.onUnexpectedExit = { [weak self] in
            guard let self, !self.shutdown, self.connected else { return }
            self.connected = false
            self.status = "Процесс VPN завершился. Проверьте подключение."
            self.onState?()
            self.onFailure?(self.status)
        }
    }

    var autoConnect: Bool {
        get { Profile.defaults.bool(forKey: Self.autoConnectKey) }
        set {
            Profile.defaults.set(newValue, forKey: Self.autoConnectKey)
            onState?()
        }
    }

    func values(includeServers: Bool) -> [String: Any] {
        var result: [String: Any] = [
            "connected": connected, "autoConnect": autoConnect, "busy": busy,
            "status": status, "hasKey": !profile.key.isEmpty, "selected": profile.selectedIndex
        ]
        if includeServers {
            result["servers"] = profile.servers.enumerated().map { index, server -> [String: Any] in
                ["name": server.displayName(index: index), "scheme": server.scheme,
                 "ping": server.pingMS as Any? ?? NSNull()]
            }
        }
        return result
    }

    func prepare(connect: Bool = false) {
        guard !busy, !shutdown else { return }
        guard !loaded else {
            if connect { connectSelected() }
            return
        }
        begin("Загрузка настроек VPN…")
        worker.async { [weak self] in
            guard let self else { return }
            let result = Result { try self.store.load() }
            DispatchQueue.main.async {
                guard !self.shutdown else { return }
                self.busy = false
                switch result {
                case .success(let profile):
                    self.profile = profile
                    self.loaded = true
                    if connect { self.connectSelected() }
                    else if self.profile.servers.isEmpty && !profile.key.isEmpty { self.refresh("") }
                    else { self.finish("VPN выключен") }
                case .failure:
                    self.finish("Не удалось открыть профиль VPN. Проверьте доступ к связке ключей.")
                    if connect { self.onFailure?(self.status) }
                }
            }
        }
    }

    private func connectSelected() {
        guard profile.selectedIndex >= 0 else {
            finish("Выберите сервер VPN в настройках или разрешите прямое подключение.")
            onFailure?(status)
            return
        }
        connect(index: profile.selectedIndex)
    }

    private func begin(_ text: String) {
        busy = true
        status = text
        onState?()
    }

    private func finish(_ text: String) {
        busy = false
        status = text
        onState?()
    }

    private static func isSubscriptionURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    func refresh(_ input: String) {
        guard !busy, !shutdown else { return }
        guard loaded else { prepare(); return }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = trimmed.isEmpty ? profile.key : trimmed
        guard !key.isEmpty else { finish("Вставьте ключ или ссылку подписки."); return }
        guard key.utf8.count <= 65_536 else { finish("Ключ слишком длинный."); return }
        begin("Обновление подписки…")
        if let url = URL(string: key), Self.isSubscriptionURL(url) {
            var request = URLRequest(url: url, timeoutInterval: 15)
            request.setValue("DieCloud/\(AppConfig.version)", forHTTPHeaderField: "User-Agent")
            fetch = BoundedDownload.start(request, limit: 2 * 1024 * 1024, allowed: Self.isSubscriptionURL) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self, !self.shutdown else { return }
                    self.fetch = nil
                    switch result {
                    case .success(let data): self.importData(data, key: key)
                    case .failure(BoundedDownload.Failure.tooLarge): self.finish("Подписка больше 2 МБ.")
                    case .failure(BoundedDownload.Failure.status(let code)): self.finish("Сервер подписки вернул HTTP \(code).")
                    case .failure: self.finish("Не удалось загрузить подписку. Проверьте ссылку и сеть.")
                    }
                }
            }
        } else {
            importData(Data(key.utf8), key: key)
        }
    }

    private func importData(_ data: Data, key: String) {
        let selection = profile.selectedURI
        worker.async { [weak self] in
            guard let self else { return }
            let servers = SubscriptionParser.parse(SubscriptionParser.decodeText(data))
            var next = VPNProfile(key: key, servers: servers)
            if let selection, servers.contains(where: { $0.rawURI == selection }) { next.selectedURI = selection }
            let updated = next
            DispatchQueue.main.async {
                guard !self.shutdown else { return }
                guard !servers.isEmpty else {
                    self.finish("Совместимые серверы не найдены. Проверьте ключ.")
                    return
                }
                if self.connected && updated.selectedURI == nil {
                    self.finish("Сначала отключите VPN, чтобы сменить подписку.")
                    return
                }
                self.persist(updated, status: "Найдено серверов: \(servers.count)")
            }
        }
    }

    private func persist(_ updated: VPNProfile, status: String) {
        worker.async { [weak self] in
            guard let self else { return }
            let result = Result { try self.store.save(updated) }
            DispatchQueue.main.async {
                guard !self.shutdown else { return }
                self.profile = updated
                switch result {
                case .success: self.finish(status)
                case .failure: self.finish("Профиль VPN действует до закрытия приложения. Не удалось сохранить в связке ключей.")
                }
            }
        }
    }

    func connect(index: Int) {
        guard !busy, !shutdown, profile.servers.indices.contains(index) else { return }
        let server = profile.servers[index]
        let wasConnected = connected
        begin("Подключение…")
        worker.async { [weak self] in
            guard let self else { return }
            let result = Result { try self.manager.start(server: server) }
            DispatchQueue.main.async {
                guard !self.shutdown else { return }
                switch result {
                case .success(let port):
                    self.connected = true
                    self.profile.selectedURI = server.rawURI
                    self.onRoute?(port)
                    self.persist(self.profile, status: "Подключено к \(server.displayName(index: index))")
                case .failure(let error):
                    self.connected = false
                    self.finish((error as? XrayManager.Failure)?.localizedDescription ?? "Не удалось запустить VPN.")
                    if wasConnected || self.autoConnect { self.onFailure?(self.status) }
                }
            }
        }
    }

    func disconnect() {
        guard !busy, !shutdown, connected else { return }
        begin("Отключение…")
        worker.async { [weak self] in
            guard let self else { return }
            self.manager.stop()
            DispatchQueue.main.async {
                guard !self.shutdown else { return }
                self.connected = false
                self.finish("VPN выключен")
                self.onRoute?(nil)
            }
        }
    }

    func pingAll() {
        guard !busy, !shutdown, !profile.servers.isEmpty else { return }
        begin("Проверка задержки…")
        nextPing = 0
        startNextPings()
    }

    // Only eight outstanding connections. No semaphore waiters or worker per server.
    private func startNextPings() {
        while pings.count < 8, nextPing < profile.servers.count {
            let index = nextPing
            let server = profile.servers[index]
            nextPing += 1
            guard let number = UInt16(exactly: server.port), number > 0,
                  let port = NWEndpoint.Port(rawValue: number) else {
                profile.servers[index].pingMS = 9999
                continue
            }
            let connection = NWConnection(host: NWEndpoint.Host(server.host), port: port, using: .tcp)
            let token = UUID()
            pings[token] = connection
            let start = ProcessInfo.processInfo.systemUptime
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: self?.finishPing(token, index, Int((ProcessInfo.processInfo.systemUptime - start) * 1000))
                case .failed, .cancelled: self?.finishPing(token, index, 9999)
                default: break
                }
            }
            connection.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.finishPing(token, index, 9999)
            }
        }
        if pings.isEmpty {
            profile.servers.sort { ($0.pingMS ?? 9999) < ($1.pingMS ?? 9999) }
            persist(profile, status: "Проверка завершена")
        }
    }

    private func finishPing(_ token: UUID, _ index: Int, _ milliseconds: Int) {
        guard let connection = pings.removeValue(forKey: token) else { return }
        connection.stateUpdateHandler = nil
        connection.cancel()
        profile.servers[index].pingMS = milliseconds
        startNextPings()
    }

    func terminate() {
        shutdown = true
        fetch?.cancel()
        pings.values.forEach { $0.cancel() }
        pings.removeAll()
        worker.sync { manager.stop() }
    }
}
