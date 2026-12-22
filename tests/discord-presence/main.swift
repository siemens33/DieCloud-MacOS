import Foundation

struct Fixture: Decodable {
    let name: String
    let track: String
    let artwork: String
    let verifiedPublic: Bool
    let expectedTrack: String?
    let expectedArtwork: String?
}

let file = CommandLine.arguments.dropFirst().first ?? "tests/discord-presence/fixtures.json"
let fixtures = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: URL(fileURLWithPath: file)))
for fixture in fixtures {
    let links = DiscordPresenceLinks.minimize(track: fixture.track, artwork: fixture.artwork,
                                              verifiedPublic: fixture.verifiedPublic)
    precondition(links.track == fixture.expectedTrack && links.artwork == fixture.expectedArtwork, fixture.name)
}
print("Swift Discord URL policy: \(fixtures.count) offline scenarios passed.")
