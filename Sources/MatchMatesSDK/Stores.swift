import Foundation
import Security
import CryptoKit

// MARK: - Groups

/// Persists the saved groups, including their codes (the only secret of the
/// integration), and which group is active.
public protocol GroupStore: Sendable {
    /// The saved groups, in the order they were added.
    func groups() throws -> [Group]
    /// Adds the group, or updates the saved group with the same code.
    func save(_ group: Group) throws
    func delete(groupID: Group.ID) throws
    func activeGroupID() throws -> Group.ID?
    func setActiveGroupID(_ id: Group.ID?) throws
    /// Deletes everything the store holds, including entries it cannot read.
    func deleteAll() throws
}

/// Stores every group as its own Keychain item (this device only, after first
/// unlock). The item's account is the group's hashed id, never the code.
public struct KeychainGroupStore: GroupStore {
    public let service: String
    public let accessGroup: String?

    public init(service: String = "ch.matchmates.sdk.groups", accessGroup: String? = nil) {
        self.service = service
        self.accessGroup = accessGroup
    }

    private struct Entry: Codable {
        var group: Group
        var addedAt: Date
    }

    private var activeService: String { service + ".active" }

    public func groups() throws -> [Group] {
        var query = baseQuery(service: service)
        query[kSecReturnData as String] = true
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let items = result as? [[String: Any]] else { throw KeychainError(status: status) }
        return items
            .compactMap { ($0[kSecValueData as String] as? Data).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) } }
            .sorted { $0.addedAt < $1.addedAt }
            .map(\.group)
    }

    public func save(_ group: Group) throws {
        let existing = try read(service: service, account: group.id).flatMap { try? JSONDecoder().decode(Entry.self, from: $0) }
        let entry = Entry(group: group, addedAt: existing?.addedAt ?? .now)
        try write(try JSONEncoder().encode(entry), service: service, account: group.id)
    }

    public func delete(groupID: Group.ID) throws {
        try remove(service: service, account: groupID)
    }

    public func activeGroupID() throws -> Group.ID? {
        try read(service: activeService, account: "active").flatMap { String(data: $0, encoding: .utf8) }
    }

    public func setActiveGroupID(_ id: Group.ID?) throws {
        if let id { try write(Data(id.utf8), service: activeService, account: "active") }
        else { try remove(service: activeService, account: "active") }
    }

    /// Deletes every item of `service` and of the active-group service in one go
    /// (also unreadable ones), plus the single code saved by SDK versions before
    /// multi-group support (`legacyService`).
    public func deleteAll() throws {
        for service in [service, activeService, Self.legacyService] {
            let status = SecItemDelete(baseQuery(service: service) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
        }
    }

    /// Where SDK versions with a single group code kept it.
    public static let legacyService = "ch.matchmates.sdk"

    // MARK: Keychain

    private func baseQuery(service: String, account: String? = nil) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let account { query[kSecAttrAccount as String] = account }
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }

    private func read(service: String, account: String) throws -> Data? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return data
    }

    private func write(_ data: Data, service: String, account: String) throws {
        let query = baseQuery(service: service, account: account)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private func remove(service: String, account: String) throws {
        let status = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

public struct KeychainError: Error, Sendable, Equatable {
    public let status: OSStatus
}

/// In-memory store for tests and previews.
public final class InMemoryGroupStore: GroupStore, @unchecked Sendable {
    private let lock = NSLock()
    private var saved: [Group]
    private var active: Group.ID?

    public init(groups: [Group] = [], activeGroupID: Group.ID? = nil) {
        saved = groups
        active = activeGroupID ?? groups.first?.id
    }

    public func groups() throws -> [Group] { lock.withLock { saved } }

    public func save(_ group: Group) throws {
        lock.withLock {
            if let i = saved.firstIndex(where: { $0.id == group.id }) { saved[i] = group } else { saved.append(group) }
        }
    }

    public func delete(groupID: Group.ID) throws { lock.withLock { saved.removeAll { $0.id == groupID } } }
    public func activeGroupID() throws -> Group.ID? { lock.withLock { active } }
    public func setActiveGroupID(_ id: Group.ID?) throws { lock.withLock { active = id } }
    public func deleteAll() throws { lock.withLock { saved = []; active = nil } }
}

extension Group: Identifiable {
    /// Derived from a SHA256 hash of the normalised code, so it can be persisted
    /// outside the Keychain (UserDefaults, the upload queue) without leaking the code.
    public var id: String { Self.id(forCode: code) }

    public static func id(forCode code: String) -> String {
        let digest = SHA256.hash(data: Data(MatchMatesClient.normalize(groupCode: code).utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Who am I

/// Remembers "who am I" per group as a `known_player_id`. Stays on the device;
/// there is no account and no login. Keys are derived from the group's hashed
/// id, so the code itself never lands in UserDefaults.
public struct PlayerIdentityStore: Sendable {
    private let suiteName: String?
    private let keyPrefix = "ch.matchmates.sdk.me."

    public init(suiteName: String? = nil) { self.suiteName = suiteName }

    private var defaults: UserDefaults { suiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard }

    public func knownPlayerId(forGroupID id: Group.ID) -> String? {
        defaults.string(forKey: keyPrefix + id)
    }

    public func setKnownPlayerId(_ playerId: String?, forGroupID id: Group.ID) {
        if let playerId { defaults.set(playerId, forKey: keyPrefix + id) } else { defaults.removeObject(forKey: keyPrefix + id) }
    }

    /// Removes "who am I" for every group, including groups no longer saved.
    public func removeAll() {
        let defaults = defaults
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(keyPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}
