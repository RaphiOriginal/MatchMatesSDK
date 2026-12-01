import Foundation

/// A result ready for `PUT /matches/{id}/result`.
public struct ResultSubmission: Hashable, Sendable, Codable, Identifiable {
    /// Idempotency key (UUID v4) generated once per upload, the same on every retry.
    public var uploadId: UUID
    public var matchId: Match.ID
    /// `Match.base` as loaded.
    public var base: String
    /// The players as loaded; their ids are sent as `team1`/`team2` (→ 409 `lineup_changed`).
    public var team1: [Player]
    public var team2: [Player]
    public var sets: [SetScore]
    public var createdAt: Date

    public var id: UUID { uploadId }

    public init(match: Match, sets: [SetScore], uploadId: UUID = UUID(), createdAt: Date = .now) {
        self.uploadId = uploadId
        self.matchId = match.id
        self.base = match.base
        self.team1 = match.team1
        self.team2 = match.team2
        self.sets = sets
        self.createdAt = createdAt
    }

    /// Sets sent to the server: 0:0 sets are dropped.
    public var uploadedSets: [SetScore] { sets.filter { $0.team1 + $0.team2 > 0 } }

    /// Keeps the recorded sets but targets the current state ("keep mine" after a 409 `conflict`).
    public func rebased(on current: Match) -> ResultSubmission {
        var copy = self
        copy.uploadId = UUID()
        copy.base = current.base
        return copy
    }

    /// Local check mirroring the server's 422 rules.
    public func validate() throws(MatchMatesError) {
        guard (1...3).contains(uploadedSets.count) else {
            throw .validationFailed(field: "sets", message: "A result has 1 to 3 sets with at least one game.")
        }
        guard sets.allSatisfy({ SetScore.gamesRange.contains($0.team1) && SetScore.gamesRange.contains($0.team2) }) else {
            throw .validationFailed(field: "sets", message: "Games must be between 0 and 15.")
        }
        guard team1.count == 2, team2.count == 2 else {
            throw .validationFailed(field: "team1", message: "Each team has two players.")
        }
    }

    /// Players known to the submission, used to resolve ids in responses.
    var roster: [Player.ID: Player] {
        Dictionary((team1 + team2).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }
}

/// A point protocol ready for `PUT /matches/{id}/details`.
public struct DetailsSubmission: Hashable, Sendable, Codable, Identifiable {
    public var uploadId: UUID
    public var matchId: Match.ID
    public var detailProtocol: DetailProtocol
    public var createdAt: Date

    public var id: UUID { uploadId }

    public init(matchId: Match.ID, detailProtocol: DetailProtocol, uploadId: UUID = UUID(), createdAt: Date = .now) {
        self.uploadId = uploadId
        self.matchId = matchId
        self.detailProtocol = detailProtocol
        self.createdAt = createdAt
    }

    /// Checks the 2000-point and 256 KB limits.
    public func validate() throws(MatchMatesError) {
        guard detailProtocol.points.count <= DetailProtocol.maximumPoints else {
            throw .validationFailed(field: "protocol.points", message: "At most \(DetailProtocol.maximumPoints) points.")
        }
        let size = (try? DetailProtocol.wireEncoder.encode(detailProtocol).count) ?? 0
        if size > DetailProtocol.maximumUploadBytes { throw .payloadTooLarge }
    }
}

/// Answer to a result upload.
public struct ResultReceipt: Hashable, Sendable {
    /// The match as now stored.
    public var match: Match
    /// `true` = this `upload_id` had already been processed. Still a success.
    public var replayed: Bool
}

/// Answer to a details upload.
public struct DetailsReceipt: Hashable, Sendable {
    public var matchId: Match.ID
    public var uploadId: UUID
    /// `false` = stored, but the server does not evaluate this format yet. Still a success.
    public var evaluated: Bool
    public var replayed: Bool
}

extension MatchRecorder {
    /// Result with finished games only.
    public func makeResultSubmission() -> ResultSubmission {
        ResultSubmission(match: match, sets: resultSets)
    }

    public func makeDetailsSubmission() -> DetailsSubmission {
        DetailsSubmission(matchId: match.id, detailProtocol: makeProtocol())
    }
}
