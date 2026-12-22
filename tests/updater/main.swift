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

precondition(UpdateVersion("5.1.0")?.displayVersion == "5.1")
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

print("Swift updater: \(count) checks passed.")
