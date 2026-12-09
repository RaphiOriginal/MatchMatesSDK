import Foundation
import OpenAPIRuntime
internal import MatchMatesAPI

// Generated (wire) types → public SDK types and back.

typealias Schemas = Components.Schemas

/// Resolves player ids of the wire format to players.
typealias Roster = [Player.ID: Player]

extension Meta {
    init(_ s: Schemas.Meta) {
        self.init(
            apiVersion: s.apiVersion.rawValue, minAppVersion: s.minClient.racketsports,
            features: Set(s.features), detailFormatVersions: s.detailFormatVersions
        )
    }
}

extension Group {
    init(_ s: Schemas.Group) {
        self.init(code: s.code, name: s.name, sport: Sport(rawValue: s.sport), resultFormat: ResultFormat(rawValue: s.resultFormat))
    }
}

extension Spieltag {
    init(_ s: Schemas.Spieltag) {
        self.init(
            id: s.id, date: s.date, startTime: s.startTime, location: s.location,
            status: SpieltagStatus(rawValue: s.status), sport: Sport(rawValue: s.sport),
            resultFormat: ResultFormat(rawValue: s.resultFormat), numCourts: s.numCourts,
            roundCount: s.roundCount, isTournament: s.isTournament, countsForElo: s.countsForElo
        )
    }
}

extension SpieltagDetail {
    init(_ s: Schemas.SpieltagDetail) {
        let players = s.players.map(Player.init)
        let roster = Roster(players.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.init(
            spieltag: Spieltag(s.spieltag),
            players: players,
            rounds: s.rounds.map { round in
                Round(
                    phase: round.phase, number: round.number, scoring: RoundScoring(rawValue: round.scoring),
                    sittingOut: round.sittingOut.map { roster.player($0) },
                    matches: round.matches.map { Match($0, round: round.number, roster: roster) }
                )
            }
        )
    }
}

extension Roster {
    /// Unknown ids (e.g. after a lineup change) become a placeholder player.
    func player(_ id: Player.ID) -> Player {
        self[id] ?? Player(id: id, name: "Unknown player")
    }
}

extension Match {
    init(_ s: Schemas.Match, round: Int, roster: Roster) {
        self.init(
            id: s.id, round: round, court: s.court,
            team1: s.team1.map { roster.player($0) }, team2: s.team2.map { roster.player($0) },
            sets: s.sets.map(SetScore.init), base: s.base, isCompleted: s.isCompleted,
            editable: s.editable, hasDetails: s.hasDetails
        )
    }
}

extension Player {
    init(_ s: Schemas.Player) {
        self.init(id: s.id, name: s.name, knownPlayerId: s.knownPlayerId)
    }
}

extension SetScore {
    init(_ s: Schemas.Set) { self.init(team1: s.team1Games, team2: s.team2Games) }
    var schema: Schemas.Set { .init(team1Games: team1, team2Games: team2) }
}

extension ResultSubmission {
    var schema: Schemas.ResultRequest {
        .init(
            uploadId: uploadId.uuidString.lowercased(), base: base,
            team1: team1.map(\.id), team2: team2.map(\.id), sets: uploadedSets.map(\.schema)
        )
    }
}

extension DetailProtocol {
    var schema: Schemas.ProtocolV1 {
        .init(
            startedAt: startedAt,
            scoring: .init(
                deuce: scoring.deuce.rawValue, tiebreakAt: scoring.tiebreakAt,
                bestOf: scoring.bestOf, finalSet: scoring.finalSet?.rawValue
            ),
            players: .init(t1p1: players.t1p1, t1p2: players.t1p2, t2p1: players.t2p1, t2p2: players.t2p2),
            points: points.map {
                .init(
                    t: $0.t, wonBy: .init(rawValue: $0.wonBy.rawValue)!, set: $0.set,
                    servingTeam: .init(rawValue: $0.servingTeam.rawValue)!,
                    server: .init(rawValue: $0.server.rawValue)!,
                    breakPoint: $0.breakPoint, tiebreak: $0.tiebreak, endsGame: $0.endsGame
                )
            }
        )
    }
}

extension DetailsSubmission {
    func schema(sourceVersion: String) throws -> Schemas.DetailsRequest {
        // `protocol` is a free-form object in the contract; format 1 is built from `ProtocolV1`.
        let data = try Self.withRequiredNulls(DetailProtocol.wireEncoder.encode(detailProtocol.schema))
        let container = try JSONDecoder().decode(OpenAPIObjectContainer.self, from: data)
        return .init(
            uploadId: uploadId.uuidString.lowercased(),
            formatVersion: detailProtocol.formatVersion,
            sourceVersion: String(sourceVersion.prefix(32)),
            _protocol: container
        )
    }

    /// `scoring.tiebreak_at` is required but may be `null` (no tie-break). The generated types leave a `nil`
    /// out of the JSON, which the server refuses with 422, so it is written as `null` here.
    static func withRequiredNulls(_ data: Data) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              var scoring = object["scoring"] as? [String: Any],
              scoring["tiebreak_at"] == nil
        else { return data }
        scoring["tiebreak_at"] = NSNull()
        object["scoring"] = scoring
        return try JSONSerialization.data(withJSONObject: object)
    }
}

// MARK: - Errors

extension MatchMatesError {
    init(error s: Schemas._Error, status: Int, roster: Roster = [:]) {
        let current = s.current.map { Match($0, round: 0, roster: roster) }
        switch s.code {
        case "group_not_found": self = .groupNotFound(message: s.error)
        case "not_found": self = .notFound(message: s.error)
        case "conflict": self = .conflict(current: current, message: s.error)
        case "lineup_changed": self = .lineupChanged(current: current, message: s.error)
        case "payload_too_large": self = .payloadTooLarge
        case "invalid_request": self = .validationFailed(field: s.field, message: s.error)
        case "locked": self = .locked(reason: LockReason(rawValue: s.reason ?? ""), message: s.error)
        case "client_outdated": self = .upgradeRequired(minimumVersion: s.minVersion, message: s.error)
        case "rate_limited": self = .rateLimited(retryAfter: s.retryAfter)
        default: self = .fromStatus(status, message: s.error, current: current)
        }
    }

    /// The generic error for a status code (unknown `code` or no body).
    static func fromStatus(_ status: Int, message: String = "", current: Match? = nil) -> MatchMatesError {
        switch status {
        case 500...: .server(statusCode: status)
        case 404: .notFound(message: message)
        case 409: .conflict(current: current, message: message)
        case 413: .payloadTooLarge
        case 422: .validationFailed(field: nil, message: message)
        case 423: .locked(reason: .unknown(""), message: message)
        case 426: .upgradeRequired(minimumVersion: nil, message: message)
        case 429: .rateLimited(retryAfter: nil)
        default: .unexpectedStatus(status)
        }
    }

    static func rateLimited(_ response: Components.Responses.RateLimited) -> MatchMatesError {
        let body = try? response.body.json
        return .rateLimited(retryAfter: response.headers.retryAfter ?? body?.retryAfter)
    }
}
