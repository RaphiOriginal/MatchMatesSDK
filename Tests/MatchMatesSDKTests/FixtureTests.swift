import Foundation
import Testing
import HTTPTypes
import OpenAPIRuntime
@testable import MatchMatesSDK

// Tests against the shared contract fixtures (`externalValue` in openapi.yaml).
// MatchMates tests against the same files, so a field change turns a test red
// on both sides. Refresh them with `Scripts/fetch-fixtures.sh`.

private func fixtureData(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"),
                           "missing fixture \(name).json – run Scripts/fetch-fixtures.sh")
    return try Data(contentsOf: url)
}

private func fixtureObject(_ name: String) throws -> NSDictionary {
    try #require(try JSONSerialization.jsonObject(with: fixtureData(name)) as? NSDictionary)
}

/// Answers every request with one fixture and records the request body.
private final class FixtureTransport: ClientTransport, @unchecked Sendable {
    let status: Int
    let body: Data
    private let lock = NSLock()
    private var _sent: Data?
    var sent: Data? { lock.withLock { _sent } }

    init(_ name: String, status: Int = 200) throws {
        self.status = status
        self.body = try fixtureData(name)
    }

    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        if let body {
            let data = try await Data(collecting: body, upTo: 1024 * 1024)
            lock.withLock { _sent = data }
        }
        return (HTTPResponse(status: .init(code: status), headerFields: [.contentType: "application/json"]), HTTPBody(self.body))
    }
}

private let fixtureGroup = Group(code: "K7M3QX9P", name: "Padel Donnerstag", sport: .padel, resultFormat: .setsGames)

private func client(_ transport: FixtureTransport, store: InMemoryGroupStore? = nil) -> MatchMatesClient {
    MatchMatesClient(
        configuration: MatchMatesConfiguration(appVersion: "1.4.0", appBuild: "212"),
        groupStore: store ?? InMemoryGroupStore(groups: [fixtureGroup]),
        identityStore: PlayerIdentityStore(suiteName: "fixtures-\(UUID())"),
        transport: transport
    )
}

/// The match of `result-request.json` / `result-response.json`.
private let fixtureMatch = Match(
    id: "1ae44db2-4c72-5de7-b11d-d7c580beb308", court: 2,
    team1: [Player(id: "85452bb2-6ffe-5908-9872-535ffdd33508", name: "A"), Player(id: "b8ad2e01-0162-562a-9c04-8c84f2869bb7", name: "B")],
    team2: [Player(id: "c1de7e27-c082-5164-9917-222e04aab82d", name: "C"), Player(id: "7648e514-b167-5c69-97f4-129bee688380", name: "D")]
)

@Suite("Contract fixtures: responses")
struct FixtureResponseTests {
    @Test func meta() async throws {
        let meta = try await client(FixtureTransport("meta")).meta()
        #expect(meta.apiVersion == 1)
        #expect(meta.minAppVersion == "1.0.0")
        #expect(meta.supportsResults && meta.supportsDetails)
        #expect(meta.detailFormatVersions == [1])
    }

    @Test func group() async throws {
        let group = try await client(FixtureTransport("group")).group()
        #expect(group == fixtureGroup)
        #expect(group.canRecord)
    }

    @Test func spieltageList() async throws {
        let list = try await client(FixtureTransport("spieltage-list")).activeSpieltage()
        #expect(list.count == 2)
        #expect(list.map(\.isTournament) == [true, false])
        #expect(list[0].location == nil)
        #expect(list[1].location == "Padel Arena Zürich")
        #expect(list.allSatisfy { $0.status == .active && $0.sport == .padel && $0.resultFormat == .setsGames })
    }

    @Test func emptyAndFutureFields() async throws {
        #expect(try await client(FixtureTransport("spieltage-list-empty")).activeSpieltage().isEmpty)
        let future = try await client(FixtureTransport("spieltage-list-future-fields")).activeSpieltage()
        #expect(future.map(\.id) == ["b68d1ba1-fea0-521c-80c3-72a6bd1cf1d1"])
    }

    @Test func spieltagDetail() async throws {
        let detail = try await client(FixtureTransport("spieltag-detail")).spieltag(id: "b68d1ba1-fea0-521c-80c3-72a6bd1cf1d1")
        #expect(detail.players.count == 9)
        #expect(detail.rounds.map(\.number) == [1, 2, 3])
        #expect(detail.rounds.allSatisfy { $0.sittingOut.count == 1 && $0.matches.count == 2 })
        // Every referenced player id resolves to a player of the Spieltag.
        let all = detail.matches.flatMap { $0.team1 + $0.team2 } + detail.rounds.flatMap(\.sittingOut)
        #expect(all.allSatisfy { $0.name != "Unknown player" })
        let first = detail.rounds[0].matches[0]
        #expect(first.team1.first?.name == "Lena")
        #expect(first.sets == [SetScore(team1: 6, team2: 4), SetScore(team1: 3, team2: 6), SetScore(team1: 7, team2: 5)])
        #expect(first.base == "6:4|3:6|7:5")
        #expect(first.isCompleted && first.hasDetails)
        #expect(detail.player(id: "ea1640a5-8d70-5432-bab1-3807bce4b279")?.knownPlayerId == "740f1e9e-60fd-5e16-84e5-b62f49eebe9d")
    }

    @Test func tournament() async throws {
        let detail = try await client(FixtureTransport("spieltag-detail-tournament")).spieltag(id: "96058ffd-8f5c-5382-b2ab-44e8ef43599b")
        #expect(detail.spieltag.isTournament && !detail.spieltag.countsForElo)
        #expect(detail.rounds.map(\.phase) == [1, 1, 2])
        #expect(detail.rounds.map(\.scoring) == [.wins, .wins, .points])
        #expect(detail.rounds[0].matches.allSatisfy { !$0.editable }, "preliminary round is closed")
        #expect(detail.rounds[2].matches.map(\.base) == ["5:5", ""])
        #expect(detail.rounds[2].isFinalRound)
    }
}

@Suite("Contract fixtures: uploads")
struct FixtureUploadTests {
    @Test func resultRequestMatchesFixture() async throws {
        let transport = try FixtureTransport("result-response")
        let submission = ResultSubmission(
            match: fixtureMatch,
            sets: [SetScore(team1: 6, team2: 4), SetScore(team1: 6, team2: 7), SetScore(team1: 10, team2: 8)],
            uploadId: try #require(UUID(uuidString: "6b404298-4f52-5299-9a97-67689c4e1e59"))
        )
        let receipt = try await client(transport).upload(submission)

        let sentData = try #require(transport.sent)
        let sent = try #require(try JSONSerialization.jsonObject(with: sentData) as? NSDictionary)
        #expect(sent == (try fixtureObject("result-request")))
        #expect(receipt.match.base == "6:4|6:7|10:8")
        #expect(receipt.match.team1.map(\.name) == ["A", "B"])
        #expect(!receipt.replayed)
    }

    @Test func replayedResult() async throws {
        let submission = ResultSubmission(match: fixtureMatch, sets: [SetScore(team1: 6, team2: 4)])
        #expect(try await client(FixtureTransport("result-response-replayed")).upload(submission).replayed)
    }

    @Test func detailsRequestMatchesFixture() async throws {
        let request = try fixtureObject("details-request")
        let protocolData = try JSONSerialization.data(withJSONObject: try #require(request["protocol"]))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let detailProtocol = try decoder.decode(DetailProtocol.self, from: protocolData)

        let transport = try FixtureTransport("details-response")
        let details = DetailsSubmission(
            matchId: fixtureMatch.id, detailProtocol: detailProtocol,
            uploadId: try #require(UUID(uuidString: "855c4c45-8e4e-59ca-b78c-a2242568974d"))
        )
        let receipt = try await client(transport).upload(details)
        #expect(receipt.evaluated && !receipt.replayed)

        let sentData = try #require(transport.sent)
        let sent = try #require(try JSONSerialization.jsonObject(with: sentData) as? [String: Any])
        // `started_at` is the same instant; the SDK writes it in UTC.
        var expected = try #require(request as? [String: Any])
        var expectedProtocol = try #require(expected["protocol"] as? [String: Any])
        var sentProtocol = try #require(sent["protocol"] as? [String: Any])
        let iso = ISO8601DateFormatter()
        #expect(iso.date(from: try #require(sentProtocol.removeValue(forKey: "started_at") as? String))
                == iso.date(from: try #require(expectedProtocol.removeValue(forKey: "started_at") as? String)))
        expected["protocol"] = expectedProtocol
        var sentRest = sent
        sentRest["protocol"] = sentProtocol
        #expect(NSDictionary(dictionary: sentRest) == NSDictionary(dictionary: expected))
    }

    @Test func detailsInUnknownFormatAreStillStored() async throws {
        let details = DetailsSubmission(
            matchId: fixtureMatch.id,
            detailProtocol: DetailProtocol(scoring: Scoring(deuce: .advantage), players: ProtocolPlayers(match: fixtureMatch), points: [])
        )
        let receipt = try await client(FixtureTransport("details-response-unknown-format")).upload(details)
        #expect(!receipt.evaluated)
    }

    /// One open set without a tie-break: `tiebreak_at` is required, so it goes out as `null`, not left out.
    @Test func detailsWithoutTiebreakSendTiebreakAtAsNull() async throws {
        let transport = try FixtureTransport("details-response")
        let details = DetailsSubmission(
            matchId: fixtureMatch.id,
            detailProtocol: DetailProtocol(
                scoring: Scoring(deuce: .goldenPoint, tiebreakAt: nil, bestOf: nil),
                players: ProtocolPlayers(match: fixtureMatch),
                points: []
            )
        )
        try await client(transport).upload(details)

        let sentData = try #require(transport.sent)
        let sent = try #require(try JSONSerialization.jsonObject(with: sentData) as? [String: Any])
        let scoring = try #require((sent["protocol"] as? [String: Any])?["scoring"] as? [String: Any])
        #expect(scoring["tiebreak_at"] is NSNull)
        #expect(scoring["best_of"] == nil)
        #expect(scoring["deuce"] as? String == "golden_point")
    }
}

@Suite("Contract fixtures: errors")
struct FixtureErrorTests {
    private func uploadError(_ name: String, status: Int) async throws -> MatchMatesError? {
        let submission = ResultSubmission(match: fixtureMatch, sets: [SetScore(team1: 6, team2: 4)])
        let client = client(try FixtureTransport(name, status: status))
        do {
            try await client.upload(submission)
            return nil
        } catch {
            return error
        }
    }

    @Test func conflict() async throws {
        guard case .conflict(let current, let message) = try await uploadError("error-409-conflict", status: 409) else {
            Issue.record("expected conflict"); return
        }
        #expect(current?.sets == [SetScore(team1: 6, team2: 2), SetScore(team1: 6, team2: 3)])
        #expect(current?.base == "6:2|6:3")
        #expect(current?.team1.map(\.name) == ["A", "B"], "players resolved from the submission")
        #expect(!message.isEmpty)
    }

    @Test func lineupChanged() async throws {
        guard case .lineupChanged(let current, _) = try await uploadError("error-409-lineup-changed", status: 409) else {
            Issue.record("expected lineup_changed"); return
        }
        #expect(current?.team2.last?.id == "dba05813-951c-55a3-b4be-f2e80f059a5a")
        #expect(current?.base == "")
    }

    @Test func locked() async throws {
        let error = try await uploadError("error-423-locked", status: 423)
        #expect(error == .locked(reason: .spieltagCompleted, message: "Dieser Spieltag ist abgeschlossen und kann nicht mehr geändert werden."))
    }

    @Test func validation() async throws {
        let error = try await uploadError("error-422-validation", status: 422)
        #expect(error == .validationFailed(field: "sets[1].team2_games", message: "Ungültiger Satz: Games müssen zwischen 0 und 15 liegen."))
    }

    @Test func tooLarge() async throws {
        #expect(try await uploadError("error-413-too-large", status: 413) == .payloadTooLarge)
    }

    @Test func matchNotFound() async throws {
        #expect(try await uploadError("error-404-match", status: 404) == .notFound(message: "Partie nicht gefunden."))
    }

    @Test func outdated() async throws {
        #expect(try await uploadError("error-426-outdated", status: 426) == .upgradeRequired(minimumVersion: "1.0.0", message: "Bitte Racket Sports aktualisieren."))
    }

    @Test func rateLimitedReadsRetryAfterFromBody() async throws {
        #expect(try await uploadError("error-429-rate-limited", status: 429) == .rateLimited(retryAfter: 120))
    }

    @Test func groupNotFoundRemovesTheGroup() async throws {
        let store = InMemoryGroupStore(groups: [fixtureGroup])
        let client = client(try FixtureTransport("error-404-group", status: 404), store: store)
        await #expect(throws: MatchMatesError.groupNotFound(message: "Diese Gruppe gibt es nicht. Bitte den Code prüfen.")) {
            try await client.activeSpieltage()
        }
        #expect(client.savedGroups.isEmpty)
    }
}
