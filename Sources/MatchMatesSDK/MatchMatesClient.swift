import Foundation
public import OpenAPIRuntime
import OpenAPIURLSession
internal import MatchMatesAPI

/// Entry point of the SDK: loads Spieltage and matches from MatchMates and
/// uploads results and point protocols.
///
/// ```swift
/// let client = MatchMatesClient(configuration: .fromMainBundle())
/// let group = try await client.connect(groupCode: "SMASH567")
/// let spieltage = try await client.activeSpieltage()        // active group
/// client.savedGroups                                          // every saved group
/// try client.activate(otherGroup)                             // switch
/// let schedule = try await client.spieltag(id: spieltage[0].id)
/// ```
public final class MatchMatesClient: Sendable {
    public let configuration: MatchMatesConfiguration
    public let groupStore: any GroupStore
    public let identityStore: PlayerIdentityStore
    private let transport: any ClientTransport

    /// - Parameters:
    ///   - transport: defaults to `URLSession`; pass `MockMatchMatesServer().transport` for offline development.
    public init(
        configuration: MatchMatesConfiguration,
        groupStore: any GroupStore = KeychainGroupStore(),
        identityStore: PlayerIdentityStore = PlayerIdentityStore(),
        transport: (any ClientTransport)? = nil
    ) {
        self.configuration = configuration
        self.groupStore = groupStore
        self.identityStore = identityStore
        self.transport = transport ?? URLSessionTransport()
    }

    // MARK: Group code

    /// Characters a group code may contain (no 0, O, 1, I, L).
    public static let groupCodeAlphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")

    /// Normalises user input as the contract requires: removes everything but
    /// letters and digits and uppercases the rest.
    public static func normalize(groupCode: String) -> String {
        String(groupCode.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }).uppercased()
    }

    public static func isValid(groupCode: String) -> Bool {
        let code = normalize(groupCode: groupCode)
        return code.count == 8 && code.allSatisfy(groupCodeAlphabet.contains)
    }

    // MARK: Groups

    /// The groups saved on this device, in the order they were added.
    public var savedGroups: [Group] { (try? groupStore.groups()) ?? [] }

    /// The group requests use when no group is passed. Falls back to the first
    /// saved group; `nil` when none is saved.
    public var activeGroup: Group? {
        let groups = savedGroups
        let id = try? groupStore.activeGroupID()
        return groups.first { $0.id == id } ?? groups.first
    }

    public func savedGroup(id: Group.ID) -> Group? {
        savedGroups.first { $0.id == id }
    }

    /// Validates the code against the server (`GET /group`) and saves the group
    /// in the Keychain on success. Adding a group that is already saved updates
    /// it. Call once per entered code, never in a loop: wrong codes count
    /// against a limit of 20 per 10 minutes and IP address.
    /// - Parameter activate: make the group the active one (default).
    @discardableResult
    public func connect(groupCode: String, activate: Bool = true) async throws(MatchMatesError) -> Group {
        let code = Self.normalize(groupCode: groupCode)
        guard Self.isValid(groupCode: code) else { throw .invalidGroupCode }
        let group = try await fetchGroup(code: code)
        do {
            try groupStore.save(group)
            if activate { try groupStore.setActiveGroupID(group.id) }
        } catch {
            throw .client(description: "Could not store the group: \(error)")
        }
        return group
    }

    /// Makes a saved group the active one.
    public func activate(_ group: Group) throws(MatchMatesError) {
        guard savedGroup(id: group.id) != nil else { throw .unknownGroup }
        do { try groupStore.setActiveGroupID(group.id) } catch {
            throw .client(description: "Could not store the active group: \(error)")
        }
    }

    /// Removes a saved group and its "who am I". If it was active, the first
    /// remaining group becomes active. Queued uploads for it fail with `.unknownGroup`.
    public func remove(_ group: Group) {
        let wasActive = activeGroup?.id == group.id
        try? groupStore.delete(groupID: group.id)
        identityStore.setKnownPlayerId(nil, forGroupID: group.id)
        if wasActive { try? groupStore.setActiveGroupID(savedGroups.first?.id) }
    }

    /// Removes every saved group.
    public func removeAllGroups() {
        savedGroups.forEach(remove)
        try? groupStore.setActiveGroupID(nil)
    }

    /// Deletes everything the SDK stored on this device: all group codes and the
    /// active group in the Keychain (also unreadable items and the code of
    /// earlier SDK versions) and every "who am I". Pass the app's queue to also
    /// drop uploads that were not sent yet and delete its file. Use for logout
    /// or "reset app" flows.
    public func wipeAllData(including queue: UploadQueue? = nil) async throws(MatchMatesError) {
        await queue?.wipe()
        identityStore.removeAll()
        do { try groupStore.deleteAll() } catch {
            throw .client(description: "Could not delete the saved groups: \(error)")
        }
    }

    // MARK: Meta

    /// `GET /meta`, without group code. Call at app start.
    public func meta() async throws(MatchMatesError) -> Meta {
        let output = try await call { try await api(code: nil).getMeta() }
        switch output {
        case .ok(let ok): return Meta(try decode { try ok.body.json })
        case .undocumented(let status, _): throw .fromStatus(status)
        }
    }

    /// Compares the app version with `min_client.racketsports`. If an update is
    /// required, show a hint and do not write.
    public func checkCompatibility() async throws(MatchMatesError) -> Compatibility {
        let meta = try await meta()
        if SemanticVersion(configuration.appVersion) < SemanticVersion(meta.minAppVersion) {
            return .updateRequired(minimumVersion: meta.minAppVersion, meta)
        }
        return .supported(meta)
    }

    // MARK: Reads

    /// Reloads a group (default: the active one) and updates the saved copy.
    public func group(_ group: Group? = nil) async throws(MatchMatesError) -> Group {
        try await authorized(group) { code throws(MatchMatesError) in
            let fresh = try await fetchGroup(code: code)
            if savedGroup(id: fresh.id) != nil { try? groupStore.save(fresh) }
            return fresh
        }
    }

    /// Running Spieltage, newest first. Spieltage being set up or completed are not listed.
    public func activeSpieltage(in group: Group? = nil) async throws(MatchMatesError) -> [Spieltag] {
        try await authorized(group) { code throws(MatchMatesError) in
            let output = try await call { try await api(code: code).listSpieltage(query: .init(status: .active)) }
            switch output {
            case .ok(let ok): return try decode { try ok.body.json }.spieltage.map(Spieltag.init)
            case .notFound(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 404)
            case .upgradeRequired(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 426)
            case .tooManyRequests(let r): throw .rateLimited(r)
            case .undocumented(let status, _): throw .fromStatus(status)
            }
        }
    }

    /// The schedule: players, rounds and matches with sets and `base`.
    public func spieltag(id: Spieltag.ID, in group: Group? = nil) async throws(MatchMatesError) -> SpieltagDetail {
        try await authorized(group) { code throws(MatchMatesError) in
            let output = try await call { try await api(code: code).getSpieltag(path: .init(id: id)) }
            switch output {
            case .ok(let ok): return SpieltagDetail(try decode { try ok.body.json })
            case .notFound(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 404)
            case .upgradeRequired(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 426)
            case .tooManyRequests(let r): throw .rateLimited(r)
            case .undocumented(let status, _): throw .fromStatus(status)
            }
        }
    }

    // MARK: Uploads

    /// Uploads a result. Throws `.conflict` / `.lineupChanged` (409), `.locked` (423), …
    @discardableResult
    public func upload(_ result: ResultSubmission, to group: Group? = nil) async throws(MatchMatesError) -> ResultReceipt {
        try result.validate()
        let roster = result.roster
        return try await authorized(group) { code throws(MatchMatesError) in
            let output = try await call {
                try await api(code: code).putResult(path: .init(id: result.matchId), body: .json(result.schema))
            }
            switch output {
            case .ok(let ok):
                let body = try decode { try ok.body.json }
                return ResultReceipt(match: Match(body.match, round: 0, roster: roster), replayed: body.replayed)
            case .conflict(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 409, roster: roster)
            case .notFound(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 404)
            case .contentTooLarge: throw .payloadTooLarge
            case .unprocessableContent(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 422)
            case .code423(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 423)
            case .upgradeRequired(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 426)
            case .tooManyRequests(let r): throw .rateLimited(r)
            case .undocumented(let status, _): throw .fromStatus(status)
            }
        }
    }

    /// Uploads the point protocol. Accepted even when the result is locked; a new
    /// upload for the same match replaces the old one.
    @discardableResult
    public func upload(_ details: DetailsSubmission, to group: Group? = nil) async throws(MatchMatesError) -> DetailsReceipt {
        try details.validate()
        let body: Components.Schemas.DetailsRequest
        do { body = try details.schema(sourceVersion: configuration.sourceVersion) } catch {
            throw .client(description: "Could not encode the protocol: \(error)")
        }
        return try await authorized(group) { code throws(MatchMatesError) in
            let output = try await call {
                try await api(code: code).putDetails(path: .init(id: details.matchId), body: .json(body))
            }
            switch output {
            case .ok(let ok):
                let r = try decode { try ok.body.json }
                return DetailsReceipt(matchId: details.matchId, uploadId: details.uploadId, evaluated: r.evaluated, replayed: r.replayed)
            case .notFound(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 404)
            case .contentTooLarge: throw .payloadTooLarge
            case .unprocessableContent(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 422)
            case .upgradeRequired(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 426)
            case .tooManyRequests(let r): throw .rateLimited(r)
            case .undocumented(let status, _): throw .fromStatus(status)
            }
        }
    }

    // MARK: Who am I

    public func knownPlayerId(for group: Group) -> String? {
        identityStore.knownPlayerId(forGroupID: group.id)
    }

    public func setMe(_ player: Player?, in group: Group) {
        identityStore.setKnownPlayerId(player?.knownPlayerId, forGroupID: group.id)
    }

    // MARK: Internals

    private func fetchGroup(code: String) async throws(MatchMatesError) -> Group {
        let output = try await call { try await api(code: code).getGroup() }
        switch output {
        case .ok(let ok): return Group(try decode { try ok.body.json })
        case .notFound(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 404)
        case .upgradeRequired(let r): throw MatchMatesError(error: try decode { try r.body.json }, status: 426)
        case .tooManyRequests(let r): throw .rateLimited(r)
        case .undocumented(let status, _): throw .fromStatus(status)
        }
    }

    /// Runs a request with the code of `group` (default: the active group). On
    /// 404 `group_not_found` the saved group is removed, as the contract requires.
    private func authorized<T>(
        _ group: Group?, _ body: (String) async throws(MatchMatesError) -> T
    ) async throws(MatchMatesError) -> T {
        guard let target = group ?? activeGroup, !target.code.isEmpty else { throw .missingGroupCode }
        do {
            return try await body(target.code)
        } catch .groupNotFound(let message) {
            if savedGroup(id: target.id) != nil { remove(target) }
            throw .groupNotFound(message: message)
        }
    }

    private func api(code: String?) -> Client {
        Client(
            serverURL: configuration.serverURL,
            transport: transport,
            // Logging runs first, so it sees the request before the group code is added.
            middlewares: [
                LoggingMiddleware(configuration: configuration),
                HeadersMiddleware(configuration: configuration, groupCode: code),
            ]
        )
    }

    private func call<T>(_ body: () async throws -> T) async throws(MatchMatesError) -> T {
        do {
            return try await body()
        } catch {
            throw Self.map(error)
        }
    }

    private func decode<T>(_ body: () throws -> T) throws(MatchMatesError) -> T {
        do { return try body() } catch { throw .client(description: "Unexpected response body: \(error)") }
    }

    static func map(_ error: any Error) -> MatchMatesError {
        if let error = error as? MatchMatesError { return error }
        if let error = error as? ClientError { return map(error.underlyingError) }
        if let error = error as? URLError {
            return .network(code: error.errorCode, description: error.localizedDescription)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return .network(code: nsError.code, description: nsError.localizedDescription)
        }
        return .client(description: String(describing: error))
    }
}
