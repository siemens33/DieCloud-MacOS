import Foundation

struct VPNServer: Hashable, Codable {
    var id = UUID()
    var name: String
    var scheme: String
    var host: String
    var port: Int
    var rawURI: String
    var pingMS: Int?

    func displayName(index: Int) -> String {
        guard !name.isEmpty, !name.contains("://"), name.range(of: host, options: .caseInsensitive) == nil else {
            return "Сервер \(index + 1)"
        }
        return String(name.prefix(128))
    }
}

enum SubscriptionParser {
    static func decodeText(_ data: Data) -> String {
        guard let text = String(data: data, encoding: .utf8) else { return "" }
        guard !text.contains("://"), let decoded = decodeBase64(text) else { return text }
        return String(data: decoded, encoding: .utf8) ?? text
    }

    private static func decodeBase64(_ source: String) -> Data? {
        let text = source.filter { !$0.isWhitespace }.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: text + String(repeating: "=", count: (4 - text.utf8.count % 4) % 4))
    }

    static func parse(_ text: String) -> [VPNServer] {
        text.split(whereSeparator: \.isNewline).compactMap {
            let line = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), line.utf8.count <= 65_536 else { return nil }
            return parseLine(line)
        }
    }

    static func vmess(_ uri: String) -> [String: Any]? {
        guard let data = decodeBase64(String(uri.dropFirst("vmess://".count))),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    static func parseLine(_ line: String) -> VPNServer? {
        if line.prefix(8).lowercased() == "vmess://" {
            guard let object = vmess(line),
                  let host = object["add"] as? String, !host.isEmpty,
                  let id = object["id"] as? String, !id.isEmpty else { return nil }
            let port = (object["port"] as? Int) ?? Int(object["port"] as? String ?? "")
            guard port != nil || object["port"] == nil, (1...65535).contains(port ?? 443) else { return nil }
            return VPNServer(name: object["ps"] as? String ?? "", scheme: "vmess", host: host,
                             port: port ?? 443, rawURI: line)
        }
        guard let c = URLComponents(string: line), let scheme = c.scheme?.lowercased(),
              ["vless", "trojan", "socks"].contains(scheme),
              let host = c.host, !host.isEmpty, scheme == "socks" || c.user?.isEmpty == false else { return nil }
        let port = c.port ?? (scheme == "socks" ? 1080 : 443)
        guard (1...65535).contains(port) else { return nil }
        return VPNServer(name: c.fragment ?? "", scheme: scheme, host: host, port: port, rawURI: line)
    }
}
