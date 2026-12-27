import Foundation

private struct Fixtures: Decodable {
    let versions: [VersionCase]
    let suites: [Suite]

    struct VersionCase: Decodable {
        let raw: String
        let normalized: String?
    }

    struct Suite: Decodable {
        let name: String
        let checks: [Check]
    }

    struct Check: Decodable {
        let platform: String
        let current: String
        let status: String
        let tag: String?
        let asset: String?
    }
}

let fixtureURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "tests/updater/fixtures.json")
let data = try Data(contentsOf: fixtureURL)
private let fixtures = try JSONDecoder().decode(Fixtures.self, from: data)
let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
let suites = json["suites"] as! [[String: Any]]
let repository = UpdateRepository(owner: "siemens33", name: "DieCloud-MacOS")!
let baseURL = "https://github.com/siemens33/DieCloud-MacOS/releases/download/"
var count = 0

precondition(UpdateVersion("5.1.0")?.displayVersion == "5.1.0")
precondition(UpdateVersion("5.0.3")?.displayVersion == "5.0.3")
count += 2

for test in fixtures.versions {
    precondition(UpdateVersion(test.raw)?.description == test.normalized, "Version parsing: \(test.raw)")
    count += 1
}

for (suite, raw) in zip(fixtures.suites, suites) {
    let releases = try JSONSerialization.data(withJSONObject: raw["releases"]!)
    for test in suite.checks where test.platform == "macos" {
        let current = UpdateVersion(test.current)!
        let result = try UpdateReleasePolicy.select(from: releases, for: repository, current: current)
        let context = "\(suite.name), macOS, current \(current)"
        switch result {
        case .available(let package):
            precondition(test.status == "available", context)
            precondition(package.version == UpdateVersion(test.tag!), context)
            precondition(package.assetName == test.asset!, context)
            precondition(package.url.absoluteString == baseURL + "\(test.tag!)/\(test.asset!)", context)
        case .current:
            precondition(test.status == "current", context)
        case .unavailable:
            precondition(test.status == "unavailable", context)
        }
        count += 1
    }
}

do {
    _ = try UpdateReleasePolicy.select(from: Data("{}".utf8), for: repository, current: UpdateVersion("5.1.0")!)
    fatalError("Non-array release response must fail.")
} catch is DecodingError {
    count += 1
}

precondition(UpdateRepository(owner: "team/repo", name: "DieCloud") == nil)
precondition(UpdateRepository(owner: "owner", name: "..") == nil)
count += 2


let versioned = "DieCloud-5.2.0-macos-universal.dmg"
let address = baseURL + "v5.2.0/" + versioned
let payload = Data("""
[{"tag_name":"v5.2.0","draft":false,"prerelease":false,
"assets":[{"name":"\(versioned)","browser_download_url":"\(address)","state":"uploaded","size":100}]}]
""".utf8)
guard case .available(let package) = try UpdateReleasePolicy.select(from: payload, for: repository, current: UpdateVersion("5.1.0")!) else {
    fatalError("Versioned macOS DMG was not recognized")
}
precondition(package.assetName == versioned && package.url.absoluteString == address)
count += 1
print("Swift updater: \(count) checks passed.")

// Verification policy has no network, UI or launch side effects.
struct DownloadFixtures: Decodable {
    struct Manifest: Decodable { let name: String; let manifest: String; let asset: String; let expected: String? }
    struct Address: Decodable { let url: String; let expected: Bool }
    struct Size: Decodable { let bytes: Int64; let expected: Bool }
    let manifests: [Manifest]
    let urls: [Address]
    let sizes: [Size]
}
let downloadFixtures = try JSONDecoder().decode(DownloadFixtures.self,
    from: Data(contentsOf: fixtureURL.deletingLastPathComponent().appendingPathComponent("download-fixtures.json")))
var downloadChecks = 0
for item in downloadFixtures.manifests {
    precondition(UpdateDownloadPolicy.checksum(from: Data(item.manifest.utf8), assetName: item.asset) == item.expected, item.name)
    downloadChecks += 1
}
for item in downloadFixtures.urls {
    precondition(URL(string: item.url).map(UpdateDownloadPolicy.allowedURL) == item.expected, item.url)
    downloadChecks += 1
}
for item in downloadFixtures.sizes {
    precondition(UpdateDownloadPolicy.assetSizeIsValid(item.bytes) == item.expected)
    downloadChecks += 1
}
let bindingJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: fixtureURL.deletingLastPathComponent().appendingPathComponent("download-fixtures.json"))) as! [String: Any]
for item in bindingJSON["binding"] as! [[String: Any]] {
    let releases = try JSONSerialization.data(withJSONObject: item["releases"]!)
    let installed = UpdateVersion(item["current"] as? String ?? "5.2.0")!
    let selection = try UpdateReleasePolicy.select(from: releases, for: repository, current: installed)
    let name = item["name"] as! String
    switch selection {
    case .available(let package):
        precondition(item["available"] as? Bool == true, name)
        precondition(package.assetBytes == 333, name)
        let expected = item["manifest"] as? Bool == true
        precondition(package.manifestURL?.absoluteString == (expected ? baseURL + (item["tag"] as? String ?? "v5.2.1") + "/SHA256SUMS.txt" : nil), name)
    default:
        precondition(item["available"] as? Bool == false, name)
    }
    downloadChecks += 1
}
precondition(UpdateDownloadPolicy.checksum(from: Data(repeating: 65, count: UpdateDownloadPolicy.manifestLimit + 1), assetName: "test") == nil)
print("Swift download policy: \(downloadChecks+1) checks passed.")
