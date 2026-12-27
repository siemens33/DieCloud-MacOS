import Foundation

/// Numeric stable app versions, independent of GitHub's publication order.
struct UpdateVersion: Comparable, CustomStringConvertible {
    let major: Int32
    let minor: Int32
    let patch: Int32

    init?(_ raw: String) {
        let version = raw.hasPrefix("v") || raw.hasPrefix("V") ? raw.dropFirst() : raw[...]
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ part in
                  !part.isEmpty && (part.count == 1 || part.first != "0")
                      && part.utf8.allSatisfy { (48...57).contains($0) }
              }),
              let major = Int32(parts[0]), let minor = Int32(parts[1]),
              let patch = parts.count == 3 ? Int32(parts[2]) : 0 else { return nil }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }

    var description: String { "\(major).\(minor).\(patch)" }
    var displayVersion: String { description }
}

struct UpdateRepository {
    let owner: String
    let name: String

    init?(owner: String, name: String) {
        func valid(_ slug: String) -> Bool {
            !slug.isEmpty && slug != "." && slug != ".." && slug != "CHANGE_ME"
                && slug.utf8.allSatisfy { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                        || byte == 45 || byte == 46 || byte == 95
                }
        }
        guard valid(owner), valid(name) else { return nil }
        self.owner = owner
        self.name = name
    }

    var releasesURL: URL? {
        URL(string: "https://api.github.com/repos/\(owner)/\(name)/releases?per_page=30")
    }

    func downloadAddress(tag: String, asset: String) -> String {
        "https://github.com/\(owner)/\(name)/releases/download/\(tag)/\(asset)"
    }
}

enum UpdateReleasePolicy {
    struct Package {
        let version: UpdateVersion
        let assetName: String
        let url: URL
        let notes: String
        let assetBytes: Int64
        let manifestURL: URL?
    }

    enum Selection {
        case available(Package)
        case current
        case unavailable
    }

    private struct Release: Decodable {
        let tagName: String
        let body: String?
        let draft: Bool
        let prerelease: Bool
        let assets: [Decoded<Asset>]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body, draft, prerelease, assets
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            tagName = try values.decode(String.self, forKey: .tagName)
            draft = try values.decode(Bool.self, forKey: .draft)
            prerelease = try values.decode(Bool.self, forKey: .prerelease)
            body = try? values.decode(String.self, forKey: .body)
            assets = (try? values.decode([Decoded<Asset>].self, forKey: .assets)) ?? []
        }
    }

    private struct Asset: Decodable {
        let name: String
        let address: String
        let state: String
        let size: Int64

        enum CodingKeys: String, CodingKey {
            case address = "browser_download_url"
            case name, state, size
        }
    }

    /// One malformed list entry or asset does not hide an otherwise valid package.
    private struct Decoded<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) { value = try? Value(from: decoder) }
    }

    static func select(from data: Data, for repository: UpdateRepository, current: UpdateVersion) throws -> Selection {
        let releases = try JSONDecoder().decode([Decoded<Release>].self, from: data)
        var best: Package?
        var hasNewerStableRelease = false

        for entry in releases {
            guard let release = entry.value, !release.draft, !release.prerelease,
                  let version = UpdateVersion(release.tagName) else { continue }

            if version > current { hasNewerStableRelease = true }
            if let best, version <= best.version { continue }

            // The 5.0.x pipeline published a universal DMG under the old product name.
            var names = ["DieCloud-\(version)-macos-universal.dmg", "DieCloud-macos-universal.dmg"]
            if version.major == 5 && version.minor == 0 { names.append("DieCloude.dmg") }

            for name in names {
                let trustedAddress = repository.downloadAddress(tag: release.tagName, asset: name)
                let matching = release.assets.compactMap(\.value).filter {
                    $0.name == name && $0.state == "uploaded" && $0.size > 0 && $0.address == trustedAddress
                }
                if matching.count == 1, let asset = matching.first, let url = URL(string: trustedAddress) {
                    let manifestName = "SHA256SUMS.txt"
                    let manifestAddress = repository.downloadAddress(tag: release.tagName, asset: manifestName)
                    // Missing or ambiguous manifest disables in-app download;
                    // never open an unverified asset.
                    let manifests = release.assets.compactMap(\.value).filter {
                        $0.name == manifestName && $0.state == "uploaded" && $0.size > 0 &&
                        $0.size <= 65_536 && $0.address == manifestAddress
                    }
                    best = Package(version: version, assetName: name, url: url, notes: release.body ?? "",
                                   assetBytes: asset.size,
                                   manifestURL: manifests.count == 1 ? URL(string: manifestAddress) : nil)
                    break
                }
            }
        }

        if let best, best.version > current { return .available(best) }
        return best == nil || hasNewerStableRelease ? .unavailable : .current
    }
}
