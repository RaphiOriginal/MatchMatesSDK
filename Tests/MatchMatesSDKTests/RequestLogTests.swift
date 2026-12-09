import Foundation
import Testing
@testable import MatchMatesSDK
import MatchMatesMock

/// Collects log entries from the client's handler.
private final class LogCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [MatchMatesRequestLog] = []
    var entries: [MatchMatesRequestLog] { lock.withLock { stored } }
    func append(_ entry: MatchMatesRequestLog) { lock.withLock { stored.append(entry) } }
}

private func makeClient(
    _ server: MockMatchMatesServer,
    serverURL: URL = MatchMatesConfiguration.productionURL,
    log: LogCollector
) -> MatchMatesClient {
    server.latency = .zero
    return MatchMatesClient(
        configuration: MatchMatesConfiguration(
            serverURL: serverURL, appVersion: "1.4.0", appBuild: "42",
            logsRequests: true, requestLogHandler: { log.append($0) }
        ),
        groupStore: InMemoryGroupStore(),
        identityStore: PlayerIdentityStore(suiteName: "tests-\(UUID())"),
        transport: server.transport
    )
}

@Suite("Request log")
struct RequestLogTests {
    @Test func everyRequestIsLoggedWithoutTheGroupCode() async throws {
        let server = MockMatchMatesServer()
        let log = LogCollector()
        let client = makeClient(server, log: log)
        _ = try await client.checkCompatibility()
        let group = try await client.connect(groupCode: MockMatchMatesServer.demoGroupCode)
        let spieltage = try await client.activeSpieltage()
        _ = try await client.spieltag(id: spieltage[0].id)

        let entries = log.entries
        #expect(entries.map(\.method) == ["GET", "GET", "GET", "GET"])
        #expect(entries.map(\.path) == ["/meta", "/group", "/spieltage?status=active", "/spieltage/\(spieltage[0].id)"])
        #expect(entries.allSatisfy { $0.outcome == .response(status: 200, errorCode: nil) })
        #expect(entries.allSatisfy { !$0.description.contains(group.code) })
        #expect(entries.allSatisfy { !$0.description.contains(group.id) })
    }

    @Test func uploadsCarryUploadIdAndErrorCode() async throws {
        let server = MockMatchMatesServer()
        let log = LogCollector()
        let client = makeClient(server, log: log)
        _ = try await client.connect(groupCode: MockMatchMatesServer.demoGroupCode)
        let match = try await client.spieltag(id: MockMatchMatesServer.activeSpieltagID).rounds[0].matches[0]

        let first = ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 4)])
        _ = try await client.upload(first)
        let stale = ResultSubmission(match: match, sets: [SetScore(team1: 3, team2: 6)])
        await #expect(throws: MatchMatesError.self) { try await client.upload(stale) }

        let uploads = log.entries.filter { $0.method == "PUT" }
        #expect(uploads.count == 2)
        #expect(uploads[0].path == "/matches/\(match.id)/result")
        #expect(uploads[0].uploadId == first.uploadId.uuidString.lowercased())
        #expect(uploads[0].requestBytes ?? 0 > 0)
        #expect(uploads[1].outcome == .response(status: 409, errorCode: "conflict"))
        #expect(uploads[1].isFailure)
        #expect(uploads[1].description.contains("409 conflict"))
        #expect(!uploads[1].description.contains("Ari"), "no player names")
    }

    @Test func failuresAreLogged() async throws {
        let server = MockMatchMatesServer()
        let log = LogCollector()
        let client = makeClient(server, log: log)
        let group = try await client.connect(groupCode: MockMatchMatesServer.demoGroupCode)
        server.isOffline = true
        await #expect(throws: MatchMatesError.self) { try await client.activeSpieltage() }
        guard case .failed(let reason) = log.entries.last?.outcome else { Issue.record("not logged"); return }
        #expect(reason.hasPrefix("URLError"))

        let evil = makeClient(server, serverURL: URL(string: "https://evil.example/api/v1")!, log: log)
        await #expect(throws: MatchMatesError.untrustedHost("evil.example")) { try await evil.group(group) }
        #expect(log.entries.last?.outcome == .failed(reason: "untrusted host"))
    }

    @Test func uploadAnswersAndRateLimitsAreLogged() async throws {
        let server = MockMatchMatesServer()
        let log = LogCollector()
        let client = makeClient(server, log: log)
        _ = try await client.connect(groupCode: MockMatchMatesServer.demoGroupCode)
        let match = try await client.spieltag(id: MockMatchMatesServer.activeSpieltagID).rounds[0].matches[0]

        let result = ResultSubmission(match: match, sets: [SetScore(team1: 6, team2: 4)])
        _ = try await client.upload(result)
        _ = try await client.upload(result)
        let puts = log.entries.filter { $0.method == "PUT" }
        #expect(puts.map(\.replayed) == [false, true])
        #expect(puts[1].description.contains("replayed"))
        #expect(!puts[0].description.contains("replayed"))

        server.rateLimitNext()
        await #expect(throws: MatchMatesError.rateLimited(retryAfter: 5)) { try await client.group() }
        let limited = try #require(log.entries.last)
        #expect(limited.outcome == .response(status: 429, errorCode: "rate_limited"))
        #expect(limited.retryAfterSeconds == 5)
        #expect(limited.description.hasSuffix("retry after 5 s)"))
    }

    @Test func unevaluatedDetailsAreMarked() {
        let entry = MatchMatesRequestLog(
            method: "PUT", path: "/matches/m1/details", outcome: .response(status: 200, errorCode: nil),
            durationMilliseconds: 12, uploadId: "u1", requestBytes: 900, replayed: false, evaluated: false
        )
        #expect(entry.description == "PUT /matches/m1/details → 200 (12 ms, upload_id u1, 900 B, not evaluated)")
    }
}
