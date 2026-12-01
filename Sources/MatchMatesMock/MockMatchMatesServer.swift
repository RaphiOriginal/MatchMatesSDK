import Foundation
import HTTPTypes
public import OpenAPIRuntime
import MatchMatesSDK
internal import MatchMatesAPI

/// In-process MatchMates server implementing the v1 contract, for development,
/// tests and the demo app. Lets you trigger the edge cases of the contract:
/// another result stored meanwhile (409 `conflict`), lineup changes
/// (409 `lineup_changed`), locked results (423), outdated apps (426),
/// rate limits (429) and being offline.
public final class MockMatchMatesServer: @unchecked Sendable {
    /// "Padel Donnerstag": a regular Spieltag and a tournament.
    public static let demoGroupCode = "MATCH234"
    /// "Padel Liga Bern": a second group with one Spieltag, to try switching groups.
    public static let secondDemoGroupCode = "SMASH567"
    public static let demoGroupCodes = [demoGroupCode, secondDemoGroupCode]
    /// The regular Spieltag (4 rounds, 2 courts, one player sitting out).
    public static let activeSpieltagID = MockData.activeSpieltagID
    /// A tournament (2 preliminary rounds scored by points, 1 final round).
    public static let tournamentSpieltagID = MockData.tournamentSpieltagID

    public struct LogEntry: Hashable, Sendable, Identifiable {
        public let id = UUID()
        public let date: Date
        public let method: String
        public let path: String
        public let status: Int
        public let userAgent: String?
        public let sentGroupCode: Bool
    }

    fileprivate struct State {
        /// code → group
        var groups: [String: Components.Schemas.Group] = [
            MockMatchMatesServer.demoGroupCode: .init(code: MockMatchMatesServer.demoGroupCode, name: "Padel Donnerstag", sport: "padel", resultFormat: "sets_games"),
            MockMatchMatesServer.secondDemoGroupCode: .init(code: MockMatchMatesServer.secondDemoGroupCode, name: "Padel Liga Bern", sport: "padel", resultFormat: "sets_games"),
        ]
        var meta = Components.Schemas.Meta(
            apiVersion: ._1, minClient: .init(racketsports: "1.0.0"),
            features: ["result", "details"], detailFormatVersions: [1]
        )
        var spieltage: [Components.Schemas.SpieltagDetail] = MockData.spieltage() + MockData.secondGroupSpieltage()
        /// Spieltag id → code of the group it belongs to.
        var owner: [String: String] = Dictionary(
            MockData.spieltage().map { ($0.spieltag.id, MockMatchMatesServer.demoGroupCode) }
                + MockData.secondGroupSpieltage().map { ($0.spieltag.id, MockMatchMatesServer.secondDemoGroupCode) },
            uniquingKeysWith: { a, _ in a }
        )
        /// upload_id → stored match, for idempotent replays.
        var resultUploads: [String: Components.Schemas.Match] = [:]
        var details: [String: Components.Schemas.DetailsRequest] = [:]
        var detailUploadIDs: Set<String> = []
        var isOffline = false
        var latency: Duration = .milliseconds(250)
        var rateLimitNextRequests = 0
        var log: [LogEntry] = []
    }

    private let lock = NSLock()
    private var state = State()

    public init() {}

    /// Pass to `MatchMatesClient(configuration:transport:)`.
    public var transport: any ClientTransport { MockTransport(server: self) }

    // MARK: Scenario controls

    public var isOffline: Bool {
        get { lock.withLock { state.isOffline } }
        set { lock.withLock { state.isOffline = newValue } }
    }

    public var latency: Duration {
        get { lock.withLock { state.latency } }
        set { lock.withLock { state.latency = newValue } }
    }

    /// `min_client.racketsports`
    public var minAppVersion: String {
        get { lock.withLock { state.meta.minClient.racketsports } }
        set { lock.withLock { state.meta.minClient.racketsports = newValue } }
    }

    public var requestLog: [LogEntry] { lock.withLock { state.log } }

    /// The next `count` requests answer 429 with `Retry-After: 5`.
    public func rateLimitNext(_ count: Int = 1) {
        lock.withLock { state.rateLimitNextRequests = count }
    }

    /// Somebody stores another result for the match on the web (changes `base`).
    public func simulateWebResult(matchID: String, sets: [SetScore] = [SetScore(team1: 6, team2: 2)]) {
        lock.withLock {
            mutateMatch(matchID) { match in
                match.sets = sets.map(\.wire)
                match.base = MockData.baseKey(match.sets)
                match.isCompleted = true
            }
        }
    }

    /// The schedule is recalculated: one player of team 2 is replaced, sets cleared.
    public func simulateLineupChange(matchID: String) {
        lock.withLock {
            guard let (si, _, _) = locate(matchID) else { return }
            if !state.spieltage[si].players.contains(where: { $0.id == MockData.substitute.id }) {
                state.spieltage[si].players.append(MockData.substitute)
            }
            mutateMatch(matchID) { match in
                match.team2[1] = MockData.substitute.id
                match.sets = []
                match.base = ""
                match.isCompleted = false
            }
        }
    }

    /// Completing a Spieltag locks all its results (423 `spieltag_completed`).
    /// Completed Spieltage are no longer listed.
    public func setStatus(_ status: SpieltagStatus, spieltagID: String) {
        lock.withLock {
            guard let i = state.spieltage.firstIndex(where: { $0.spieltag.id == spieltagID }) else { return }
            state.spieltage[i].spieltag.status = status.rawValue
            let editable = status != .completed
            for r in state.spieltage[i].rounds.indices {
                for m in state.spieltage[i].rounds[r].matches.indices {
                    state.spieltage[i].rounds[r].matches[m].editable = editable
                }
            }
        }
    }

    /// Locks the results of the preliminary round of a tournament (423 `prelim_closed`).
    public func closePreliminaryRound(spieltagID: String) {
        lock.withLock {
            guard let i = state.spieltage.firstIndex(where: { $0.spieltag.id == spieltagID }) else { return }
            for r in state.spieltage[i].rounds.indices where state.spieltage[i].rounds[r].phase == 1 {
                for m in state.spieltage[i].rounds[r].matches.indices {
                    state.spieltage[i].rounds[r].matches[m].editable = false
                }
            }
        }
    }

    /// A match of the mock schedule, for pickers in developer tools.
    public struct MatchRef: Hashable, Sendable, Identifiable {
        public let id: String
        public let label: String
    }

    /// All matches of the listed (active) Spieltage.
    public func matchRefs() -> [MatchRef] {
        lock.withLock {
            state.spieltage.filter { $0.spieltag.status == "active" }.flatMap { detail in
                let names = Dictionary(detail.players.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
                return detail.rounds.flatMap { round in
                    round.matches.map { match in
                        let teams = [match.team1, match.team2].map { $0.map { names[$0] ?? "?" }.joined(separator: "/") }
                        return MatchRef(
                            id: match.id,
                            label: "\(state.groups[state.owner[detail.spieltag.id] ?? ""]?.name ?? "?") · \(detail.spieltag.location ?? detail.spieltag.date) R\(round.number) C\(match.court): \(teams.joined(separator: " vs "))"
                        )
                    }
                }
            }
        }
    }

    /// The stored point protocol of a match, as JSON.
    public func storedDetailsJSON(matchID: String) -> String? {
        lock.withLock {
            guard let upload = state.details[matchID] else { return nil }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return (try? encoder.encode(upload)).flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    /// The group is deleted on the web: its code now answers 404 `group_not_found`.
    public func deleteGroup(code: String) {
        lock.withLock { _ = state.groups.removeValue(forKey: MatchMatesClient.normalize(groupCode: code)) }
    }

    public func reset() {
        lock.withLock { state = State() }
    }

    // MARK: Request handling

    func handle(_ request: HTTPRequest, body: HTTPBody?, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        let (offline, latency) = lock.withLock { (state.isOffline, state.latency) }
        try await Task.sleep(for: latency)
        if offline { throw URLError(.notConnectedToInternet) }

        let data: Data? = if let body { try await Data(collecting: body, upTo: 2 * 1024 * 1024) } else { nil }
        let (status, json, headers) = lock.withLock { route(request, data: data, operationID: operationID) }

        lock.withLock {
            state.log.insert(LogEntry(
                date: .now, method: request.method.rawValue, path: request.path ?? "", status: status,
                userAgent: request.headerFields[.userAgent],
                sentGroupCode: request.headerFields[Self.groupCodeField] != nil
            ), at: 0)
            if state.log.count > 100 { state.log.removeLast() }
        }

        var fields = HTTPFields()
        fields[.contentType] = "application/json"
        fields[.cacheControl] = "no-store"
        for (name, value) in headers { fields[HTTPField.Name(name)!] = value }
        return (HTTPResponse(status: .init(code: status), headerFields: fields), HTTPBody(json))
    }

    private static let groupCodeField = HTTPField.Name("X-Group-Code")!
    private typealias Reply = (Int, Data, [String: String])

    // Must be called with the lock held.
    private func route(_ request: HTTPRequest, data: Data?, operationID: String) -> Reply {
        if state.rateLimitNextRequests > 0 {
            state.rateLimitNextRequests -= 1
            return error(429, "rate_limited", "Zu viele Anfragen.", headers: ["Retry-After": "5"], retryAfter: 5)
        }
        if operationID == "getMeta" { return ok(state.meta) }

        guard let code = request.headerFields[Self.groupCodeField].map(MatchMatesClient.normalize(groupCode:)),
              let group = state.groups[code] else {
            return error(404, "group_not_found", "Gruppe nicht gefunden.")
        }
        if let ua = request.headerFields[.userAgent], let version = Self.version(fromUserAgent: ua),
           SemanticVersion(version) < SemanticVersion(state.meta.minClient.racketsports) {
            return error(426, "client_outdated", "Bitte aktualisiere die App.", minVersion: state.meta.minClient.racketsports)
        }

        let (path, query) = Self.split(request.path ?? "")
        let segments = path.split(separator: "/").map(String.init)

        switch operationID {
        case "getGroup":
            return ok(group)
        case "listSpieltage":
            let status = query["status"] ?? ""
            let list = state.spieltage.map(\.spieltag)
                .filter { $0.status == status && state.owner[$0.id] == code }
                .sorted { $0.date > $1.date }
            return ok(Components.Schemas.SpieltagList(spieltage: list))
        case "getSpieltag":
            guard let id = segments.last, state.owner[id] == code,
                  let detail = state.spieltage.first(where: { $0.spieltag.id == id }) else {
                return error(404, "not_found", "Spieltag nicht gefunden.")
            }
            return ok(detail)
        case "putResult":
            return putResult(matchID: segments[segments.count - 2], code: code, data: data)
        case "putDetails":
            return putDetails(matchID: segments[segments.count - 2], code: code, data: data)
        default:
            return error(405, "method_not_allowed", "Unbekannter Endpunkt.")
        }
    }

    private func putResult(matchID: String, code: String, data: Data?) -> Reply {
        guard let data else { return error(422, "invalid_request", "Body fehlt.") }
        if data.count > 256 * 1024 { return error(413, "payload_too_large", "Höchstens 256 KB.") }
        guard let upload = try? JSONDecoder().decode(Components.Schemas.ResultRequest.self, from: data) else {
            return error(422, "invalid_request", "Ungültiger Body.")
        }
        if let previous = state.resultUploads[upload.uploadId] {
            return ok(Components.Schemas.ResultResponse(match: previous, replayed: true))
        }
        guard let (si, ri, mi) = locate(matchID, code: code) else { return error(404, "not_found", "Partie nicht gefunden.") }
        let spieltag = state.spieltage[si]
        let round = spieltag.rounds[ri]
        let match = round.matches[mi]

        let sets = upload.sets.filter { $0.team1Games + $0.team2Games > 0 }
        guard (1...3).contains(sets.count),
              sets.allSatisfy({ (0...15).contains($0.team1Games) && (0...15).contains($0.team2Games) }) else {
            return error(422, "invalid_request", "1 bis 3 Sätze mit 0 bis 15 Games.", field: "sets")
        }
        if !match.editable {
            let reason = spieltag.spieltag.status == "completed" ? "spieltag_completed" : "prelim_closed"
            return error(423, "locked", "Das Resultat ist gesperrt.", reason: reason)
        }
        if upload.team1 != match.team1 || upload.team2 != match.team2 {
            return error(409, "lineup_changed", "Die Besetzung der Partie hat sich geändert.", current: match)
        }
        if upload.base != match.base {
            return error(409, "conflict", "Inzwischen wurde ein anderes Resultat gespeichert.", current: match)
        }
        var updated = match
        updated.sets = sets
        updated.base = MockData.baseKey(sets)
        updated.isCompleted = Self.isCompleted(sets, scoring: round.scoring)
        state.spieltage[si].rounds[ri].matches[mi] = updated
        state.resultUploads[upload.uploadId] = updated
        return ok(Components.Schemas.ResultResponse(match: updated, replayed: false))
    }

    private func putDetails(matchID: String, code: String, data: Data?) -> Reply {
        guard let data else { return error(422, "invalid_request", "Body fehlt.") }
        if data.count > 256 * 1024 { return error(413, "payload_too_large", "Höchstens 256 KB.") }
        guard let upload = try? JSONDecoder().decode(Components.Schemas.DetailsRequest.self, from: data) else {
            return error(422, "invalid_request", "Ungültiges Protokoll.")
        }
        guard let (si, ri, mi) = locate(matchID, code: code) else { return error(404, "not_found", "Partie nicht gefunden.") }
        let evaluated = state.meta.detailFormatVersions.contains(upload.formatVersion)
        if state.detailUploadIDs.contains(upload.uploadId) {
            return ok(Components.Schemas.DetailsResponse(stored: true, evaluated: evaluated, replayed: true))
        }
        if upload.formatVersion == 1 {
            let match = state.spieltage[si].rounds[ri].matches[mi]
            guard let protocolData = try? JSONEncoder().encode(upload._protocol),
                  let v1 = try? Self.decoder.decode(Components.Schemas.ProtocolV1.self, from: protocolData) else {
                return error(422, "invalid_request", "Protokoll im Format 1 ungültig.", field: "protocol")
            }
            let allowed = Set(match.team1 + match.team2)
            let sent = [v1.players.t1p1, v1.players.t1p2, v1.players.t2p1, v1.players.t2p2]
            guard sent.allSatisfy(allowed.contains) else {
                return error(422, "invalid_request", "Spieler gehören nicht zur Partie.", field: "protocol.players")
            }
            guard v1.points.count <= 2000 else {
                return error(422, "invalid_request", "Höchstens 2000 Punkte.", field: "protocol.points")
            }
        }
        // One protocol per match; a later upload replaces the earlier one. Accepted even when locked.
        state.details[matchID] = upload
        state.detailUploadIDs.insert(upload.uploadId)
        state.spieltage[si].rounds[ri].matches[mi].hasDetails = true
        return ok(Components.Schemas.DetailsResponse(stored: true, evaluated: evaluated, replayed: false))
    }

    // MARK: Helpers (lock held)

    private static func isCompleted(_ sets: [Components.Schemas.Set], scoring: String) -> Bool {
        if scoring == "points" { return true }
        let won1 = sets.filter { $0.team1Games > $0.team2Games }.count
        let won2 = sets.filter { $0.team2Games > $0.team1Games }.count
        return won1 != won2
    }

    /// With `code`, only matches of that group are found.
    private func locate(_ matchID: String, code: String? = nil) -> (Int, Int, Int)? {
        for (si, s) in state.spieltage.enumerated() where code == nil || state.owner[s.spieltag.id] == code {
            for (ri, r) in s.rounds.enumerated() {
                if let mi = r.matches.firstIndex(where: { $0.id == matchID }) { return (si, ri, mi) }
            }
        }
        return nil
    }

    private func mutateMatch(_ matchID: String, _ change: (inout Components.Schemas.Match) -> Void) {
        guard let (si, ri, mi) = locate(matchID) else { return }
        change(&state.spieltage[si].rounds[ri].matches[mi])
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func ok(_ value: some Encodable) -> Reply {
        (200, (try? Self.encoder.encode(value)) ?? Data(), [:])
    }

    private func error(
        _ status: Int, _ code: String, _ message: String, headers: [String: String] = [:],
        field: String? = nil, current: Components.Schemas.Match? = nil, reason: String? = nil,
        minVersion: String? = nil, retryAfter: Int? = nil
    ) -> Reply {
        let body = Components.Schemas._Error(
            error: message, code: code, field: field, current: current,
            reason: reason, minVersion: minVersion, retryAfter: retryAfter
        )
        return (status, (try? Self.encoder.encode(body)) ?? Data(), headers)
    }

    private static func split(_ path: String) -> (String, [String: String]) {
        let parts = path.split(separator: "?", maxSplits: 1).map(String.init)
        let items = URLComponents(string: "?" + (parts.count > 1 ? parts[1] : ""))?.queryItems ?? []
        return (parts.first ?? "", Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 }))
    }

    /// `RacketSports/1.4.2 (87)` → `1.4.2`
    static func version(fromUserAgent ua: String) -> String? {
        ua.split(separator: "/", maxSplits: 1).dropFirst().first?.split(separator: " ").first.map(String.init)
    }
}

private extension SetScore {
    var wire: Components.Schemas.Set { .init(team1Games: team1, team2Games: team2) }
}

struct MockTransport: ClientTransport {
    let server: MockMatchMatesServer

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        try await server.handle(request, body: body, operationID: operationID)
    }
}
