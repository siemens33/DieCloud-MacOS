import Foundation

/// Only a public SoundCloud track record for this exact permalink can authorize
/// sharing these URLs. A plausible path, logged-in page, or CDN host is not proof.
struct DiscordPresenceLinks {
    let track: String?
    let artwork: String?

    static func minimize(track: String, artwork: String, verifiedPublic: Bool) -> Self {
        guard verifiedPublic, let track = publicPermalink(track) else { return Self(track: nil, artwork: nil) }
        return Self(track: track, artwork: officialArtwork(artwork))
    }

    private static func publicPermalink(_ raw: String) -> String? {
        guard let (host, path) = parts(raw), host == "soundcloud.com" || host == "www.soundcloud.com" else { return nil }
        let segments = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 2,
              let artist = String(segments[0]).removingPercentEncoding, isSlug(artist),
              let track = String(segments[1]).removingPercentEncoding, isSlug(track),
              !["you", "search", "discover", "stream", "settings"].contains(artist),
              !["sets", "tracks", "albums", "likes", "reposts", "followers", "following"].contains(track)
        else { return nil }
        // Slugs contain only unreserved ASCII characters; form a canonical URL.
        return "https://soundcloud.com/\(artist)/\(track)"
    }

    private static func officialArtwork(_ raw: String) -> String? {
        // This exact artwork hostname is documented by SoundCloud's developer API.
        guard let (host, path) = parts(raw), host == "i1.sndcdn.com",
              let file = String(path.dropFirst()).removingPercentEncoding else { return nil }
        let components = file.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 2, isSlug(String(components[0]), allowUppercase: true),
              ["jpg", "jpeg", "png", "webp"].contains(components[1].lowercased()) else { return nil }
        return "https://i1.sndcdn.com/\(file)"
    }

    private static func isSlug(_ value: String, allowUppercase: Bool = false) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
                || (allowUppercase && (65...90).contains($0))
        }
    }

    private static let sensitiveQueryKeys: Set<String> = [
        "secret_token", "secret-token", "access_token", "oauth_token", "client_secret", "token", "signature"
    ]

    /// Read the original path before a URL parser could collapse extra segments.
    private static func parts(_ value: String) -> (String, Substring)? {
        guard value.utf8.count <= 512, value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
              value.lowercased().hasPrefix("https://") else { return nil }
        let tail = value.dropFirst(8)
        guard let slash = tail.firstIndex(of: "/") else { return nil }
        var host = tail[..<slash].lowercased()
        if host.hasSuffix(":443") { host.removeLast(4) }
        let beforeFragment = tail[slash...].split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let queryParts = beforeFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        if queryParts.count == 2 {
            for item in queryParts[1].split(whereSeparator: { $0 == "&" || $0 == ";" }) {
                let key = String(item.prefix(while: { $0 != "=" })).removingPercentEncoding?.lowercased() ?? ""
                if sensitiveQueryKeys.contains(key) || key.hasPrefix("x-amz-") { return nil }
            }
        }
        return (host, queryParts[0])
    }
}
