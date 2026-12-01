import Foundation
import Testing
import HTTPTypes
import OpenAPIRuntime
@testable import MatchMatesSDK
import MatchMatesMock

private let demoCode = MockMatchMatesServer.demoGroupCode
private let secondCode = MockMatchMatesServer.secondDemoGroupCode
private let activeID = MockMatchMatesServer.activeSpieltagID

/// A saved group as the store would hold it.
private func saved(_ code: String, name: String = "Saved") -> Group {
    Group(code: code, name: name, sport: .padel, resultFormat: .setsGames)
}

private func makeClient(_ server: MockMatchMatesServer, version: String = "1.4.0", code: String? = nil) -> MatchMatesClient {
    server.latency = .zero
    return MatchMatesClient(
        configuration: MatchMatesConfiguration(appVersion: version, appBuild: "42"),
        groupStore: InMemoryGroupStore(groups: code.map { [saved($0)] } ?? []),
        identityStore: PlayerIdentityStore(suiteName: "tests-\(UUID())"),
        transport: server.transport
    )
}

@Suite("Group code")
struct GroupCodeTests {
    @Test func normalisation() {
        #expect(MatchMatesClient.normalize(groupCode: " match-234 ") == "MATCH234")
        #expect(MatchMatesClient.isValid(groupCode: "match 234"))
        #expect(!MatchMatesClient.isValid(groupCode: "DEMO2026"), "0 and O are not in the alphabet")
        #expect(!MatchMatesClient.isValid(groupCode: "ABC"))
    }

    @Test func identityIsStoredPerGroupWithoutTheCode() throws {
        let suite = "tests-\(UUID())"
        let store = PlayerIdentityStore(suiteName: suite)
        store.setKnownPlayerId("kp-ari", forGroupID: Group.id(forCode: "match-234"))
        #expect(store.knownPlayerId(forGroupID: saved("MATCH234").id) == "kp-ari")
        let keys = try #require(UserDefaults(suiteName: suite)).dictionaryRepresentation().keys
        #expect(!keys.contains { $0.contains("MATCH234") })
    }
}

@Suite("MatchMatesClient against the mock server")
struct ClientTests {
    @Test func connectStoresCodeAndSendsHeaders() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server)
        let group = try await client.connect(groupCode: "match-234")
        #expect(group.name == "Padel Donnerstag")
        #expect(group.canRecord)
        #expect(client.savedGroups == [group])
        #expect(client.activeGroup?.code == "MATCH234")
        let entry = try #require(server.requestLog.first)
        #expect(entry.userAgent == "RacketSports/1.4.0 (42)")
        #expect(entry.sentGroupCode)
        #expect(!entry.path.contains("MATCH234"))
    }

    @Test func wrongCodeIsGroupNotFound() async {
        let client = makeClient(MockMatchMatesServer())
        await #expect(throws: MatchMatesError.groupNotFound(message: "Gruppe nicht gefunden.")) {
            try await client.connect(groupCode: "WRQNG234")
        }
        #expect(client.savedGroups.isEmpty)
    }

    @Test func groupNotFoundRemovesOnlyThatGroup() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server)
        let first = try await client.connect(groupCode: demoCode)
        let second = try await client.connect(groupCode: secondCode)
        client.setMe(Player(id: "p", name: "Ari", knownPlayerId: "kp-ari"), in: second)
        server.deleteGroup(code: secondCode)
        await #expect(throws: MatchMatesError.groupNotFound(message: "Gruppe nicht gefunden.")) {
            try await client.activeSpieltage()
        }
        #expect(client.savedGroups == [first])
        #expect(client.activeGroup == first)
        #expect(client.knownPlayerId(for: second) == nil)
    }

    @Test func multipleGroups() async throws {
        let client = makeClient(MockMatchMatesServer())
        let first = try await client.connect(groupCode: demoCode)
        let second = try await client.connect(groupCode: secondCode, activate: false)
        #expect(client.savedGroups.map(\.name) == ["Padel Donnerstag", "Padel Liga Bern"])
        #expect(client.activeGroup == first)

        // Each group sees only its own Spieltage.
        #expect(try await client.activeSpieltage().count == 2)
        #expect(try await client.activeSpieltage(in: second).map(\.location) == ["Padel Arena Bern"])
        await #expect(throws: MatchMatesError.notFound(message: "Spieltag nicht gefunden.")) {
            try await client.spieltag(id: activeID, in: second)
        }

        try client.activate(second)
        #expect(client.activeGroup == second)
        #expect(try await client.activeSpieltage().count == 1)

        // Adding a saved group again does not duplicate it.
        try await client.connect(groupCode: "smash-567")
        #expect(client.savedGroups.count == 2)

        client.remove(second)
        #expect(client.savedGroups == [first])
        #expect(client.activeGroup == first)
        #expect(throws: MatchMatesError.unknownGroup) { try client.activate(second) }

        client.removeAllGroups()
        #expect(client.activeGroup == nil)
        await #expect(throws: MatchMatesError.missingGroupCode) { try await client.activeSpieltage() }
    }

    @Test func wipeAllData() async throws {
        let server = MockMatchMatesServer()
        server.latency = .zero
        let suite = "tests-\(UUID())"
        let client = MatchMatesClient(
            configuration: MatchMatesConfiguration(appVersion: "1.4.0", appBuild: "42"),
            groupStore: InMemoryGroupStore(),
            identityStore: PlayerIdentityStore(suiteName: suite),
            transport: server.transport
        )
        let first = try await client.connect(groupCode: demoCode)
        let second = try await client.connect(groupCode: secondCode)
        client.setMe(Player(id: "p", name: "Ari", knownPlayerId: "kp-ari"), in: first)
        // A "who am I" left behind by a group that is no longer saved.
        PlayerIdentityStore(suiteName: suite).setKnownPlayerId("kp-old", forGroupID: Group.id(forCode: "ABCD2345"))

        let url = FileManager.default.temporaryDirectory.appending(path: "queue-\(UUID()).json")
        let queue = UploadQueue(fileURL: url)
        let match = try await client.spieltag(id: activeID, in: first).rounds[0].matches[0]
        await queue.enqueue(ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 4)]), for: second)
        #expect(FileManager.default.fileExists(atPath: url.path()))

        try await client.wipeAllData(including: queue)

        #expect(client.savedGroups.isEmpty)
        #expect(client.activeGroup == nil)
        #expect(await queue.items.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: url.path()))
        let keys = try #require(UserDefaults(suiteName: suite)).dictionaryRepresentation().keys
        #expect(!keys.contains { $0.hasPrefix("ch.matchmates.sdk.") })
        await #expect(throws: MatchMatesError.missingGroupCode) { try await client.activeSpieltage() }
    }

    @Test func whoAmIIsPerGroup() async throws {
        let client = makeClient(MockMatchMatesServer())
        let first = try await client.connect(groupCode: demoCode)
        let second = try await client.connect(groupCode: secondCode)
        client.setMe(Player(id: "p", name: "Ari", knownPlayerId: "kp-ari"), in: first)
        #expect(client.knownPlayerId(for: first) == "kp-ari")
        #expect(client.knownPlayerId(for: second) == nil)
    }

    @Test func invalidCodeShape() async {
        let client = makeClient(MockMatchMatesServer())
        await #expect(throws: MatchMatesError.invalidGroupCode) { try await client.connect(groupCode: "123") }
    }

    @Test func compatibility() async throws {
        let server = MockMatchMatesServer()
        server.minAppVersion = "2.0"
        let client = makeClient(server, version: "1.9.9", code: demoCode)
        let result = try await client.checkCompatibility()
        #expect(result == .updateRequired(minimumVersion: "2.0", result.meta))
        #expect(result.meta.supportsResults && result.meta.supportsDetails)
        await #expect(throws: MatchMatesError.upgradeRequired(minimumVersion: "2.0", message: "Bitte aktualisiere die App.")) {
            try await client.group()
        }
    }

    @Test func activeSpieltageAndSchedule() async throws {
        let client = makeClient(MockMatchMatesServer(), code: demoCode)
        let list = try await client.activeSpieltage()
        #expect(list.count == 2)
        #expect(list.allSatisfy { $0.status == .active })
        let detail = try await client.spieltag(id: activeID)
        #expect(detail.rounds.count == 4)
        let match = detail.rounds[0].matches[0]
        #expect(match.players.map(\.name) == ["Ari", "Raphi", "Lena", "Marco"])
        #expect(match.round == 1 && match.base.isEmpty && match.editable)
        #expect(detail.rounds[0].sittingOut.map(\.name) == ["Eva"])
        #expect(detail.player(knownPlayerId: "kp-raphi")?.name == "Raphi")
    }

    @Test func tournamentPhases() async throws {
        let client = makeClient(MockMatchMatesServer(), code: demoCode)
        let detail = try await client.spieltag(id: MockMatchMatesServer.tournamentSpieltagID)
        #expect(detail.spieltag.isTournament)
        #expect(detail.rounds.map(\.phase) == [1, 1, 2])
        #expect(detail.rounds[0].scoring == .points)
    }

    @Test func uploadIsIdempotentAndConflictsAreReported() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server, code: demoCode)
        let match = try await client.spieltag(id: activeID).rounds[0].matches[0]

        let submission = ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 4), SetScore(team1: 0, team2: 0)])
        let stored = try await client.upload(submission)
        #expect(!stored.replayed)
        #expect(stored.match.sets == [SetScore(team1: 6, team2: 4)], "0:0 sets are dropped")
        #expect(stored.match.base == "6:4")
        #expect(stored.match.isCompleted)
        #expect(stored.match.team1.map(\.name) == ["Ari", "Raphi"])
        let again = try await client.upload(submission)
        #expect(again.replayed)

        // A second recording against the old base conflicts.
        let stale = ResultSubmission(match: match, sets: [SetScore(team1: 3, team2: 6)])
        do {
            try await client.upload(stale)
            Issue.record("expected conflict")
        } catch .conflict(let current, _) {
            #expect(current?.base == "6:4")
            #expect(current?.team2.map(\.name) == ["Lena", "Marco"])
            try await client.upload(stale.rebased(on: try #require(current)))
        }
    }

    @Test func lineupChangeAndLocked() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server, code: demoCode)
        let match = try await client.spieltag(id: activeID).rounds[1].matches[0]
        server.simulateLineupChange(matchID: match.id)
        await #expect {
            try await client.upload(ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 0)]))
        } throws: { error in
            if case MatchMatesError.lineupChanged(let current?, _) = error {
                current.team2.last?.name == "Unknown player"
            } else { false }
        }

        server.setStatus(.completed, spieltagID: activeID)
        let other = try await client.spieltag(id: activeID).rounds[2].matches[0]
        #expect(!other.editable)
        await #expect(throws: MatchMatesError.locked(reason: .spieltagCompleted, message: "Das Resultat ist gesperrt.")) {
            try await client.upload(ResultSubmission(match: other, sets: [SetScore(team1: 6, team2: 0)]))
        }
        // Details are still accepted.
        var recorder = MatchRecorder(match: other)
        recorder.pointWon(by: .team1)
        let receipt = try await client.upload(recorder.makeDetailsSubmission())
        #expect(receipt.evaluated && !receipt.replayed)
        #expect(try await client.spieltag(id: activeID).match(id: other.id)?.hasDetails == true)
        #expect(server.storedDetailsJSON(matchID: other.id)?.contains("\"format_version\" : 1") == true)
    }

    @Test func preliminaryRoundClosed() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server, code: demoCode)
        let id = MockMatchMatesServer.tournamentSpieltagID
        server.closePreliminaryRound(spieltagID: id)
        let match = try await client.spieltag(id: id).rounds[0].matches[0]
        await #expect(throws: MatchMatesError.locked(reason: .prelimClosed, message: "Das Resultat ist gesperrt.")) {
            try await client.upload(ResultSubmission(match: match, sets: [SetScore(team1: 4, team2: 4)]))
        }
    }

    @Test func protocolWithForeignPlayersIsRejected() async throws {
        let client = makeClient(MockMatchMatesServer(), code: demoCode)
        let detail = try await client.spieltag(id: activeID)
        var recorder = MatchRecorder(match: detail.rounds[0].matches[0])
        recorder.pointWon(by: .team2)
        var submission = recorder.makeDetailsSubmission()
        submission.matchId = detail.rounds[0].matches[1].id
        await #expect(throws: MatchMatesError.validationFailed(field: "protocol.players", message: "Spieler gehören nicht zur Partie.")) {
            try await client.upload(submission)
        }
    }

    @Test func rateLimitCarriesRetryAfter() async {
        let server = MockMatchMatesServer()
        server.rateLimitNext()
        let client = makeClient(server, code: demoCode)
        await #expect(throws: MatchMatesError.rateLimited(retryAfter: 5)) { try await client.group() }
    }

    @Test func refusesUntrustedHost() async {
        let server = MockMatchMatesServer()
        server.latency = .zero
        let client = MatchMatesClient(
            configuration: MatchMatesConfiguration(serverURL: URL(string: "https://evil.example/api/v1")!, appVersion: "1.0", appBuild: "1"),
            groupStore: InMemoryGroupStore(groups: [saved(demoCode)]),
            transport: server.transport
        )
        await #expect(throws: MatchMatesError.untrustedHost("evil.example")) { try await client.group() }
    }
}

@Suite("UploadQueue")
struct UploadQueueTests {
    @Test func offlineThenFlush() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server, code: demoCode)
        let match = try await client.spieltag(id: activeID).rounds[0].matches[1]
        var recorder = MatchRecorder(match: match)
        for _ in 0..<4 { recorder.pointWon(by: .team1) }

        let group = try #require(client.activeGroup)
        let queue = UploadQueue(fileURL: nil)
        await queue.enqueue(recorder.makeResultSubmission(), for: group)
        await queue.enqueue(recorder.makeDetailsSubmission(), for: group)

        server.isOffline = true
        let none = await queue.flush(using: client)
        #expect(none.isEmpty)
        #expect(await queue.items.count == 2)
        #expect(await queue.items[0].attempts == 1)

        server.isOffline = false
        let outcomes = await queue.flush(using: client)
        #expect(outcomes.count == 2)
        #expect(await queue.items.isEmpty)
        #expect(try await client.spieltag(id: activeID).match(id: match.id)?.sets == [SetScore(team1: 1, team2: 0)])
    }

    @Test func persistsAcrossInstances() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "queue-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let match = Match(id: "m", court: 1,
                          team1: [Player(id: "a", name: "A"), Player(id: "b", name: "B")],
                          team2: [Player(id: "c", name: "C"), Player(id: "d", name: "D")])
        await UploadQueue(fileURL: url).enqueue(ResultSubmission(match: match, sets: [SetScore(team1: 1, team2: 0)]), for: saved(demoCode))
        let restored = await UploadQueue(fileURL: url).items
        #expect(restored.count == 1)
        #expect(restored.first?.groupID == saved(demoCode).id)
        let file = try String(contentsOf: url, encoding: .utf8)
        #expect(!file.contains(demoCode), "the queue file holds the hashed id, never the code")
    }

    @Test func conflictIsReportedAndDropped() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server, code: demoCode)
        let match = try await client.spieltag(id: activeID).rounds[0].matches[0]
        server.simulateWebResult(matchID: match.id)
        let queue = UploadQueue(fileURL: nil)
        await queue.enqueue(ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 1)]), for: try #require(client.activeGroup))
        let outcomes = await queue.flush(using: client)
        guard case .conflict(_, let current, let groupID) = outcomes.first, groupID == client.activeGroup?.id else { Issue.record("expected conflict"); return }
        #expect(current?.sets == [SetScore(team1: 6, team2: 2)])
        #expect(current?.base == "6:2")
        #expect(await queue.items.isEmpty)
    }

    @Test func uploadsGoToTheirOwnGroup() async throws {
        let server = MockMatchMatesServer()
        let client = makeClient(server)
        let bern = try await client.connect(groupCode: secondCode)
        let spieltag = try #require(try await client.activeSpieltage().first)
        let match = try await client.spieltag(id: spieltag.id).rounds[0].matches[0]
        let queue = UploadQueue(fileURL: nil)
        await queue.enqueue(ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 4)]), for: bern)

        // The user switches to the other group before the network returns.
        try await client.connect(groupCode: demoCode)
        let outcomes = await queue.flush(using: client)
        guard case .resultUploaded = outcomes.first else { Issue.record("expected upload, got \(outcomes)"); return }
        #expect(try await client.spieltag(id: spieltag.id, in: bern).match(id: match.id)?.base == "6:4")
    }

    @Test func uploadsOfARemovedGroupFail() async throws {
        let client = makeClient(MockMatchMatesServer())
        let group = try await client.connect(groupCode: demoCode)
        let match = try await client.spieltag(id: activeID).rounds[0].matches[0]
        let queue = UploadQueue(fileURL: nil)
        await queue.enqueue(ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 4)]), for: group)
        client.remove(group)
        let outcomes = await queue.flush(using: client)
        guard case .failed(_, .unknownGroup) = outcomes.first else { Issue.record("expected unknownGroup, got \(outcomes)"); return }
        #expect(await queue.items.isEmpty)
    }
}

/// Serves raw JSON to check that the decoder tolerates additions allowed in v1.
private struct FixtureTransport: ClientTransport {
    let json: String
    func send(_ request: HTTPRequest, body: HTTPBody?, baseURL: URL, operationID: String) async throws -> (HTTPResponse, HTTPBody?) {
        (HTTPResponse(status: .ok, headerFields: [.contentType: "application/json"]), HTTPBody(json))
    }
}

private func fixtureClient(_ json: String) -> MatchMatesClient {
    MatchMatesClient(
        configuration: MatchMatesConfiguration(appVersion: "1.0", appBuild: "1"),
        groupStore: InMemoryGroupStore(groups: [saved("ABCD2345")]),
        transport: FixtureTransport(json: json)
    )
}

@Suite("Tolerant decoding")
struct ToleranceTests {
    @Test func unknownFieldsAndEnumValues() async throws {
        let group = try await fixtureClient("""
        {"code":"ABCD2345","name":"Tennis Club","sport":"tennis","result_format":"points","new_field":{"x":1}}
        """).group()
        #expect(group.sport == .unknown("tennis"))
        #expect(group.resultFormat == .unknown("points"))
        #expect(!group.canRecord)
    }

    @Test func futureSpieltagFields() async throws {
        let list = try await fixtureClient("""
        {"spieltage":[{"id":"00000002-0000-4000-8000-000000000001","date":"2026-12-03","start_time":null,
        "location":null,"status":"live","sport":"padel","result_format":"sets_games","num_courts":3,
        "round_count":5,"is_tournament":false,"counts_for_elo":true,"weather":"sunny"}],"cursor":"x"}
        """).activeSpieltage()
        #expect(list.first?.status == .unknown("live"))
        #expect(list.first?.location == nil)
    }

    @Test func unknownErrorCodeFallsBackToStatus() {
        let error = MatchMatesError.fromStatus(409, message: "x")
        #expect(error == .conflict(current: nil, message: "x"))
        #expect(MatchMatesError.fromStatus(503).isRetryable)
    }

    @Test func semanticVersions() {
        #expect(SemanticVersion("1.4") < SemanticVersion("1.4.1"))
        #expect(SemanticVersion("1.9") < SemanticVersion("1.10"))
        #expect(SemanticVersion("2.0.0") == SemanticVersion("2"))
    }
}
