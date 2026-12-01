import Foundation
import Security
import CryptoKit

// MARK: - Group code

/// Persists the group code, the only secret of the integration.
public protocol GroupCodeStore: Sendable {
    func load() throws -> String?
    func save(_ code: String) throws
    func delete() throws
}

/// Stores the group code in the Keychain (this device only, after first unlock).
public struct KeychainGroupCodeStore: GroupCodeStore {
    public let service: String
    public let account: String
    public let accessGroup: String?

    public init(service: String = "ch.matchmates.sdk", account: String = "group-code", accessGroup: String? = nil) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    public func load() throws -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    public func save(_ code: String) throws {
        let data = Data(code.utf8)
        let update: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(baseQuery as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = baseQuery
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, Sendable, Equatable {
    public let status: OSStatus
}

/// In-memory store for tests and previews.
public final class InMemoryGroupCodeStore: GroupCodeStore, @unchecked Sendable {
    private let lock = NSLock()
    private var code: String?

    public init(code: String? = nil) { self.code = code }

    public func load() throws -> String? { lock.withLock { code } }
    public func save(_ code: String) throws { lock.withLock { self.code = code } }
    public func delete() throws { lock.withLock { code = nil } }
}

// MARK: - Who am I

/// Remembers "who am I" per group as a `known_player_id`. Stays on the device;
/// there is no account and no login. Keys are derived from a hash of the group
/// code, so the code itself never lands in UserDefaults.
public struct PlayerIdentityStore: Sendable {
    private let suiteName: String?
    private let keyPrefix = "ch.matchmates.sdk.me."

    public init(suiteName: String? = nil) { self.suiteName = suiteName }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    private func key(_ groupCode: String) -> String {
        let digest = SHA256.hash(data: Data(MatchMatesClient.normalize(groupCode: groupCode).utf8))
        return keyPrefix + digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    public func knownPlayerId(forGroupCode code: String) -> String? {
        defaults.string(forKey: key(code))
    }

    public func setKnownPlayerId(_ id: String?, forGroupCode code: String) {
        if let id { defaults.set(id, forKey: key(code)) } else { defaults.removeObject(forKey: key(code)) }
    }
}
