import Foundation

/// Strict policy for the manifest emitted by scripts/release_assets.py.
/// This is intentionally separate from UI and network code.
enum UpdateDownloadPolicy {
    static let manifestLimit = 65_536
    static let assetLimit: Int64 = 1_073_741_824

    static func assetSizeIsValid(_ bytes: Int64) -> Bool { bytes > 0 && bytes <= assetLimit }

    private static func validName(_ bytes: ArraySlice<UInt8>) -> Bool {
        !bytes.isEmpty && bytes.count <= 160 && bytes.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
            $0 == 45 || $0 == 95 || $0 == 46
        } && bytes != [46] && bytes != [46, 46]
    }

    /// Reject malformed records and duplicate filenames anywhere, not just the selected asset.
    static func checksum(from data: Data, assetName: String) -> String? {
        guard !data.isEmpty, data.count <= manifestLimit else { return nil }
        var records: [String: String] = [:]
        var lines = data.split(separator: 10, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        for var line in lines {
            if line.last == 13 { line = line.dropLast() }
            let bytes = Array(line)
            guard bytes.count >= 67, bytes[64] == 32, bytes[65] == 32,
                  bytes.prefix(64).allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
                  validName(bytes[66...]) else { return nil }
            let name = String(decoding: bytes[66...], as: UTF8.self)
            guard records[name] == nil else { return nil }
            records[name] = String(decoding: bytes.prefix(64), as: UTF8.self).lowercased()
        }
        return records[assetName]
    }

    /// Initial addresses are separately bound to the exact selected repository/tag/asset.
    /// This allowlist is for normal GitHub release CDN redirects only.
    static func allowedURL(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.user == nil, components.password == nil, components.fragment == nil,
              components.port == nil || components.port == 443,
              let host = components.host?.lowercased() else { return false }
        return ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"].contains(host)
    }
}
