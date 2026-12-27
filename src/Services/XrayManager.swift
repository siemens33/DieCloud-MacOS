import Foundation
import Darwin

/// Process and socket operations run on the service's serial worker queue.
/// The configuration is sent over stdin and never written to a temporary file.
final class XrayManager {
    enum Failure: LocalizedError {
        case noBinary, noPort, invalid, startup

        var errorDescription: String? {
            switch self {
            case .noBinary: return "В приложении нет ядра Xray. Переустановите DieCloud."
            case .noPort: return "Не удалось открыть локальный порт VPN."
            case .invalid: return "Не удалось разобрать выбранный сервер."
            case .startup: return "Не удалось запустить VPN с выбранной конфигурацией."
            }
        }
    }

    private var process: Process?
    var onUnexpectedExit: (() -> Void)?
    private let queue: DispatchQueue

    init(queue: DispatchQueue) { self.queue = queue }

    func stop() {
        guard let task = process else { return }
        process = nil
        task.terminationHandler = nil
        guard task.isRunning else { return }
        task.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        while task.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.025)
        }
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
    }

    func start(server: VPNServer) throws -> Int {
        stop()
        #if arch(arm64)
        let binaryName = "xray-arm64"
        #else
        let binaryName = "xray-x86_64"
        #endif
        guard let binary = Bundle.main.url(forResource: binaryName, withExtension: nil) else { throw Failure.noBinary }
        let port = try Self.availablePort()
        let config = try Self.makeConfig(server, port: port)
        let task = Process()
        let input = Pipe()
        task.executableURL = binary
        task.arguments = ["run", "-config", "stdin:", "-format", "json"]
        task.standardInput = input
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.qualityOfService = .utility
        task.terminationHandler = { [weak self] task in
            self?.queue.async { [weak self] in
                guard let self, self.process === task else { return }
                self.process = nil
                DispatchQueue.main.async { [weak self] in self?.onUnexpectedExit?() }
            }
        }
        try task.run()
        process = task
        do {
            try input.fileHandleForWriting.write(contentsOf: config)
            try input.fileHandleForWriting.close()
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            while task.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
                if Self.canConnect(port), task.isRunning { return Int(port) }
                Thread.sleep(forTimeInterval: 0.05)
            }
        } catch { try? input.fileHandleForWriting.close() }
        stop()
        throw Failure.startup
    }

    private static func withLoopback(_ port: UInt16,
                                     perform: (Int32, UnsafePointer<sockaddr>, socklen_t) -> UInt16?) -> UInt16? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                perform(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private static func availablePort() throws -> UInt16 {
        let port = withLoopback(0) { fd, addr, size in
            guard bind(fd, addr, size) == 0 else { return nil }
            var bound = sockaddr_in()
            var length = size
            let status = withUnsafeMutablePointer(to: &bound) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
            }
            return status == 0 ? UInt16(bigEndian: bound.sin_port) : nil
        }
        guard let port, port > 0 else { throw Failure.noPort }
        return port
    }

    private static func canConnect(_ port: UInt16) -> Bool {
        withLoopback(port) { fd, addr, size in connect(fd, addr, size) == 0 ? port : nil } != nil
    }

    static func makeConfig(_ server: VPNServer, port: UInt16) throws -> Data {
        guard let parsed = SubscriptionParser.parseLine(server.rawURI), parsed.host == server.host,
              parsed.port == server.port, parsed.scheme == server.scheme else { throw Failure.invalid }
        let outbound = try outboundObject(parsed)
        let root: [String: Any] = [
            "log": ["loglevel": "warning"],
            "inbounds": [["listen": "127.0.0.1", "port": Int(port), "protocol": "http", "settings": ["timeout": 30]]],
            "outbounds": [outbound]
        ]
        return try JSONSerialization.data(withJSONObject: root)
    }

    private static func outboundObject(_ server: VPNServer) throws -> [String: Any] {
        let host = server.host
        let port = server.port
        let scheme = server.scheme
        if scheme == "vmess" { return try vmessOutbound(server) }
        guard let c = URLComponents(string: server.rawURI) else { throw Failure.invalid }
        var query: [String: String] = [:]
        for item in c.queryItems ?? [] { query[item.name.lowercased()] = item.value ?? "" }
        let network = query["type"] ?? "tcp"
        let security = query["security"] ?? (query["tls"] == "tls" ? "tls" : "none")
        var stream: [String: Any] = ["network": network, "security": security]
        if security == "tls" || security == "reality" {
            var tls: [String: Any] = ["serverName": query["sni"] ?? host]
            if security == "reality" {
                tls["publicKey"] = query["pbk"] ?? ""
                tls["shortId"] = query["sid"] ?? ""
                tls["fingerprint"] = query["fp"] ?? "chrome"
                stream["realitySettings"] = tls
            } else { stream["tlsSettings"] = tls }
        }
        if network == "ws" {
            stream["wsSettings"] = ["path": query["path"] ?? "/", "headers": ["Host": query["host"] ?? host]]
        }
        var endpoint: [String: Any] = ["address": host, "port": port]
        switch scheme {
        case "vless":
            endpoint["users"] = [["id": c.user ?? "", "encryption": query["encryption"] ?? "none", "flow": query["flow"] ?? ""]]
        case "trojan":
            endpoint["password"] = c.user ?? ""
        case "socks":
            if let user = c.user, !user.isEmpty {
                endpoint["users"] = [["user": user, "pass": c.password ?? ""]]
            }
        default: throw Failure.invalid
        }
        var outbound: [String: Any] = ["protocol": scheme, "tag": "proxy",
                                       "settings": [scheme == "vless" ? "vnext" : "servers": [endpoint]]]
        if scheme != "socks" { outbound["streamSettings"] = stream }
        return outbound
    }

    private static func vmessOutbound(_ server: VPNServer) throws -> [String: Any] {
        guard let json = SubscriptionParser.vmess(server.rawURI), let id = json["id"] as? String else {
            throw Failure.invalid
        }
        let network = json["net"] as? String ?? "tcp"
        let tls = (json["tls"] as? String ?? "").lowercased()
        var stream: [String: Any] = ["network": network, "security": "none"]
        if !tls.isEmpty && tls != "none" {
            stream["security"] = "tls"
            stream["tlsSettings"] = ["serverName": json["sni"] as? String ?? server.host]
        }
        if network == "ws" {
            stream["wsSettings"] = ["path": json["path"] as? String ?? "/",
                                    "headers": ["Host": json["host"] as? String ?? server.host]]
        }
        let user: [String: Any] = ["id": id, "security": json["scy"] as? String ?? "auto",
                                   "alterId": json["aid"] as? Int ?? Int(json["aid"] as? String ?? "") ?? 0]
        let endpoint: [String: Any] = ["address": server.host, "port": server.port, "users": [user]]
        return ["protocol": "vmess", "tag": "proxy", "settings": ["vnext": [endpoint]], "streamSettings": stream]
    }
}
