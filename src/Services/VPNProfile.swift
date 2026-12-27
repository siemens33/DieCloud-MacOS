import Foundation
import Security
import CryptoKit

struct VPNProfile: Codable {
    var key = ""
    var servers: [VPNServer] = []
    var selectedURI: String?
    var selectedIndex: Int { servers.firstIndex { $0.rawURI == selectedURI } ?? -1 }
}

/// The installed client already keeps its subscription in the Keychain. Old
/// cached raw URIs in preferences may also contain credentials. Migrate them
/// only after a successful authenticated write. Large subscription lists are
/// sealed locally with a Keychain-backed key rather than stored as one password.
final class VPNProfileStore {
    enum Failure: Error { case keychain(OSStatus), unreadable }
    private let preferences: UserDefaults
    private let temporary: Bool
    private let profileName = "DieCloudVPNProfile"
    private let serversName = "DieCloudeVPNServers"
    private let selectedName = "DieCloudeVPNSelectedServerURI"
    private let encryptionKeyName = "DieCloudVPNProfileKey"
    private var cachedKey: SymmetricKey?

    init(preferences: UserDefaults = Profile.defaults, temporary: Bool = Profile.temporary) {
        self.preferences = preferences
        self.temporary = temporary
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "DieCloude",
         kSecAttrAccount as String: account]
    }

    private func read(_ account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else { throw Failure.keychain(status) }
        return bytes
    }

    private func encryptionKey(create: Bool) throws -> SymmetricKey {
        if let cachedKey { return cachedKey }
        if let bytes = try read(encryptionKeyName) {
            guard bytes.count == 32 else { throw Failure.unreadable }
            let key = SymmetricKey(data: bytes)
            cachedKey = key
            return key
        }
        guard create else { throw Failure.unreadable }
        let key = SymmetricKey(size: .bits256)
        var item = query(encryptionKeyName)
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        cachedKey = key
        return key
    }

    func load() throws -> VPNProfile {
        guard !temporary else { return VPNProfile() }
        if let sealed = preferences.data(forKey: profileName) {
            let key = try encryptionKey(create: false)
            return try Self.decode(sealed, key: key)
        }
        var result = VPNProfile()
        if let data = preferences.data(forKey: serversName) {
            result.servers = try JSONDecoder().decode([VPNServer].self, from: data)
        }
        result.selectedURI = preferences.string(forKey: selectedName)
        if let old = try read("happ-subscription") { result.key = String(data: old, encoding: .utf8) ?? "" }
        if !result.servers.isEmpty || !result.key.isEmpty { try save(result) }
        return result
    }

    func save(_ profile: VPNProfile) throws {
        guard !temporary else { return }
        let key = try encryptionKey(create: preferences.object(forKey: profileName) == nil)
        let sealed = try Self.encode(profile, key: key)
        preferences.set(sealed, forKey: profileName)
        guard preferences.data(forKey: profileName) == sealed else { throw Failure.unreadable }
        preferences.removeObject(forKey: serversName)
        preferences.removeObject(forKey: selectedName)
    }

    static func encode(_ profile: VPNProfile, key: SymmetricKey) throws -> Data {
        guard let data = try AES.GCM.seal(JSONEncoder().encode(profile), using: key).combined else {
            throw Failure.unreadable
        }
        return data
    }

    static func decode(_ sealed: Data, key: SymmetricKey) throws -> VPNProfile {
        let data = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: key)
        return try JSONDecoder().decode(VPNProfile.self, from: data)
    }
}
